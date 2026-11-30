//! The board's file, open: one connection that writes and a fixed set that
//! only read.

const std = @import("std");
const sqlite = @import("sqlite");
const migrations = @import("migrations.zig");
const settings = @import("settings.zig");
const Diagnostics = @import("Diagnostics.zig");
const Connection = @import("Connection.zig");
const Wal = @import("Wal.zig");
const search = @import("search.zig");
const testing = @import("testing.zig");

writer: Connection,
/// Only the first `reader_count` are open. The array has a fixed size, so the
/// store needs no allocator.
readers: [reader_count_max]Connection,
reader_count: u8,
/// The file's schema version when it was opened, before any migration: 0 for a
/// new file.
schema_version_opened: u31,
/// The writer's WAL, as its hook sees it after each commit, for the
/// checkpointer (`Checkpointer`).
wal: Wal,

/// The most read connections one store opens: as many as fit the design's
/// memory target with the writer's cache (checked below, and with the request
/// threads in `api.limits`).
pub const reader_count_max = 12;

/// The writer's and every reader's page caches together, at most.
pub const cache_kib_max = settings.cache_kib_writer + reader_count_max * settings.cache_kib_reader;

/// Everything that can stop a store from opening. `NotABoard`: the file has a
/// schema but no board schema version (another program made it, or its
/// version was reset), so it is left alone.
pub const Error = migrations.Error || settings.Error || error{NotABoard};

const Store = @This();

comptime {
    std.debug.assert(reader_count_max >= 1);
    std.debug.assert(reader_count_max <= std.math.maxInt(u8));
    std.debug.assert(cache_kib_max <= settings.memory_kib_max);
}

/// Opens the file at `path` into `store`, making the file if it is missing: the
/// writer first, with its settings, then the migrations, then `reader_count`
/// readers with theirs. Each connection prepares its statements last. The
/// store is built in place, as it holds up to `reader_count_max` + 1
/// connections, and must not move until `close`: the writer's WAL hook holds
/// a pointer to `store.wal`. What the operator needs to know about a
/// failure goes in `diagnostics`, for the caller to log with the error.
pub fn open(
    store: *Store,
    path: [:0]const u8,
    reader_count: u8,
    diagnostics: *Diagnostics,
) Error!void {
    std.debug.assert(path.len > 0);
    std.debug.assert(reader_count >= 1);
    std.debug.assert(reader_count <= reader_count_max);
    // An empty record, so whatever the store writes into it is about this open.
    std.debug.assert(diagnostics.text() == null);

    store.* = .{
        .writer = undefined,
        .readers = undefined,
        .reader_count = 0,
        .schema_version_opened = undefined,
        .wal = .{},
    };
    // Every failure, in any step, leaves the store undefined. It runs last.
    errdefer store.* = undefined;

    var writer_database = try sqlite.Database.open(path, .read_write_create);
    store.schema_version_opened = open_writer(
        &store.writer,
        &writer_database,
        &store.wal,
        diagnostics,
    ) catch |open_error| {
        // SQLite's own words, read before the connection closes.
        diagnostics.record_sqlite_failure(&writer_database, open_error, null);
        writer_database.close();
        return open_error;
    };
    std.debug.assert(store.schema_version_opened <= migrations.all.len);
    errdefer store.writer.deinit();

    errdefer store.close_readers();
    for (store.readers[0..reader_count]) |*reader| {
        var reader_database = try sqlite.Database.open(path, .read_only);
        open_reader(reader, &reader_database) catch |reader_error| {
            diagnostics.record_sqlite_failure(&reader_database, reader_error, null);
            reader_database.close();
            return reader_error;
        };
        store.reader_count += 1;
    }
    std.debug.assert(store.reader_count == reader_count);
}

