//! The level reads: one ticket with its trail, a level's first pages, a
//! column's next page, and a page of a ticket's comments. Each runs on a
//! reader, in one read transaction, so it sees the board as one change left
//! it.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const Store = @import("Store.zig");
const Ticket = @import("Ticket.zig");
const Trail = @import("Trail.zig");
const tickets = @import("tickets.zig");
const comments = @import("comments.zig");
const Comment = @import("Comment.zig");
const PageComment = @import("PageComment.zig");
const Connection = @import("Connection.zig");
const TicketCard = @import("TicketCard.zig");
const Statements = @import("Statements.zig");
const row = @import("row.zig");
const lookup = @import("lookup.zig");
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

/// Where a column's next page starts: after the last card a page gave.
/// While the column has not been re-keyed since, every key the page saw is
/// still in place, so the next page starts after the key held here, even if
/// that ticket has moved. After a re-key, it starts after that ticket's new
/// key while the ticket is still in the column, else after the key held here.
/// The one gap: a re-key between two pages after that ticket moved at all.
pub const Cursor = struct {
    number: u32,
    /// The column's re-keys when the page was read.
    rekey_count: u32,
    /// The key is the first `rank_bytes` bytes.
    rank_buffer: [board.limits.rank_bytes_max]u8,
    rank_bytes: u8,

    /// The key of the last card given, when it was given.
    pub fn rank(cursor: *const Cursor) []const u8 {
        std.debug.assert(cursor.rank_bytes >= 1);
        return cursor.rank_buffer[0..cursor.rank_bytes];
    }
};

/// The cursor past `card`: its number and its key as it is now, in a column
/// re-keyed `rekey_count` times.
fn cursor_after(card: *const TicketCard, rekey_count: u32) Cursor {
    std.debug.assert(card.rank_bytes >= 1);
    std.debug.assert(board.rank.is_key(card.rank()));
    const cursor: Cursor = .{
        .number = card.number,
        .rekey_count = rekey_count,
        .rank_buffer = card.rank_buffer,
        .rank_bytes = card.rank_bytes,
    };
    return cursor;
}

/// One column: the tickets in `stage` under `parent` (null at the top).
pub const Column = struct { parent: ?u32, stage: board.Stage };

/// One page of a column after the first.
pub const ColumnPage = Page(board.limits.column_page_card_count);

/// Reads the page of `column` after `after`, a cursor from an earlier page,
/// into `page`, on `reader`. While the column has not been re-keyed since
/// that page, the page starts after the cursor's key. After a re-key, it
/// starts after the cursor ticket's current key while that ticket is still in
/// the column, else after the cursor's key. The one gap: a re-key between two
/// pages after the cursor's ticket moved at all. A parent not on the board is
/// `NotFound`. The first page of a column comes with its level.
pub fn list_column(
    reader: *Connection,
    column: Column,
    after: *const Cursor,
    page: *ColumnPage,
) ReadError!void {
    if (column.parent) |number| std.debug.assert(number >= 1);
    try reader.read(list_column_snapshot, .{ column, after, page });
    std.debug.assert(page.card_count <= board.limits.column_page_card_count);
    if (page.next) |*cursor| {
        std.debug.assert(page.card_count == board.limits.column_page_card_count);
        std.debug.assert(cursor.number == page.cards[page.card_count - 1].number);
    }
}

/// The part of `list_column` inside its read transaction.
fn list_column_snapshot(
    reader: *Connection,
    column: Column,
    after: *const Cursor,
    page: *ColumnPage,
) ReadError!void {
    std.debug.assert(reader.database.in_transaction());
    if (column.parent) |number| {
        if (try lookup.depth_of(reader, number) == null) return error.NotFound;
    }
    var key_buffer: [board.limits.rank_bytes_max]u8 = undefined;
    const after_key = try list_column_cursor_key(reader, column, after, &key_buffer);
    try page.read_after(reader, column, after_key);
}

/// Where the page after `cursor` starts: the key the cursor holds while the
/// column has not been re-keyed since; after a re-key, its ticket's key as it
/// is now while that ticket is still in `column`, else the key it holds. The
/// cursor comes back from a client, so any other count, higher or lower, is
/// taken as a re-key: the worst a wrong one does is start the page in the
/// wrong place.
fn list_column_cursor_key(
    reader: *Connection,
    column: Column,
    cursor: *const Cursor,
    buffer: *[board.limits.rank_bytes_max]u8,
) Connection.Error![]const u8 {
    std.debug.assert(reader.database.in_transaction());
    if (try rekey_count_of(reader, column) == cursor.rekey_count) return cursor.rank();
    const location = try lookup.location_of(reader, cursor.number, buffer) orelse {
        return cursor.rank();
    };
    if (std.meta.eql(location.parent, column.parent)) {
        if (location.stage == column.stage) return location.rank;
    }
    return cursor.rank();
}

