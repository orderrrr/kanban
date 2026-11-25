-- Decisions: questions agents ask the operator on a ticket, each with 2 to 6
-- options, open until the operator (or, for one an agent records, the agent)
-- decides it. "D-" || number is its ID.
--
-- A decision is open while `decided_at` is NULL. Then it has no answer, no
-- decider and no note. Once decided it has exactly one answer: an option
-- (`chosen`, its index from 0) or "Other" text (`other`). `decided_by_agent`
-- is the agent's name, or NULL when the operator decided.
CREATE TABLE decision (
  number           INTEGER PRIMARY KEY AUTOINCREMENT,
  ticket           INTEGER NOT NULL REFERENCES ticket(number) ON DELETE CASCADE,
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
-- The cascade from a removed ticket finds its decisions here.
CREATE INDEX decision_ticket ON decision (ticket);

-- A decision's options, in the order the agent gave them.
CREATE TABLE decision_option (
  decision INTEGER NOT NULL REFERENCES decision(number) ON DELETE CASCADE,
  option_index INTEGER NOT NULL CHECK (option_index BETWEEN 0 AND 5),
  label    TEXT NOT NULL,
  cost     TEXT NOT NULL,
  PRIMARY KEY (decision, option_index)
) WITHOUT ROWID;

-- One row per decision and per ticket at or above its ticket, and one for the
-- board (ancestor 0), with the decision's state, so the open or the decided
-- decisions under any ticket, or on the whole board, read in number order
-- from one index range.
CREATE TABLE decision_rollup (
  ancestor INTEGER NOT NULL,
  open     INTEGER NOT NULL CHECK (open IN (0, 1)),
  decision INTEGER NOT NULL REFERENCES decision(number) ON DELETE CASCADE,
  PRIMARY KEY (ancestor, open, decision)
) WITHOUT ROWID;
-- The cascade from a removed decision finds its roll-up rows here.
CREATE INDEX decision_rollup_decision ON decision_rollup (decision);

-- How many open and decided decisions are on each ticket and every ticket
-- below it, and on the board (ticket 0): the header's count, the pane's tabs
-- and each card's line, kept in the same transaction as the roll-up rows. A
-- missing row is 0. No foreign key, so ticket 0 can be the board: the store
-- deletes a removed ticket's rows itself.
CREATE TABLE decision_total (
  ticket INTEGER NOT NULL,
  open   INTEGER NOT NULL CHECK (open IN (0, 1)),
  count  INTEGER NOT NULL CHECK (count >= 0),
  PRIMARY KEY (ticket, open)
) WITHOUT ROWID;
