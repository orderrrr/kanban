//! The real server binary, run by the bench on one of its files and a free
//! port: its start-up time, and its peak memory when it stops.

const std = @import("std");
const log = @import("log");
const api = @import("api");
const sqlite = @import("sqlite");
const seed = @import("seed.zig");
const targets = @import("targets.zig");
const Client = @import("Client.zig");
const bench_options = @import("bench_options");

child: std.process.Child,
port: u16,
/// From just before the spawn until the top level first answers `200`.
start_up_microseconds: u64,

/// Which binary to start, on which file. Named, so the two paths cannot be
/// swapped.
pub const Options = struct {
    server_path: []const u8,
    /// The board file, the server's `--db`.
    database_path: []const u8,
    /// The longest the bench waits for the started server to answer: far
    /// past the start-up target, so a slow start is measured, not cut short.
    /// A server that exits at once also ends in this wait; its log gives the
    /// cause. Only a test sets it shorter, to see a start that times out.
    start_up_wait_microseconds: u64 = 60 * std.time.us_per_s,
};
/// The pause between two tries while the server starts.
const try_pause_milliseconds: u32 = 1;
/// The longest one try waits for an answer, so a server that takes the
/// connection and says nothing cannot stop the wait's limit.
const try_read_seconds: u16 = 1;
/// The digits of the largest port.
const port_digits_max: u32 = 5;
/// What the bench asks for to see that the server answers: the top level. The
/// server answers only a Host that names its own port.
const request_format = "GET /api/levels/top HTTP/1.1\r\nHost: localhost:{d}\r\n" ++
    "Connection: close\r\n\r\n";
/// The longest request: the format with the longest port in place of "{d}".
const request_bytes_max: u32 = request_format.len - "{d}".len + port_digits_max;
/// The start of an answer that succeeded.
const answer_ok = "HTTP/1.1 200 ";

comptime {
    const options_default: Options = .{ .server_path = "", .database_path = "" };
    std.debug.assert(
        options_default.start_up_wait_microseconds > targets.start_up_microseconds_max,
    );
    const port_max = std.math.maxInt(u16);
    std.debug.assert(std.fmt.comptimePrint("{d}", .{port_max}).len == port_digits_max);
    std.debug.assert(
        std.fmt.comptimePrint(request_format, .{port_max}).len == request_bytes_max,
    );
}

const ServerProcess = @This();

/// Starts the binary on the file and a free port, into `server`, and waits
/// until it answers the top level. `StartTimeout` after the wait's limit, and
/// `StartRefused` for an answer that is not `200`; the server is stopped then.
pub fn start(server: *ServerProcess, io: std.Io, options: Options) !void {
    std.debug.assert(options.server_path.len >= 1);
    std.debug.assert(options.database_path.len >= 1);
    std.debug.assert(options.start_up_wait_microseconds >= 1);
    const port = try port_free(io);
    var port_buffer: [port_digits_max]u8 = undefined;
    // The buffer holds the largest port (comptime above).
    const port_text = std.fmt.bufPrint(&port_buffer, "{d}", .{port}) catch unreachable;
    const started_at = std.Io.Clock.awake.now(io);
    var child = try std.process.spawn(io, .{
        .exe = .detect,
        .argv = &.{ options.server_path, "--db", options.database_path, "--port", port_text },
        .cwd = .inherit,
        .environ_map = null,
        .expand_arg0 = .no_expand,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .inherit,
        .request_resource_usage_statistics = true,
        .pgid = null,
    });
    errdefer abort(&child, io);
    while (microseconds_since(io, started_at) < options.start_up_wait_microseconds) {
        if (try top_answers(io, port)) {
            const start_up_microseconds = microseconds_since(io, started_at);
            std.debug.assert(start_up_microseconds >= 1);
            server.* = .{
                .child = child,
                .port = port,
                .start_up_microseconds = start_up_microseconds,
            };
            return;
        }
        try io.sleep(.fromMilliseconds(try_pause_milliseconds), .awake);
    }
    return error.StartTimeout;
}

/// Stops the server and gives its peak memory in bytes. On `SIGTERM` it
/// closes its store and exits 0; any other end is `error.StopUnclean`, so
/// every bench run checks the clean stop of a real process. The wait collects
/// its resource use (`Child.kill` waits without it).
/// The process is always ended and collected, even when the stop fails.
pub fn stop(server: *ServerProcess, io: std.Io) !u64 {
    const pid = server.child.id.?;
    std.debug.assert(pid > 0);
    switch (std.posix.errno(std.posix.system.kill(pid, .TERM))) {
        // Gone already (it exited on its own): the wait still collects it.
        .SUCCESS, .SRCH => {},
        else => {
            abort(&server.child, io);
            return error.StopFailed;
        },
    }
    const term = try server.child.wait(io);
    if (!term.success()) return error.StopUnclean;
    const memory_bytes = server.child.resource_usage_statistics.getMaxRss() orelse {
        return error.MemoryUnknown;
    };
    std.debug.assert(memory_bytes >= 1);
    server.* = undefined;
    return memory_bytes;
}

