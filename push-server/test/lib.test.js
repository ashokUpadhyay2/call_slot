import test from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, createVerify } from 'node:crypto';

import { clientIp, topicFor, targetsFor, roomFrom, rateLimiter, sameSecret } from '../src/lib.js';
import { signedAssertion } from '../src/fcm.js';
import worker from '../src/index.js';

const headers = (h) => new Headers(h);

test('the caller is CF-Connecting-IP, which Cloudflare sets itself', () => {
  assert.equal(clientIp(headers({ 'cf-connecting-ip': '49.36.10.7' })), '49.36.10.7');
  assert.equal(clientIp(headers({ 'cf-connecting-ip': '::ffff:49.36.10.7' })), '49.36.10.7');
  // What a caller puts in X-Forwarded-For counts for nothing.
  assert.equal(clientIp(headers({ 'x-forwarded-for': '1.2.3.4' })), null);
});

test('IPv6 callers get no network: their address is their own', () => {
  assert.equal(clientIp(headers({ 'cf-connecting-ip': '2401:4900:1c3a::12' })), null);
  assert.equal(clientIp(headers({ 'cf-connecting-ip': '999.1.1.1' })), null);
});

test('one topic per address, valid for FCM, and only the server can work it out', async () => {
  const a = await topicFor('49.36.10.7', 's3cret');
  assert.equal(a, await topicFor('49.36.10.7', 's3cret'));
  assert.notEqual(a, await topicFor('49.36.10.8', 's3cret'));
  assert.notEqual(a, await topicFor('49.36.10.7', 'other'));
  assert.match(a, /^wifi-[A-Za-z0-9_-]{22}$/);
  await assert.rejects(topicFor('49.36.10.7', undefined));
});

test('an alert goes to the current topic and the valid ones the admin has seen, at most 5', () => {
  const t = (c) => `wifi-${c.repeat(22)}`;
  assert.deepEqual(targetsFor(t('a'), undefined), [t('a')]);
  assert.deepEqual(targetsFor(t('a'), [t('b'), t('a'), 'news', `${t('c')}x`, 7, t('b')]), [t('a'), t('b')]);
  assert.deepEqual(targetsFor(t('a'), [t('b'), t('c'), t('d'), t('e'), t('f')]), [t('a'), t('b'), t('c'), t('d'), t('e')]);
});

test('a room needs an admin and an id; names are trimmed and capped', () => {
  assert.equal(roomFrom(null), null);
  assert.equal(roomFrom({ adminId: 'a' }), null);
  assert.equal(roomFrom({ adminId: 'a', roomId: 7 }), null);
  const room = roomFrom({ adminId: ' a ', adminName: 'Priya Sharma', roomId: 'r', roomName: 'x'.repeat(200), extra: 1 });
  assert.deepEqual(Object.keys(room), ['adminId', 'adminName', 'roomId', 'roomName']);
  assert.equal(room.adminId, 'a');
  assert.equal(room.roomName.length, 80);
});

test('the rate limit allows a burst, then waits for the window to pass', () => {
  const allow = rateLimiter(2, 1000);
  assert.ok(allow('ip', 0));
  assert.ok(allow('ip', 10));
  assert.ok(!allow('ip', 20));
  assert.ok(allow('other', 20));
  assert.ok(allow('ip', 1015));
});

test('the key must match exactly', () => {
  assert.ok(sameSecret('abc', 'abc'));
  assert.ok(!sameSecret('abd', 'abc'));
  assert.ok(!sameSecret('', ''));
  assert.ok(!sameSecret(undefined, 'abc'));
});

const { privateKey, publicKey } = generateKeyPairSync('rsa', {
  modulusLength: 2048,
  privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
  publicKeyEncoding: { type: 'spki', format: 'pem' },
});
const account = { client_email: 'alerts@callslot-e25d3.iam.gserviceaccount.com', private_key: privateKey };

test('the token request is a JWT signed with the service account key, for FCM only', async () => {
  const jwt = await signedAssertion(account, 1_800_000_000_000);
  const [h, c, s] = jwt.split('.');
  const verify = createVerify('RSA-SHA256');
  verify.update(`${h}.${c}`);
  assert.ok(verify.verify(publicKey, Buffer.from(s, 'base64url')));
  const claims = JSON.parse(Buffer.from(c, 'base64url'));
  assert.equal(claims.iss, account.client_email);
  assert.equal(claims.scope, 'https://www.googleapis.com/auth/firebase.messaging');
  assert.equal(claims.exp - claims.iat, 3600);
});

test('end to end: a phone learns its topic, and a room opening is sent to that topic', async (t) => {
  const env = {
    CALLSLOT_PUSH_KEY: 'k',
    TOPIC_SECRET: 's3cret',
    FCM_SERVICE_ACCOUNT: JSON.stringify(account),
    FIREBASE_PROJECT: 'callslot-e25d3',
  };
  const sent = [];
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    sent.push({ url: String(url), init });
    if (String(url).startsWith('https://oauth2.googleapis.com/')) {
      return new Response(JSON.stringify({ access_token: 'tok', expires_in: 3600 }));
    }
    return new Response('{}');
  });
  const call = (path, { key = 'k', ip = '49.36.10.7', body } = {}) =>
    worker.fetch(
      new Request(`https://alerts.example.workers.dev${path}`, {
        method: 'POST',
        headers: { 'x-callslot-key': key, 'cf-connecting-ip': ip, 'content-type': 'application/json' },
        body: JSON.stringify(body ?? {}),
      }),
      env,
    );

  assert.equal((await call('/network', { key: 'wrong' })).status, 403);
  assert.equal((await call('/network', { ip: '2401:4900::1' })).status, 400);
  const { topic } = await (await call('/network')).json();
  assert.equal(topic, await topicFor('49.36.10.7', 's3cret'));

  assert.equal((await call('/opened', { body: { adminId: 'a' } })).status, 400);
  const res = await call('/opened', {
    body: { adminId: 'priya-1', adminName: 'Priya Sharma', roomId: 'room-9', roomName: 'Weekly 1:1s' },
  });
  assert.deepEqual(await res.json(), { ok: true, topic });
  const push = sent.find((s) => s.url.includes('fcm.googleapis.com'));
  assert.equal(push.url, 'https://fcm.googleapis.com/v1/projects/callslot-e25d3/messages:send');
  assert.equal(push.init.headers.authorization, 'Bearer tok');
  const { message } = JSON.parse(push.init.body);
  assert.equal(message.topic, topic);
  assert.deepEqual(message.data, {
    kind: 'room_opened',
    adminId: 'priya-1',
    adminName: 'Priya Sharma',
    roomId: 'room-9',
    roomName: 'Weekly 1:1s',
  });
  assert.deepEqual(message.android, { priority: 'HIGH', ttl: '900s' });

  // Over another of the office's internet lines, with the topic seen before.
  sent.length = 0;
  const other = await (
    await call('/opened', { ip: '125.18.8.99', body: { adminId: 'priya-1', roomId: 'room-9', topics: [topic] } })
  ).json();
  assert.notEqual(other.topic, topic);
  const both = JSON.parse(sent.find((s) => s.url.includes('fcm.googleapis.com')).init.body).message;
  assert.equal(both.topic, undefined);
  assert.equal(both.condition, `'${other.topic}' in topics || '${topic}' in topics`);
});
