// Which phones are on which network, so a room alert can go straight to
// them (src/index.js): Firebase delivers messages sent to one device within
// a second or two, while topic messages can take a minute. Cloudflare D1
// (free plan). Schema: migrations/0001_phones.sql.

/** How long a phone keeps hearing about a network after it was last there. */
export const KEEP_MS = 30 * 24 * 60 * 60 * 1000;

/** At most this many phones get an alert directly (the rest by topic). */
export const MAX_DIRECT = 40;

/** A Firebase Installation ID: 22 base64url characters, starting c-f. */
const FID = /^[c-f][A-Za-z0-9_-]{21}$/;

export const isFid = (s) => typeof s === 'string' && FID.test(s);

/**
 * [fid] listens on [topics] (one Wi-Fi's) from now on, and on nothing else:
 * a phone that moved to another Wi-Fi stops hearing about the old one.
 */
export async function remember(db, fid, topics, now = Date.now()) {
  await db.batch([
    db.prepare('DELETE FROM phones WHERE fid = ?').bind(fid),
    ...topics.map((t) => db.prepare('INSERT INTO phones (fid, topic, seen) VALUES (?, ?, ?)').bind(fid, t, now)),
  ]);
}

/** [fids] hear nothing more (room alerts turned off, or gone from Firebase). */
export async function forget(db, fids) {
  if (fids.length === 0) return;
  await db.batch(fids.map((f) => db.prepare('DELETE FROM phones WHERE fid = ?').bind(f)));
}

/** Phones listening on any of [topics], most recently seen first. */
export async function phonesOn(db, topics, now = Date.now()) {
  if (topics.length === 0) return [];
  const marks = topics.map(() => '?').join(', ');
  const { results } = await db
    .prepare(
      `SELECT fid, MAX(seen) AS seen FROM phones WHERE topic IN (${marks}) AND seen > ? ` +
        `GROUP BY fid ORDER BY seen DESC LIMIT ${MAX_DIRECT}`,
    )
    .bind(...topics, now - KEEP_MS)
    .all();
  return results.map((r) => r.fid);
}

/** Drops phones not seen for [KEEP_MS]. */
export async function prune(db, now = Date.now()) {
  await db.prepare('DELETE FROM phones WHERE seen <= ?').bind(now - KEEP_MS).run();
}
