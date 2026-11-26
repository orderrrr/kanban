-- The search index: an FTS5 table of each ticket's name, ID and description
-- and each comment's text, split into trigrams (three characters at a time),
-- so a search finds part words. It holds the text folded to lower case by
-- `search_fold` (Unicode 16.0's simple lower case, search rule 2), not by
-- FTS5's own older table, so the tokenizer is case-sensitive and a query is
-- folded the same way. It is contentless: it keeps the trigrams only, and a
-- search reads the text itself from `ticket` and `comment`.
-- `contentless_delete` lets a row be deleted.
--
-- One row per ticket, its rowid the ticket's number, with the comment column
-- empty; one row per comment, its rowid the ticket's number × 2^27 plus the
-- comment's number, with the other columns empty. Numbers are at most
-- 99,999,999, under 2^27, so a comment's rowid is above every ticket's and
-- under 2^54, and reading rowids highest first gives the newest ticket first
-- and, within a ticket, its newest comment first.
--
-- `search_fold` is the server's own SQL function, so this migration runs only
-- on a connection the server set up: from any other program (the sqlite3
-- tool, a script) it fails with "no such function".
CREATE VIRTUAL TABLE ticket_search USING fts5(
  name, id, description, comment,
  tokenize = 'trigram case_sensitive 1', content = '', contentless_delete = 1
);
INSERT INTO ticket_search (rowid, name, id, description)
SELECT number, search_fold(name), search_fold('TL-' || number), search_fold(description)
FROM ticket;
INSERT INTO ticket_search (rowid, comment)
SELECT ticket * 134217728 + number, search_fold(text) FROM comment;
