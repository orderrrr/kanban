//! The board the bench builds, as a pure function of each ticket's number:
//! the same count of tickets on every level, each level's tickets in blocks
//! of `children_per_parent` under the first parents of the level above, and
//! the same count of comments on every ticket. Ticket `n` is the `(n - 1)`th
//! in number order, so a seed writes them in that order.

const std = @import("std");
const board = @import("board");

ticket_count: u32,
/// The levels the tickets fill, the top one first.
level_count: u8,
/// The children of each parent that has any; the last parent with children on
/// a level may have fewer.
children_per_parent: u32,
comments_per_ticket: u32,

/// Where a ticket goes: its parent (null at the top), its depth (1 at the
/// top), its stage, and its index in its column, 0 first.
pub const Place = struct {
    parent: ?u32,
    depth: u8,
    stage: board.Stage,
    column_index: u32,
};

/// The columns a parent's children fill in turn.
const stage_count: u32 = std.enums.values(board.Stage).len;

const Shape = @This();

/// The full-size board of design section 4: 31,240 tickets on each of the 32
/// levels (999,680) and 10 comments on each (9,996,800). The 320 tickets and
/// 3,200 comments under the board's limits leave room for the load mix's
/// creates and comment adds. 50 children for each parent fill a level's four
/// columns as a real board does, so a level read below the top loads cards in
/// each.
pub const full: Shape = .{
    .ticket_count = 999_680,
    .level_count = 32,
    .children_per_parent = 50,
    .comments_per_ticket = 10,
};

comptime {
    full.assert_valid();
    std.debug.assert(stage_count == 4);
    // The full board is every level, under the counts' limits: the load
    // mix's room is asserted where the mix is.
    std.debug.assert(full.level_count == board.limits.depth_max);
    std.debug.assert(full.ticket_count < board.limits.ticket_count_max);
    std.debug.assert(full.comment_count() < board.limits.comment_count_max);
}

/// The tickets on each level.
pub fn level_ticket_count(shape: *const Shape) u32 {
    shape.assert_valid();
    const count = @divExact(shape.ticket_count, shape.level_count);
    std.debug.assert(count >= 1);
    std.debug.assert(count * shape.level_count == shape.ticket_count);
    return count;
}

/// Where ticket `number` goes. At the top, its position on its level is its
/// index among its siblings; below, its sibling index is its position within
/// its parent's block. Its siblings fill the four columns in turn.
pub fn place(shape: *const Shape, number: u32) Place {
    shape.assert_valid();
    std.debug.assert(number >= 1);
    std.debug.assert(number <= shape.ticket_count);
    const ticket_count_per_level = shape.level_ticket_count();
    const level_index = @divFloor(number - 1, ticket_count_per_level);
    const level_position = (number - 1) % ticket_count_per_level;
    var parent: ?u32 = null;
    var sibling_index = level_position;
    if (level_index >= 1) {
        const parent_position = @divFloor(level_position, shape.children_per_parent);
        // A block's parent is on the level above, as the position is under
        // the level's count.
        std.debug.assert(parent_position < ticket_count_per_level);
        parent = (level_index - 1) * ticket_count_per_level + 1 + parent_position;
        sibling_index = level_position % shape.children_per_parent;
    }
    const result: Place = .{
        .parent = parent,
        .depth = @intCast(level_index + 1),
        .stage = std.enums.values(board.Stage)[sibling_index % stage_count],
        .column_index = @divFloor(sibling_index, stage_count),
    };
    std.debug.assert(result.depth <= shape.level_count);
    if (result.parent) |parent_number| {
        std.debug.assert(result.depth >= 2);
        // On the level above: after its first ticket's number, at most its
        // last one's.
        std.debug.assert(parent_number > (level_index - 1) * ticket_count_per_level);
        std.debug.assert(parent_number <= level_index * ticket_count_per_level);
    } else {
        std.debug.assert(result.depth == 1);
    }
    // The most tickets one column of a level holds: its tickets shared over
    // the stages, rounded up.
    const column_ticket_count_max =
        std.math.divCeil(u32, ticket_count_per_level, stage_count) catch {
            unreachable; // The divisor is not 0.
        };
    std.debug.assert(result.column_index < column_ticket_count_max);
    return result;
}

