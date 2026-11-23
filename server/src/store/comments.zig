//! The comment changes. Each runs in one transaction on the writer: its checks
//! in the order of `board.refusal.order`, then its writes, then the commit, or
//! nothing at all.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const Store = @import("Store.zig");
const Comment = @import("Comment.zig");
const Connection = @import("Connection.zig");
const tickets = @import("tickets.zig");
const Ticket = @import("Ticket.zig");
const levels = @import("levels.zig");
const lookup = @import("lookup.zig");
const testing = @import("testing.zig");

/// What `add` can refuse, and its failures.
pub const AddError = error{ NotFound, Blank, TooLong, CommentLimit } || Connection.Error;

/// Adds a comment with `text` to ticket `number`, received at time `now`, and
/// gives it back in `comment`. Refused, in order: a ticket not on the board
/// (`NotFound`), the text's rules, then the limits: the board is full of
/// comments, the ticket holds its most, or the numbers are used up
/// (`CommentLimit`). The comment is rolled up to the ticket and to every
/// ticket above it.
pub fn add(
    store: *Store,
    number: u32,
    text: []const u8,
    now: *const tickets.Time,
    comment: *Comment,
) AddError!void {
    std.debug.assert(number >= 1);
    std.debug.assert(tickets.is_time(now));
    try store.writer.change(add_locked, .{ number, text, now, comment });
}

/// The part of `add` inside its transaction.
fn add_locked(
    writer: *Connection,
    number: u32,
    text: []const u8,
    now: *const tickets.Time,
    comment: *Comment,
) AddError!void {
    std.debug.assert(writer.database.in_transaction());
    // `NotFound` first, in order; the depth then says how many roll-up rows
    // the comment takes.
    const depth = try lookup.depth_of(writer, number) orelse return error.NotFound;
    const text_clean = try board.text.clean_comment(text);
    const comment_count = try writer.count(.totals_comments, &.{});
    const comment_number_last = try writer.count_or_null(.comment_number_last, &.{}) orelse 0;
    // Every comment on the board took a number, and none was given twice.
    if (comment_count > comment_number_last) return error.Corrupt;
    if (comment_count >= board.limits.comment_count_max) return error.CommentLimit;
    const ticket_comment_count = try writer.count(.ticket_comment_count, &.{
        .{ .integer = number },
    });
    if (ticket_comment_count > comment_count) return error.Corrupt;
    if (ticket_comment_count >= board.limits.ticket_comment_count_max) return error.CommentLimit;
    if (comment_number_last >= board.limits.generated_number_max) return error.CommentLimit;

    const insert = writer.statements.get(.comment_insert);
    defer insert.reset();
    try insert.bind_all(&.{
        .{ .integer = number },
        .{ .text = text_clean },
        .{ .text = now },
    });
    if (try insert.step() != .row) return error.Corrupt;
    try comment.read(insert);
    if (try insert.step() != .done) return error.Corrupt;
    // The row read back is the one written, at a number never given before.
    std.debug.assert(comment.number > comment_number_last);
    std.debug.assert(comment.ticket == number);
    std.debug.assert(std.mem.eql(u8, comment.text(), text_clean));
    std.debug.assert(std.mem.eql(u8, &comment.at, now));

    try add_rollup(writer, &.{
        .ticket_number = number,
        .ticket_depth = depth,
        .comment_number = comment.number,
    });
    try writer.run(.ticket_comment_count_add, &.{ .{ .integer = number }, .{ .integer = 1 } });
    try writer.run(.totals_comments_add, &.{.{ .integer = 1 }});
}

/// A comment to roll up: the ticket it is on, that ticket's depth, and the
/// comment's number. Named, so the two numbers cannot be swapped.
const Rollup = struct { ticket_number: u32, ticket_depth: u8, comment_number: u32 };

/// Writes the roll-up rows of `rollup.comment_number`: one for its ticket and
/// one for each ticket above it, walking up one parent at a time. The walk
/// takes exactly as many steps as the ticket's depth; any other chain means a
/// damaged file.
fn add_rollup(writer: *Connection, rollup: *const Rollup) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(rollup.ticket_number >= 1);
    std.debug.assert(rollup.comment_number >= 1);
    std.debug.assert(rollup.ticket_depth >= 1);
    std.debug.assert(rollup.ticket_depth <= board.limits.depth_max);
    var next: ?u32 = rollup.ticket_number;
    var row_count: u8 = 0;
    while (row_count < rollup.ticket_depth) : (row_count += 1) {
        // The chain ends before the depth says it does.
        const ancestor = next orelse return error.Corrupt;
        try writer.run(.comment_rollup_insert, &.{
            .{ .integer = ancestor },
            .{ .integer = rollup.comment_number },
        });
        var rank_buffer: [board.limits.rank_bytes_max]u8 = undefined;
        // The ticket was found above, and a parent outlives its sub-tickets.
        const location = try lookup.location_of(writer, ancestor, &rank_buffer) orelse {
            return error.Corrupt;
        };
        next = location.parent;
    }
    // The chain goes on past the depth.
    if (next != null) return error.Corrupt;
    std.debug.assert(row_count == rollup.ticket_depth);
}

