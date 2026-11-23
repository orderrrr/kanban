//! The level reads: one ticket with its trail, a level's first pages, and a
//! column's next page. Each runs on a reader, in one read transaction, so it
//! sees the board as one change left it.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const Store = @import("Store.zig");
const Ticket = @import("Ticket.zig");
const Trail = @import("Trail.zig");
const tickets = @import("tickets.zig");
const Connection = @import("Connection.zig");
const TicketCard = @import("TicketCard.zig");
const Statements = @import("Statements.zig");
const row = @import("row.zig");
const testing = @import("testing.zig");

/// What a read of one ticket, or the level under one, can refuse, and its
/// failures.
pub const ReadError = error{NotFound} || Connection.Error;

/// Reads ticket `number` into `ticket`, and the tickets above it into
/// `trail`, on `reader`. A ticket not on the board is `NotFound`.
pub fn get_ticket(
    reader: *Connection,
    number: u32,
    ticket: *Ticket,
    trail: *Trail,
) ReadError!void {
    std.debug.assert(number >= 1);
    try reader.read(get_ticket_snapshot, .{ number, ticket, trail });
    if (trail.last()) |step| {
        std.debug.assert(step.number == ticket.parent.?);
    } else {
        std.debug.assert(ticket.parent == null);
    }
}

/// The part of `get_ticket` inside its read transaction.
fn get_ticket_snapshot(
    reader: *Connection,
    number: u32,
    ticket: *Ticket,
    trail: *Trail,
) ReadError!void {
    std.debug.assert(reader.database.in_transaction());
    try ticket_read(reader, number, ticket);
    try trail.read(reader, ticket.parent);
}

/// Where a column's next page starts: after the last card a page gave. While
/// that ticket is still in the column, the next page starts after its key as
/// it is then; once it has moved away, after the key held here.
pub const Cursor = struct {
    number: u32,
    /// The key is the first `rank_bytes` bytes.
    rank_buffer: [board.limits.rank_bytes_max]u8,
    rank_bytes: u8,

    /// The key of the last card given, when it was given.
    pub fn rank(cursor: *const Cursor) []const u8 {
        std.debug.assert(cursor.rank_bytes >= 1);
        return cursor.rank_buffer[0..cursor.rank_bytes];
    }
};

/// One column: the tickets in `stage` under `parent` (null at the top), and
/// how many its count says it holds.
pub const ColumnCount = struct { parent: ?u32, stage: board.Stage, count: u32 };

/// Up to `card_count_max` cards of one column in board order, and where the
/// next page starts: null when no more follow.
pub fn Page(comptime card_count_max: u32) type {
    return struct {
        /// The first `card_count` are set.
        cards: [card_count_max]TicketCard,
        card_count: u32,
        next: ?Cursor,

        const PageSized = @This();

        /// The cards given.
        pub fn slice(page: *const PageSized) []const TicketCard {
            std.debug.assert(page.card_count <= card_count_max);
            return page.cards[0..page.card_count];
        }

        /// Reads the first cards of `column` on `reader`, inside its read
        /// transaction, each with its progress, and the cursor past them when
        /// more follow. Each card's progress is one lookup by key: at most
        /// 200 for a level, all in the same process, far cheaper than one
        /// request.
        pub fn read_first(
            page: *PageSized,
            reader: *Connection,
            column: ColumnCount,
        ) Connection.Error!void {
            std.debug.assert(reader.database.in_transaction());
            std.debug.assert(column.count <= board.limits.ticket_count_max);
            const statement = reader.statements.get(.column_first);
            defer statement.reset();
            try statement.bind_all(&.{
                .{ .integer = column.parent orelse Statements.parent_top },
                .{ .integer = column.stage.number() },
                .{ .integer = card_count_max },
            });
            page.card_count = 0;
            while (try statement.step() == .row) : (page.card_count += 1) {
                // The statement's own limit keeps the rows within the page.
                std.debug.assert(page.card_count < card_count_max);
                const card = &page.cards[page.card_count];
                const number = try row.number(statement, 0);
                try card.read(statement, try progress_of(reader, number));
            }
            try page.end(column);
        }

        /// Checks the page against its column's count, kept with every change,
        /// and sets the cursor.
        fn end(page: *PageSized, column: ColumnCount) error{Corrupt}!void {
            if (page.card_count > column.count) return error.Corrupt;
            if (page.card_count < card_count_max) {
                // A short page holds the whole column.
                if (page.card_count != column.count) return error.Corrupt;
            }
            if (page.card_count < column.count) {
                std.debug.assert(page.card_count == card_count_max);
                const last = &page.cards[page.card_count - 1];
                page.next = .{
                    .number = last.number,
                    .rank_buffer = last.rank_buffer,
                    .rank_bytes = last.rank_bytes,
                };
            } else {
                page.next = null;
            }
        }
    };
}