/// The tickets of a level, the deepest excepted, that have sub-tickets: its
/// first ones, a block of `children_per_parent` each and one with the rest.
pub fn level_parent_count(shape: *const Shape) u32 {
    shape.assert_valid();
    const ticket_count_per_level = shape.level_ticket_count();
    const count = std.math.divCeil(u32, ticket_count_per_level, shape.children_per_parent) catch {
        unreachable; // `assert_valid` holds `children_per_parent >= 1`.
    };
    std.debug.assert(count >= 1);
    // The fewest parents whose blocks hold the level.
    std.debug.assert((count - 1) * shape.children_per_parent < ticket_count_per_level);
    std.debug.assert(count * shape.children_per_parent >= ticket_count_per_level);
    return count;
}

/// The tickets one level above the deepest that have no sub-tickets: the
/// level's tickets after its parents. A ticket created under one is within
/// the depth limit, and in a column no shape ticket is in.
pub fn childless_parent_count(shape: *const Shape) u32 {
    std.debug.assert(shape.level_count >= 2);
    const count = shape.level_ticket_count() - shape.level_parent_count();
    std.debug.assert(count >= 1);
    return count;
}

/// The childless ticket one level above the deepest at `index` among them,
/// 0 first: the first comes right after the level's parents.
pub fn childless_parent(shape: *const Shape, index: u32) u32 {
    std.debug.assert(index < shape.childless_parent_count());
    const ticket_count_per_level = shape.level_ticket_count();
    const position = shape.level_parent_count() + index;
    const parent = (shape.level_count - 2) * ticket_count_per_level + 1 + position;
    std.debug.assert(shape.place(parent).depth == shape.level_count - 1);
    std.debug.assert(shape.child_count(parent) == 0);
    return parent;
}

/// The sub-tickets of ticket `parent`, or the top level's tickets when it is
/// null. Below the top, the first parents of a level each have a block of
/// `children_per_parent`, the next one the rest, and the others none; the
/// deepest level's tickets have none.
pub fn child_count(shape: *const Shape, parent: ?u32) u32 {
    const ticket_count_per_level = shape.level_ticket_count();
    const number = parent orelse return ticket_count_per_level;
    const parent_place = shape.place(number);
    if (parent_place.depth == shape.level_count) return 0;
    const position = (number - 1) % ticket_count_per_level;
    std.debug.assert(position < ticket_count_per_level);
    const block_count = @divFloor(ticket_count_per_level, shape.children_per_parent);
    if (position < block_count) return shape.children_per_parent;
    if (position > block_count) return 0;
    // The parent after the full blocks has the rest, which may be none.
    const rest = ticket_count_per_level % shape.children_per_parent;
    std.debug.assert(rest < shape.children_per_parent);
    return rest;
}

/// The tickets in the `stage` column under `parent` (null for the top): the
/// siblings fill the four columns in turn, so a column holds every fourth.
pub fn column_ticket_count(shape: *const Shape, parent: ?u32, stage: board.Stage) u32 {
    const sibling_count = shape.child_count(parent);
    const stage_index: u32 = stage.number();
    std.debug.assert(stage_index < stage_count);
    if (sibling_count <= stage_index) return 0;
    const size = std.math.divCeil(u32, sibling_count - stage_index, stage_count) catch {
        unreachable; // `stage_count` is 4, asserted at comptime.
    };
    std.debug.assert(size >= 1);
    std.debug.assert(size <= sibling_count);
    return size;
}

/// Every comment on the board.
pub fn comment_count(shape: *const Shape) u32 {
    shape.assert_valid();
    const count = shape.ticket_count * shape.comments_per_ticket;
    std.debug.assert(count >= shape.ticket_count);
    return count;
}