/// How many times `column` was re-keyed: 0 for one never counted.
fn rekey_count_of(reader: *Connection, column: Column) Connection.Error!u32 {
    std.debug.assert(reader.database.in_transaction());
    return try reader.count_or_null(.rekey_count, &.{
        .{ .integer = column.parent orelse Statements.parent_top },
        .{ .integer = column.stage.number() },
    }) orelse 0;
}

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
            if (try page.read_first_end(column)) {
                const rekey_count = try rekey_count_of(reader, .{
                    .parent = column.parent,
                    .stage = column.stage,
                });
                page.next = cursor_after(&page.cards[page.card_count - 1], rekey_count);
            } else {
                page.next = null;
            }
        }

        /// Reads the cards of `column` after `after_key` on `reader`, inside
        /// its read transaction, each with its progress. It asks for one card
        /// past the page: when that one is there, more follow, and the cursor
        /// is set past the last card given.
        pub fn read_after(
            page: *PageSized,
            reader: *Connection,
            column: Column,
            after_key: []const u8,
        ) Connection.Error!void {
            std.debug.assert(reader.database.in_transaction());
            // The HTTP layer checks a cursor's key before it reaches the store.
            std.debug.assert(board.rank.is_key(after_key));
            const statement = reader.statements.get(.column_after);
            defer statement.reset();
            try statement.bind_all(&.{
                .{ .integer = column.parent orelse Statements.parent_top },
                .{ .integer = column.stage.number() },
                .{ .text = after_key },
                .{ .integer = card_count_max + 1 },
            });
            page.card_count = 0;
            page.next = null;
            while (try statement.step() == .row) {
                if (page.card_count == card_count_max) {
                    const rekey_count = try rekey_count_of(reader, column);
                    page.next = cursor_after(&page.cards[page.card_count - 1], rekey_count);
                    break;
                }
                const card = &page.cards[page.card_count];
                const number = try row.number(statement, 0);
                try card.read(statement, try progress_of(reader, number));
                page.card_count += 1;
            }
            std.debug.assert(page.card_count <= card_count_max);
        }

        /// Checks the page against its column's count, kept with every change,
        /// and says whether more cards follow it.
        fn read_first_end(page: *const PageSized, column: ColumnCount) error{Corrupt}!bool {
            if (page.card_count > column.count) return error.Corrupt;
            if (page.card_count < card_count_max) {
                // A short page holds the whole column.
                if (page.card_count != column.count) return error.Corrupt;
            }
            if (page.card_count < column.count) {
                std.debug.assert(page.card_count == card_count_max);
                return true;
            } else {
                return false;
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
    parent: ?LevelParent,
    /// Down to and including the parent; empty at the top.
    trail: Trail,
    columns: std.enums.EnumArray(board.Stage, LevelColumn),
};

/// The ticket a level is under, and its comment total: the comments on it and
/// on every ticket below it.
pub const LevelParent = struct { ticket: Ticket, comment_total: u32 };

/// Reads the level under `parent` (null for the top) into `level`, on
/// `reader`: the parent and its trail, then for each stage its count and its
/// first page. A parent not on the board is `NotFound`.
pub fn get_level(reader: *Connection, parent: ?u32, level: *Level) ReadError!void {
    if (parent) |number| std.debug.assert(number >= 1);
    try reader.read(get_level_snapshot, .{ parent, level });
    if (parent) |number| {
        std.debug.assert(level.parent.?.ticket.number == number);
        std.debug.assert(level.parent.?.comment_total <= board.limits.comment_count_max);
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
        level.parent = @as(LevelParent, undefined);
        const level_parent = &level.parent.?;
        try ticket_read(reader, number, &level_parent.ticket);
        level_parent.comment_total = try reader.count(.ticket_comment_total, &.{
            .{ .integer = number },
        });
        if (level_parent.comment_total > board.limits.comment_count_max) return error.Corrupt;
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

/// Which comments a page of them starts at: those rolled up under `ticket`,
/// from the newest when `before` is null, else those older than comment
/// `before`. Named, so the two numbers cannot be swapped.
pub const CommentCursor = struct { ticket: u32, before: ?u32 };

/// One page of the comments rolled up under a ticket, newest first, and the
/// number to read the next page before: null when no more follow. Comment
/// numbers only grow, so a page's place never moves.
pub const CommentPage = struct {
    /// The first `comment_count` are set.
    comments: [board.limits.comment_page_comment_count]PageComment,
    comment_count: u32,
    next: ?u32,

    /// The comments given.
    pub fn slice(page: *const CommentPage) []const PageComment {
        std.debug.assert(page.comment_count <= board.limits.comment_page_comment_count);
        return page.comments[0..page.comment_count];
    }

    /// Reads the comments `cursor` names on `reader`, inside its read
    /// transaction. It asks for one comment past the page: when that one is
    /// there, more follow, and `next` is the last comment given.
    pub fn read(
        page: *CommentPage,
        reader: *Connection,
        cursor: *const CommentCursor,
    ) Connection.Error!void {
        std.debug.assert(reader.database.in_transaction());
        const limit: i64 = board.limits.comment_page_comment_count + 1;
        page.comment_count = 0;
        page.next = null;
        if (cursor.before) |before| {
            const statement = reader.statements.get(.comment_page_after);
            defer statement.reset();
            try statement.bind_all(&.{
                .{ .integer = cursor.ticket },
                .{ .integer = before },
                .{ .integer = limit },
            });
            try page.read_rows(statement);
        } else {
            const statement = reader.statements.get(.comment_page_first);
            defer statement.reset();
            try statement.bind_all(&.{ .{ .integer = cursor.ticket }, .{ .integer = limit } });
            try page.read_rows(statement);
        }
    }

    /// The rows of a bound page statement, newest first, and `next` when one
    /// row more than the page is there.
    fn read_rows(page: *CommentPage, statement: *sqlite.Statement) Connection.Error!void {
        std.debug.assert(page.comment_count == 0);
        while (try statement.step() == .row) {
            if (page.comment_count == board.limits.comment_page_comment_count) {
                page.next = page.comments[page.comment_count - 1].comment.number;
                break;
            }
            const page_comment = &page.comments[page.comment_count];
            try page_comment.read(statement);
            // The statement orders by the roll-up's own key, so each number is
            // below the one before it.
            if (page.comment_count >= 1) {
                const number_before = page.comments[page.comment_count - 1].comment.number;
                std.debug.assert(page_comment.comment.number < number_before);
            }
            page.comment_count += 1;
        }
    }
};

/// Reads the comments `cursor` names, on ticket `cursor.ticket` and on every
/// ticket under it, newest first, into `page`. A ticket not on the board is
/// `NotFound`.
pub fn list_comments(
    reader: *Connection,
    cursor: *const CommentCursor,
    page: *CommentPage,
) ReadError!void {
    std.debug.assert(cursor.ticket >= 1);
    if (cursor.before) |before| std.debug.assert(before >= 1);
    try reader.read(list_comments_snapshot, .{ cursor, page });
    std.debug.assert(page.comment_count <= board.limits.comment_page_comment_count);
    if (page.next) |next| {
        std.debug.assert(page.comment_count == board.limits.comment_page_comment_count);
        std.debug.assert(next == page.comments[page.comment_count - 1].comment.number);
    }
    // Newest first, all of them older than the cursor.
    for (page.slice(), 0..) |*page_comment, index| {
        const number = page_comment.comment.number;
        if (cursor.before) |before| std.debug.assert(number < before);
        if (index >= 1) std.debug.assert(number < page.comments[index - 1].comment.number);
    }
}

/// The part of `list_comments` inside its read transaction.
fn list_comments_snapshot(
    reader: *Connection,
    cursor: *const CommentCursor,
    page: *CommentPage,
) ReadError!void {
    std.debug.assert(reader.database.in_transaction());
    if (try lookup.depth_of(reader, cursor.ticket) == null) return error.NotFound;
    try page.read(reader, cursor);
}

/// What a whole-board read can refuse, and its failures.
pub const WholeBoardError = error{BoardTooLarge} || Connection.Error;

/// Passes every ticket on the board to `visitor.ticket`, in board order (by
/// parent, then stage, then key), in one read transaction on `reader`. The
/// store keeps no list of its own, so `Visitor` (with its `Error` set) turns
/// each ticket into what the caller sends. A board over the whole-board limit
/// is `BoardTooLarge`, before any ticket is passed. A temporary read, for the
/// page until it reads levels.
pub fn list_all_tickets(
    comptime Visitor: type,
    reader: *Connection,
    visitor: *Visitor,
) WholeBoardRead(Visitor).Error!void {
    try reader.read(WholeBoardRead(Visitor).list_all_tickets_snapshot, .{visitor});
}

/// Passes every comment on the board to `visitor.comment`, oldest first, in
/// one read transaction on `reader`, as `list_all_tickets` does for tickets.
/// A board over the whole-board limit of comments is `BoardTooLarge`, before
/// any comment is passed.
pub fn list_all_comments(
    comptime Visitor: type,
    reader: *Connection,
    visitor: *Visitor,
) WholeBoardRead(Visitor).Error!void {
    try reader.read(WholeBoardRead(Visitor).list_all_comments_snapshot, .{visitor});
}

/// Where a ticket sits in board order: its parent (null at the top, which
/// comes first) and its stage.
const Place = struct {
    parent: ?u32,
    stage: board.Stage,

    /// Whether `place` comes at or after `other` in board order.
    fn at_or_after(place: *const Place, other: *const Place) bool {
        if (place.parent) |parent| std.debug.assert(parent >= 1);
        if (other.parent) |parent| std.debug.assert(parent >= 1);
        const parent = place.parent orelse {
            if (other.parent == null) return place.stage.number() >= other.stage.number();
            return false;
        };
        const other_parent = other.parent orelse return true;
        if (parent != other_parent) return parent > other_parent;
        return place.stage.number() >= other.stage.number();
    }
};

/// The parts of the two whole-board reads inside their read transactions,
/// for one `Visitor` type. A type of its own, as `Connection.read` needs a
/// function whose return type is known.
fn WholeBoardRead(comptime Visitor: type) type {
    return struct {
        const Error = WholeBoardError || Visitor.Error;

        fn list_all_tickets_snapshot(reader: *Connection, visitor: *Visitor) Error!void {
            std.debug.assert(reader.database.in_transaction());
            const ticket_count = try reader.count(.totals_tickets, &.{});
            if (ticket_count > board.limits.whole_board_count_max) return error.BoardTooLarge;
            const statement = reader.statements.get(.all_tickets);
            defer statement.reset();
            try statement.bind_all(&.{});
            var ticket: Ticket = undefined;
            var previous: ?Place = null;
            var row_count: u32 = 0;
            while (try statement.step() == .row) : (row_count += 1) {
                // The count is kept with every change; more rows than it
                // means a damaged file. The count is within the limit, so
                // this bounds the loop.
                if (row_count >= ticket_count) return error.Corrupt;
                try ticket.read(statement);
                const place: Place = .{ .parent = ticket.parent, .stage = ticket.stage };
                // The statement follows the `ticket_place` index: parents
                // (the top first) and, under one parent, stages never go down.
                if (previous) |before| std.debug.assert(place.at_or_after(&before));
                previous = place;
                try visitor.ticket(&ticket);
            }
        }

        fn list_all_comments_snapshot(reader: *Connection, visitor: *Visitor) Error!void {
            std.debug.assert(reader.database.in_transaction());
            const comment_count = try reader.count(.totals_comments, &.{});
            if (comment_count > board.limits.whole_board_count_max) return error.BoardTooLarge;
            const statement = reader.statements.get(.all_comments);
            defer statement.reset();
            try statement.bind_all(&.{});
            var comment: Comment = undefined;
            var previous: ?u32 = null;
            var row_count: u32 = 0;
            while (try statement.step() == .row) : (row_count += 1) {
                // The count is kept with every change; more rows than it
                // means a damaged file. The count is within the limit, so
                // this bounds the loop.
                if (row_count >= comment_count) return error.Corrupt;
                try comment.read(statement);
                // The statement orders by number, the primary key.
                if (previous) |before| std.debug.assert(comment.number > before);
                previous = comment.number;
                try visitor.comment(&comment);
            }
        }
    };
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
    const moved = tickets.move(
        &store,
        1,
        .{ .stage = .done, .index = .{ .at = 1 } },
        &testing.now,
        &made,
    );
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
            const position: tickets.Position = .{
                .stage = stage,
                .index = .{ .at = @intCast(index) },
            };
            try tickets.move(&store, made.number, position, &testing.now, &made);
        }
    }
    for (0..3) |_| {
        const sub: tickets.New = .{ .parent = 1, .name = "Step", .dates = null };
        try tickets.create(&store, &sub, &testing.now, &made);
    }
    try tickets.move(
        &store,
        made.number,
        .{ .stage = .done, .index = .{ .at = 0 } },
        &testing.now,
        &made,
    );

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

// A level under a ticket gives the parent's comment total: the comments on
// it and on every ticket below it. Comments on 2 and on 3 give 2 under 1, 2
// under 2 and 1 under 3. A comment added on 1 shows in the next read (3
// under 1), and so does the one on 3 removed (2 under 1, 0 under 3). A total past the board's limit
// is `Corrupt`, and the reader still serves the next read.
test "a level under a ticket gives its parent's comment total" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 3);
    var comment: Comment = undefined;
    try comments.add(&store, 2, "On the form", &testing.now, &comment);
    var on_field: Comment = undefined;
    try comments.add(&store, 3, "On the field", &testing.now, &on_field);

    var level: Level = undefined;
    const reader = &store.readers[0];
    try get_level(reader, 1, &level);
    try std.testing.expectEqual(2, level.parent.?.comment_total);
    try get_level(reader, 2, &level);
    try std.testing.expectEqual(2, level.parent.?.comment_total);
    try get_level(reader, 3, &level);
    try std.testing.expectEqual(1, level.parent.?.comment_total);
    try comments.add(&store, 1, "On the login", &testing.now, &comment);
    try get_level(reader, 1, &level);
    try std.testing.expectEqual(3, level.parent.?.comment_total);
    try comments.remove(&store, on_field.number);
    try get_level(reader, 1, &level);
    try std.testing.expectEqual(2, level.parent.?.comment_total);
    try get_level(reader, 3, &level);
    try std.testing.expectEqual(0, level.parent.?.comment_total);
    try testing.expect_counts(&store);

    try store.writer.database.exec("UPDATE ticket SET comment_total = 10000001 WHERE number = 1");
    try std.testing.expectError(error.Corrupt, get_level(reader, 1, &level));
    try store.writer.database.exec("UPDATE ticket SET comment_total = 2 WHERE number = 1");
    try get_level(reader, 1, &level);
    try std.testing.expectEqual(2, level.parent.?.comment_total);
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
    try std.testing.expectEqualStrings("Form", level.parent.?.ticket.name());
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

/// Makes `count` tickets in the top level's Backlog, numbered 1 to `count`.
fn test_backlog(store: *Store, count: u32) !void {
    var made: Ticket = undefined;
    for (0..count) |_| {
        const new: tickets.New = .{ .parent = null, .name = "Card", .dates = null };
        try tickets.create(store, &new, &testing.now, &made);
    }
}

/// The most pages a test column of up to `ticket_count` tickets has.
fn test_page_count_max(ticket_count: u32) u32 {
    return @divFloor(ticket_count, board.limits.column_page_card_count) + 2;
}

/// Reads every page of `column` from the start, its level's first page then
/// the pages after it, for a test, and writes the numbers in order into
/// `numbers`.
fn test_page_all(store: *Store, column: Column, numbers: []u32) ![]const u32 {
    const reader = &store.readers[0];
    var level: Level = undefined;
    try get_level(reader, column.parent, &level);
    const first = &level.columns.getPtr(column.stage).page;
    var count: u32 = 0;
    for (first.slice()) |*card| {
        std.debug.assert(count < numbers.len);
        numbers[count] = card.number;
        count += 1;
    }
    var page: ColumnPage = undefined;
    var after = first.next;
    var page_index: u32 = 0;
    while (after) |*cursor| : (page_index += 1) {
        std.debug.assert(page_index < test_page_count_max(@intCast(numbers.len)));
        try list_column(reader, column, cursor, &page);
        for (page.slice()) |*card| {
            std.debug.assert(count < numbers.len);
            numbers[count] = card.number;
            count += 1;
        }
        after = page.next;
    }
    return numbers[0..count];
}

/// Pages from `after` to the end of `column` and counts how often each
/// ticket appears, by number, into `seen`, which the caller zeroes.
fn test_page_rest(
    reader: *Connection,
    column: Column,
    after: *const Cursor,
    seen: []u32,
) !void {
    var page: ColumnPage = undefined;
    var cursor: ?Cursor = after.*;
    var page_index: u32 = 0;
    while (cursor) |*from| : (page_index += 1) {
        std.debug.assert(page_index < test_page_count_max(@intCast(seen.len)));
        try list_column(reader, column, from, &page);
        for (page.slice()) |*card| seen[card.number] += 1;
        cursor = page.next;
    }
}

/// The first page of the top level's Backlog, read with its level into
/// `level`, and each of its tickets counted once into `seen`.
fn test_first_page(store: *Store, level: *Level, seen: []u32) !*const LevelColumn {
    try get_level(&store.readers[0], null, level);
    const backlog = level.columns.getPtr(.backlog);
    for (backlog.page.slice()) |*card| seen[card.number] += 1;
    return backlog;
}

// Makes 250 tickets in Backlog and pages through them, 50 with the level,
// then 100 at a time: every ticket once, in order, and no cursor after the
// last page.
test "paging a column to the end gives every ticket once, in order" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try test_backlog(&store, 250);
    var expected: [250]u32 = undefined;
    for (&expected, 1..) |*number, index| number.* = @intCast(index);
    var numbers: [300]u32 = undefined;
    const column: Column = .{ .parent = null, .stage = .backlog };
    const paged = try test_page_all(&store, column, &numbers);
    try std.testing.expectEqualSlices(u32, &expected, paged);
}

