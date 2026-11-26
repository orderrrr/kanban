//! The real server binary, run by the bench on one of its files and a free
//! port: its start-up time, and its peak memory when it stops.

const std = @import("std");
const log = @import("log");
const api = @import("api");
const sqlite = @import("sqlite");
const seed = @import("seed.zig");
const targets = @import("targets.zig");
const Client = @import("Client.zig");
const Histogram = @import("Histogram.zig");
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
    start_up_wait_microseconds: u64 = start_up_wait_microseconds_default,
};
/// The bench's wait for a started server: far past the start-up target.
const start_up_wait_microseconds_default: u64 = 60 * std.time.us_per_s;
/// The pause between two tries while the server starts.
const try_pause_milliseconds: u32 = 1;
/// The longest one try waits for an answer, so a server that takes the
/// connection and says nothing cannot stop the wait's limit.
const try_read_seconds: u16 = 1;
/// The digits of the largest port.
const port_digits_max: u32 = 5;
/// What the bench asks for to see that the server answers: the top level.
const request: Client.Request = .{ .method = .GET, .target = "/api/levels/top" };
/// The start of an answer that succeeded.
const answer_ok = "HTTP/1.1 200 ";

comptime {
    std.debug.assert(start_up_wait_microseconds_default > targets.start_up_microseconds_max);
    const port_max = std.math.maxInt(u16);
    std.debug.assert(std.fmt.comptimePrint("{d}", .{port_max}).len == port_digits_max);
    // The wait is timed in a `u32` of microseconds, which never saturates
    // within it, so the wait always ends.
    std.debug.assert(start_up_wait_microseconds_default < std.math.maxInt(u32));
}

const ServerProcess = @This();

