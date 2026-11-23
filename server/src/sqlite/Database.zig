//! One SQLite connection. Also names the vendored SQLite release and checks
//! the linked library against it.

const std = @import("std");
const c = @import("sqlite3");
const errors = @import("errors.zig");
const Statement = @import("Statement.zig");
const testing = @import("testing.zig");

handle: *c.sqlite3,

/// The SQLite release in `vendor/sqlite`.
pub const version = "3.54.1";

/// How a connection may use its file.
pub const Mode = enum {
    /// Reads and writes, and makes the file if it is missing: the one writer.
    read_write_create,
    /// Only reads, and never makes the file: the readers.
    read_only,
};

const Database = @This();

comptime {
    // The header and the release named here must be the same, so a new
    // `sqlite3.h` without a matching update here fails the build.
    std.debug.assert(std.mem.eql(u8, c.SQLITE_VERSION, version));
}

/// Opens the file at `path`. Each connection is used by one thread at a time,
/// so SQLite's own lock on it is off (`NOMUTEX`), and its errors come back as
/// extended codes (`EXRESCODE`), which `errors.zig` reads.
pub fn open(path: [:0]const u8, mode: Mode) errors.Error!Database {
    std.debug.assert(path.len > 0);
    const access: c_int = switch (mode) {
        .read_write_create => c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_CREATE,
        .read_only => c.SQLITE_OPEN_READONLY,
    };
    const flags = access | c.SQLITE_OPEN_NOMUTEX | c.SQLITE_OPEN_EXRESCODE;
    var handle: ?*c.sqlite3 = null;
    // No VFS name: SQLite then uses the platform's own file system.
    const code = c.sqlite3_open_v2(path.ptr, &handle, flags, null);
    if (code != c.SQLITE_OK) {
        // SQLite gives a connection even when the open fails (unless memory ran
        // out), and that connection must still be closed. It has no statements,
        // so closing it cannot fail.
        if (handle) |failed| {
            const close_code = c.sqlite3_close(failed);
            std.debug.assert(close_code == c.SQLITE_OK);
        }
        return errors.error_from_code(code);
    }
    std.debug.assert(handle != null);
    return .{ .handle = handle.? };
}

/// Closes the connection. Every statement must be finalized first: SQLite
/// refuses to close a connection with one open, and that is a fault in this code.
pub fn close(database: *Database) void {
    const code = c.sqlite3_close(database.handle);
    std.debug.assert(code == c.SQLITE_OK);
    database.* = undefined;
}

/// Runs `sql`: one or more statements, such as a migration or a setting. Any
/// rows they give are not read. The statements before a failing one have
/// already run, so a caller that needs all or nothing wraps them in a
/// transaction. On a failure, read `message` before the next call on the
/// connection.
pub fn exec(database: *Database, sql: [:0]const u8) errors.Error!void {
    std.debug.assert(sql.len > 0);
    // No callback, so rows are not read. No pointer for the error text either:
    // `message` reads it from the connection, so there is nothing to free.
    const code = c.sqlite3_exec(database.handle, sql.ptr, null, null, null);
    if (code != c.SQLITE_OK) {
        // The connection holds the code `exec` returns, so `message` describes it.
        std.debug.assert(c.sqlite3_extended_errcode(database.handle) == code);
        return errors.error_from_code(code);
    }
}

/// Prepares `sql`, exactly one statement. SQL in this code is fixed text, so
/// text after the statement (anything but white space, not even a comment) is
/// a fault in the code, not a failure.
pub fn prepare(database: *Database, sql: [:0]const u8) errors.Error!Statement {
    return database.prepare_flags(sql, 0);
}

/// Prepares `sql` as `prepare` does, for a statement kept until the
/// connection closes: SQLite then keeps its memory out of the small pool it
/// uses for short-lived statements.
pub fn prepare_kept(database: *Database, sql: [:0]const u8) errors.Error!Statement {
    return database.prepare_flags(sql, c.SQLITE_PREPARE_PERSISTENT);
}

