//! The load mix (design section 4): what each send is, and what it acts
//! on. Reads are level reads on random levels, next pages of the top level's
//! columns and comment pages of random tickets. Changes are moves, edits,
//! comment adds and removes, and ticket creates and removes. A client removes
//! only what it made itself, and makes one only when it holds none, so the
//! board keeps its size when every client removes what it still holds before
//! the run ends. Moves stay within a ticket's own column, and creates go in
//! columns no shape ticket is in, so every column the mix moves in keeps the
//! shape's size.

const std = @import("std");
const board = @import("board");
const Arguments = @import("Arguments.zig");
const Pacing = @import("Pacing.zig");
const Shape = @import("Shape.zig");
const targets = @import("targets.zig");

/// The board the mix acts on.
shape: *const Shape,

/// What one send does.
pub const Choice = union(enum) {
    /// Read the level under this parent; null reads the top level.
    level_read: ?u32,
    /// Read the next page of this column of the top level.
    column_page: board.Stage,
    /// Read the first comment page of this ticket and those under it.
    comment_page: u32,
    move_first: Move,
    move_near: Move,
    move_last: Move,
    rename: u32,
    schedule: u32,
    description: u32,
    /// Add a comment on this ticket.
    comment_add: u32,
    /// Remove this comment, the one this client added.
    comment_remove: u32,
    /// Create a ticket under this parent.
    ticket_create: u32,
    /// Remove this ticket, the one this client created.
    ticket_remove: u32,

    /// The operation it is timed as.
    pub fn operation(choice: Choice) targets.Operation {
        return switch (choice) {
            inline else => |_, tag| @field(targets.Operation, @tagName(tag)),
        };
    }

    /// Whether it is a read or a change.
    pub fn kind(choice: Choice) Pacing.Kind {
        return switch (choice) {
            .level_read, .column_page, .comment_page => .read,
            .move_first,
            .move_near,
            .move_last,
            .rename,
            .schedule,
            .description,
            .comment_add,
            .comment_remove,
            .ticket_create,
            .ticket_remove,
            => .change,
        };
    }

    /// How it changes the board's size: a create or an add makes what the
    /// client then holds, and a remove takes it away.
    pub fn size_change(choice: Choice) SizeChange {
        return switch (choice) {
            .comment_add, .ticket_create => .makes,
            .comment_remove, .ticket_remove => .removes,
            .level_read,
            .column_page,
            .comment_page,
            .move_first,
            .move_near,
            .move_last,
            .rename,
            .schedule,
            .description,
            => .none,
        };
    }
};

/// How a choice changes the board's size.
pub const SizeChange = enum { none, makes, removes };

/// A move of a ticket within its own column, to an index among the column's
/// other tickets: 0 is the top, their count the end.
pub const Move = struct { ticket: u32, stage: board.Stage, index: u32 };

/// What a client holds from its own changes, each still on the board: the
/// number of a ticket it created and of a comment it added.
pub const Held = struct { ticket: ?u32 = null, comment: ?u32 = null };

/// Where a move goes in a ticket's own column.
const Position = enum { first, near, last };

/// The kinds of read, each as likely as the others.
const read_kind_count: u32 = 3;
/// The kinds of change, each as likely as the others: three moves, three
/// edits, a comment add or remove, and a ticket create or remove. A pair is
/// two kinds, so each of its two operations is as likely as any other change.
const change_kind_count: u32 = 10;
/// The furthest index a near move goes to (design section 4: "an index up to
/// 1,000").
pub const move_near_index_max: u32 = 1_000;

comptime {
    // Every tag of `Choice` is one kind: a pair's two tags share two kinds.
    const choice_tag_count = @typeInfo(Choice).@"union".field_names.len;
    std.debug.assert(read_kind_count + change_kind_count == choice_tag_count);
    // Each client holds at most one created ticket and one added comment, so
    // the full board has room for every client's from one run. A run that
    // ends with some still held changes the board, and the next run builds a
    // new file.
    const client_count_max: u32 = Arguments.client_count_max;
    const full = Shape.full;
    std.debug.assert(full.ticket_count + client_count_max <= board.limits.ticket_count_max);
    std.debug.assert(full.comment_count() + client_count_max <= board.limits.comment_count_max);
    std.debug.assert(full.level_count >= 2);
    std.debug.assert(full.level_parent_count() < full.level_ticket_count());
    // The top level's columns reach past a near move's furthest index.
    std.debug.assert(full.column_ticket_count(null, .done) > move_near_index_max);
}

