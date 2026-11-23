-- How many times each column was re-keyed. A cursor holds the count from when
-- its page was read: while the count is the same, every key the cursor saw is
-- still in place, so the next page starts after the cursor's own key.
ALTER TABLE stage_count ADD COLUMN rekey_count INTEGER NOT NULL DEFAULT 0;
