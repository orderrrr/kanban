//! The decisions: questions agents ask the operator on a ticket or on the
//! board. The changes each run in one transaction on the writer: their checks
//! in the order of `board.refusal.order`, then their writes, then the commit,
//! or nothing at all. The reads each run in one read transaction.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const Store = @import("Store.zig");
const Connection = @import("Connection.zig");
const Decision = @import("Decision.zig");
const Statements = @import("Statements.zig");
const lookup = @import("lookup.zig");
const row = @import("row.zig");
const time = @import("time.zig");
const tickets = @import("tickets.zig");
const Ticket = @import("Ticket.zig");
const levels = @import("levels.zig");
const testing = @import("testing.zig");

/// What an agent gives to ask the operator a question on a ticket or on the
/// board: the texts as given, which `ask` cleans.
pub const Ask = struct {
    place: AskPlace,
    question: []const u8,
    /// Each option's label and cost as given; exactly one is recommended.
    options: []const board.decision.Option,
    /// The asking agent's name.
    asked_by: []const u8,
};

/// Where a question is asked: on the board itself, or on a ticket by its
/// number.
pub const AskPlace = union(enum) {
    board,
    ticket: u32,

    /// On ticket `number`, or on the board when it is null.
    pub fn of(number: ?u32) AskPlace {
        const ticket = number orelse return .board;
        std.debug.assert(ticket >= 1);
        std.debug.assert(ticket <= board.limits.generated_number_max);
        return .{ .ticket = ticket };
    }

    /// The ticket's number, or null on the board.
    pub fn ticket_number(place: *const AskPlace) ?u32 {
        return switch (place.*) {
            .board => null,
            .ticket => |number| number: {
                std.debug.assert(number >= 1);
                std.debug.assert(number <= board.limits.generated_number_max);
                break :number number;
            },
        };
    }
};

/// What `ask` can refuse, and its failures.
pub const AskError = error{
    NotFound,
    Blank,
    TooLong,
    BadOptions,
    DecisionLimit,
} || Connection.Error;

/// Asks the question `request` describes on its ticket or on the board, at
/// time `now`, and gives the new open decision back in `decision`. Refused, in
/// order: a ticket not on the board (`NotFound`), any text blank, then any
/// text too long, the options (`BadOptions`), then the limits: the board is
/// full of decisions, or the numbers are used up (`DecisionLimit`). The
/// decision is rolled up to its ticket, every ticket above it and the board,
/// or, on the board, to the board alone.
pub fn ask(
    store: *Store,
    request: *const Ask,
    now: *const time.Time,
    decision: *Decision,
) AskError!void {
    if (request.place.ticket_number()) |ticket| std.debug.assert(ticket >= 1);
    std.debug.assert(time.is_time(now));
    store.writer.change(insert_locked, .{ request, null, now, decision }) catch |failure| {
        return switch (failure) {
            // An open decision has no answer to refuse.
            error.BadAnswer => unreachable,
            else => |refused| refused,
        };
    };
    std.debug.assert(decision.state == .open);
}

/// What an agent gives to record a decision it made itself: the question as
/// it would ask it, whose `asked_by` is also the agent that decided, its
/// answer and a note, all as given.
pub const Record = struct {
    ask: Ask,
    /// An option's index, or "Other" text as given.
    answer: board.decision.Answer,
    /// May be empty.
    note: []const u8,
};

/// What `record` can refuse, and its failures.
pub const RecordError = AskError || error{BadAnswer};

/// Records the decision `request` describes, on its ticket or on the board,
/// decided at once by its agent at time `now`, and gives it back in
/// `decision`. Refused as `ask` is, with the answer's and the note's texts
/// among the texts, and an answer naming an option past the last
/// (`BadAnswer`) after the options. The decision is rolled up, as decided, to
/// its ticket, every ticket above it and the board, or, on the board, to the
/// board alone.
pub fn record(
    store: *Store,
    request: *const Record,
    now: *const time.Time,
    decision: *Decision,
) RecordError!void {
    if (request.ask.place.ticket_number()) |ticket| std.debug.assert(ticket >= 1);
    std.debug.assert(time.is_time(now));
    const answered: Answered = .{ .answer = request.answer, .note = request.note };
    try store.writer.change(insert_locked, .{ &request.ask, &answered, now, decision });
    std.debug.assert(decision.state == .decided);
    std.debug.assert(decision.state.decided.by == .agent);
}

/// What `decide` can refuse, and its failures.
pub const DecideError = error{
    NotFound,
    Blank,
    TooLong,
    BadAnswer,
    AlreadyDecided,
} || Connection.Error;

/// The operator decides decision `number` with `answer` (an "Other" answer's
/// text as given) at time `now`, and gets it back in `decision`. Refused, in
/// order: a decision not on the board (`NotFound`), the "Other" text's rules,
/// an option past the last (`BadAnswer`), then a decision already decided
/// with another answer (`AlreadyDecided`). The same answer again changes
/// nothing, whoever decided it, as a `PUT` of the same state does.
pub fn decide(
    store: *Store,
    number: u32,
    answer: *const board.decision.Answer,
    now: *const time.Time,
    decision: *Decision,
) DecideError!void {
    std.debug.assert(number >= 1);
    std.debug.assert(time.is_time(now));
    try store.writer.change(decide_locked, .{ number, answer, now, decision });
    std.debug.assert(decision.number == number);
    std.debug.assert(decision.state == .decided);
}

/// The part of `decide` inside its transaction.
fn decide_locked(
    writer: *Connection,
    number: u32,
    answer: *const board.decision.Answer,
    now: *const time.Time,
    decision: *Decision,
) DecideError!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(number >= 1);
    if (!try read(writer, number, decision)) return error.NotFound;
    const cleaned: board.decision.Answer = switch (answer.*) {
        .option_index => |index| .{ .option_index = index },
        .other => |words| .{ .other = try board.text.clean_other_answer(words) },
    };
    try cleaned.check(decision.option_count);
    switch (decision.state) {
        .decided => |*decided| {
            if (answer_same(&decided.answer, &cleaned)) return;
            return error.AlreadyDecided;
        },
        .open => {},
    }

    const update = writer.statements.get(.decision_decide);
    defer update.reset();
    const answer_values = answer_bind(&cleaned);
    try update.bind_all(&.{
        .{ .integer = number },
        .{ .text = now },
        answer_values.chosen,
        answer_values.other,
        // The operator: no agent, and an empty note.
        .null,
        .{ .text = "" },
    });
    // The decision was read in this transaction in the other state, and the
    // update finds it by its number: it changes that one row.
    const updated = try update.step();
    std.debug.assert(updated == .row);
    const ended = try update.step();
    std.debug.assert(ended == .done);
    try state_move(writer, decision, .decided);

    const ticket = decision.place.ticket_number();
    if (!try read(writer, number, decision)) return error.Corrupt;
    std.debug.assert(std.meta.eql(decision.place.ticket_number(), ticket));
    std.debug.assert(decision.state.decided.by == .operator);
    std.debug.assert(std.mem.eql(u8, &decision.state.decided.at, now));
    std.debug.assert(answer_same(&decision.state.decided.answer, &cleaned));
}

/// The `chosen` and `other` columns' values of an answer: one of them null.
const AnswerValues = struct { chosen: sqlite.Statement.Value, other: sqlite.Statement.Value };

/// The values `answer` binds to the `chosen` and `other` columns.
fn answer_bind(answer: *const board.decision.Answer) AnswerValues {
    return switch (answer.*) {
        .option_index => |index| .{ .chosen = .{ .integer = index }, .other = .null },
        .other => |words| other: {
            std.debug.assert(words.len >= 1);
            std.debug.assert(board.text.is_trimmed(words));
            break :other .{ .chosen = .null, .other = .{ .text = words } };
        },
    };
}

/// Whether the stored `stored` is the answer `cleaned`: the same option, or
/// the same "Other" text after the trim.
fn answer_same(stored: *const Decision.Answer, cleaned: *const board.decision.Answer) bool {
    switch (cleaned.*) {
        .option_index => {},
        .other => |words| {
            std.debug.assert(words.len >= 1);
            std.debug.assert(board.text.is_trimmed(words));
        },
    }
    return switch (stored.*) {
        .option_index => |index| switch (cleaned.*) {
            .option_index => |cleaned_index| cleaned_index == index,
            .other => false,
        },
        .other => |*words| switch (cleaned.*) {
            .option_index => false,
            .other => |cleaned_words| std.mem.eql(u8, words.slice(), cleaned_words),
        },
    };
}

/// What `reopen` can refuse, and its failures.
pub const ReopenError = error{NotFound} || Connection.Error;

/// Opens decided decision `number` again, whoever decided it: its answer,
/// who decided and its note are cleared. Gives it back in
/// `decision`. Refused for a decision not on the board (`NotFound`). An open
/// decision stays as it is.
pub fn reopen(store: *Store, number: u32, decision: *Decision) ReopenError!void {
    std.debug.assert(number >= 1);
    try store.writer.change(reopen_locked, .{ number, decision });
    std.debug.assert(decision.number == number);
    std.debug.assert(decision.state == .open);
}

/// The part of `reopen` inside its transaction.
fn reopen_locked(writer: *Connection, number: u32, decision: *Decision) ReopenError!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(number >= 1);
    if (!try read(writer, number, decision)) return error.NotFound;
    if (decision.state == .open) return;

    const update = writer.statements.get(.decision_reopen);
    defer update.reset();
    try update.bind_all(&.{.{ .integer = number }});
    // The decision was read in this transaction in the other state, and the
    // update finds it by its number: it changes that one row.
    const updated = try update.step();
    std.debug.assert(updated == .row);
    const ended = try update.step();
    std.debug.assert(ended == .done);
    try state_move(writer, decision, .open);

    const ticket = decision.place.ticket_number();
    if (!try read(writer, number, decision)) return error.Corrupt;
    std.debug.assert(std.meta.eql(decision.place.ticket_number(), ticket));
    std.debug.assert(decision.state == .open);
}

