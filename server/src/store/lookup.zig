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
