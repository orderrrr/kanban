-- Removing a comment cascades to its roll-up rows, which SQLite finds by
-- `comment`. The primary key starts with `ancestor`, so without this index
-- each removed comment reads the whole roll-up table.
CREATE INDEX comment_rollup_comment ON comment_rollup (comment);
