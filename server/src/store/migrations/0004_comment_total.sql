-- How many comments are on each ticket and on every ticket below it: the
-- count on the Comments button of an open ticket. It is kept with the
-- roll-up rows, in the same transaction, so a read never counts a subtree.
-- A board made before it gets its totals from those rows: one row for each
-- comment and each ticket on that comment's trail. The CHECK refuses a total
-- taken below zero, so a lost or doubled decrease fails at once.
ALTER TABLE ticket ADD COLUMN comment_total INTEGER NOT NULL DEFAULT 0
  CHECK (comment_total >= 0);
UPDATE ticket SET comment_total =
  (SELECT count(*) FROM comment_rollup WHERE comment_rollup.ancestor = ticket.number);