// The level's first page ends at ticket 50. That ticket is then dragged down
// past the next page, or up to the top, before the rest is paged: every
// ticket that did not move appears exactly once.
test "dragging the cursor's ticket between two pages skips and repeats nothing" {
    const drags = [_]u32{ 200, 0 };
    for (drags) |index| {
        var directory = sqlite.testing.temporary_directory();
        defer directory.cleanup();
        var store: Store = undefined;
        try testing.store_open(&store, &directory);
        defer store.close();

        try test_backlog(&store, 250);
        const column: Column = .{ .parent = null, .stage = .backlog };
        var seen: [251]u32 = @splat(0);
        var level: Level = undefined;
        const cursor = (try test_first_page(&store, &level, &seen)).page.next.?;
        try std.testing.expectEqual(50, cursor.number);

        var made: Ticket = undefined;
        const position: tickets.Position = .{ .stage = .backlog, .index = .{ .at = index } };
        try tickets.move(&store, 50, position, &testing.now, &made);
        try test_page_rest(&store.readers[0], column, &cursor, &seen);
        for (seen[1..], 1..) |times, number| {
            if (number == 50) continue;
            try std.testing.expectEqual(1, times);
        }
    }
}

// The level's first page ends at ticket 50. Then the bottom ticket moves to
// index 150, 500 times, which re-keys the column: the top ticket's key
// changes, and the level's cursor now carries the count. The rest is paged
// after ticket 50's new key: tickets 1 to 150 never moved, and each appears
// exactly once.
test "a re-key between two pages skips and repeats nothing while the cursor's ticket stays" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try test_backlog(&store, 250);
    const reader = &store.readers[0];
    const column: Column = .{ .parent = null, .stage = .backlog };
    var seen: [251]u32 = @splat(0);
    var level: Level = undefined;
    const first = try test_first_page(&store, &level, &seen);
    const top_before = first.page.slice()[0];
    const cursor = first.page.next.?;
    try std.testing.expectEqual(0, cursor.rekey_count);

    var made: Ticket = undefined;
    for (0..500) |_| {
        var numbers: [300]u32 = undefined;
        const order = try test_page_all(&store, column, &numbers);
        const position: tickets.Position = .{ .stage = .backlog, .index = .{ .at = 150 } };
        try tickets.move(&store, order[order.len - 1], position, &testing.now, &made);
    }
    var after: Level = undefined;
    try get_level(reader, null, &after);
    const top_after = after.columns.getPtr(.backlog).page.slice()[0];
    try std.testing.expectEqual(top_before.number, top_after.number);
    try std.testing.expect(!std.mem.eql(u8, top_before.rank(), top_after.rank()));
    try std.testing.expect(after.columns.getPtr(.backlog).page.next.?.rekey_count >= 1);

    try test_page_rest(reader, column, &cursor, &seen);
    for (seen[1..151]) |times| try std.testing.expectEqual(1, times);
}

