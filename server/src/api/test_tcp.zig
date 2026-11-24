//! The server over TCP: what only real sockets show. Each test starts a
//! server on a free port, on a store on a new file, with a short socket
//! timeout or the real one, and short stream timings. The test side reads
//! with `std.posix.read` and a read timeout, so a server that never answers
//! fails the test rather than hang it.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const limits = @import("limits.zig");
const Server = @import("Server.zig");
const Worker = @import("Worker.zig");
const test_http = @import("test_http.zig");

const io = std.testing.io;
const Stream = std.Io.net.Stream;

/// How long a test waits on one read before it fails.
const test_read_timeout_s = 10;
/// The event streams' write timeout in these tests: short, so the heartbeat
/// in the tests of streams can be short too.
const test_stream_write_timeout_ms: u32 = 50;
/// A short heartbeat, so a stream whose client left is found soon.
const test_stream_heartbeat_ms: u32 = 100;

comptime {
    // A stuck stream write ends before the next heartbeat, as `Streams.run`
    // asserts; and the 65th stream's test is named for this limit.
    std.debug.assert(test_stream_write_timeout_ms < test_stream_heartbeat_ms);
    std.debug.assert(limits.stream_count_max == 64);
}

/// A server running for one test, with its store, directory and workers.
const TestServer = struct {
    directory: std.testing.TmpDir,
    store: store.Store,
    workers: []Worker,
    server: Server,

    fn start(reader_count: u8, socket_timeout_ms: u32) !*TestServer {
        return start_options(reader_count, .{
            .socket_timeout_ms = socket_timeout_ms,
            .heartbeat_ms = limits.stream_heartbeat_ms,
        });
    }

    /// As `start`, with a short heartbeat (`test_stream_heartbeat_ms`) and
    /// the real socket timeout.
    fn start_heartbeat_short(reader_count: u8) !*TestServer {
        return start_options(reader_count, .{
            .socket_timeout_ms = limits.socket_timeout_ms,
            .heartbeat_ms = test_stream_heartbeat_ms,
        });
    }

    /// The timings a test server starts with, named so they cannot be
    /// swapped.
    const StartOptions = struct { socket_timeout_ms: u32, heartbeat_ms: u32 };

    /// As `start`, with the event streams' heartbeat as `options` gives it.
    fn start_options(reader_count: u8, options: StartOptions) !*TestServer {
        const socket_timeout_ms = options.socket_timeout_ms;
        const heartbeat_ms = options.heartbeat_ms;
        std.debug.assert(heartbeat_ms > test_stream_write_timeout_ms);
        const allocator = std.testing.allocator;
        const test_server = try allocator.create(TestServer);
        errdefer allocator.destroy(test_server);

        test_server.directory = store.testing.temporary_directory();
        errdefer test_server.directory.cleanup();

        const directory = &test_server.directory;
        try store.testing.store_open_readers(&test_server.store, directory, reader_count);
        errdefer test_server.store.close();

        test_server.workers = try allocator.alloc(Worker, reader_count);
        errdefer allocator.free(test_server.workers);

        try test_server.server.start(&.{
            .store = &test_server.store,
            .port = 0,
            .web = null,
            .mcp = null,
            .io = io,
            .clock = store.time.clock_real,
            .workers = test_server.workers,
            .socket_timeout_ms = socket_timeout_ms,
            .stream_timings = .{
                .heartbeat_ms = heartbeat_ms,
                .write_timeout_ms = test_stream_write_timeout_ms,
            },
        });
        return test_server;
    }

    fn stop(test_server: *TestServer) void {
        test_server.server.stop();
        std.testing.allocator.free(test_server.workers);
        test_server.store.close();
        test_server.directory.cleanup();
        std.testing.allocator.destroy(test_server);
    }

    /// Makes `count` top-level tickets through the store.
    fn tickets_make(test_server: *TestServer, count: u32) !void {
        var made: store.Ticket = undefined;
        const new: store.tickets.New = .{ .parent = null, .name = "A card name", .dates = null };
        for (0..count) |_| {
            try store.tickets.create(&test_server.store, &new, &store.testing.now, &made);
        }
    }

    /// A new connection, whose reads fail after `test_read_timeout_s`.
    fn connect(test_server: *const TestServer) !Stream {
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(test_server.server.port()) };
        const options: std.Io.net.IpAddress.ConnectOptions = .{
            .mode = .stream,
            .protocol = .tcp,
            .timeout = .none,
        };
        const stream = try address.connect(io, options);
        errdefer stream.close(io);

        const timeout: std.c.timeval = .{ .sec = test_read_timeout_s, .usec = 0 };
        try socket_option_set(stream, std.c.SO.RCVTIMEO, std.mem.asBytes(&timeout));
        return stream;
    }

    /// `method target` with the Host this server answers to, and `json`.
    fn request_text(
        test_server: *const TestServer,
        buffer: []u8,
        method: std.http.Method,
        target: []const u8,
        json: ?[]const u8,
    ) ![]const u8 {
        const request_test: test_http.TestRequest = .{
            .port = test_server.server.port(),
            .method = method,
            .target = target,
            .json_body = json,
        };
        return request_test.format(buffer);
    }

    /// Opens an event stream and reads its head, which it checks. A full
    /// pool's `503` is `TestStreamRefused`; any other refusal fails at once.
    fn events_open(test_server: *const TestServer) !Stream {
        const stream = try test_server.connect();
        errdefer stream.close(io);

        var request_buffer: [512]u8 = undefined;
        try send(stream, try test_server.request_text(&request_buffer, .GET, "/api/events", null));
        var head_buffer: [512]u8 = undefined;
        const head = try read_until(stream, &head_buffer, "\r\n\r\n");
        if (!std.mem.startsWith(u8, head, events_head_start)) {
            if (try test_http.status_of(head) == 503) return error.TestStreamRefused;
            return error.TestUnexpectedStatus;
        }
        const content_type = "content-type: text/event-stream\r\n";
        try std.testing.expect(std.mem.indexOf(u8, head, content_type) != null);
        try std.testing.expect(std.mem.indexOf(u8, head, "content-length") == null);
        return stream;
    }

    /// The status of the answer to `text`, sent on a new connection.
    fn status_of(test_server: *const TestServer, text: []const u8) !u16 {
        var answer_buffer: [4096]u8 = undefined;
        return test_http.status_of(try test_server.exchange(text, &answer_buffer));
    }

    /// Sends `text` on a new connection and reads the whole answer.
    fn exchange(test_server: *const TestServer, text: []const u8, answer_buffer: []u8) ![]const u8 {
        const stream = try test_server.connect();
        defer stream.close(io);

        try send(stream, text);
        return read_all(stream, answer_buffer);
    }
};

