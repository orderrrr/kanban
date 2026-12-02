//! The board's operations, each one call to the store: what an HTTP route and
//! an MCP tool both do once their input is parsed, so the two cannot disagree.
//! A read runs on the request thread's own reader; a change takes its turn at
//! the store's one writer. A change ends with `end_committed` only after its
//! store call succeeds, and with `end_refused` (an `errdefer`) otherwise, so
//! only a change that commits is counted for the event streams. A result
//! goes in the worker's result slot, and the operation gives a pointer to it,
//! valid until the next operation on that slot. An operation takes the slot
//! only, not the whole worker, so it cannot touch the request's buffers.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const Worker = @import("Worker.zig");
const Changes = @import("Changes.zig");

/// The level under `parent` (null for the top).
pub fn get_level(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    parent: ?u32,
) store.levels.ReadError!*const store.levels.Level {
    if (parent) |number| std.debug.assert(number >= 1);
    result_slot.* = .{ .level = undefined };
    const result = &result_slot.level;
    try store.levels.get_level(reader, parent, result);
    if (parent) |number| {
        std.debug.assert(result.parent.?.ticket.number == number);
    } else {
        std.debug.assert(result.parent == null);
    }
    return result;
}

/// The page of `column` after the cursor `after`, which an earlier page gave:
/// up to `card_count_limit` cards, at most a page.
pub fn list_column(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    column: store.levels.Column,
    after: *const store.levels.Cursor,
    card_count_limit: u32,
) store.levels.ReadError!*const store.levels.ColumnPage {
    if (column.parent) |number| std.debug.assert(number >= 1);
    std.debug.assert(card_count_limit >= 1);
    std.debug.assert(card_count_limit <= board.limits.column_page_card_count);
    std.debug.assert(after.number >= 1);
    std.debug.assert(after.number <= board.limits.generated_number_max);
    std.debug.assert(board.rank.is_key(after.rank()));
    result_slot.* = .{ .column_page = undefined };
    const result = &result_slot.column_page;
    try store.levels.list_column(reader, column, after, card_count_limit, result);
    result.assert_limited(card_count_limit);
    return result;
}

/// The first page of `column`: its first `card_count_limit` cards, at most a
/// page, and the cursor past them when more follow.
pub fn list_column_first(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    column: store.levels.Column,
    card_count_limit: u32,
) store.levels.ReadError!*const store.levels.ColumnPage {
    if (column.parent) |number| std.debug.assert(number >= 1);
    std.debug.assert(card_count_limit >= 1);
    std.debug.assert(card_count_limit <= board.limits.column_page_card_count);
    result_slot.* = .{ .column_page = undefined };
    const result = &result_slot.column_page;
    try store.levels.list_column_first(reader, column, card_count_limit, result);
    result.assert_limited(card_count_limit);
    return result;
}

/// Ticket `number` with the tickets above it.
pub fn get_ticket(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    number: u32,
) store.levels.ReadError!*const Worker.TicketTrail {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket_trail = undefined };
    const result = &result_slot.ticket_trail;
    try store.levels.get_ticket(reader, number, &result.ticket, &result.trail);
    std.debug.assert(result.ticket.number == number);
    return result;
}

/// Makes the ticket `new` at the bottom of Backlog.
pub fn create_ticket(
    changes: *Changes,
    result_slot: *Worker.Result,
    new: *const store.tickets.New,
) store.tickets.CreateError!*const store.Ticket {
    if (new.parent) |parent| std.debug.assert(parent >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        errdefer changes.end_refused();

        try store.tickets.create(changes.store, new, &now, result);
        changes.end_committed();
    }
    std.debug.assert(result.number >= 1);
    std.debug.assert(result.parent == new.parent);
    std.debug.assert(result.stage == .backlog);
    return result;
}

/// Renames ticket `number` to `name`.
pub fn rename_ticket(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    name: []const u8,
) store.tickets.RenameError!*const store.Ticket {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        errdefer changes.end_refused();

        try store.tickets.rename(changes.store, number, name, &now, result);
        changes.end_committed();
    }
    std.debug.assert(result.number == number);
    std.debug.assert(result.name().len >= 1);
    return result;
}

/// Schedules ticket `number` on `dates`, or clears its schedule when null.
pub fn set_schedule(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    dates: ?*const store.tickets.Dates,
) store.tickets.SetScheduleError!*const store.Ticket {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        errdefer changes.end_refused();

        try store.tickets.set_schedule(changes.store, number, dates, &now, result);
        changes.end_committed();
    }
    std.debug.assert(result.number == number);
    std.debug.assert((dates == null) == (result.schedule == .none));
    return result;
}

