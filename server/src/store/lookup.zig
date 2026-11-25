//! Reads of one ticket's row that the changes and the level reads share. Each
//! runs on a connection inside its transaction.

const std = @import("std");
const board = @import("board");
const Connection = @import("Connection.zig");
const row = @import("row.zig");

/// Where a ticket sits: its parent (null at the top), stage and key.
pub const Location = struct { parent: ?u32, stage: board.Stage, rank: []const u8 };

/// Where ticket `number` sits, with its key copied into `buffer`, or null
/// when it is not on the board.
pub fn location_of(
    connection: *Connection,
    number: u32,
    buffer: *[board.limits.rank_bytes_max]u8,
) Connection.Error!?Location {
    std.debug.assert(connection.database.in_transaction());
    std.debug.assert(number >= 1);
    const statement = connection.statements.get(.ticket_place);
    defer statement.reset();
    try statement.bind_all(&.{.{ .integer = number }});
    if (try statement.step() == .done) return null;
    const parent = try row.parent(statement, 0, number);
    const stage = try row.stage(statement, 1);
    const bytes = try row.rank(statement, 2, buffer);
    if (try statement.step() != .done) return error.Corrupt;
    std.debug.assert(board.rank.is_key(buffer[0..bytes]));
    return .{ .parent = parent, .stage = stage, .rank = buffer[0..bytes] };
}

/// The depth of ticket `number`, 1 at the top level, or null when it is not
/// on the board.
pub fn depth_of(connection: *Connection, number: u32) Connection.Error!?u8 {
    std.debug.assert(connection.database.in_transaction());
    std.debug.assert(number >= 1);
    const depth = try connection.count_or_null(.ticket_depth, &.{.{ .integer = number }}) orelse {
        return null;
    };
    if (depth < 1) return error.Corrupt;
    if (depth > board.limits.depth_max) return error.Corrupt;
    return @intCast(depth);
}

/// The most tickets above any ticket: one for each level above the deepest.
pub const ancestor_count_max = board.limits.depth_max - 1;

/// The numbers of the tickets above a ticket at `depth` whose parent is
/// `parent` (null at the top), nearest first, read into `buffer`: exactly
/// `depth - 1` of them, each on the board. Any other chain, or one past the
/// deepest level, means a damaged file. The changes that keep a total for
/// every ticket above them write to each number given.
pub fn ancestors_of(
    connection: *Connection,
    parent: ?u32,
    depth: u8,
    buffer: *[ancestor_count_max]u32,
) Connection.Error![]const u32 {
    std.debug.assert(connection.database.in_transaction());
    std.debug.assert(depth >= 1);
    std.debug.assert(depth <= board.limits.depth_max);
    // A ticket has a parent exactly when it is below the top level; the depth
    // may come from the file, so a mismatch is a damaged file.
    if ((parent == null) != (depth == 1)) return error.Corrupt;
    var next = parent;
    var count: u32 = 0;
    // Each pass reads one ticket above, or ends at the top.
    for (0..ancestor_count_max + 1) |_| {
        const ancestor = next orelse break;
        if (count == ancestor_count_max) return error.Corrupt;
        var rank_buffer: [board.limits.rank_bytes_max]u8 = undefined;
        const location = try location_of(connection, ancestor, &rank_buffer) orelse {
            return error.Corrupt;
        };
        buffer[count] = ancestor;
        count += 1;
        next = location.parent;
    } else unreachable; // The count check returns before a pass past the last.
    if (count != depth - 1) return error.Corrupt;
    std.debug.assert(count <= ancestor_count_max);
    return buffer[0..count];
}