/// The roll-up rows of the board: each comment has one on its ticket and
/// one on each ticket above it, so a comment at depth d has d. Each level
/// holds the same count of tickets, at depths 1 to `level_count`.
pub fn rollup_row_count(shape: *const Shape) u64 {
    shape.assert_valid();
    const level_count: u64 = shape.level_count;
    // n(n + 1) is always even.
    const depth_sum = @divExact(level_count * (level_count + 1), 2);
    const count = @as(u64, shape.comments_per_ticket) * shape.level_ticket_count() * depth_sum;
    std.debug.assert(count >= shape.comment_count());
    return count;
}

/// The ticket comment `number` is on: the first `comments_per_ticket`
/// comments are on ticket 1, and so on.
pub fn comment_ticket(shape: *const Shape, number: u32) u32 {
    std.debug.assert(number >= 1);
    std.debug.assert(number <= shape.comment_count());
    const ticket = @divFloor(number - 1, shape.comments_per_ticket) + 1;
    std.debug.assert(ticket >= 1);
    std.debug.assert(ticket <= shape.ticket_count);
    return ticket;
}

/// A shape the store can hold: whole levels, at least one ticket each, within
/// the depth limit, and the counts within the board's limits.
fn assert_valid(shape: *const Shape) void {
    std.debug.assert(shape.level_count >= 1);
    std.debug.assert(shape.level_count <= board.limits.depth_max);
    std.debug.assert(shape.ticket_count >= shape.level_count);
    std.debug.assert(shape.ticket_count % shape.level_count == 0);
    std.debug.assert(shape.ticket_count <= board.limits.ticket_count_max);
    std.debug.assert(shape.children_per_parent >= 1);
    std.debug.assert(shape.comments_per_ticket >= 1);
    std.debug.assert(shape.comments_per_ticket <= board.limits.ticket_comment_count_max);
    std.debug.assert(
        shape.ticket_count <= @divFloor(board.limits.comment_count_max, shape.comments_per_ticket),
    );
}

/// Checks every ticket of `shape`: each parent is on the level above, and
/// each (parent, stage) column's indexes run from 0 up with no gap, as a
/// seed's keys need.
fn test_expect_places(shape: *const Shape) !void {
    const Column = struct { parent: ?u32, stage: board.Stage };
    var next_index: std.AutoHashMap(Column, u32) = .init(std.testing.allocator);
    defer next_index.deinit();
    for (1..shape.ticket_count + 1) |number| {
        const ticket_place = shape.place(@intCast(number));
        if (ticket_place.parent) |parent| {
            try std.testing.expectEqual(ticket_place.depth - 1, shape.place(parent).depth);
        }
        const column: Column = .{
            .parent = ticket_place.parent,
            .stage = ticket_place.stage,
        };
        const entry = try next_index.getOrPutValue(column, 0);
        try std.testing.expectEqual(entry.value_ptr.*, ticket_place.column_index);
        entry.value_ptr.* += 1;
    }
    // Each column counted holds the tickets its size says.
    var columns = next_index.iterator();
    while (columns.next()) |entry| {
        try std.testing.expectEqual(
            entry.value_ptr.*,
            shape.column_ticket_count(entry.key_ptr.parent, entry.key_ptr.stage),
        );
    }
}

