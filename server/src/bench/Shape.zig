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

/// The full-size board of design section 4: 1,000,000 tickets over 32 levels
/// (31,250 a level) and 10 comments on each, 10,000,000 in all. 50 children
/// for each parent fill a level's four columns as a real board does, so a
/// level read below the top loads cards in each.
pub const full: Shape = .{
    .ticket_count = 1_000_000,
    .level_count = 32,
    .children_per_parent = 50,
    .comments_per_ticket = 10,
};

comptime {
    full.assert_valid();
    std.debug.assert(stage_count == 4);
    // The full board is the board's own limits.
    std.debug.assert(full.ticket_count == board.limits.ticket_count_max);
    std.debug.assert(full.level_count == board.limits.depth_max);
    std.debug.assert(full.comment_count() == board.limits.comment_count_max);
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
    const level_tickets = shape.level_ticket_count();
    const level_index = @divFloor(number - 1, level_tickets);
    const level_position = (number - 1) % level_tickets;
    var parent: ?u32 = null;
    var sibling_index = level_position;
    if (level_index >= 1) {
        const parent_position = @divFloor(level_position, shape.children_per_parent);
        // A block's parent is on the level above, as the position is under
        // the level's count.
        std.debug.assert(parent_position < level_tickets);
        parent = (level_index - 1) * level_tickets + 1 + parent_position;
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
        std.debug.assert(parent_number > (level_index - 1) * level_tickets);
        std.debug.assert(parent_number <= level_index * level_tickets);
    } else {
        std.debug.assert(result.depth == 1);
    }
    std.debug.assert(result.column_index < @divFloor(level_tickets + stage_count - 1, stage_count));
    return result;
}

/// Every comment on the board.
pub fn comment_count(shape: *const Shape) u32 {
    shape.assert_valid();
    const count = shape.ticket_count * shape.comments_per_ticket;
    std.debug.assert(count >= shape.ticket_count);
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
        shape.ticket_count <= board.limits.comment_count_max / shape.comments_per_ticket,
    );
}

/// Checks every ticket of `shape`: each parent is on the level above, and
/// each (parent, stage) column's indexes run from 0 up with no gap, as a
/// seed's keys need.
fn test_expect_places(shape: *const Shape) !void {
    const Column = struct { parent: u32, stage: board.Stage };
    var next_index: std.AutoHashMap(Column, u32) = .init(std.testing.allocator);
    defer next_index.deinit();
    for (1..shape.ticket_count + 1) |number| {
        const ticket_place = shape.place(@intCast(number));
        if (ticket_place.parent) |parent| {
            try std.testing.expectEqual(ticket_place.depth - 1, shape.place(parent).depth);
        }
        const column: Column = .{
            .parent = ticket_place.parent orelse 0,
            .stage = ticket_place.stage,
        };
        const entry = try next_index.getOrPutValue(column, 0);
        try std.testing.expectEqual(entry.value_ptr.*, ticket_place.column_index);
        entry.value_ptr.* += 1;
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

// The full board: 31,250 tickets a level; the last ticket is at depth 32,
// under TL-938,125 (the 625th parent of level 31, as 31,249 / 50 is 624);
// 10,000,000 comments, the last on the last ticket; and the two sides of a
// block's edge on level 2.
test "the full board's numbers, worked by hand" {
    const shape = Shape.full;
    try std.testing.expectEqual(31_250, shape.level_ticket_count());
    const last = shape.place(1_000_000);
    try std.testing.expectEqual(32, last.depth);
    try std.testing.expectEqual(938_125, last.parent);
    try std.testing.expectEqual(31, shape.place(938_125).depth);
    try std.testing.expectEqual(10_000_000, shape.comment_count());
    try std.testing.expectEqual(1_000_000, shape.comment_ticket(10_000_000));
    try std.testing.expectEqual(null, shape.place(31_250).parent);
    const block_end = shape.place(31_300);
    try std.testing.expectEqual(1, block_end.parent);
    try std.testing.expectEqual(.todo, block_end.stage);
    try std.testing.expectEqual(12, block_end.column_index);
    const block_start = shape.place(31_301);
    try std.testing.expectEqual(2, block_start.parent);
    try std.testing.expectEqual(.backlog, block_start.stage);
    try std.testing.expectEqual(0, block_start.column_index);
}
