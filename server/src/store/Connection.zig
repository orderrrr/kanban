//! One open connection to the board's file with its statements prepared. The
//! two open and close together, so a statement never outlives its connection.

const std = @import("std");
const sqlite = @import("sqlite");
const Statements = @import("Statements.zig");

database: sqlite.Database,
statements: Statements,

const Connection = @This();

/// Finalizes the statements, then closes the connection: SQLite refuses to
/// close a connection that still has a statement.
pub fn close(connection: *Connection) void {
    connection.statements.finalize();
    connection.database.close();
    connection.* = undefined;
}