/// Sets the test socket's option `option` to `value`, checking the result
/// itself, as `std.posix.setsockopt` takes some failures for bugs.
fn socket_option_set(stream: Stream, option: u32, value: []const u8) !void {
    const length: std.c.socklen_t = @intCast(value.len);
    const handle = stream.socket.handle;
    const result = std.c.setsockopt(handle, std.c.SOL.SOCKET, option, value.ptr, length);
    if (result != 0) return error.SocketOption;
}

fn send(stream: Stream, text: []const u8) !void {
    var write_buffer: [1024]u8 = undefined;
    var stream_writer = stream.writer(io, &write_buffer);
    try stream_writer.interface.writeAll(text);
    try stream_writer.interface.flush();
}

/// The first line of every event stream's answer.
const events_head_start = "HTTP/1.1 200 OK\r\n";

/// Reads until `marker` ends what was read, which it gives. A read that times
/// out is `TestTimedOut`.
fn read_until(stream: Stream, buffer: []u8, marker: []const u8) ![]const u8 {
    // An empty marker would end before any read.
    std.debug.assert(marker.len >= 1);
    std.debug.assert(buffer.len >= marker.len);
    var bytes_read: u32 = 0;
    // Each pass reads a byte, or ends.
    for (0..buffer.len + 1) |_| {
        if (std.mem.endsWith(u8, buffer[0..bytes_read], marker)) return buffer[0..bytes_read];
        if (bytes_read == buffer.len) return error.NoSpaceLeft;
        // One byte at a time, so nothing past the marker is taken.
        const byte = buffer[bytes_read..][0..1];
        const count = std.posix.read(stream.socket.handle, byte) catch |cause| {
            switch (cause) {
                error.WouldBlock => return error.TestTimedOut,
                else => return cause,
            }
        };
        if (count == 0) return error.EndOfStream;
        std.debug.assert(count == 1);
        bytes_read += 1;
    }
    unreachable; // Each pass read a byte, and the buffer is full by now.
}

