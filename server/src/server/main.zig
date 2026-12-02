//! The kanban server's entry point: reads the arguments, opens the board's
//! file, and serves it over HTTP on `127.0.0.1` until `SIGTERM` or `SIGINT`
//! stops it (or, with `--check`, exits once the file is ready).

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
    // First, so every thread started later inherits the block. The mask
    // before it is not needed again.
    _ = stop_signals_block();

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

/// Reads the arguments, then opens the board's file and serves it (see
/// `run_open`). Gives the exit code: 0 when a check finds the file ready or a
/// stop signal ends serving, 1 on any failure, which is logged once. After a
/// stop, it logs that the server stopped cleanly: the store is closed then.
/// `allocator` makes the request threads' workers, once.
fn run(io: std.Io, allocator: std.mem.Allocator, arguments: []const [:0]const u8) u8 {
    std.debug.assert(arguments.len <= argument_buffer_count);
    const given = Arguments.parse(arguments) catch {
        log.Logger.err("wrong arguments\n{s}", .{Arguments.usage}, @src());
        return 1;
    };
    std.debug.assert(given.path.len > 0);

    const code = run_open(io, allocator, &given);
    std.debug.assert(code <= 1);
    switch (given.mode) {
        .check => {},
        .serve => if (code == 0) {
            // Serving ends with 0 only on a stop signal.
            log.Logger.info("stopped cleanly", .{}, @src());
        } else {
            // 1: `run_open` logged the failure.
        },
    }
    return code;
}