const Mix = @This();

/// The next send of `kind`, drawn with `random`. A change creates or adds
/// only when the client holds none of that kind, and removes what it holds
/// otherwise.
pub fn choose(mix: *const Mix, random: std.Random, kind: Pacing.Kind, held: Held) Choice {
    mix.assert_valid();
    const choice = switch (kind) {
        .read => mix.choose_read(random),
        .change => mix.choose_change(random, held),
    };
    std.debug.assert(choice.kind() == kind);
    switch (choice) {
        .comment_remove => |number| std.debug.assert(number == held.comment.?),
        .comment_add => std.debug.assert(held.comment == null),
        .ticket_remove => |number| std.debug.assert(number == held.ticket.?),
        .ticket_create => std.debug.assert(held.ticket == null),
        else => {},
    }
    return choice;
}

fn choose_read(mix: *const Mix, random: std.Random) Choice {
    const choice: Choice = switch (random.uintLessThan(u32, read_kind_count)) {
        0 => .{ .level_read = mix.choose_level_parent(random) },
        1 => .{ .column_page = random.enumValue(board.Stage) },
        2 => .{ .comment_page = mix.choose_ticket(random) },
        else => unreachable, // Under `read_kind_count`.
    };
    std.debug.assert(choice.kind() == .read);
    return choice;
}

fn choose_change(mix: *const Mix, random: std.Random, held: Held) Choice {
    const ticket = mix.choose_ticket(random);
    const choice: Choice = switch (random.uintLessThan(u32, change_kind_count)) {
        0 => .{ .move_first = mix.choose_move(ticket, .first, random) },
        1 => .{ .move_near = mix.choose_move(mix.choose_top_ticket(random), .near, random) },
        2 => .{ .move_last = mix.choose_move(ticket, .last, random) },
        3 => .{ .rename = ticket },
        4 => .{ .schedule = ticket },
        5 => .{ .description = ticket },
        6, 7 => if (held.comment) |comment| .{ .comment_remove = comment } else .{
            .comment_add = ticket,
        },
        8, 9 => if (held.ticket) |created| .{ .ticket_remove = created } else .{
            .ticket_create = mix.choose_childless_parent(random),
        },
        else => unreachable, // Under `change_kind_count`.
    };
    std.debug.assert(choice.kind() == .change);
    return choice;
}

/// A parent whose level the mix reads: null for the top level, or one of the
/// tickets with sub-tickets on a random level above the deepest, so each of
/// the levels is as likely as the others.
fn choose_level_parent(mix: *const Mix, random: std.Random) ?u32 {
    const level_index = random.uintLessThan(u32, mix.shape.level_count);
    if (level_index == 0) return null;
    const position = random.uintLessThan(u32, mix.shape.level_parent_count());
    const parent = (level_index - 1) * mix.shape.level_ticket_count() + 1 + position;
    std.debug.assert(mix.shape.place(parent).depth == level_index);
    std.debug.assert(mix.shape.child_count(parent) >= 1);
    return parent;
}

/// A ticket of the shape: the mix never edits or removes a ticket a client
/// created, so every shape ticket stays on the board.
fn choose_ticket(mix: *const Mix, random: std.Random) u32 {
    const number = random.intRangeAtMost(u32, 1, mix.shape.ticket_count);
    std.debug.assert(number >= 1);
    std.debug.assert(number <= mix.shape.ticket_count);
    return number;
}

/// A ticket of the top level, for a near move: only the top level's columns
/// reach an index of 1,000; a column below holds a few tickets.
fn choose_top_ticket(mix: *const Mix, random: std.Random) u32 {
    const number = random.intRangeAtMost(u32, 1, mix.shape.level_ticket_count());
    std.debug.assert(number >= 1);
    std.debug.assert(mix.shape.place(number).depth == 1);
    return number;
}