/// Checks the writer's file, sets the writer up, rebuilds a file made with
/// another page size (`migrations.page_bytes_migrate`, after a copy beside
/// it), sets `wal` as its WAL hook, migrates the file, and builds `writer`
/// from `database` with its statements. Gives the file's schema version
/// before the migrations: 0 for a new file. A file from a newer binary, or a
/// file another program made, is refused before anything in it changes, even
/// its journal mode. On a failure the caller still owns `database`.
fn open_writer(
    writer: *Connection,
    database: *sqlite.Database,
    wal: *Wal,
    diagnostics: *Diagnostics,
) Error!u31 {
    std.debug.assert(!database.in_transaction());
    const schema_version_opened = try migrations.schema_version(database);
    if (schema_version_opened > migrations.all.len) return error.SchemaNewer;
    if (schema_version_opened == 0) {
        // Version 0 is a new board only while the file is empty. A schema with no
        // version is not this server's to change, so the file is left alone.
        if (try open_writer_has_schema_objects(database)) {
            // A database in memory has no schema when it opens, so a path is there.
            const path = database.filename() orelse unreachable;
            // The operator's decision: the words name the file.
            diagnostics.record("{s} is not a kanban board: it has a schema but no " ++
                "board schema version, so the server leaves it as it is", .{path});
            return error.NotABoard;
        } else {
            // An empty file: migration 1 makes it a new board.
        }
    }
    try settings.apply_writer(database);
    // Before the hook is set, which the rebuild's writer settings would
    // remove, and before the readers open: a rebuild needs the file to
    // itself, and leaves WAL mode while it runs.
    try migrations.page_bytes_migrate(database, diagnostics);
    // The writer's settings turned SQLite's own auto-checkpoint off; this hook
    // tells the checkpointer the WAL's size, and folds it past the bound, the
    // migrations' commits too.
    database.wal_hook_set(Wal, wal);
    try migrations.migrate(database, &migrations.all, diagnostics);
    try Connection.init(writer, database.*);
    std.debug.assert(schema_version_opened <= migrations.all.len);
    return schema_version_opened;
}

/// Sets a reader up and builds `reader` from `database` with its statements.
/// On a failure the caller still owns `database`.
fn open_reader(reader: *Connection, database: *sqlite.Database) Error!void {
    std.debug.assert(!database.in_transaction());
    try settings.apply_reader(database);
    // A reader prepares every statement, the writes too, and preparing a
    // write compiles migration 10's triggers, which call `search_fold`.
    try search.functions_register(database);
    try Connection.init(reader, database.*);
}

/// Whether the file holds any schema object: a table, index, view or trigger.
fn open_writer_has_schema_objects(database: *sqlite.Database) sqlite.Error!bool {
    std.debug.assert(!database.in_transaction());

    var objects = try database.prepare("SELECT count(*) FROM sqlite_schema");
    defer objects.finalize();

    const first = try objects.step();
    std.debug.assert(first == .row);
    const object_count = objects.column_integer(0);
    const second = try objects.step();
    std.debug.assert(second == .done);
    std.debug.assert(object_count >= 0);
    return object_count > 0;
}

/// Closes every connection, the readers first, in the reverse of the order
/// `open` opened them. The writer closes last: the last connection to close
/// moves the WAL into the file and removes the WAL files, which a reader
/// cannot do.
pub fn close(store: *Store) void {
    std.debug.assert(store.reader_count >= 1);
    store.close_readers();
    store.writer.deinit();
    store.* = undefined;
}

/// Closes the readers that are open, last first.
fn close_readers(store: *Store) void {
    std.debug.assert(store.reader_count <= reader_count_max);
    while (store.reader_count > 0) {
        store.reader_count -= 1;
        store.readers[store.reader_count].deinit();
    }
    std.debug.assert(store.reader_count == 0);
}

// The error path after some readers have opened (`close_readers` on error) has
// no test: nothing cheap makes the n-th read-only open fail.
test "a store opens with its readers at the newest schema, then closes" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");

    var store: Store = undefined;
    var diagnostics: Diagnostics = .{};
    try store.open(path, 8, &diagnostics);
    defer store.close();

    try std.testing.expectEqual(8, store.reader_count);
    const schema_version = try migrations.schema_version(&store.readers[7].database);
    try std.testing.expectEqual(migrations.all.len, schema_version);
}