// The column's re-key count is raised by SQL, with no key changed, so each
// exit of the cursor rule runs on a column whose order is known: a cursor
// whose ticket is still there, a count ahead of the column's (as a client
// might send), a ticket moved to another stage, and one removed. Each next
// page starts right after the cursor's place.
test "a cursor from before a re-key starts the page in the right place on every path" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try test_backlog(&store, 160);
    const reader = &store.readers[0];
    const column: Column = .{ .parent = null, .stage = .backlog };
    var seen: [161]u32 = @splat(0);
    var level: Level = undefined;
    const cursor = (try test_first_page(&store, &level, &seen)).page.next.?;
    try std.testing.expectEqual(50, cursor.number);
    try store.writer.database.exec("UPDATE stage_count SET rekey_count = rekey_count + 1");
    var page: ColumnPage = undefined;

    try list_column(reader, column, &cursor, &page);
    try std.testing.expectEqual(51, page.slice()[0].number);
    var ahead = cursor;
    ahead.rekey_count += 5;
    try list_column(reader, column, &ahead, &page);
    try std.testing.expectEqual(51, page.slice()[0].number);
    var made: Ticket = undefined;
    try tickets.move(&store, 50, .{ .stage = .done, .index = .{ .at = 0 } }, &testing.now, &made);
    try list_column(reader, column, &cursor, &page);
    try std.testing.expectEqual(51, page.slice()[0].number);
    try tickets.remove(&store, 50);
    try list_column(reader, column, &cursor, &page);
    try std.testing.expectEqual(51, page.slice()[0].number);
}

