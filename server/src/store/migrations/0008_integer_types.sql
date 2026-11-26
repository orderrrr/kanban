-- Whole numbers only in the columns whose CHECK is a range. SQLite
-- keeps 2.5 as REAL in an INTEGER column, and 2.5 BETWEEN 0 AND 3 is true, so
-- the range CHECKs of migrations 1, 5 and 6 let a fraction through. Those
-- CHECKs cannot change without rebuilding their tables, which the foreign
-- keys make unsafe here, so these triggers add the type and the CHECKs keep
-- the range. Each fires only on an insert, or on an update of its column.
-- A name is <table>__<column>_integer_<event>: two underscores end the table.
-- The columns are NOT NULL, so `typeof` is never 'null' in a row that passes.
CREATE TRIGGER ticket__depth_integer_insert BEFORE INSERT ON ticket
WHEN typeof(NEW.depth) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'ticket.depth is a whole number'); END;
CREATE TRIGGER ticket__depth_integer_update BEFORE UPDATE OF depth ON ticket
WHEN typeof(NEW.depth) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'ticket.depth is a whole number'); END;

CREATE TRIGGER ticket__stage_integer_insert BEFORE INSERT ON ticket
WHEN typeof(NEW.stage) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'ticket.stage is a whole number'); END;
CREATE TRIGGER ticket__stage_integer_update BEFORE UPDATE OF stage ON ticket
WHEN typeof(NEW.stage) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'ticket.stage is a whole number'); END;

CREATE TRIGGER stage_total__stage_integer_insert BEFORE INSERT ON stage_total
WHEN typeof(NEW.stage) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'stage_total.stage is a whole number'); END;
CREATE TRIGGER stage_total__stage_integer_update BEFORE UPDATE OF stage ON stage_total
WHEN typeof(NEW.stage) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'stage_total.stage is a whole number'); END;

CREATE TRIGGER decision__option_count_integer_insert BEFORE INSERT ON decision
WHEN typeof(NEW.option_count) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'decision.option_count is a whole number'); END;
CREATE TRIGGER decision__option_count_integer_update BEFORE UPDATE OF option_count ON decision
WHEN typeof(NEW.option_count) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'decision.option_count is a whole number'); END;

CREATE TRIGGER decision_option__option_index_integer_insert BEFORE INSERT ON decision_option
WHEN typeof(NEW.option_index) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'decision_option.option_index is a whole number'); END;
CREATE TRIGGER decision_option__option_index_integer_update
BEFORE UPDATE OF option_index ON decision_option
WHEN typeof(NEW.option_index) <> 'integer'
BEGIN SELECT RAISE(ABORT, 'decision_option.option_index is a whole number'); END;
