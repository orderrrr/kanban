//! One decision as the decision changes return it and the decision reads give
//! it: its question, its options, who asked and when, and its state.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const migrations = @import("migrations.zig");
const row = @import("row.zig");
const time = @import("time.zig");
const Text = @import("Text.zig").Text;

number: u32,
place: Place,
question: Text(board.limits.question_bytes_max),
/// The first `option_count` are the decision's options, in the order asked.
options: [board.limits.decision_option_count_max]Option,
option_count: u8,
/// The recommended option's index, from 0.
recommended: u8,
/// The agent that asked.
asked_by: Text(board.limits.name_bytes_max),
asked_at: time.Time,
state: State,

/// Where a decision is: on the board itself, or on a ticket.
pub const Place = union(enum) {
    board,
    ticket: TicketPlace,

    /// The ticket's number, or null on the board.
    pub fn ticket_number(place: *const Place) ?u32 {
        return switch (place.*) {
            .board => null,
            .ticket => |*ticket| number: {
                std.debug.assert(ticket.number >= 1);
                std.debug.assert(ticket.number <= board.limits.generated_number_max);
                break :number ticket.number;
            },
        };
    }
};

/// The ticket a decision is on, and its name.
pub const TicketPlace = struct {
    number: u32,
    name: Text(board.limits.name_bytes_max),
};

/// One option of a decision.
pub const Option = struct {
    label: Text(board.limits.option_label_bytes_max),
    cost: Text(board.limits.option_cost_bytes_max),
};

/// Open, or decided: then it has an answer, who decided and when, and a note.
pub const State = union(board.decision.State) {
    open,
    decided: Decided,
};

/// How a decision was decided.
pub const Decided = struct {
    answer: Answer,
    by: By,
    at: time.Time,
    /// May be empty.
    note: Text(board.limits.decision_note_bytes_max),

    /// Fills `decided` from columns 7 to 11 of a decided decision's row, whose
    /// decision has `option_count` options.
    fn read(
        decided: *Decided,
        statement: *const sqlite.Statement,
        option_count: u8,
    ) error{Corrupt}!void {
        std.debug.assert(option_count >= board.limits.decision_option_count_min);
        std.debug.assert(option_count <= board.limits.decision_option_count_max);
        decided.at = try row.timestamp(statement, 7);
        const chosen_null = statement.column_type(8) == .null;
        const other_null = statement.column_type(9) == .null;
        if (chosen_null == other_null) return error.Corrupt;
        if (chosen_null) {
            decided.answer = .{ .other = undefined };
            try decided.answer.other.read(statement, 9, board.text.clean_other_answer);
        } else {
            decided.answer = .{ .option_index = try option_index(statement, 8, option_count) };
            std.debug.assert(decided.answer.option_index < option_count);
        }
        if (statement.column_type(10) == .null) {
            decided.by = .operator;
        } else {
            decided.by = .{ .agent = undefined };
            try decided.by.agent.read(statement, 10, board.text.clean_name);
        }
        try decided.note.read(statement, 11, board.text.clean_decision_note);
    }
};

/// The answer as stored: an option's index, or "Other" text.
pub const Answer = union(enum) {
    option_index: u8,
    other: Text(board.limits.other_answer_bytes_max),
};

/// Who decided: the operator, or an agent by its name.
pub const By = union(enum) {
    operator,
    agent: Text(board.limits.name_bytes_max),
};

/// The names of the `decision` columns `read` takes, in its order. The name
/// of the decision's ticket follows them.
const column_names = [_][]const u8{
    "number",   "ticket",     "question", "option_count", "recommended",      "asked_by",
    "asked_at", "decided_at", "chosen",   "other",        "decided_by_agent", "note",
};
/// What `read` takes, in its order: the decision's columns, then its ticket's
/// name, for a `SELECT` that joins `decision` to its `ticket` as `select`
/// does: a left join, as a decision on the board has no ticket.
pub const columns = columns_list("decision.") ++ ", ticket.name";
/// The join that gives each decision its ticket's name, or none on the board.
pub const ticket_join = "LEFT JOIN ticket ON ticket.number = decision.ticket ";
/// A read of decisions with their tickets' names; a `WHERE` follows.
pub const select = "SELECT " ++ columns ++ " FROM decision " ++ ticket_join;
/// How many columns `read` takes: the decision's, then the ticket's name.
pub const column_count: u16 = column_names.len + 1;
/// The columns `read_options` takes, in its order, for a `SELECT` of one
/// decision's `decision_option` rows in the order of `option_index`.
pub const option_columns = "option_index, label, cost";

const Decision = @This();