/// Takes the decisions of ticket `ticket`, which is about to be removed and
/// has no sub-tickets, off the totals of each of its `ancestors` and of the
/// board, in each state, and deletes its own totals: that table has no
/// foreign key. Its decisions, their options and their roll-up rows go by
/// the schema's cascades. Its own totals must be its decisions, and no total
/// above may be below them, or the file is damaged.
pub fn ticket_remove_totals(
    writer: *Connection,
    ticket: u32,
    ancestors: []const u32,
) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(ticket >= 1);
    std.debug.assert(ancestors.len <= lookup.ancestor_count_max);
    for (ancestors) |ancestor| {
        std.debug.assert(ancestor >= 1);
        std.debug.assert(ancestor != ticket);
    }
    // With no sub-tickets, its totals are its own decisions.
    const totals = try totals_read(writer, ticket);
    const StateCount = struct { state: board.decision.State, count: u32 };
    const state_counts = [_]StateCount{
        .{ .state = .open, .count = totals.open },
        .{ .state = .decided, .count = totals.decided },
    };
    for (state_counts) |state_count_own| {
        const counted = try writer.count(.decision_ticket_count, &.{
            .{ .integer = ticket },
            .{ .integer = @intFromBool(state_count_own.state == .open) },
        });
        if (counted != state_count_own.count) return error.Corrupt;
        if (state_count_own.count == 0) continue;
        for (ancestors) |ancestor| {
            try total_take(writer, ancestor, state_count_own.state, state_count_own.count);
        }
        const board_ticket = Statements.ticket_board;
        try total_take(writer, board_ticket, state_count_own.state, state_count_own.count);
    }
    try writer.run(.decision_totals_delete, &.{.{ .integer = ticket }});
}

/// Takes `count` off the decisions in `state` of `ticket` (or
/// `Statements.ticket_board`). Fewer than `count` there means a damaged file.
fn total_take(
    writer: *Connection,
    ticket: i64,
    state: board.decision.State,
    count: u32,
) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(ticket >= 0);
    std.debug.assert(count >= 1);
    const taken = try writer.count_or_null(.decision_total_take, &.{
        .{ .integer = ticket },
        .{ .integer = @intFromBool(state == .open) },
        .{ .integer = count },
    });
    if (taken == null) return error.Corrupt;
    std.debug.assert(taken.? == ticket);
}

/// Moves `decision`'s roll-up rows to the state `target`, and 1 from the
/// other state's total to this one's on each ticket they are under, the
/// board included. A sound file has one row for its ticket, each ticket above
/// it and the board, or the board's alone for a decision on the board, all in
/// the other state; any other count is `Corrupt`.
fn state_move(
    writer: *Connection,
    decision: *const Decision,
    target: board.decision.State,
) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    if (decision.place.ticket_number()) |ticket| std.debug.assert(ticket >= 1);
    const target_open: i64 = @intFromBool(target == .open);
    const source: board.decision.State = if (target == .open) .decided else .open;
    var tickets_buffer: [board.limits.depth_max + 1]i64 = undefined;
    const statement = writer.statements.get(.decision_rollup_set_open);
    defer statement.reset();
    try statement.bind_all(&.{
        .{ .integer = decision.number },
        .{ .integer = target_open },
    });
    var moved: u32 = 0;
    for (0..tickets_buffer.len + 1) |_| {
        if (try statement.step() == .done) break;
        if (moved == tickets_buffer.len) return error.Corrupt;
        tickets_buffer[moved] = try row.integer(statement, 0);
        moved += 1;
    } else unreachable; // The length check returns before a pass past the end.
    // Its ticket, each ticket above it, and the board; on the board, the
    // board's alone.
    const rollup_count: u32 = switch (decision.place) {
        .board => 1,
        .ticket => |*ticket| rollup_count: {
            const depth = try lookup.depth_of(writer, ticket.number) orelse return error.Corrupt;
            break :rollup_count @as(u32, depth) + 1;
        },
    };
    std.debug.assert(rollup_count <= tickets_buffer.len);
    if (moved != rollup_count) return error.Corrupt;
    for (tickets_buffer[0..moved]) |ticket| {
        if (ticket < 0) return error.Corrupt;
        try total_take(writer, ticket, source, 1);
        try writer.run(.decision_total_add, &.{
            .{ .integer = ticket },
            .{ .integer = target_open },
        });
    }
}

/// An agent's own decision, as `record` takes it: the answer and the note.
const Answered = struct {
    answer: board.decision.Answer,
    note: []const u8,
};

/// The part of `ask` (and of `record`, with `answered`) inside its
/// transaction.
fn insert_locked(
    writer: *Connection,
    request: *const Ask,
    answered: ?*const Answered,
    now: *const time.Time,
    decision: *Decision,
) RecordError!void {
    std.debug.assert(writer.database.in_transaction());
    var ancestors_buffer: [lookup.ancestor_count_max]u32 = undefined;
    const ancestors = try insert_locked_ancestors(writer, &request.place, &ancestors_buffer);
    var cleaned: Cleaned = undefined;
    try cleaned.fill(request, answered);
    try limits_check(writer);

    const number = try decision_insert(writer, &request.place, &cleaned, now);
    for (cleaned.options[0..cleaned.option_count], 0..) |option, index| {
        try writer.run(.decision_option_insert, &.{
            .{ .integer = number },
            .{ .integer = @intCast(index) },
            .{ .text = option.label },
            .{ .text = option.cost },
        });
    }
    const open = cleaned.answered == null;
    switch (request.place) {
        .board => {},
        .ticket => |ticket| {
            try rollup_add(writer, &.{ .ticket = ticket, .decision = number, .open = open });
        },
    }
    for (ancestors) |ancestor| {
        try rollup_add(writer, &.{ .ticket = ancestor, .decision = number, .open = open });
    }
    const board_rollup: Rollup = .{
        .ticket = Statements.ticket_board,
        .decision = number,
        .open = open,
    };
    try rollup_add(writer, &board_rollup);

    // The decision read back is the one written, at a number never given before.
    if (!try read(writer, number, decision)) return error.Corrupt;
    std.debug.assert(std.meta.eql(decision.place.ticket_number(), request.place.ticket_number()));
    std.debug.assert(std.mem.eql(u8, decision.question.slice(), cleaned.question));
    std.debug.assert(decision.option_count == cleaned.option_count);
    std.debug.assert(decision.recommended == cleaned.recommended());
    std.debug.assert(std.mem.eql(u8, &decision.asked_at, now));
    std.debug.assert((decision.state == .open) == open);
}

/// The tickets above the ticket `place` names, into `buffer`: none on the
/// board. A ticket not on the board is `NotFound`.
fn insert_locked_ancestors(
    writer: *Connection,
    place: *const AskPlace,
    buffer: *[lookup.ancestor_count_max]u32,
) (error{NotFound} || Connection.Error)![]const u32 {
    std.debug.assert(writer.database.in_transaction());
    const ticket = switch (place.*) {
        .board => return buffer[0..0],
        .ticket => |number| number,
    };
    std.debug.assert(ticket >= 1);
    var rank_buffer: [board.limits.rank_bytes_max]u8 = undefined;
    const location = try lookup.location_of(writer, ticket, &rank_buffer) orelse {
        return error.NotFound;
    };
    const depth = try lookup.depth_of(writer, ticket) orelse return error.Corrupt;
    return lookup.ancestors_of(writer, location.parent, depth, buffer);
}

/// Writes the decision row of `cleaned` on `place` at time `now`, and gives
/// its number. On the board its ticket is null.
fn decision_insert(
    writer: *Connection,
    place: *const AskPlace,
    cleaned: *const Cleaned,
    now: *const time.Time,
) Connection.Error!u32 {
    std.debug.assert(writer.database.in_transaction());
    if (place.ticket_number()) |ticket| std.debug.assert(ticket >= 1);
    const insert = writer.statements.get(.decision_insert);
    defer insert.reset();
    // An open decision binds null for each part of an answer, and an empty
    // note; one an agent recorded binds its answer, the agent and its note.
    const none: sqlite.Statement.Value = .null;
    var decided_at = none;
    var chosen = none;
    var other = none;
    var decided_by_agent = none;
    var note: sqlite.Statement.Value = .{ .text = "" };
    if (cleaned.answered) |answered| {
        decided_at = .{ .text = now };
        const answer_values = answer_bind(&answered.answer);
        chosen = answer_values.chosen;
        other = answer_values.other;
        decided_by_agent = .{ .text = cleaned.asked_by };
        note = .{ .text = answered.note };
    }
    const ticket_value: sqlite.Statement.Value = switch (place.*) {
        .board => .null,
        .ticket => |number| .{ .integer = number },
    };
    try insert.bind_all(&.{
        ticket_value,
        .{ .text = cleaned.question },
        .{ .integer = cleaned.option_count },
        .{ .integer = cleaned.recommended() },
        .{ .text = cleaned.asked_by },
        .{ .text = now },
        decided_at,
        chosen,
        other,
        decided_by_agent,
        note,
    });
    if (try insert.step() != .row) return error.Corrupt;
    const number = try row.number(insert, 0);
    if (try insert.step() != .done) return error.Corrupt;
    return number;
}

/// One roll-up row and its total: named, so the numbers cannot be swapped.
const Rollup = struct {
    /// A ticket, or `Statements.ticket_board`.
    ticket: i64,
    decision: u32,
    open: bool,
};

/// Adds `rollup`'s row, and 1 to its ticket's total in its state.
fn rollup_add(writer: *Connection, rollup: *const Rollup) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(rollup.ticket >= 0);
    std.debug.assert(rollup.decision >= 1);
    const open: i64 = @intFromBool(rollup.open);
    try writer.run(.decision_rollup_insert, &.{
        .{ .integer = rollup.ticket },
        .{ .integer = open },
        .{ .integer = rollup.decision },
    });
    try writer.run(.decision_total_add, &.{ .{ .integer = rollup.ticket }, .{ .integer = open } });
}

/// Refuses a new decision when the board holds its most or the numbers are
/// used up (`DecisionLimit`).
fn limits_check(writer: *Connection) (error{DecisionLimit} || Connection.Error)!void {
    std.debug.assert(writer.database.in_transaction());
    const totals = try totals_read(writer, Statements.ticket_board);
    const decision_count = totals.open + totals.decided;
    const number_last = try writer.count_or_null(.decision_number_last, &.{}) orelse 0;
    // Every decision on the board took a number, and none was given twice.
    if (decision_count > number_last) return error.Corrupt;
    if (decision_count >= board.limits.decision_count_max) return error.DecisionLimit;
    if (number_last >= board.limits.generated_number_max) return error.DecisionLimit;
    std.debug.assert(decision_count < board.limits.decision_count_max);
    std.debug.assert(number_last < board.limits.generated_number_max);
}

/// How many decisions are open and decided on a ticket and below it.
pub const Totals = struct {
    open: u32,
    decided: u32,

    /// The total of the decisions in `state`.
    pub fn of(totals: *const Totals, state: board.decision.State) u32 {
        std.debug.assert(@as(u64, totals.open) + totals.decided <= board.limits.decision_count_max);
        const total = switch (state) {
            .open => totals.open,
            .decided => totals.decided,
        };
        std.debug.assert(total <= board.limits.decision_count_max);
        return total;
    }
};

/// The states a decision can be in, open and decided: the most total rows a
/// ticket has.
const state_count = 2;

comptime {
    std.debug.assert(@typeInfo(Decision.State).@"union".field_names.len == state_count);
}

