//! MCP over a real socket: a running `api.Server` with the MCP hook answers
//! `server/discover`, as a client sees it.

const std = @import("std");
const store = @import("store");
const api = @import("api");
const handle = @import("handle.zig").handle;
const test_mcp = @import("test_mcp.zig");

const io = std.testing.io;

/// How long the test waits on one read before it fails.
const read_timeout_s = 10;

// A server on a free port, with one request thread, answers `server/discover`
// over TCP and closes the connection after it.
test "a running server answers server/discover over TCP" {
    const allocator = std.testing.allocator;
    var directory = store.testing.temporary_directory();
    defer directory.cleanup();

    var board: store.Store = undefined;
    try store.testing.store_open_readers(&board, &directory, 1);
    defer board.close();

    const workers = try allocator.alloc(api.Worker, 1);
    defer allocator.free(workers);

    var server: api.Server = undefined;
    try server.start(&.{
        .store = &board,
        .port = 0,
        .web = null,
        .mcp = handle,
        .io = io,
        .clock = store.time.clock_real,
        .workers = workers,
        .socket_timeout_ms = api.limits.socket_timeout_ms,
        .stream_heartbeat_ms = api.limits.stream_heartbeat_ms,
        .stream_write_timeout_ms = api.limits.stream_write_timeout_ms,
    });
    defer server.stop();

    const port = server.port();
    const stream = try connect(port);
    defer stream.close(io);

    const method = "server/discover";
    const body = comptime test_mcp.request_body(method, test_mcp.version);
    var request_buffer: [1024]u8 = undefined;
    const request_text = try std.fmt.bufPrint(&request_buffer, "POST /mcp HTTP/1.1\r\n" ++
        "Host: 127.0.0.1:{d}\r\nContent-Type: application/json\r\n{s}" ++
        "Content-Length: {d}\r\n\r\n{s}", .{
        port,
        comptime test_mcp.request_headers(method, test_mcp.version),
        body.len,
        body,
    });
    var write_buffer: [1024]u8 = undefined;
    var stream_writer = stream.writer(io, &write_buffer);
    try stream_writer.interface.writeAll(request_text);
    try stream_writer.interface.flush();

    var answer_buffer: [4096]u8 = undefined;
    const answer = try read_all(stream, &answer_buffer);
    try std.testing.expect(std.mem.startsWith(u8, answer, "HTTP/1.1 200 OK\r\n"));
    const versions = "\"supportedVersions\":[\"" ++ test_mcp.version ++ "\"]";
    try std.testing.expect(std.mem.indexOf(u8, answer, versions) != null);
}

/// A connection to the server on `port`, whose reads fail after
/// `read_timeout_s`, so a server that never answers fails the test.
fn connect(port: u16) !std.Io.net.Stream {
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    const connect_options: std.Io.net.IpAddress.ConnectOptions = .{
        .mode = .stream,
        .protocol = .tcp,
        .timeout = .none,
    };
    const stream = try address.connect(io, connect_options);
    errdefer stream.close(io);

    const timeout: std.c.timeval = .{ .sec = read_timeout_s, .usec = 0 };
    const timeout_bytes = std.mem.asBytes(&timeout);
    const length: std.c.socklen_t = @intCast(timeout_bytes.len);
    const handle_socket = stream.socket.handle;
    const option = std.c.SO.RCVTIMEO;
    const level = std.c.SOL.SOCKET;
    const result = std.c.setsockopt(handle_socket, level, option, timeout_bytes.ptr, length);
    if (result != 0) return error.SocketOption;
    return stream;
}

/// Reads until the server closes the connection: an answer that does not fit
/// `answer_buffer` is `NoSpaceLeft`, and a read that times out `TestTimedOut`.
fn read_all(stream: std.Io.net.Stream, answer_buffer: []u8) ![]const u8 {
    std.debug.assert(answer_buffer.len >= 1);
    var answer_bytes: u32 = 0;
    // Each pass reads a byte at least, or ends.
    for (0..answer_buffer.len + 1) |_| {
        if (answer_bytes == answer_buffer.len) return error.NoSpaceLeft;
        const rest = answer_buffer[answer_bytes..];
        const read_bytes = std.posix.read(stream.socket.handle, rest) catch |cause| {
            switch (cause) {
                error.WouldBlock => return error.TestTimedOut,
                else => return cause,
            }
        };
        if (read_bytes == 0) return answer_buffer[0..answer_bytes];
        answer_bytes += @intCast(read_bytes);
    }
    unreachable; // Each pass read a byte, and the buffer is full by now.
}
