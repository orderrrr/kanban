//! The tickets from the top level down to a ticket's parent, top first: what
//! the page shows above a level or a ticket.

const std = @import("std");
const board = @import("board");
const Connection = @import("Connection.zig");
const row = @import("row.zig");

/// The first `step_count` are set, top first.
steps: [step_count_max]Step,
step_count: u8,

/// The level under a ticket at the deepest level has every level in its
/// trail, down to and including that ticket.
pub const step_count_max = board.limits.depth_max;

const Trail = @This();

/// Reads the trail that ends at `parent` (null at the top, an empty trail) on
/// `reader`, inside its read transaction, top first. It walks up one parent
/// at a time, at most one step for each level above the deepest.
pub fn read(trail: *Trail, reader: *Connection, parent: ?u32) Connection.Error!void {
    std.debug.assert(reader.database.in_transaction());
    trail.step_count = 0;
    var next = parent;
    while (next) |number| {
        // A chain deeper than the deepest nesting means a damaged file;
        // `row.parent` already refuses a loop.
        if (trail.step_count >= step_count_max) return error.Corrupt;
        const statement = reader.statements.get(.ticket_trail_step);
        defer statement.reset();
        try statement.bind_all(&.{.{ .integer = number }});
        // A parent is never removed while it has sub-tickets.
        if (try statement.step() != .row) return error.Corrupt;
        const step = &trail.steps[trail.step_count];
        step.number = number;
        next = try row.parent(statement, 0, number);
        step.name_bytes = try row.name(statement, 1, &step.name_buffer);
        if (try statement.step() != .done) return error.Corrupt;
        trail.step_count += 1;
    }
    // Walked bottom up: turn it top first.
    std.mem.reverse(Step, trail.steps[0..trail.step_count]);
    std.debug.assert(trail.step_count <= step_count_max);
    if (trail.last()) |step| {
        std.debug.assert(step.number == parent.?);
    } else {
        std.debug.assert(parent == null);
    }
    // Parents are made first, so numbers grow down the trail.
    for (trail.steps[1..@max(trail.step_count, 1)], 0..) |*step, index| {
        std.debug.assert(trail.steps[index].number < step.number);
    }
}

/// The step nearest the ticket, its parent, or null for an empty trail.
pub fn last(trail: *const Trail) ?*const Step {
    if (trail.step_count == 0) return null;
    return &trail.steps[trail.step_count - 1];
}

/// One ticket of a trail.
pub const Step = struct {
    number: u32,
    /// The name is the first `name_bytes` bytes.
    name_buffer: [board.limits.name_bytes_max]u8,
    name_bytes: u8,

    /// The ticket's name.
    pub fn name(step: *const Step) []const u8 {
        std.debug.assert(step.name_bytes >= 1);
        return step.name_buffer[0..step.name_bytes];
    }
};