/// The totals of `ticket` (or `Statements.ticket_board`), inside the caller's
/// transaction. A missing row is 0.
pub fn totals_read(connection: *Connection, ticket: i64) Connection.Error!Totals {
    std.debug.assert(connection.database.in_transaction());
    std.debug.assert(ticket >= 0);
    const statement = connection.statements.get(.decision_totals);
    defer statement.reset();
    try statement.bind_all(&.{.{ .integer = ticket }});
    var totals: Totals = .{ .open = 0, .decided = 0 };
    // At most one row for each state; the pass after the last row sees the end.
    for (0..state_count + 1) |_| {
        if (try statement.step() == .done) break;
        const open = try row.integer(statement, 0);
        const count = try row.count(statement, 1);
        switch (open) {
            0 => totals.decided = count,
            1 => totals.open = count,
            else => return error.Corrupt,
        }
    } else return error.Corrupt;
    // No ticket holds more decisions than the board may.
    const decision_count = @as(u64, totals.open) + totals.decided;
    if (decision_count > board.limits.decision_count_max) return error.Corrupt;
    return totals;
}

/// A request's texts, cleaned, and its options checked: what a new decision
/// writes.
const Cleaned = struct {
    question: []const u8,
    options: [board.limits.decision_option_count_max]board.decision.Option,
    option_count: u8,
    asked_by: []const u8,
    /// The answer and note of a decision an agent records; null for one
    /// asked.
    answered: ?Answered,

    /// Cleans every text of `request` and `answered`, then checks the options
    /// and the answer. Refused in order: any text blank, then any text too
    /// long, then the options (`BadOptions`), then the answer (`BadAnswer`).
    fn fill(
        cleaned: *Cleaned,
        request: *const Ask,
        answered: ?*const Answered,
    ) error{ Blank, TooLong, BadOptions, BadAnswer }!void {
        // `Blank` comes first in the order, so every text is checked for it
        // before any is refused as too long.
        try blank_check(request, answered);
        cleaned.question = try board.text.clean_question(request.question);
        cleaned.asked_by = try board.text.clean_name(request.asked_by);
        // Every option's texts are cleaned, however many there are, so a long
        // text is refused before a wrong number of options.
        for (request.options, 0..) |option, index| {
            const label = try board.text.clean_option_label(option.label);
            const cost = try board.text.clean_option_cost(option.cost);
            if (index < board.limits.decision_option_count_max) {
                cleaned.options[index] = .{
                    .label = label,
                    .cost = cost,
                    .recommended = option.recommended,
                };
            }
        }
        cleaned.answered = null;
        if (answered) |given| {
            const answer: board.decision.Answer = switch (given.answer) {
                .option_index => |index| .{ .option_index = index },
                .other => |words| .{ .other = try board.text.clean_other_answer(words) },
            };
            const note = try board.text.clean_decision_note(given.note);
            cleaned.answered = .{ .answer = answer, .note = note };
        }

        if (request.options.len > board.limits.decision_option_count_max) {
            return error.BadOptions;
        }
        cleaned.option_count = @intCast(request.options.len);
        try board.decision.check_options(cleaned.options[0..cleaned.option_count]);
        if (cleaned.answered) |given| try given.answer.check(cleaned.option_count);
        cleaned.filled_check();
    }

    /// Asserts what `fill` made sure of: every text but the note filled and
    /// trimmed, and one option recommended.
    fn filled_check(cleaned: *const Cleaned) void {
        std.debug.assert(cleaned.question.len >= 1);
        std.debug.assert(board.text.is_trimmed(cleaned.question));
        std.debug.assert(cleaned.asked_by.len >= 1);
        std.debug.assert(board.text.is_trimmed(cleaned.asked_by));
        for (cleaned.options[0..cleaned.option_count]) |option| {
            std.debug.assert(option.label.len >= 1);
            std.debug.assert(board.text.is_trimmed(option.label));
            std.debug.assert(option.cost.len >= 1);
            std.debug.assert(board.text.is_trimmed(option.cost));
        }
        std.debug.assert(cleaned.recommended() < cleaned.option_count);
        if (cleaned.answered) |given| {
            switch (given.answer) {
                .option_index => |index| std.debug.assert(index < cleaned.option_count),
                .other => |words| {
                    std.debug.assert(words.len >= 1);
                    std.debug.assert(board.text.is_trimmed(words));
                },
            }
        }
    }

    /// The index of the one recommended option, which `check_options` made
    /// sure of.
    fn recommended(cleaned: *const Cleaned) u8 {
        std.debug.assert(cleaned.option_count >= board.limits.decision_option_count_min);
        for (cleaned.options[0..cleaned.option_count], 0..) |option, index| {
            if (option.recommended) return @intCast(index);
        }
        unreachable; // `check_options` refuses options with none recommended.
    }
};

/// Refuses `request` and `answered` as `Blank` when any of their texts is
/// blank, whatever their lengths. The note may be empty, so it is not checked.
fn blank_check(request: *const Ask, answered: ?*const Answered) error{Blank}!void {
    if (request.place.ticket_number()) |ticket| std.debug.assert(ticket >= 1);
    try blank_check_text(board.text.clean_question(request.question));
    try blank_check_text(board.text.clean_name(request.asked_by));
    for (request.options) |option| {
        try blank_check_text(board.text.clean_option_label(option.label));
        try blank_check_text(board.text.clean_option_cost(option.cost));
    }
    if (answered) |given| {
        switch (given.answer) {
            .option_index => {},
            .other => |words| try blank_check_text(board.text.clean_other_answer(words)),
        }
    }
}

/// Refuses a cleaned text's `result` only when it is blank: a long one is
/// refused later, after every text is checked for `Blank`.
fn blank_check_text(result: error{ Blank, TooLong }![]const u8) error{Blank}!void {
    const text = result catch |refused| switch (refused) {
        error.Blank => return error.Blank,
        error.TooLong => return,
    };
    std.debug.assert(text.len >= 1);
    std.debug.assert(board.text.is_trimmed(text));
}

/// Which decisions a page of them starts at: those in `state` rolled up under
/// `ticket` (or, when null, the whole board), from the first when `after` is
/// null, else after decision `after` in the page's order. Open decisions run
/// oldest first, decided ones newest first.
pub const ListCursor = struct {
    ticket: ?u32,
    state: board.decision.State,
    after: ?u32,

    /// The ticket whose roll-up rows and totals the cursor reads: its own, or
    /// `Statements.ticket_board` for the whole board.
    fn scope(cursor: *const ListCursor) i64 {
        const ticket: i64 = cursor.ticket orelse return Statements.ticket_board;
        std.debug.assert(ticket >= 1);
        return ticket;
    }
};

/// One page of decisions, the number to read the next page after (null when
/// no more follow), and the scope's open and decided totals, for the pane's
/// tabs. Decision numbers only grow, and a decision changes state only by
/// leaving one list and joining the other, so a page's place never moves.
pub const Page = struct {
    /// The first `decision_count` are set.
    decisions: [board.limits.decision_page_decision_count]Decision,
    decision_count: u32,
    next: ?u32,
    totals: Totals,

    /// The decisions given.
    pub fn slice(page: *const Page) []const Decision {
        std.debug.assert(page.decision_count <= board.limits.decision_page_decision_count);
        return page.decisions[0..page.decision_count];
    }

    /// Reads the decisions `cursor` names on `reader`, inside its read
    /// transaction, each with its options. It asks for one decision past the
    /// page: when that one is there, more follow, and `next` is the last one
    /// given.
    fn read(
        page: *Page,
        reader: *Connection,
        cursor: *const ListCursor,
    ) Connection.Error!void {
        std.debug.assert(reader.database.in_transaction());
        const scope = cursor.scope();
        const limit: i64 = board.limits.decision_page_decision_count + 1;
        page.decision_count = 0;
        page.next = null;
        if (cursor.after) |after| {
            const statement = reader.statements.get(switch (cursor.state) {
                .open => .decision_page_open_after,
                .decided => .decision_page_decided_after,
            });
            defer statement.reset();
            try statement.bind_all(&.{
                .{ .integer = scope },
                .{ .integer = after },
                .{ .integer = limit },
            });
            try page.read_rows(reader, statement, cursor);
        } else {
            const statement = reader.statements.get(switch (cursor.state) {
                .open => .decision_page_open_first,
                .decided => .decision_page_decided_first,
            });
            defer statement.reset();
            try statement.bind_all(&.{ .{ .integer = scope }, .{ .integer = limit } });
            try page.read_rows(reader, statement, cursor);
        }
    }

    /// The rows of a bound page statement in the list's order, each with its
    /// options, and `next` when one row more than the page is there.
    fn read_rows(
        page: *Page,
        reader: *Connection,
        statement: *sqlite.Statement,
        cursor: *const ListCursor,
    ) Connection.Error!void {
        std.debug.assert(page.decision_count == 0);
        while (try statement.step() == .row) {
            if (page.decision_count == board.limits.decision_page_decision_count) {
                page.next = page.decisions[page.decision_count - 1].number;
                break;
            }
            const decision = &page.decisions[page.decision_count];
            try decision.read(statement);
            try options_read(reader, decision);
            // The roll-up row's state and the decision's own agree in a sound
            // file.
            if (std.meta.activeTag(decision.state) != cursor.state) return error.Corrupt;
            // The statement reads one state, in the order of the roll-up's own
            // key, after the cursor.
            const before: ?u32 = if (page.decision_count >= 1)
                page.decisions[page.decision_count - 1].number
            else
                cursor.after;
            if (before) |number| {
                switch (cursor.state) {
                    .open => std.debug.assert(decision.number > number),
                    .decided => std.debug.assert(decision.number < number),
                }
            }
            page.decision_count += 1;
        }
    }
};

/// What `list` can refuse, and its failures.
pub const ListError = error{NotFound} || Connection.Error;

/// Reads the decisions `cursor` names into `page`, each with its options and
/// its ticket's name, with the scope's totals. A ticket not on the board is
/// `NotFound`.
pub fn list(reader: *Connection, cursor: *const ListCursor, page: *Page) ListError!void {
    if (cursor.ticket) |ticket| std.debug.assert(ticket >= 1);
    if (cursor.after) |after| std.debug.assert(after >= 1);
    try reader.read(list_snapshot, .{ cursor, page });
    std.debug.assert(page.decision_count <= board.limits.decision_page_decision_count);
    // A page holds no more than its state's total, and a first page that is
    // the last holds all of them.
    const total = page.totals.of(cursor.state);
    std.debug.assert(page.decision_count <= total);
    if (page.next) |next| {
        std.debug.assert(page.decision_count == board.limits.decision_page_decision_count);
        std.debug.assert(next == page.decisions[page.decision_count - 1].number);
        std.debug.assert(total > page.decision_count);
    } else {
        if (cursor.after == null) std.debug.assert(page.decision_count == total);
    }
}