/// Closes `stream` with a reset, not an end: the server's next look at the
/// socket finds the client gone.
fn reset(stream: Stream) !void {
    defer stream.close(io);

    const linger: std.c.linger = .{ .onoff = 1, .linger = 0 };
    try socket_option_set(stream, std.c.SO.LINGER, std.mem.asBytes(&linger));
}

/// Reads until the server closes the connection. A read that times out is
/// `TestTimedOut`.
fn read_all(stream: Stream, answer_buffer: []u8) ![]const u8 {
    var answer_bytes: u32 = 0;
    // Each pass reads a byte at least, or ends.
    for (0..answer_buffer.len + 1) |_| {
        if (answer_bytes == answer_buffer.len) return error.NoSpaceLeft;
        const rest = answer_buffer[answer_bytes..];
        const bytes_read = std.posix.read(stream.socket.handle, rest) catch |cause| {
            switch (cause) {
                error.WouldBlock => return error.TestTimedOut,
                else => return cause,
            }
        };
        if (bytes_read == 0) return answer_buffer[0..answer_bytes];
        answer_bytes += @intCast(bytes_read);
    }
    unreachable; // Each pass read a byte, and the buffer is full by now.
}

// A server on a free port answers one request over TCP, then stops.
test "the server answers a request over TCP and stops" {
    const test_server = try TestServer.start(1, limits.socket_timeout_ms);
    defer test_server.stop();

    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    var answer_buffer: [4096]u8 = undefined;
    const text = try test_server.request_text(&request_buffer, .GET, "/api/board", null);
    const answer = try test_server.exchange(text, &answer_buffer);
    try std.testing.expect(std.mem.startsWith(u8, answer, "HTTP/1.1 200 OK\r\n"));
    try std.testing.expect(std.mem.endsWith(u8, answer, "\r\n\r\n[]"));
}

/// One test client thread: makes tickets and reads the board, `round_count`
/// times, counting every request that fails or gets the wrong status.
const ClientThread = struct {
    const round_count = 10;

    fn run(test_server: *const TestServer, failures: *std.atomic.Value(u32)) void {
        var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
        const answer_buffer = std.testing.allocator.alloc(u8, 256 * 1024) catch {
            _ = failures.fetchAdd(1, .monotonic);
            return;
        };
        defer std.testing.allocator.free(answer_buffer);

        const create = "{\"name\":\"Card\",\"schedule\":null,\"parent\":null}";
        const Step = struct { std.http.Method, []const u8, ?[]const u8, u16 };
        const steps = [_]Step{
            .{ .POST, "/api/tickets", create, 201 },
            .{ .GET, "/api/levels/top", null, 200 },
            .{ .GET, "/api/board", null, 200 },
        };
        for (0..round_count) |_| {
            for (steps) |step| {
                const method, const target, const json, const expected = step;
                const text = test_server.request_text(&request_buffer, method, target, json) catch {
                    unreachable; // The buffer holds the longest of these requests.
                };
                const answer = test_server.exchange(text, answer_buffer) catch {
                    _ = failures.fetchAdd(1, .monotonic);
                    continue;
                };
                const got = test_http.status_of(answer) catch {
                    _ = failures.fetchAdd(1, .monotonic);
                    continue;
                };
                if (got != expected) _ = failures.fetchAdd(1, .monotonic);
            }
        }
    }
};

