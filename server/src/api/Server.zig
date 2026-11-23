//! The HTTP server on `127.0.0.1`: one thread accepts connections into a
//! bounded queue, answering `503` itself when it is full, and one request
//! thread for each of the store's readers serves them, one request each, then
//! closes them. A request thread holds a connection for its one read and one
//! answer (design section 5, "the hand-off"; the threading model is the
//! operator's decision on the plan).

const std = @import("std");
const log = @import("log");
const store_module = @import("store");
const Store = store_module.Store;
const limits = @import("limits.zig");
const request = @import("request.zig");
const Changes = @import("Changes.zig");
const Client = @import("Client.zig");
const Connections = @import("Connections.zig");
const Site = @import("Site.zig");
const Worker = @import("Worker.zig");

site: Site,
/// The shared writer, and the store whose readers the request threads use.
changes: Changes,
connections: Connections,
listener: std.Io.net.Server,
/// One for each request thread, made by the caller at start-up.
workers: []Worker,
request_threads: [Store.reader_count_max]std.Thread,
accept_thread: std.Thread,
/// Set by `stop`, so the accept thread ends at its next connection.
stopping: std.atomic.Value(bool),

/// What `start` needs.
pub const Options = struct {
    store: *Store,
    /// The port to listen on; 0 lets the system pick one (tests).
    port: u16,
    /// The web build's directory, or null to serve no files (every web path
    /// is then `404`).
    web: ?std.Io.Dir,
    io: std.Io,
    clock: *const fn (io: std.Io) store_module.time.Time,
    /// One for each of the store's readers.
    workers: []Worker,
};

pub const StartError = std.Io.net.IpAddress.ListenError || std.Thread.SpawnError;

const Server = @This();

/// How long the accept thread pauses after `accept` fails (out of file
/// handles, say), so it neither spins nor floods the log.
const accept_retry_pause_ms: i64 = 100;
/// The tries `stop` makes to wake the accept thread with a connection.
const stop_wake_count_max: u32 = 3;

/// Listens on `127.0.0.1` and starts the threads, in place: the threads hold
/// pointers into `server`, which must not move until `stop`.
pub fn start(server: *Server, options: *const Options) StartError!void {
    const reader_count = options.store.reader_count;
    std.debug.assert(reader_count >= 1);
    std.debug.assert(reader_count <= Store.reader_count_max);
    std.debug.assert(options.workers.len == reader_count);
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(options.port) };
    server.listener = try address.listen(options.io, .{
        .kernel_backlog = limits.connection_queue_count,
        // A restart may listen again at once, while closed connections wait.
        .reuse_address = true,
        .mode = .stream,
        .protocol = .tcp,
    });
    errdefer server.listener.deinit(options.io);

    server.site = .{
        .port = server.listener.socket.address.getPort(),
        .web = options.web,
        .io = options.io,
    };
    server.changes = .{ .store = options.store, .io = options.io, .clock = options.clock };
    server.connections.init();
    server.workers = options.workers;
    server.stopping = .init(false);

    const config: std.Thread.SpawnConfig = .{
        .stack_size = limits.thread_stack_bytes,
        .allocator = null,
    };
    var started_count: u8 = 0;
    errdefer {
        server.connections.close(options.io);
        for (server.request_threads[0..started_count]) |thread| thread.join();
    }
    while (started_count < reader_count) : (started_count += 1) {
        server.request_threads[started_count] = try std.Thread.spawn(config, request_loop, .{
            server, started_count,
        });
    }
    server.accept_thread = try std.Thread.spawn(config, accept_loop, .{server});
    std.debug.assert(server.site.port >= 1);
}

/// Stops taking connections, lets the request threads finish the ones
/// queued, and waits for every thread. Once only.
pub fn stop(server: *Server) void {
    const io = server.site.io;
    const reader_count = server.changes.store.reader_count;
    std.debug.assert(server.workers.len == reader_count);
    std.debug.assert(!server.stopping.swap(true, .acq_rel));
    // The accept thread waits in `accept`, which closing the listener does not
    // wake on macOS: one last connection wakes it, and it sees `stopping`.
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(server.site.port) };
    const options: std.Io.net.IpAddress.ConnectOptions = .{
        .mode = .stream,
        .protocol = .tcp,
        .timeout = .none,
    };
    for (0..stop_wake_count_max) |_| {
        if (address.connect(io, options)) |wake| {
            wake.close(io);
            break;
        } else |cause| {
            log.Logger.err("server cannot wake its accept thread: {t}", .{cause}, @src());
            io.sleep(.fromMilliseconds(accept_retry_pause_ms), .awake) catch {};
        }
    } else {
        log.Logger.err("server stops at the next connection", .{}, @src());
    }
    server.accept_thread.join();
    server.connections.close(io);
    for (server.request_threads[0..reader_count]) |thread| thread.join();
    server.listener.deinit(io);
}

/// The port the server listens on.
pub fn port(server: *const Server) u16 {
    std.debug.assert(server.site.port >= 1);
    return server.site.port;
}