/// A parent for a create: a ticket one level above the deepest that has no
/// sub-tickets in the shape, so the created ticket is within the depth limit
/// and in a column no move of the mix acts on.
fn choose_childless_parent(mix: *const Mix, random: std.Random) u32 {
    const level_ticket_count = mix.shape.level_ticket_count();
    const position = random.intRangeLessThan(
        u32,
        mix.shape.level_parent_count(),
        level_ticket_count,
    );
    const parent = (mix.shape.level_count - 2) * level_ticket_count + 1 + position;
    std.debug.assert(mix.shape.place(parent).depth == mix.shape.level_count - 1);
    std.debug.assert(mix.shape.child_count(parent) == 0);
    return parent;
}

/// The move of `ticket` within its column to `position`: index 0, a random
/// index up to `move_near_index_max`, or the end. The column's other tickets
/// are its count less the ticket, as moves keep every column's count.
fn choose_move(mix: *const Mix, ticket: u32, position: Position, random: std.Random) Move {
    const place = mix.shape.place(ticket);
    const column_ticket_count = mix.shape.column_ticket_count(place.parent, place.stage);
    std.debug.assert(column_ticket_count >= 1);
    const other_count = column_ticket_count - 1;
    const index = switch (position) {
        .first => 0,
        .near => random.intRangeAtMost(u32, 0, @min(other_count, move_near_index_max)),
        .last => other_count,
    };
    std.debug.assert(index <= other_count);
    return .{ .ticket = ticket, .stage = place.stage, .index = index };
}

/// A shape the mix can act on: a level above the deepest with a ticket that
/// has no sub-tickets, for creates.
fn assert_valid(mix: *const Mix) void {
    std.debug.assert(mix.shape.level_count >= 2);
    std.debug.assert(mix.shape.level_parent_count() < mix.shape.level_ticket_count());
}

/// Draws `draw_count` sends of `kind` from `mix`, as one client does: it
/// holds what it creates and adds until it removes it, numbered as the server
/// would. Counts each operation, and checks each choice's subject against the
/// shape.
fn test_draw(
    mix: *const Mix,
    kind: Pacing.Kind,
    draw_count: u32,
    counts: *std.EnumArray(targets.Operation, u32),
) !void {
    var prng: std.Random.DefaultPrng = .init(21);
    const random = prng.random();
    var held: Held = .{};
    var number_next: u32 = mix.shape.ticket_count + 1;
    for (0..draw_count) |_| {
        const choice = mix.choose(random, kind, held);
        counts.getPtr(choice.operation()).* += 1;
        switch (choice) {
            .level_read => |parent| if (parent) |number| {
                try std.testing.expect(mix.shape.child_count(number) >= 1);
            },
            .comment_page, .rename, .schedule, .description, .comment_add => |number| {
                try std.testing.expect(number >= 1);
                try std.testing.expect(number <= mix.shape.ticket_count);
            },
            .move_first, .move_near, .move_last => |move| {
                const place = mix.shape.place(move.ticket);
                try std.testing.expectEqual(place.stage, move.stage);
                const column_ticket_count = mix.shape.column_ticket_count(
                    place.parent,
                    place.stage,
                );
                try std.testing.expect(move.index < column_ticket_count);
                switch (choice) {
                    .move_first => try std.testing.expectEqual(0, move.index),
                    .move_last => try std.testing.expectEqual(column_ticket_count - 1, move.index),
                    else => {
                        try std.testing.expectEqual(1, place.depth);
                        try std.testing.expect(move.index <= move_near_index_max);
                    },
                }
            },
            .ticket_create => |parent| {
                try std.testing.expectEqual(0, mix.shape.child_count(parent));
                try std.testing.expectEqual(
                    mix.shape.level_count - 1,
                    mix.shape.place(parent).depth,
                );
            },
            .column_page, .comment_remove, .ticket_remove => {},
        }
        switch (choice) {
            .comment_add => held.comment = number_next,
            .comment_remove => held.comment = null,
            .ticket_create => held.ticket = number_next,
            .ticket_remove => held.ticket = null,
            else => {},
        }
        number_next += 1;
    }
}