// A parent not on the board is `NotFound`; an empty column under a real
// parent, never counted, gives an empty page and no cursor.
test "a column under a missing parent is NotFound, and an empty one gives no cards" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try test_backlog(&store, 1);
    const reader = &store.readers[0];
    var level: Level = undefined;
    try get_level(reader, null, &level);
    const cursor = cursor_after(&level.columns.getPtr(.backlog).page.slice()[0], 0);
    var page: ColumnPage = undefined;
    const missing: Column = .{ .parent = 9, .stage = .backlog };
    try std.testing.expectError(error.NotFound, list_column(reader, missing, &cursor, &page));
    const empty: Column = .{ .parent = 1, .stage = .todo };
    try list_column(reader, empty, &cursor, &page);
    try std.testing.expectEqual(0, page.card_count);
    try std.testing.expectEqual(null, page.next);
}

// Changes a board, closes the store and opens the same file again: the order,
// a description, a removal, the comments and their roll-up, and the next
// numbers all last, as the page's "after a reload" cases expect.
test "changes last after the store is closed and opened again" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    {
        var store: Store = undefined;
        try testing.store_open(&store, &directory);
        defer store.close();

        var made: Ticket = undefined;
        try test_backlog(&store, 3);
        try tickets.move(
            &store,
            2,
            .{ .stage = .backlog, .index = .{ .at = 0 } },
            &testing.now,
            &made,
        );
        try tickets.set_description(&store, 1, "Users sign in.", &testing.now, &made);
        try tickets.remove(&store, 3);
        // Comments on ticket 1 and on its sub-ticket 4; the first one goes.
        const sub: tickets.New = .{ .parent = 1, .name = "Form", .dates = null };
        try tickets.create(&store, &sub, &testing.now, &made);
        var comment: Comment = undefined;
        try comments.add(&store, 1, "Gone", &testing.now, &comment);
        try comments.add(&store, 4, "Kept", &testing.now, &comment);
        try comments.remove(&store, 1);
    }

    var reopened: Store = undefined;
    try testing.store_open(&reopened, &directory);
    defer reopened.close();

    const reader = &reopened.readers[0];
    var level: Level = undefined;
    const level_top: ?u32 = null;
    try get_level(reader, level_top, &level);
    const backlog = level.columns.getPtr(.backlog).page.slice();
    try std.testing.expectEqual(2, backlog.len);
    try std.testing.expectEqual(2, backlog[0].number);
    try std.testing.expectEqual(1, backlog[1].number);
    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try get_ticket(reader, 1, &ticket, &trail);
    try std.testing.expectEqualStrings("Users sign in.", ticket.description());
    try std.testing.expectError(error.NotFound, get_ticket(reader, 3, &ticket, &trail));
    var created: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Card", .dates = null };
    try tickets.create(&reopened, &new, &testing.now, &created);
    try std.testing.expectEqual(5, created.number);
    // The kept comment is still rolled up to ticket 1, and the next comment
    // takes a number above the removed one.
    var numbers: [4]u32 = undefined;
    try std.testing.expectEqualSlices(u32, &.{2}, try test_comments_all(reader, 1, &numbers));
    var comment: Comment = undefined;
    try comments.add(&reopened, 1, "After", &testing.now, &comment);
    try std.testing.expectEqual(3, comment.number);
    try testing.expect_counts(&reopened);
}

