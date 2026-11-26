-- A ticket's colour, which tints its card: the number of one of the six
-- colours (`board.Colour`), or NULL for none. Every ticket starts with none.
-- IN, not BETWEEN, so a fraction such as 2.5 is refused too.
ALTER TABLE ticket ADD COLUMN colour INTEGER CHECK (colour IN (0, 1, 2, 3, 4, 5));
