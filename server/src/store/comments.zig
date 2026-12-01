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
const row = @import("row.zig");
const time = @import("time.zig");
const testing = @import("testing.zig");

/// What `add` can refuse, and its failures.
pub const AddError = error{ NotFound, Blank, TooLong, CommentLimit } || Connection.Error;

/// Adds a comment with `text` to ticket `ticket_number`, received at time
/// `now`, and gives it back in `comment`. Refused, in order: a ticket not on
/// the board (`NotFound`), the text's rules, then the limits: the board is
/// full of comments, the ticket holds its most, or the numbers are used up
/// (`CommentLimit`). The comment is rolled up to the ticket and to every
/// ticket above it.
pub fn add(
    store: *Store,
    ticket_number: u32,
    text: []const u8,
    now: *const time.Time,
    comment: *Comment,
) AddError!void {
    std.debug.assert(ticket_number >= 1);
    std.debug.assert(time.is_time(now));
    try store.writer.change(add_locked, .{ ticket_number, text, now, comment });
}

/// The part of `add` inside its transaction.
fn add_locked(
    writer: *Connection,
    ticket_number: u32,
    text: []const u8,
    now: *const time.Time,
    comment: *Comment,
) AddError!void {
    std.debug.assert(writer.database.in_transaction());
    // `NotFound` first, in order; the depth then says how many roll-up rows
    // the comment takes.
    const depth = try lookup.depth_of(writer, ticket_number) orelse return error.NotFound;
    const text_clean = try board.text.clean_comment(text);
    const comment_count = try writer.count(.totals_comments, &.{});
    const comment_number_last = try writer.count_or_null(.comment_number_last, &.{}) orelse 0;
    // Every comment on the board took a number, and none was given twice.
    if (comment_count > comment_number_last) return error.Corrupt;
    if (comment_count >= board.limits.comment_count_max) return error.CommentLimit;
    const ticket_comment_count = try writer.count(.ticket_comment_count, &.{
        .{ .integer = ticket_number },
    });
    if (ticket_comment_count > comment_count) return error.Corrupt;
    if (ticket_comment_count >= board.limits.ticket_comment_count_max) return error.CommentLimit;
    if (comment_number_last >= board.limits.generated_number_max) return error.CommentLimit;

    const insert = writer.statements.get(.comment_insert);
    defer insert.reset();
    try insert.bind_all(&.{
        .{ .integer = ticket_number },
        .{ .text = text_clean },
        .{ .text = now },
    });
    if (try insert.step() != .row) return error.Corrupt;
    try comment.read(insert);
    if (try insert.step() != .done) return error.Corrupt;
    // The row read back is the one written, at a number never given before.
    std.debug.assert(comment.number > comment_number_last);
    std.debug.assert(comment.ticket == ticket_number);
    std.debug.assert(std.mem.eql(u8, comment.text(), text_clean));
    std.debug.assert(std.mem.eql(u8, &comment.at, now));

    try add_rollup(writer, &.{
        .ticket_number = ticket_number,
        .ticket_depth = depth,
        .comment_number = comment.number,
    });
    try writer.run(.ticket_comment_count_add, &.{
        .{ .integer = ticket_number },
        .{ .integer = 1 },
    });
    try writer.run(.totals_comments_add, &.{.{ .integer = 1 }});
}

/// What `remove` can refuse, and its failures.
pub const RemoveError = error{NotFound} || Connection.Error;

/// Removes comment `comment_number` from the board, with its roll-up rows,
/// and takes it off the comment totals of its ticket and every ticket above
/// it. Refused for a comment not on the board (`NotFound`). Its number is
/// never given again.
pub fn remove(store: *Store, comment_number: u32) RemoveError!void {
    std.debug.assert(comment_number >= 1);
    try store.writer.change(remove_locked, .{comment_number});
}