/// The most pages a test's `comment_count` comments take.
fn test_comment_page_count_max(comment_count: u32) u32 {
    return @divFloor(comment_count, board.limits.comment_page_comment_count) + 2;
}

/// Pages the comments rolled up under `cursor.ticket` from `cursor` to the
/// end, newest first, and counts how often each appears, by number, into
/// `seen`, which the caller zeroes.
fn test_comments_rest(reader: *Connection, cursor: *const CommentCursor, seen: []u32) !void {
    var page: CommentPage = undefined;
    var before = cursor.before;
    var page_index: u32 = 0;
    while (true) : (page_index += 1) {
        std.debug.assert(page_index < test_comment_page_count_max(@intCast(seen.len)));
        try list_comments(reader, &.{ .ticket = cursor.ticket, .before = before }, &page);
        for (page.slice()) |*page_comment| seen[page_comment.comment.number] += 1;
        before = page.next orelse break;
    }
}

/// Every comment rolled up under ticket `ticket_number`, newest first, page after
/// page, written into `numbers`, for a test.
fn test_comments_all(reader: *Connection, ticket_number: u32, numbers: []u32) ![]const u32 {
    var page: CommentPage = undefined;
    var count: u32 = 0;
    var before: ?u32 = null;
    var page_index: u32 = 0;
    while (true) : (page_index += 1) {
        std.debug.assert(page_index < test_comment_page_count_max(@intCast(numbers.len)));
        try list_comments(reader, &.{ .ticket = ticket_number, .before = before }, &page);
        for (page.slice()) |*page_comment| {
            std.debug.assert(count < numbers.len);
            numbers[count] = page_comment.comment.number;
            count += 1;
        }
        before = page.next orelse break;
    }
    return numbers[0..count];
}

// A page over a ticket and its two sub-tickets names, for each comment, the
// ticket the comment is on itself, newest first.
test "a comment page names each comment's own ticket" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const board_tickets = [_]tickets.New{
        .{ .parent = null, .name = "Login", .dates = null },
        .{ .parent = 1, .name = "Form", .dates = null },
        .{ .parent = 1, .name = "Field", .dates = null },
    };
    for (&board_tickets) |*new| try tickets.create(&store, new, &testing.now, &made);
    var comment: Comment = undefined;
    for ([_]u32{ 1, 2, 3 }) |ticket_number| {
        try comments.add(&store, ticket_number, "Noted", &testing.now, &comment);
    }
    try testing.expect_counts(&store);

    var page: CommentPage = undefined;
    try list_comments(&store.readers[0], &.{ .ticket = 1, .before = null }, &page);
    const expected = [_]struct { number: u32, ticket: u32, name: []const u8 }{
        .{ .number = 3, .ticket = 3, .name = "Field" },
        .{ .number = 2, .ticket = 2, .name = "Form" },
        .{ .number = 1, .ticket = 1, .name = "Login" },
    };
    try std.testing.expectEqual(expected.len, page.slice().len);
    try std.testing.expectEqual(null, page.next);
    for (page.slice(), expected) |*page_comment, wanted| {
        try std.testing.expectEqual(wanted.number, page_comment.comment.number);
        try std.testing.expectEqual(wanted.ticket, page_comment.comment.ticket);
        try std.testing.expectEqualStrings(wanted.name, page_comment.ticket_name());
    }
}

