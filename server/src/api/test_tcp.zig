//! The server over TCP: what only real sockets show. Each test starts a
//! server on a free port, on a store on a new file, with a short socket
//! timeout or the real one, and short stream timings. The test side reads
//! with `std.posix.read` and a read timeout, so a server that never answers
//! fails the test rather than hang it.

const std = @import("std");
const socket = @import("socket.zig");
const board = @import("board");
const store = @import("store");
const limits = @import("limits.zig");
const Server = @import("Server.zig");
const Worker = @import("Worker.zig");
const test_http = @import("test_http.zig");

const io = std.testing.io;
const Stream = std.Io.net.Stream;

/// How long a test waits on one read before it fails.
const test_read_timeout_ms: u32 = 10_000;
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

    /// The timings a test server starts with: the limits, unless a test sets
    /// a short one, so a test names only what it changes; named, so the two
    /// cannot be swapped.
    const StartOptions = struct {
        socket_timeout_ms: u32 = limits.socket_timeout_ms,
        heartbeat_ms: u32 = limits.stream_heartbeat_ms,
        send_buffer_bytes: ?u32 = null,
    };

    /// Starts a server with `reader_count` request threads and the timings
    /// `options` gives; the event streams' write timeout is always short.
    fn start(reader_count: u8, options: StartOptions) !*TestServer {
        std.debug.assert(reader_count >= 1);
        // A timeout of 0 would mean none.
        std.debug.assert(options.socket_timeout_ms >= 1);
        std.debug.assert(options.heartbeat_ms > test_stream_write_timeout_ms);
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
            .search_row_count_max = board.limits.search_row_count_max,
            .socket_timeout_ms = options.socket_timeout_ms,
            .send_buffer_bytes = options.send_buffer_bytes,
            .stream_timings = .{
                .heartbeat_ms = options.heartbeat_ms,
                .write_timeout_ms = test_stream_write_timeout_ms,
            },
        });
        return test_server;
    }

    fn stop(test_server: *TestServer) void {
        test_server.server.stop();
        test_server.close();
    }

    /// Frees what `start` made, once the server has stopped.
    fn close(test_server: *TestServer) void {
        std.testing.allocator.free(test_server.workers);
        test_server.store.close();
        test_server.directory.cleanup();
        std.testing.allocator.destroy(test_server);
    }

    /// Makes ticket 1 with a full page of comments, each at its longest in
    /// four-byte characters: a comment page of about 400 KB, the largest
    /// answer. The system's own buffers can hold it, so a test that needs a
    /// write to block sets small ones too.
    fn comments_make(test_server: *TestServer) !void {
        try test_server.tickets_make(1);
        const text = comptime store.testing.repeated("\u{1F600}", board.limits.comment_chars_max);
        var made: store.Comment = undefined;
        for (0..board.limits.comment_page_comment_count) |_| {
            try store.comments.add(&test_server.store, 1, text, &store.testing.now, &made);
        }
    }

    /// Makes `count` top-level tickets through the store.
    fn tickets_make(test_server: *TestServer, count: u32) !void {
        var made: store.Ticket = undefined;
        const new: store.tickets.New = .{ .parent = null, .name = "A card name", .dates = null };
        for (0..count) |_| {
            try store.tickets.create(&test_server.store, &new, &store.testing.now, &made);
        }
    }

    /// A new connection, whose reads fail after `test_read_timeout_ms`.
    fn connect(test_server: *const TestServer) !Stream {
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(test_server.server.port()) };
        const options: std.Io.net.IpAddress.ConnectOptions = .{
            .mode = .stream,
            .protocol = .tcp,
            .timeout = .none,
        };
        const stream = try address.connect(io, options);
        errdefer stream.close(io);

        try socket.timeout_set(stream.socket.handle, .read, test_read_timeout_ms);
        return stream;
    }

    /// A new connection whose receive buffer is set small before it connects
    /// (set after, it changes nothing). The system still grows it, but less:
    /// with the server's send buffer small too, macOS takes about 330 KB of
    /// an answer the client does not read before the server's write blocks,
    /// below a full comment page. Its reads fail after `test_read_timeout_ms`.
    fn connect_small_window(test_server: *const TestServer) !Stream {
        const handle = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
        if (handle < 0) return error.Socket;
        std.debug.assert(handle >= 0);
        const port = test_server.server.port();
        std.debug.assert(port >= 1);
        const net_socket: std.Io.net.Socket = .{
            .handle = handle,
            .address = .{ .ip4 = .loopback(port) },
        };
        const stream: Stream = .{ .socket = net_socket };
        errdefer stream.close(io);

        const receive_buffer_bytes: c_int = test_receive_buffer_bytes;
        try socket.option_set(handle, std.c.SO.RCVBUF, std.mem.asBytes(&receive_buffer_bytes));
        const loopback: u32 = 0x7f00_0001;
        const address: std.c.sockaddr.in = .{
            .family = std.c.AF.INET,
            .port = std.mem.nativeToBig(u16, port),
            .addr = std.mem.nativeToBig(u32, loopback),
        };
        const address_length: std.c.socklen_t = @sizeOf(std.c.sockaddr.in);
        if (std.c.connect(handle, @ptrCast(&address), address_length) != 0) return error.Connect;

        try socket.timeout_set(handle, .read, test_read_timeout_ms);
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

    /// Opens an event stream and reads its head and its `retry` field, which
    /// it checks. A full pool's `503` is `TestStreamRefused`; any other
    /// refusal fails at once.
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
        // Then the reconnect time (`limits.stream_retry_ms`), so a browser
        // comes back soon after the server restarts, not after its own
        // longer default; the bytes are written out as an independent check.
        var retry_buffer: [64]u8 = undefined;
        const retry = try read_until(stream, &retry_buffer, "\n\n");
        try std.testing.expectEqualStrings("retry: 1000\n\n", retry);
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

fn send(stream: Stream, text: []const u8) !void {
    var write_buffer: [1024]u8 = undefined;
    var stream_writer = stream.writer(io, &write_buffer);
    try stream_writer.interface.writeAll(text);
    try stream_writer.interface.flush();
}

/// The first line of every event stream's answer.
const events_head_start = "HTTP/1.1 200 OK\r\n";

/// The small send buffer a test sets on the server's connections, and the
/// small receive buffer its client sets. With both, macOS 27 took about 330
/// KB of an unread answer before the server's write blocked (measured on
/// 25/11/2026); unset, it took all of a comment page.
const test_send_buffer_bytes: u32 = 8 * 1024;
const test_receive_buffer_bytes: u32 = 4 * 1024;
/// The measured bytes the system takes of an unread answer with both small
/// buffers set: a test that needs a blocked write sends more than this.
const test_unread_bytes_measured: u32 = 330 * 1024;

comptime {
    const page_bytes = board.limits.comment_page_comment_count * board.limits.comment_bytes_max;
    std.debug.assert(page_bytes > test_unread_bytes_measured);
}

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
    try socket.option_set(stream.socket.handle, std.c.SO.LINGER, std.mem.asBytes(&linger));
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
    const test_server = try TestServer.start(1, .{});
    defer test_server.stop();

    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    var answer_buffer: [4096]u8 = undefined;
    const text = try test_server.request_text(&request_buffer, .GET, "/api/levels/top", null);
    const answer = try test_server.exchange(text, &answer_buffer);
    try std.testing.expect(std.mem.startsWith(u8, answer, "HTTP/1.1 200 OK\r\n"));
    try std.testing.expect(std.mem.endsWith(u8, answer, "\"next\":null}}}"));
}