/// The part of `remove` inside its transaction.
fn remove_locked(writer: *Connection, comment_number: u32) RemoveError!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(comment_number >= 1);
    // The comment leaves the totals up its trail, read from its roll-up rows
    // before the delete's cascade takes them.
    const trail_count = try remove_totals_take(writer, comment_number);
    // The delete is the lookup too: no row is `NotFound`, and a refusal after
    // it rolls the delete back with everything else. A comment not on the
    // board has no roll-up rows; one on it took 1 off one total for each
    // ticket on its trail, which is its ticket's depth.
    const ticket = try remove_comment_row(writer, comment_number) orelse {
        if (trail_count != 0) return error.Corrupt;
        return error.NotFound;
    };
    const depth = try lookup.depth_of(writer, ticket) orelse return error.Corrupt;
    if (trail_count != depth) return error.Corrupt;
    std.debug.assert(ticket >= 1);
    // The comment counted on its ticket and on the board, so neither count is
    // 0 in a sound file, and no ticket counts more than the board.
    const ticket_comment_count = try writer.count(.ticket_comment_count, &.{
        .{ .integer = ticket },
    });
    const comment_count = try writer.count(.totals_comments, &.{});
    if (ticket_comment_count == 0) return error.Corrupt;
    if (comment_count == 0) return error.Corrupt;
    if (ticket_comment_count > comment_count) return error.Corrupt;
    try writer.run(.ticket_comment_count_add, &.{ .{ .integer = ticket }, .{ .integer = -1 } });
    try writer.run(.totals_comments_add, &.{.{ .integer = -1 }});
}

/// Takes comment `comment_number` off the totals of the tickets it is rolled
/// up under, and gives how many it changed: at most one for each level. More
/// means a damaged file.
fn remove_totals_take(writer: *Connection, comment_number: u32) Connection.Error!u32 {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(comment_number >= 1);
    const statement = writer.statements.get(.ticket_comment_totals_take);
    defer statement.reset();
    try statement.bind_all(&.{.{ .integer = comment_number }});
    var trail_count: u32 = 0;
    // Each pass reads one changed ticket, or ends.
    for (0..board.limits.depth_max + 1) |_| {
        if (try statement.step() == .done) break;
        trail_count += 1;
    } else return error.Corrupt;
    std.debug.assert(trail_count <= board.limits.depth_max);
    return trail_count;
}

/// Deletes comment `comment_number`, its roll-up rows going by the cascade,
/// and gives the ticket it was on, or null when it is not on the board.
fn remove_comment_row(writer: *Connection, comment_number: u32) Connection.Error!?u32 {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(comment_number >= 1);
    const statement = writer.statements.get(.comment_delete);
    defer statement.reset();
    try statement.bind_all(&.{.{ .integer = comment_number }});
    if (try statement.step() == .done) return null;
    const ticket = try row.number(statement, 0);
    if (try statement.step() != .done) return error.Corrupt;
    return ticket;
}

/// A comment to roll up: the ticket it is on, that ticket's depth, and the
/// comment's number. Named, so the two numbers cannot be swapped.
const Rollup = struct { ticket_number: u32, ticket_depth: u8, comment_number: u32 };

/// Writes the roll-up rows of `rollup.comment_number`: one for its ticket and
/// one for each ticket above it, and counts the comment in each of those
/// tickets' comment totals. Each total changes with its roll-up row, in the
/// one transaction, so a ticket's total is its count of roll-up rows.
fn add_rollup(writer: *Connection, rollup: *const Rollup) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(rollup.ticket_number >= 1);
    std.debug.assert(rollup.comment_number >= 1);
    std.debug.assert(rollup.ticket_depth >= 1);
    std.debug.assert(rollup.ticket_depth <= board.limits.depth_max);
    var rank_buffer: [board.limits.rank_bytes_max]u8 = undefined;
    // The ticket was found above, in this transaction.
    const location = try lookup.location_of(writer, rollup.ticket_number, &rank_buffer) orelse {
        return error.Corrupt;
    };
    var ancestor_buffer: [lookup.ancestor_count_max]u32 = undefined;
    const ancestors = try lookup.ancestors_of(
        writer,
        location.parent,
        rollup.ticket_depth,
        &ancestor_buffer,
    );
    std.debug.assert(ancestors.len == rollup.ticket_depth - 1);
    // The one-item slice of the comment's own ticket fits the bound of
    // `add_rollup_rows`.
    comptime std.debug.assert(lookup.ancestor_count_max >= 1);
    try add_rollup_rows(writer, rollup.comment_number, &.{rollup.ticket_number});
    try add_rollup_rows(writer, rollup.comment_number, ancestors);
}