// Makes a chain 32 deep and adds one comment at the top and one on the
// deepest ticket. The deepest one is rolled up to every ticket above it; the
// top one shows only on the top ticket.
test "a comment rolls up to every ticket above it, at depth 1 and 32" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, board.limits.depth_max);
    var comment: Comment = undefined;
    try comments.add(&store, 1, "At the top", &testing.now, &comment);
    try comments.add(&store, board.limits.depth_max, "At the bottom", &testing.now, &comment);

    const reader = &store.readers[0];
    var numbers: [8]u32 = undefined;
    try std.testing.expectEqualSlices(u32, &.{ 2, 1 }, try test_comments_all(reader, 1, &numbers));
    try std.testing.expectEqualSlices(u32, &.{2}, try test_comments_all(reader, 16, &numbers));
    const deepest = board.limits.depth_max;
    try std.testing.expectEqualSlices(u32, &.{2}, try test_comments_all(reader, deepest, &numbers));
    try std.testing.expectError(error.NotFound, test_comments_all(reader, 99, &numbers));
    try testing.expect_counts(&store);
}

// Adds 120 comments over a ticket and its sub-ticket, then pages the
// ticket's roll-up: 50, 50 and 20, every comment once, newest first.
test "paging a ticket's comments to the end gives every one once, newest first" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const chain = [_]tickets.New{
        .{ .parent = null, .name = "Login", .dates = null },
        .{ .parent = 1, .name = "Form", .dates = null },
    };
    for (&chain) |*new| try tickets.create(&store, new, &testing.now, &made);
    const comment_count: u32 = 120;
    var comment: Comment = undefined;
    for (0..comment_count) |index| {
        const on: u32 = if (index % 2 == 0) 1 else 2;
        try comments.add(&store, on, "Note", &testing.now, &comment);
    }

    var expected: [comment_count]u32 = undefined;
    for (&expected, 0..) |*number, index| number.* = comment_count - @as(u32, @intCast(index));
    var numbers: [200]u32 = undefined;
    const paged = try test_comments_all(&store.readers[0], 1, &numbers);
    try std.testing.expectEqualSlices(u32, &expected, paged);
    try testing.expect_counts(&store);
}

// Reads the first page of 120 comments, then adds new ones and removes old
// ones not yet seen, and the cursor's own comment, before reading on. Every
// comment older than the page that stayed appears once; the new ones belong
// before the cursor, so they do not.
test "paging comments while others are added and removed skips and repeats none" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &new, &testing.now, &made);
    const comment_count: u32 = 120;
    const newer_count: u32 = 5;
    var comment: Comment = undefined;
    for (0..comment_count) |_| try comments.add(&store, 1, "Note", &testing.now, &comment);

    const reader = &store.readers[0];
    var page: CommentPage = undefined;
    try list_comments(reader, &.{ .ticket = 1, .before = null }, &page);
    var seen: [comment_count + newer_count + 1]u32 = @splat(0);
    for (page.slice()) |*page_comment| seen[page_comment.comment.number] += 1;
    const cursor = page.next.?;
    const oldest_shown = comment_count - board.limits.comment_page_comment_count + 1;
    try std.testing.expectEqual(oldest_shown, cursor);

    for (0..newer_count) |_| try comments.add(&store, 1, "Newer", &testing.now, &comment);
    const removed = [_]u32{ cursor, 70, 40, 1 };
    for (removed) |gone| try comments.remove(&store, gone);
    try test_comments_rest(reader, &.{ .ticket = 1, .before = cursor }, &seen);
    for (seen[1 .. comment_count + 1], 1..) |times, number| {
        // The cursor's own comment was on the first page.
        const was_removed = std.mem.indexOfScalar(u32, removed[1..], @intCast(number)) != null;
        try std.testing.expectEqual(@as(u32, if (was_removed) 0 else 1), times);
    }
    for (seen[comment_count + 1 ..]) |times| try std.testing.expectEqual(0, times);
    try testing.expect_counts(&store);
}

// The edges of the page: a ticket with no comments, with exactly one page,
// and with one past it; and a cursor below the oldest comment.
test "a comment page is empty, exactly full, or full with one more after it" {
    const Case = struct { comment_count: u32, first_page: u32, more: bool };
    const page_size = board.limits.comment_page_comment_count;
    const cases = [_]Case{
        .{ .comment_count = 0, .first_page = 0, .more = false },
        .{ .comment_count = page_size, .first_page = page_size, .more = false },
        .{ .comment_count = page_size + 1, .first_page = page_size, .more = true },
    };
    for (cases) |case| {
        var directory = sqlite.testing.temporary_directory();
        defer directory.cleanup();
        var store: Store = undefined;
        try testing.store_open(&store, &directory);
        defer store.close();

        var made: Ticket = undefined;
        const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
        try tickets.create(&store, &new, &testing.now, &made);
        var comment: Comment = undefined;
        for (0..case.comment_count) |_| {
            try comments.add(&store, 1, "Note", &testing.now, &comment);
        }

        const reader = &store.readers[0];
        var page: CommentPage = undefined;
        try list_comments(reader, &.{ .ticket = 1, .before = null }, &page);
        try std.testing.expectEqual(case.first_page, page.comment_count);
        try std.testing.expectEqual(case.more, page.next != null);
        try list_comments(reader, &.{ .ticket = 1, .before = 1 }, &page);
        try std.testing.expectEqual(0, page.comment_count);
        try std.testing.expectEqual(null, page.next);
        try testing.expect_counts(&store);
    }
}