fn prepare_flags(database: *Database, sql: [:0]const u8, flags: c_uint) errors.Error!Statement {
    std.debug.assert(sql.len > 0);
    var handle: ?*c.sqlite3_stmt = null;
    var tail: [*c]const u8 = null;
    // The length counts the closing zero, which lets SQLite skip copying the text.
    const length: c_int = @intCast(sql.len + 1);
    const code = c.sqlite3_prepare_v3(database.handle, sql.ptr, length, flags, &handle, &tail);
    if (code != c.SQLITE_OK) {
        // A failed prepare gives no statement, so nothing is left to finalize.
        std.debug.assert(handle == null);
        // The connection holds the code `prepare` returns, so `message` describes it.
        std.debug.assert(c.sqlite3_extended_errcode(database.handle) == code);
        return errors.error_from_code(code);
    }
    // Text with no statement in it (white space or a comment) gives no handle.
    std.debug.assert(handle != null);
    const rest = std.mem.span(@as([*:0]const u8, @ptrCast(tail)));
    std.debug.assert(std.mem.trim(u8, rest, &std.ascii.whitespace).len == 0);
    return .{ .handle = handle.? };
}

/// Starts a transaction that takes the write lock at once, so the reads and the
/// writes inside it see data that no other connection can change until it ends.
pub fn begin_immediate(database: *Database) errors.Error!void {
    std.debug.assert(!database.in_transaction());
    // A BEGIN that fails never opens a transaction.
    errdefer std.debug.assert(!database.in_transaction());
    try database.exec("BEGIN IMMEDIATE");
    std.debug.assert(database.in_transaction());
}

/// Starts a transaction that only reads. In WAL mode its first read fixes the
/// view of the file, so every read inside it sees the same committed state,
/// while the writer goes on.
pub fn begin_read(database: *Database) errors.Error!void {
    std.debug.assert(!database.in_transaction());
    errdefer std.debug.assert(!database.in_transaction());
    try database.exec("BEGIN DEFERRED");
    std.debug.assert(database.in_transaction());
}

/// Makes the open transaction's changes last. On a failure the transaction may
/// still be open; call `rollback`, which is safe either way.
pub fn commit(database: *Database) errors.Error!void {
    std.debug.assert(database.in_transaction());
    try database.exec("COMMIT");
    std.debug.assert(!database.in_transaction());
}

/// Undoes the open transaction's changes, if SQLite has not already undone them.
pub fn rollback(database: *Database) errors.Error!void {
    // After some failures (a full disk, an I/O error, a busy file) SQLite rolls
    // the whole transaction back itself, so it may already be closed.
    if (database.in_transaction()) {
        try database.exec("ROLLBACK");
        std.debug.assert(!database.in_transaction());
    } else {
        // SQLite has already rolled the transaction back; nothing is left to undo.
    }
}

/// The full path of the connection's file, as SQLite resolved it when it opened,
/// or null for a database in memory. SQLite owns the text; it stays valid until
/// the connection is closed.
pub fn filename(database: *const Database) ?[:0]const u8 {
    const name = c.sqlite3_db_filename(database.handle, "main");
    // "main" is always a database of an open connection.
    std.debug.assert(name != null);
    const path = std.mem.span(name);
    // SQLite gives an empty name for a database in memory.
    if (path.len == 0) return null;
    return path;
}

/// Whether a transaction is open. SQLite reports the opposite, "autocommit".
pub fn in_transaction(database: *const Database) bool {
    return c.sqlite3_get_autocommit(database.handle) == 0;
}

/// SQLite's message about the most recent call on this connection, for the
/// log, or null when that call worked. Read it straight after the failed call:
/// the next call on the connection replaces it.
pub fn message(database: *const Database) ?[]const u8 {
    if (c.sqlite3_errcode(database.handle) == c.SQLITE_OK) return null;
    const text = std.mem.span(c.sqlite3_errmsg(database.handle));
    std.debug.assert(text.len > 0);
    return text;
}

/// The version of the SQLite library linked into this binary.
pub fn linked_version() []const u8 {
    const linked = std.mem.span(c.sqlite3_libversion());
    std.debug.assert(linked.len > 0);
    // Pairs with the comptime check on the header: the library linked in is
    // the release the header describes.
    std.debug.assert(std.mem.eql(u8, linked, version));
    return linked;
}

