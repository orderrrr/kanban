//! One of the bench's clients: it sends each request on a new connection to
//! the server on its port, reads the whole answer into its fixed buffer, and
//! times it from the moment it was planned to be sent. The load's senders
//! open the connection first, untimed (`connect`), then send on it
//! (`send_on`), so a connect the operating system holds up is not timed.

const std = @import("std");
const api = @import("api");
const sqlite = @import("sqlite");
const seed = @import("seed.zig");
const Histogram = @import("Histogram.zig");
const ServerProcess = @import("ServerProcess.zig");
const bench_options = @import("bench_options");

/// The port of the server it sends to.
port: u16,
/// Each answer is read into this; the caller makes it once, as it is too
/// large for a stack, and it is reused by every request.
answer_buffer: *[answer_bytes_max]u8,

/// The largest answer: a comment page is up to about 400 KB (design section
/// 6), the largest the server gives.
pub const answer_bytes_max: u32 = 512 * 1024;
/// The comment page the buffer must hold.
const comment_page_bytes: u32 = 400 * 1000;
/// The longest a request waits for each read of its answer: the server's own
/// socket timeout. Past this the server is stuck, and the run stops.
pub const answer_wait_seconds_max: u16 = 10;
/// The writer's buffer: a head fits; a body that does not is sent through it.
const write_buffer_bytes: u32 = 4 * 1024;

comptime {
    std.debug.assert(answer_bytes_max >= comment_page_bytes);
    std.debug.assert(answer_bytes_max <= std.math.maxInt(u32));
    // The longest head: the method, the longest target and port, the body's
    // length and the fixed lines.
    const head_bytes_max = "DELETE ".len + api.limits.target_bytes_max + 200;
    std.debug.assert(head_bytes_max <= write_buffer_bytes);
}

/// One request: the method, the target, and the JSON body of a change.
pub const Request = struct {
    method: Method,
    target: []const u8,
    /// Empty for a read.
    body: []const u8 = "",

    pub const Method = enum { GET, POST, PUT, DELETE };
};

/// What came back: the status, the body (in the client's buffer, until its
/// next request), and the time from the planned send to the last byte.
pub const Answer = struct {
    status: u16,
    body: []const u8,
    /// Saturates at the largest `u32` (over an hour), far past any target.
    duration_microseconds: u32,

    /// Whether it succeeded: a 2xx status.
    pub fn success(answer: *const Answer) bool {
        if (answer.status < 200) return false;
        return answer.status <= 299;
    }

    /// Whether the server refused a change, so it committed nothing: a 4xx.
    /// A 5xx may come after a commit, so it is not one.
    pub fn refused(answer: *const Answer) bool {
        std.debug.assert(!answer.success());
        if (answer.status < 400) return false;
        return answer.status < 500;
    }
};

/// Where `connection_open` connects and how long each read on it waits, named,
/// so the two numbers cannot be swapped.
pub const Connection = struct { port: u16, read_wait_seconds: u16 };

const Client = @This();

/// Sends `request` on a new connection and reads the whole answer, timed
/// from `planned_at` (`send_on`), the connect included.
pub fn send(
    client: *Client,
    io: std.Io,
    request: *const Request,
    planned_at: std.Io.Timestamp,
) !Answer {
    std.debug.assert(client.port >= 1);
    std.debug.assert(request.target.len >= 1);
    const stream = try client.connect(io);
    defer stream.close(io);

    return client.send_on(io, stream, request, planned_at);
}

/// A new connection to the server, for `send_on`, which the caller closes.
pub fn connect(client: *const Client, io: std.Io) !std.Io.net.Stream {
    std.debug.assert(client.port >= 1);
    const connection: Connection = .{
        .port = client.port,
        .read_wait_seconds = answer_wait_seconds_max,
    };
    return connection_open(io, connection);
}