/// Ends `child` on an error path and collects it. `SIGKILL`, not the
/// `SIGTERM` of `Child.kill`: the server blocks `SIGTERM` until it serves, so
/// a server stuck in start-up would make that wait never end. Does nothing
/// after the child was collected. A failure is logged, as the error path
/// already returns the error that brought it here.
pub fn abort(child: *std.process.Child, io: std.Io) void {
    const pid = child.id orelse return;
    std.debug.assert(pid > 0);
    switch (std.posix.errno(std.posix.system.kill(pid, .KILL))) {
        // Gone already (it exited on its own): the wait still collects it.
        .SUCCESS, .SRCH => {},
        else => |kill_errno| {
            log.Logger.err("server {d}: SIGKILL failed: {t}", .{ pid, kill_errno }, @src());
            return;
        },
    }
    _ = child.wait(io) catch |wait_error| {
        log.Logger.err("server {d}: wait failed: {t}", .{ pid, wait_error }, @src());
        return;
    };
    std.debug.assert(child.id == null);
}

/// The microseconds from `from` until now.
fn microseconds_since(io: std.Io, from: std.Io.Timestamp) u64 {
    const microseconds = from.durationTo(std.Io.Clock.awake.now(io)).toMicroseconds();
    std.debug.assert(microseconds >= 0);
    return @intCast(microseconds);
}

/// A port no one listens on now: the system's pick for a listener that is
/// then closed, opened as the server opens its own. Another process could
/// take it before the server does; the start then times out.
fn port_free(io: std.Io) !u16 {
    var listener = try api.Server.listener_open(0);
    defer listener.deinit(io);

    const port = listener.socket.address.getPort();
    std.debug.assert(port >= 1);
    return port;
}

/// Whether the server on `port` answers the top level with `200`: false
/// while it does not yet listen, or gives no answer within a try's wait;
/// `StartRefused` for any other answer.
fn top_answers(io: std.Io, port: u16) !bool {
    std.debug.assert(port >= 1);
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    // A connect on loopback is taken or refused at once, never left waiting.
    const stream = address.connect(io, .{
        .mode = .stream,
        .protocol = .tcp,
        .timeout = .none,
    }) catch |connect_error| switch (connect_error) {
        error.ConnectionRefused => return false,
        else => return connect_error,
    };
    defer stream.close(io);
    try Client.read_timeout_set(stream, try_read_seconds);
    const handle = stream.socket.handle;

    var request_buffer: [request_bytes_max]u8 = undefined;
    // The buffer holds the request with the largest port (comptime above).
    const request = std.fmt.bufPrint(&request_buffer, request_format, .{port}) catch unreachable;
    var write_buffer: [request_bytes_max]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);
    try writer.interface.writeAll(request);
    try writer.interface.flush();

    var head: [answer_ok.len]u8 = undefined;
    var head_bytes: u32 = 0;
    while (head_bytes < head.len) {
        const count = std.posix.read(handle, head[head_bytes..]) catch |read_error| {
            switch (read_error) {
                error.WouldBlock => return false, // No answer within the try.
                else => return read_error,
            }
        };
        // Closed with no answer: the server is not ready yet.
        if (count == 0) return false;
        head_bytes += @intCast(count);
    }
    std.debug.assert(head_bytes == head.len);
    if (!std.mem.eql(u8, &head, answer_ok)) return error.StartRefused;
    return true;
}

// A small one-level board served by the binary this build made: it answers
// the top level, and when it stops its peak memory is counted and under the
// target. It is stopped before anything is checked, so a failed check never
// leaves it running.
test "the server starts on a small file, answers, and stops with its peak memory" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    try seed.write_one_level(path, 3);

    var server: ServerProcess = undefined;
    try server.start(std.testing.io, .{
        .server_path = bench_options.server_path,
        .database_path = path,
    });
    const port = server.port;
    const memory_bytes = try server.stop(std.testing.io);
    try std.testing.expect(port >= 1);
    try std.testing.expect(memory_bytes <= targets.memory_bytes_max);
}

// A binary that is not there cannot start.
test "a server binary that is not there does not start" {
    var server: ServerProcess = undefined;
    try std.testing.expectError(error.FileNotFound, server.start(std.testing.io, .{
        .server_path = "no/such/server",
        .database_path = "board.db",
    }));
}

// A binary that ignores `SIGTERM` and never answers, as a server stuck in
// start-up does: the start times out after its short wait, and returns at
// all only because the abort's `SIGKILL` ends the process and its wait
// collects it. A `SIGTERM` would leave that wait blocked for ten minutes.
test "a server that never answers times out and is ended" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    const io = std.testing.io;
    // `exec` keeps the ignored `SIGTERM` and the shell's process.
    try directory.dir.writeFile(io, .{
        .sub_path = "server.sh",
        .data = "#!/bin/sh\ntrap '' TERM\nexec /bin/sleep 600\n",
        .flags = .{ .permissions = .executable_file },
    });
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "server.sh");

    const wait_microseconds = 200 * std.time.us_per_ms;
    const started_at = std.Io.Clock.awake.now(io);
    var server: ServerProcess = undefined;
    try std.testing.expectError(error.StartTimeout, server.start(io, .{
        .server_path = path,
        .database_path = "board.db",
        .start_up_wait_microseconds = wait_microseconds,
    }));
    // The wait, its last try, and the abort, with room for a loaded machine.
    try std.testing.expect(microseconds_since(io, started_at) < 10 * std.time.us_per_s);
}