// A server that stops closes its store, so the next start finds no log to
// fold before its first change.
test "a store's close folds the log into the file and removes it" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");

    const stat_options: std.Io.Dir.StatFileOptions = .{ .follow_symlinks = true };
    var store: Store = undefined;
    {
        var diagnostics: Diagnostics = .{};
        try store.open(path, 2, &diagnostics);
        // Only while open: the close below is the one under test.
        errdefer store.close();

        try testing.chain_make(&store, 3);
        const log = try directory.dir.statFile(std.testing.io, "board.db-wal", stat_options);
        try std.testing.expect(log.size > 0);
    }
    store.close();

    const closed = directory.dir.statFile(std.testing.io, "board.db-wal", stat_options);
    try std.testing.expectError(error.FileNotFound, closed);
}

test "a store opens with one reader and with the most readers" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    for ([_]u8{ 1, reader_count_max }) |reader_count| {
        var store: Store = undefined;
        var diagnostics: Diagnostics = .{};
        try store.open(path, reader_count, &diagnostics);
        defer store.close();

        try std.testing.expectEqual(reader_count, store.reader_count);
        const last = &store.readers[reader_count - 1];
        const schema_version = try migrations.schema_version(&last.database);
        try std.testing.expectEqual(migrations.all.len, schema_version);
    }
}

test "a store refuses a file from a newer binary" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    {
        var newer = try sqlite.Database.open(path, .read_write_create);
        defer newer.close();

        try newer.exec("PRAGMA journal_mode = DELETE; PRAGMA user_version = 99");
    }

    var store: Store = undefined;
    var diagnostics: Diagnostics = .{};
    try std.testing.expectError(error.SchemaNewer, store.open(path, 8, &diagnostics));
    // The refused file is left as it was, down to its journal mode.
    var newer = try sqlite.Database.open(path, .read_only);
    defer newer.close();

    var journal = try newer.prepare("PRAGMA journal_mode");
    defer journal.finalize();

    try std.testing.expectEqual(.row, try journal.step());
    try std.testing.expectEqualStrings("delete", journal.column_text(0));
}

test "a file that is not a database is refused with SQLite's words" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    // Longer than SQLite's 100-byte header, so SQLite reads it and finds no database.
    const notes: [400]u8 = @splat('x');
    try directory.dir.writeFile(std.testing.io, .{
        .sub_path = "notes.db",
        .data = &notes,
        .flags = .{
            .read = false,
            .truncate = true,
            .exclusive = true,
            .lock = .none,
            .lock_nonblocking = false,
            .permissions = .default_file,
            .resolve_beneath = false,
        },
    });
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "notes.db");

    var store: Store = undefined;
    var diagnostics: Diagnostics = .{};
    try std.testing.expectError(error.Other, store.open(path, 8, &diagnostics));
    try std.testing.expect(std.mem.indexOf(u8, diagnostics.text().?, "not a database") != null);
}

test "a new file is opened at schema version 0" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");

    var store: Store = undefined;
    var diagnostics: Diagnostics = .{};
    try store.open(path, 1, &diagnostics);
    defer store.close();

    try std.testing.expectEqual(0, store.schema_version_opened);
}

test "a file with tables but no schema version is refused and left as it is" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "notes.db");
    {
        var other = try sqlite.Database.open(path, .read_write_create);
        defer other.close();

        try other.exec("CREATE TABLE note (text TEXT); INSERT INTO note VALUES ('kept')");
    }

    var store: Store = undefined;
    var diagnostics: Diagnostics = .{};
    try std.testing.expectError(error.NotABoard, store.open(path, 8, &diagnostics));
    const recorded = diagnostics.text().?;
    try std.testing.expect(std.mem.indexOf(u8, recorded, "notes.db") != null);
    try std.testing.expect(std.mem.indexOf(u8, recorded, "not a kanban board") != null);

    // Nothing in the file changed: its one table, its version, its journal mode, its row.
    var other = try sqlite.Database.open(path, .read_only);
    defer other.close();

    var tables = try other.prepare("SELECT group_concat(name) FROM sqlite_schema");
    defer tables.finalize();

    try std.testing.expectEqual(.row, try tables.step());
    try std.testing.expectEqualStrings("note", tables.column_text(0));
    try std.testing.expectEqual(0, try migrations.schema_version(&other));

    var journal = try other.prepare("PRAGMA journal_mode");
    defer journal.finalize();

    try std.testing.expectEqual(.row, try journal.step());
    try std.testing.expectEqualStrings("delete", journal.column_text(0));

    var notes = try other.prepare("SELECT text FROM note");
    defer notes.finalize();

    try std.testing.expectEqual(.row, try notes.step());
    try std.testing.expectEqualStrings("kept", notes.column_text(0));
    try std.testing.expectEqual(.done, try notes.step());
}

