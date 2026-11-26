-- Keeps the search index (migration 9) to the board's text: each change that
-- adds, changes or removes a ticket's name or description or a comment changes
-- its row in `ticket_search` in the same transaction. A change that keeps the
-- text, such as a move or a colour, fires none of these. A ticket's comments
-- go with it by their foreign key's cascade, which fires the comment trigger.
-- The rowids are migration 9's: a ticket's number, and a comment's ticket
-- number × 2^27 plus its own. A name is ticket_search__<table>_<event>.
--
-- The triggers call `search_fold`, the server's own SQL function, so a write
-- of a ticket or comment from any other program (the sqlite3 tool, a script)
-- fails with "no such function".
CREATE TRIGGER ticket_search__ticket_insert AFTER INSERT ON ticket
BEGIN
  INSERT INTO ticket_search (rowid, name, id, description)
  VALUES (NEW.number, search_fold(NEW.name), search_fold('TL-' || NEW.number),
    search_fold(NEW.description));
END;
CREATE TRIGGER ticket_search__ticket_update AFTER UPDATE OF name, description ON ticket
BEGIN
  DELETE FROM ticket_search WHERE rowid = OLD.number;
  INSERT INTO ticket_search (rowid, name, id, description)
  VALUES (NEW.number, search_fold(NEW.name), search_fold('TL-' || NEW.number),
    search_fold(NEW.description));
END;
CREATE TRIGGER ticket_search__ticket_delete AFTER DELETE ON ticket
BEGIN
  DELETE FROM ticket_search WHERE rowid = OLD.number;
END;
CREATE TRIGGER ticket_search__comment_insert AFTER INSERT ON comment
BEGIN
  INSERT INTO ticket_search (rowid, comment)
  VALUES (NEW.ticket * 134217728 + NEW.number, search_fold(NEW.text));
END;
CREATE TRIGGER ticket_search__comment_delete AFTER DELETE ON comment
BEGIN
  DELETE FROM ticket_search WHERE rowid = OLD.ticket * 134217728 + OLD.number;
END;