/// One column of a level: how many tickets it holds, and its first page.
pub const LevelColumn = struct {
    count: u32,
    page: Page(board.limits.level_page_card_count),
};

/// One level of the board: the tickets under one parent, or the top.
pub const Level = struct {
    /// Null at the top level.
    parent: ?Ticket,
    /// Down to and including the parent; empty at the top.
    trail: Trail,
    columns: std.enums.EnumArray(board.Stage, LevelColumn),
};

/// Reads the level under `parent` (null for the top) into `level`, on
/// `reader`: the parent and its trail, then for each stage its count and its
/// first page. A parent not on the board is `NotFound`.
pub fn get_level(reader: *Connection, parent: ?u32, level: *Level) ReadError!void {
    if (parent) |number| std.debug.assert(number >= 1);
    try reader.read(get_level_snapshot, .{ parent, level });
    if (parent) |number| {
        std.debug.assert(level.parent.?.number == number);
        std.debug.assert(level.trail.last().?.number == number);
    } else {
        std.debug.assert(level.parent == null);
        std.debug.assert(level.trail.step_count == 0);
    }
    for (&level.columns.values) |*column| {
        std.debug.assert(column.page.card_count <= column.count);
    }
}

/// The part of `get_level` inside its read transaction.
fn get_level_snapshot(reader: *Connection, parent: ?u32, level: *Level) ReadError!void {
    std.debug.assert(reader.database.in_transaction());
    if (parent) |number| {
        level.parent = @as(Ticket, undefined);
        if (level.parent) |*ticket| try ticket_read(reader, number, ticket);
    } else {
        level.parent = null;
    }
    try level.trail.read(reader, parent);
    const counts = try progress_of(reader, parent);
    for (std.enums.values(board.Stage)) |stage| {
        const column = level.columns.getPtr(stage);
        column.count = counts.get(stage);
        try column.page.read_first(reader, .{
            .parent = parent,
            .stage = stage,
            .count = column.count,
        });
    }
}

/// Reads ticket `number` into `ticket`, or `NotFound`.
fn ticket_read(reader: *Connection, number: u32, ticket: *Ticket) ReadError!void {
    std.debug.assert(reader.database.in_transaction());
    std.debug.assert(number >= 1);
    const statement = reader.statements.get(.ticket_get);
    defer statement.reset();
    try statement.bind_all(&.{.{ .integer = number }});
    if (try statement.step() == .done) return error.NotFound;
    try ticket.read(statement);
    if (try statement.step() != .done) return error.Corrupt;
    std.debug.assert(ticket.number == number);
}

/// The sub-tickets of `parent` (null for the top) counted by stage. A count
/// past the board's limit means a damaged file.
fn progress_of(reader: *Connection, parent: ?u32) Connection.Error!TicketCard.Progress {
    std.debug.assert(reader.database.in_transaction());
    var progress = TicketCard.Progress.initFill(0);
    const statement = reader.statements.get(.stage_counts);
    defer statement.reset();
    try statement.bind_all(&.{.{ .integer = parent orelse Statements.parent_top }});
    var row_count: u32 = 0;
    while (try statement.step() == .row) : (row_count += 1) {
        // One row for each stage at most: the key is (parent, stage).
        if (row_count >= std.enums.values(board.Stage).len) return error.Corrupt;
        const count = try row.count(statement, 1);
        if (count > board.limits.ticket_count_max) return error.Corrupt;
        progress.set(try row.stage(statement, 0), count);
    }
    return progress;
}

// Makes a chain three deep and reads the deepest: its trail is the two above
// it, top first.
test "a ticket at depth 3 reads back with a trail of 2" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const names = [_][]const u8{ "Login", "Form", "Password field" };
    var parent: ?u32 = null;
    for (names) |name| {
        const new: tickets.New = .{ .parent = parent, .name = name, .dates = null };
        try tickets.create(&store, &new, &testing.now, &made);
        parent = made.number;
    }
    try tickets.set_description(&store, 3, "Hide the text.", &testing.now, &made);

    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try get_ticket(&store.readers[0], 3, &ticket, &trail);
    try std.testing.expectEqualStrings("Password field", ticket.name());
    try std.testing.expectEqualStrings("Hide the text.", ticket.description());
    try std.testing.expectEqual(2, trail.step_count);
    try std.testing.expectEqual(1, trail.steps[0].number);
    try std.testing.expectEqualStrings("Login", trail.steps[0].name());
    try std.testing.expectEqual(2, trail.steps[1].number);
    try std.testing.expectEqualStrings("Form", trail.steps[1].name());
}

