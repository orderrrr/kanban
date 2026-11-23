//! How the store sets up each connection to the board's file.

const std = @import("std");
const sqlite = @import("sqlite");

/// The settings every connection shares, as one `exec`. The reasons are in the
/// design, section 3:
/// - `busy_timeout`: wait up to 5 s for a lock, since only a backup tool would
///   hold one for long;
/// - `temp_store`: sorts and temporary tables stay in memory.
const shared =
    \\PRAGMA busy_timeout = 5000;
    \\PRAGMA temp_store = MEMORY;
;

/// The writer's page cache: 64 MiB, so the pages a change touches on a large
/// board stay in memory.
pub const cache_kib_writer = 64 * 1024;
/// Each reader's page cache: 12 MiB. `Store` checks that the writer's and every
/// reader's caches fit `memory_kib_max`, and `api.limits` that they also leave
/// room for each request thread and for the rest of the process.
pub const cache_kib_reader = 12 * 1024;
/// The design's memory target for the whole server: 256 MiB.
pub const memory_kib_max = 256 * 1024;

/// The writer's own settings:
/// - `synchronous = NORMAL`: safe in WAL mode (a crash of the server loses no
///   committed change) and much faster than `FULL`;
/// - `foreign_keys`: comments and sub-tickets cannot point at a missing ticket;
/// - `cache_size`: `cache_kib_writer` (a negative size is in KiB).
const writer_only = std.fmt.comptimePrint(
    \\PRAGMA synchronous = NORMAL;
    \\PRAGMA foreign_keys = ON;
    \\PRAGMA cache_size = -{d};
, .{cache_kib_writer});

/// A reader's own settings:
/// - `query_only`: any write through it fails, on top of the read-only open;
/// - `cache_size`: `cache_kib_reader`.
const reader_only = std.fmt.comptimePrint(
    \\PRAGMA query_only = ON;
    \\PRAGMA cache_size = -{d};
, .{cache_kib_reader});

/// SQLite's failures, and `WalUnavailable`: the file cannot use WAL.
pub const Error = sqlite.Error || error{WalUnavailable};

/// Sets up the one connection that writes, before any transaction. The journal
/// mode belongs to the file, so this also puts the file in WAL mode, where
/// readers and the writer do not block each other.
pub fn apply_writer(writer: *sqlite.Database) Error!void {
    std.debug.assert(!writer.in_transaction());
    try writer.exec(shared ++ writer_only);
    // SQLite answers a request for a journal mode with the mode it now uses,
    // which is not WAL on a file system that cannot share memory between
    // connections, or for a database in memory.
    var journal = try writer.prepare("PRAGMA journal_mode = WAL");
    defer journal.finalize();

    const first = try journal.step();
    std.debug.assert(first == .row);
    const journal_mode_is_wal = std.mem.eql(u8, journal.column_text(0), "wal");
    const second = try journal.step();
    std.debug.assert(second == .done);
    if (journal_mode_is_wal) {
        std.debug.assert(!writer.in_transaction());
    } else {
        return error.WalUnavailable;
    }
}

/// Sets up a connection that only reads, before any transaction.
pub fn apply_reader(reader: *sqlite.Database) sqlite.Error!void {
    std.debug.assert(!reader.in_transaction());
    try reader.exec(shared ++ reader_only);
    std.debug.assert(!reader.in_transaction());
}

test "the writer's settings read back" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var writer = try sqlite.Database.open(path, .read_write_create);
    defer writer.close();

    try apply_writer(&writer);

    try expect_setting_text(&writer, "PRAGMA journal_mode", "wal");
    try expect_setting(&writer, "PRAGMA synchronous", 1); // NORMAL
    try expect_setting(&writer, "PRAGMA foreign_keys", 1);
    try expect_setting(&writer, "PRAGMA busy_timeout", 5000);
    try expect_setting(&writer, "PRAGMA cache_size", -cache_kib_writer);
    try expect_setting(&writer, "PRAGMA temp_store", 2); // MEMORY
}

test "a reader's settings read back" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var writer = try sqlite.Database.open(path, .read_write_create);
    defer writer.close();

    try apply_writer(&writer);
    var reader = try sqlite.Database.open(path, .read_only);
    defer reader.close();

    try apply_reader(&reader);

    try expect_setting(&reader, "PRAGMA query_only", 1);
    try expect_setting(&reader, "PRAGMA busy_timeout", 5000);
    try expect_setting(&reader, "PRAGMA cache_size", -cache_kib_reader);
    try expect_setting(&reader, "PRAGMA temp_store", 2); // MEMORY
    // The journal mode belongs to the file, so a reader sees the writer's.
    try expect_setting_text(&reader, "PRAGMA journal_mode", "wal");
}

test "a file that cannot use WAL is refused" {
    // SQLite keeps a database in memory in its own journal mode, never WAL.
    var writer = try sqlite.Database.open(":memory:", .read_write_create);
    defer writer.close();

    try std.testing.expectError(error.WalUnavailable, apply_writer(&writer));
}

/// Checks that the one-row, one-column `pragma` gives `expected`.
fn expect_setting(database: *sqlite.Database, pragma: [:0]const u8, expected: i64) !void {
    var statement = try database.prepare(pragma);
    defer statement.finalize();

    try std.testing.expectEqual(.row, try statement.step());
    try std.testing.expectEqual(expected, statement.column_integer(0));
    try std.testing.expectEqual(.done, try statement.step());
}

/// Checks that the one-row, one-column `pragma` gives the text `expected`.
fn expect_setting_text(
    database: *sqlite.Database,
    pragma: [:0]const u8,
    expected: []const u8,
) !void {
    var statement = try database.prepare(pragma);
    defer statement.finalize();

    try std.testing.expectEqual(.row, try statement.step());
    try std.testing.expectEqualStrings(expected, statement.column_text(0));
    try std.testing.expectEqual(.done, try statement.step());
}