comptime {
    // `read` and `Decided.read` take the columns by number, so the numbers
    // they branch on name these columns.
    std.debug.assert(column_count == 13);
    std.debug.assert(std.mem.eql(u8, column_names[3], "option_count"));
    std.debug.assert(std.mem.eql(u8, column_names[7], "decided_at"));
    std.debug.assert(std.mem.eql(u8, column_names[8], "chosen"));
    std.debug.assert(std.mem.eql(u8, column_names[9], "other"));
    std.debug.assert(std.mem.eql(u8, column_names[10], "decided_by_agent"));
    std.debug.assert(std.mem.eql(u8, column_names[11], "note"));
    std.debug.assert(std.mem.endsWith(u8, columns, ", ticket.name"));
}

/// `column_names`, each after `prefix`, joined with commas.
fn columns_list(comptime prefix: []const u8) []const u8 {
    comptime {
        var list: []const u8 = "";
        for (column_names, 0..) |name, index| {
            if (index >= 1) list = list ++ ", ";
            list = list ++ prefix ++ name;
        }
        return list;
    }
}

/// Fills `decision`, all but its options, from the current row of
/// `statement`, a `SELECT` of `columns`, as `select` gives. The options follow with
/// `read_options`. A row the store could not have written is `Corrupt`.
pub fn read(decision: *Decision, statement: *const sqlite.Statement) error{Corrupt}!void {
    decision.number = try row.number(statement, 0);
    try decision.place_read(statement);
    try decision.question.read(statement, 2, board.text.clean_question);
    const option_count = try row.integer(statement, 3);
    if (option_count < board.limits.decision_option_count_min) return error.Corrupt;
    if (option_count > board.limits.decision_option_count_max) return error.Corrupt;
    decision.option_count = @intCast(option_count);
    decision.recommended = try option_index(statement, 4, decision.option_count);
    try decision.asked_by.read(statement, 5, board.text.clean_name);
    decision.asked_at = try row.timestamp(statement, 6);
    if (statement.column_type(7) == .null) {
        // Open: no part of an answer.
        for ([_]u16{ 8, 9, 10 }) |column| {
            if (statement.column_type(column) != .null) return error.Corrupt;
        }
        if ((try row.text(statement, 11)).len != 0) return error.Corrupt;
        decision.state = .open;
    } else {
        decision.state = .{ .decided = undefined };
        try decision.state.decided.read(statement, decision.option_count);
    }
    std.debug.assert(decision.option_count >= board.limits.decision_option_count_min);
    std.debug.assert(decision.option_count <= board.limits.decision_option_count_max);
    std.debug.assert(decision.recommended < decision.option_count);
}

/// Fills `decision.place` from columns 1 (the ticket) and 12 (its name): no
/// ticket is the board, with no name. A ticket number with no name is a
/// ticket not on the board, which the left join leaves without one.
fn place_read(decision: *Decision, statement: *const sqlite.Statement) error{Corrupt}!void {
    const name_null = statement.column_type(12) == .null;
    if (statement.column_type(1) == .null) {
        // The join matches no ticket to a null number, whatever the file holds.
        std.debug.assert(name_null);
        decision.place = .board;
        return;
    }
    if (name_null) return error.Corrupt;
    decision.place = .{ .ticket = .{ .number = try row.number(statement, 1), .name = undefined } };
    try decision.place.ticket.name.read(statement, 12, board.text.clean_name);
    std.debug.assert(decision.place.ticket.number >= 1);
}

/// An option's index in `column`: 0 to one below `option_count`.
fn option_index(
    statement: *const sqlite.Statement,
    column: u16,
    option_count: u8,
) error{Corrupt}!u8 {
    std.debug.assert(option_count >= board.limits.decision_option_count_min);
    std.debug.assert(option_count <= board.limits.decision_option_count_max);
    const index = try row.integer(statement, column);
    if (index < 0) return error.Corrupt;
    if (index >= option_count) return error.Corrupt;
    const found: u8 = @intCast(index);
    std.debug.assert(found < option_count);
    return found;
}

/// Fills the decision's options from `statement`, a `SELECT` of
/// `option_columns` for this decision only, in the order of `option_index`, which it
/// steps to its end. Fewer or more rows than `option_count`, a row at another
/// index, or text the store could not have written, is `Corrupt`.
pub fn read_options(
    decision: *Decision,
    statement: *sqlite.Statement,
) (sqlite.Error || error{Corrupt})!void {
    std.debug.assert(decision.option_count >= board.limits.decision_option_count_min);
    std.debug.assert(decision.option_count <= board.limits.decision_option_count_max);
    for (decision.options[0..decision.option_count], 0..) |*option, index| {
        if (try statement.step() == .done) return error.Corrupt;
        if (try row.integer(statement, 0) != index) return error.Corrupt;
        try option.label.read(statement, 1, board.text.clean_option_label);
        try option.cost.read(statement, 2, board.text.clean_option_cost);
    }
    if (try statement.step() != .done) return error.Corrupt;
}