// A top-level ticket has an empty trail; a number not on the board, or one
// removed, is `NotFound`.
test "a top-level ticket has no trail, and a missing one is NotFound" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &new, &testing.now, &made);
    try tickets.create(&store, &new, &testing.now, &made);
    try tickets.remove(&store, 2);

    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try get_ticket(&store.readers[0], 1, &ticket, &trail);
    try std.testing.expectEqual(0, trail.step_count);
    try std.testing.expectError(error.NotFound, get_ticket(&store.readers[0], 2, &ticket, &trail));
    try std.testing.expectError(error.NotFound, get_ticket(&store.readers[0], 3, &ticket, &trail));
}

// Every change refused for its own rule leaves the ticket as it was: name,
// schedule, description and stage, read back with `get_ticket`.
test "a refused change leaves the ticket as it was" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const week: tickets.Dates = .{ .start = "2026-11-23", .due = "2026-11-30" };
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = week };
    try tickets.create(&store, &new, &testing.now, &made);
    try tickets.set_description(&store, 1, "Users sign in.", &testing.now, &made);

    try std.testing.expectError(error.Blank, tickets.rename(&store, 1, " ", &testing.now, &made));
    const bad_dates: tickets.Dates = .{ .start = "2026-02-30", .due = "2026-03-01" };
    const scheduled = tickets.set_schedule(&store, 1, &bad_dates, &testing.now, &made);
    try std.testing.expectError(error.BadSchedule, scheduled);
    const too_long = comptime testing.repeated("x", board.limits.description_chars_max + 1);
    const described = tickets.set_description(&store, 1, too_long, &testing.now, &made);
    try std.testing.expectError(error.TooLong, described);
    const moved = tickets.move(&store, 1, .{ .stage = .done, .index = 1 }, &testing.now, &made);
    try std.testing.expectError(error.BadPosition, moved);

    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try get_ticket(&store.readers[0], 1, &ticket, &trail);
    try std.testing.expectEqualStrings("Login", ticket.name());
    try std.testing.expectEqualStrings("2026-11-30", &ticket.schedule.dates.due);
    try std.testing.expectEqualStrings("Users sign in.", ticket.description());
    try std.testing.expectEqual(board.Stage.backlog, ticket.stage);
}

// A chain 32 deep: the deepest ticket's trail holds every level above it.
test "a ticket at the deepest level has a full trail" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    var parent: ?u32 = null;
    for (0..board.limits.depth_max) |_| {
        const new: tickets.New = .{ .parent = parent, .name = "Level", .dates = null };
        try tickets.create(&store, &new, &testing.now, &made);
        parent = made.number;
    }
    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try get_ticket(&store.readers[0], board.limits.depth_max, &ticket, &trail);
    try std.testing.expectEqual(board.limits.depth_max - 1, trail.step_count);
    try std.testing.expectEqual(1, trail.steps[0].number);
}

// Damaged files written by SQL with the checks off: a trail whose parent row
// is gone, and a chain deeper than the deepest nesting. Each read is
// `Corrupt`, and the reader is ready for the next read after it.
test "a trail with a missing parent or past the deepest level is Corrupt" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    const writer = &store.writer.database;
    try writer.exec("PRAGMA foreign_keys = OFF");
    try writer.exec("PRAGMA ignore_check_constraints = ON");
    // Tickets 1 to 34, each under the one before: ticket 34 has 33 above it.
    try writer.exec(
        \\WITH RECURSIVE chain(number) AS (
        \\  SELECT 1 UNION ALL SELECT number + 1 FROM chain WHERE number < 34)
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\SELECT number, nullif(number - 1, 0), min(number, 32), 0, 'V', 'Level', 't', 't'
        \\FROM chain;
    );
    // Ticket 100's parent, 99, is not on the board.
    try writer.exec(
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\VALUES (100, 99, 2, 0, 'V', 'Orphan', 't', 't');
    );
    const reader = &store.readers[0];
    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try std.testing.expectError(error.Corrupt, get_ticket(reader, 34, &ticket, &trail));
    try std.testing.expectError(error.Corrupt, get_ticket(reader, 100, &ticket, &trail));
    try get_ticket(reader, 32, &ticket, &trail);
    try std.testing.expectEqual(board.limits.depth_max - 1, trail.step_count);
}