/// A ticket on a level, for a test: its number, and its parent (null at the
/// top). Named, so the two numbers cannot be swapped.
const TestCard = struct { parent: ?u32, number: u32 };

/// The comment count shown on ticket `number`'s card in its level, for a test.
fn test_comment_count(store: *Store, wanted: TestCard) !u32 {
    var level: levels.Level = undefined;
    try levels.get_level(&store.readers[0], wanted.parent, &level);
    for (level.columns.getPtr(.backlog).page.slice()) |*card| {
        if (card.number == wanted.number) return card.comment_count;
    }
    return error.TestUnexpectedResult;
}

// Adds a comment to a top-level ticket and one to a ticket at depth 3: each
// comes back trimmed, numbered in order, on its ticket, at the time given,
// and the ticket's card counts it.
test "a comment is added to a ticket at the top and at depth 3" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    var parent: ?u32 = null;
    for (0..3) |_| {
        const new: tickets.New = .{ .parent = parent, .name = "Level", .dates = null };
        try tickets.create(&store, &new, &testing.now, &made);
        parent = made.number;
    }

    const level_top: ?u32 = null;
    var comment: Comment = undefined;
    try add(&store, 1, "  Looks good\nShip it \n", &testing.now, &comment);
    try std.testing.expectEqual(1, comment.number);
    try std.testing.expectEqual(1, comment.ticket);
    try std.testing.expectEqualStrings("Looks good\nShip it", comment.text());
    try std.testing.expectEqualStrings(&testing.now, &comment.at);
    try add(&store, 3, "Deep", &testing.now, &comment);
    try std.testing.expectEqual(2, comment.number);
    try std.testing.expectEqual(3, comment.ticket);

    const top_card: TestCard = .{ .parent = level_top, .number = 1 };
    try std.testing.expectEqual(1, try test_comment_count(&store, top_card));
    try std.testing.expectEqual(1, try test_comment_count(&store, .{ .parent = 2, .number = 3 }));
    try std.testing.expectEqual(0, try test_comment_count(&store, .{ .parent = 1, .number = 2 }));
}

// One case for each refusal before the limits, which have their own tests,
// and one for each pair of neighbours in the error order: the refusal
// expected is the first in `board.refusal.order` of those broken.
test "a comment is refused for a missing ticket, then for its text, in order" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &new, &testing.now, &made);
    const too_long = comptime testing.repeated("x", board.limits.comment_chars_max + 1);
    const Case = struct { number: u32, text: []const u8, broken: []const board.refusal.Refusal };
    const cases = [_]Case{
        .{ .number = 2, .text = "Looks good", .broken = &.{error.NotFound} },
        .{ .number = 1, .text = " \n ", .broken = &.{error.Blank} },
        .{ .number = 1, .text = too_long, .broken = &.{error.TooLong} },
        .{ .number = 2, .text = "", .broken = &.{ error.Blank, error.NotFound } },
        .{ .number = 2, .text = too_long, .broken = &.{ error.TooLong, error.NotFound } },
    };
    var comment: Comment = undefined;
    for (&cases) |*case| {
        const refusal = testing.first_in_order(case.broken);
        const added = add(&store, case.number, case.text, &testing.now, &comment);
        try std.testing.expectError(refusal, added);
    }
    // Nothing refused was added, and no number was used.
    const level_top: ?u32 = null;
    try add(&store, 1, "Looks good", &testing.now, &comment);
    try std.testing.expectEqual(1, comment.number);
    const top_card: TestCard = .{ .parent = level_top, .number = 1 };
    try std.testing.expectEqual(1, try test_comment_count(&store, top_card));
}

/// The counts a limit test sets by SQL, named as `add` names them: the
/// board's comments, the last comment number, and ticket 1's own comments.
const TestCounts = struct {
    comment_count: u32,
    comment_number_last: u32,
    ticket_comment_count: u32,

    /// SQL that sets these counts. They stay consistent as the store keeps
    /// them, or `add` would find them `Corrupt`: the last number is at least
    /// the board's count, which is at least ticket 1's, which holds the one
    /// comment `test_limit_store_open` adds.
    fn sql(comptime counts: TestCounts) [:0]const u8 {
        std.debug.assert(counts.ticket_comment_count >= 1);
        std.debug.assert(counts.ticket_comment_count <= counts.comment_count);
        std.debug.assert(counts.comment_count <= counts.comment_number_last);
        return std.fmt.comptimePrint(
            "UPDATE totals SET comments = {d}; " ++
                "UPDATE sqlite_sequence SET seq = {d} WHERE name = 'comment'; " ++
                "UPDATE ticket SET comment_count = {d} WHERE number = 1",
            .{ counts.comment_count, counts.comment_number_last, counts.ticket_comment_count },
        );
    }
};