test "an empty file that exists is made a new board" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    try directory.dir.writeFile(std.testing.io, .{
        .sub_path = "board.db",
        .data = "",
        .flags = .{
            .read = false,
            .truncate = true,
            .exclusive = true,
            .lock = .none,
            .lock_nonblocking = false,
            .permissions = .default_file,
            .resolve_beneath = false,
        },
    });
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");

    var store: Store = undefined;
    var diagnostics: Diagnostics = .{};
    try store.open(path, 1, &diagnostics);
    defer store.close();

    try std.testing.expectEqual(0, store.schema_version_opened);
    const schema_version = try migrations.schema_version(&store.writer.database);
    try std.testing.expectEqual(migrations.all.len, schema_version);
}

test "a new board has the store's page size" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    const page_bytes = try migrations.page_bytes_read(&store.writer.database);
    try std.testing.expectEqual(settings.page_bytes, page_bytes);
}

// A board made with 4 KiB pages, SQLite's own, is rebuilt at the store's page
// size when it opens, with a copy of the board beside it and every count
// kept. `VACUUM INTO` writes the copy at the writer's page size, so the copy
// holds the board's rows, not its old pages. A second open finds the size
// right and copies nothing: a copy already there would stop it. The WAL hook
// is in place after the rebuild: a change is counted.
test "a board with another page size is rebuilt once, after a copy" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");

    {
        var store: Store = undefined;
        try testing.store_open(&store, &directory);
        defer store.close();

        try testing.chain_make(&store, 3);
        try testing.tickets_make(&store, 5);
    }
    try test_page_bytes_old(path);
    for (0..2) |_| {
        var store: Store = undefined;
        var diagnostics: Diagnostics = .{};
        try store.open(path, 1, &diagnostics);
        defer store.close();

        const page_bytes = try migrations.page_bytes_read(&store.writer.database);
        try std.testing.expectEqual(settings.page_bytes, page_bytes);
        try testing.expect_counts(&store);
        const commit_count = store.wal.commit_count.load(.monotonic);
        try testing.tickets_make(&store, 1);
        try std.testing.expect(store.wal.commit_count.load(.monotonic) > commit_count);
    }
    var copy_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_name = "board.db.before-pages";
    const copy_path = sqlite.testing.temporary_path(&copy_buffer, &directory, copy_name);
    var copy = try sqlite.Database.open(copy_path, .read_only);
    defer copy.close();

    var tickets = try copy.prepare("SELECT count(*) FROM ticket");
    defer tickets.finalize();

    try std.testing.expectEqual(.row, try tickets.step());
    // The chain's 3 and the 5 more, as the board was before its rebuild.
    try std.testing.expectEqual(3 + 5, tickets.column_integer(0));
}

/// SQLite's own page size, which a board made before the store's own has.
const test_page_bytes_sqlite: u32 = 4096;

comptime {
    // A board at it is one the store rebuilds.
    std.debug.assert(test_page_bytes_sqlite != settings.page_bytes);
}

/// Rebuilds the board at `path`, closed, with SQLite's own page size, as a
/// board made before the store's own page size.
fn test_page_bytes_old(path: [:0]const u8) !void {
    std.debug.assert(path.len >= 1);
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try database.exec(std.fmt.comptimePrint(
        "PRAGMA journal_mode = DELETE; PRAGMA page_size = {d}; VACUUM; PRAGMA journal_mode = WAL;",
        .{test_page_bytes_sqlite},
    ));
    try std.testing.expectEqual(test_page_bytes_sqlite, try migrations.page_bytes_read(&database));
}