/// Writes the roll-up row of comment `comment_number` on each of
/// `ticket_numbers`, and counts the comment in each of their comment totals.
fn add_rollup_rows(
    writer: *Connection,
    comment_number: u32,
    ticket_numbers: []const u32,
) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(comment_number >= 1);
    std.debug.assert(ticket_numbers.len <= lookup.ancestor_count_max);
    for (ticket_numbers) |ticket_number| {
        std.debug.assert(ticket_number >= 1);
        try writer.run(.comment_rollup_insert, &.{
            .{ .integer = ticket_number },
            .{ .integer = comment_number },
        });
        const added = try writer.count_or_null(.ticket_comment_total_add, &.{
            .{ .integer = ticket_number },
            .{ .integer = 1 },
        });
        if (added != ticket_number) return error.Corrupt;
    }
}

/// A ticket on a level, for a test: its number, and its parent (null at the
/// top). Named, so the two numbers cannot be swapped.
const TestCard = struct { parent: ?u32, number: u32 };

/// The comment total shown on ticket `number`'s card in its level, for a test.
fn test_card_comment_total(store: *Store, wanted: TestCard) !u32 {
    var level: levels.Level = undefined;
    try levels.get_level(&store.readers[0], wanted.parent, &level);
    for (level.columns.getPtr(.backlog).page.slice()) |*card| {
        if (card.number == wanted.number) return card.comment_total;
    }
    return error.TestUnexpectedResult;
}

/// Checks each ticket's comment total, read from the writer, against
/// `expected`, by ticket number from 1, for a test: no store read gives every
/// ticket's total. Each ticket's number is its place plus 1, so it suits a
/// board whose tickets are numbered 1 up, with no gap.
fn test_expect_comment_totals(store: *Store, expected: []const u32) !void {
    var rows = try store.writer.database.prepare(
        "SELECT number, comment_total FROM ticket ORDER BY number",
    );
    defer rows.finalize();

    for (expected, 1..) |total, number| {
        try std.testing.expectEqual(.row, try rows.step());
        try std.testing.expectEqual(@as(i64, @intCast(number)), rows.column_integer(0));
        try std.testing.expectEqual(@as(i64, total), rows.column_integer(1));
    }
    try std.testing.expectEqual(.done, try rows.step());
}

// A comment counts in the total of its ticket and of every ticket above it:
// on a chain 32 deep, one at the top counts on ticket 1 only, and one on the
// deepest counts on all 32.
test "a comment added counts in the totals of its ticket and every ticket above it" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    const depth = board.limits.depth_max;
    try testing.chain_make(&store, depth);
    var comment: Comment = undefined;
    try add(&store, 1, "At the top", &testing.now, &comment);
    try add(&store, depth, "At the bottom", &testing.now, &comment);

    var expected: [depth]u32 = @splat(1);
    expected[0] = 2;
    try test_expect_comment_totals(&store, &expected);
    try testing.expect_counts(&store);
}

// A comment removed leaves the totals of its ticket and every ticket above
// it: on a chain 32 deep with a comment at the top and one on the deepest,
// removing the deepest leaves 1 on ticket 1 and 0 below it; removing the top
// one then leaves 0 everywhere.
test "a comment removed leaves the totals of its ticket and every ticket above it" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    const depth = board.limits.depth_max;
    try testing.chain_make(&store, depth);
    var comment: Comment = undefined;
    try add(&store, 1, "At the top", &testing.now, &comment);
    const top_number = comment.number;
    try add(&store, depth, "At the bottom", &testing.now, &comment);

    try remove(&store, comment.number);
    var expected: [depth]u32 = @splat(0);
    expected[0] = 1;
    try test_expect_comment_totals(&store, &expected);
    // A comment not on the board changes no total.
    try std.testing.expectError(error.NotFound, remove(&store, comment.number));
    try test_expect_comment_totals(&store, &expected);
    try remove(&store, top_number);
    expected[0] = 0;
    try test_expect_comment_totals(&store, &expected);
    try testing.expect_counts(&store);
}

