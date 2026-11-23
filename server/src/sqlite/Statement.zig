//! One prepared SQL statement on a connection.

const std = @import("std");
const c = @import("sqlite3");
const Database = @import("Database.zig");
const errors = @import("errors.zig");
const testing = @import("testing.zig");

handle: *c.sqlite3_stmt,

/// A value for one parameter of a statement.
pub const Value = union(enum) {
    integer: i64,
    /// UTF-8 text. SQLite does not copy it, so it must stay valid until this
    /// parameter is bound again or the statement is finalized. A reset keeps
    /// the bindings, so it does not end that.
    text: []const u8,
    null,
};

const Statement = @This();

/// Binds `value` to the parameter at `position`, counted from 1 as in `?1`.
pub fn bind(statement: *Statement, position: u16, value: Value) errors.Error!void {
    std.debug.assert(position >= 1);
    std.debug.assert(position <= c.sqlite3_bind_parameter_count(statement.handle));
    const code = switch (value) {
        .integer => |integer| c.sqlite3_bind_int64(statement.handle, position, integer),
        // A null destructor is SQLITE_STATIC: SQLite reads the caller's bytes
        // in place instead of copying them.
        .text => |text| c.sqlite3_bind_text64(
            statement.handle,
            position,
            text.ptr,
            text.len,
            null,
            c.SQLITE_UTF8,
        ),
        .null => c.sqlite3_bind_null(statement.handle, position),
    };
    if (code != c.SQLITE_OK) {
        // The connection holds the code `bind` returns, so `message` describes it.
        const connection = c.sqlite3_db_handle(statement.handle);
        std.debug.assert(c.sqlite3_extended_errcode(connection) == code);
        return errors.error_from_code(code);
    }
}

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

test "a bound integer, text and null are stored as given" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.exec("CREATE TABLE row (number INTEGER, name TEXT, note TEXT)");
    {
        var insert = try database.prepare("INSERT INTO row VALUES (?1, ?2, ?3)");
        defer insert.finalize();

        try insert.bind(1, .{ .integer = -42 });
        try insert.bind(2, .{ .text = "Login page" });
        try insert.bind(3, .null);
        // SQLite's own calls run and read the statement, so this test does not
        // depend on `step`.
        try std.testing.expectEqual(c.SQLITE_DONE, c.sqlite3_step(insert.handle));
    }

    var select = try database.prepare("SELECT number, name, note FROM row");
    defer select.finalize();

    try std.testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(select.handle));
    try std.testing.expectEqual(-42, c.sqlite3_column_int64(select.handle, 0));
    const name = c.sqlite3_column_text(select.handle, 1);
    const name_bytes: usize = @intCast(c.sqlite3_column_bytes(select.handle, 1));
    try std.testing.expectEqualStrings("Login page", name[0..name_bytes]);
    try std.testing.expectEqual(c.SQLITE_NULL, c.sqlite3_column_type(select.handle, 2));
}

test "the edge values of each kind are stored as given" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.exec("CREATE TABLE row (lowest INTEGER, highest INTEGER, empty TEXT)");
    {
        var insert = try database.prepare("INSERT INTO row VALUES (?1, ?2, ?3)");
        defer insert.finalize();

        try insert.bind(1, .{ .integer = std.math.minInt(i64) });
        try insert.bind(2, .{ .integer = std.math.maxInt(i64) });
        try insert.bind(3, .{ .text = "" });
        try std.testing.expectEqual(c.SQLITE_DONE, c.sqlite3_step(insert.handle));
    }

    var select = try database.prepare("SELECT lowest, highest, empty FROM row");
    defer select.finalize();

    try std.testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(select.handle));
    try std.testing.expectEqual(std.math.minInt(i64), c.sqlite3_column_int64(select.handle, 0));
    try std.testing.expectEqual(std.math.maxInt(i64), c.sqlite3_column_int64(select.handle, 1));
    // Empty text is stored as text, not as a null.
    try std.testing.expectEqual(c.SQLITE_TEXT, c.sqlite3_column_type(select.handle, 2));
    try std.testing.expectEqual(0, c.sqlite3_column_bytes(select.handle, 2));
}
