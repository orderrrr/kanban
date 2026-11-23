//! The kanban server's entry point: reads the arguments and opens the board's
//! file. It serves no requests yet.

const std = @import("std");
const sqlite = @import("sqlite");
const store = @import("store");
const log = @import("log");
const Arguments = @import("Arguments.zig");

/// The argument buffer holds one more than `parse` reads, so that too many
/// arguments still reach it and are refused there with the usage text.
const argument_buffer_count = Arguments.argument_count_max + 1;

comptime {
    std.debug.assert(argument_buffer_count <= std.math.maxInt(u8));
}

/// Reads the arguments after the program's name, then opens the board. On
/// macOS and Linux the arguments need no allocator.
pub fn main(init: std.process.Init.Minimal) u8 {
    var iterator = init.args.iterate();
    defer iterator.deinit();

    // A parent process may start this one with no program name at all; then
    // there is nothing to skip, and `parse` sees no arguments.
    _ = iterator.skip();
    var buffer: [argument_buffer_count][:0]const u8 = undefined;
    var count: u8 = 0;
    while (iterator.next()) |argument| {
        if (count == buffer.len) break;
        buffer[count] = argument;
        count += 1;
    }
    std.debug.assert(count <= buffer.len);
    return run(buffer[0..count]);
}

/// Opens the board's file, migrating it to the newest schema, and closes it.
/// Gives the exit code: 0 when the file is ready, 1 on any failure, which is
/// logged once here.
fn run(arguments: []const [:0]const u8) u8 {
    std.debug.assert(arguments.len <= argument_buffer_count);
    const given = Arguments.parse(arguments) catch {
        log.Logger.err("wrong arguments\n{s}", .{Arguments.usage}, @src());
        return 1;
    };
    std.debug.assert(given.path.len > 0);

    var board: store.Store = undefined;
    var diagnostics: store.Diagnostics = .{};
    board.open(given.path, given.reader_count, &diagnostics) catch |open_error| {
        run_log_open_error(given.path, open_error, diagnostics.text());
        return 1;
    };
    defer board.close();

    const writer = &board.writer.database;
    const schema_version = store.migrations.schema_version(writer) catch |version_error| {
        log.Logger.err("cannot read the schema version of {s}: {t}", .{
            given.path,
            version_error,
        }, @src());
        return 1;
    };
    // `open` migrated the file to the newest schema.
    std.debug.assert(schema_version == store.migrations.all.len);
    // A new file is said plainly, so a mistyped `--db` is seen at once.
    const opened = if (board.schema_version_opened == 0) "made a new board" else opened: {
        if (board.schema_version_opened < schema_version) break :opened "migrated";
        std.debug.assert(board.schema_version_opened == schema_version);
        break :opened "opened";
    };
    log.Logger.info("{s} is ready ({s}): schema version {d}, {d} readers, SQLite {s}", .{
        given.path,
        opened,
        schema_version,
        given.reader_count,
        sqlite.Database.linked_version(),
    }, @src());
    return 0;
}

/// Says why the store did not open, what the store found (`found`, if any), and
/// what the operator can do about it.
fn run_log_open_error(path: [:0]const u8, open_error: store.Store.Error, found: ?[]const u8) void {
    std.debug.assert(path.len > 0);
    const advice: ?[]const u8 = switch (open_error) {
        error.CopyExists => "move that copy away and start again",
        error.SchemaNewer => std.fmt.comptimePrint(
            "its schema version is above this server's ({d}); use a newer server",
            .{store.migrations.all.len},
        ),
        error.SchemaUnknown => "its schema version is not one this server writes; " ++
            "check what else writes to the file",
        error.NotABoard => "check the --db path",
        else => null,
    };
    if (found) |text| std.debug.assert(text.len > 0);
    log.Logger.err("cannot open {s}: {t}{s}{s}{s}{s}", .{
        path,
        open_error,
        if (found) |_| ": " else "",
        found orelse "",
        if (advice) |_| "; " else "",
        advice orelse "",
    }, @src());
}

test "the server migrates a new file and succeeds" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    try std.testing.expectEqual(0, run(&.{ "--db", path }));

    var database = try sqlite.Database.open(path, .read_only);
    defer database.close();

    const schema_version = try store.migrations.schema_version(&database);
    try std.testing.expectEqual(store.migrations.all.len, schema_version);
}

test "the server fails on wrong arguments" {
    try std.testing.expectEqual(1, run(&.{"--port"}));
}

test "the server fails on a file from a newer binary" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    {
        var newer = try sqlite.Database.open(path, .read_write_create);
        defer newer.close();

        try newer.exec("PRAGMA user_version = 99");
    }

    try std.testing.expectEqual(1, run(&.{ "--db", path }));
}

test "the server fails on a file another program made" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "notes.db");
    {
        var other = try sqlite.Database.open(path, .read_write_create);
        defer other.close();

        try other.exec("CREATE TABLE note (text TEXT)");
    }

    try std.testing.expectEqual(1, run(&.{ "--db", path }));
}