/// Sends `request` on `stream`, a new connection from `connect`, and reads
/// the whole answer, which ends when the server closes the connection (one
/// request each). The time counts from `planned_at`, on the awake clock and
/// not after now, so a request sent late because the one before it was
/// slow still counts the wait (open loop).
pub fn send_on(
    client: *Client,
    io: std.Io,
    stream: std.Io.net.Stream,
    request: *const Request,
    planned_at: std.Io.Timestamp,
) !Answer {
    std.debug.assert(client.port >= 1);
    std.debug.assert(request.target.len >= 1);
    std.debug.assert(request.target.len <= api.limits.target_bytes_max);
    std.debug.assert(request.target[0] == '/');
    std.debug.assert(request.body.len <= api.limits.body_bytes_max);
    // A plan on another clock, or in the future, would give a wrong time.
    std.debug.assert(planned_at.nanoseconds <= std.Io.Clock.awake.now(io).nanoseconds);

    try request_write(io, stream, client.port, request);
    const answer_bytes = try client.send_on_answer_read(stream);
    const head = try answer_parse(client.answer_buffer[0..answer_bytes]);
    return .{
        .status = head.status,
        .body = head.body,
        .duration_microseconds = Histogram.microseconds_since(io, planned_at),
    };
}

/// Opens a new connection to the server on the connection's port, sends
/// `request` on it, and gives the stream for the caller to read the answer
/// from and close: an event stream's and the server's start-up probe's.
pub fn request_open(
    io: std.Io,
    connection: Connection,
    request: *const Request,
) !std.Io.net.Stream {
    std.debug.assert(connection.port >= 1);
    std.debug.assert(request.target.len >= 1);
    const stream = try connection_open(io, connection);
    errdefer stream.close(io);

    try request_write(io, stream, connection.port, request);
    return stream;
}

/// Opens a new connection to the server on the connection's port. Each read
/// on it fails with `WouldBlock` after the connection's `read_wait_seconds`,
/// so a server that stops sending cannot stop the bench. Every connection
/// the bench makes is opened here: a client's request, an event stream and
/// the server's start-up probe. A server that does not listen yet is
/// `ConnectionRefused`.
fn connection_open(io: std.Io, connection: Connection) !std.Io.net.Stream {
    std.debug.assert(connection.port >= 1);
    std.debug.assert(connection.read_wait_seconds >= 1);
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(connection.port) };
    // A connect on loopback is never refused for lack of room in the
    // server's queue: the clients are at most as many as it holds
    // (`Arguments.client_count_max`), and the load run's other connections,
    // the event streams and the re-reader's, fit as the request threads take
    // connections from it. The operating system may still hold a connect up
    // at the load's rate of new connections, which is why the load's senders
    // leave it out of their times (`Pacing.Moments.connect_at`).
    const stream = try address.connect(io, .{
        .mode = .stream,
        .protocol = .tcp,
        .timeout = .none,
    });
    errdefer stream.close(io);

    // The api's own socket option, which the server and its tests set too.
    try api.socket.timeout_set(
        stream.socket.handle,
        .read,
        @as(u32, connection.read_wait_seconds) * std.time.ms_per_s,
    );
    return stream;
}

/// Sends `request` now, timed from now; an answer that is not 2xx is
/// `AnswerStatus`.
pub fn send_now(client: *Client, io: std.Io, request: *const Request) !Answer {
    const answer = try client.send(io, request, std.Io.Clock.awake.now(io));
    return send_now_checked(&answer);
}

/// Connects, then sends `request`, timed from when it is sent, so the
/// connect is left out, as the load's sends are; an answer that is not 2xx
/// is `AnswerStatus`.
pub fn send_now_connect_untimed(client: *Client, io: std.Io, request: *const Request) !Answer {
    const stream = try client.connect(io);
    defer stream.close(io);

    const answer = try client.send_on(io, stream, request, std.Io.Clock.awake.now(io));
    return send_now_checked(&answer);
}

/// `answer` when it is 2xx, else `AnswerStatus`.
fn send_now_checked(answer: *const Answer) error{AnswerStatus}!Answer {
    if (!answer.success()) return error.AnswerStatus;
    std.debug.assert(answer.status >= 200);
    std.debug.assert(answer.status <= 299);
    std.debug.assert(answer.body.len <= answer_bytes_max);
    return answer.*;
}

