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

/// Builds `connection` in place from `database`, set up and at the newest
/// schema, and prepares every statement on it. On a failure the caller still
/// owns `database`, with SQLite's words on it.
pub fn init(connection: *Connection, database: sqlite.Database) sqlite.Error!void {
    std.debug.assert(!database.in_transaction());
    connection.* = .{ .database = database, .statements = undefined };
    errdefer connection.* = undefined;
    try connection.statements.prepare(&connection.database);
    std.debug.assert(!connection.database.in_transaction());
}

/// Finalizes the statements, then closes the connection: SQLite refuses to
/// close a connection that still has a statement.
pub fn deinit(connection: *Connection) void {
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
    std.debug.assert(connection.database.in_transaction());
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
    std.debug.assert(connection.database.in_transaction());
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

/// Runs `locked` in one write transaction, as `locked(connection,
/// arguments...)`, which must return `E!void`, then commits. On any failure,
/// the commit included, the transaction is rolled back and the failure
/// returned, so the connection is always ready for the next change. The
/// connection is passed in here alone, so the work and its transaction are
/// always on the same connection.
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
    connection.database.commit() catch |commit_error| {
        connection.rollback(commit_error);
        return commit_error;
    };
    std.debug.assert(!connection.database.in_transaction());
}

/// Runs `snapshot` in one read transaction, as `snapshot(connection,
/// arguments...)`, which must return `E!void`, then ends the transaction. On
/// any failure, the end included, the transaction is ended and the failure
/// returned, so the connection is always ready for the next read.
pub fn read(
    connection: *Connection,
    comptime snapshot: anytype,
    arguments: anytype,
) @typeInfo(@TypeOf(snapshot)).@"fn".return_type.? {
    std.debug.assert(!connection.database.in_transaction());
    try connection.database.begin_read();
    @call(.auto, snapshot, .{connection} ++ arguments) catch |read_error| {
        connection.rollback(read_error);
        return read_error;
    };
    connection.database.commit() catch |commit_error| {
        connection.rollback(commit_error);
        return commit_error;
    };
    std.debug.assert(!connection.database.in_transaction());
}

/// Ends the open transaction, undoing it, after a change or a read failed.
/// When SQLite failed, its words are logged first, as the rollback replaces
/// them; a refusal has none and logs nothing. The first failure is the one to
/// report: a failed rollback is logged too, and SQLite undoes the transaction
/// when the connection closes.
pub fn rollback(connection: *Connection, failure: anyerror) void {
    if (Diagnostics.came_from_sqlite(failure)) {
        if (connection.database.message()) |message| {
            log.Logger.warn("a transaction failed ({t}): {s}", .{ failure, message }, @src());
        }
    }
    connection.database.rollback() catch |rollback_error| {
        const words = "rollback after a failed transaction failed: {t}";
        log.Logger.warn(words, .{rollback_error}, @src());
        return;
    };
    std.debug.assert(!connection.database.in_transaction());
}