/// The part of `list` inside its read transaction.
fn list_snapshot(reader: *Connection, cursor: *const ListCursor, page: *Page) ListError!void {
    std.debug.assert(reader.database.in_transaction());
    if (cursor.ticket) |ticket| {
        if (try lookup.depth_of(reader, ticket) == null) return error.NotFound;
    }
    page.totals = try totals_read(reader, cursor.scope());
    try page.read(reader, cursor);
    // The rows and the total come from two tables, which agree in a sound
    // file: a page holds no more than its state's total, more follow only
    // when the total is past the page, and a first page that is the last
    // holds all of them.
    const total = page.totals.of(cursor.state);
    if (page.decision_count > total) return error.Corrupt;
    if (page.next) |_| {
        if (page.decision_count >= total) return error.Corrupt;
        return;
    }
    // Only a first page that is the last holds the whole total.
    if (cursor.after) |_| return;
    if (page.decision_count != total) return error.Corrupt;
}

/// Reads `decision`'s options, inside the caller's transaction.
fn options_read(connection: *Connection, decision: *Decision) Connection.Error!void {
    std.debug.assert(connection.database.in_transaction());
    std.debug.assert(decision.number >= 1);
    const options = connection.statements.get(.decision_options);
    defer options.reset();
    try options.bind_all(&.{.{ .integer = decision.number }});
    try decision.read_options(options);
}

/// What `get` can refuse, and its failures.
pub const GetError = error{NotFound} || Connection.Error;

/// Reads decision `number`, with its options and its ticket's name, into
/// `decision`. Refused for a decision not on the board (`NotFound`).
pub fn get(reader: *Connection, number: u32, decision: *Decision) GetError!void {
    std.debug.assert(number >= 1);
    try reader.read(get_snapshot, .{ number, decision });
    std.debug.assert(decision.number == number);
    if (decision.place.ticket_number()) |ticket| std.debug.assert(ticket >= 1);
    std.debug.assert(decision.recommended < decision.option_count);
}

/// The part of `get` inside its read transaction.
fn get_snapshot(reader: *Connection, number: u32, decision: *Decision) GetError!void {
    std.debug.assert(reader.database.in_transaction());
    std.debug.assert(number >= 1);
    if (!try read(reader, number, decision)) return error.NotFound;
}

/// Reads decision `number` with its options into `decision`, inside the
/// caller's transaction: on the writer, a change reads back what it wrote
/// this way. Gives false when there is no such decision.
pub fn read(connection: *Connection, number: u32, decision: *Decision) Connection.Error!bool {
    std.debug.assert(connection.database.in_transaction());
    std.debug.assert(number >= 1);
    const statement = connection.statements.get(.decision_get);
    defer statement.reset();
    try statement.bind_all(&.{.{ .integer = number }});
    if (try statement.step() == .done) return false;
    try decision.read(statement);
    if (try statement.step() != .done) return error.Corrupt;
    // The row was found by its number.
    std.debug.assert(decision.number == number);

    try options_read(connection, decision);
    return true;
}

/// Writes decisions straight to the file of `store`, for the tests of the
/// reads before the changes that make them: D-1 open on TL-2, with two
/// options, the second recommended; D-2 decided by the operator with its
/// first option. TL-2 is renamed "Form", so a read of the wrong ticket's
/// name shows.
fn test_decisions_write(store: *Store) !void {
    try store.writer.database.exec(
        \\UPDATE ticket SET name = 'Form' WHERE number = 2;
        \\INSERT INTO decision (ticket, question, option_count, recommended, asked_by,
        \\  asked_at, decided_at, chosen, other, decided_by_agent, note) VALUES
        \\  (2, 'Where?', 2, 1, 'work-server', '2026-11-23T10:00:00.000Z',
        \\   NULL, NULL, NULL, NULL, ''),
        \\  (2, 'How?', 2, 0, 'work-server', '2026-11-23T10:00:00.000Z',
        \\   '2026-11-23T10:05:00.000Z', 0, NULL, NULL, '');
        \\INSERT INTO decision_option (decision, option_index, label, cost) VALUES
        \\  (1, 0, 'Here', 'Slow.'), (1, 1, 'There', 'Costs more.'),
        \\  (2, 0, 'This way', 'None.'), (2, 1, 'That way', 'Some.');
    );
}

// D-1 is open on TL-2 and D-2 decided by the operator. Each reads back by its
// number: D-1 with its question, its two options, the recommended one and
// TL-2's own name; D-2 with its answer and who decided.
test "a decision reads back by its number, with its options and its ticket's name" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 2);
    try test_decisions_write(&store);

    var decision: Decision = undefined;
    try get(&store.readers[0], 1, &decision);
    try std.testing.expectEqual(1, decision.number);
    try std.testing.expectEqual(2, decision.place.ticket.number);
    try std.testing.expectEqualStrings("Form", decision.place.ticket.name.slice());
    try std.testing.expectEqualStrings("Where?", decision.question.slice());
    try std.testing.expectEqual(2, decision.options_slice().len);
    try std.testing.expectEqualStrings("There", decision.options[1].label.slice());
    try std.testing.expectEqual(1, decision.recommended);
    try std.testing.expect(decision.state == .open);

    try get(&store.readers[0], 2, &decision);
    try std.testing.expectEqual(0, decision.state.decided.answer.option_index);
    try std.testing.expect(decision.state.decided.by == .operator);
}

// On an empty board D-1 is not found; once D-1 and D-2 are written, D-3 is
// not.
test "a decision not on the board is NotFound" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var decision: Decision = undefined;
    try std.testing.expectError(error.NotFound, get(&store.readers[0], 1, &decision));
    try testing.chain_make(&store, 2);
    try test_decisions_write(&store);
    try std.testing.expectError(error.NotFound, get(&store.readers[0], 3, &decision));
}

// A decision whose option rows are gone is a damaged file, not a refusal.
test "a decision with a missing option is Corrupt" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 2);
    try test_decisions_write(&store);
    const option_delete = "DELETE FROM decision_option WHERE decision = 1 AND option_index = 1";
    try store.writer.database.exec(option_delete);
    var decision: Decision = undefined;
    try std.testing.expectError(error.Corrupt, get(&store.readers[0], 1, &decision));
}

/// The decision totals of `ticket` (or `Statements.ticket_board`), read on
/// the store's reader, for a test.
fn test_totals(store: *Store, ticket: i64) !Totals {
    var totals: Totals = undefined;
    try store.readers[0].read(test_totals_snapshot, .{ ticket, &totals });
    return totals;
}

fn test_totals_snapshot(reader: *Connection, ticket: i64, totals: *Totals) Connection.Error!void {
    totals.* = try totals_read(reader, ticket);
}

/// A question on TL-1, for the tests.
const test_question: Ask = .{
    .place = .{ .ticket = 1 },
    .question = "Q",
    .options = &test_options,
    .asked_by = "a",
};

/// Two options, the second recommended, for the tests.
const test_options = [_]board.decision.Option{
    .{ .label = " Default folder ", .cost = "Needs about 15 GB.", .recommended = false },
    .{ .label = "Another disk", .cost = " Slower.\n", .recommended = true },
};

// Asked at the top level and on TL-3 at depth 3: each decision is open, holds
// its texts trimmed, and reads back the same; each counts once as open on its
// ticket, on every ticket above it and on the board.
test "a decision is asked at the top and at depth 3, and counts as open up its trail" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 3);

    var decision: Decision = undefined;
    const top: Ask = .{
        .place = .{ .ticket = 1 },
        .question = "  Where should the board go?\n",
        .options = &test_options,
        .asked_by = " work-server ",
    };
    try ask(&store, &top, &testing.now, &decision);
    try std.testing.expectEqual(1, decision.number);
    try std.testing.expectEqual(1, decision.place.ticket.number);
    try std.testing.expectEqualStrings("Where should the board go?", decision.question.slice());
    try std.testing.expectEqualStrings("Default folder", decision.options[0].label.slice());
    try std.testing.expectEqualStrings("Slower.", decision.options[1].cost.slice());
    try std.testing.expectEqual(1, decision.recommended);
    try std.testing.expectEqualStrings("work-server", decision.asked_by.slice());
    try std.testing.expectEqualStrings(&testing.now, &decision.asked_at);
    try std.testing.expect(decision.state == .open);

    var deep = top;
    deep.place = .{ .ticket = 3 };
    try ask(&store, &deep, &testing.now, &decision);
    try std.testing.expectEqual(2, decision.number);
    var read_back: Decision = undefined;
    try get(&store.readers[0], 2, &read_back);
    try std.testing.expectEqual(3, read_back.place.ticket.number);
    try std.testing.expectEqualStrings(decision.question.slice(), read_back.question.slice());

    const Expected = struct { ticket: i64, open: u32 };
    const expected = [_]Expected{
        .{ .ticket = Statements.ticket_board, .open = 2 },
        .{ .ticket = 1, .open = 2 },
        .{ .ticket = 2, .open = 1 },
        .{ .ticket = 3, .open = 1 },
    };
    for (expected) |case| {
        const totals = try test_totals(&store, case.ticket);
        try std.testing.expectEqual(case.open, totals.open);
        try std.testing.expectEqual(0, totals.decided);
    }
    try testing.expect_counts(&store);
}

/// A question that breaks one or more rules, and the rules it breaks.
const TestAskRefusal = struct { request: Ask, broken: []const board.refusal.Refusal };

