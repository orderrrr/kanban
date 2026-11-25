-- How many tickets are below each ticket, at any depth, in each stage: the
-- progress on a card and on an open ticket's header. It is kept with every
-- create, stage change and remove, in the same transaction, up the trail, so
-- a read never counts a subtree. A missing row is 0. A board made before it
-- gets its totals from the tree: each ticket counts once, in its own stage,
-- for each ticket above it. The CHECKs refuse a count taken below zero, so
-- a lost or doubled decrease fails at once, and a stage past Done. A
-- ticket's rows go with it.
CREATE TABLE stage_total (
  ticket INTEGER NOT NULL REFERENCES ticket(number) ON DELETE CASCADE,
  stage  INTEGER NOT NULL CHECK (stage BETWEEN 0 AND 3),
  count  INTEGER NOT NULL CHECK (count >= 0),
  PRIMARY KEY (ticket, stage)
) WITHOUT ROWID;
-- A ticket has at most 31 tickets above it (the depth CHECK allows 32
-- levels), so the walk stops there: a damaged parent chain cannot make it
-- loop, and the counts check then finds the wrong totals.
WITH RECURSIVE trail(ancestor, stage, hops) AS (
  SELECT parent, stage, 1 FROM ticket WHERE parent IS NOT NULL
  UNION ALL
  SELECT ticket.parent, trail.stage, trail.hops + 1 FROM trail
  JOIN ticket ON ticket.number = trail.ancestor
  WHERE ticket.parent IS NOT NULL AND trail.hops < 31)
INSERT INTO stage_total (ticket, stage, count)
SELECT ancestor, stage, count(*) FROM trail GROUP BY ancestor, stage;
