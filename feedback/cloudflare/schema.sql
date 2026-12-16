CREATE TABLE IF NOT EXISTS inbox (
  number INTEGER PRIMARY KEY, digest TEXT NOT NULL UNIQUE,
  created INTEGER NOT NULL, bucket TEXT NOT NULL, ready INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS inbox_time ON inbox(created);
CREATE INDEX IF NOT EXISTS inbox_sender ON inbox(bucket,created);
CREATE INDEX IF NOT EXISTS inbox_status ON inbox(ready,created);
