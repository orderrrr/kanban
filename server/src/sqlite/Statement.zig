//! One prepared SQL statement on a connection.

const std = @import("std");
const c = @import("sqlite3");
const Database = @import("Database.zig");
const testing = @import("testing.zig");

handle: *c.sqlite3_stmt,

const Statement = @This();

/// Frees the statement. SQLite returns the failure of the statement's most
/// recent step here again; `step` already returned that failure to its caller,
/// so it is not returned twice.
pub fn finalize(statement: *Statement) void {
    const code = c.sqlite3_finalize(statement.handle);
    // MISUSE (which has no extended codes) means a wrong handle, a fault in
    // this code.
    std.debug.assert(code != c.SQLITE_MISUSE);
    statement.* = undefined;
}

test "a statement prepares and finalizes" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    var statement = try database.prepare("SELECT 1");
    statement.finalize();
}

test "white space after the statement is allowed" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    var statement = try database.prepare("SELECT 1;\n  ");
    statement.finalize();
}

test "a statement with a mistake is refused with SQLite's message" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try std.testing.expectError(error.Other, database.prepare("SELECT value FROM missing"));
    try std.testing.expect(std.mem.indexOf(u8, database.message(), "no such table") != null);
}
