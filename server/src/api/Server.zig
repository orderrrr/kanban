//! The HTTP server on `127.0.0.1`: one thread accepts connections into a
//! bounded queue, answering `503` itself when it is full, and one request
//! thread for each of the store's readers serves them, one request each, then
//! closes them, except an events request, whose socket goes to the stream
//! pool. A request thread holds a connection for its one read and one answer
//! (design section 5, "the hand-off"; the threading model is the operator's
//! decision on the plan).

const std = @import("std");
const socket = @import("socket.zig");
const log = @import("log");
const board = @import("board");
const store_module = @import("store");
const Store = store_module.Store;
const limits = @import("limits.zig");
const request = @import("request.zig");
const Changes = @import("Changes.zig");
const Client = @import("Client.zig");
const Connections = @import("Connections.zig");
const Streams = @import("Streams.zig");
const Site = @import("Site.zig");
const McpCall = @import("McpCall.zig");
const Worker = @import("Worker.zig");
const respond = @import("respond.zig");

site: Site,
/// The shared writer, and the store whose readers the request threads use.
changes: Changes,
/// The event streams, which each committed change wakes.
streams: Streams,
connections: Connections,
listener: std.Io.net.Server,
/// One for each request thread, made by the caller at start-up.
workers: []Worker,
request_threads: [Store.reader_count_max]std.Thread,
accept_thread: std.Thread,
/// Writes every event stream: `Streams.run`.
stream_thread: std.Thread,
/// Set by `stop`; the accept thread sees it at its next look (`accept_loop`).
stopping: std.atomic.Value(bool),
/// The connections the accept thread took. A stop takes none of its own, as
/// a test checks.
accepted_count: std.atomic.Value(u64),
/// Each connection's socket settings: its read and write timeout, and its
/// send buffer.
client_settings: Client.Settings,

/// What `start` needs.
pub const Options = struct {
    store: *Store,
    /// The port to listen on; 0 lets the system pick one (tests).
    port: u16,
    /// The web build's directory, or null to serve no files (every web path
    /// is then `404`).
    web: ?std.Io.Dir,
    /// The MCP server's answer to a `POST /mcp`, or null to serve no MCP.
    mcp: ?McpCall.Handle,
    io: std.Io,
    clock: *const fn (io: std.Io) store_module.time.Time,
    /// One for each of the store's readers.
    workers: []Worker,
    /// Each connection's read and write timeout: `limits.socket_timeout_ms`,
    /// or a short one in tests. The first read waits at most
    /// `limits.first_byte_timeout_ms`.
    socket_timeout_ms: u32 = limits.socket_timeout_ms,
    /// Each served connection's send buffer, or null for the system's own (a
    /// refused connection always keeps the system's own). The system's own
    /// grows to hold a whole comment page, so a test sets a small one: an
    /// answer the client does not read then blocks the write until its
    /// timeout.
    send_buffer_bytes: ?u32 = null,
    /// The event streams' heartbeat and write timeout: the limits, or short
    /// ones in tests.
    stream_timings: Streams.Timings = .{},
    /// The most index rows one search reads: the cap, or fewer from
    /// `--search-rows`, so a test can reach it on a small board.
    search_row_count_max: u32,
};

pub const ListenError = error{
    /// Another program (another server, say) listens on the port.
    AddressInUse,
    /// The system would not make or bind the socket.
    ListenFailed,
};

pub const StartError = ListenError || std.Thread.SpawnError;

const Server = @This();

/// How long the accept thread pauses after its wait or `accept` fails (out of
/// file handles, say), so it neither spins nor floods the log.
const accept_retry_pause_ms: i64 = 100;
/// The longest the accept thread waits for a connection before it looks at
/// `stopping` again: how long a stop waits for it, but for a pause after a
/// failure. Closing the listener does not wake a waiting `accept` on macOS.
pub const accept_wait_ms: i32 = 100;

comptime {
    // 0 would spin the accept thread, and a negative wait has no end.
    std.debug.assert(accept_wait_ms >= 1);
}

