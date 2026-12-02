-- A decision may be on the board itself, with no ticket: `ticket` is NULL
-- then. Its one roll-up row is the board's (ancestor 0), as every decision
-- already has, so the roll-up tables do not change.
--
-- SQLite cannot drop a NOT NULL in place, so the table is rebuilt the way
-- SQLite's ALTER TABLE page gives. `decision_option` and `decision_rollup`
-- reference `decision` with ON DELETE CASCADE, so with foreign keys on, the
-- drop below would delete every decision first and their options and roll-up
-- rows with them: this migration runs with foreign keys off, and the migrator
-- checks every reference before the commit. Those two tables keep their text
-- `REFERENCES decision(number)`, which then names the rebuilt table.
--
-- The sequence carries over, as the copied rows hold only the highest number
-- still on the board, not the highest ever given, and AUTOINCREMENT never
-- gives a number twice. The rename moves the sequence row with the table.
-- The drop takes migration 8's two triggers and the index, made again here.
CREATE TABLE decision_rebuilt (
  number           INTEGER PRIMARY KEY AUTOINCREMENT,
  -- NULL on the board.
  ticket           INTEGER REFERENCES ticket(number) ON DELETE CASCADE,
  question         TEXT NOT NULL,
  -- How many `decision_option` rows it has, so a read knows when its options
  -- end and the CHECKs below can bound `recommended` and `chosen`.
  option_count     INTEGER NOT NULL CHECK (option_count BETWEEN 2 AND 6),
  recommended      INTEGER NOT NULL,
  asked_by         TEXT NOT NULL,
  asked_at         TEXT NOT NULL,
  decided_at       TEXT,
  chosen           INTEGER,
  other            TEXT,
  decided_by_agent TEXT,
  note             TEXT NOT NULL DEFAULT '',
  CHECK (recommended >= 0),
  CHECK (recommended < option_count),
  CHECK (chosen IS NULL OR chosen >= 0),
  CHECK (chosen IS NULL OR chosen < option_count),
  CHECK (CASE WHEN decided_at IS NULL
    THEN chosen IS NULL AND other IS NULL AND decided_by_agent IS NULL AND note = ''
    ELSE (chosen IS NULL) <> (other IS NULL) END)
);
INSERT INTO decision_rebuilt (number, ticket, question, option_count, recommended,
  asked_by, asked_at, decided_at, chosen, other, decided_by_agent, note)
SELECT number, ticket, question, option_count, recommended,
  asked_by, asked_at, decided_at, chosen, other, decided_by_agent, note
FROM decision;
DELETE FROM sqlite_sequence WHERE name = 'decision_rebuilt';
INSERT INTO sqlite_sequence (name, seq)
SELECT 'decision_rebuilt', seq FROM sqlite_sequence WHERE name = 'decision';
DROP TABLE decision;
ALTER TABLE decision_rebuilt RENAME TO decision;

-- The cascade from a removed ticket finds its decisions here.
CREATE INDEX decision_ticket ON decision (ticket);
CREATE TRIGGER decision__option_count_integer_insert BEFORE INSERT ON decision
WHEN typeof(NEW.option_count) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'decision.option_count is a whole number'); END;
CREATE TRIGGER decision__option_count_integer_update BEFORE UPDATE OF option_count ON decision
WHEN typeof(NEW.option_count) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'decision.option_count is a whole number'); END;