// A stop with no client ends within the accept thread's wait, and takes no
// connection of its own to wake it: closing the listener does not wake a
// waiting `accept` on macOS, and a wake connection that cannot be made would
// leave the stop waiting for some other client.
test "a server stops with no client and no wake connection" {
    const test_server = try TestServer.start(1, .{});
    const started = std.Io.Timestamp.now(io, .awake);
    server_stop_within(&test_server.server) catch |cause| {
        // A stop that hangs leaves its server running: nothing is freed.
        if (cause != error.TestTimedOut) test_server.stop();
        return cause;
    };
    defer test_server.close();

    const stopped = std.Io.Timestamp.now(io, .awake);
    try std.testing.expectEqual(0, test_server.server.accepted_count.load(.monotonic));
    try std.testing.expect(started.durationTo(stopped).toMilliseconds() < test_stop_ms_max);
}

/// The longest a stop with no client may take: the plan's 1 s, ten of the
/// accept thread's waits.
const test_stop_ms_max: i64 = 1_000;

comptime {
    std.debug.assert(Server.accept_wait_ms * 10 == test_stop_ms_max);
    // A slow stop fails the time check, not the watcher, which would leave
    // the server running.
    std.debug.assert(test_stop_ms_max < test_http.thread_wait_ms);
}

// The accept thread's `accept` after its wait relies on this: a connection
// the client resets before the server takes it stays in the accept queue,
// so `accept` returns, with it or `ConnectionAborted`, and does not block.
test "a connection reset before accept does not block accept" {
    var listener = try Server.listener_open(0);
    defer listener.deinit(io);

    const port = listener.socket.address.getPort();
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    const options: std.Io.net.IpAddress.ConnectOptions = .{
        .mode = .stream,
        .protocol = .tcp,
        .timeout = .none,
    };
    {
        const client = try address.connect(io, options);
        defer client.close(io);

        // Linger on with no time: the close sends a reset, not the usual end.
        const linger_none: std.c.linger = .{ .onoff = 1, .linger = 0 };
        const linger_bytes = std.mem.asBytes(&linger_none);
        try socket.option_set(client.socket.handle, std.c.SO.LINGER, linger_bytes);
    }

    const watched = try test_http.Watched.start(test_accept_once, .{&listener});
    try watched.join_within();
}

