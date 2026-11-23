-- The first schema: tickets, the counts kept beside them, and comments. The
-- design, section 3, gives the reasons.

-- A ticket's number is its ID without "TL-". AUTOINCREMENT never gives a
-- number twice, even after a ticket is removed.
-- - `parent` is null at the top level. It has no ON DELETE action: a ticket with
--   sub-tickets cannot be removed (the API's `has_sub_tickets`).
-- - `depth` is 1 at the top level, up to the board's nesting limit of 32. A
--   ticket never moves to another parent, so its depth is stored when it is made.
-- - `stage` is 0 backlog, 1 todo, 2 in_progress or 3 done.
-- - `rank` is its position key: byte order is board order among the tickets
--   with the same parent and stage.
-- - `start_date` and `due_date` are `YYYY-MM-DD`, both or neither.
-- - `comment_count` counts the comments on this ticket itself, kept by each
--   change so a card's count needs no counting.
-- - `created_at` and `updated_at` are UTC, as `Date.toISOString` gives.
CREATE TABLE ticket (
  number        INTEGER PRIMARY KEY AUTOINCREMENT,
  parent        INTEGER REFERENCES ticket(number),
  depth         INTEGER NOT NULL CHECK (depth BETWEEN 1 AND 32),
  stage         INTEGER NOT NULL CHECK (stage BETWEEN 0 AND 3),
  rank          TEXT NOT NULL,
  name          TEXT NOT NULL,
  start_date    TEXT,
  due_date      TEXT,
  description   TEXT NOT NULL DEFAULT '',
  comment_count INTEGER NOT NULL DEFAULT 0,
  created_at    TEXT NOT NULL,
  updated_at    TEXT NOT NULL,
  CHECK ((start_date IS NULL) = (due_date IS NULL))
);
-- One place per position. 0 stands for the top level, so top-level tickets are
-- unique among themselves too (NULLs are never equal in a unique index).
CREATE UNIQUE INDEX ticket_place ON ticket (coalesce(parent, 0), stage, rank);
-- Finds a ticket's sub-tickets, for the check before a ticket is removed and for
-- the foreign key on `parent`.
CREATE INDEX ticket_parent ON ticket (parent);

-- How many tickets sit directly under each parent (0 for the top level) in each
-- stage: the column counts and every card's progress, without counting rows.
CREATE TABLE stage_count (
  parent INTEGER NOT NULL,
  stage  INTEGER NOT NULL,
  count  INTEGER NOT NULL,
  PRIMARY KEY (parent, stage)
) WITHOUT ROWID;

-- A comment's number is its ID without "C-". `at` is UTC, as
-- `Date.toISOString` gives. Removing a ticket removes its comments.
CREATE TABLE comment (
  number INTEGER PRIMARY KEY AUTOINCREMENT,
  ticket INTEGER NOT NULL REFERENCES ticket(number) ON DELETE CASCADE,
  text   TEXT NOT NULL,
  at     TEXT NOT NULL
);
CREATE INDEX comment_ticket ON comment (ticket);

-- One row for each comment and each ticket from the commented one up to the
-- top, so the comments rolled up under any ticket read newest first from one
-- index range.
CREATE TABLE comment_rollup (
  ancestor INTEGER NOT NULL REFERENCES ticket(number) ON DELETE CASCADE,
  comment  INTEGER NOT NULL REFERENCES comment(number) ON DELETE CASCADE,
  PRIMARY KEY (ancestor, comment)
) WITHOUT ROWID;

-- The board's totals in one row, for the limits.
CREATE TABLE totals (
  one      INTEGER PRIMARY KEY CHECK (one = 1),
  tickets  INTEGER NOT NULL,
  comments INTEGER NOT NULL
);
INSERT INTO totals VALUES (1, 0, 0);