// A ticket removed with its comments takes them off the total of every ticket
// above it: on a chain 32 deep, the deepest has two comments and the top one
// has one; removing the deepest leaves 1 on ticket 1 and 0 below. A top-level
// ticket with a comment removed leaves the chain's totals as they were.
test "a ticket removed with its comments takes them off the totals above it" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    const depth = board.limits.depth_max;
    try testing.chain_make(&store, depth);
    var comment: Comment = undefined;
    try add(&store, 1, "At the top", &testing.now, &comment);
    try add(&store, depth, "At the bottom", &testing.now, &comment);
    try add(&store, depth, "At the bottom again", &testing.now, &comment);
    var made: Ticket = undefined;
    const other: tickets.New = .{ .parent = null, .name = "Other", .dates = null };
    try tickets.create(&store, &other, &testing.now, &made);
    try add(&store, made.number, "Elsewhere", &testing.now, &comment);

    var expected: [depth + 1]u32 = @splat(2);
    expected[0] = 3;
    expected[depth] = 1;
    try test_expect_comment_totals(&store, &expected);
    // A refused remove changes no total.
    try std.testing.expectError(error.HasSubTickets, tickets.remove(&store, 1));
    try test_expect_comment_totals(&store, &expected);
    // The other ticket is the highest number, so the chain stays 1 up.
    try tickets.remove(&store, made.number);
    try test_expect_comment_totals(&store, expected[0..depth]);
    try tickets.remove(&store, depth);
    var left: [depth - 1]u32 = @splat(0);
    left[0] = 1;
    try test_expect_comment_totals(&store, &left);
    try testing.expect_counts(&store);
}

// Damaged rows set by SQL, one at a time: a ticket above with less than the
// removed ticket's comments, the removed ticket's own total not its own
// comments, and its depth not its chain's. Each remove is `Corrupt` and
// removes nothing: a second try is `Corrupt` again, and the totals are back.
test "a ticket remove under damaged comment totals is Corrupt and removes nothing" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 3);
    var comment: Comment = undefined;
    try add(&store, 3, "First", &testing.now, &comment);
    try add(&store, 3, "Second", &testing.now, &comment);
    const damaged = [_][:0]const u8{
        "UPDATE ticket SET comment_total = 1 WHERE number = 1",
        "UPDATE ticket SET comment_total = 3 WHERE number = 3",
        // A depth that does not match the chain above it.
        "UPDATE ticket SET depth = 2 WHERE number = 3",
        "UPDATE ticket SET depth = 4 WHERE number = 3",
    };
    for (damaged) |sql| {
        try store.writer.database.exec(sql);
        try std.testing.expectError(error.Corrupt, tickets.remove(&store, 3));
        try std.testing.expectError(error.Corrupt, tickets.remove(&store, 3));
        try store.writer.database.exec("UPDATE ticket SET comment_total = 2;" ++
            " UPDATE ticket SET depth = 3 WHERE number = 3");
        try test_expect_comment_totals(&store, &.{ 2, 2, 2 });
    }
    try tickets.remove(&store, 3);
    try test_expect_comment_totals(&store, &.{ 0, 0 });
    try testing.expect_counts(&store);
}

// Adds a comment to a top-level ticket and one to a ticket at depth 3: each
// comes back trimmed, numbered in order, on its ticket, at the time given,
// and the card of its ticket and of each ticket above it counts it. The
// comment on 3 removed, and then a new one removed with 3 itself, each card
// counts only what is left on and below it.
test "a comment at the top and at depth 3 counts on each card above it, until removed" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 3);

    var comment: Comment = undefined;
    try add(&store, 1, "  Looks good\nShip it \n", &testing.now, &comment);
    try std.testing.expectEqual(1, comment.number);
    try std.testing.expectEqual(1, comment.ticket);
    try std.testing.expectEqualStrings("Looks good\nShip it", comment.text());
    try std.testing.expectEqualStrings(&testing.now, &comment.at);
    try add(&store, 3, "Deep", &testing.now, &comment);
    try std.testing.expectEqual(2, comment.number);
    try std.testing.expectEqual(3, comment.ticket);

    const level_top: ?u32 = null;
    const top_card: TestCard = .{ .parent = level_top, .number = 1 };
    try std.testing.expectEqual(2, try test_card_comment_total(&store, top_card));
    const middle_card: TestCard = .{ .parent = 1, .number = 2 };
    try std.testing.expectEqual(1, try test_card_comment_total(&store, middle_card));
    const deep_card: TestCard = .{ .parent = 2, .number = 3 };
    try std.testing.expectEqual(1, try test_card_comment_total(&store, deep_card));
    try testing.expect_counts(&store);

    try remove(&store, 2);
    try std.testing.expectEqual(1, try test_card_comment_total(&store, top_card));
    try std.testing.expectEqual(0, try test_card_comment_total(&store, middle_card));
    try add(&store, 3, "Deep again", &testing.now, &comment);
    try std.testing.expectEqual(2, try test_card_comment_total(&store, top_card));
    try std.testing.expectEqual(1, try test_card_comment_total(&store, middle_card));
    try tickets.remove(&store, 3);
    try std.testing.expectEqual(1, try test_card_comment_total(&store, top_card));
    try std.testing.expectEqual(0, try test_card_comment_total(&store, middle_card));
    try testing.expect_counts(&store);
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
    const Case = struct {
        ticket_number: u32,
        text: []const u8,
        broken: []const board.refusal.Refusal,
    };
    const cases = [_]Case{
        .{ .ticket_number = 2, .text = "Looks good", .broken = &.{error.NotFound} },
        .{ .ticket_number = 1, .text = " \n ", .broken = &.{error.Blank} },
        .{ .ticket_number = 1, .text = too_long, .broken = &.{error.TooLong} },
        .{ .ticket_number = 2, .text = "", .broken = &.{ error.Blank, error.NotFound } },
        .{ .ticket_number = 2, .text = too_long, .broken = &.{ error.TooLong, error.NotFound } },
    };
    var comment: Comment = undefined;
    for (&cases) |*case| {
        const refusal = testing.first_in_order(case.broken);
        const added = add(&store, case.ticket_number, case.text, &testing.now, &comment);
        try std.testing.expectError(refusal, added);
    }
    // Nothing refused was added, and no number was used.
    const level_top: ?u32 = null;
    try add(&store, 1, "Looks good", &testing.now, &comment);
    try std.testing.expectEqual(1, comment.number);
    const top_card: TestCard = .{ .parent = level_top, .number = 1 };
    try std.testing.expectEqual(1, try test_card_comment_total(&store, top_card));
    try testing.expect_counts(&store);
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

