// Room alerts over the internet for Call Slot (lib/core/push.dart): when an
// admin opens a room, phones on the same Wi-Fi hear about it, even with the
// app closed. A Cloudflare Worker (free plan); Firebase only delivers the
// pushes, which the free Spark plan allows.
//
// "The same Wi-Fi" is the public IPv4 address requests come from: everyone
// behind one router shares it. Each address gets an FCM topic named after a
// keyed hash of it, so no phone ever sends or stores where it is. Some
// networks (two internet lines, an office with an address pool) reach the
// internet through several addresses and switch between them, so phones
// keep every topic they've seen on their Wi-Fi (up to 4), pass them to the
// other phones they meet in a room there, and listen on all.
//
//   POST /network  A phone on Wi-Fi asks for its network's topic as it
//                  reaches the server now, and subscribes to it.
//   POST /opened   An admin opened a room: everyone listening on the admin's
//                  network gets a data message, under the topic the request
//                  comes from and those the admin's phone has seen on the
//                  same Wi-Fi. Each phone decides for itself whether to
//                  alert (muted admin, alerts off, already seen it), in
//                  RoomWatch.kt.
//
// Both need the app's key. A topic can't be worked out from an address
// (TOPIC_SECRET), so a request can only reach networks that someone with
// the app has actually been on.
//
// Secrets (see wrangler.toml): CALLSLOT_PUSH_KEY, TOPIC_SECRET,
// FCM_SERVICE_ACCOUNT.

import { clientIp, topicFor, targetsFor, roomFrom, rateLimiter, sameSecret } from './lib.js';
import { sendToTopics } from './fcm.js';

/** How long an alert waits for a phone that's offline before it's dropped. */
const ALERT_TTL_SECONDS = 15 * 60;

const networkCalls = rateLimiter(30, 60 * 1000);
const roomCalls = rateLimiter(6, 60 * 1000);

let account = null;

const json = (body, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });

export default {
  async fetch(request, env) {
    if (request.method !== 'POST') return json({ error: 'POST only' }, 405);
    if (!sameSecret(request.headers.get('x-callslot-key'), env.CALLSLOT_PUSH_KEY)) {
      return json({ error: 'not the app' }, 403);
    }
    const ip = clientIp(request.headers);
    // An IPv6 address belongs to the phone, not the network: no way to tell
    // who shares its Wi-Fi.
    if (!ip) return json({ error: 'IPv4 only' }, 400);
    const topic = await topicFor(ip, env.TOPIC_SECRET);

    switch (new URL(request.url).pathname) {
      case '/network':
        if (!networkCalls(ip)) return json({ error: 'too many requests' }, 429);
        return json({ topic });

      case '/opened': {
        const body = await request.json().catch(() => null);
        const room = roomFrom(body);
        if (!room) return json({ error: 'which room?' }, 400);
        if (!roomCalls(ip)) return json({ error: 'too many requests' }, 429);
        const topics = targetsFor(topic, body.topics);
        try {
          account ??= JSON.parse(env.FCM_SERVICE_ACCOUNT);
          await sendToTopics({
            account,
            project: env.FIREBASE_PROJECT,
            topics,
            data: { kind: 'room_opened', ...room },
            ttlSeconds: ALERT_TTL_SECONDS,
          });
        } catch (e) {
          console.error('room alert not sent', topics, e.message);
          return json({ error: 'not sent' }, 502);
        }
        console.log('room alert sent', topics.length, 'topics', room.roomId);
        // The admin's phone keeps this topic with the others seen on its Wi-Fi.
        return json({ ok: true, topic });
      }

      default:
        return json({ error: 'unknown path' }, 404);
    }
  },
};