/// Listens on `127.0.0.1` and starts the threads, in place: the threads hold
/// pointers into `server`, which must not move until `stop`.
pub fn start(server: *Server, options: *const Options) StartError!void {
    const reader_count = options.store.reader_count;
    std.debug.assert(options.socket_timeout_ms >= 1);
    if (options.send_buffer_bytes) |bytes| std.debug.assert(bytes >= 1);
    // A stuck stream write ends before the next heartbeat is due.
    std.debug.assert(options.stream_timings.write_timeout_ms >= 1);
    std.debug.assert(options.stream_timings.heartbeat_ms >
        options.stream_timings.write_timeout_ms);
    // A stream waits on a stuck client less than a request does: the one
    // stream thread serves every stream (`Streams.slot_join`).
    std.debug.assert(options.stream_timings.write_timeout_ms < options.socket_timeout_ms);
    std.debug.assert(reader_count >= 1);
    std.debug.assert(reader_count <= Store.reader_count_max);
    std.debug.assert(options.workers.len == reader_count);
    std.debug.assert(options.search_row_count_max >= 1);
    std.debug.assert(options.search_row_count_max <= board.limits.search_row_count_max);
    server.listener = try listener_open(options.port);
    errdefer server.listener.deinit(options.io);

    server.site = .{
        .port = server.listener.socket.address.getPort(),
        .web = options.web,
        .io = options.io,
        .mcp = options.mcp,
        .search_row_count_max = options.search_row_count_max,
    };
    server.streams = .{ .io = options.io, .timings = options.stream_timings };
    server.changes = .{
        .store = options.store,
        .streams = &server.streams,
        .io = options.io,
        .clock = options.clock,
    };
    server.connections.init();
    server.workers = options.workers;
    server.stopping = .init(false);
    server.accepted_count = .init(0);
    server.client_settings = .{
        .timeout_ms = options.socket_timeout_ms,
        .send_buffer_bytes = options.send_buffer_bytes,
    };

    const config: std.Thread.SpawnConfig = .{
        .stack_size = limits.thread_stack_bytes,
        .allocator = null,
    };
    // First, as it is easy to end if a later spawn fails (`stop`, `join`),
    // while the accept thread hands connections to the request threads and
    // the stream pool, so it starts last. A failed start has no accept
    // thread, so no stream is handed over before the pool stops. A stream
    // handed over before the stream thread runs waits in its slot until it
    // does.
    server.stream_thread = try std.Thread.spawn(config, Streams.run, .{&server.streams});
    errdefer {
        server.streams.stop();
        server.stream_thread.join();
    }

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

/// Stops taking connections, closes the event streams, lets the request
/// threads finish the ones queued, and waits for every thread. Once only. A
/// pass of the stream thread under way ends at its next stream, so the stop
/// waits for one stream's writes at most: three write timeouts (see
/// `Streams.stop`).
pub fn stop(server: *Server) void {
    const io = server.site.io;

    // `stop` runs on its caller's thread, which may be an io task: no cancel
    // may end it half done.
    const cancel_protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(cancel_protection);

    const reader_count = server.changes.store.reader_count;
    std.debug.assert(server.workers.len == reader_count);
    std.debug.assert(!server.stopping.swap(true, .acq_rel));
    // The accept thread sees `stopping` within `accept_wait_ms`, or one
    // `accept_retry_pause_ms` after a failure.
    server.accept_thread.join();
    // Before the request threads end: one still serving an events request
    // then gets `503`, not a slot that nobody writes. The stream thread
    // closes every stream as it ends.
    server.streams.stop();
    server.stream_thread.join();
    std.debug.assert(server.streams.closed());
    server.connections.close(io);
    for (server.request_threads[0..reader_count]) |thread| thread.join();
    server.listener.deinit(io);
}

/// Listens on `127.0.0.1:port` (0 lets the system pick one). The socket is
/// made here, not by `std.Io.net`, whose `reuse_address` sets `SO_REUSEPORT`
/// too: that would let a second server listen on the same port and take
/// requests meant for this one's board. `SO_REUSEADDR` alone still lets a
/// restart listen at once, while closed connections wait out `TIME_WAIT`.
pub fn listener_open(port_wanted: u16) ListenError!std.Io.net.Server {
    const handle = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
    if (handle < 0) return error.ListenFailed;
    errdefer _ = std.c.close(handle);

    const on: c_int = 1;
    socket.option_set(handle, std.c.SO.REUSEADDR, std.mem.asBytes(&on)) catch {
        return error.ListenFailed;
    };
    const loopback: u32 = std.mem.nativeToBig(u32, 0x7f00_0001); // 127.0.0.1
    var address: std.c.sockaddr.in = .{
        .port = std.mem.nativeToBig(u16, port_wanted),
        .addr = loopback,
    };
    const address_bytes: std.c.socklen_t = @sizeOf(std.c.sockaddr.in);
    if (std.c.bind(handle, @ptrCast(&address), address_bytes) != 0) {
        return switch (std.posix.errno(-1)) {
            .ADDRINUSE => error.AddressInUse,
            else => error.ListenFailed,
        };
    }
    if (std.c.listen(handle, limits.connection_queue_count) != 0) return error.ListenFailed;
    var bound_bytes = address_bytes;
    if (std.c.getsockname(handle, @ptrCast(&address), &bound_bytes) != 0) return error.ListenFailed;
    const port_bound = std.mem.bigToNative(u16, address.port);
    if (port_wanted != 0) std.debug.assert(port_bound == port_wanted);
    std.debug.assert(port_bound >= 1);
    return .{
        .socket = .{ .handle = handle, .address = .{ .ip4 = .loopback(port_bound) } },
        .options = {},
    };
}

/// A port no one listens on now: the system's pick for a listener that is
/// then closed, opened as the server opens its own. Another process could
/// take it before the one that asked for it listens; a server started on it
/// then fails to listen, and a client waiting for it times out.
pub fn port_free(io: std.Io) ListenError!u16 {
    var listener = try listener_open(0);
    defer listener.deinit(io);

    std.debug.assert(listener.socket.address == .ip4);
    const port_bound = listener.socket.address.getPort();
    std.debug.assert(port_bound >= 1);
    return port_bound;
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
    // Ends at the first look after `stop` sets `stopping`: at most
    // `accept_wait_ms` later, or one pause after a failure.
    while (!server.stopping.load(.acquire)) {
        const ready = server.accept_wait() catch |cause| {
            accept_pause(io, "waiting for a connection failed", cause);
            continue;
        };
        if (!ready) continue;
        const stream = server.listener.accept(io) catch |cause| {
            // The client left before it was taken: nothing to do.
            if (cause != error.ConnectionAborted) accept_pause(io, "accept failed", cause);
            continue;
        };
        // Counted for the tests: a stop takes no connection of its own.
        _ = server.accepted_count.fetchAdd(1, .monotonic);
        if (server.connections.offer(io, stream)) {
            // The queue took it: a request thread, or the stream pool it
            // hands the socket to, closes it.
        } else {
            accept_refuse(io, stream, server.client_settings.timeout_ms);
        }
    }
    std.debug.assert(server.stopping.load(.acquire));
}

/// Waits up to `accept_wait_ms` for a connection to take, and gives whether
/// one is there. The listener stays blocking, as Zig's `accept` takes
/// `EAGAIN` from a non-blocking one for a bug. So the `accept` after this
/// wait must not block: a connection reset in between stays in the queue,
/// and `accept` returns at once (the test "a connection reset before accept
/// does not block accept" holds this on the system it runs on).
fn accept_wait(server: *const Server) std.posix.PollError!bool {
    std.debug.assert(server.listener.socket.handle >= 0);
    var poll_fds = [1]std.posix.pollfd{.{
        .fd = server.listener.socket.handle,
        .events = std.posix.POLL.IN,
        .revents = 0,
    }};
    const ready_count = try std.posix.poll(&poll_fds, accept_wait_ms);
    std.debug.assert(ready_count <= poll_fds.len);
    // The handle is the open listener's: a closed one is a bug here. The
    // other flags are the socket's own state: `accept` reports them.
    std.debug.assert(poll_fds[0].revents & std.posix.POLL.NVAL == 0);
    return ready_count == 1;
}

/// Logs a failed wait or `accept` and pauses, so the accept loop neither
/// spins nor floods the log.
fn accept_pause(io: std.Io, comptime failure: []const u8, cause: anyerror) void {
    comptime std.debug.assert(failure.len >= 1);
    log.Logger.err(failure ++ ": {t}", .{cause}, @src());
    // The accept thread is a `std.Thread`, not an io task: nothing cancels
    // this sleep.
    io.sleep(.fromMilliseconds(accept_retry_pause_ms), .awake) catch unreachable;
}

/// Answers a connection the queue has no room for with `503`, then closes it,
/// never waiting on the client: this runs on the one accept thread.
fn accept_refuse(io: std.Io, stream: std.Io.net.Stream, timeout_ms: u32) void {
    defer stream.close(io);

    var client: Client = undefined;
    var read_buffer: [1]u8 = undefined;
    const settings: Client.Settings = .{ .timeout_ms = timeout_ms };
    client.init(stream.socket.handle, &read_buffer, &.{}, settings) catch |cause| {
        log.Logger.err("cannot set a refused connection's options: {t}", .{cause}, @src());
        return;
    };
    client.writer.writeAll(respond.busy) catch return; // The client left.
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
        // This thread closes the socket, unless the request hands it to the
        // stream pool.
        var client: Client = undefined;
        client.init(
            stream.socket.handle,
            &worker.head_buffer,
            &worker.answer_buffer,
            server.client_settings,
        ) catch |cause| {
            log.Logger.err("cannot set a connection's options: {t}", .{cause}, @src());
            stream.close(io);
            continue;
        };
        const served: request.Served = .{
            .site = &server.site,
            .changes = &server.changes,
            .reader = reader,
            .worker = worker,
            .stream = stream,
        };
        const ending = request.handle(&served, &client.reader, &client.writer);
        switch (ending) {
            .answered => {
                client.finish();
                stream.close(io);
            },
            // The stream pool owns the socket now, and closes it. Nothing was
            // written to it here: the pool writes the stream's head.
            .handed_off => std.debug.assert(client.writer.end == 0),
        }
    }
}

// The server's tests over TCP, in a file of their own.
test {
    _ = @import("test_tcp.zig");
}