// Eight clients at once on four request threads: every request is answered,
// and every count in the store agrees after.
test "requests at once on every thread are all answered" {
    const test_server = try TestServer.start(4, limits.socket_timeout_ms);
    defer test_server.stop();

    const client_count = 8;
    var failures: std.atomic.Value(u32) = .init(0);
    var threads: [client_count]std.Thread = undefined;
    var started_count: u32 = 0;
    defer for (threads[0..started_count]) |thread| thread.join();

    const config: std.Thread.SpawnConfig = .{ .stack_size = 1024 * 1024, .allocator = null };
    while (started_count < client_count) : (started_count += 1) {
        const arguments = .{ test_server, &failures };
        threads[started_count] = try std.Thread.spawn(config, ClientThread.run, arguments);
    }
    for (threads[0..started_count]) |thread| thread.join();
    started_count = 0;

    try std.testing.expectEqual(0, failures.load(.monotonic));
    try store.testing.expect_counts(&test_server.store);
    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    const answer_buffer = try std.testing.allocator.alloc(u8, 256 * 1024);
    defer std.testing.allocator.free(answer_buffer);

    const text = try test_server.request_text(&request_buffer, .GET, "/api/levels/top", null);
    const answer = try test_server.exchange(text, answer_buffer);
    const ticket_count = client_count * ClientThread.round_count;
    const count_text = std.fmt.comptimePrint("\"count\":{d}", .{ticket_count});
    try std.testing.expect(std.mem.indexOf(u8, answer, count_text) != null);
}

// The one request thread waits on a client that sent half a head. One more
// client than the queue holds then connects, so the queue is full whether or
// not the thread has taken the held client yet; the next client gets `503`.
test "a full queue gives 503" {
    const test_server = try TestServer.start(1, 2_000);
    defer test_server.stop();

    const held = try test_server.connect();
    defer held.close(io);
    try send(held, "GET /api/board HTTP/1.1\r\n");

    var queued: [limits.connection_queue_count + 1]Stream = undefined;
    var queued_count: u32 = 0;
    defer for (queued[0..queued_count]) |stream| stream.close(io);
    while (queued_count < queued.len) : (queued_count += 1) {
        queued[queued_count] = try test_server.connect();
    }

    const refused = try test_server.connect();
    defer refused.close(io);
    var answer_buffer: [512]u8 = undefined;
    const answer = try read_all(refused, &answer_buffer);
    try std.testing.expectEqual(503, try test_http.status_of(answer));
}

// A client that sends half a head is cut off after the timeout with no
// answer, and the one thread then serves the next request.
test "a client that sends half a head is cut off and its thread serves again" {
    const test_server = try TestServer.start(1, 200);
    defer test_server.stop();

    const half = try test_server.connect();
    defer half.close(io);
    try send(half, "GET /api/board HTTP/1.1\r\n");

    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    var answer_buffer: [4096]u8 = undefined;
    const text = try test_server.request_text(&request_buffer, .GET, "/api/board", null);
    const answer = try test_server.exchange(text, &answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(answer));

    var half_buffer: [512]u8 = undefined;
    try std.testing.expectEqualStrings("", try read_all(half, &half_buffer));
}

// A client that never reads a full whole-board answer (about 1 MB, more than
// the sockets' buffers hold) holds the reader's transaction only until the
// write timeout: the thread serves the next request, and the stalled client
// finds its answer cut short.
test "a client that never reads a large answer is cut off by the write timeout" {
    const test_server = try TestServer.start(1, 200);
    defer test_server.stop();

    try test_server.tickets_make(board.limits.whole_board_count_max);
    const stalled = try test_server.connect();
    defer stalled.close(io);
    const small: c_int = 4096;
    try socket_option_set(stalled, std.c.SO.RCVBUF, std.mem.asBytes(&small));
    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    try send(stalled, try test_server.request_text(&request_buffer, .GET, "/api/board", null));

    const text = try test_server.request_text(&request_buffer, .GET, "/api/levels/top", null);
    const answer_buffer = try std.testing.allocator.alloc(u8, 2 * 1024 * 1024);
    defer std.testing.allocator.free(answer_buffer);

    const answer = try test_server.exchange(text, answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(answer));
    const stalled_answer = try read_all(stalled, answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(stalled_answer));
    try std.testing.expect(!std.mem.endsWith(u8, stalled_answer, "]"));
}

