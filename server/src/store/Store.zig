//! The board's file, open: one connection that writes and a fixed set that
//! only read.

const std = @import("std");
const sqlite = @import("sqlite");
const migrations = @import("migrations.zig");
const settings = @import("settings.zig");

writer: sqlite.Database,
/// Only the first `reader_count` are open. The array has a fixed size, so the
/// store needs no allocator.
readers: [reader_count_max]sqlite.Database,
reader_count: u8,

/// The most read connections one store opens. Each reader keeps up to 16 MiB of
/// cache and the writer 64 MiB (`settings.zig`), so 12 readers and the writer
/// use at most 256 MiB, the design's memory target for the whole server.
pub const reader_count_max = 12;

/// Everything that can stop a store from opening.
pub const Error = migrations.Error || settings.Error;

const Store = @This();

comptime {
    std.debug.assert(reader_count_max >= 1);
    std.debug.assert(reader_count_max <= std.math.maxInt(u8));
}

/// Opens the file at `path` into `store`, making the file if it is missing: the
/// writer first, with its settings, then the migrations, then `reader_count`
/// readers with theirs. The store is built in place, as it holds 65 connections.
pub fn open(store: *Store, path: [:0]const u8, reader_count: u8) Error!void {
    std.debug.assert(path.len > 0);
    std.debug.assert(reader_count >= 1);
    std.debug.assert(reader_count <= reader_count_max);

    store.* = .{
        .writer = try sqlite.Database.open(path, .read_write_create),
        .readers = undefined,
        .reader_count = 0,
    };
    errdefer store.writer.close();

    try settings.apply_writer(&store.writer);
    try migrations.migrate(&store.writer, &migrations.all);
    errdefer store.close_readers();

    for (store.readers[0..reader_count]) |*reader| {
        reader.* = try sqlite.Database.open(path, .read_only);
        store.reader_count += 1;
        try settings.apply_reader(reader);
    }
    std.debug.assert(store.reader_count == reader_count);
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
    try store.open(path, 8);
    defer store.close();

    try std.testing.expectEqual(8, store.reader_count);
    try std.testing.expectEqual(migrations.all.len, try migrations.version(&store.readers[7]));
}

test "a store opens with one reader and with the most readers" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    for ([_]u8{ 1, reader_count_max }) |reader_count| {
        var store: Store = undefined;
        try store.open(path, reader_count);
        defer store.close();

        try std.testing.expectEqual(reader_count, store.reader_count);
        const last = &store.readers[reader_count - 1];
        try std.testing.expectEqual(migrations.all.len, try migrations.version(last));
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

        try newer.exec("PRAGMA user_version = 99");
    }

    var store: Store = undefined;
    try std.testing.expectError(error.SchemaNewer, store.open(path, 8));
}
