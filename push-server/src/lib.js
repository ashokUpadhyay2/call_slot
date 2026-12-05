// The parts of the room alerts server that don't talk to anyone, so they can
// be tested on their own (test/lib.test.js). Plain Web APIs only: they run
// the same in a Cloudflare Worker and in Node.

/**
 * The public IPv4 address a request came from. Cloudflare sets
 * CF-Connecting-IP itself (a caller can't), so it can be trusted.
 */
export function clientIp(headers) {
  let ip = (headers.get('cf-connecting-ip') || '').trim();
  if (ip.startsWith('::ffff:')) ip = ip.slice(7);
  return isIPv4(ip) ? ip : null;
}

function isIPv4(s) {
  const parts = s.split('.');
  return parts.length === 4 && parts.every((p) => /^\d{1,3}$/.test(p) && Number(p) <= 255);
}

/** Base64url without padding, as JWTs and FCM topic names want it. */
export function base64url(bytes) {
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

/**
 * The topic for everyone behind one public IPv4 address. Keyed with a secret
 * only the server has, so a topic can't be worked out from an address:
 * knowing one means having been on that network with the app.
 */
export async function topicFor(ip, secret) {
  if (!secret) throw new Error('TOPIC_SECRET is not set');
  const key = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const mac = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(`call-slot/wifi/${ip}`));
  return `wifi-${base64url(new Uint8Array(mac)).slice(0, 22)}`;
}

const TOPIC = /^wifi-[A-Za-z0-9_-]{22}$/;

/** At most this many topics in one message (FCM's limit for a condition). */
export const MAX_TOPICS = 5;

/**
 * Where a room alert goes: the admin's network as it reaches the server now
 * ([current]), plus the others their phone has seen on the same Wi-Fi
 * ([known]). A Wi-Fi with more than one internet line switches between
 * addresses, and so between topics.
 */
export function targetsFor(current, known) {
  const extra = Array.isArray(known) ? known.filter((t) => typeof t === 'string' && TOPIC.test(t)) : [];
  return [...new Set([current, ...extra])].slice(0, MAX_TOPICS);
}

/** Trims and caps a field from the request; '' if it isn't a string. */
function field(value, max) {
  return typeof value === 'string' ? value.trim().slice(0, max) : '';
}

/**
 * The room an admin says they opened, or null if the request doesn't
 * describe one.
 */
export function roomFrom(body) {
  const b = body && typeof body === 'object' ? body : {};
  const room = {
    adminId: field(b.adminId, 64),
    adminName: field(b.adminName, 80),
    roomId: field(b.roomId, 64),
    roomName: field(b.roomName, 80),
  };
  return room.adminId && room.roomId ? room : null;
}

/**
 * At most [limit] calls per [windowMs] for each key (a caller's address).
 * Per Worker instance only, which is enough to stop a stuck loop or casual
 * abuse.
 */
export function rateLimiter(limit, windowMs) {
  const calls = new Map();
  return (key, now = Date.now()) => {
    const recent = (calls.get(key) || []).filter((t) => now - t < windowMs);
    if (recent.length >= limit) {
      calls.set(key, recent);
      return false;
    }
    recent.push(now);
    calls.set(key, recent);
    if (calls.size > 5000) calls.clear();
    return true;
  };
}

/** Compares secrets without leaking how much of them matched. */
export function sameSecret(a, b) {
  const x = new TextEncoder().encode(String(a ?? ''));
  const y = new TextEncoder().encode(String(b ?? ''));
  if (x.length !== y.length || x.length === 0) return false;
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}