// A sub-ticket with comments is removed: its comments leave its parent's
// roll-up, and the parent's own comment stays.
test "a removed ticket's comments leave its parent's roll-up" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const chain = [_]tickets.New{
        .{ .parent = null, .name = "Login", .dates = null },
        .{ .parent = 1, .name = "Form", .dates = null },
    };
    for (&chain) |*new| try tickets.create(&store, new, &testing.now, &made);
    var comment: Comment = undefined;
    try comments.add(&store, 1, "On the parent", &testing.now, &comment);
    try comments.add(&store, 2, "On the sub-ticket", &testing.now, &comment);
    var numbers: [8]u32 = undefined;
    const reader = &store.readers[0];
    try std.testing.expectEqualSlices(u32, &.{ 2, 1 }, try test_comments_all(reader, 1, &numbers));

    try tickets.remove(&store, 2);
    try std.testing.expectEqualSlices(u32, &.{1}, try test_comments_all(reader, 1, &numbers));
    try testing.expect_counts(&store);
}

/// Collects what a whole-board read passes, for a test.
const TestCollect = struct {
    numbers: [16]u32 = undefined,
    count: u32 = 0,

    pub const Error = error{};

    pub fn ticket(collect: *TestCollect, given: *const Ticket) Error!void {
        std.debug.assert(collect.count < collect.numbers.len);
        collect.numbers[collect.count] = given.number;
        collect.count += 1;
    }

    pub fn comment(collect: *TestCollect, given: *const Comment) Error!void {
        std.debug.assert(collect.count < collect.numbers.len);
        collect.numbers[collect.count] = given.number;
        collect.count += 1;
    }

    fn slice(collect: *const TestCollect) []const u32 {
        return collect.numbers[0..collect.count];
    }
};

// Makes tickets over two levels, two parents and two stages, and comments
// out of ticket order, then reads the whole board: the tickets by parent,
// stage and key, the comments oldest first.
test "the whole-board reads give every ticket in board order and every comment oldest first" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const board_tickets = [_]tickets.New{
        .{ .parent = null, .name = "Login", .dates = null },
        .{ .parent = null, .name = "Search", .dates = null },
        .{ .parent = 1, .name = "Form", .dates = null },
        .{ .parent = null, .name = "Board", .dates = null },
        .{ .parent = 2, .name = "Filter", .dates = null },
    };
    for (&board_tickets) |*new| try tickets.create(&store, new, &testing.now, &made);
    // Ticket 1 takes Done's middle key, which sorts after the Backlog keys of
    // 2 and 4, so only the stage puts it after them.
    try tickets.move(&store, 4, .{ .stage = .backlog, .index = .{ .at = 0 } }, &testing.now, &made);
    try tickets.move(&store, 1, .{ .stage = .done, .index = .{ .at = 0 } }, &testing.now, &made);
    var comment: Comment = undefined;
    try comments.add(&store, 3, "First", &testing.now, &comment);
    try comments.add(&store, 1, "Second", &testing.now, &comment);
    try comments.add(&store, 4, "Third", &testing.now, &comment);

    const reader = &store.readers[0];
    var collect: TestCollect = .{};
    try list_all_tickets(TestCollect, reader, &collect);
    // The top level's Backlog (4, then 2), its Done (1), then under 1 (3),
    // then under 2 (5).
    try std.testing.expectEqualSlices(u32, &.{ 4, 2, 1, 3, 5 }, collect.slice());
    collect = .{};
    try list_all_comments(TestCollect, reader, &collect);
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, collect.slice());
    try testing.expect_counts(&store);
}

// One ticket and one comment are on the board, and the counts are set by
// SQL: at the whole-board limit both reads pass, and one past it each is
// `BoardTooLarge` before passing anything. A count below the rows is
// `Corrupt`.
test "the whole-board reads refuse a board over 10,000, and a count below the rows" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &new, &testing.now, &made);
    var comment: Comment = undefined;
    try comments.add(&store, 1, "First", &testing.now, &comment);
    const reader = &store.readers[0];
    const limit = board.limits.whole_board_count_max;
    const Outcome = enum { passes, too_large, corrupt };
    const Case = struct { sql: [:0]const u8, tickets: Outcome, comments: Outcome };
    const at_limit = std.fmt.comptimePrint("UPDATE totals SET tickets = {d}, comments = {d}", .{
        limit,
        limit,
    });
    const tickets_over = std.fmt.comptimePrint("UPDATE totals SET tickets = {d}, comments = 1", .{
        limit + 1,
    });
    const comments_over = std.fmt.comptimePrint("UPDATE totals SET tickets = 1, comments = {d}", .{
        limit + 1,
    });
    const cases = [_]Case{
        .{ .sql = at_limit, .tickets = .passes, .comments = .passes },
        .{ .sql = tickets_over, .tickets = .too_large, .comments = .passes },
        .{ .sql = comments_over, .tickets = .passes, .comments = .too_large },
        .{
            .sql = "UPDATE totals SET tickets = 0, comments = 0",
            .tickets = .corrupt,
            .comments = .corrupt,
        },
    };
    for (cases) |case| {
        try store.writer.database.exec(case.sql);
        var collect: TestCollect = .{};
        const tickets_given = list_all_tickets(TestCollect, reader, &collect);
        switch (case.tickets) {
            .passes => try tickets_given,
            .too_large => {
                try std.testing.expectError(error.BoardTooLarge, tickets_given);
                try std.testing.expectEqual(0, collect.count);
            },
            .corrupt => try std.testing.expectError(error.Corrupt, tickets_given),
        }
        collect = .{};
        const comments_given = list_all_comments(TestCollect, reader, &collect);
        switch (case.comments) {
            .passes => try comments_given,
            .too_large => {
                try std.testing.expectError(error.BoardTooLarge, comments_given);
                try std.testing.expectEqual(0, collect.count);
            },
            .corrupt => try std.testing.expectError(error.Corrupt, comments_given),
        }
    }
}
