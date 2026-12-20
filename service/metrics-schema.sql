-- Separate metrics database only. No links to account or journal tables.
CREATE TABLE IF NOT EXISTS totals (
  day INTEGER NOT NULL, channel TEXT NOT NULL, build INTEGER NOT NULL,
  batches INTEGER NOT NULL, counts TEXT NOT NULL CHECK(json_valid(counts)),
  PRIMARY KEY(day,channel,build)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS receipts (
  batch TEXT PRIMARY KEY, day INTEGER NOT NULL, attempt TEXT NOT NULL
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS receipt_day ON receipts(day);