/// Questions each refused for the first rule they break: a missing ticket
/// before a blank text, a blank text before a long one, a long one before
/// too many options, and the option rules on their own.
const test_ask_refusals = cases: {
    const question_long = testing.repeated("x", board.limits.question_chars_max + 1);
    const label_long = testing.repeated("x", board.limits.option_label_chars_max + 1);
    const none_recommended = [_]board.decision.Option{
        .{ .label = "A", .cost = "C", .recommended = false },
        .{ .label = "B", .cost = "C", .recommended = false },
    };
    const one = [_]board.decision.Option{.{ .label = "A", .cost = "C", .recommended = true }};
    const seven = seven: {
        var options: [board.limits.decision_option_count_max + 1]board.decision.Option = undefined;
        const labels = [_][]const u8{ "A", "B", "C", "D", "E", "F", "G" };
        for (&options, labels, 0..) |*option, label, index| {
            option.* = .{ .label = label, .cost = "C", .recommended = index == 0 };
        }
        break :seven options;
    };
    const blank_cost = [_]board.decision.Option{
        .{ .label = "A", .cost = " ", .recommended = true },
        .{ .label = "B", .cost = "C", .recommended = false },
    };
    const long_label = [_]board.decision.Option{
        .{ .label = label_long, .cost = "C", .recommended = true },
        .{ .label = "B", .cost = "C", .recommended = false },
    };
    break :cases [_]TestAskRefusal{
        .{
            .request = .{
                .place = .{ .ticket = 9 },
                .question = " ",
                .options = &one,
                .asked_by = "a",
            },
            .broken = &.{ error.NotFound, error.Blank, error.BadOptions },
        },
        .{
            .request = .{
                .place = .{ .ticket = 1 },
                .question = question_long,
                .options = &blank_cost,
                .asked_by = "a",
            },
            .broken = &.{ error.Blank, error.TooLong },
        },
        .{
            .request = .{
                .place = .{ .ticket = 1 },
                .question = "Q",
                .options = &long_label,
                .asked_by = " ",
            },
            .broken = &.{ error.Blank, error.TooLong },
        },
        .{
            .request = .{
                .place = .{ .ticket = 1 },
                .question = question_long,
                .options = &seven,
                .asked_by = "a",
            },
            .broken = &.{ error.TooLong, error.BadOptions },
        },
        .{
            .request = .{
                .place = .{ .ticket = 1 },
                .question = "Q",
                .options = &seven,
                .asked_by = "a",
            },
            .broken = &.{error.BadOptions},
        },
        .{
            .request = .{
                .place = .{ .ticket = 1 },
                .question = "Q",
                .options = &one,
                .asked_by = "a",
            },
            .broken = &.{error.BadOptions},
        },
        .{
            .request = .{
                .place = .{ .ticket = 1 },
                .question = "Q",
                .options = &none_recommended,
                .asked_by = "a",
            },
            .broken = &.{error.BadOptions},
        },
    };
};

// Each case breaks one or more rules; the refusal is the first of them in
// `board.refusal.order`, and a refused request writes nothing and uses no
// number.
test "a refused question is refused for its first broken rule, and writes nothing" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 1);

    var decision: Decision = undefined;
    for (&test_ask_refusals) |*case| {
        const refusal = testing.first_in_order(case.broken);
        try std.testing.expectError(refusal, ask(&store, &case.request, &testing.now, &decision));
    }
    const board_totals = try test_totals(&store, Statements.ticket_board);
    try std.testing.expectEqual(0, board_totals.open);
    const request: Ask = .{
        .place = .{ .ticket = 1 },
        .question = "Q",
        .options = &test_options,
        .asked_by = "a",
    };
    try ask(&store, &request, &testing.now, &decision);
    try std.testing.expectEqual(1, decision.number);
    try testing.expect_counts(&store);
}

/// The board's counts a limit test sets by SQL: its decided decisions (D-1,
/// asked first, stays its one open one) and the last number given.
const TestCounts = struct {
    decided_count: u32,
    number_last: u32,

    /// SQL that sets these counts on the board's totals only.
    fn sql(comptime counts: TestCounts) [:0]const u8 {
        // D-1 is open and took a number: every decision took one.
        std.debug.assert(counts.decided_count + 1 <= counts.number_last);
        return std.fmt.comptimePrint(
            \\INSERT INTO decision_total (ticket, open, count) VALUES ({d}, 0, {d});
            \\UPDATE sqlite_sequence SET seq = {d} WHERE name = 'decision';
        , .{ Statements.ticket_board, counts.decided_count, counts.number_last });
    }
};

/// Opens a store with TL-1 and one open decision, D-1, asked on it, then sets
/// the board's counts by SQL, for a limit test with no million asks.
fn test_limit_store_open(
    store: *Store,
    directory: *std.testing.TmpDir,
    comptime counts: TestCounts,
) !void {
    try testing.store_open(store, directory);
    errdefer store.close();

    try testing.chain_make(store, 1);
    var decision: Decision = undefined;
    const first: Ask = .{
        .place = .{ .ticket = 1 },
        .question = "Q",
        .options = &test_options,
        .asked_by = "a",
    };
    try ask(store, &first, &testing.now, &decision);
    try std.testing.expectEqual(1, decision.number);
    // With decided decisions set on the board but not on TL-1, the counts
    // check would find the two apart, by design; with none, it passes.
    try store.writer.database.exec(comptime counts.sql());
}

/// Checks that a question breaking a limit and a text rule too is refused
/// for the text, which comes first in the order, then for the limit alone.
fn test_expect_limit(store: *Store) !void {
    var decision: Decision = undefined;
    const blank: Ask = .{
        .place = .{ .ticket = 1 },
        .question = " ",
        .options = &test_options,
        .asked_by = "a",
    };
    const blank_first = testing.first_in_order(&.{ error.DecisionLimit, error.Blank });
    try std.testing.expectError(blank_first, ask(store, &blank, &testing.now, &decision));
    const question_long = comptime testing.repeated("x", board.limits.question_chars_max + 1);
    const long: Ask = .{
        .place = .{ .ticket = 1 },
        .question = question_long,
        .options = &test_options,
        .asked_by = "a",
    };
    const long_first = testing.first_in_order(&.{ error.DecisionLimit, error.TooLong });
    try std.testing.expectError(long_first, ask(store, &long, &testing.now, &decision));
    const more: Ask = .{
        .place = .{ .ticket = 1 },
        .question = "More",
        .options = &test_options,
        .asked_by = "a",
    };
    try std.testing.expectError(error.DecisionLimit, ask(store, &more, &testing.now, &decision));
}

// The counts are set by SQL. With 999,999 decisions on the board, one open and
// the rest decided, so both states count, the next is asked, the 1,000,000th,
// and the one after is refused, after its text. The board's total is set
// alone, with no roll-up rows, so the counts check does not apply.
test "the 1,000,000th decision is asked and the next is refused, after its text" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    const below = board.limits.decision_count_max - 1;
    const counts: TestCounts = .{ .decided_count = below - 1, .number_last = below };
    try test_limit_store_open(&store, &directory, counts);
    defer store.close();

    var decision: Decision = undefined;
    const last: Ask = .{
        .place = .{ .ticket = 1 },
        .question = "Last",
        .options = &test_options,
        .asked_by = "a",
    };
    try ask(&store, &last, &testing.now, &decision);
    try std.testing.expectEqual(board.limits.decision_count_max, decision.number);
    const totals = try test_totals(&store, Statements.ticket_board);
    try std.testing.expectEqual(board.limits.decision_count_max, totals.open + totals.decided);
    try test_expect_limit(&store);
}

// The last number is set by SQL: number 99,999,999 is given, and the next
// question is refused, after its text.
test "decision number 99,999,999 is given and the next is refused, after its text" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    const number_last = board.limits.generated_number_max - 1;
    const counts: TestCounts = .{ .decided_count = 0, .number_last = number_last };
    try test_limit_store_open(&store, &directory, counts);
    defer store.close();

    var decision: Decision = undefined;
    const last: Ask = .{
        .place = .{ .ticket = 1 },
        .question = "Last",
        .options = &test_options,
        .asked_by = "a",
    };
    try ask(&store, &last, &testing.now, &decision);
    try std.testing.expectEqual(board.limits.generated_number_max, decision.number);
    try test_expect_limit(&store);
    try testing.expect_counts(&store);
}

// An agent records two decisions on TL-2, one by its second option and one by
// an "Other" answer with a note: each is decided by that agent, at once,
// with its texts trimmed, and counts as decided on TL-2, TL-1 and the board.
test "an agent's own decision is recorded decided, and counts as decided up its trail" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 2);

    var decision: Decision = undefined;
    const by_option: Record = .{
        .ask = .{
            .place = .{ .ticket = 2 },
            .question = "Which?",
            .options = &test_options,
            .asked_by = " work-kanban",
        },
        .answer = .{ .option_index = 1 },
        .note = "",
    };
    try record(&store, &by_option, &testing.now, &decision);
    const decided = decision.state.decided;
    try std.testing.expectEqual(1, decided.answer.option_index);
    try std.testing.expectEqualStrings("work-kanban", decided.by.agent.slice());
    try std.testing.expectEqualStrings(&testing.now, &decided.at);
    try std.testing.expectEqualStrings("", decided.note.slice());

    const by_other: Record = .{
        .ask = .{
            .place = .{ .ticket = 2 },
            .question = "How?",
            .options = &test_options,
            .asked_by = "work-kanban",
        },
        .answer = .{ .other = " Neither: wait\n" },
        .note = " Chosen for speed. ",
    };
    try record(&store, &by_other, &testing.now, &decision);
    var read_back: Decision = undefined;
    try get(&store.readers[0], decision.number, &read_back);
    const other = read_back.state.decided;
    try std.testing.expectEqualStrings("Neither: wait", other.answer.other.slice());
    try std.testing.expectEqualStrings("Chosen for speed.", other.note.slice());

    for ([_]i64{ Statements.ticket_board, 1, 2 }) |ticket| {
        const totals = try test_totals(&store, ticket);
        try std.testing.expectEqual(0, totals.open);
        try std.testing.expectEqual(2, totals.decided);
    }
    try testing.expect_counts(&store);
}

// A record breaks one or more rules; the refusal is the first in the order,
// with the answer's text among the texts and a bad answer after the options.
test "a refused record is refused for its first broken rule, and writes nothing" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 1);

    const note_long = comptime testing.repeated("x", board.limits.decision_note_chars_max + 1);
    const other_long = comptime testing.repeated("x", board.limits.other_answer_chars_max + 1);
    const one = [_]board.decision.Option{.{ .label = "A", .cost = "C", .recommended = true }};
    const question: Ask = .{
        .place = .{ .ticket = 1 },
        .question = "Q",
        .options = &test_options,
        .asked_by = "a",
    };
    var single = question;
    single.options = &one;
    const Case = struct { request: Record, broken: []const board.refusal.Refusal };
    const cases = [_]Case{
        .{
            .request = .{ .ask = question, .answer = .{ .other = " " }, .note = note_long },
            .broken = &.{ error.Blank, error.TooLong },
        },
        .{
            .request = .{ .ask = question, .answer = .{ .option_index = 2 }, .note = note_long },
            .broken = &.{ error.TooLong, error.BadAnswer },
        },
        .{
            .request = .{ .ask = single, .answer = .{ .other = other_long }, .note = "" },
            .broken = &.{ error.TooLong, error.BadOptions },
        },
        .{
            .request = .{ .ask = single, .answer = .{ .option_index = 2 }, .note = "" },
            .broken = &.{ error.BadOptions, error.BadAnswer },
        },
        .{
            .request = .{ .ask = question, .answer = .{ .option_index = 2 }, .note = "" },
            .broken = &.{error.BadAnswer},
        },
    };
    var decision: Decision = undefined;
    for (&cases) |*case| {
        const refusal = testing.first_in_order(case.broken);
        const recorded = record(&store, &case.request, &testing.now, &decision);
        try std.testing.expectError(refusal, recorded);
    }
    const board_totals = try test_totals(&store, Statements.ticket_board);
    try std.testing.expectEqual(0, board_totals.decided);
    const last: Record = .{ .ask = question, .answer = .{ .option_index = 1 }, .note = "" };
    try record(&store, &last, &testing.now, &decision);
    try std.testing.expectEqual(1, decision.number);
    try testing.expect_counts(&store);
}

