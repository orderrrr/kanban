-- Turns FTS5's automatic merge off for the search index (migration 9), so a
-- change no longer merges the index's segments inside its own commit, which
-- took about 25 ms a merge on the full board. FTS5 keeps the setting in the
-- index's own `ticket_search_config` table. FTS5 still merges a level that
-- reaches 16 segments (its crisis merge) inside the commit that fills it.
INSERT INTO ticket_search (ticket_search, rank) VALUES ('automerge', 0);