// 30,000 reads on the full board: each kind about a third (10,000, within 5%,
// over 5 standard deviations of 82).
test "the reads over many draws" {
    const mix: Mix = .{ .shape = &Shape.full };
    var counts: std.EnumArray(targets.Operation, u32) = .initFill(0);
    try test_draw(&mix, .read, 30_000, &counts);
    for ([_]targets.Operation{ .level_read, .column_page, .comment_page }) |operation| {
        try std.testing.expect(counts.get(operation) >= 9_500);
        try std.testing.expect(counts.get(operation) <= 10_500);
    }
    try std.testing.expectEqual(0, counts.get(.rename));
}

// 100,000 changes on the full board: each of the ten about a tenth (10,000,
// within 5%, over 5 standard deviations of 95). The creates and removes,
// and the adds and removes, are equal to within one, as a client alternates
// them.
test "the changes over many draws balance" {
    const mix: Mix = .{ .shape = &Shape.full };
    var counts: std.EnumArray(targets.Operation, u32) = .initFill(0);
    try test_draw(&mix, .change, 100_000, &counts);
    const changes = [_]targets.Operation{
        .move_first,  .move_near,   .move_last,      .rename,        .schedule,
        .description, .comment_add, .comment_remove, .ticket_create, .ticket_remove,
    };
    for (changes) |operation| {
        try std.testing.expect(counts.get(operation) >= 9_500);
        try std.testing.expect(counts.get(operation) <= 10_500);
    }
    const create_count = counts.get(.ticket_create);
    const create_remove_count = counts.get(.ticket_remove);
    try std.testing.expect(create_count >= create_remove_count);
    try std.testing.expect(create_count - create_remove_count <= 1);
    const add_count = counts.get(.comment_add);
    const add_remove_count = counts.get(.comment_remove);
    try std.testing.expect(add_count >= add_remove_count);
    try std.testing.expect(add_count - add_remove_count <= 1);
    try std.testing.expectEqual(0, counts.get(.level_read));
}

// A small board (3 levels of 12, 5 children a parent): level 2's parents
// with children are TL-1 to TL-3 (5, 5 and 2), level 3's TL-13 to TL-15, and
// a create goes under TL-16 to TL-24. Every level is read. The top level's
// Backlog holds TL-1, TL-5 and TL-9, so TL-5's last index is 2; TL-3's 2
// children (TL-23 and TL-24) are alone in their columns, so every move of
// TL-23 is to index 0.
test "a small board's subjects, worked by hand" {
    const shape: Shape = .{
        .ticket_count = 36,
        .level_count = 3,
        .children_per_parent = 5,
        .comments_per_ticket = 1,
    };
    const mix: Mix = .{ .shape = &shape };
    try std.testing.expectEqual(3, shape.level_parent_count());
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    var seen_top = false;
    var seen_level_2 = false;
    var seen_level_3 = false;
    for (0..1_000) |_| {
        const parent = mix.choose_level_parent(random) orelse {
            seen_top = true;
            continue;
        };
        if (parent >= 1 and parent <= 3) seen_level_2 = true;
        if (parent >= 13 and parent <= 15) seen_level_3 = true;
        try std.testing.expect((parent >= 1 and parent <= 3) or (parent >= 13 and parent <= 15));
        const create_parent = mix.choose_childless_parent(random);
        try std.testing.expect(create_parent >= 16);
        try std.testing.expect(create_parent <= 24);
    }
    try std.testing.expect(seen_top);
    try std.testing.expect(seen_level_2);
    try std.testing.expect(seen_level_3);
    const last = mix.choose_move(5, .last, random);
    try std.testing.expectEqual(Move{ .ticket = 5, .stage = .backlog, .index = 2 }, last);
    try std.testing.expectEqual(0, mix.choose_move(5, .first, random).index);
    for ([_]Position{ .first, .near, .last }) |position| {
        try std.testing.expectEqual(0, mix.choose_move(23, position, random).index);
    }
    var counts: std.EnumArray(targets.Operation, u32) = .initFill(0);
    try test_draw(&mix, .change, 1_000, &counts);
    try test_draw(&mix, .read, 1_000, &counts);
}