/// Opens a store with tickets 1 and 2 and one comment on ticket 1, so the
/// comment sequence has its row, for the limit tests.
fn test_limit_store_open(store: *Store, directory: *std.testing.TmpDir) !void {
    try testing.store_open(store, directory);
    errdefer store.close();

    var made: Ticket = undefined;
    for (0..2) |_| {
        const new: tickets.New = .{ .parent = null, .name = "Card", .dates = null };
        try tickets.create(store, &new, &testing.now, &made);
    }
    try std.testing.expectEqual(2, made.number);
    var comment: Comment = undefined;
    try add(store, 1, "First", &testing.now, &comment);
    try std.testing.expectEqual(1, comment.number);
    try std.testing.expectEqual(1, comment.ticket);
}

/// Checks that a comment breaking one of the limits and a text rule too is
/// refused for the text, which comes first in the order, on ticket `number`.
fn test_expect_text_first(store: *Store, number: u32) !void {
    var comment: Comment = undefined;
    const too_long = comptime testing.repeated("x", board.limits.comment_chars_max + 1);
    const long_first = testing.first_in_order(&.{ error.CommentLimit, error.TooLong });
    try std.testing.expectError(long_first, add(store, number, too_long, &testing.now, &comment));
    const blank_first = testing.first_in_order(&.{ error.CommentLimit, error.Blank });
    try std.testing.expectError(blank_first, add(store, number, " ", &testing.now, &comment));
}

// The counts are set by SQL, so the test needs no ten million adds. On the
// full board a comment is refused for its text before the limit.
test "the 10,000,000th comment is added and the next is refused, after its text" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_limit_store_open(&store, &directory);
    defer store.close();

    const below = board.limits.comment_count_max - 1;
    const counts_sql = comptime TestCounts.sql(.{
        .comment_count = below,
        .comment_number_last = below,
        .ticket_comment_count = 1,
    });
    try store.writer.database.exec(counts_sql);
    var comment: Comment = undefined;
    try add(&store, 2, "The last", &testing.now, &comment);
    try std.testing.expectEqual(board.limits.comment_count_max, comment.number);
    const more = add(&store, 2, "One more", &testing.now, &comment);
    try std.testing.expectError(error.CommentLimit, more);
    try test_expect_text_first(&store, 2);
}

// Ticket 1's own count is set by SQL to one below its limit: it takes one more
// comment and refuses the next, while ticket 2 still takes them. At the limit
// a comment is refused for its text first.
test "a ticket's 10,000th comment is added and the next is refused, after its text" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_limit_store_open(&store, &directory);
    defer store.close();

    const below = board.limits.ticket_comment_count_max - 1;
    const counts_sql = comptime TestCounts.sql(.{
        .comment_count = below,
        .comment_number_last = below,
        .ticket_comment_count = below,
    });
    try store.writer.database.exec(counts_sql);
    var comment: Comment = undefined;
    try add(&store, 1, "The last", &testing.now, &comment);
    try std.testing.expectEqual(1, comment.ticket);
    try std.testing.expectEqual(board.limits.ticket_comment_count_max, comment.number);
    const more = add(&store, 1, "One more", &testing.now, &comment);
    try std.testing.expectError(error.CommentLimit, more);
    try add(&store, 2, "Elsewhere", &testing.now, &comment);
    try std.testing.expectEqual(2, comment.ticket);
    try test_expect_text_first(&store, 1);
}

// The last number is set by SQL to one below the largest. With the numbers
// used up, a comment is refused for its text first.
test "comment number 99,999,999 is given and the next is refused, after its text" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_limit_store_open(&store, &directory);
    defer store.close();

    const counts_sql = comptime TestCounts.sql(.{
        .comment_count = 1,
        .comment_number_last = board.limits.generated_number_max - 1,
        .ticket_comment_count = 1,
    });
    try store.writer.database.exec(counts_sql);
    var comment: Comment = undefined;
    try add(&store, 2, "The last", &testing.now, &comment);
    try std.testing.expectEqual(board.limits.generated_number_max, comment.number);
    const more = add(&store, 2, "One more", &testing.now, &comment);
    try std.testing.expectError(error.CommentLimit, more);
    try test_expect_text_first(&store, 2);
}