// 12 tickets over 3 levels, 2 children for each parent and 2 comments on each
// ticket, worked by hand: level 1 is TL-1 to TL-4, one in each column; level
// 2 is TL-5 to TL-8, two under TL-1 and two under TL-2; level 3 likewise
// under TL-5 and TL-6.
test "a small board's places, worked by hand" {
    const shape: Shape = .{
        .ticket_count = 12,
        .level_count = 3,
        .children_per_parent = 2,
        .comments_per_ticket = 2,
    };
    try std.testing.expectEqual(4, shape.level_ticket_count());
    const expected = [_]Place{
        .{ .parent = null, .depth = 1, .stage = .backlog, .column_index = 0 },
        .{ .parent = null, .depth = 1, .stage = .todo, .column_index = 0 },
        .{ .parent = null, .depth = 1, .stage = .in_progress, .column_index = 0 },
        .{ .parent = null, .depth = 1, .stage = .done, .column_index = 0 },
        .{ .parent = 1, .depth = 2, .stage = .backlog, .column_index = 0 },
        .{ .parent = 1, .depth = 2, .stage = .todo, .column_index = 0 },
        .{ .parent = 2, .depth = 2, .stage = .backlog, .column_index = 0 },
        .{ .parent = 2, .depth = 2, .stage = .todo, .column_index = 0 },
        .{ .parent = 5, .depth = 3, .stage = .backlog, .column_index = 0 },
        .{ .parent = 5, .depth = 3, .stage = .todo, .column_index = 0 },
        .{ .parent = 6, .depth = 3, .stage = .backlog, .column_index = 0 },
        .{ .parent = 6, .depth = 3, .stage = .todo, .column_index = 0 },
    };
    for (expected, 1..) |place_expected, number| {
        try std.testing.expectEqual(place_expected, shape.place(@intCast(number)));
    }
    try std.testing.expectEqual(24, shape.comment_count());
    try std.testing.expectEqual(1, shape.comment_ticket(1));
    try std.testing.expectEqual(1, shape.comment_ticket(2));
    try std.testing.expectEqual(2, shape.comment_ticket(3));
    try std.testing.expectEqual(12, shape.comment_ticket(24));
}

// At the top, the fifth ticket is the second in the backlog column, as the
// four columns fill in turn.
test "a column fills one ticket in four" {
    const shape: Shape = .{
        .ticket_count = 16,
        .level_count = 2,
        .children_per_parent = 8,
        .comments_per_ticket = 1,
    };
    try std.testing.expectEqual(1, shape.place(5).column_index);
    try std.testing.expectEqual(.backlog, shape.place(5).stage);
    try std.testing.expectEqual(1, shape.place(8).column_index);
    try std.testing.expectEqual(.done, shape.place(8).stage);
    // TL-16 is the eighth child of TL-1: the second in its done column.
    try std.testing.expectEqual(1, shape.place(16).parent);
    try std.testing.expectEqual(1, shape.place(16).column_index);
}

// 60 tickets over 3 levels with 7 children for each parent: 7 does not divide
// a level's 20, so the last parent with children has 6. Every ticket is
// checked, and so is the full board's every ticket.
test "every ticket's parent is one level up and its column has no gap" {
    const uneven: Shape = .{
        .ticket_count = 60,
        .level_count = 3,
        .children_per_parent = 7,
        .comments_per_ticket = 1,
    };
    try test_expect_places(&uneven);
    try std.testing.expectEqual(23, uneven.place(60).parent);
    try test_expect_places(&full);
}

// The full board: 31,240 tickets a level; the last ticket is at depth 32,
// under TL-937,825 (the 625th parent of level 31, as 31,239 / 50 is 624),
// which has the last 40 (31,240 is 624 blocks of 50 and 40); 9,996,800
// comments, the last on the last ticket; and the two sides of a block's edge
// on level 2.
test "the full board's numbers, worked by hand" {
    const shape = Shape.full;
    try std.testing.expectEqual(31_240, shape.level_ticket_count());
    const last = shape.place(999_680);
    try std.testing.expectEqual(32, last.depth);
    try std.testing.expectEqual(937_825, last.parent);
    try std.testing.expectEqual(31, shape.place(937_825).depth);
    try std.testing.expectEqual(40, shape.child_count(937_825));
    try std.testing.expectEqual(0, shape.child_count(937_826));
    try std.testing.expectEqual(625, shape.level_parent_count());
    try std.testing.expectEqual(9_996_800, shape.comment_count());
    // 10 comments on each of 31,240 tickets a level, at depths 1 to 32 (528
    // in all).
    try std.testing.expectEqual(164_947_200, shape.rollup_row_count());
    try std.testing.expectEqual(999_680, shape.comment_ticket(9_996_800));
    try std.testing.expectEqual(null, shape.place(31_240).parent);
    const block_end = shape.place(31_290);
    try std.testing.expectEqual(1, block_end.parent);
    try std.testing.expectEqual(.todo, block_end.stage);
    try std.testing.expectEqual(12, block_end.column_index);
    const block_start = shape.place(31_291);
    try std.testing.expectEqual(2, block_start.parent);
    try std.testing.expectEqual(.backlog, block_start.stage);
    try std.testing.expectEqual(0, block_start.column_index);
}

