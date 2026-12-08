-- Phones listening for room alerts, by the network topics they've seen
-- (src/store.js). A phone's Firebase Installation ID and keyed hashes of
-- network addresses: never an address itself.
CREATE TABLE IF NOT EXISTS phones (
  fid TEXT NOT NULL,
  topic TEXT NOT NULL,
  seen INTEGER NOT NULL,
  PRIMARY KEY (fid, topic)
);
CREATE INDEX IF NOT EXISTS phones_by_topic ON phones (topic, seen);
