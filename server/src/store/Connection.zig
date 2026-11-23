//! One open connection to the board's file with its statements prepared. The
//! two open and close together, so a statement never outlives its connection.

const std = @import("std");
const sqlite = @import("sqlite");
const log = @import("log");
const Statements = @import("Statements.zig");
const row = @import("row.zig");
const Diagnostics = @import("Diagnostics.zig");

database: sqlite.Database,
statements: Statements,

const Connection = @This();

/// A failure this connection's helpers can give: SQLite's, or a damaged file.
pub const Error = sqlite.Error || error{Corrupt};

/// Finalizes the statements, then closes the connection: SQLite refuses to
/// close a connection that still has a statement.
pub fn close(connection: *Connection) void {
    connection.statements.finalize();
    connection.database.close();
    connection.* = undefined;
}

/// Runs statement `name`, which gives no rows, with `values` bound.
pub fn run(
    connection: *Connection,
    name: Statements.Name,
    values: []const sqlite.Statement.Value,
) Error!void {
    const statement = connection.statements.get(name);
    defer statement.reset();
    try statement.bind_all(values);
    const step = try statement.step();
    // Each statement run this way is a write without RETURNING.
    std.debug.assert(step == .done);
}

/// The count in the one row that statement `name` gives, with `values` bound,
/// or null when it gives no row. A value that is not a count is `Corrupt`.
pub fn count_or_null(
    connection: *Connection,
    name: Statements.Name,
    values: []const sqlite.Statement.Value,
) Error!?u32 {
    const statement = connection.statements.get(name);
    defer statement.reset();
    try statement.bind_all(values);
    if (try statement.step() == .done) return null;
    const value = try row.count(statement, 0);
    if (try statement.step() != .done) return error.Corrupt;
    return value;
}

/// As `count_or_null`, for a statement that always gives one row.
pub fn count(
    connection: *Connection,
    name: Statements.Name,
    values: []const sqlite.Statement.Value,
) Error!u32 {
    return try connection.count_or_null(name, values) orelse error.Corrupt;
}

/// Runs `locked` in one transaction, as `locked(connection, arguments...)`,
/// which must return `E!void` and commit. On any failure the transaction is
/// rolled back and the failure returned. The connection is passed in here
/// alone, so the work and its transaction are always on the same connection.
pub fn change(
    connection: *Connection,
    comptime locked: anytype,
    arguments: anytype,
) @typeInfo(@TypeOf(locked)).@"fn".return_type.? {
    std.debug.assert(!connection.database.in_transaction());
    try connection.database.begin_immediate();
    @call(.auto, locked, .{connection} ++ arguments) catch |change_error| {
        connection.rollback(change_error);
        return change_error;
    };
    std.debug.assert(!connection.database.in_transaction());
}

/// Undoes the open transaction after a change failed. When SQLite failed,
/// its words are logged first, as the rollback replaces them; a refusal has
/// none and logs nothing. The change's own failure is the one to report: a
/// failed rollback is logged too, and SQLite undoes the transaction when the
/// connection closes.
pub fn rollback(connection: *Connection, failure: anyerror) void {
    if (Diagnostics.came_from_sqlite(failure)) {
        if (connection.database.message()) |message| {
            log.Logger.warn("a change failed ({t}): {s}", .{ failure, message }, @src());
        }
    }
    connection.database.rollback() catch |rollback_error| {
        log.Logger.warn("rollback after a failed change failed: {t}", .{rollback_error}, @src());
        return;
    };
    std.debug.assert(!connection.database.in_transaction());
}