/// Opens the board's file, migrating it to the newest schema, then serves it
/// (or, for `--check`, closes it). Gives the exit code, as `run` does. The
/// store closes on every path, which folds its log into the file.
fn run_open(io: std.Io, allocator: std.mem.Allocator, given: *const Arguments) u8 {
    std.debug.assert(given.path.len > 0);
    var board: store.Store = undefined;
    var diagnostics: store.Diagnostics = .{};
    board.open(given.path, given.reader_count, &diagnostics) catch |open_error| {
        run_log_open_error(given.path, open_error, diagnostics.text());
        return 1;
    };
    defer board.close();

    // Folds the WAL off the commit path; it stops before the store closes.
    var checkpointer: store.Checkpointer = undefined;
    // `--check` starts it too: opening its connection proves the server can
    // start on the file. Each option is written out, at the settings' values:
    // the bench ties its slow-send threshold to `checkpoint_slow_ms`, so the
    // server must log at that threshold.
    const checkpointer_options: store.Checkpointer.Options = .{
        .pages_trigger = store.settings.wal_pages_trigger,
        .interval_ms = store.settings.checkpoint_interval_ms,
        .slow_ms = store.settings.checkpoint_slow_ms,
    };
    checkpointer.start(io, &board, checkpointer_options) catch |cause| {
        log.Logger.err("cannot start the checkpoint thread on {s}: {t}", .{
            given.path,
            cause,
        }, @src());
        return 1;
    };
    defer checkpointer.stop();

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

/// Serves `board` over HTTP until a stop signal comes, then stops the request
/// threads, so `run` closes the store after the last change. A failure to
/// start is logged, and is 1. The calling thread blocks the stop signals
/// (`stop_signals_block`).
fn run_serve(
    io: std.Io,
    allocator: std.mem.Allocator,
    board: *store.Store,
    serve: *const Arguments.Serve,
) u8 {
    std.debug.assert(serve.port >= api.limits.port_min);
    std.debug.assert(stop_signals_blocked());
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
        .search_limits = serve.search_limits,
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
    // The request threads serve; this one waits for a stop signal. A kill
    // with no signal (`SIGKILL`, a crash) still leaves the file sound: SQLite
    // folds the log at the next start.
    const signal = run_serve_stop_wait();
    log.Logger.info("stopping on {t}", .{signal}, @src());
    return 0;
}

/// The signals that stop the server cleanly: `kill`'s default and Ctrl-C.
const stop_signals = [_]std.posix.SIG{ .TERM, .INT };

comptime {
    std.debug.assert(stop_signals.len >= 1);
    // `SIGKILL` and `SIGSTOP` cannot be blocked or waited on.
    for (stop_signals) |signal| {
        std.debug.assert(signal != .KILL);
        std.debug.assert(signal != .STOP);
    }
}

/// The set of `stop_signals`.
fn stop_signals_set() std.posix.sigset_t {
    var set = std.posix.sigemptyset();
    for (stop_signals) |signal| std.posix.sigaddset(&set, signal);
    for (stop_signals) |signal| std.debug.assert(std.posix.sigismember(&set, signal));
    return set;
}

/// Sets the stop signals to their default action, then blocks them in the
/// calling thread, and so in every thread it starts after: they stay pending
/// until `run_serve_stop_wait` takes one, never ending the process before the
/// store closes. Gives the calling thread's mask from before.
fn stop_signals_block() std.posix.sigset_t {
    // A signal ignored at the start (a background job from a non-interactive
    // `sh` ignores `SIGINT`) is thrown away even when blocked, so `sigwait`
    // would never see it. Blocked, the default action never runs.
    const default: std.posix.Sigaction = .{
        .handler = .{ .handler = std.posix.SIG.DFL },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    for (stop_signals) |signal| std.posix.sigaction(signal, &default, null);
    const set = stop_signals_set();
    var mask_before = std.posix.sigemptyset();
    // `pthread_sigmask` fails only on a bad `how`. It acts on the calling
    // thread alone, where `sigprocmask` is unspecified once threads exist.
    const result = std.c.pthread_sigmask(std.posix.SIG.BLOCK, &set, &mask_before);
    std.debug.assert(result == 0);
    std.debug.assert(stop_signals_blocked());
    return mask_before;
}

/// Whether the calling thread blocks every stop signal.
fn stop_signals_blocked() bool {
    // Blocking the empty set reads the mask and changes nothing.
    const empty = std.posix.sigemptyset();
    var blocked = std.posix.sigemptyset();
    const result = std.c.pthread_sigmask(std.posix.SIG.BLOCK, &empty, &blocked);
    std.debug.assert(result == 0);
    for (stop_signals) |signal| {
        if (std.posix.sigismember(&blocked, signal)) continue;
        return false;
    }
    return true;
}

/// Waits until a stop signal is pending, takes it, and gives it.
fn run_serve_stop_wait() std.posix.SIG {
    std.debug.assert(stop_signals_blocked());
    var set = stop_signals_set();
    var number: c_int = 0;
    // `sigwait` fails only on a set with a signal that cannot be waited on.
    const result = std.c.sigwait(&set, &number);
    std.debug.assert(result == 0);
    const signal: std.posix.SIG = @fromBackingInt(@intCast(number));
    std.debug.assert(std.mem.indexOfScalar(std.posix.SIG, &stop_signals, signal) != null);
    return signal;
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
        error.ForeignKeyBroken => "that migration was undone; find the rows with " ++
            "PRAGMA foreign_key_check on the file and fix or remove them, or report the " ++
            "migration, then move the copy made before it away and start again",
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
    // As `main` does, before anything serves.
    const mask = stop_signals_block();
    defer test_mask_set(&mask);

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

// Each stop signal ends serving with 0, the store's close leaves no log, and
// the server's log says it stopped cleanly after the close. The signal goes
// to this thread alone, once the server answers a connect. A `run` that fails
// before it listens fails the test, not the test binary, and the test prints
// the log it caught. A panic in `run` or in the stopper goes to that log too:
// the abort skips the cleanup, so the log stays in the temporary directory.
test "a stop signal stops the server, which closes the store and says so" {
    const mask = stop_signals_block();
    defer test_mask_set(&mask);

    const io = std.testing.io;
    for (stop_signals) |signal| {
        var directory = sqlite.testing.temporary_directory();
        defer directory.cleanup();

        var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
        var port_buffer: [8]u8 = undefined;
        const port_number = try api.Server.port_free(io);
        const port = try std.fmt.bufPrintSentinel(&port_buffer, "{d}", .{port_number}, 0);

        const config: std.Thread.SpawnConfig = .{
            .stack_size = 256 * 1024,
            .allocator = null,
        };
        var run_returned: std.atomic.Value(bool) = .init(false);
        const stopper = try std.Thread.spawn(config, test_stop_send, .{
            io,
            port_number,
            std.c.pthread_self(),
            signal,
            &run_returned,
        });
        defer stopper.join();
        // Before the join, so a stopper still waiting for a listener returns.
        defer run_returned.store(true, .release);

        const log_file = try directory.dir.createFile(io, "server.log", .{});
        defer log_file.close(io);

        const serve = &.{ "--db", path, "--port", port };
        // `run` returns no error, so nothing skips the restore.
        const stderr_before = try test_stderr_send(log_file);
        const code = run(io, std.testing.allocator, serve);
        try test_stderr_restore(stderr_before);

        const text = try directory.dir.readFileAlloc(
            io,
            "server.log",
            std.testing.allocator,
            .limited(64 * 1024),
        );
        defer std.testing.allocator.free(text);

        if (code != 0) std.debug.print("{s}", .{text});
        try std.testing.expectEqual(0, code);
        const closed = directory.dir.statFile(io, "board.db-wal", .{ .follow_symlinks = true });
        try std.testing.expectError(error.FileNotFound, closed);

        const stopping = std.mem.indexOf(u8, text, "stopping on ") orelse {
            return error.TestUnexpectedResult;
        };
        try std.testing.expect(std.mem.indexOfPos(u8, text, stopping, "stopped cleanly") != null);
    }
}

/// Sends standard error (descriptor 2), which the log writes, to `file`, and
/// gives a copy of the descriptor it had, for `test_stderr_restore`. Fails
/// when the process has no free descriptor.
fn test_stderr_send(file: std.Io.File) !std.posix.fd_t {
    std.debug.assert(file.handle >= 0);
    const stderr = std.Io.File.stderr().handle;
    const before = std.c.dup(stderr);
    if (before < 0) return error.Unexpected;
    // This path already fails, and `before` is a copy `dup` just gave, so a
    // failed close changes nothing the test needs.
    errdefer _ = std.c.close(before);

    const result = std.c.dup2(file.handle, stderr);
    if (result < 0) return error.Unexpected;
    std.debug.assert(result == stderr);
    std.debug.assert(before != stderr);
    return before;
}

/// Gives standard error back the descriptor `test_stderr_send` copied, and
/// closes the copy.
fn test_stderr_restore(before: std.posix.fd_t) !void {
    std.debug.assert(before >= 0);
    const stderr = std.Io.File.stderr().handle;
    const result = std.c.dup2(before, stderr);
    // The copy closes whether or not the restore worked, so it never leaks.
    const closed = std.c.close(before);
    if (result < 0) return error.Unexpected;
    std.debug.assert(result == stderr);
    if (closed != 0) return error.Unexpected;
}

/// Gives the calling thread `mask` back, so a test leaves the stop signals
/// as it found them: a `timeout` can still end a hung test binary.
fn test_mask_set(mask: *const std.posix.sigset_t) void {
    // The test blocked them with `stop_signals_block`, which gave `mask`.
    std.debug.assert(stop_signals_blocked());
    // A stop signal sent after `run` returned is still pending; unblocked, it
    // would end the test binary. Each is taken first.
    var pending = std.posix.sigemptyset();
    // `sigpending` fails only on a bad address.
    const pending_result = sigpending(&pending);
    std.debug.assert(pending_result == 0);
    for (stop_signals) |signal| {
        if (!std.posix.sigismember(&pending, signal)) continue;
        var set = std.posix.sigemptyset();
        std.posix.sigaddset(&set, signal);
        var number: c_int = 0;
        // It is pending, so `sigwait` takes it at once.
        const wait_result = std.c.sigwait(&set, &number);
        std.debug.assert(wait_result == 0);
        std.debug.assert(number == @backingInt(signal));
    }
    var mask_now = std.posix.sigemptyset();
    const result = std.c.pthread_sigmask(std.posix.SIG.SETMASK, mask, &mask_now);
    std.debug.assert(result == 0);
}

/// `std.c` does not declare it.
extern "c" fn sigpending(set: *std.posix.sigset_t) c_int;

/// Sends `signal` to `thread` once the server on `port` takes a connect; the
/// connect closes at once, so no request thread waits on it. Returns without
/// a signal once `run_returned` is set: `run` failed before it listened, and
/// the test fails on its exit code.
fn test_stop_send(
    io: std.Io,
    port: u16,
    thread: std.c.pthread_t,
    signal: std.posix.SIG,
    run_returned: *const std.atomic.Value(bool),
) void {
    std.debug.assert(port >= 1);
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    // At most 10 s for the server to open and listen.
    for (0..1000) |_| {
        if (run_returned.load(.acquire)) return;
        const options: std.Io.net.IpAddress.ConnectOptions = .{
            .mode = .stream,
            .protocol = .tcp,
            .timeout = .none,
        };
        if (address.connect(io, options)) |stream| {
            stream.close(io);
            break;
        } else |_| {
            // Nothing cancels this thread, so the sleep cannot fail.
            io.sleep(.fromMilliseconds(10), .awake) catch unreachable;
        }
    } else {
        if (run_returned.load(.acquire)) return;
        // `run` neither listens nor returns: the test would hang.
        @panic("the server did not listen within 10 s");
    }
    const result = std.c.pthread_kill(thread, signal);
    std.debug.assert(result == 0);
}