// The small board above: TL-1 and TL-2 each have 2 sub-tickets, TL-3 and
// TL-4 none (level 2 has 4 tickets, two blocks of 2), and the deepest level
// none. Each of the top level's columns holds 1 ticket; TL-1's Backlog and
// Todo hold 1 each, and its other two none. TL-7 and TL-8, the childless
// tickets of level 2, are where creates go.
test "a small board's sub-ticket counts and column sizes, worked by hand" {
    const shape: Shape = .{
        .ticket_count = 12,
        .level_count = 3,
        .children_per_parent = 2,
        .comments_per_ticket = 2,
    };
    try std.testing.expectEqual(4, shape.child_count(null));
    const counts = [_]u32{ 2, 2, 0, 0, 2, 2, 0, 0, 0, 0, 0, 0 };
    for (counts, 1..) |count, number| {
        try std.testing.expectEqual(count, shape.child_count(@intCast(number)));
    }
    for (std.enums.values(board.Stage)) |stage| {
        try std.testing.expectEqual(1, shape.column_ticket_count(null, stage));
    }
    try std.testing.expectEqual(1, shape.column_ticket_count(1, .backlog));
    try std.testing.expectEqual(1, shape.column_ticket_count(1, .todo));
    try std.testing.expectEqual(0, shape.column_ticket_count(1, .in_progress));
    try std.testing.expectEqual(0, shape.column_ticket_count(1, .done));
    try std.testing.expectEqual(2, shape.childless_parent_count());
    try std.testing.expectEqual(7, shape.childless_parent(0));
    try std.testing.expectEqual(8, shape.childless_parent(1));
}

// 7 children for each parent on levels of 20: TL-1 and TL-2 have 7, TL-3 the
// last 6, TL-4 none. 7 fill the columns 2, 2, 2 and 1; 6 fill 2, 2, 1 and 1.
// On the full board, a top column holds 7,810 (31,240 over 4) and
// TL-1's 50 fill 13, 13, 12 and 12.
test "an uneven block and the full board's column sizes, worked by hand" {
    const uneven: Shape = .{
        .ticket_count = 60,
        .level_count = 3,
        .children_per_parent = 7,
        .comments_per_ticket = 1,
    };
    try std.testing.expectEqual(7, uneven.child_count(2));
    try std.testing.expectEqual(6, uneven.child_count(3));
    try std.testing.expectEqual(0, uneven.child_count(4));
    try std.testing.expectEqual(3, uneven.level_parent_count());
    const seven = [_]u32{ 2, 2, 2, 1 };
    const six = [_]u32{ 2, 2, 1, 1 };
    for (std.enums.values(board.Stage), seven, six) |stage, size_seven, size_six| {
        try std.testing.expectEqual(size_seven, uneven.column_ticket_count(1, stage));
        try std.testing.expectEqual(size_six, uneven.column_ticket_count(3, stage));
    }
    try std.testing.expectEqual(7_810, full.column_ticket_count(null, .backlog));
    try std.testing.expectEqual(7_810, full.column_ticket_count(null, .done));
    try std.testing.expectEqual(50, full.child_count(1));
    try std.testing.expectEqual(13, full.column_ticket_count(1, .todo));
    try std.testing.expectEqual(12, full.column_ticket_count(1, .done));
    try std.testing.expectEqual(0, full.child_count(999_680));
}