/// Sets ticket `number`'s description to `description`.
pub fn set_description(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    description: []const u8,
) store.tickets.SetDescriptionError!*const store.Ticket {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        errdefer changes.end_refused();

        try store.tickets.set_description(changes.store, number, description, &now, result);
        changes.end_committed();
    }
    std.debug.assert(result.number == number);
    // The store keeps the description trimmed.
    std.debug.assert(result.description().len <= description.len);
    return result;
}

/// Moves ticket `number` to `position`.
pub fn move_ticket(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    position: store.tickets.Position,
) store.tickets.MoveError!*const store.Ticket {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        errdefer changes.end_refused();

        try store.tickets.move(changes.store, number, position, &now, result);
        changes.end_committed();
    }
    std.debug.assert(result.number == number);
    std.debug.assert(result.stage == position.stage);
    return result;
}

/// Sets ticket `number`'s colour to the one `colour_name` names, or clears
/// it when null.
pub fn set_colour(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    colour_name: ?[]const u8,
) store.tickets.SetColourError!*const store.Ticket {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        errdefer changes.end_refused();

        try store.tickets.set_colour(changes.store, number, colour_name, &now, result);
        changes.end_committed();
    }
    std.debug.assert(result.number == number);
    std.debug.assert((colour_name == null) == (result.colour == null));
    return result;
}

/// Removes ticket `number`, which has no sub-tickets.
pub fn remove_ticket(changes: *Changes, number: u32) store.tickets.RemoveError!void {
    std.debug.assert(number >= 1);
    {
        // A removal stamps no time; it only takes its turn at the writer.
        _ = changes.begin();
        errdefer changes.end_refused();

        try store.tickets.remove(changes.store, number);
        changes.end_committed();
    }
}

/// The page of comments `cursor` names, newest first.
pub fn list_comments(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    cursor: *const store.levels.CommentCursor,
) store.levels.ReadError!*const store.levels.CommentPage {
    std.debug.assert(cursor.ticket >= 1);
    if (cursor.before) |before| std.debug.assert(before >= 1);
    result_slot.* = .{ .comment_page = undefined };
    const result = &result_slot.comment_page;
    try store.levels.list_comments(reader, cursor, result);
    std.debug.assert(result.comment_count <= board.limits.comment_page_comment_count);
    // A page with more after it is full, and `next` is its last comment; the
    // page is newest first, all before the cursor.
    if (result.next) |next| {
        std.debug.assert(result.comment_count == board.limits.comment_page_comment_count);
        std.debug.assert(next == result.slice()[result.comment_count - 1].comment.number);
    }
    var newer: ?u32 = cursor.before;
    for (result.slice()) |*given| {
        if (newer) |number| std.debug.assert(given.comment.number < number);
        newer = given.comment.number;
    }
    return result;
}

/// Adds a comment with `text` to ticket `number`.
pub fn add_comment(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    text: []const u8,
) store.comments.AddError!*const store.Comment {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .comment = undefined };
    const result = &result_slot.comment;
    {
        const now = changes.begin();
        errdefer changes.end_refused();

        try store.comments.add(changes.store, number, text, &now, result);
        changes.end_committed();
    }
    std.debug.assert(result.number >= 1);
    std.debug.assert(result.ticket == number);
    // The store keeps the text trimmed, and refuses it blank.
    std.debug.assert(result.text().len >= 1);
    std.debug.assert(result.text().len <= text.len);
    return result;
}

/// Removes comment `number`.
pub fn remove_comment(changes: *Changes, number: u32) store.comments.RemoveError!void {
    std.debug.assert(number >= 1);
    {
        // A removal stamps no time; it only takes its turn at the writer.
        _ = changes.begin();
        errdefer changes.end_refused();

        try store.comments.remove(changes.store, number);
        changes.end_committed();
    }
}

/// The best tickets for the search `text` (valid UTF-8), best first, at most
/// `board.limits.search_result_count_max`, within `limits`; its time is read
/// through `io`.
pub fn search(
    reader: *store.Connection,
    io: std.Io,
    result_slot: *Worker.Result,
    text: []const u8,
    limits: store.search.Limits,
) store.search.SearchError!*const store.search.Page {
    std.debug.assert(std.unicode.utf8ValidateSlice(text));
    std.debug.assert(limits.valid());
    result_slot.* = .{ .search_page = undefined };
    const result = &result_slot.search_page;
    try store.search.search(reader, io, text, limits, result);
    std.debug.assert(result.result_count <= board.limits.search_result_count_max);
    return result;
}

