//! The board's file, open: one connection that writes and a fixed set that
//! only read.

const std = @import("std");
const sqlite = @import("sqlite");
const migrations = @import("migrations.zig");
const settings = @import("settings.zig");
const Diagnostics = @import("Diagnostics.zig");

writer: sqlite.Database,
/// Only the first `reader_count` are open. The array has a fixed size, so the
/// store needs no allocator.
readers: [reader_count_max]sqlite.Database,
reader_count: u8,
/// The file's schema version when it was opened, before any migration: 0 for a
/// new file.
schema_version_opened: u31,

/// The most read connections one store opens: as many as fit the design's
/// memory target with the writer's cache (checked below).
pub const reader_count_max = 12;

/// Everything that can stop a store from opening.
pub const Error = migrations.Error || settings.Error;

const Store = @This();

comptime {
    std.debug.assert(reader_count_max >= 1);
    std.debug.assert(reader_count_max <= std.math.maxInt(u8));
    const cache_kib_max = settings.cache_kib_writer + reader_count_max * settings.cache_kib_reader;
    std.debug.assert(cache_kib_max <= settings.memory_kib_max);
}

/// Opens the file at `path` into `store`, making the file if it is missing: the
/// writer first, with its settings, then the migrations, then `reader_count`
/// readers with theirs. The store is built in place, as it holds up to
/// `reader_count_max` + 1 connections. What the operator needs to know about a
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
        .writer = try sqlite.Database.open(path, .read_write_create),
        .readers = undefined,
        .reader_count = 0,
        .schema_version_opened = 0,
    };
    errdefer store.writer.close();

    store.open_writer(diagnostics) catch |open_error| {
        // SQLite's own words, read before the errdefer closes the connection.
        record_sqlite_message(diagnostics, &store.writer, open_error);
        return open_error;
    };

    errdefer store.close_readers();
    for (store.readers[0..reader_count]) |*reader| {
        reader.* = try sqlite.Database.open(path, .read_only);
        store.reader_count += 1;
        settings.apply_reader(reader) catch |reader_error| {
            record_sqlite_message(diagnostics, reader, reader_error);
            return reader_error;
        };
    }
    std.debug.assert(store.reader_count == reader_count);
}

/// Copies SQLite's message from `connection` into `diagnostics`, if `failure`
/// came from SQLite and nothing deeper recorded a reason first. The store's own
/// errors (`SchemaNewer` and the like) leave the connection's message as it was
/// before, so it is not theirs.
fn record_sqlite_message(
    diagnostics: *Diagnostics,
    connection: *const sqlite.Database,
    failure: Error,
) void {
    if (diagnostics.text() != null) return;
    switch (failure) {
        error.Busy,
        error.Constraint,
        error.Full,
        error.CantOpen,
        error.ReadOnly,
        error.Corrupt,
        error.Other,
        => if (connection.message()) |text| diagnostics.record("{s}", .{text}),
        error.SchemaNewer, error.SchemaUnknown, error.CopyExists, error.WalUnavailable => {},
    }
}

/// Checks the writer's file, sets the writer up and migrates the file. A file
/// from a newer binary is refused before anything in it changes, even its
/// journal mode.
fn open_writer(store: *Store, diagnostics: *Diagnostics) Error!void {
    std.debug.assert(store.reader_count == 0);
    store.schema_version_opened = try migrations.schema_version(&store.writer);
    if (store.schema_version_opened > migrations.all.len) return error.SchemaNewer;
    try settings.apply_writer(&store.writer);
    try migrations.migrate(&store.writer, &migrations.all, diagnostics);
    std.debug.assert(!store.writer.in_transaction());
}

/// Closes every connection, the readers first, in the reverse of the order
/// `open` opened them. The writer closes last: the last connection to close
/// moves the WAL into the file and removes the WAL files, which a reader
/// cannot do.
pub fn close(store: *Store) void {
    std.debug.assert(store.reader_count >= 1);
    store.close_readers();
    store.writer.close();
    store.* = undefined;
}

/// Closes the readers that are open, last first.
fn close_readers(store: *Store) void {
    std.debug.assert(store.reader_count <= reader_count_max);
    while (store.reader_count > 0) {
        store.reader_count -= 1;
        store.readers[store.reader_count].close();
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
    const schema_version = try migrations.schema_version(&store.readers[7]);
    try std.testing.expectEqual(migrations.all.len, schema_version);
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
        try std.testing.expectEqual(migrations.all.len, try migrations.schema_version(last));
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
    try directory.dir.writeFile(std.testing.io, .{ .sub_path = "notes.db", .data = &notes });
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
