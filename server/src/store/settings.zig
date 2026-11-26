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
/// room for each request thread and for the rest of the process, the
/// checkpointer's cache among it.
pub const cache_kib_reader = 12 * 1024;
/// The checkpointer's page cache: 256 KiB. A checkpoint copies the WAL's
/// frames into the file through a buffer of its own, not the cache.
pub const cache_kib_checkpointer: u32 = 256;
/// The design's memory target for the whole server: 256 MiB.
pub const memory_kib_max = 256 * 1024;

/// The writer's own settings:
/// - `synchronous = NORMAL`: safe in WAL mode (a crash of the server loses no
///   committed change) and much faster than `FULL`;
/// - `wal_autocheckpoint = 0`: no change folds the WAL into the file inside
///   its commit; `Checkpointer` does it on its own thread, and the writer only
///   past `wal_pages_bound`. On the full board each change writes about 119 KiB
///   of WAL, so SQLite's own 4 MB checkpoint ran in about one change in 33 and
///   took several milliseconds of it;
/// - `foreign_keys`: comments and sub-tickets cannot point at a missing ticket;
/// - `cache_size`: `cache_kib_writer` (a negative size is in KiB).
const writer_only = std.fmt.comptimePrint(
    \\PRAGMA synchronous = NORMAL;
    \\PRAGMA wal_autocheckpoint = 0;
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

/// The checkpointer's own settings: `cache_size`, `cache_kib_checkpointer`.
const checkpointer_only = std.fmt.comptimePrint(
    \\PRAGMA cache_size = -{d};
, .{cache_kib_checkpointer});

/// The WAL's pages at which `Checkpointer` folds it into the file: 1,000, 4 MB
/// at 4 KiB a page, the size SQLite's own auto-checkpoint uses.
pub const wal_pages_trigger: u32 = 1_000;
/// The WAL's pages past which the writer folds it itself, inside the commit,
/// as SQLite's own auto-checkpoint would, should the checkpointer fall behind
/// or not run. A fold stops at the oldest snapshot a reader holds, so this
/// bounds the WAL while reads are short, as every read here is (one
/// transaction a request): the same limit SQLite's own checkpoint has.
pub const wal_pages_bound: u32 = 10 * wal_pages_trigger;
/// The longest the checkpointer waits between two checkpoints of a WAL that
/// has grown, however little.
pub const checkpoint_interval_ms: u32 = 1_000;
/// A checkpoint that takes longer is logged with its start, so a stall a
/// client saw can be lined up with it: 5 ms, the change target (design
/// section 4), as a checkpoint that long could make a change miss. The
/// bench's slow sends use the same threshold (asserted in `SlowSends`).
pub const checkpoint_slow_ms: u32 = 5;

comptime {
    std.debug.assert(wal_pages_trigger >= 1);
    std.debug.assert(wal_pages_bound > wal_pages_trigger);
    std.debug.assert(checkpoint_interval_ms >= 1);
}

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
    if (!try journal_mode_is_wal(writer, "PRAGMA journal_mode = WAL")) return error.WalUnavailable;
    std.debug.assert(!writer.in_transaction());
}

/// Sets up a connection that only reads, before any transaction.
pub fn apply_reader(reader: *sqlite.Database) sqlite.Error!void {
    std.debug.assert(!reader.in_transaction());
    try reader.exec(shared ++ reader_only);
    std.debug.assert(!reader.in_transaction());
}

/// Sets up the checkpointer's connection: its settings, and a read of
/// the journal mode, which loads the file's WAL state, as a connection that
/// has read nothing yet cannot checkpoint. The writer set the file's mode
/// before, but the mode belongs to the file, and another process can change
/// it, so a mode other than WAL is an error, not an assert. (A PASSIVE
/// checkpoint never waits for a lock, so the busy timeout in the shared
/// settings does not apply to it.)
pub fn apply_checkpointer(database: *sqlite.Database) Error!void {
    std.debug.assert(!database.in_transaction());
    try database.exec(shared ++ checkpointer_only);
    if (!try journal_mode_is_wal(database, "PRAGMA journal_mode")) return error.WalUnavailable;
    std.debug.assert(!database.in_transaction());
}

/// Whether `pragma`, a read or a set of the journal mode, answers WAL: both
/// answer with the one mode the file now uses.
fn journal_mode_is_wal(database: *sqlite.Database, pragma: [:0]const u8) sqlite.Error!bool {
    std.debug.assert(std.mem.startsWith(u8, pragma, "PRAGMA journal_mode"));
    var journal = try database.prepare(pragma);
    defer journal.finalize();

    const first = try journal.step();
    std.debug.assert(first == .row);
    const is_wal = std.mem.eql(u8, journal.column_text(0), "wal");
    const second = try journal.step();
    std.debug.assert(second == .done);
    return is_wal;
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
    try expect_setting(&writer, "PRAGMA wal_autocheckpoint", 0);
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

test "the checkpointer's settings read back" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var writer = try sqlite.Database.open(path, .read_write_create);
    defer writer.close();

    try apply_writer(&writer);
    var checkpointer = try sqlite.Database.open(path, .read_write_create);
    defer checkpointer.close();

    try apply_checkpointer(&checkpointer);
    try expect_setting(&checkpointer, "PRAGMA cache_size", -@as(i64, cache_kib_checkpointer));
    try expect_setting(&checkpointer, "PRAGMA busy_timeout", 5000);
}

test "the checkpointer refuses a file that is not in WAL mode" {
    // A new file on disk that no writer has set up keeps SQLite's default
    // journal mode, as one another process changed would.
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try std.testing.expectError(error.WalUnavailable, apply_checkpointer(&database));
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