/// The decision's options.
pub fn options_slice(decision: *const Decision) []const Option {
    std.debug.assert(decision.option_count >= board.limits.decision_option_count_min);
    std.debug.assert(decision.option_count <= board.limits.decision_option_count_max);
    return decision.options[0..decision.option_count];
}

/// The `decision` columns a test row fills, in the order of its `VALUES`.
const test_insert = "INSERT INTO decision (" ++ columns_list("") ++ ") VALUES ";

/// A board with tickets 1 and 2, for the tests.
fn test_board(database: *sqlite.Database) !void {
    try migrations.test_schema_make(database);
    try database.exec(
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\VALUES (1, NULL, 1, 0, 'V', 'Login', 't', 't'), (2, 1, 2, 0, 'V', 'Form', 't', 't');
    );
}

/// Reads the one decision in `database`, with its options.
fn test_read(database: *sqlite.Database, decision: *Decision) !void {
    var rows = try database.prepare(select);
    defer rows.finalize();
    try std.testing.expectEqual(.row, try rows.step());
    try decision.read(&rows);
    var options = try database.prepare(
        "SELECT " ++ option_columns ++ " FROM decision_option ORDER BY option_index",
    );
    defer options.finalize();
    try decision.read_options(&options);
}

test "an open decision reads back with its options" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_board(&database);
    try database.exec(test_insert ++
        \\(3, 2, 'Where should the board go?', 2, 1, 'work-server',
        \\ '2026-11-25T09:12:00.000Z', NULL, NULL, NULL, NULL, '');
        \\INSERT INTO decision_option (decision, option_index, label, cost) VALUES
        \\  (3, 0, 'Default folder', 'Needs 15 GB.'), (3, 1, 'Another disk', 'Slower.');
    );
    var decision: Decision = undefined;
    try test_read(&database, &decision);
    try std.testing.expectEqual(3, decision.number);
    try std.testing.expectEqual(2, decision.place.ticket.number);
    try std.testing.expectEqualStrings("Form", decision.place.ticket.name.slice());
    try std.testing.expectEqualStrings("Where should the board go?", decision.question.slice());
    try std.testing.expectEqual(2, decision.options_slice().len);
    try std.testing.expectEqualStrings("Another disk", decision.options[1].label.slice());
    try std.testing.expectEqualStrings("Slower.", decision.options[1].cost.slice());
    try std.testing.expectEqual(1, decision.recommended);
    try std.testing.expectEqualStrings("work-server", decision.asked_by.slice());
    try std.testing.expectEqualStrings("2026-11-25T09:12:00.000Z", &decision.asked_at);
    try std.testing.expect(decision.state == .open);
}

test "a decided decision reads back with its answer, who and note" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_board(&database);
    try database.exec(test_insert ++
        \\(1, 1, 'Q', 2, 0, 'work-server', '2026-11-25T09:12:00.000Z',
        \\ '2026-11-25T09:41:00.000Z', 1, NULL, NULL, '');
        \\INSERT INTO decision_option (decision, option_index, label, cost) VALUES
        \\  (1, 0, 'A', 'Cost A'), (1, 1, 'B', 'Cost B');
    );
    var decision: Decision = undefined;
    try test_read(&database, &decision);
    const by_operator = decision.state.decided;
    try std.testing.expectEqual(1, by_operator.answer.option_index);
    try std.testing.expect(by_operator.by == .operator);
    try std.testing.expectEqualStrings("2026-11-25T09:41:00.000Z", &by_operator.at);
    try std.testing.expectEqualStrings("", by_operator.note.slice());

    try database.exec("DELETE FROM decision; DELETE FROM decision_option");
    try database.exec(test_insert ++
        \\(1, 1, 'Q', 2, 0, 'work-server', '2026-11-25T09:12:00.000Z',
        \\ '2026-11-25T09:41:00.000Z', NULL, 'Neither' || char(10) || 'for now',
        \\ 'work-kanban', 'Chosen for speed.');
        \\INSERT INTO decision_option (decision, option_index, label, cost) VALUES
        \\  (1, 0, 'A', 'Cost A'), (1, 1, 'B', 'Cost B');
    );
    try test_read(&database, &decision);
    const by_agent = decision.state.decided;
    try std.testing.expectEqualStrings("Neither\nfor now", by_agent.answer.other.slice());
    try std.testing.expectEqualStrings("work-kanban", by_agent.by.agent.slice());
    try std.testing.expectEqualStrings("Chosen for speed.", by_agent.note.slice());
}

