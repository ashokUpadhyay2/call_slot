// Sending through Firebase Cloud Messaging's HTTP v1 API with a Firebase
// service account key: a JWT signed with the key is swapped for an access
// token, which is kept for most of its hour.

import { base64url } from './lib.js';

const SCOPE = 'https://www.googleapis.com/auth/firebase.messaging';
const TOKEN_URL = 'https://oauth2.googleapis.com/token';

let cached = null;

/** The JWT that asks Google for an FCM access token as [account]. */
export async function signedAssertion(account, now = Date.now()) {
  const iat = Math.floor(now / 1000);
  const encode = (o) => base64url(new TextEncoder().encode(JSON.stringify(o)));
  const unsigned = `${encode({ alg: 'RS256', typ: 'JWT' })}.${encode({
    iss: account.client_email,
    scope: SCOPE,
    aud: TOKEN_URL,
    iat,
    exp: iat + 3600,
  })}`;
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToDer(account.private_key),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const signature = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, new TextEncoder().encode(unsigned));
  return `${unsigned}.${base64url(new Uint8Array(signature))}`;
}

async function accessToken(account) {
  const now = Date.now();
  if (cached && cached.email === account.client_email && now < cached.until) return cached.token;
  const res = await fetch(TOKEN_URL, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: await signedAssertion(account, now),
    }),
  });
  if (!res.ok) throw new Error(`access token: ${res.status} ${await res.text()}`);
  const j = await res.json();
  cached = { email: account.client_email, token: j.access_token, until: now + (j.expires_in - 300) * 1000 };
  return cached.token;
}

async function send(account, project, message) {
  return fetch(`https://fcm.googleapis.com/v1/projects/${project}/messages:send`, {
    method: 'POST',
    headers: { authorization: `Bearer ${await accessToken(account)}`, 'content-type': 'application/json' },
    body: JSON.stringify({ message }),
  });
}

/**
 * Sends a data message to everyone subscribed to any of [topics] (each phone
 * gets it once), dropped if it can't be delivered within [ttlSeconds].
 * Topic messages can take a minute to go out, so this is the backup for
 * [sendToPhone]: normal priority, as it mostly reaches phones that already
 * have the alert.
 */
export async function sendToTopics({ account, project, topics, data, ttlSeconds, priority = 'NORMAL' }) {
  const target =
    topics.length === 1 ? { topic: topics[0] } : { condition: topics.map((t) => `'${t}' in topics`).join(' || ') };
  const res = await send(account, project, { ...target, data, android: { priority, ttl: `${ttlSeconds}s` } });
  if (!res.ok) throw new Error(`FCM: ${res.status} ${await res.text()}`);
}

/**
 * Sends a data message straight to one phone, by its Firebase Installation
 * ID: high priority, so it wakes a sleeping phone, and delivered within a
 * second or two. 'gone' if Firebase no longer knows the phone.
 */
export async function sendToPhone({ account, project, fid, data, ttlSeconds }) {
  const android = { priority: 'HIGH', ttl: `${ttlSeconds}s` };
  let res = await send(account, project, { fid, data, android });
  // The `fid` target is new; `token` takes an installation ID as well.
  if (res.status === 400 && /fid/i.test(await res.clone().text())) {
    res = await send(account, project, { token: fid, data, android });
  }
  if (res.ok) return 'ok';
  const text = await res.text();
  if (res.status === 404 || /UNREGISTERED|not a valid FCM registration/i.test(text)) return 'gone';
  console.error('FCM direct', res.status, text.slice(0, 300));
  return 'error';
}

function pemToDer(pem) {
  const bin = atob(pem.replace(/-----[^-]+-----/g, '').replace(/\s+/g, ''));
  const der = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) der[i] = bin.charCodeAt(i);
  return der.buffer;
}