// A client that closes partway through a whole-board answer: the server's
// writes fail (no `SIGPIPE`), and it serves the next request.
test "a client that closes mid-answer does not stop the server" {
    const test_server = try TestServer.start(1, limits.socket_timeout_ms);
    defer test_server.stop();

    try test_server.tickets_make(board.limits.whole_board_count_max);
    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    {
        const leaving = try test_server.connect();
        defer leaving.close(io);

        try send(leaving, try test_server.request_text(&request_buffer, .GET, "/api/board", null));
        var first: [1024]u8 = undefined;
        _ = try std.posix.read(leaving.socket.handle, &first);
    }
    const text = try test_server.request_text(&request_buffer, .GET, "/api/levels/top", null);
    const answer_buffer = try std.testing.allocator.alloc(u8, 64 * 1024);
    defer std.testing.allocator.free(answer_buffer);

    const answer = try test_server.exchange(text, answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(answer));
}

// A head over 16 KiB is `400`, as the head buffer cannot hold it.
test "a head over its limit is 400" {
    const test_server = try TestServer.start(1, limits.socket_timeout_ms);
    defer test_server.stop();

    const long: [limits.head_bytes_max]u8 = @splat('a');
    var request_buffer: [limits.head_bytes_max + 256]u8 = undefined;
    const format = "GET /api/board HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nX-Long: {s}\r\n\r\n";
    const port = test_server.server.port();
    const text = try std.fmt.bufPrint(&request_buffer, format, .{ port, &long });
    var answer_buffer: [512]u8 = undefined;
    const answer = try test_server.exchange(text, &answer_buffer);
    try std.testing.expectEqual(400, try test_http.status_of(answer));
}

/// The deepest parent: its cards are at the deepest level.
const parent_deepest: u32 = board.limits.depth_max - 1;
/// The longest description, every character escaped as a surrogate pair.
const escape = "\\ud83d\\ude00";
const description_framing = "{\"description\":\"\"}";
const description_bytes = description_framing.len + board.limits.description_chars_max * escape.len;

comptime {
    std.debug.assert(description_bytes <= limits.body_bytes_max);
}

// The deepest paths, on a request thread's own stack: a level at the deepest
// depth with a full page in each column, the longest description sent
// escaped, and a whole-board answer.
test "the deepest paths fit a request thread's stack" {
    const test_server = try TestServer.start(1, limits.socket_timeout_ms);
    defer test_server.stop();

    var made: store.Ticket = undefined;
    for (0..board.limits.depth_max) |depth| {
        const parent: ?u32 = if (depth == 0) null else @intCast(depth);
        const new: store.tickets.New = .{ .parent = parent, .name = "Deeper", .dates = null };
        try store.tickets.create(&test_server.store, &new, &store.testing.now, &made);
    }
    for (std.enums.values(board.Stage)) |stage| {
        for (0..board.limits.level_page_card_count) |_| {
            const new: store.tickets.New = .{
                .parent = parent_deepest,
                .name = "Card",
                .dates = null,
            };
            try store.tickets.create(&test_server.store, &new, &store.testing.now, &made);
            if (stage == .backlog) {
                // A new card is in Backlog already.
            } else {
                const position: store.tickets.Position = .{ .stage = stage, .index = .{ .at = 0 } };
                try store.tickets.move(
                    &test_server.store,
                    made.number,
                    position,
                    &store.testing.now,
                    &made,
                );
            }
        }
    }

    const answer_buffer = try std.testing.allocator.alloc(u8, 2 * 1024 * 1024);
    defer std.testing.allocator.free(answer_buffer);

    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    const level_target = std.fmt.comptimePrint("/api/levels/TL-{d}", .{parent_deepest});
    const level = try test_server.request_text(&request_buffer, .GET, level_target, null);
    const level_answer = try test_server.exchange(level, answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(level_answer));

    const description = try std.testing.allocator.alloc(u8, description_bytes);
    defer std.testing.allocator.free(description);

    var writer: std.Io.Writer = .fixed(description);
    try writer.writeAll("{\"description\":\"");
    for (0..board.limits.description_chars_max) |_| try writer.writeAll(escape);
    try writer.writeAll("\"}");
    const put_bytes = test_http.request_head_bytes_max + limits.body_bytes_max;
    const put_buffer = try std.testing.allocator.alloc(u8, put_bytes);
    defer std.testing.allocator.free(put_buffer);

    const target = "/api/tickets/TL-1/description";
    const put = try test_server.request_text(put_buffer, .PUT, target, writer.buffered());
    const put_answer = try test_server.exchange(put, answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(put_answer));

    const whole = try test_server.request_text(&request_buffer, .GET, "/api/board", null);
    const whole_answer = try test_server.exchange(whole, answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(whole_answer));
}