// A copy in the way of the rebuild stops the open with `CopyExists`, words
// naming the copy, and leaves the board's pages as they were and the copy as
// the operator left it. The board is out of WAL mode by then; the next open
// puts it back.
test "a copy in the way stops a page-size rebuild, which keeps the pages" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");

    {
        var store: Store = undefined;
        try testing.store_open(&store, &directory);
        defer store.close();

        try testing.tickets_make(&store, 2);
    }
    try test_page_bytes_old(path);
    var copy_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_name = "board.db.before-pages";
    const copy_path = sqlite.testing.temporary_path(&copy_buffer, &directory, copy_name);
    {
        var copy = try sqlite.Database.open(copy_path, .read_write_create);
        defer copy.close();

        try copy.exec("CREATE TABLE in_the_way (x)");
    }

    var store: Store = undefined;
    var diagnostics: Diagnostics = .{};
    try std.testing.expectError(error.CopyExists, store.open(path, 1, &diagnostics));
    try std.testing.expect(std.mem.indexOf(u8, diagnostics.text().?, copy_name) != null);
    {
        var database = try sqlite.Database.open(path, .read_only);
        defer database.close();

        const page_bytes = try migrations.page_bytes_read(&database);
        try std.testing.expectEqual(test_page_bytes_sqlite, page_bytes);
    }
    var copy = try sqlite.Database.open(copy_path, .read_only);
    defer copy.close();

    var table = try copy.prepare("SELECT count(*) FROM sqlite_schema WHERE name = 'in_the_way'");
    defer table.finalize();

    try std.testing.expectEqual(.row, try table.step());
    try std.testing.expectEqual(1, table.column_integer(0));
}

// Another connection to the file stops a rebuild with `Busy` and words,
// before anything is copied, so the next open, once it has gone, rebuilds.
test "another connection stops a page-size rebuild before any copy" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");

    {
        var store: Store = undefined;
        try testing.store_open(&store, &directory);
        defer store.close();

        try testing.tickets_make(&store, 2);
    }
    try test_page_bytes_old(path);
    var copy_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_name = "board.db.before-pages";
    const copy_path = sqlite.testing.temporary_path(&copy_buffer, &directory, copy_name);
    {
        var other = try sqlite.Database.open(path, .read_only);
        defer other.close();

        // Another connection with the file open keeps it in WAL mode; the read
        // makes sure it has opened the WAL.
        try other.exec("BEGIN");
        var read = try other.prepare("SELECT count(*) FROM ticket");
        defer read.finalize();

        try std.testing.expectEqual(.row, try read.step());
        var store: Store = undefined;
        var diagnostics: Diagnostics = .{};
        try std.testing.expectError(error.Busy, store.open(path, 1, &diagnostics));
        const words = diagnostics.text().?;
        try std.testing.expect(std.mem.indexOf(u8, words, "another connection") != null);
        try std.testing.expect(std.mem.indexOf(u8, words, path) != null);
        try std.testing.expectError(error.CantOpen, sqlite.Database.open(copy_path, .read_only));
        read.reset();
        try other.exec("COMMIT");
    }
    var store: Store = undefined;
    var diagnostics: Diagnostics = .{};
    try store.open(path, 1, &diagnostics);
    defer store.close();

    const page_bytes = try migrations.page_bytes_read(&store.writer.database);
    try std.testing.expectEqual(settings.page_bytes, page_bytes);
}

// The live board's path: a board at SQLite's page size and an older schema is
// rebuilt, then migrated, with a copy before each, and every count holds.
test "an older board at another page size is rebuilt, then migrated" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");

    {
        var database = try sqlite.Database.open(path, .read_write_create);
        defer database.close();

        var diagnostics: Diagnostics = .{};
        try settings.apply_writer(&database);
        try migrations.migrate(&database, migrations.all[0..6], &diagnostics);
    }
    try test_page_bytes_old(path);

    var store: Store = undefined;
    var diagnostics: Diagnostics = .{};
    try store.open(path, 1, &diagnostics);
    defer store.close();

    try std.testing.expectEqual(6, store.schema_version_opened);
    const page_bytes = try migrations.page_bytes_read(&store.writer.database);
    try std.testing.expectEqual(settings.page_bytes, page_bytes);
    try testing.expect_counts(&store);
    for ([_][]const u8{ "board.db.before-pages", "board.db.before-7" }) |copy_name| {
        var copy_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const copy_path = sqlite.testing.temporary_path(&copy_buffer, &directory, copy_name);
        var copy = try sqlite.Database.open(copy_path, .read_only);
        copy.close();
    }
}