/// Writes the request's head, with the Host the server answers (its own
/// `port`), and its body. The server ends every connection after its answer
/// (an event stream's when the stream ends), so each request says so.
fn request_write(
    io: std.Io,
    stream: std.Io.net.Stream,
    port: u16,
    request: *const Request,
) !void {
    std.debug.assert(port >= 1);
    std.debug.assert(request.target.len >= 1);
    if (request.method == .GET) std.debug.assert(request.body.len == 0);
    // The write needs no limit: a request is at most a head and a 64 KiB
    // body, which the loopback socket's buffer takes whole.
    var write_buffer: [write_buffer_bytes]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);
    const out = &writer.interface;
    try out.print("{t} {s} HTTP/1.1\r\nHost: localhost:{d}\r\nConnection: close\r\n", .{
        request.method,
        request.target,
        port,
    });
    // A body goes with its type and length; a read has none.
    if (request.body.len >= 1) {
        try out.print("Content-Type: application/json\r\nContent-Length: {d}\r\n", .{
            request.body.len,
        });
    }
    try out.writeAll("\r\n");
    try out.writeAll(request.body);
    try out.flush();
}

/// Reads the answer into the buffer until the server closes the connection,
/// and gives its length. `AnswerTooLong` past the buffer, `AnswerTimeout`
/// when the server stops sending.
fn send_on_answer_read(client: *Client, stream: std.Io.net.Stream) !u32 {
    var answer_bytes: u32 = 0;
    // Each pass reads at least one byte, or ends, so the passes are bounded.
    var pass_count: u32 = 0;
    while (pass_count <= answer_bytes_max) : (pass_count += 1) {
        if (answer_bytes == answer_bytes_max) return error.AnswerTooLong;
        std.debug.assert(answer_bytes < answer_bytes_max);
        const free = client.answer_buffer[answer_bytes..];
        const count = std.posix.read(stream.socket.handle, free) catch |read_error| {
            switch (read_error) {
                error.WouldBlock => return error.AnswerTimeout,
                else => return read_error,
            }
        };
        if (count == 0) break;
        std.debug.assert(count <= free.len);
        answer_bytes += @intCast(count);
    } else unreachable; // A pass that reads nothing ends the loop.
    std.debug.assert(answer_bytes <= answer_bytes_max);
    return answer_bytes;
}

/// The status and the body of an answer.
const Head = struct { status: u16, body: []const u8 };

/// The status and the body of `text`, a whole HTTP/1.1 answer. A body
/// shorter than its `content-length` (a connection the server closed early)
/// is `AnswerShort`; anything else that is not an answer is
/// `AnswerMalformed`.
fn answer_parse(text: []const u8) !Head {
    std.debug.assert(text.len <= answer_bytes_max);
    const status_start = "HTTP/1.1 ";
    const status_end = status_start.len + 3;
    if (!std.mem.startsWith(u8, text, status_start)) return error.AnswerMalformed;
    if (text.len <= status_end) return error.AnswerMalformed;
    const digits = text[status_start.len..status_end];
    for (digits) |digit| {
        if (!std.ascii.isDigit(digit)) return error.AnswerMalformed;
    }
    if (text[status_end] != ' ') return error.AnswerMalformed;
    const status = std.fmt.parseInt(u16, digits, 10) catch unreachable; // Three digits.
    if (status < 100) return error.AnswerMalformed;
    const head_end = std.mem.indexOf(u8, text, "\r\n\r\n") orelse return error.AnswerMalformed;
    const body = text[head_end + 4 ..];
    if (try answer_parse_length(text[0..head_end])) |length| {
        if (body.len < length) return error.AnswerShort;
        if (body.len > length) return error.AnswerMalformed;
    }
    std.debug.assert(status <= 999);
    return .{ .status = status, .body = body };
}