/// Checks that a comment on ticket `ticket_number` breaking one of the limits
/// and a text rule too is refused for the text, which comes first in the order.
fn test_expect_text_first(store: *Store, ticket_number: u32) !void {
    var comment: Comment = undefined;
    const too_long = comptime testing.repeated("x", board.limits.comment_chars_max + 1);
    const long_first = testing.first_in_order(&.{ error.CommentLimit, error.TooLong });
    const long_added = add(store, ticket_number, too_long, &testing.now, &comment);
    try std.testing.expectError(long_first, long_added);
    const blank_first = testing.first_in_order(&.{ error.CommentLimit, error.Blank });
    const blank_added = add(store, ticket_number, " ", &testing.now, &comment);
    try std.testing.expectError(blank_first, blank_added);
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
    try testing.expect_counts(&store);
}

// Adds two comments and removes the first: its ticket's count goes down, a
// second remove of it is `NotFound`, and the next comment's number is one
// never given before.
test "a comment is removed, once, and its number is never given again" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &new, &testing.now, &made);
    var comment: Comment = undefined;
    try add(&store, 1, "First", &testing.now, &comment);
    try add(&store, 1, "Second", &testing.now, &comment);

    try remove(&store, 1);
    const level_top: ?u32 = null;
    const card: TestCard = .{ .parent = level_top, .number = 1 };
    try std.testing.expectEqual(1, try test_card_comment_total(&store, card));
    try std.testing.expectError(error.NotFound, remove(&store, 1));
    try std.testing.expectError(error.NotFound, remove(&store, 9));
    try add(&store, 1, "Third", &testing.now, &comment);
    try std.testing.expectEqual(3, comment.number);
    try remove(&store, 2);
    try remove(&store, 3);
    try std.testing.expectEqual(0, try test_card_comment_total(&store, card));
    try testing.expect_counts(&store);
}

// Damaged counts set by SQL under a comment, one at a time: its ticket
// counting none, the board counting none, and the ticket counting more than
// the board. Each remove is `Corrupt`, and a second try is `Corrupt` too, not
// `NotFound`: the refused remove deleted nothing.
test "a remove of a comment under damaged counts is Corrupt and deletes nothing" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &new, &testing.now, &made);
    var comment: Comment = undefined;
    try add(&store, 1, "First", &testing.now, &comment);
    const damaged = [_][:0]const u8{
        "UPDATE ticket SET comment_count = 0",
        "UPDATE totals SET comments = 0",
        "UPDATE ticket SET comment_count = 2",
        // The ticket's total is already 0: the take changes no ticket.
        "UPDATE ticket SET comment_total = 0",
    };
    for (damaged) |sql| {
        try store.writer.database.exec(sql);
        try std.testing.expectError(error.Corrupt, remove(&store, 1));
        try std.testing.expectError(error.Corrupt, remove(&store, 1));
        try store.writer.database.exec("UPDATE ticket SET comment_count = 1, comment_total = 1;" ++
            " UPDATE totals SET comments = 1");
    }
    try remove(&store, 1);
    try testing.expect_counts(&store);
}