/// Takes one connection from `listener` and closes it. The client reset it,
/// so the only failure allowed is `ConnectionAborted`.
fn test_accept_once(listener: *std.Io.net.Server) void {
    const stream = listener.accept(io) catch |cause| {
        std.debug.assert(cause == error.ConnectionAborted);
        return;
    };
    stream.close(io);
}

/// One test client thread: makes tickets and reads the top level,
/// `round_count` times, counting every request that fails or gets the wrong
/// status.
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
    const test_server = try TestServer.start(4, .{});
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
    const test_server = try TestServer.start(1, .{ .socket_timeout_ms = 2_000 });
    defer test_server.stop();

    const held = try test_server.connect();
    defer held.close(io);
    try send(held, "GET /api/levels/top HTTP/1.1\r\n");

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

// A connection that sends nothing (a browser's spare connection) holds the
// one request thread only until the first byte's timeout, not the full socket
// timeout: the next request waits about that long, and the idle client gets
// no answer, only a closed connection.
test "an idle connection frees its request thread after the first byte's timeout" {
    const test_server = try TestServer.start(1, .{});
    defer test_server.stop();

    // It connects first, and the queue is first in, first out, so the one
    // thread takes it before the request below.
    const idle = try test_server.connect();
    defer idle.close(io);

    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    var answer_buffer: [4096]u8 = undefined;
    const text = try test_server.request_text(&request_buffer, .GET, "/api/levels/top", null);
    const start = std.Io.Timestamp.now(io, .awake);
    const answer = try test_server.exchange(text, &answer_buffer);
    const waited_ms = start.durationTo(std.Io.Timestamp.now(io, .awake)).toMilliseconds();
    try std.testing.expectEqual(200, try test_http.status_of(answer));
    try std.testing.expect(waited_ms >= @divExact(limits.first_byte_timeout_ms, 2));
    // Under the socket timeout proves the thread did not wait it out; a
    // bound nearer the first byte's timeout fails on a loaded machine.
    try std.testing.expect(waited_ms < limits.socket_timeout_ms);
    var idle_buffer: [512]u8 = undefined;
    try std.testing.expectEqualStrings("", try read_all(idle, &idle_buffer));
}

// A client whose head starts and then pauses past the first byte's timeout
// still has the full socket timeout for the rest, so it is served.
test "a head that pauses after its first byte is still served" {
    const test_server = try TestServer.start(1, .{});
    defer test_server.stop();

    const slow = try test_server.connect();
    defer slow.close(io);
    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    const text = try test_server.request_text(&request_buffer, .GET, "/api/levels/top", null);
    try send(slow, text[0..1]);
    // The pause outlasts the first byte's timeout but not the full one.
    comptime std.debug.assert(limits.first_byte_timeout_ms + 500 < limits.socket_timeout_ms);
    try io.sleep(.fromMilliseconds(limits.first_byte_timeout_ms + 500), .awake);
    try send(slow, text[1..]);
    var answer_buffer: [4096]u8 = undefined;
    const answer = try read_all(slow, &answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(answer));
}

// A client that sends half a head is cut off after the timeout with no
// answer, and the one thread then serves the next request.
test "a client that sends half a head is cut off and its thread serves again" {
    const test_server = try TestServer.start(1, .{ .socket_timeout_ms = 200 });
    defer test_server.stop();

    const half = try test_server.connect();
    defer half.close(io);
    try send(half, "GET /api/levels/top HTTP/1.1\r\n");

    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    var answer_buffer: [4096]u8 = undefined;
    const text = try test_server.request_text(&request_buffer, .GET, "/api/levels/top", null);
    const answer = try test_server.exchange(text, &answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(answer));

    var half_buffer: [512]u8 = undefined;
    try std.testing.expectEqualStrings("", try read_all(half, &half_buffer));
}

