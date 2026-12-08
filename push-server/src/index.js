// Room alerts over the internet for Call Slot (lib/core/push.dart): when an
// admin opens a room, phones on the same Wi-Fi hear about it, even with the
// app closed. A Cloudflare Worker (free plan); Firebase only delivers the
// pushes, which the free Spark plan allows.
//
// "The same Wi-Fi" is the public IPv4 address requests come from: everyone
// behind one router shares it. Each address gets a topic named after a keyed
// hash of it, so no phone ever sends or stores where it is. Some networks
// (two internet lines, an office with an address pool) reach the internet
// through several addresses and switch between them, so phones keep every
// topic they've seen on their Wi-Fi (up to 4), pass them to the other phones
// they meet in a room there, and listen on all.
//
//   POST /network  A phone on Wi-Fi asks for its network's topic as it
//                  reaches the server now. With its Firebase Installation ID
//                  it's also remembered as listening on that Wi-Fi's topics
//                  (src/store.js), or forgotten with `listening: false`.
//   POST /forget   A phone stops listening (room alerts off, signed out).
//   POST /opened   An admin opened a room: every phone listening on the
//                  admin's network hears it, under the topic the request
//                  comes from and those the admin's phone has seen on the
//                  same Wi-Fi. Straight to each phone remembered there (a
//                  second or two), and to the FCM topics as a backup (topic
//                  messages can take a minute). Each phone decides for
//                  itself whether to alert (muted admin, alerts off, already
//                  seen it), in RoomWatch.kt.
//
// All need the app's key. A topic can't be worked out from an address
// (TOPIC_SECRET), so a request can only reach networks that someone with
// the app has actually been on.
//
// Secrets (see wrangler.toml): CALLSLOT_PUSH_KEY, TOPIC_SECRET,
// FCM_SERVICE_ACCOUNT. Database: DB (D1, migrations/).

import { clientIp, topicFor, targetsFor, roomFrom, rateLimiter, sameSecret } from './lib.js';
import { sendToTopics, sendToPhone } from './fcm.js';
import { isFid, remember, forget, phonesOn, prune } from './store.js';

/** How long an alert waits for a phone that's offline before it's dropped. */
const ALERT_TTL_SECONDS = 15 * 60;

// Per address, and a whole office shares one.
const networkCalls = rateLimiter(120, 60 * 1000);
const roomCalls = rateLimiter(6, 60 * 1000);

let account = null;

const json = (body, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });

export default {
  async fetch(request, env, ctx) {
    if (request.method !== 'POST') return json({ error: 'POST only' }, 405);
    if (!sameSecret(request.headers.get('x-callslot-key'), env.CALLSLOT_PUSH_KEY)) {
      return json({ error: 'not the app' }, 403);
    }
    const path = new URL(request.url).pathname;
    const body = await request.json().catch(() => null);

    if (path === '/forget') {
      if (isFid(body?.fid)) await forget(env.DB, [body.fid]);
      return json({ ok: true });
    }

    const ip = clientIp(request.headers);
    // An IPv6 address belongs to the phone, not the network: no way to tell
    // who shares its Wi-Fi.
    if (!ip) return json({ error: 'IPv4 only' }, 400);
    const topic = await topicFor(ip, env.TOPIC_SECRET);

    switch (path) {
      case '/network': {
        if (!networkCalls(ip)) return json({ error: 'too many requests' }, 429);
        const fid = body?.fid;
        if (isFid(fid)) {
          if (body.listening === false) await forget(env.DB, [fid]);
          else await remember(env.DB, fid, targetsFor(topic, body.topics));
        }
        return json({ topic });
      }

      case '/opened': {
        const room = roomFrom(body);
        if (!room) return json({ error: 'which room?' }, 400);
        if (!roomCalls(ip)) return json({ error: 'too many requests' }, 429);
        const topics = targetsFor(topic, body.topics);
        const data = { kind: 'room_opened', ...room, sentAt: String(Date.now()) };
        let direct = 0;
        try {
          account ??= JSON.parse(env.FCM_SERVICE_ACCOUNT);
          const send = { account, project: env.FIREBASE_PROJECT, data, ttlSeconds: ALERT_TTL_SECONDS };
          const phones = (await phonesOn(env.DB, topics)).filter((f) => f !== body.fid);
          const [results, backup] = await Promise.all([
            Promise.all(phones.map((fid) => sendToPhone({ ...send, fid }))),
            sendToTopics({ ...send, topics }).then(
              () => true,
              (e) => {
                console.error('room alert backup not sent', e.message);
                return false;
              },
            ),
          ]);
          direct = results.filter((r) => r === 'ok').length;
          const gone = phones.filter((_, i) => results[i] === 'gone');
          if (gone.length) ctx?.waitUntil?.(forget(env.DB, gone));
          if (direct === 0 && !backup) return json({ error: 'not sent' }, 502);
        } catch (e) {
          console.error('room alert not sent', topics, e.message);
          return json({ error: 'not sent' }, 502);
        }
        console.log('room alert sent', room.roomId, 'to', direct, 'phones,', topics.length, 'topics');
        ctx?.waitUntil?.(prune(env.DB).catch(() => {}));
        // The admin's phone keeps this topic with the others seen on its Wi-Fi.
        return json({ ok: true, topic, direct });
      }

      default:
        return json({ error: 'unknown path' }, 404);
    }
  },
};