// The operator decides D-1 on TL-3 at depth 3 by its first option and D-2 by
// an "Other" answer: each is decided by the operator at that time, and moves
// from open to decided on its ticket, each ticket above it and the board.
test "the operator decides an open decision, which moves to decided up its trail" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 3);

    var decision: Decision = undefined;
    var question = test_question;
    question.place = .{ .ticket = 3 };
    try ask(&store, &question, &testing.now, &decision);
    try ask(&store, &question, &testing.now, &decision);
    const later = "2026-11-23T11:00:00.000Z".*;
    try decide(&store, 1, &.{ .option_index = 0 }, &later, &decision);
    const by_option = decision.state.decided;
    try std.testing.expectEqual(0, by_option.answer.option_index);
    try std.testing.expect(by_option.by == .operator);
    try std.testing.expectEqualStrings(&later, &by_option.at);
    try decide(&store, 2, &.{ .other = " Neither \n" }, &later, &decision);
    try std.testing.expectEqualStrings("Neither", decision.state.decided.answer.other.slice());

    for ([_]i64{ Statements.ticket_board, 1, 2, 3 }) |ticket| {
        const totals = try test_totals(&store, ticket);
        try std.testing.expectEqual(0, totals.open);
        try std.testing.expectEqual(2, totals.decided);
    }
    try testing.expect_counts(&store);
}

// The same answer again, by option or by the same "Other" text after the
// trim, changes nothing, even on a decision an agent recorded: who and when
// stay. Another answer is `AlreadyDecided`.
test "the same answer again changes nothing, and another is AlreadyDecided" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 1);

    var decision: Decision = undefined;
    const question = test_question;
    try ask(&store, &question, &testing.now, &decision);
    try decide(&store, 1, &.{ .other = "Wait" }, &testing.now, &decision);
    const later = "2026-11-23T11:00:00.000Z".*;
    try decide(&store, 1, &.{ .other = " Wait " }, &later, &decision);
    try std.testing.expectEqualStrings(&testing.now, &decision.state.decided.at);
    const other = decide(&store, 1, &.{ .other = "Go" }, &later, &decision);
    try std.testing.expectError(error.AlreadyDecided, other);

    const recorded: Record = .{ .ask = question, .answer = .{ .option_index = 1 }, .note = "Why" };
    try record(&store, &recorded, &testing.now, &decision);
    try decide(&store, 2, &.{ .option_index = 1 }, &later, &decision);
    try std.testing.expectEqualStrings("a", decision.state.decided.by.agent.slice());
    try std.testing.expectEqualStrings("Why", decision.state.decided.note.slice());
    const option = decide(&store, 2, &.{ .option_index = 0 }, &later, &decision);
    try std.testing.expectError(error.AlreadyDecided, option);

    const totals = try test_totals(&store, Statements.ticket_board);
    try std.testing.expectEqual(0, totals.open);
    try std.testing.expectEqual(2, totals.decided);
    try testing.expect_counts(&store);
}

// Each case breaks one or more rules; the refusal is the first in the order:
// the decision, the "Other" text, the answer, then its state.
test "a refused decide is refused for its first broken rule, and changes nothing" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 1);

    var decision: Decision = undefined;
    const question = test_question;
    try ask(&store, &question, &testing.now, &decision);
    try ask(&store, &question, &testing.now, &decision);
    try decide(&store, 2, &.{ .option_index = 0 }, &testing.now, &decision);
    const other_long = comptime testing.repeated("x", board.limits.other_answer_chars_max + 1);
    const Case = struct {
        number: u32,
        answer: board.decision.Answer,
        broken: []const board.refusal.Refusal,
    };
    const cases = [_]Case{
        .{ .number = 3, .answer = .{ .other = " " }, .broken = &.{ error.NotFound, error.Blank } },
        .{ .number = 1, .answer = .{ .other = " " }, .broken = &.{error.Blank} },
        .{
            .number = 2,
            .answer = .{ .other = other_long },
            .broken = &.{ error.TooLong, error.AlreadyDecided },
        },
        .{ .number = 1, .answer = .{ .option_index = 2 }, .broken = &.{error.BadAnswer} },
        .{
            .number = 2,
            .answer = .{ .option_index = 2 },
            .broken = &.{ error.BadAnswer, error.AlreadyDecided },
        },
        .{ .number = 2, .answer = .{ .option_index = 1 }, .broken = &.{error.AlreadyDecided} },
    };
    for (&cases) |*case| {
        const refusal = testing.first_in_order(case.broken);
        const decided = decide(&store, case.number, &case.answer, &testing.now, &decision);
        try std.testing.expectError(refusal, decided);
    }
    try get(&store.readers[0], 1, &decision);
    try std.testing.expect(decision.state == .open);
    try get(&store.readers[0], 2, &decision);
    try std.testing.expectEqual(0, decision.state.decided.answer.option_index);
    try std.testing.expect(decision.state.decided.by == .operator);
    try std.testing.expectEqualStrings(&testing.now, &decision.state.decided.at);
    const totals = try test_totals(&store, Statements.ticket_board);
    try std.testing.expectEqual(1, totals.open);
    try std.testing.expectEqual(1, totals.decided);
    try testing.expect_counts(&store);
}

// A decision missing one of its roll-up rows is a damaged file: deciding it
// is `Corrupt`, and the totals stay as they were.
test "a decision missing a roll-up row is Corrupt to decide" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 2);

    var decision: Decision = undefined;
    var question = test_question;
    question.place = .{ .ticket = 2 };
    try ask(&store, &question, &testing.now, &decision);
    try store.writer.database.exec("DELETE FROM decision_rollup WHERE ancestor = 1");
    const answer: board.decision.Answer = .{ .option_index = 0 };
    try std.testing.expectError(error.Corrupt, decide(&store, 1, &answer, &testing.now, &decision));
    const totals = try test_totals(&store, Statements.ticket_board);
    try std.testing.expectEqual(1, totals.open);
    try std.testing.expectEqual(0, totals.decided);
}

// A decision on the board is decided and reopened like any other: each moves
// it between the board's totals, its only roll-up row. A second roll-up row,
// on a ticket, makes it Corrupt to decide, as a missing row does for a
// decision on a ticket.
test "a decision on the board is decided and reopened on the board's totals alone" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 1);

    var decision: Decision = undefined;
    var question = test_question;
    question.place = .board;
    try ask(&store, &question, &testing.now, &decision);
    const answer: board.decision.Answer = .{ .option_index = 0 };
    try decide(&store, 1, &answer, &testing.now, &decision);
    try std.testing.expect(decision.place == .board);
    var totals = try test_totals(&store, Statements.ticket_board);
    try std.testing.expectEqual(0, totals.open);
    try std.testing.expectEqual(1, totals.decided);
    try testing.expect_counts(&store);

    try reopen(&store, 1, &decision);
    try std.testing.expect(decision.place == .board);
    totals = try test_totals(&store, Statements.ticket_board);
    try std.testing.expectEqual(1, totals.open);
    try std.testing.expectEqual(0, totals.decided);
    try testing.expect_counts(&store);

    // TL-1 has a total too, so only the count of roll-up rows can make the
    // decide Corrupt.
    try store.writer.database.exec(
        \\INSERT INTO decision_rollup (ancestor, open, decision) VALUES (1, 1, 1);
        \\INSERT INTO decision_total (ticket, open, count) VALUES (1, 1, 1);
    );
    try std.testing.expectError(error.Corrupt, decide(&store, 1, &answer, &testing.now, &decision));
    // The refused decide changed nothing. The counts check is not run: the
    // file is damaged on purpose.
    try get(&store.readers[0], 1, &decision);
    try std.testing.expect(decision.state == .open);
    totals = try test_totals(&store, Statements.ticket_board);
    try std.testing.expectEqual(1, totals.open);
    try std.testing.expectEqual(0, totals.decided);
    totals = try test_totals(&store, 1);
    try std.testing.expectEqual(1, totals.open);
}

// D-1 decided by the operator and D-2 recorded by an agent, both on TL-2, are
// each reopened: answer, who and note are cleared, and each moves from
// decided back to open on TL-2, TL-1 and the board. Reopening an open one
// changes nothing; then it is decided again with another answer.
test "a decided decision is reopened, whoever decided it, and moves back to open" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 2);

    var decision: Decision = undefined;
    var question = test_question;
    question.place = .{ .ticket = 2 };
    try ask(&store, &question, &testing.now, &decision);
    try decide(&store, 1, &.{ .option_index = 0 }, &testing.now, &decision);
    const recorded: Record = .{ .ask = question, .answer = .{ .other = "Wait" }, .note = "Why" };
    try record(&store, &recorded, &testing.now, &decision);

    try reopen(&store, 1, &decision);
    try std.testing.expect(decision.state == .open);
    try reopen(&store, 2, &decision);
    try std.testing.expect(decision.state == .open);
    try std.testing.expectEqualStrings("Q", decision.question.slice());
    try std.testing.expectEqual(2, decision.option_count);
    for ([_]i64{ Statements.ticket_board, 1, 2 }) |ticket| {
        const totals = try test_totals(&store, ticket);
        try std.testing.expectEqual(2, totals.open);
        try std.testing.expectEqual(0, totals.decided);
    }

    try reopen(&store, 1, &decision);
    try std.testing.expect(decision.state == .open);
    try decide(&store, 1, &.{ .option_index = 1 }, &testing.now, &decision);
    try std.testing.expectEqual(1, decision.state.decided.answer.option_index);
    const totals = try test_totals(&store, Statements.ticket_board);
    try std.testing.expectEqual(1, totals.open);
    try std.testing.expectEqual(1, totals.decided);
    try testing.expect_counts(&store);
}