/// The page of decisions `cursor` names, with its scope's totals.
pub fn list_decisions(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    cursor: *const store.decisions.ListCursor,
) store.decisions.ListError!*const store.decisions.Page {
    if (cursor.ticket) |ticket| std.debug.assert(ticket >= 1);
    if (cursor.after) |after| std.debug.assert(after >= 1);
    result_slot.* = .{ .decision_page = undefined };
    const result = &result_slot.decision_page;
    try store.decisions.list(reader, cursor, result);
    std.debug.assert(result.decision_count <= board.limits.decision_page_decision_count);
    if (result.next) |next| {
        std.debug.assert(result.decision_count == board.limits.decision_page_decision_count);
        std.debug.assert(next == result.slice()[result.decision_count - 1].number);
    }
    return result;
}

/// Decision `number`, with its options and its ticket's name, or none on the
/// board.
pub fn get_decision(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    number: u32,
) store.decisions.GetError!*const store.Decision {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .decision = undefined };
    const result = &result_slot.decision;
    try store.decisions.get(reader, number, result);
    std.debug.assert(result.number == number);
    return result;
}

/// Asks the question `request` describes, and gives the new open decision.
pub fn ask_decision(
    changes: *Changes,
    result_slot: *Worker.Result,
    request: *const store.decisions.Ask,
) store.decisions.AskError!*const store.Decision {
    if (request.place.ticket_number()) |ticket| std.debug.assert(ticket >= 1);
    result_slot.* = .{ .decision = undefined };
    const result = &result_slot.decision;
    {
        const now = changes.begin();
        errdefer changes.end_refused();

        try store.decisions.ask(changes.store, request, &now, result);
        changes.end_committed();
    }
    std.debug.assert(result.number >= 1);
    std.debug.assert(std.meta.eql(result.place.ticket_number(), request.place.ticket_number()));
    std.debug.assert(result.state == .open);
    return result;
}

/// Records an agent's own decision, `request`, decided by it, and gives it.
pub fn record_decision(
    changes: *Changes,
    result_slot: *Worker.Result,
    request: *const store.decisions.Record,
) store.decisions.RecordError!*const store.Decision {
    if (request.ask.place.ticket_number()) |ticket| std.debug.assert(ticket >= 1);
    result_slot.* = .{ .decision = undefined };
    const result = &result_slot.decision;
    {
        const now = changes.begin();
        errdefer changes.end_refused();

        try store.decisions.record(changes.store, request, &now, result);
        changes.end_committed();
    }
    std.debug.assert(result.number >= 1);
    const asked_on = request.ask.place.ticket_number();
    std.debug.assert(std.meta.eql(result.place.ticket_number(), asked_on));
    std.debug.assert(result.state.decided.by == .agent);
    // The answer kept is of the kind given.
    switch (request.answer) {
        .option_index => std.debug.assert(result.state.decided.answer == .option_index),
        .other => std.debug.assert(result.state.decided.answer == .other),
    }
    return result;
}

/// The operator decides decision `number` with `answer`, and gets it back.
/// The same answer again changes nothing.
pub fn decide_decision(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    answer: *const board.decision.Answer,
) store.decisions.DecideError!*const store.Decision {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .decision = undefined };
    const result = &result_slot.decision;
    {
        const now = changes.begin();
        errdefer changes.end_refused();

        try store.decisions.decide(changes.store, number, answer, &now, result);
        changes.end_committed();
    }
    std.debug.assert(result.number == number);
    // The answer kept is of the kind given. Who decided is not asserted: the
    // same answer again keeps an agent's decision as the agent made it.
    switch (answer.*) {
        .option_index => std.debug.assert(result.state.decided.answer == .option_index),
        .other => std.debug.assert(result.state.decided.answer == .other),
    }
    return result;
}

/// Opens decided decision `number` again, and gives it back. An open one
/// stays as it is.
pub fn reopen_decision(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
) store.decisions.ReopenError!*const store.Decision {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .decision = undefined };
    const result = &result_slot.decision;
    {
        // A reopen stamps no time; it only takes its turn at the writer.
        _ = changes.begin();
        errdefer changes.end_refused();

        try store.decisions.reopen(changes.store, number, result);
        changes.end_committed();
    }
    std.debug.assert(result.number == number);
    std.debug.assert(result.state == .open);
    return result;
}

