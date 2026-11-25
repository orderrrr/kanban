//! The kanban server's entry point: reads the arguments, opens the board's
//! file, and serves it over HTTP on `127.0.0.1` until it is killed (or, with
//! `--check`, exits once the file is ready).

const std = @import("std");
const sqlite = @import("sqlite");
const store = @import("store");
const log = @import("log");
const api = @import("api");
const mcp = @import("mcp");
const Arguments = @import("Arguments.zig");

/// The argument buffer holds one more than `parse` reads, so that too many
/// arguments still reach it and are refused there with the usage text.
const argument_buffer_count = Arguments.argument_count_max + 1;

comptime {
    std.debug.assert(argument_buffer_count <= std.math.maxInt(u8));
}

/// Reads the arguments after the program's name, then opens the board and
/// serves it (see `run`). On macOS and Linux the arguments need no allocator.
pub fn main(init: std.process.Init) u8 {
    var iterator = init.minimal.args.iterate();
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
    // The workers, made once at start-up, live as long as the process.
    return run(init.io, init.arena.allocator(), buffer[0..count]);
}

/// Opens the board's file, migrating it to the newest schema, then serves it
/// (or, for `--check`, closes it). Gives the exit code: 0 when a check finds
/// the file ready, 1 on any failure, which is logged once here; serving runs
/// until the process is killed. `allocator` makes the request threads'
/// workers, once.
fn run(io: std.Io, allocator: std.mem.Allocator, arguments: []const [:0]const u8) u8 {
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
    return switch (given.mode) {
        .check => 0,
        .serve => |*serve| run_serve(io, allocator, &board, serve),
    };
}

/// Serves `board` over HTTP until the process is killed. SQLite's WAL keeps
/// the file sound when it is. A failure to start is logged, and is 1.
fn run_serve(
    io: std.Io,
    allocator: std.mem.Allocator,
    board: *store.Store,
    serve: *const Arguments.Serve,
) u8 {
    std.debug.assert(serve.port >= api.limits.port_min);
    const web: ?std.Io.Dir = if (serve.web) |path| web: {
        const options: std.Io.Dir.OpenOptions = .{
            .access_sub_paths = true,
            .iterate = false,
            .follow_symlinks = true,
        };
        break :web std.Io.Dir.cwd().openDir(io, path, options) catch |cause| {
            log.Logger.err("cannot open the web build {s}: {t}", .{ path, cause }, @src());
            return 1;
        };
    } else null;
    defer if (web) |directory| directory.close(io);

    const workers = allocator.alloc(api.Worker, board.reader_count) catch |cause| {
        log.Logger.err("cannot make the request threads' memory: {t}", .{cause}, @src());
        return 1;
    };
    defer allocator.free(workers);

    std.debug.assert(workers.len == board.reader_count);
    if (serve.web == null) std.debug.assert(web == null);

    var server: api.Server = undefined;
    server.start(&.{
        .store = board,
        .port = serve.port,
        .web = web,
        .mcp = mcp.handle,
        .io = io,
        .clock = store.time.clock_real,
        .workers = workers,
    }) catch |cause| {
        log.Logger.err("cannot start serving on 127.0.0.1:{d}: {t}", .{
            serve.port,
            cause,
        }, @src());
        return 1;
    };
    defer server.stop();

    log.Logger.info("listening on http://127.0.0.1:{d}{s}", .{
        server.port(),
        if (web == null) " (no web build: --web)" else "",
    }, @src());
    log.Logger.info("MCP at http://127.0.0.1:{d}/mcp", .{server.port()}, @src());
    // The request threads serve; this one waits until the process is killed.
    // Nothing cancels it today; if something did, the server would stop.
    while (true) io.sleep(.fromSeconds(3600), .awake) catch break;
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
        error.SchemaUnknown => "its schema version or migration history is not one " ++
            "this server writes; check what else writes to the file",
        error.NotABoard => "check the --db path",
        error.MigrationChanged => "put that migration file back as it was when it ran, " ++
            "and make the change in a new migration",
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

test "a changed migration stops the server with exit code 1" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    const check = &.{ "--db", path, "--check" };
    try std.testing.expectEqual(0, run(std.testing.io, std.testing.allocator, check));
    {
        var database = try sqlite.Database.open(path, .read_write_create);
        defer database.close();

        // As if migration 1's file had changed since it ran: a checksum as long
        // as a real one, and not one any SQL has.
        const zeros = "0000000000000000000000000000000000000000000000000000000000000000";
        try database.exec("UPDATE schema_migrations SET checksum = '" ++ zeros ++
            "' WHERE number = 1");
    }
    try std.testing.expectEqual(1, run(std.testing.io, std.testing.allocator, check));
}

test "a check migrates a new file and succeeds" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    const check = &.{ "--db", path, "--check" };
    try std.testing.expectEqual(0, run(std.testing.io, std.testing.allocator, check));

    var database = try sqlite.Database.open(path, .read_only);
    defer database.close();

    const schema_version = try store.migrations.schema_version(&database);
    try std.testing.expectEqual(store.migrations.all.len, schema_version);
}

test "the server fails on wrong arguments" {
    try std.testing.expectEqual(1, run(std.testing.io, std.testing.allocator, &.{"--port"}));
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

    try std.testing.expectEqual(1, run(std.testing.io, std.testing.allocator, &.{ "--db", path }));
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

    try std.testing.expectEqual(1, run(std.testing.io, std.testing.allocator, &.{ "--db", path }));
}

// Serving fails before it listens when the web build is not there, and when
// another server holds the port (each reason is logged).
test "the server fails to serve without its web build or its port" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    const missing = &.{ "--db", path, "--port", "4180", "--web", "no/such/build" };
    try std.testing.expectEqual(1, run(io, allocator, missing));

    // Another program holds the port with `SO_REUSEPORT`, as `std.Io.net`
    // listens: a server that set it too would share the port.
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var taken = try address.listen(io, .{
        .kernel_backlog = 1,
        .reuse_address = true,
        .mode = .stream,
        .protocol = .tcp,
    });
    defer taken.deinit(io);

    var port_buffer: [8]u8 = undefined;
    const taken_port = taken.socket.address.getPort();
    const port = try std.fmt.bufPrintSentinel(&port_buffer, "{d}", .{taken_port}, 0);
    try std.testing.expectEqual(1, run(io, allocator, &.{ "--db", path, "--port", port }));
}