// A client that never reads a full comment page (about 400 KB) holds its
// request thread only until the write timeout: the thread serves the next
// request, and the stalled client finds its answer cut short. Both ends'
// buffers are set small, as the system's own grow to hold any answer.
test "a client that never reads a large answer is cut off by the write timeout" {
    const test_server = try TestServer.start(1, .{
        .socket_timeout_ms = 200,
        .send_buffer_bytes = test_send_buffer_bytes,
    });
    defer test_server.stop();

    try test_server.comments_make();
    const stalled = try test_server.connect_small_window();
    defer stalled.close(io);
    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    const page = "/api/tickets/TL-1/comments";
    try send(stalled, try test_server.request_text(&request_buffer, .GET, page, null));

    const text = try test_server.request_text(&request_buffer, .GET, "/api/levels/top", null);
    const answer_buffer = try std.testing.allocator.alloc(u8, 2 * 1024 * 1024);
    defer std.testing.allocator.free(answer_buffer);

    const answer = try test_server.exchange(text, answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(answer));
    const stalled_buffer = try std.testing.allocator.alloc(u8, 2 * 1024 * 1024);
    defer std.testing.allocator.free(stalled_buffer);
    const stalled_answer = try read_all(stalled, stalled_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(stalled_answer));
    // Cut short: shorter than the whole page, read again in full.
    const whole_text = try test_server.request_text(&request_buffer, .GET, page, null);
    const whole = try test_server.exchange(whole_text, answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(whole));
    try std.testing.expect(stalled_answer.len < whole.len);
}

// A client that closes partway through a large comment page: with both ends'
// buffers small, the answer is still being written when it closes, so the
// server's writes fail (no `SIGPIPE`), and it serves the next request.
test "a client that closes mid-answer does not stop the server" {
    const test_server = try TestServer.start(1, .{ .send_buffer_bytes = test_send_buffer_bytes });
    defer test_server.stop();

    try test_server.comments_make();
    var request_buffer: [test_http.request_head_bytes_max]u8 = undefined;
    const page = "/api/tickets/TL-1/comments";
    {
        const leaving = try test_server.connect_small_window();
        defer leaving.close(io);

        try send(leaving, try test_server.request_text(&request_buffer, .GET, page, null));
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
    const test_server = try TestServer.start(1, .{});
    defer test_server.stop();

    const long: [limits.head_bytes_max]u8 = @splat('a');
    var request_buffer: [limits.head_bytes_max + 256]u8 = undefined;
    const format = "GET /api/levels/top HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nX-Long: {s}\r\n\r\n";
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
// escaped, and the ticket with the longest trail read back.
test "the deepest paths fit a request thread's stack" {
    const test_server = try TestServer.start(1, .{});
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

    const deepest_target = std.fmt.comptimePrint("/api/tickets/TL-{d}", .{parent_deepest});
    const read = try test_server.request_text(&request_buffer, .GET, deepest_target, null);
    const read_answer = try test_server.exchange(read, answer_buffer);
    try std.testing.expectEqual(200, try test_http.status_of(read_answer));
}

// A stream gets its head, and a change from another connection gives it one
// event, with ID 1, and no board data.
test "an event stream gets an event after a change from another connection" {
    const test_server = try TestServer.start(2, .{});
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
    const test_server = try TestServer.start(1, .{});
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
    const test_server = try TestServer.start(1, .{});
    defer test_server.stop();

    const stream = try test_server.events_open();
    defer stream.close(io);
    var request_buffer: [512]u8 = undefined;
    const level_read = try test_server.request_text(&request_buffer, .GET, "/api/levels/top", null);
    try std.testing.expectEqual(200, try test_server.status_of(level_read));
}

// The pool holds 64 streams: the 65th is `503`. Once a client resets its
// stream, the next heartbeat frees its slot (its peek or its write finds the
// client gone), and a new stream is taken.
test "the 65th stream gets 503 until a slot is free" {
    const test_server = try TestServer.start(1, .{ .heartbeat_ms = test_stream_heartbeat_ms });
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
        const heartbeat_count_max = @divFloor(test_read_timeout_ms, test_stream_heartbeat_ms);
        for (0..heartbeat_count_max) |_| {
            if (!std.mem.eql(u8, event, ":\n\n")) break;
            event = try read_until(stream, &event_buffer, "\n\n");
        }
        try std.testing.expectEqualStrings("id: 1\nevent: changed\ndata: {}\n\n", event);
    }
}

/// Stops `test_server` on a thread of its own and waits
/// `test_http.thread_wait_ms` at most, so a stop that hangs fails the test.
fn stop_within(test_server: *TestServer) !void {
    try server_stop_within(&test_server.server);
    test_server.close();
}

/// Stops `server` on a thread of its own and waits `test_http.thread_wait_ms`
/// at most: `TestTimedOut` when it hangs, with the server left running.
fn server_stop_within(server: *Server) !void {
    const watched = try test_http.Watched.start(Server.stop, .{server});
    try watched.join_within();
}

// Stopping the server closes every open stream: each client reads the end.
// A stop that hangs fails the test after `test_http.thread_wait_ms`.
test "stop closes the open streams" {
    const test_server = try TestServer.start(1, .{});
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