/// The `content-length` the head gives (its name in any case), or null when
/// it gives none, as an answer that ends at the close does. A value that is
/// not a number is `AnswerMalformed`, not "no length": the server sent a
/// broken head.
fn answer_parse_length(head: []const u8) error{AnswerMalformed}!?u64 {
    // An answer fits its buffer, so its head does, and an index fits a `u32`.
    std.debug.assert(head.len <= answer_bytes_max);
    const name = "\r\ncontent-length:";
    var index: u32 = 0;
    while (index + name.len <= head.len) : (index += 1) {
        if (!std.ascii.eqlIgnoreCase(head[index..][0..name.len], name)) continue;
        const rest = head[index + name.len ..];
        const line_end = std.mem.indexOf(u8, rest, "\r\n") orelse rest.len;
        const value = std.mem.trim(u8, rest[0..line_end], " ");
        return std.fmt.parseInt(u64, value, 10) catch return error.AnswerMalformed;
    }
    return null;
}

// Answers written out: one whole, one with no length (ends at the close),
// one cut short of its length, and texts that are not answers.
test "an answer's status and body are read, and a broken one is refused" {
    const whole = try answer_parse("HTTP/1.1 201 Created\r\nContent-Length: 2\r\n\r\n{}");
    try std.testing.expectEqual(201, whole.status);
    try std.testing.expectEqualStrings("{}", whole.body);
    const open = try answer_parse("HTTP/1.1 200 OK\r\nconnection: close\r\n\r\n[1,2]");
    try std.testing.expectEqualStrings("[1,2]", open.body);
    const empty = try answer_parse("HTTP/1.1 204 No Content\r\n\r\n");
    try std.testing.expectEqualStrings("", empty.body);
    try std.testing.expectError(
        error.AnswerShort,
        answer_parse("HTTP/1.1 200 OK\r\ncontent-length: 10\r\n\r\n{}"),
    );
    const malformed = [_][]const u8{
        "HTTP/1.0 200 OK\r\n\r\n",
        "HTTP/1.1 2",
        "HTTP/1.1 +20 OK\r\n\r\n",
        "HTTP/1.1 200 OK\r\nno blank line",
        "HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\n{}",
        "HTTP/1.1 200 OK\r\nContent-Length: two\r\n\r\n{}",
    };
    for (malformed) |text| {
        try std.testing.expectError(error.AnswerMalformed, answer_parse(text));
    }
}

// A server on a small one-level board. The top level answers 200 with TL-1;
// a create answers 201 with the new ticket, TL-5; a missing ticket answers
// 404. A request planned 20 ms before it is sent counts those 20 ms.
test "the client sends requests to a real server and times them from their plan" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    try seed.write_one_level(path, 3);
    const io = std.testing.io;
    const answer_buffer = try std.testing.allocator.create([answer_bytes_max]u8);
    defer std.testing.allocator.destroy(answer_buffer);
    var server: ServerProcess = undefined;
    try server.start(io, .{ .server_path = bench_options.server_path, .database_path = path });

    // A failed check stops the server too, but only until `stop`, which ends
    // the process itself and leaves `server` undefined.
    {
        errdefer server.abort(io);
        var client: Client = .{ .port = server.port, .answer_buffer = answer_buffer };
        const top_request: Request = .{ .method = .GET, .target = "/api/levels/top" };
        const top = try client.send(io, &top_request, std.Io.Clock.awake.now(io));
        try std.testing.expectEqual(200, top.status);
        try std.testing.expect(std.mem.indexOf(u8, top.body, "\"TL-1\"") != null);

        const create = try client.send(io, &.{
            .method = .POST,
            .target = "/api/tickets",
            .body = "{\"name\":\"New\",\"schedule\":null,\"parent\":null}",
        }, std.Io.Clock.awake.now(io));
        try std.testing.expectEqual(201, create.status);
        try std.testing.expect(std.mem.indexOf(u8, create.body, "\"TL-5\"") != null);

        const missing_request: Request = .{ .method = .GET, .target = "/api/tickets/TL-99" };
        const missing = try client.send(io, &missing_request, std.Io.Clock.awake.now(io));
        try std.testing.expectEqual(404, missing.status);

        const planned = std.Io.Clock.awake.now(io).subDuration(.fromMilliseconds(20));
        const late = try client.send(io, &top_request, planned);
        try std.testing.expectEqual(200, late.status);
        try std.testing.expect(late.duration_microseconds >= 20_000);
    }
    _ = try server.stop(io);
}