// A sub-ticket with two comments is removed: its comments are gone (removing
// one is `NotFound`), and the board counts them no more. The board total is
// set by SQL to its limit; the remove takes the two off it, so exactly two
// more comments fit.
test "a ticket removed with its comments takes them from the board's count" {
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
    try add(&store, 2, "First", &testing.now, &comment);
    try add(&store, 2, "Second", &testing.now, &comment);
    try add(&store, 1, "On the parent", &testing.now, &comment);
    const full = board.limits.comment_count_max;
    const counts_sql = comptime TestCounts.sql(.{
        .comment_count = full,
        .comment_number_last = full,
        .ticket_comment_count = 1,
    });
    try store.writer.database.exec(counts_sql);

    try tickets.remove(&store, 2);
    try std.testing.expectError(error.NotFound, remove(&store, 1));
    try std.testing.expectError(error.NotFound, remove(&store, 2));
    const level_top: ?u32 = null;
    const parent_card: TestCard = .{ .parent = level_top, .number = 1 };
    try std.testing.expectEqual(1, try test_card_comment_total(&store, parent_card));
    // Two places again, and no more.
    try add(&store, 1, "Room", &testing.now, &comment);
    try add(&store, 1, "Room", &testing.now, &comment);
    try std.testing.expectError(error.CommentLimit, add(&store, 1, "Full", &testing.now, &comment));
}

// The board's count set by SQL below a ticket's own two comments: removing
// the ticket is `Corrupt` rather than store a negative count, and deletes
// nothing: the ticket and its comments are still there after.
test "a ticket remove under a board count below its own comments is Corrupt" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &new, &testing.now, &made);
    var comment: Comment = undefined;
    try add(&store, 1, "First", &testing.now, &comment);
    try add(&store, 1, "Second", &testing.now, &comment);
    try store.writer.database.exec("UPDATE totals SET comments = 1");
    try std.testing.expectError(error.Corrupt, tickets.remove(&store, 1));
    const level_top: ?u32 = null;
    const card: TestCard = .{ .parent = level_top, .number = 1 };
    try std.testing.expectEqual(2, try test_card_comment_total(&store, card));
}

// Damaged counts set by SQL, one at a time: the board counting more comments
// than numbers were ever given, and a ticket counting more than the board.
// Each add is `Corrupt`; with the counts put back, the next add takes the next
// unused number, so the refused adds wrote nothing.
test "an add under damaged counts is Corrupt and writes nothing" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &new, &testing.now, &made);
    var comment: Comment = undefined;
    try add(&store, 1, "First", &testing.now, &comment);
    const damaged = [_][:0]const u8{
        "UPDATE sqlite_sequence SET seq = 0 WHERE name = 'comment'",
        "UPDATE ticket SET comment_count = 2",
    };
    for (damaged) |sql| {
        try store.writer.database.exec(sql);
        const refused = add(&store, 1, "Second", &testing.now, &comment);
        try std.testing.expectError(error.Corrupt, refused);
        try store.writer.database.exec(
            "UPDATE sqlite_sequence SET seq = 1 WHERE name = 'comment'; " ++
                "UPDATE ticket SET comment_count = 1",
        );
    }
    try add(&store, 1, "Second", &testing.now, &comment);
    try std.testing.expectEqual(2, comment.number);
    try testing.expect_counts(&store);
}

// The longest comment, 2,000 characters of four bytes, goes through `add`
// and comes back whole; one character more is too long.
test "a comment of 2,000 characters is added whole, and 2,001 is too long" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &new, &testing.now, &made);
    const longest = comptime testing.repeated("😀", board.limits.comment_chars_max);
    var comment: Comment = undefined;
    try add(&store, 1, longest, &testing.now, &comment);
    try std.testing.expectEqualStrings(longest, comment.text());
    const too_long = longest ++ "x";
    try std.testing.expectError(error.TooLong, add(&store, 1, too_long, &testing.now, &comment));
    try testing.expect_counts(&store);
}