const test_operations = struct {
    const test_http = @import("test_http.zig");
    const Streams = @import("Streams.zig");

    /// Two options, the first recommended, for the decision change tests.
    const options = [_]board.decision.Option{
        .{ .label = "A", .cost = "C", .recommended = true },
        .{ .label = "B", .cost = "C", .recommended = false },
    };

    /// A store on a new file, its changes, and a pool that counts them (its
    /// thread never runs).
    const Board = struct {
        directory: std.testing.TmpDir,
        store: store.Store,
        streams: Streams,
        changes: Changes,
        result: Worker.Result,

        fn create() !*Board {
            const board_test = try std.testing.allocator.create(Board);
            errdefer std.testing.allocator.destroy(board_test);

            board_test.directory = store.testing.temporary_directory();
            errdefer board_test.directory.cleanup();

            try store.testing.store_open(&board_test.store, &board_test.directory);
            board_test.streams = .{ .io = std.testing.io };
            test_http.changes_init(&board_test.changes, &board_test.store, &board_test.streams);
            return board_test;
        }

        fn destroy(board_test: *Board) void {
            // `streams` and `changes` hold nothing of their own.
            board_test.store.close();
            board_test.directory.cleanup();
            std.testing.allocator.destroy(board_test);
        }

        /// Checks that the changes so far number `expected`.
        fn expect_count(board_test: *const Board, expected: u64) !void {
            try std.testing.expectEqual(expected, board_test.streams.change_id);
        }
    };
};

// 120 tickets in Backlog: a column's first page through the operation is the
// first 100 in the result slot, with the cursor on the 100th; a column under
// a parent not on the board is `NotFound`.
test "a column's first page is read into the result slot" {
    const board_test = try test_operations.Board.create();
    defer board_test.destroy();
    const changes = &board_test.changes;
    const result = &board_test.result;

    const new: store.tickets.New = .{ .parent = null, .name = "A card", .dates = null };
    for (0..120) |_| _ = try create_ticket(changes, result, &new);
    const reader = &board_test.store.readers[0];
    const backlog: store.levels.Column = .{ .parent = null, .stage = .backlog };
    const page_cards = board.limits.column_page_card_count;
    const page = try list_column_first(reader, result, backlog, page_cards);
    try std.testing.expectEqual(page_cards, page.card_count);
    try std.testing.expectEqual(1, page.slice()[0].number);
    try std.testing.expectEqual(page.slice()[page.card_count - 1].number, page.next.?.number);
    const missing: store.levels.Column = .{ .parent = 999, .stage = .backlog };
    const refused = list_column_first(reader, result, missing, page_cards);
    try std.testing.expectError(error.NotFound, refused);
}

// Each change that commits counts once, so each one reaches the open streams:
// the ticket and comment changes, one after another.
test "each committed change counts once" {
    const board_test = try test_operations.Board.create();
    defer board_test.destroy();
    const changes = &board_test.changes;
    const result = &board_test.result;

    const new: store.tickets.New = .{ .parent = null, .name = "A card", .dates = null };
    const ticket = try create_ticket(changes, result, &new);
    const number = ticket.number;
    try board_test.expect_count(1);
    _ = try rename_ticket(changes, result, number, "Another card");
    try board_test.expect_count(2);
    _ = try set_schedule(changes, result, number, null);
    try board_test.expect_count(3);
    _ = try set_description(changes, result, number, "What it is for.");
    try board_test.expect_count(4);
    _ = try move_ticket(changes, result, number, .{ .stage = .done, .index = .bottom });
    try board_test.expect_count(5);
    _ = try set_colour(changes, result, number, "red");
    try board_test.expect_count(6);
    const comment = try add_comment(changes, result, number, "A comment.");
    try board_test.expect_count(7);
    try remove_comment(changes, comment.number);
    try board_test.expect_count(8);
    try remove_ticket(changes, number);
    try board_test.expect_count(9);
}