// A decision with no ticket is on the board, and reads back with no ticket
// name.
test "a decision on no ticket reads back as on the board" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_board(&database);
    try database.exec(test_insert ++
        \\(1, NULL, 'Where?', 2, 0, 'work-server', '2026-11-25T09:12:00.000Z',
        \\ NULL, NULL, NULL, NULL, '');
        \\INSERT INTO decision_option (decision, option_index, label, cost) VALUES
        \\  (1, 0, 'Here', 'None.'), (1, 1, 'There', 'Some.');
    );
    var decision: Decision = undefined;
    try test_read(&database, &decision);
    try std.testing.expect(decision.place == .board);
    try std.testing.expectEqualStrings("Where?", decision.question.slice());
}

// Each row breaks one thing the store keeps to, one row at a time. The
// checks of migration 6 are off: another program might write any of these.
// A ticket number with no ticket is among them: the join finds no name.
test "a decision row the store could not have written is Corrupt" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_board(&database);
    try database.exec("PRAGMA ignore_check_constraints = ON");
    const at = "'2026-11-25T09:12:00.000Z'";
    const damaged = [_][:0]const u8{
        "(0, 1, 'Q', 2, 0, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, '', 2, 0, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, ' Q', 2, 0, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, printf('%.501c', 'x'), 2, 0, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, 'Q', 1, 0, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, 'Q', 7, 0, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, 'Q', 2, 2, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, 'Q', 2, -1, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, 'Q', 2, 0.5, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, 'Q', 2, 0, '', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, 'Q', 2, 0, printf('%.33c', 'x'), " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
        "(1, 1, 'Q', 2, 0, 'a', '2026-11-25', NULL, NULL, NULL, NULL, '')",
        // Open, with a part of an answer.
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", NULL, 0, NULL, NULL, '')",
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", NULL, NULL, 'x', NULL, '')",
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", NULL, NULL, NULL, 'a', '')",
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, 'x')",
        // Decided, with no answer, both kinds, or a bad one of each part.
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", " ++ at ++ ", NULL, NULL, NULL, '')",
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", " ++ at ++ ", 0, 'x', NULL, '')",
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", " ++ at ++ ", 2, NULL, NULL, '')",
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", " ++ at ++ ", NULL, ' x', NULL, '')",
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", " ++ at ++ ", NULL, '', NULL, '')",
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", " ++ at ++ ", 0, NULL, '', '')",
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", " ++ at ++ ", 0, NULL, NULL, ' x')",
        "(1, 1, 'Q', 2, 0, 'a', " ++ at ++ ", 'soon', 0, NULL, NULL, '')",
        // On a ticket that is not on the board.
        "(1, 9, 'Q', 2, 0, 'a', " ++ at ++ ", NULL, NULL, NULL, NULL, '')",
    };
    for (damaged) |values| {
        try database.exec("DELETE FROM decision");
        var insert_buffer: [512]u8 = undefined;
        const insert = try std.fmt.bufPrintSentinel(&insert_buffer, "{s}{s}", .{
            test_insert,
            values,
        }, 0);
        try database.exec(insert);
        var rows = try database.prepare(select);
        defer rows.finalize();

        var decision: Decision = undefined;
        try std.testing.expectEqual(.row, try rows.step());
        std.testing.expectError(error.Corrupt, decision.read(&rows)) catch |failure| {
            std.debug.print("not refused: {s}\n", .{values});
            return failure;
        };
    }
}