// Makes 120 top-level tickets over the four stages (51, 50, 10 and 9, in
// that order of stages: one past a page, a page exactly, and less), and three
// sub-tickets of the first, one moved to Done. The top level gives each
// column's count, its first page of 50 in board order with a cursor only
// where more follow, and each card's progress.
test "a level gives each column's count, first page and cursor" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const counts = [_]u32{ 51, 50, 10, 9 };
    for (std.enums.values(board.Stage), counts) |stage, count| {
        for (0..count) |index| {
            const new: tickets.New = .{ .parent = null, .name = "Card", .dates = null };
            try tickets.create(&store, &new, &testing.now, &made);
            if (stage == .backlog) continue;
            const position: tickets.Position = .{ .stage = stage, .index = @intCast(index) };
            try tickets.move(&store, made.number, position, &testing.now, &made);
        }
    }
    for (0..3) |_| {
        const sub: tickets.New = .{ .parent = 1, .name = "Step", .dates = null };
        try tickets.create(&store, &sub, &testing.now, &made);
    }
    try tickets.move(&store, made.number, .{ .stage = .done, .index = 0 }, &testing.now, &made);

    var level: Level = undefined;
    const level_top: ?u32 = null;
    try get_level(&store.readers[0], level_top, &level);
    try std.testing.expectEqual(null, level.parent);
    try std.testing.expectEqual(0, level.trail.step_count);
    for (std.enums.values(board.Stage), counts) |stage, count| {
        const column = level.columns.getPtr(stage);
        try std.testing.expectEqual(count, column.count);
        try std.testing.expectEqual(@min(count, 50), column.page.card_count);
    }
    const backlog = level.columns.getPtr(.backlog);
    try std.testing.expectEqual(1, backlog.page.cards[0].number);
    try std.testing.expectEqual(50, backlog.page.cards[49].number);
    try std.testing.expectEqual(50, backlog.page.next.?.number);
    try std.testing.expectEqualStrings(backlog.page.cards[49].rank(), backlog.page.next.?.rank());
    try std.testing.expectEqual(null, level.columns.getPtr(.todo).page.next);
    try std.testing.expectEqual(52, level.columns.getPtr(.todo).page.cards[0].number);
    const progress = backlog.page.cards[0].progress;
    try std.testing.expectEqual(2, progress.get(.backlog));
    try std.testing.expectEqual(1, progress.get(.done));
    try std.testing.expectEqual(0, backlog.page.cards[1].progress.get(.backlog));
}

// The level under a sub-ticket: the parent ticket itself, a trail down to and
// including it, and its sub-tickets' columns. A parent not on the board is
// `NotFound`.
test "a level under a ticket gives the parent and its trail" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const chain = [_]tickets.New{
        .{ .parent = null, .name = "Login", .dates = null },
        .{ .parent = 1, .name = "Form", .dates = null },
        .{ .parent = 2, .name = "Field", .dates = null },
    };
    for (&chain) |*new| try tickets.create(&store, new, &testing.now, &made);

    var level: Level = undefined;
    try get_level(&store.readers[0], 2, &level);
    try std.testing.expectEqualStrings("Form", level.parent.?.name());
    try std.testing.expectEqual(2, level.trail.step_count);
    try std.testing.expectEqual(2, level.trail.last().?.number);
    const backlog = level.columns.getPtr(.backlog);
    try std.testing.expectEqual(1, backlog.count);
    try std.testing.expectEqual(3, backlog.page.slice()[0].number);
    try std.testing.expectEqual(null, backlog.page.next);
    try std.testing.expectEqual(0, level.columns.getPtr(.done).count);
    try std.testing.expectError(error.NotFound, get_level(&store.readers[0], 9, &level));
}

// A chain 32 deep: the level under the deepest ticket has a trail of every
// level, down to and including it, and four empty columns.
test "the level under a ticket at the deepest level has a full trail" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    var parent: ?u32 = null;
    for (0..board.limits.depth_max) |_| {
        const new: tickets.New = .{ .parent = parent, .name = "Level", .dates = null };
        try tickets.create(&store, &new, &testing.now, &made);
        parent = made.number;
    }
    var level: Level = undefined;
    try get_level(&store.readers[0], board.limits.depth_max, &level);
    try std.testing.expectEqual(board.limits.depth_max, level.trail.step_count);
    for (&level.columns.values) |*column| try std.testing.expectEqual(0, column.count);
}

// Damaged counts written by SQL, one at a time: a count above the rows (a
// short page that disagrees), below them (more rows than counted), and past
// the board's limit. Each read is `Corrupt`, and the reader is ready after.
test "a level whose counts disagree with its rows is Corrupt" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    for (0..3) |_| {
        const new: tickets.New = .{ .parent = null, .name = "Card", .dates = null };
        try tickets.create(&store, &new, &testing.now, &made);
    }
    const reader = &store.readers[0];
    const level_top: ?u32 = null;
    var level: Level = undefined;
    const damaged = [_][:0]const u8{
        "UPDATE stage_count SET count = 4",
        "UPDATE stage_count SET count = 2",
        std.fmt.comptimePrint("UPDATE stage_count SET count = {d}", .{
            board.limits.ticket_count_max + 1,
        }),
    };
    for (damaged) |sql| {
        try store.writer.database.exec(sql);
        try std.testing.expectError(error.Corrupt, get_level(reader, level_top, &level));
    }
    try store.writer.database.exec("UPDATE stage_count SET count = 3");
    try get_level(reader, level_top, &level);
    try std.testing.expectEqual(3, level.columns.getPtr(.backlog).count);
}