// A stream gets its head, and a change from another connection gives it one
// event, with ID 1, and no board data.
test "an event stream gets an event after a change from another connection" {
    const test_server = try TestServer.start(2, limits.socket_timeout_ms);
    defer test_server.stop();
    try test_server.tickets_make(1);

    const stream = try test_server.events_open();
    defer stream.close(io);
    var request_buffer: [512]u8 = undefined;
    const rename = try test_server.request_text(
        &request_buffer,
        .PUT,
        "/api/tickets/TL-1/name",
        "{\"name\":\"Renamed\"}",
    );
    try std.testing.expectEqual(200, try test_server.status_of(rename));

    var event_buffer: [256]u8 = undefined;
    const event = try read_until(stream, &event_buffer, "\n\n");
    try std.testing.expectEqualStrings("id: 1\nevent: changed\ndata: {}\n\n", event);

    // The next change is the next event, not the first one again.
    try std.testing.expectEqual(200, try test_server.status_of(rename));
    const next = try read_until(stream, &event_buffer, "\n\n");
    try std.testing.expectEqualStrings("id: 2\nevent: changed\ndata: {}\n\n", next);
}

// The checks of every route come first: a foreign Host or Origin is `403`, a
// query `400`, and none of them gets a stream.
test "an events request with a foreign Host or Origin, or a query, is refused" {
    const test_server = try TestServer.start(1, limits.socket_timeout_ms);
    defer test_server.stop();
    const port = test_server.server.port();

    var buffer: [512]u8 = undefined;
    const foreign_host = "GET /api/events HTTP/1.1\r\nHost: evil.example:4180\r\n\r\n";
    try std.testing.expectEqual(403, try test_server.status_of(foreign_host));
    const foreign_origin = try std.fmt.bufPrint(
        &buffer,
        "GET /api/events HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nOrigin: http://evil.example\r\n\r\n",
        .{port},
    );
    try std.testing.expectEqual(403, try test_server.status_of(foreign_origin));
    const query = try test_server.request_text(&buffer, .GET, "/api/events?since=1", null);
    try std.testing.expectEqual(400, try test_server.status_of(query));
}

// A stream does not hold its request thread: with one thread and a stream
// open, another request is still answered.
test "an open stream leaves its request thread free" {
    const test_server = try TestServer.start(1, limits.socket_timeout_ms);
    defer test_server.stop();

    const stream = try test_server.events_open();
    defer stream.close(io);
    var request_buffer: [512]u8 = undefined;
    const board_read = try test_server.request_text(&request_buffer, .GET, "/api/board", null);
    try std.testing.expectEqual(200, try test_server.status_of(board_read));
}