// Two options are wanted. Rows missing one, with one more, at the wrong index,
// or with a blank, padded or too long label or cost, are `Corrupt`.
test "decision option rows the store could not have written are Corrupt" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_board(&database);
    try database.exec("PRAGMA ignore_check_constraints = ON");
    try database.exec(test_insert ++
        \\(1, 1, 'Q', 2, 0, 'a', '2026-11-25T09:12:00.000Z', NULL, NULL, NULL, NULL, '');
    );
    const damaged = [_][:0]const u8{
        "(1, 0, 'L', 'C')",
        "(1, 0, 'L', 'C'), (1, 1, 'M', 'C'), (1, 2, 'N', 'C')",
        "(1, 0, 'L', 'C'), (1, 2, 'M', 'C')",
        "(1, 0, '', 'C'), (1, 1, 'M', 'C')",
        "(1, 0, 'L ', 'C'), (1, 1, 'M', 'C')",
        "(1, 0, printf('%.101c', 'x'), 'C'), (1, 1, 'M', 'C')",
        "(1, 0, 'L', ''), (1, 1, 'M', 'C')",
        "(1, 0, 'L', printf('%.201c', 'x')), (1, 1, 'M', 'C')",
        "(1, 0, x'41', 'C'), (1, 1, 'M', 'C')",
    };
    for (damaged) |values| {
        try database.exec("DELETE FROM decision_option");
        var insert_buffer: [256]u8 = undefined;
        const insert = try std.fmt.bufPrintSentinel(
            &insert_buffer,
            "INSERT INTO decision_option (decision, option_index, label, cost) VALUES {s}",
            .{values},
            0,
        );
        try database.exec(insert);
        var decision: Decision = undefined;
        std.testing.expectError(error.Corrupt, test_read(&database, &decision)) catch |failure| {
            std.debug.print("not refused: {s}\n", .{values});
            return failure;
        };
    }
}

// Every text at its limit in 4-byte characters fills its whole buffer; a
// shorter row read into the same decision then leaves no byte of the longer
// one behind.
test "a decision's longest texts fill their buffers, and a buffer used again is clean" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_board(&database);
    const longest = "replace(hex(zeroblob({d})), '00', '😀')";
    var insert_buffer: [1024]u8 = undefined;
    const insert = try std.fmt.bufPrintSentinel(&insert_buffer, test_insert ++
        "(1, 1, " ++ longest ++ ", 6, 0, " ++ longest ++ ", '2026-11-25T09:12:00.000Z', " ++
        "'2026-11-25T09:41:00.000Z', NULL, " ++ longest ++ ", " ++ longest ++ ", " ++
        longest ++ ")", .{
        board.limits.question_chars_max,
        board.limits.name_chars_max,
        board.limits.other_answer_chars_max,
        board.limits.name_chars_max,
        board.limits.decision_note_chars_max,
    }, 0);
    try database.exec(insert);
    for (0..board.limits.decision_option_count_max) |index| {
        const option = try std.fmt.bufPrintSentinel(
            &insert_buffer,
            "INSERT INTO decision_option (decision, option_index, label, cost) VALUES (1, {d}, " ++
                longest ++ ", " ++ longest ++ ")",
            .{ index, board.limits.option_label_chars_max, board.limits.option_cost_chars_max },
            0,
        );
        try database.exec(option);
    }
    var decision: Decision = undefined;
    try test_read(&database, &decision);
    try std.testing.expectEqual(board.limits.question_bytes_max, decision.question.slice().len);
    try std.testing.expectEqual(board.limits.name_bytes_max, decision.asked_by.slice().len);
    const decided = decision.state.decided;
    const other = decided.answer.other.slice();
    try std.testing.expectEqual(board.limits.other_answer_bytes_max, other.len);
    try std.testing.expectEqual(board.limits.name_bytes_max, decided.by.agent.slice().len);
    try std.testing.expectEqual(board.limits.decision_note_bytes_max, decided.note.slice().len);
    for (decision.options_slice()) |option| {
        try std.testing.expectEqual(board.limits.option_label_bytes_max, option.label.slice().len);
        try std.testing.expectEqual(board.limits.option_cost_bytes_max, option.cost.slice().len);
    }

    try database.exec("DELETE FROM decision; DELETE FROM decision_option");
    try database.exec(test_insert ++
        \\(1, 1, 'Q', 2, 0, 'a', '2026-11-25T09:12:00.000Z',
        \\ '2026-11-25T09:41:00.000Z', NULL, 'x', 'b', 'n');
        \\INSERT INTO decision_option (decision, option_index, label, cost) VALUES
        \\  (1, 0, 'L', 'C'), (1, 1, 'M', 'C');
    );
    try test_read(&database, &decision);
    const shorter = decision.state.decided;
    try std.testing.expect(std.mem.allEqual(u8, decision.question.buffer[1..], 0));
    try std.testing.expect(std.mem.allEqual(u8, decision.asked_by.buffer[1..], 0));
    try std.testing.expect(std.mem.allEqual(u8, shorter.answer.other.buffer[1..], 0));
    try std.testing.expect(std.mem.allEqual(u8, shorter.by.agent.buffer[1..], 0));
    try std.testing.expect(std.mem.allEqual(u8, shorter.note.buffer[1..], 0));
    for (decision.options_slice()) |option| {
        try std.testing.expect(std.mem.allEqual(u8, option.label.buffer[1..], 0));
        try std.testing.expect(std.mem.allEqual(u8, option.cost.buffer[1..], 0));
    }
}