// A refused change commits nothing, so it counts nothing: no stream reloads
// for it. Each of the nine is refused once, and the writer is free after
// each, as the change that follows shows.
test "a refused change counts nothing" {
    const board_test = try test_operations.Board.create();
    defer board_test.destroy();
    const changes = &board_test.changes;
    const result = &board_test.result;

    const orphan: store.tickets.New = .{ .parent = 99, .name = "A card", .dates = null };
    try std.testing.expectError(error.NotFound, create_ticket(changes, result, &orphan));
    try std.testing.expectError(error.NotFound, rename_ticket(changes, result, 99, "A name"));
    try std.testing.expectError(error.NotFound, remove_ticket(changes, 99));
    try std.testing.expectError(error.NotFound, set_schedule(changes, result, 99, null));
    try std.testing.expectError(error.NotFound, set_description(changes, result, 99, "Text."));
    const place: store.tickets.Position = .{ .stage = .done, .index = .bottom };
    try std.testing.expectError(error.NotFound, move_ticket(changes, result, 99, place));
    try std.testing.expectError(error.NotFound, set_colour(changes, result, 99, "red"));
    try std.testing.expectError(error.NotFound, add_comment(changes, result, 99, "A comment."));
    try std.testing.expectError(error.NotFound, remove_comment(changes, 99));
    try board_test.expect_count(0);

    const new: store.tickets.New = .{ .parent = null, .name = "A card", .dates = null };
    const parent = (try create_ticket(changes, result, &new)).number;
    const child: store.tickets.New = .{ .parent = parent, .name = "A sub-ticket", .dates = null };
    _ = try create_ticket(changes, result, &child);
    try board_test.expect_count(2);
    try std.testing.expectError(error.HasSubTickets, remove_ticket(changes, parent));
    try board_test.expect_count(2);
}

// Each decision change that commits counts once too, so each reaches the open
// streams, by route and by MCP alike, as both call these: an ask, a record, a
// decide, the same answer again (a `PUT` that commits with no change), a
// reopen, and a reopen of an open decision.
test "each committed decision change counts once" {
    const board_test = try test_operations.Board.create();
    defer board_test.destroy();
    const changes = &board_test.changes;
    const result = &board_test.result;

    const new: store.tickets.New = .{ .parent = null, .name = "A card", .dates = null };
    const ticket = (try create_ticket(changes, result, &new)).number;
    try board_test.expect_count(1);
    const ask: store.decisions.Ask = .{
        .place = .{ .ticket = ticket },
        .question = "Q",
        .options = &test_operations.options,
        .asked_by = "a",
    };
    const asked = (try ask_decision(changes, result, &ask)).number;
    try board_test.expect_count(2);
    const record: store.decisions.Record = .{
        .ask = ask,
        .answer = .{ .option_index = 0 },
        .note = "",
    };
    _ = try record_decision(changes, result, &record);
    try board_test.expect_count(3);
    const answer: board.decision.Answer = .{ .option_index = 1 };
    _ = try decide_decision(changes, result, asked, &answer);
    try board_test.expect_count(4);
    _ = try decide_decision(changes, result, asked, &answer);
    try board_test.expect_count(5);
    _ = try reopen_decision(changes, result, asked);
    try board_test.expect_count(6);
    _ = try reopen_decision(changes, result, asked);
    try board_test.expect_count(7);
}

// A refused decision change commits nothing, so it counts nothing: an ask, a
// record, a decide and a reopen each refused as `NotFound`, then, after a
// decide that commits, another answer refused as `AlreadyDecided`.
test "a refused decision change counts nothing" {
    const board_test = try test_operations.Board.create();
    defer board_test.destroy();
    const changes = &board_test.changes;
    const result = &board_test.result;

    const ask: store.decisions.Ask = .{
        .place = .{ .ticket = 99 },
        .question = "Q",
        .options = &test_operations.options,
        .asked_by = "a",
    };
    try std.testing.expectError(error.NotFound, ask_decision(changes, result, &ask));
    const record: store.decisions.Record = .{
        .ask = ask,
        .answer = .{ .option_index = 0 },
        .note = "",
    };
    try std.testing.expectError(error.NotFound, record_decision(changes, result, &record));
    const answer: board.decision.Answer = .{ .option_index = 0 };
    try std.testing.expectError(error.NotFound, decide_decision(changes, result, 9, &answer));
    try std.testing.expectError(error.NotFound, reopen_decision(changes, result, 9));
    try board_test.expect_count(0);

    const new: store.tickets.New = .{ .parent = null, .name = "A card", .dates = null };
    const on_ticket: store.decisions.Ask = .{
        .place = .{ .ticket = (try create_ticket(changes, result, &new)).number },
        .question = "Q",
        .options = &test_operations.options,
        .asked_by = "a",
    };
    const asked = (try ask_decision(changes, result, &on_ticket)).number;
    _ = try decide_decision(changes, result, asked, &answer);
    try board_test.expect_count(3);
    const other: board.decision.Answer = .{ .option_index = 1 };
    const refused = decide_decision(changes, result, asked, &other);
    try std.testing.expectError(error.AlreadyDecided, refused);
    try board_test.expect_count(3);
}