test "a new file opens and closes" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");

    var database = try Database.open(path, .read_write_create);
    database.close();
    try directory.dir.access(std.testing.io, "board.db", .{
        .follow_symlinks = true,
        .read = false,
        .write = false,
        .execute = false,
    });
}

test "a file that exists opens read-only" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");

    var writer = try Database.open(path, .read_write_create);
    writer.close();
    var reader = try Database.open(path, .read_only);
    reader.close();
}

test "a missing file cannot be opened read-only" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "missing.db");

    try std.testing.expectError(error.CantOpen, Database.open(path, .read_only));
}

test "a file in a missing directory cannot be made" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "missing/board.db");

    try std.testing.expectError(error.CantOpen, Database.open(path, .read_write_create));
}

test "exec runs several statements in one call" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.exec("CREATE TABLE first (value INTEGER); CREATE TABLE second (value INTEGER);");
    // Each insert succeeds only if its table was made.
    try database.exec("INSERT INTO first VALUES (1); INSERT INTO second VALUES (2);");
}

test "exec refuses bad SQL and keeps SQLite's message" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try std.testing.expectError(error.Other, database.exec("CREATE TABLE;"));
    try std.testing.expect(std.mem.indexOf(u8, database.message().?, "syntax error") != null);
}

test "a rolled-back transaction leaves nothing behind" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.exec("CREATE TABLE row (number INTEGER)");
    try database.begin_immediate();
    try database.exec("INSERT INTO row VALUES (1)");
    try database.rollback();

    try std.testing.expectEqual(0, try count_rows(&database));
}

test "a committed transaction stays after the file is opened again" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    {
        var database = try Database.open(path, .read_write_create);
        defer database.close();

        try database.exec("CREATE TABLE row (number INTEGER)");
        try database.begin_immediate();
        try database.exec("INSERT INTO row VALUES (1)");
        try database.commit();
    }

    var database = try Database.open(path, .read_only);
    defer database.close();

    try std.testing.expectEqual(1, try count_rows(&database));
}

test "a rollback after a full disk leaves nothing behind" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    // A file of at most a few pages stands in for a full disk.
    try database.exec("CREATE TABLE row (number INTEGER, padding TEXT)");
    try database.exec("PRAGMA max_page_count = 4");
    try database.begin_immediate();
    const full = for (0..1_000) |_| {
        database.exec("INSERT INTO row VALUES (1, printf('%.1000c', 'x'))") catch |err| {
            break err;
        };
    } else unreachable; // A thousand rows of 1000 bytes never fit in 4 pages.
    try std.testing.expectEqual(error.Full, full);
    try database.rollback();

    try std.testing.expectEqual(0, try count_rows(&database));
}

test "a second rollback returns cleanly" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.begin_immediate();
    try database.rollback();
    try database.rollback();
}

test "a second connection cannot start writing while the first holds the lock" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var first = try Database.open(path, .read_write_create);
    defer first.close();
    var second = try Database.open(path, .read_write_create);
    defer second.close();

    // Neither connection waits for a lock yet, so the second fails at once.
    try first.begin_immediate();
    try std.testing.expectError(error.Busy, second.begin_immediate());
    try first.rollback();
    try second.begin_immediate();
    try second.rollback();
}

/// The number of rows in the test table `row`.
fn count_rows(database: *Database) errors.Error!i64 {
    var count = try database.prepare("SELECT count(*) FROM row");
    defer count.finalize();

    const result = try count.step();
    std.debug.assert(result == .row);
    return count.column_integer(0);
}

test "a file's name is its full path, and a database in memory has none" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    const name = database.filename() orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.fs.path.isAbsolute(name));
    try std.testing.expect(std.mem.endsWith(u8, name, path));

    var memory = try Database.open(":memory:", .read_write_create);
    defer memory.close();

    try std.testing.expectEqual(null, memory.filename());
}

test "the linked library is the vendored release" {
    try std.testing.expectEqualStrings(version, linked_version());
}