// The pool holds 64 streams: the 65th is `503`. Once a client resets its
// stream, the next heartbeat frees its slot (its peek or its write finds the
// client gone), and a new stream is taken.
test "the 65th stream gets 503 until a slot is free" {
    const test_server = try TestServer.start_heartbeat_short(1);
    defer test_server.stop();

    var streams: [limits.stream_count_max]Stream = undefined;
    var open_count: u32 = 0;
    defer for (streams[0..open_count]) |stream| stream.close(io);
    for (&streams) |*stream| {
        stream.* = try test_server.events_open();
        open_count += 1;
    }
    var request_buffer: [512]u8 = undefined;
    const events = try test_server.request_text(&request_buffer, .GET, "/api/events", null);
    try std.testing.expectEqual(503, try test_server.status_of(events));

    // `open_count` stays the number of open streams, which the `defer`
    // closes: the reset one leaves it, and the new one takes its place.
    const reset_index = open_count - 1;
    open_count -= 1;
    try reset(streams[reset_index]);
    // The slot is free from the next heartbeat on: the tries span about 20
    // heartbeats.
    const retry_count_max = 40;
    const retry_interval_ms = 50;
    comptime std.debug.assert(retry_count_max * retry_interval_ms >
        10 * (test_stream_heartbeat_ms + test_stream_write_timeout_ms));
    const taken = taken: for (0..retry_count_max) |_| {
        try io.sleep(.fromMilliseconds(retry_interval_ms), .awake);
        const stream = test_server.events_open() catch |cause| switch (cause) {
            // `503`: the slot is not free yet.
            error.TestStreamRefused => continue,
            else => return cause,
        };
        streams[reset_index] = stream;
        open_count += 1;
        break :taken true;
    } else false;
    if (!taken) return error.TestTimedOut;

    // The other streams still work, and so does the new one: a change
    // reaches the first and the newest.
    try test_server.tickets_make(1);
    const rename = try test_server.request_text(
        &request_buffer,
        .PUT,
        "/api/tickets/TL-1/name",
        "{\"name\":\"Renamed\"}",
    );
    try std.testing.expectEqual(200, try test_server.status_of(rename));
    for ([_]Stream{ streams[0], streams[reset_index] }) |stream| {
        var event_buffer: [256]u8 = undefined;
        // Heartbeats may come before the event: at most one each 100 ms
        // until the read timeout.
        var event = try read_until(stream, &event_buffer, "\n\n");
        const heartbeat_count_max = @divFloor(test_read_timeout_s * 1000, test_stream_heartbeat_ms);
        for (0..heartbeat_count_max) |_| {
            if (!std.mem.eql(u8, event, ":\n\n")) break;
            event = try read_until(stream, &event_buffer, "\n\n");
        }
        try std.testing.expectEqualStrings("id: 1\nevent: changed\ndata: {}\n\n", event);
    }
}

/// How long a test waits for `Server.stop`: with no stuck stream, a stop
/// takes well under a second.
const test_stop_wait_ms: u32 = 5_000;

/// Stops `test_server` on a thread of its own and waits `test_stop_wait_ms`
/// at most, so a stop that hangs fails the test. Its thread is then left to
/// run, with the server and the flag it sets: the test has failed. The flag
/// comes from the page allocator, not the testing one, as it outlives a
/// failed test on purpose.
fn stop_within(test_server: *TestServer) !void {
    const Stopper = struct {
        fn run(server: *TestServer, done: *std.Io.Event) void {
            server.stop();
            done.set(io);
        }
    };
    // Off the test's stack: a thread left running still sets it.
    const done = try std.heap.page_allocator.create(std.Io.Event);
    done.* = .unset;
    const config: std.Thread.SpawnConfig = .{ .stack_size = 256 * 1024, .allocator = null };
    const thread = std.Thread.spawn(config, Stopper.run, .{ test_server, done }) catch |cause| {
        std.heap.page_allocator.destroy(done);
        return cause;
    };
    const wait: std.Io.Clock.Duration = .{
        .raw = .fromMilliseconds(test_stop_wait_ms),
        .clock = .awake,
    };
    done.waitTimeout(io, .{ .duration = wait }) catch |cause| switch (cause) {
        error.Timeout => {
            thread.detach();
            return error.TestTimedOut;
        },
        // The test thread is not an io task.
        error.Canceled => unreachable,
    };
    thread.join();
    std.heap.page_allocator.destroy(done);
}

// Stopping the server closes every open stream: each client reads the end.
// A stop that hangs fails the test after `test_stop_wait_ms`.
test "stop closes the open streams" {
    const test_server = try TestServer.start(1, limits.socket_timeout_ms);
    var streams: [2]Stream = undefined;
    var open_count: u32 = 0;
    defer for (streams[0..open_count]) |stream| stream.close(io);
    {
        errdefer test_server.stop();
        for (&streams) |*stream| {
            stream.* = try test_server.events_open();
            open_count += 1;
        }
    }
    try stop_within(test_server);
    // The real heartbeat (15 s) does not come in this test, so nothing comes
    // between the head and the end.
    var rest_buffer: [64]u8 = undefined;
    for (streams) |stream| {
        try std.testing.expectEqualStrings("", try read_all(stream, &rest_buffer));
    }
}