/// Starts the binary on the file and a free port, into `server`, and waits
/// until it answers the top level. `StartTimeout` after the wait's limit, and
/// `StartRefused` for an answer that is not `200`; the server is stopped then.
pub fn start(server: *ServerProcess, io: std.Io, options: Options) !void {
    std.debug.assert(options.server_path.len >= 1);
    std.debug.assert(options.database_path.len >= 1);
    std.debug.assert(options.start_up_wait_microseconds >= 1);
    std.debug.assert(options.start_up_wait_microseconds < std.math.maxInt(u32));
    const port = try api.Server.port_free(io);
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
    errdefer child_abort(&child, io);
    while (Histogram.microseconds_since(io, started_at) < options.start_up_wait_microseconds) {
        if (try top_answers(io, port)) {
            const start_up_microseconds = Histogram.microseconds_since(io, started_at);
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
/// When the signal or the wait fails, it tries to end and collect the
/// process, and logs a kill or a wait that fails then.
pub fn stop(server: *ServerProcess, io: std.Io) !u64 {
    const pid = server.child.id.?;
    std.debug.assert(pid > 0);
    switch (std.posix.errno(std.posix.system.kill(pid, .TERM))) {
        // Gone already (it exited on its own): the wait still collects it.
        .SUCCESS, .SRCH => {},
        else => {
            child_abort(&server.child, io);
            return error.StopFailed;
        },
    }
    const term = server.child.wait(io) catch |wait_error| {
        // A failed wait has already cleared `child.id` (the standard
        // library's cleanup runs on every return), so `child_abort` could
        // not reach it: end and collect it by the pid held here.
        pid_abort(pid);
        return wait_error;
    };
    if (!term.success()) return error.StopUnclean;
    const memory_bytes = server.child.resource_usage_statistics.getMaxRss() orelse {
        return error.MemoryUnknown;
    };
    std.debug.assert(memory_bytes >= 1);
    server.* = undefined;
    return memory_bytes;
}

/// Ends the started server on an error path and collects it, as
/// `child_abort` does. After a failed `stop`, which tried that already, it
/// does nothing, unless that stop's `SIGTERM` and the `SIGKILL` after it both
/// failed: then `child.id` is still set, and it sends `SIGKILL` again. A
/// `stop` that succeeds leaves `server` undefined, so no errdefer may reach
/// it then.
pub fn abort(server: *ServerProcess, io: std.Io) void {
    // Set by `start`, so a `server` that never started cannot get here.
    std.debug.assert(server.port >= 1);
    std.debug.assert(server.start_up_microseconds >= 1);
    child_abort(&server.child, io);
}

/// Ends `child` on an error path and collects it. `SIGKILL`, not the
/// `SIGTERM` of `Child.kill`: the server blocks `SIGTERM` until it serves, so
/// a server stuck in start-up would make that wait never end. Does nothing
/// after the child was collected. A failure is logged, as the error path
/// already returns the error that brought it here. It takes the child, not
/// the server: `start` ends the child before `server` is set.
fn child_abort(child: *std.process.Child, io: std.Io) void {
    const pid = child.id orelse return;
    std.debug.assert(pid > 0);
    if (!pid_kill(pid)) return;
    _ = child.wait(io) catch |wait_error| {
        // The failed wait cleared `child.id`, as in `stop`: collect the
        // killed process by its pid.
        log.Logger.err("server {d}: wait failed: {t}", .{ pid, wait_error }, @src());
        pid_collect(pid);
        return;
    };
    std.debug.assert(child.id == null);
}

/// Ends and collects the process `pid` when its `Child` can no longer do it
/// (a failed wait cleared `child.id`). A failure is logged, as the error path
/// already returns the error that brought it here.
fn pid_abort(pid: std.posix.pid_t) void {
    std.debug.assert(pid > 0);
    if (!pid_kill(pid)) return;
    pid_collect(pid);
}

/// Waits for the killed process `pid` to end and collects it. A failure is
/// logged. No test reaches it: only a failed `Child.wait` does.
fn pid_collect(pid: std.posix.pid_t) void {
    std.debug.assert(pid > 0);
    var status: c_int = 0;
    // Not bounded by a count: each pass that does not return was broken by
    // a signal, and the process is already killed, so the wait ends.
    while (true) {
        const result = std.posix.system.waitpid(pid, &status, 0);
        switch (std.posix.errno(result)) {
            .SUCCESS => {
                std.debug.assert(result == pid);
                return;
            },
            // A signal broke the wait: wait again.
            .INTR => continue,
            else => |wait_errno| {
                log.Logger.err("server {d}: waitpid failed: {t}", .{ pid, wait_errno }, @src());
                return;
            },
        }
    }
}

/// Sends `SIGKILL` to `pid`, and whether a wait can then collect it: also
/// when it is gone already (it exited on its own). A failure is logged.
fn pid_kill(pid: std.posix.pid_t) bool {
    std.debug.assert(pid > 0);
    switch (std.posix.errno(std.posix.system.kill(pid, .KILL))) {
        .SUCCESS, .SRCH => return true,
        else => |kill_errno| {
            log.Logger.err("server {d}: SIGKILL failed: {t}", .{ pid, kill_errno }, @src());
            return false;
        },
    }
}

/// Whether the server on `port` answers the top level with `200`: false
/// while it does not yet listen, or gives no answer within a try's wait;
/// `StartRefused` for any other answer.
fn top_answers(io: std.Io, port: u16) !bool {
    std.debug.assert(port >= 1);
    const connection: Client.Connection = .{ .port = port, .read_wait_seconds = try_read_seconds };
    const stream = Client.request_open(io, connection, &request) catch |open_error| {
        switch (open_error) {
            error.ConnectionRefused => return false, // Not listening yet.
            else => return open_error,
        }
    };
    defer stream.close(io);
    const handle = stream.socket.handle;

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

    const wait_microseconds: u64 = 200 * std.time.us_per_ms;
    const started_at = std.Io.Clock.awake.now(io);
    var server: ServerProcess = undefined;
    try std.testing.expectError(error.StartTimeout, server.start(io, .{
        .server_path = path,
        .database_path = "board.db",
        .start_up_wait_microseconds = wait_microseconds,
    }));
    // The wait, its last try, and the abort, with room for a loaded machine.
    try std.testing.expect(Histogram.microseconds_since(io, started_at) < 10 * std.time.us_per_s);
}