// A decision not on the board is `NotFound`; one missing a roll-up row is a
// damaged file, `Corrupt`, with its totals as they were.
test "reopening a decision not on the board is NotFound, and a damaged one Corrupt" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 1);

    var decision: Decision = undefined;
    try std.testing.expectError(error.NotFound, reopen(&store, 1, &decision));
    try ask(&store, &test_question, &testing.now, &decision);
    try decide(&store, 1, &.{ .option_index = 0 }, &testing.now, &decision);
    try std.testing.expectError(error.NotFound, reopen(&store, 2, &decision));
    try store.writer.database.exec("DELETE FROM decision_rollup WHERE ancestor = 0");
    try std.testing.expectError(error.Corrupt, reopen(&store, 1, &decision));
    // The reopen of the decision's own row was rolled back with the rest.
    try get(&store.readers[0], 1, &decision);
    try std.testing.expectEqual(0, decision.state.decided.answer.option_index);
    try std.testing.expect(decision.state.decided.by == .operator);
    const totals = try test_totals(&store, 1);
    try std.testing.expectEqual(0, totals.open);
    try std.testing.expectEqual(1, totals.decided);
}

// A ticket with an open and a decided decision is removed, at depth 1 and at
// depth 32: its decisions are gone, and so are its counts on every ticket
// above it, on the board and of its own.
test "a removed ticket takes its decisions and their counts with it, at depth 1 and 32" {
    for ([_]u32{ 1, board.limits.depth_max }) |depth| {
        var directory = testing.temporary_directory();
        defer directory.cleanup();
        var store: Store = undefined;
        try testing.store_open(&store, &directory);
        defer store.close();
        try testing.chain_make(&store, depth);

        var decision: Decision = undefined;
        var question = test_question;
        question.place = .{ .ticket = depth };
        try ask(&store, &question, &testing.now, &decision);
        try ask(&store, &question, &testing.now, &decision);
        try decide(&store, 2, &.{ .option_index = 0 }, &testing.now, &decision);
        try tickets.remove(&store, depth);

        try std.testing.expectError(error.NotFound, get(&store.readers[0], 1, &decision));
        try std.testing.expectError(error.NotFound, get(&store.readers[0], 2, &decision));
        var ticket: i64 = Statements.ticket_board;
        while (ticket <= depth) : (ticket += 1) {
            const totals = try test_totals(&store, ticket);
            try std.testing.expectEqual(0, totals.open);
            try std.testing.expectEqual(0, totals.decided);
        }
        const rows = "SELECT count(*) FROM decision_total WHERE ticket = ?1";
        var left = try store.writer.database.prepare(rows);
        defer left.finalize();
        try left.bind_all(&.{.{ .integer = depth }});
        try std.testing.expectEqual(.row, try left.step());
        try std.testing.expectEqual(0, left.column_integer(0));
        try testing.expect_counts(&store);
    }
}

// TL-2 under TL-1 has an open decision; TL-1's open total is damaged to 0, and
// then, apart, TL-2's own total is damaged to 0. Each remove is `Corrupt` and
// removes nothing: the ticket, its decision and every total stay.
test "a remove under a damaged decision total is Corrupt and removes nothing" {
    const damages = [_][:0]const u8{
        "UPDATE decision_total SET count = 0 WHERE ticket = 1 AND open = 1",
        "UPDATE decision_total SET count = 0 WHERE ticket = 2 AND open = 1",
    };
    for (damages) |damage| {
        var directory = testing.temporary_directory();
        defer directory.cleanup();
        var store: Store = undefined;
        try testing.store_open(&store, &directory);
        defer store.close();
        try testing.chain_make(&store, 2);

        var decision: Decision = undefined;
        var question = test_question;
        question.place = .{ .ticket = 2 };
        try ask(&store, &question, &testing.now, &decision);
        try store.writer.database.exec(damage);
        try std.testing.expectError(error.Corrupt, tickets.remove(&store, 2));
        try get(&store.readers[0], 1, &decision);
        try std.testing.expectEqual(2, decision.place.ticket.number);
        const board_totals = try test_totals(&store, Statements.ticket_board);
        try std.testing.expectEqual(1, board_totals.open);
    }
}

/// Reads every page `cursor` starts, to the end, into `numbers`, checking
/// each page's totals against `totals`; gives the numbers read.
fn test_list_all(
    store: *Store,
    cursor_first: ListCursor,
    totals: Totals,
    numbers: []u32,
) ![]const u32 {
    var cursor = cursor_first;
    var count: u32 = 0;
    var page: Page = undefined;
    // Each page but the last is full, so this many reads reach the end.
    const numbers_count: u32 = @intCast(numbers.len);
    const page_count_max = @divFloor(numbers_count, board.limits.decision_page_decision_count) + 2;
    for (0..page_count_max) |_| {
        try list(&store.readers[0], &cursor, &page);
        try std.testing.expectEqual(totals.open, page.totals.open);
        try std.testing.expectEqual(totals.decided, page.totals.decided);
        for (page.slice()) |*decision| {
            numbers[count] = decision.number;
            count += 1;
        }
        cursor.after = page.next orelse break;
    } else return error.TestUnexpectedResult;
    return numbers[0..count];
}

// A decision on TL-32 at depth 32 shows in the open list of TL-32, of every
// ticket above it and of the board, with its ticket's name and options; the
// decided lists are empty, and every page carries the scope's totals.
test "a decision at depth 32 is listed on every ticket above it and on the board" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, board.limits.depth_max);

    var decision: Decision = undefined;
    var question = test_question;
    question.place = .{ .ticket = board.limits.depth_max };
    try ask(&store, &question, &testing.now, &decision);
    var page: Page = undefined;
    var ticket: u32 = 0;
    while (ticket <= board.limits.depth_max) : (ticket += 1) {
        const scope: ?u32 = if (ticket == 0) null else ticket;
        try list(&store.readers[0], &.{ .ticket = scope, .state = .open, .after = null }, &page);
        try std.testing.expectEqual(1, page.decision_count);
        try std.testing.expectEqual(null, page.next);
        try std.testing.expectEqual(1, page.totals.open);
        try std.testing.expectEqual(0, page.totals.decided);
        const listed = &page.decisions[0];
        try std.testing.expectEqual(board.limits.depth_max, listed.place.ticket.number);
        try std.testing.expectEqualStrings("Level", listed.place.ticket.name.slice());
        try std.testing.expectEqualStrings("Another disk", listed.options[1].label.slice());
        try list(&store.readers[0], &.{ .ticket = scope, .state = .decided, .after = null }, &page);
        try std.testing.expectEqual(0, page.decision_count);
    }
    try testing.expect_counts(&store);
}

// 45 decisions on TL-1: the open list pages them oldest first, a page at a
// time, each once; once all are decided, the decided list pages them newest
// first.
test "decisions page to the end, open oldest first and decided newest first" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 1);

    const count = 45;
    var decision: Decision = undefined;
    for (0..count) |_| try ask(&store, &test_question, &testing.now, &decision);
    var numbers: [count + 1]u32 = undefined;
    const open_first: ListCursor = .{ .ticket = 1, .state = .open, .after = null };
    const open_totals: Totals = .{ .open = count, .decided = 0 };
    const open = try test_list_all(&store, open_first, open_totals, &numbers);
    try std.testing.expectEqual(count, open.len);
    for (open, 1..) |number, expected| try std.testing.expectEqual(expected, number);

    var number: u32 = 1;
    while (number <= count) : (number += 1) {
        try decide(&store, number, &.{ .option_index = 0 }, &testing.now, &decision);
    }
    const decided_first: ListCursor = .{ .ticket = null, .state = .decided, .after = null };
    const decided_totals: Totals = .{ .open = 0, .decided = count };
    const decided = try test_list_all(&store, decided_first, decided_totals, &numbers);
    try std.testing.expectEqual(count, decided.len);
    for (decided, 0..) |listed, index| try std.testing.expectEqual(count - index, listed);
    try testing.expect_counts(&store);
}

// Ten more open decisions than a page holds. After the first page, D-5
// (already seen) and the fifth decision past the page (not yet seen) are
// decided, and the second is then reopened. The rest of the open list gives
// the ten past the page, each once: no decision that stayed open is skipped
// or repeated.
test "paging open decisions while some are decided and reopened skips and repeats none" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 1);

    const page_decision_count = board.limits.decision_page_decision_count;
    var decision: Decision = undefined;
    for (0..page_decision_count + 10) |_| try ask(&store, &test_question, &testing.now, &decision);
    var page: Page = undefined;
    try list(&store.readers[0], &.{ .ticket = 1, .state = .open, .after = null }, &page);
    try std.testing.expectEqual(page_decision_count, page.next.?);
    try decide(&store, 5, &.{ .option_index = 0 }, &testing.now, &decision);
    try decide(&store, page_decision_count + 5, &.{ .option_index = 0 }, &testing.now, &decision);
    try reopen(&store, page_decision_count + 5, &decision);
    var cursor: ListCursor = .{ .ticket = 1, .state = .open, .after = page.next };
    try list(&store.readers[0], &cursor, &page);
    try std.testing.expectEqual(10, page.decision_count);
    try std.testing.expectEqual(null, page.next);
    for (page.slice(), page_decision_count + 1..) |*listed, expected| {
        try std.testing.expectEqual(expected, listed.number);
    }
    try std.testing.expectEqual(page_decision_count + 10 - 1, page.totals.open);
    try std.testing.expectEqual(1, page.totals.decided);
    cursor.state = .decided;
    cursor.after = null;
    try list(&store.readers[0], &cursor, &page);
    try std.testing.expectEqual(1, page.decision_count);
    try std.testing.expectEqual(5, page.decisions[0].number);
    try testing.expect_counts(&store);
}

test "a list of a ticket not on the board is NotFound" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var page: Page = undefined;
    const cursor: ListCursor = .{ .ticket = 1, .state = .open, .after = null };
    try std.testing.expectError(error.NotFound, list(&store.readers[0], &cursor, &page));
    const board_cursor: ListCursor = .{ .ticket = null, .state = .open, .after = null };
    try list(&store.readers[0], &board_cursor, &page);
    try std.testing.expectEqual(0, page.decision_count);
    try std.testing.expectEqual(0, page.totals.open);
}

// TL-1 and its sibling TL-2 at the top each hold a decision. TL-1's page and
// totals show only its own, the board's show both: a list keeps to its scope.
test "a list and its totals keep to their scope" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var made: Ticket = undefined;
    for (0..2) |_| {
        const new: tickets.New = .{ .parent = null, .name = "Card", .dates = null };
        try tickets.create(&store, &new, &testing.now, &made);
    }

    var decision: Decision = undefined;
    try ask(&store, &test_question, &testing.now, &decision);
    var sibling = test_question;
    sibling.place = .{ .ticket = 2 };
    try ask(&store, &sibling, &testing.now, &decision);
    var page: Page = undefined;
    try list(&store.readers[0], &.{ .ticket = 1, .state = .open, .after = null }, &page);
    try std.testing.expectEqual(1, page.decision_count);
    try std.testing.expectEqual(1, page.decisions[0].place.ticket.number);
    try std.testing.expectEqual(1, page.totals.open);
    try list(&store.readers[0], &.{ .ticket = null, .state = .open, .after = null }, &page);
    try std.testing.expectEqual(2, page.decision_count);
    try std.testing.expectEqual(2, page.totals.open);
    try testing.expect_counts(&store);
}