/// The accept thread: takes each connection into the queue, or answers it
/// `503` at once when the queue is full, until `stop`.
fn accept_loop(server: *Server) void {
    const io = server.site.io;
    // A server loop: it ends only at `stop`.
    while (true) {
        const stream = server.listener.accept(io) catch |cause| {
            if (server.stopping.load(.acquire)) return;
            switch (cause) {
                // The client left before it was taken: nothing to do.
                error.ConnectionAborted => {},
                else => {
                    log.Logger.err("accept failed: {t}", .{cause}, @src());
                    io.sleep(.fromMilliseconds(accept_retry_pause_ms), .awake) catch {};
                },
            }
            continue;
        };
        if (server.stopping.load(.acquire)) {
            stream.close(io);
            return;
        }
        if (!server.connections.offer(io, stream)) accept_refuse(io, stream);
    }
}

/// Answers a connection the queue has no room for with `503`, then closes it,
/// never waiting on the client: this runs on the one accept thread.
fn accept_refuse(io: std.Io, stream: std.Io.net.Stream) void {
    defer stream.close(io);

    const answer = "HTTP/1.1 503 Service Unavailable\r\nconnection: close\r\n" ++
        "content-length: 0\r\n\r\n";
    var client: Client = undefined;
    var read_buffer: [1]u8 = undefined;
    client.init(stream.socket.handle, &read_buffer, &.{}) catch |cause| {
        log.Logger.err("cannot set a refused connection's options: {t}", .{cause}, @src());
        return;
    };
    client.writer.writeAll(answer) catch return; // The client left.
    client.finish_refused();
}

/// One request thread: serves each connection it takes with its own reader
/// and worker, until the queue closes.
fn request_loop(server: *Server, index: u8) void {
    const store = server.changes.store;
    std.debug.assert(index < store.reader_count);
    const reader = &store.readers[index];
    const worker = &server.workers[index];
    const io = server.site.io;
    while (server.connections.take(io)) |stream| {
        defer stream.close(io);

        var client: Client = undefined;
        const handle = stream.socket.handle;
        client.init(handle, &worker.head_buffer, &worker.answer_buffer) catch |cause| {
            log.Logger.err("cannot set a connection's options: {t}", .{cause}, @src());
            continue;
        };
        request.handle(
            &server.site,
            &server.changes,
            reader,
            worker,
            &client.reader,
            &client.writer,
        );
        client.finish();
    }
}

/// Sends `request_text` to `server` and reads the whole answer into
/// `answer_buffer`, until the server closes the connection.
fn test_send(
    server: *const Server,
    io: std.Io,
    request_text: []const u8,
    answer_buffer: []u8,
) ![]const u8 {
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(server.port()) };
    const options: std.Io.net.IpAddress.ConnectOptions = .{
        .mode = .stream,
        .protocol = .tcp,
        .timeout = .none,
    };
    const stream = try address.connect(io, options);
    defer stream.close(io);

    // A server that never answers fails the test rather than hang it.
    const timeout: std.c.timeval = .{ .sec = 10, .usec = 0 };
    const level = std.c.SOL.SOCKET;
    const handle = stream.socket.handle;
    try std.posix.setsockopt(handle, level, std.c.SO.RCVTIMEO, std.mem.asBytes(&timeout));

    var write_buffer: [256]u8 = undefined;
    var stream_writer = stream.writer(io, &write_buffer);
    try stream_writer.interface.writeAll(request_text);
    try stream_writer.interface.flush();
    var read_buffer: [256]u8 = undefined;
    var stream_reader = stream.reader(io, &read_buffer);
    var answer_writer: std.Io.Writer = .fixed(answer_buffer);
    _ = try stream_reader.interface.streamRemaining(&answer_writer);
    return answer_writer.buffered();
}

// A server on a free port answers one request over TCP, then stops.
test "the server answers a request over TCP and stops" {
    const io = std.testing.io;
    var directory = store_module.testing.temporary_directory();
    defer directory.cleanup();

    var board_store: Store = undefined;
    try store_module.testing.store_open(&board_store, &directory);
    defer board_store.close();

    const workers = try std.testing.allocator.alloc(Worker, board_store.reader_count);
    defer std.testing.allocator.free(workers);

    const server = try std.testing.allocator.create(Server);
    defer std.testing.allocator.destroy(server);

    try server.start(&.{
        .store = &board_store,
        .port = 0,
        .web = null,
        .io = io,
        .clock = store_module.time.clock_real,
        .workers = workers,
    });
    defer server.stop();

    var request_buffer: [256]u8 = undefined;
    const format = "GET /api/board HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\n\r\n";
    const request_text = try std.fmt.bufPrint(&request_buffer, format, .{server.port()});
    var answer_buffer: [4096]u8 = undefined;
    const answer = try test_send(server, io, request_text, &answer_buffer);
    try std.testing.expect(std.mem.startsWith(u8, answer, "HTTP/1.1 200 OK\r\n"));
    try std.testing.expect(std.mem.endsWith(u8, answer, "\r\n\r\n[]"));
}
