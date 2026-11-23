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

/// What one step of a statement gave.
pub const Step = enum {
    /// A row is ready; the column readers read it.
    row,
    /// The statement has run to the end.
    done,
};

const Statement = @This();

/// Binds `value` to the parameter at `position`, counted from 1 as in `?1`.
/// `value` comes by pointer: a `Value` is bigger than 16 bytes.
pub fn bind(statement: *Statement, position: u16, value: *const Value) errors.Error!void {
    std.debug.assert(position >= 1);
    std.debug.assert(position <= c.sqlite3_bind_parameter_count(statement.handle));
    const code = switch (value.*) {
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

/// Binds `values` to every parameter, from ?1 on. A statement keeps its
/// bindings across a reset, so a short list would run with an earlier run's
/// values: the list must cover every parameter.
pub fn bind_all(statement: *Statement, values: []const Value) errors.Error!void {
    std.debug.assert(values.len == statement.parameter_count());
    for (values, 1..) |*value, position| try statement.bind(@intCast(position), value);
}

/// How many parameters the statement's SQL has.
pub fn parameter_count(statement: *const Statement) u16 {
    const count = c.sqlite3_bind_parameter_count(statement.handle);
    std.debug.assert(count >= 0);
    return @intCast(count);
}

/// Runs the statement to its next row, or to its end.
pub fn step(statement: *Statement) errors.Error!Step {
    const code = c.sqlite3_step(statement.handle);
    switch (code) {
        c.SQLITE_ROW => {
            std.debug.assert(c.sqlite3_data_count(statement.handle) > 0);
            return .row;
        },
        c.SQLITE_DONE => {
            std.debug.assert(c.sqlite3_data_count(statement.handle) == 0);
            return .done;
        },
        else => {
            // The connection holds the code `step` returns, so `message` describes it.
            const connection = c.sqlite3_db_handle(statement.handle);
            std.debug.assert(c.sqlite3_extended_errcode(connection) == code);
            return errors.error_from_code(code);
        },
    }
}

/// The integer in `column` (counted from 0) of the current row.
pub fn column_integer(statement: *const Statement, column: u16) i64 {
    statement.assert_column(column);
    std.debug.assert(c.sqlite3_column_type(statement.handle, column) == c.SQLITE_INTEGER);
    return c.sqlite3_column_int64(statement.handle, column);
}

/// The text in `column` (counted from 0) of the current row. It stays valid
/// until the next `step`, `reset` or `finalize`.
pub fn column_text(statement: *const Statement, column: u16) []const u8 {
    statement.assert_column(column);
    std.debug.assert(c.sqlite3_column_type(statement.handle, column) == c.SQLITE_TEXT);
    // Read the text before its length: SQLite's documented order for these calls.
    const text = c.sqlite3_column_text(statement.handle, column);
    // SQLite gives null only when it runs out of memory converting the value.
    // The column is text and the connection is UTF-8, so nothing is converted.
    std.debug.assert(text != null);
    const length: u32 = @intCast(c.sqlite3_column_bytes(statement.handle, column));
    return text[0..length];
}

/// What SQLite holds in a column of a row. SQLite does not enforce a column's
/// declared type, so code reading a file another program may have written
/// checks this before reading a value.
pub const ColumnType = enum { integer, real, text, blob, null };

/// What `column` (counted from 0) of the current row holds.
pub fn column_type(statement: *const Statement, column: u16) ColumnType {
    statement.assert_column(column);
    return switch (c.sqlite3_column_type(statement.handle, column)) {
        c.SQLITE_INTEGER => .integer,
        c.SQLITE_FLOAT => .real,
        c.SQLITE_TEXT => .text,
        c.SQLITE_BLOB => .blob,
        c.SQLITE_NULL => .null,
        // SQLite has exactly these five storage classes.
        else => unreachable,
    };
}

/// Whether `column` (counted from 0) of the current row is null.
pub fn column_is_null(statement: *const Statement, column: u16) bool {
    return statement.column_type(column) == .null;
}

/// Makes the statement ready to run again from the start. The bindings stay.
/// Like `finalize`, SQLite returns the most recent step's failure here again,
/// which `step` already returned, so it is not returned twice.
pub fn reset(statement: *Statement) void {
    const code = c.sqlite3_reset(statement.handle);
    // MISUSE (which has no extended codes) means a wrong handle, a fault in
    // this code.
    std.debug.assert(code != c.SQLITE_MISUSE);
    std.debug.assert(c.sqlite3_data_count(statement.handle) == 0);
}

/// A column is read only while a row is ready, and only within the row.
fn assert_column(statement: *const Statement, column: u16) void {
    std.debug.assert(c.sqlite3_data_count(statement.handle) > 0);
    std.debug.assert(column < c.sqlite3_column_count(statement.handle));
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
    try std.testing.expect(std.mem.indexOf(u8, database.message().?, "no such table") != null);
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

        try insert.bind(1, &.{ .integer = -42 });
        try insert.bind(2, &.{ .text = "Login page" });
        try insert.bind(3, &.null);
        // SQLite's own calls run and read the statement, so this test does not
        // depend on `step`.
        try std.testing.expectEqual(c.SQLITE_DONE, c.sqlite3_step(insert.handle));
    }

    var select = try database.prepare("SELECT number, name, note FROM row");
    defer select.finalize();

    try std.testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(select.handle));
    try std.testing.expectEqual(-42, c.sqlite3_column_int64(select.handle, 0));
    const name = c.sqlite3_column_text(select.handle, 1);
    const name_bytes: u32 = @intCast(c.sqlite3_column_bytes(select.handle, 1));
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

        try insert.bind(1, &.{ .integer = std.math.minInt(i64) });
        try insert.bind(2, &.{ .integer = std.math.maxInt(i64) });
        try insert.bind(3, &.{ .text = "" });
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

test "step gives each row in order, then done, and runs again after a reset" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.exec(
        \\CREATE TABLE row (number INTEGER, name TEXT);
        \\INSERT INTO row VALUES (1, 'Login page'), (2, NULL), (3, 'Export to CSV');
    );
    var select = try database.prepare(
        "SELECT number, name FROM row WHERE number >= ?1 ORDER BY number",
    );
    defer select.finalize();

    try select.bind(1, &.{ .integer = 1 });
    for (0..2) |_| {
        try std.testing.expectEqual(.row, try select.step());
        try std.testing.expectEqual(1, select.column_integer(0));
        try std.testing.expectEqualStrings("Login page", select.column_text(1));
        try std.testing.expectEqual(.row, try select.step());
        try std.testing.expectEqual(2, select.column_integer(0));
        try std.testing.expect(select.column_is_null(1));
        try std.testing.expectEqual(.row, try select.step());
        try std.testing.expectEqual(3, select.column_integer(0));
        try std.testing.expectEqualStrings("Export to CSV", select.column_text(1));
        try std.testing.expectEqual(.done, try select.step());
        // The second pass runs with the binding the reset kept.
        select.reset();
    }
}

test "a failed step gives its error and SQLite's message, and a reset runs it again" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.exec(
        \\CREATE TABLE row (number INTEGER UNIQUE);
        \\INSERT INTO row VALUES (1);
    );
    var insert = try database.prepare("INSERT INTO row VALUES (?1)");
    defer insert.finalize();

    try insert.bind(1, &.{ .integer = 1 });
    try std.testing.expectError(error.Constraint, insert.step());
    try std.testing.expect(std.mem.indexOf(u8, database.message().?, "UNIQUE") != null);
    insert.reset();
    try insert.bind(1, &.{ .integer = 2 });
    try std.testing.expectEqual(.done, try insert.step());
}

test "a reset in the middle of the rows starts again from the first" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.exec(
        \\CREATE TABLE row (number INTEGER);
        \\INSERT INTO row VALUES (1), (2);
    );
    var select = try database.prepare("SELECT number FROM row ORDER BY number");
    defer select.finalize();

    try std.testing.expectEqual(.row, try select.step());
    try std.testing.expectEqual(1, select.column_integer(0));
    select.reset();
    try std.testing.expectEqual(.row, try select.step());
    try std.testing.expectEqual(1, select.column_integer(0));
}