// A decision asked on the board and one recorded there read back on the
// board, are listed at the top in their states and under no ticket, and count
// on the board alone: in the top level's totals, on no card and no ticket.
test "a decision asked or recorded on the board counts on the board alone" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 2);

    var decision: Decision = undefined;
    var on_board = test_question;
    on_board.place = .board;
    try ask(&store, &on_board, &testing.now, &decision);
    try std.testing.expectEqual(1, decision.number);
    try std.testing.expect(decision.place == .board);
    const recorded: Record = .{ .ask = on_board, .answer = .{ .option_index = 0 }, .note = "" };
    try record(&store, &recorded, &testing.now, &decision);
    try std.testing.expect(decision.place == .board);

    var page: Page = undefined;
    try list(&store.readers[0], &.{ .ticket = null, .state = .open, .after = null }, &page);
    try std.testing.expectEqual(1, page.decision_count);
    try std.testing.expect(page.decisions[0].place == .board);
    try list(&store.readers[0], &.{ .ticket = null, .state = .decided, .after = null }, &page);
    try std.testing.expectEqual(1, page.decision_count);
    try std.testing.expectEqual(2, page.decisions[0].number);
    try std.testing.expect(page.decisions[0].place == .board);
    for ([_]board.decision.State{ .open, .decided }) |state| {
        try list(&store.readers[0], &.{ .ticket = 1, .state = state, .after = null }, &page);
        try std.testing.expectEqual(0, page.decision_count);
    }

    var level: levels.Level = undefined;
    try levels.get_level(&store.readers[0], null, &level);
    try std.testing.expectEqual(1, level.decisions.open);
    try std.testing.expectEqual(1, level.decisions.decided);
    try std.testing.expectEqual(0, level.columns.get(.backlog).page.cards[0].decision_open_count);
    for ([_]i64{ 1, 2 }) |ticket| {
        const totals = try test_totals(&store, ticket);
        try std.testing.expectEqual(0, totals.open);
        try std.testing.expectEqual(0, totals.decided);
    }
    try testing.expect_counts(&store);
}

// A chain TL-1, TL-2, TL-3 with an open decision on TL-3 and one on TL-2 that
// is decided. At the top the level counts the board's decisions and TL-1's
// card counts its open one below it; TL-1's level counts its own scope, and
// TL-2's card there counts the open one on TL-3. After the open one is
// decided, no card counts an open decision.
test "a level gives its scope's decision totals and each card its open ones" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 3);

    var decision: Decision = undefined;
    var on_third = test_question;
    on_third.place = .{ .ticket = 3 };
    try ask(&store, &on_third, &testing.now, &decision);
    var on_second = test_question;
    on_second.place = .{ .ticket = 2 };
    try ask(&store, &on_second, &testing.now, &decision);
    try decide(&store, 2, &.{ .option_index = 0 }, &testing.now, &decision);

    var level: levels.Level = undefined;
    try levels.get_level(&store.readers[0], null, &level);
    try std.testing.expectEqual(1, level.decisions.open);
    try std.testing.expectEqual(1, level.decisions.decided);
    try std.testing.expectEqual(1, level.columns.get(.backlog).page.cards[0].decision_open_count);
    try levels.get_level(&store.readers[0], 1, &level);
    try std.testing.expectEqual(1, level.decisions.open);
    try std.testing.expectEqual(1, level.decisions.decided);
    try std.testing.expectEqual(1, level.columns.get(.backlog).page.cards[0].decision_open_count);
    try levels.get_level(&store.readers[0], 3, &level);
    try std.testing.expectEqual(1, level.decisions.open);
    try std.testing.expectEqual(0, level.decisions.decided);

    try decide(&store, 1, &.{ .option_index = 1 }, &testing.now, &decision);
    try levels.get_level(&store.readers[0], 1, &level);
    try std.testing.expectEqual(0, level.decisions.open);
    try std.testing.expectEqual(2, level.decisions.decided);
    try std.testing.expectEqual(0, level.columns.get(.backlog).page.cards[0].decision_open_count);
    try levels.get_level(&store.readers[0], null, &level);
    try std.testing.expectEqual(0, level.decisions.open);
    try std.testing.expectEqual(2, level.decisions.decided);
    try std.testing.expectEqual(0, level.columns.get(.backlog).page.cards[0].decision_open_count);
    try testing.expect_counts(&store);
}

/// A damage by SQL and how many mismatches the counts check finds in it.
const TestCountDamage = struct { sql: [:0]const u8, mismatches: u32 };

/// Damages to a file with two decisions on TL-2 under TL-1, D-1 open and D-2
/// decided, each found by the decision check meant for it.
const test_count_damages = [_]TestCountDamage{
    // A roll-up row missing: the roll-up check, and the totals check for
    // TL-1's open total that counts it.
    .{
        .sql = "DELETE FROM decision_rollup WHERE ancestor = 1 AND decision = 1",
        .mismatches = 2,
    },
    // A roll-up row in the wrong state: the roll-up check (one row missing
    // and one extra), and the totals check for TL-1's two totals.
    .{
        .sql = "UPDATE decision_rollup SET open = 0 WHERE ancestor = 1 AND decision = 1",
        .mismatches = 4,
    },
    // The two decisions' rows under TL-1 swap states, so every total
    // still agrees: the roll-up check alone, for two rows missing and two
    // extra.
    .{
        .sql = "UPDATE decision_rollup SET open = 1 - open WHERE ancestor = 1",
        .mismatches = 4,
    },
    // A board total wrong: the totals check alone.
    .{
        .sql = "UPDATE decision_total SET count = 5 WHERE ticket = 0 AND open = 1",
        .mismatches = 1,
    },
    // A total missing, and one at 0 where rows are, which is the same.
    .{ .sql = "DELETE FROM decision_total WHERE ticket = 2 AND open = 0", .mismatches = 1 },
    .{
        .sql = "UPDATE decision_total SET count = 0 WHERE ticket = 2 AND open = 0",
        .mismatches = 1,
    },
    // A total of a ticket not on the board: the totals check, for a count
    // with no rows, and the removed-ticket check.
    .{
        .sql = "INSERT INTO decision_total (ticket, open, count) VALUES (9, 1, 1)",
        .mismatches = 2,
    },
    // The same at 0: the removed-ticket check alone.
    .{
        .sql = "INSERT INTO decision_total (ticket, open, count) VALUES (9, 1, 0)",
        .mismatches = 1,
    },
};

// Two decisions on TL-2 under TL-1, one open and one decided, give no
// mismatch; each damage by SQL is found, each by the decision check meant for
// it.
test "the counts check finds each decision count that disagrees" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    try testing.chain_make(&store, 2);

    var decision: Decision = undefined;
    var question = test_question;
    question.place = .{ .ticket = 2 };
    try ask(&store, &question, &testing.now, &decision);
    try ask(&store, &question, &testing.now, &decision);
    try decide(&store, 2, &.{ .option_index = 0 }, &testing.now, &decision);
    try std.testing.expectEqual(0, try testing.mismatch_count(&store));
    for (test_count_damages) |case| {
        try store.writer.database.exec("SAVEPOINT damage");
        try store.writer.database.exec(case.sql);
        const mismatches = try testing.mismatch_count(&store);
        std.testing.expectEqual(case.mismatches, mismatches) catch |failure| {
            std.debug.print("case: {s}\n", .{case.sql});
            return failure;
        };
        try store.writer.database.exec("ROLLBACK TO damage");
        try store.writer.database.exec("RELEASE damage");
    }
}

/// One damage to a file with `ask_count` open decisions on TL-1 (D-1 first),
/// and the read that must find it `Corrupt`.
const TestDamage = struct {
    sql: [:0]const u8,
    read: enum { list_open, list_decided, list_board, level_top },
    ask_count: u32 = 1,
};

/// A file's decision rows that disagree, which only damage makes: each
/// refused as `Corrupt` by the read that meets it, not trusted.
const test_damages = [_]TestDamage{
    // The roll-up row and TL-1's total say decided, the decision says open:
    // the totals agree with the rows, so only the state check finds it.
    .{
        .sql = "UPDATE decision_rollup SET open = 0 WHERE ancestor = 1;" ++
            "UPDATE decision_total SET open = 0 WHERE ticket = 1",
        .read = .list_decided,
    },
    // TL-1's open total below its rows, and above them.
    .{ .sql = "UPDATE decision_total SET count = 0 WHERE ticket = 1", .read = .list_open },
    .{ .sql = "UPDATE decision_total SET count = 2 WHERE ticket = 1", .read = .list_open },
    // A full page with more after it, against a total of only the page.
    .{
        .sql = std.fmt.comptimePrint(
            "UPDATE decision_total SET count = {d} WHERE ticket = 1",
            .{board.limits.decision_page_decision_count},
        ),
        .read = .list_open,
        .ask_count = board.limits.decision_page_decision_count + 1,
    },
    // The board's open total past the limit.
    .{
        .sql = std.fmt.comptimePrint(
            "UPDATE decision_total SET count = {d} WHERE ticket = 0",
            .{board.limits.decision_count_max + 1},
        ),
        .read = .list_board,
    },
    // TL-1's card counting more open decisions than the top level.
    .{ .sql = "UPDATE decision_total SET count = 0 WHERE ticket = 0", .read = .level_top },
};

// Each damage, on its own file, makes the read that meets it `Corrupt`: a
// damaged file is refused, never trusted into an assert.
test "decision reads refuse rows that disagree as Corrupt" {
    for (test_damages) |damage| {
        var directory = testing.temporary_directory();
        defer directory.cleanup();
        var store: Store = undefined;
        try testing.store_open(&store, &directory);
        defer store.close();
        try testing.chain_make(&store, 1);

        var decision: Decision = undefined;
        for (0..damage.ask_count) |_| try ask(&store, &test_question, &testing.now, &decision);
        try store.writer.database.exec(damage.sql);
        const reader = &store.readers[0];
        var page: Page = undefined;
        var level: levels.Level = undefined;
        const refused = switch (damage.read) {
            .list_open => list(reader, &.{ .ticket = 1, .state = .open, .after = null }, &page),
            .list_decided => list(
                reader,
                &.{ .ticket = 1, .state = .decided, .after = null },
                &page,
            ),
            .list_board => list(reader, &.{ .ticket = null, .state = .open, .after = null }, &page),
            .level_top => levels.get_level(reader, null, &level),
        };
        std.testing.expectError(error.Corrupt, refused) catch |failure| {
            std.debug.print("case: {s}\n", .{damage.sql});
            return failure;
        };
    }
}
