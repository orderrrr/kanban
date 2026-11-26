//! The event streams (`GET /api/events`, design section 5): a fixed pool of
//! slots, one for each open stream, written by one stream thread. A request
//! thread hands a stream's socket over with `offer` and goes back to its
//! queue at once; neither it nor a change ever waits on a stream's socket.

const std = @import("std");
const socket = @import("socket.zig");
const limits = @import("limits.zig");

const Stream = std.Io.net.Stream;
const test_http = @import("test_http.zig");

/// Each open stream; null is a free slot.
slots: [limits.stream_count_max]?Slot = @splat(null),
/// Held for each read or change of the slots, `change_id` and `stopping`,
/// never across a write to a socket.
mutex: std.Io.Mutex = .init,
/// Wakes the stream thread when a stream joins, a change is committed, or
/// the pool stops. The stream thread is its only waiter, so `signal` is
/// enough.
condition: std.Io.Condition = .init,
/// The changes committed since start-up: the ID of the newest event.
change_id: u64 = 0,
/// Set once, under `mutex`, when the pool stops: no more streams are taken.
stopping: bool = false,
/// The io the mutex and condition use: the stream thread is a `std.Thread`,
/// not an io task.
io: std.Io,
/// The heartbeat and the write timeout: the limits, or short ones in tests.
timings: Timings = .{},

/// How often the stream thread writes the heartbeat, and how long one write
/// may wait. The defaults are the limits; tests make them short.
pub const Timings = struct {
    /// How often the stream thread writes the heartbeat and checks for
    /// clients that left.
    heartbeat_ms: u32 = limits.stream_heartbeat_ms,
    /// Each stream's write timeout, set when it joins.
    write_timeout_ms: u32 = limits.stream_write_timeout_ms,
};

/// One open stream, whose socket the pool owns and closes.
const Slot = struct {
    stream: Stream,
    phase: Phase,

    /// Closes the slot's stream, which the client sees as the end.
    fn close(slot: *const Slot, io: std.Io) void {
        slot.stream.close(io);
    }
};

/// Where a stream is.
const Phase = union(enum) {
    /// Its head is not sent yet. The value is `change_id` when it joined: it
    /// gets only later changes.
    joining: u64,
    /// Its head is sent: it gets every change.
    live,
};

/// What one stream gets in one pass of the stream thread.
const SlotWrite = struct {
    /// Whether it is joining: it gets its write timeout and head first.
    head: bool,
    /// Whether it is owed this pass's event.
    event: bool,
};

/// Why the stream thread woke: a pass to write, or the stop.
const Wake = union(enum) {
    pass: Pass,
    stop,
};

/// One pass of the stream thread, decided under the mutex so that its
/// writes go out without it.
const Pass = struct {
    /// What each slot gets; null for a slot that was free at the start.
    slots: [limits.stream_count_max]?SlotWrite,
    /// The newest change: the ID of the pass's event.
    change_id: u64,
    /// Whether the heartbeat is due in this pass.
    heartbeat_due: bool,
};

const Streams = @This();

/// The longest text the pool writes in one go: a joining stream's head and
/// reconnect time, an event or a heartbeat. Any local socket buffer takes it
/// whole in one send, so a short send means a stuck client.
const text_bytes_max: u32 = 512;

/// Each stream's answer head. It has no length: the stream ends only when
/// one side closes it.
const head_text = "HTTP/1.1 200 OK\r\n" ++
    "content-type: text/event-stream\r\n" ++
    "cache-control: no-store\r\n" ++
    "x-content-type-options: nosniff\r\n" ++
    "connection: close\r\n\r\n";
/// The stream's first field: the reconnect time (`limits.stream_retry_ms`),
/// which `EventSource` takes and dispatches no event for.
const retry_text = std.fmt.comptimePrint("retry: {d}\n\n", .{limits.stream_retry_ms});
/// What a joining stream gets, in one send: its head, then its reconnect
/// time.
const join_text = head_text ++ retry_text;
/// The heartbeat: a comment line, which `EventSource` ignores. It keeps a
/// proxy from closing an idle stream.
const heartbeat_text = ":\n\n";
/// The event for a change, with its ID. The data is not empty, as
/// `EventSource` drops an event with empty data; it carries no board data.
const event_format = "id: {d}\nevent: changed\ndata: {{}}\n\n";
/// The longest event: the longest ID.
const event_bytes_max: u32 = std.fmt.count(event_format, .{std.math.maxInt(u64)});

comptime {
    // The pool's slots fit its share of the memory beyond the request
    // threads (`limits.streams_kib_max`).
    std.debug.assert(@sizeOf(Streams) <= limits.streams_kib_max * 1024);
    // Each text goes out in one send.
    std.debug.assert(join_text.len <= text_bytes_max);
    std.debug.assert(event_bytes_max <= text_bytes_max);
}

/// Takes `stream` into a free slot and wakes the stream thread, which writes
/// its head. False when every slot is full or the pool is stopping: the
/// caller then still owns `stream`, and answers `503`.
pub fn offer(streams: *Streams, stream: Stream) bool {
    const handle = stream.socket.handle;
    std.debug.assert(handle >= 0);
    streams.mutex.lockUncancelable(streams.io);
    defer streams.mutex.unlock(streams.io);

    if (streams.stopping) return false;
    var index_free: ?u32 = null;
    for (&streams.slots, 0..) |*slot, index| {
        if (slot.*) |open| {
            // One socket in two slots would be written and closed twice.
            std.debug.assert(open.stream.socket.handle != handle);
        } else if (index_free == null) {
            index_free = @intCast(index);
        }
    }
    const index = index_free orelse return false;
    const slot = &streams.slots[index];
    std.debug.assert(slot.* == null);
    slot.* = .{ .stream = stream, .phase = .{ .joining = streams.change_id } };
    std.debug.assert(slot.*.?.stream.socket.handle == handle);
    streams.condition.signal(streams.io);
    return true;
}

/// Counts one committed change and wakes the stream thread, which sends
/// every stream that joined before it one event with the newest count as its
/// ID. It never waits on a socket: the thread writes outside the mutex.
pub fn changed(streams: *Streams) void {
    streams.mutex.lockUncancelable(streams.io);
    defer streams.mutex.unlock(streams.io);

    // A count that wrapped would send old IDs again. At a million changes
    // a second, `u64` lasts over 500,000 years.
    std.debug.assert(streams.change_id < std.math.maxInt(u64));
    streams.change_id += 1;
    streams.condition.signal(streams.io);
}

/// Stops the pool: no more streams are taken, and the stream thread ends at
/// its next wake, without writing more, and closes every stream. The server
/// calls it once, when it stops, before its request threads end: a request
/// still running that hands a stream over then gets a refusal (`503`), not a
/// slot that nobody writes. A pass under way ends at its next stream, so the
/// stop waits for one stream's writes at most: three write timeouts (3 s).
pub fn stop(streams: *Streams) void {
    streams.mutex.lockUncancelable(streams.io);
    defer streams.mutex.unlock(streams.io);

    std.debug.assert(!streams.stopping);
    streams.stopping = true;
    streams.condition.signal(streams.io);
}

/// Whether the pool has stopped and holds no stream. After the stream thread
/// ends, every stream it held is closed. It only reads, under the mutex.
pub fn closed(streams: *Streams) bool {
    streams.mutex.lockUncancelable(streams.io);
    defer streams.mutex.unlock(streams.io);

    if (!streams.stopping) return false;
    for (streams.slots) |slot| {
        if (slot != null) return false;
    }
    return true;
}

/// The stream thread: until `stop`, waits for a stream to join, a change or
/// the heartbeat, then writes each stream what it is owed. On `stop` it
/// closes every stream.
pub fn run(streams: *Streams) void {
    // A stuck write ends before the next heartbeat is due.
    std.debug.assert(streams.timings.heartbeat_ms > streams.timings.write_timeout_ms);
    // The newest change that the live streams have had.
    var sent_id: u64 = sent_id: {
        streams.mutex.lockUncancelable(streams.io);
        defer streams.mutex.unlock(streams.io);

        break :sent_id streams.change_id;
    };
    var heartbeat_at = streams.heartbeat_next();
    // A server loop: it ends only at `stop`, which `close_all` asserts.
    while (true) {
        switch (streams.pass_wait(sent_id, heartbeat_at)) {
            .stop => break,
            .pass => |pass| {
                std.debug.assert(pass.change_id >= sent_id);
                streams.pass_write(&pass);
                sent_id = pass.change_id;
                if (pass.heartbeat_due) heartbeat_at = streams.heartbeat_next();
            },
        }
    }
    streams.close_all();
}

/// When the next heartbeat is due: `heartbeat_ms` from now.
fn heartbeat_next(streams: *const Streams) std.Io.Clock.Timestamp {
    std.debug.assert(streams.timings.heartbeat_ms >= 1);
    const duration: std.Io.Clock.Duration = .{
        .raw = .fromMilliseconds(streams.timings.heartbeat_ms),
        .clock = .awake,
    };
    return .fromNow(streams.io, duration);
}

/// Waits, once, until a stream is joining, a change is newer than
/// `sent_id`, the heartbeat at `heartbeat_at` is due, or the pool stops; then
/// gives what each stream gets, and marks the joining ones live; or the stop.
/// A wake with nothing to do (the condition may wake for no reason) gives a
/// pass that writes nothing, and `run` waits again.
fn pass_wait(streams: *Streams, sent_id: u64, heartbeat_at: std.Io.Clock.Timestamp) Wake {
    const io = streams.io;
    streams.mutex.lockUncancelable(io);
    defer streams.mutex.unlock(io);

    if (streams.stopping) return .stop;
    if (streams.pass_wait_idle(sent_id, heartbeat_at)) {
        // Woken by `offer`, `changed`, `stop` or the heartbeat's time.
        const timeout: std.Io.Timeout = .{ .deadline = heartbeat_at };
        streams.condition.waitTimeout(io, &streams.mutex, timeout) catch |cause| {
            switch (cause) {
                // The heartbeat is due: the pass sees it.
                error.Timeout => {},
                // The stream thread is a `std.Thread`, not an io task.
                error.Canceled => unreachable,
            }
        };
        if (streams.stopping) return .stop;
    }
    std.debug.assert(streams.change_id >= sent_id);
    var pass: Pass = .{
        .slots = @splat(null),
        .change_id = streams.change_id,
        .heartbeat_due = heartbeat_at.untilNow(io).raw.nanoseconds >= 0,
    };
    for (&streams.slots, &pass.slots) |*slot, *write| {
        if (slot.*) |*open| {
            write.* = switch (open.phase) {
                // A joining stream is owed the changes after it joined, which
                // may be after `sent_id`: it can join while the last pass
                // writes.
                .joining => |joined_id| joining: {
                    std.debug.assert(joined_id <= pass.change_id);
                    break :joining .{ .head = true, .event = pass.change_id > joined_id };
                },
                .live => .{ .head = false, .event = pass.change_id > sent_id },
            };
            open.phase = .live;
        }
    }
    std.debug.assert(!streams.joining_any());
    return .{ .pass = pass };
}

/// Whether the stream thread has nothing to do: no joining stream, no change
/// newer than `sent_id`, and the heartbeat at `heartbeat_at` not due yet.
/// Under the mutex.
fn pass_wait_idle(
    streams: *const Streams,
    sent_id: u64,
    heartbeat_at: std.Io.Clock.Timestamp,
) bool {
    std.debug.assert(streams.change_id >= sent_id);
    const change_due = streams.change_id > sent_id;
    const heartbeat_due = heartbeat_at.untilNow(streams.io).raw.nanoseconds >= 0;
    return !change_due and !heartbeat_due and !streams.joining_any();
}

/// Whether a stream waits for its head. Under the mutex.
fn joining_any(streams: *const Streams) bool {
    for (streams.slots) |slot| {
        const open = slot orelse continue;
        if (open.phase == .joining) return true;
    }
    return false;
}

/// Writes one pass, stream by stream (`slot_pass`), outside the mutex. Each
/// stream's writes wait one write timeout at most each, so with every stream
/// stuck the pass takes about `stream_count_max` write timeouts (see
/// `limits`). A stop ends the pass at its next stream.
fn pass_write(streams: *Streams, pass: *const Pass) void {
    var event_buffer: [event_bytes_max]u8 = undefined;
    // `event_bytes_max` is counted from the same format with the longest ID.
    const event = std.fmt.bufPrint(&event_buffer, event_format, .{pass.change_id}) catch
        unreachable;
    for (pass.slots, 0..) |slot_write_wanted, index_usize| {
        const write = slot_write_wanted orelse continue;
        // A stop ends the pass here, before this stream's writes: `stopping`
        // stays set, so the next `pass_wait` gives the stop. One more lock
        // for each stream with work, small next to its write.
        if (streams.stopping_now()) return;
        // Event IDs start at 1: an event goes out only after a change.
        if (write.event) std.debug.assert(pass.change_id >= 1);
        const index: u32 = @intCast(index_usize);
        streams.slot_pass(index, write, event, pass.heartbeat_due) catch |cause| switch (cause) {
            // The slot was freed: its page reconnects.
            error.StreamGone => {},
        };
    }
}

/// Writes the stream in slot `index` what this pass owes it: its write
/// timeout and head when it joins, the event, then, at the heartbeat, frees
/// it if its client left, or writes it the heartbeat. `StreamGone` when the
/// slot was freed on the way.
fn slot_pass(
    streams: *Streams,
    index: u32,
    write: SlotWrite,
    event: []const u8,
    heartbeat_due: bool,
) error{StreamGone}!void {
    std.debug.assert(index < limits.stream_count_max);
    std.debug.assert(event.len >= 1);
    if (write.head) try streams.slot_join(index);
    if (write.event) try streams.slot_write(index, event);
    if (!heartbeat_due) return;
    if (streams.slot_gone(index)) {
        streams.slot_free(index);
        return error.StreamGone;
    }
    try streams.slot_write(index, heartbeat_text);
}

/// Whether the pool has begun to stop, read under the mutex.
fn stopping_now(streams: *Streams) bool {
    streams.mutex.lockUncancelable(streams.io);
    defer streams.mutex.unlock(streams.io);

    return streams.stopping;
}

/// Sets the socket options of the stream joining in slot `index`
/// (`socket.options_set`) and writes its head and `retry` field. `StreamGone`
/// when the slot was freed.
fn slot_join(streams: *Streams, index: u32) error{StreamGone}!void {
    std.debug.assert(index < limits.stream_count_max);
    // Only the stream thread frees a slot, and it passes one it found open.
    const open = streams.slots[index] orelse unreachable;
    // The request thread set this socket's timeouts for a request. The one
    // stream thread writes to every stream, so a stuck client must hold it
    // for less than that (`limits.stream_write_timeout_ms`). The pool never
    // waits on a read (`slot_gone` peeks with `MSG.DONTWAIT`): the read
    // timeout takes the same value only as `options_set` sets both.
    const timeout_ms = streams.timings.write_timeout_ms;
    const timeouts: socket.Timeouts = .{
        .read_timeout_ms = timeout_ms,
        .write_timeout_ms = timeout_ms,
    };
    socket.options_set(open.stream.socket.handle, timeouts) catch |cause| switch (cause) {
        // The client has gone already.
        error.SocketOption => {
            streams.slot_free(index);
            return error.StreamGone;
        },
    };
    try streams.slot_write(index, join_text);
}

/// Closes every open stream, once the pool has stopped: their clients see
/// the end.
fn close_all(streams: *Streams) void {
    const closing = closing: {
        streams.mutex.lockUncancelable(streams.io);
        defer streams.mutex.unlock(streams.io);

        std.debug.assert(streams.stopping);
        // The copy is safe: `offer` refuses once `stopping` is set, so no
        // slot fills after this.
        const closing = streams.slots;
        streams.slots = @splat(null);
        break :closing closing;
    };
    for (closing) |slot| {
        const open = slot orelse continue;
        std.debug.assert(open.stream.socket.handle >= 0);
        // Closed outside the mutex, as in `slot_free`: the pool does no I/O
        // under it.
        open.close(streams.io);
    }
}

/// Sends `text` to the stream in slot `index`, in either phase (its head
/// goes out through here too), waiting at most its write timeout. A
/// timed-out write, or a client that has gone, frees the slot:
/// `StreamGone`. Only the stream thread calls it, outside the mutex: no
/// other thread changes an open slot.
fn slot_write(streams: *Streams, index: u32, text: []const u8) error{StreamGone}!void {
    std.debug.assert(index < limits.stream_count_max);
    std.debug.assert(text.len >= 1);
    std.debug.assert(text.len <= text_bytes_max);
    // Only the stream thread frees a slot, and it passes one it found open.
    const open = streams.slots[index] orelse unreachable;
    std.debug.assert(open.stream.socket.handle >= 0);
    // One send, so a client that reads a byte at a time holds the thread for
    // one write timeout, not one for each byte.
    send_once(open.stream.socket.handle, text) catch |cause| switch (cause) {
        // The client is stuck or has left: its page reconnects.
        error.WriteFailed => {
            streams.slot_free(index);
            return error.StreamGone;
        },
    };
}

/// Sends all of `bytes` on `handle` in one call, waiting at most the
/// socket's write timeout once. A short send, a timed-out one, or a client
/// that has gone is `WriteFailed`: the pool's texts fit a socket buffer
/// whole, so only a stuck or slow client takes less.
fn send_once(handle: std.posix.fd_t, bytes: []const u8) error{WriteFailed}!void {
    std.debug.assert(handle >= 0);
    std.debug.assert(bytes.len >= 1);
    const result = std.c.send(handle, bytes.ptr, bytes.len, socket.send_flags);
    if (result < 0) {
        return switch (std.posix.errno(result)) {
            // The handle is the pool's own open socket, and the bytes its
            // own text: these are bugs.
            .BADF, .NOTSOCK, .FAULT, .INVAL, .DESTADDRREQ, .MSGSIZE, .OPNOTSUPP => unreachable,
            // The timeout (`AGAIN`), a client that left (`PIPE`,
            // `CONNRESET`), or a signal (no handler here interrupts these
            // threads).
            else => error.WriteFailed,
        };
    }
    const bytes_sent: usize = @intCast(result);
    std.debug.assert(bytes_sent <= bytes.len);
    if (bytes_sent != bytes.len) return error.WriteFailed;
}

/// Frees slot `index` and closes its stream. Only the stream thread frees a
/// slot.
fn slot_free(streams: *Streams, index: u32) void {
    std.debug.assert(index < limits.stream_count_max);
    const open = open: {
        streams.mutex.lockUncancelable(streams.io);
        defer streams.mutex.unlock(streams.io);

        // Only the stream thread frees a slot, and it passes one it found
        // open.
        const open = streams.slots[index] orelse unreachable;
        std.debug.assert(open.stream.socket.handle >= 0);
        streams.slots[index] = null;
        break :open open;
    };
    // Closed outside the mutex, which guards the slots only: the pool does no
    // I/O under it, so `offer` and `changed` never wait behind a socket.
    open.close(streams.io);
}

/// Whether the client of slot `index` has closed its end, found without
/// waiting: a one-byte peek, which leaves any bytes queued, so the stream is
/// left as it is. The end (a read of 0 bytes) or a reset is gone; bytes
/// waiting, or none yet, are not. A client sends nothing after its request,
/// so bytes waiting are rare; if it then closed, a later write finds it
/// instead. Only the stream thread calls it, outside the mutex.
fn slot_gone(streams: *const Streams, index: u32) bool {
    std.debug.assert(index < limits.stream_count_max);
    // Only the stream thread frees a slot, and it passes one it found open.
    const open = streams.slots[index] orelse unreachable;
    std.debug.assert(open.stream.socket.handle >= 0);
    var byte: [1]u8 = undefined;
    const flags = std.c.MSG.PEEK | std.c.MSG.DONTWAIT;
    const result = std.c.recv(open.stream.socket.handle, &byte, byte.len, flags);
    std.debug.assert(result <= @as(isize, byte.len));
    if (result > 0) return false;
    if (result == 0) return true;
    return switch (std.posix.errno(result)) {
        // Nothing has arrived: the client is still there.
        .AGAIN => false,
        // A peek that does not wait is interrupted only in theory; the next
        // heartbeat checks again.
        .INTR => false,
        // The handle is the pool's own open socket, and the buffer is its
        // own: these are bugs.
        .BADF, .NOTSOCK, .FAULT, .INVAL => unreachable,
        // A reset, or a connection that broke: the client has gone.
        else => true,
    };
}

/// The short write timeout of the tests' streams.
const test_write_timeout_ms: u32 = 50;
/// A heartbeat that never comes within a test, for the tests of other
/// texts.
const test_heartbeat_off_ms: u32 = 60_000;
/// A short heartbeat, for the tests of the heartbeat.
const test_heartbeat_ms: u32 = 100;

/// A pool for a test, with the tests' write timeout and `heartbeat_ms`.
fn test_streams(heartbeat_ms: u32) Streams {
    return .{
        .io = std.testing.io,
        .timings = .{ .heartbeat_ms = heartbeat_ms, .write_timeout_ms = test_write_timeout_ms },
    };
}

/// Starts the stream thread on `streams`; the test stops it, and frees its
/// flag, with `test_stop`. A test starts it before it opens a pair: a pair
/// opened after it leaves nothing open if a step fails, as the stop closes
/// every pool end offered. A test that opens a pair before it starts the
/// thread closes the pair's pool end itself until the pool takes it (an
/// `errdefer`, as in the stuck-stream test), and the pool's streams until
/// the thread runs (`test_stuck_offer`, then `test_close_unrun`).
fn test_start(streams: *Streams) !test_http.Watched {
    return test_http.Watched.start(run, .{streams});
}

/// Stops the stream thread and waits for it, `test_http.thread_wait_ms` at
/// most: every slot is then closed. A stop that hangs ends the test run with
/// a panic, as this may run in a `defer`, so it fails rather than hangs.
fn test_stop(streams: *Streams, thread: test_http.Watched) void {
    streams.stop();
    thread.join_within() catch |cause| switch (cause) {
        error.TestTimedOut => std.debug.panic("the stream thread did not stop", .{}),
    };
}

/// Waits, for a bounded time, until the stream in slot `index` is live: the
/// stream thread has begun the pass that writes its head.
fn test_wait_live(streams: *Streams, index: u32) !void {
    std.debug.assert(index < limits.stream_count_max);
    for (0..1_000) |_| {
        {
            streams.mutex.lockUncancelable(streams.io);
            defer streams.mutex.unlock(streams.io);

            const open = streams.slots[index] orelse return error.TestUnexpectedResult;
            if (open.phase == .live) return;
        }
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestTimedOut;
}

/// Checks, under the mutex, that the stream in slot `index` is live now,
/// without waiting for it.
fn test_expect_live(streams: *Streams, index: u32) !void {
    std.debug.assert(index < limits.stream_count_max);
    streams.mutex.lockUncancelable(streams.io);
    defer streams.mutex.unlock(streams.io);

    const open = streams.slots[index] orelse return error.TestUnexpectedResult;
    try std.testing.expect(open.phase == .live);
}

/// The event a change with `id` gives, as the client reads it: a copy of
/// the format kept apart from `event_format` on purpose, so a change there
/// fails the tests.
fn test_event(buffer: []u8, id: u64) ![]const u8 {
    return std.fmt.bufPrint(buffer, "id: {d}\nevent: changed\ndata: {{}}\n\n", .{id});
}

/// A connected pair over loopback TCP, as a browser's stream is: the pool's
/// end, with the stream options and the tests' write timeout, and the
/// client's end. Over TCP, unlike a local pair, a write to a client that
/// closed its end still succeeds once.
const TestTcpPair = struct {
    pool: Stream,
    client: Stream,

    fn open() !TestTcpPair {
        var listener = try @import("Server.zig").listener_open(0);
        defer listener.deinit(std.testing.io);

        const address: std.Io.net.IpAddress = .{
            .ip4 = .loopback(listener.socket.address.getPort()),
        };
        const options: std.Io.net.IpAddress.ConnectOptions = .{
            .mode = .stream,
            .protocol = .tcp,
            .timeout = .none,
        };
        const client = try address.connect(std.testing.io, options);
        errdefer client.close(std.testing.io);
        const pool = try listener.accept(std.testing.io);
        errdefer pool.close(std.testing.io);

        try socket.options_set(pool.socket.handle, .{
            .read_timeout_ms = test_write_timeout_ms,
            .write_timeout_ms = test_write_timeout_ms,
        });
        return .{ .pool = pool, .client = client };
    }
};

/// Opens pairs whose clients never read, fills them, and offers them all to
/// `streams` before its thread runs. The pool then holds every pool end,
/// and the caller closes the client ends. On a failure it closes all it
/// opened, the pool's streams included.
fn test_stuck_offer(streams: *Streams, stuck: []TestPair) !void {
    // The pool holds them all.
    std.debug.assert(stuck.len >= 1);
    std.debug.assert(stuck.len <= limits.stream_count_max);
    var opened_count: u32 = 0;
    errdefer for (stuck[0..opened_count]) |pair| pair.client_close();
    // The test closes each pool end that the pool has not taken.
    // `test_offer` closes a refused one itself, so it counts as taken.
    var offered_count: u32 = 0;
    errdefer for (stuck[offered_count..opened_count]) |pair| pair.pool.close(std.testing.io);
    errdefer test_close_unrun(streams);
    for (stuck) |*pair| {
        pair.* = try TestPair.open();
        opened_count += 1;
        try pair.fill();
    }
    for (stuck) |pair| {
        offered_count += 1;
        try test_offer(streams, pair.pool);
    }
}

/// Closes the streams of a pool whose thread never ran: no thread runs, so
/// the test may close them itself (`stop` first, as `close_all` asserts).
fn test_close_unrun(streams: *Streams) void {
    streams.stop();
    streams.close_all();
}

/// Hands `pool` to `streams`; a refusal closes it and fails the test.
fn test_offer(streams: *Streams, pool: Stream) !void {
    if (streams.offer(pool)) return;
    pool.close(std.testing.io);
    return error.TestUnexpectedResult;
}

/// Waits, for a bounded time, until the peek finds the client of slot
/// `index` gone: the client's close takes a moment to arrive.
fn test_wait_gone(streams: *const Streams, index: u32) !void {
    std.debug.assert(index < limits.stream_count_max);
    for (0..1_000) |_| {
        if (streams.slot_gone(index)) return;
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestTimedOut;
}

/// A connected pair of local sockets: the pool's end, with the stream
/// options and a short write timeout, and the client's end, which the test
/// reads with a read timeout so a missing write fails rather than hangs.
const TestPair = struct {
    pool: Stream,
    client: Stream,

    fn open() !TestPair {
        var handles: [2]std.posix.fd_t = undefined;
        if (std.c.socketpair(std.c.AF.UNIX, std.c.SOCK.STREAM, 0, &handles) != 0) {
            return error.TestUnexpectedResult;
        }
        const pair: TestPair = .{
            .pool = test_http.stream_fake(handles[0]),
            .client = test_http.stream_fake(handles[1]),
        };
        errdefer pair.pool.close(std.testing.io);
        errdefer pair.client_close();

        try socket.options_set(handles[0], .{
            .read_timeout_ms = test_write_timeout_ms,
            .write_timeout_ms = test_write_timeout_ms,
        });
        try socket.options_set(handles[1], .{
            .read_timeout_ms = 1_000,
            .write_timeout_ms = 1_000,
        });
        return pair;
    }

    /// Reads exactly `expected.len` bytes and checks they are `expected`.
    fn expect_read(pair: *const TestPair, expected: []const u8) !void {
        var buffer: [256]u8 = undefined;
        const read = try pair.read_exact(&buffer, expected.len);
        try std.testing.expectEqualStrings(expected, read);
    }

    /// Reads exactly `bytes_wanted` bytes into `buffer`.
    fn read_exact(pair: *const TestPair, buffer: []u8, bytes_wanted: usize) ![]const u8 {
        std.debug.assert(bytes_wanted <= buffer.len);
        var bytes_read: usize = 0;
        // Each read gives a byte at least, or fails.
        for (0..bytes_wanted) |_| {
            if (bytes_read == bytes_wanted) break;
            const rest = buffer[bytes_read..bytes_wanted];
            const bytes_read_once = try std.posix.read(pair.client.socket.handle, rest);
            if (bytes_read_once == 0) return error.EndOfStream;
            bytes_read += bytes_read_once;
        }
        std.debug.assert(bytes_read == bytes_wanted);
        return buffer[0..bytes_wanted];
    }

    /// The size of each of `fill`'s sends.
    const fill_text_bytes: u32 = 4096;
    /// The most sends `fill` makes: past any local socket buffer.
    const fill_send_count_max: u32 = 1024;

    /// Fills the pool's end until the client's socket buffer takes no more,
    /// so the pool's next write waits its whole timeout.
    fn fill(pair: *const TestPair) !void {
        const text: [fill_text_bytes]u8 = @splat(':');
        const flags = socket.send_flags | std.c.MSG.DONTWAIT;
        for (0..fill_send_count_max) |_| {
            const result = std.c.send(pair.pool.socket.handle, &text, text.len, flags);
            if (result < 0) {
                // Only a full buffer is the state the test needs.
                if (std.posix.errno(result) == .AGAIN) return;
                return error.TestUnexpectedResult;
            }
        }
        return error.TestUnexpectedResult;
    }

    /// Reads what the pool sent until the end, which the pool's close gives:
    /// at most `bytes_max`, so a pool that never closes fails the read's
    /// timeout rather than hang.
    fn expect_end(pair: *const TestPair, bytes_max: usize) !void {
        var buffer: [64 * 1024]u8 = undefined;
        var bytes_read: usize = 0;
        // Each read gives a byte at least, the end, or fails.
        for (0..bytes_max + 1) |_| {
            const count = try std.posix.read(pair.client.socket.handle, &buffer);
            if (count == 0) return;
            bytes_read += count;
            if (bytes_read > bytes_max) break;
        }
        return error.TestUnexpectedResult;
    }

    /// Reads what `fill` sent until the end: every byte is the fill's, so
    /// the pool wrote nothing after it.
    fn expect_end_fill(pair: *const TestPair) !void {
        var buffer: [64 * 1024]u8 = undefined;
        // Each read gives a byte at least, or the end.
        for (0..fill_send_count_max * fill_text_bytes + 1) |_| {
            const count = try std.posix.read(pair.client.socket.handle, &buffer);
            if (count == 0) return;
            for (buffer[0..count]) |byte| try std.testing.expectEqual(':', byte);
        }
        return error.TestUnexpectedResult;
    }

    /// Closes the client's end.
    fn client_close(pair: *const TestPair) void {
        pair.client.close(std.testing.io);
    }
};

// What the pool writes reaches the client exactly, and the slot stays open.
test "a slot write reaches its client" {
    var streams = test_streams(test_heartbeat_off_ms);
    const pair = try TestPair.open();
    defer pair.client_close();
    try test_offer(&streams, pair.pool);
    defer if (streams.slots[0] != null) streams.slot_free(0);

    try streams.slot_write(0, "id: 1\n");
    try pair.expect_read("id: 1\n");
    try std.testing.expect(streams.slots[0] != null);
}

// A client that has gone frees its slot at the next write.
test "a slot write to a client that left frees the slot" {
    var streams = test_streams(test_heartbeat_off_ms);
    const pair = try TestPair.open();
    {
        errdefer pair.client_close();
        try test_offer(&streams, pair.pool);
    }
    defer if (streams.slots[0] != null) streams.slot_free(0);
    pair.client_close();

    try std.testing.expectError(error.StreamGone, streams.slot_write(0, ":\n\n"));
    try std.testing.expectEqual(null, streams.slots[0]);
}

// A client that never reads fills its socket buffer, one heartbeat at a
// time; the write that no longer fits waits the write timeout, fails, and
// frees the slot, closing its socket: the client then reads what was sent,
// and the end.
test "a slot write to a client that never reads frees the slot after the timeout" {
    var streams = test_streams(test_heartbeat_off_ms);
    const pair = try TestPair.open();
    defer pair.client_close();
    try test_offer(&streams, pair.pool);
    defer if (streams.slots[0] != null) streams.slot_free(0);

    const text = ":\n\n";
    const bytes_max: usize = 4 * 1024 * 1024; // Past any local socket buffer.
    var write_count: usize = 0;
    var write_last_ms: i64 = 0;
    for (0..@divFloor(bytes_max, text.len)) |_| {
        const start = std.Io.Timestamp.now(std.testing.io, .awake);
        const written = if (streams.slot_write(0, text)) |_| true else |cause| switch (cause) {
            error.StreamGone => false,
        };
        write_last_ms = start.untilNow(std.testing.io, .awake).toMilliseconds();
        if (!written) break;
        write_count += 1;
    }
    try std.testing.expectEqual(null, streams.slots[0]);
    try std.testing.expect(write_last_ms >= test_write_timeout_ms);
    try pair.expect_end(write_count * text.len);
}

// A client that is still there is not gone, even when it has sent bytes
// (which the pool never reads); one that closed its end is. A local pair
// cannot reset, so the TCP tests reach that case. A client that sent bytes
// and then closed is not found here, by design: a later write finds it.
test "a slot whose client closed is gone, and only then" {
    var streams = test_streams(test_heartbeat_off_ms);
    const staying = try TestPair.open();
    defer staying.client_close();
    try test_offer(&streams, staying.pool);
    defer streams.slot_free(0);

    const leaving = try TestPair.open();
    {
        errdefer leaving.client_close();
        try test_offer(&streams, leaving.pool);
    }
    defer streams.slot_free(1);
    leaving.client_close();

    try std.testing.expect(!streams.slot_gone(0));
    try send_once(staying.client.socket.handle, "x");
    try std.testing.expect(!streams.slot_gone(0));
    try std.testing.expect(streams.slot_gone(1));
}

// A stream that joins gets its head at once, and its socket gets the
// pool's write timeout, whatever it had before (the pair sets 50 ms). The
// 100 ms is a whole number of kernel ticks on any system the server runs
// on, so the system gives it back as set.
test "a joining stream gets its head and the stream write timeout" {
    var streams = test_streams(test_heartbeat_off_ms);
    streams.timings.write_timeout_ms = 100;
    const thread = try test_start(&streams);
    defer test_stop(&streams, thread);
    const pair = try TestPair.open();
    defer pair.client_close();

    try test_offer(&streams, pair.pool);
    try pair.expect_read(join_text);
    var timeout: std.c.timeval = undefined;
    var timeout_bytes: std.c.socklen_t = @sizeOf(std.c.timeval);
    const handle = pair.pool.socket.handle;
    const level = std.c.SOL.SOCKET;
    const result = std.c.getsockopt(handle, level, std.c.SO.SNDTIMEO, &timeout, &timeout_bytes);
    try std.testing.expectEqual(0, result);
    try std.testing.expectEqual(0, timeout.sec);
    try std.testing.expectEqual(100_000, timeout.usec);
}

// After the head, a change gives exactly one event, with ID 1.
test "a change gives a live stream one event" {
    var streams = test_streams(test_heartbeat_off_ms);
    const thread = try test_start(&streams);
    defer test_stop(&streams, thread);
    const pair = try TestPair.open();
    defer pair.client_close();

    try test_offer(&streams, pair.pool);
    try pair.expect_read(join_text);
    streams.changed();
    try pair.expect_read("id: 1\nevent: changed\ndata: {}\n\n");
}

// Two changes at once may come out as one event or two; either way the IDs
// count up, and the last one is 2.
test "a burst of changes ends at the newest ID" {
    var streams = test_streams(test_heartbeat_off_ms);
    const thread = try test_start(&streams);
    defer test_stop(&streams, thread);
    const pair = try TestPair.open();
    defer pair.client_close();

    try test_offer(&streams, pair.pool);
    try pair.expect_read(join_text);
    streams.changed();
    streams.changed();
    var event_buffer: [64]u8 = undefined;
    const first = try test_event(&event_buffer, 1);
    var read_buffer: [64]u8 = undefined;
    const read = try pair.read_exact(&read_buffer, first.len);
    if (std.mem.eql(u8, read, first)) {
        try pair.expect_read(try test_event(&event_buffer, 2));
    } else {
        try std.testing.expectEqualStrings(try test_event(&event_buffer, 2), read);
    }
}

// With no change, the stream still gets the heartbeat's comment line.
test "the heartbeat reaches a live stream" {
    var streams = test_streams(test_heartbeat_ms);
    const thread = try test_start(&streams);
    defer test_stop(&streams, thread);
    const pair = try TestPair.open();
    defer pair.client_close();

    try test_offer(&streams, pair.pool);
    try pair.expect_read(join_text);
    try pair.expect_read(heartbeat_text);
}

// A change made before a stream joined is not its own: after its head comes
// the heartbeat, not that change's event.
test "a stream that joined after a change does not get its event" {
    var streams = test_streams(test_heartbeat_ms);
    const thread = try test_start(&streams);
    defer test_stop(&streams, thread);
    const pair = try TestPair.open();
    defer pair.client_close();

    streams.changed();
    try test_offer(&streams, pair.pool);
    try pair.expect_read(join_text);
    try pair.expect_read(heartbeat_text);
}

// While the stream thread waits on a client that never reads, a change and
// an offer still return at once: the thread writes outside the mutex. The
// stuck stream's head then times out, and the pool closes it.
test "changed and offer never wait on a stuck stream" {
    var streams = test_streams(test_heartbeat_off_ms);
    streams.timings.write_timeout_ms = 1_000;
    const stuck = try TestPair.open();
    defer stuck.client_close();
    const thread = thread: {
        // Until the pool takes it, the test closes the pool's end.
        errdefer stuck.pool.close(std.testing.io);
        try stuck.fill();
        break :thread try test_start(&streams);
    };
    {
        errdefer test_stop(&streams, thread);

        try test_offer(&streams, stuck.pool);
        // The stream is live once the pass that writes its head (and waits 1 s)
        // has begun.
        try test_wait_live(&streams, 0);
        // The pool owns and closes its end. Nothing fails between the open and
        // the offer, which closes a refused end itself.
        const joining = try TestPair.open();
        defer joining.client_close();
        const start = std.Io.Timestamp.now(std.testing.io, .awake);
        streams.changed();
        try test_offer(&streams, joining.pool);
        const waited_ms = start.untilNow(std.testing.io, .awake).toMilliseconds();
        try std.testing.expect(waited_ms < 100);
    }
    test_stop(&streams, thread);
    try stuck.expect_end(64 * 1024 * 1024);
}

// A stop during a pass ends the pass at its next stream. With two clients
// that never read and a 1 s write timeout, both in the first pass, the pass
// waits on the first stream's head when the stop comes; it then skips the
// second stream, so the stop takes about 1 s, not about 2 s.
test "a stop ends a pass under way at its next stream" {
    var streams = test_streams(test_heartbeat_off_ms);
    streams.timings.write_timeout_ms = 1_000;
    var stuck: [2]TestPair = undefined;
    // Both are offered before the thread runs, so its first pass holds both.
    try test_stuck_offer(&streams, &stuck);
    defer for (stuck) |pair| pair.client_close();
    const thread = thread: {
        // Until the thread runs, the test closes the pool's streams.
        errdefer test_close_unrun(&streams);
        break :thread try test_start(&streams);
    };
    {
        errdefer test_stop(&streams, thread);
        try test_wait_live(&streams, 0);
        // One pass holds both: the second was live before its turn came.
        try test_expect_live(&streams, 1);
    }
    const start = std.Io.Timestamp.now(std.testing.io, .awake);
    test_stop(&streams, thread);
    const stop_ms = start.untilNow(std.testing.io, .awake).toMilliseconds();
    // The stop waited on the first head's 1 s write, and not on the second.
    try std.testing.expect(stop_ms >= 500);
    try std.testing.expect(stop_ms < 1_500);
    // Both streams are closed. The first may have taken part of its head
    // before its write timed out; the second got nothing after the fill (no
    // head), as its turn never came.
    try stuck[0].expect_end(64 * 1024 * 1024);
    try stuck[1].expect_end_fill();
}

// The stop ends the stream thread, which closes every open stream: each
// client reads the end. A stream offered after the stop is refused, and the
// test closes it.
test "stop closes every stream and refuses more" {
    var streams = test_streams(test_heartbeat_off_ms);
    var pairs: [4]TestPair = undefined;
    var opened_count: u32 = 0;
    defer for (pairs[0..opened_count]) |pair| pair.client_close();

    {
        // The stop at the end of this block closes every pool end offered.
        const thread = try test_start(&streams);
        defer test_stop(&streams, thread);

        for (&pairs) |*pair| {
            pair.* = try TestPair.open();
            opened_count += 1;
            try test_offer(&streams, pair.pool);
        }
        // The last stream may still be joining at the stop: it gets its head
        // or not, and then the end.
        for (pairs[0..3]) |pair| try pair.expect_read(join_text);
    }
    for (pairs[0..3]) |pair| try pair.expect_end(0);
    try pairs[3].expect_end(join_text.len);
    for (streams.slots) |slot| try std.testing.expectEqual(null, slot);

    const late = try TestPair.open();
    defer late.client_close();
    defer late.pool.close(std.testing.io);
    try std.testing.expect(!streams.offer(late.pool));
}

// A pool with no stream stops too.
test "stop ends the stream thread of an empty pool" {
    var streams = test_streams(test_heartbeat_off_ms);
    const thread = try test_start(&streams);
    {
        errdefer test_stop(&streams, thread);
        try std.testing.expect(!streams.closed());
    }
    test_stop(&streams, thread);
    try std.testing.expect(streams.closed());
}

// A stream owes the changes after it joined, whatever the last pass sent:
// one that joined before a change gets its head and that change's event;
// one that joined after it gets its head only. No stream thread runs: the
// test takes the pass itself, and the handles are only numbers.
test "a joining stream gets the changes after it joined, and only those" {
    var streams = test_streams(test_heartbeat_off_ms);
    try std.testing.expect(streams.offer(test_http.stream_fake(3)));
    streams.changed();
    try std.testing.expect(streams.offer(test_http.stream_fake(4)));
    const heartbeat_at = streams.heartbeat_next();

    const wake = streams.pass_wait(0, heartbeat_at);
    const pass = switch (wake) {
        .pass => |pass| pass,
        .stop => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(@as(u64, 1), pass.change_id);
    try std.testing.expectEqual(SlotWrite{ .head = true, .event = true }, pass.slots[0].?);
    try std.testing.expectEqual(SlotWrite{ .head = true, .event = false }, pass.slots[1].?);
    try std.testing.expectEqual(false, pass.heartbeat_due);
    for (pass.slots[2..]) |write| try std.testing.expectEqual(null, write);
}

// A tab that closes its stream over TCP sends an end. The next write to it
// would still succeed, so only the heartbeat's peek frees its slot in that
// pass, and nothing is written to it.
test "a heartbeat frees the slot of a TCP client that closed, before any write" {
    var streams = test_streams(test_heartbeat_off_ms);
    const pair = try TestTcpPair.open();
    {
        errdefer pair.client.close(std.testing.io);
        try test_offer(&streams, pair.pool);
    }
    defer if (streams.slots[0] != null) streams.slot_free(0);
    streams.slots[0].?.phase = .live;

    pair.client.close(std.testing.io);
    try test_wait_gone(&streams, 0);
    var pass: Pass = .{ .slots = @splat(null), .change_id = 0, .heartbeat_due = true };
    pass.slots[0] = .{ .head = false, .event = false };
    streams.pass_write(&pass);
    try std.testing.expectEqual(null, streams.slots[0]);
}

// A client that resets its stream is gone too, through the peek's reset
// error rather than an end.
test "a TCP client that reset its stream is gone" {
    var streams = test_streams(test_heartbeat_off_ms);
    const pair = try TestTcpPair.open();
    {
        errdefer pair.client.close(std.testing.io);
        try test_offer(&streams, pair.pool);
    }
    defer streams.slot_free(0);

    {
        errdefer pair.client.close(std.testing.io);
        try std.testing.expect(!streams.slot_gone(0));
        const linger: std.c.linger = .{ .onoff = 1, .linger = 0 };
        const handle = pair.client.socket.handle;
        try socket.option_set(handle, std.c.SO.LINGER, std.mem.asBytes(&linger));
    }
    pair.client.close(std.testing.io);
    try test_wait_gone(&streams, 0);
}

// Each change adds 1 to the count, which is the next event's ID, from 1. A
// stream keeps the count it joined at, so it gets only the changes after it.
test "each change adds one to the change count" {
    var streams = test_streams(test_heartbeat_off_ms);
    try std.testing.expect(streams.offer(test_http.stream_fake(3)));
    for ([_]u64{ 1, 2, 3 }) |expected_id| {
        streams.changed();
        try std.testing.expectEqual(expected_id, streams.change_id);
    }
    // The change leaves the slots as they were.
    try std.testing.expectEqual(@as(std.posix.fd_t, 3), streams.slots[0].?.stream.socket.handle);
    try std.testing.expectEqual(Phase{ .joining = 0 }, streams.slots[0].?.phase);
    for (streams.slots[1..]) |slot| try std.testing.expectEqual(null, slot);
}

// The pool holds `stream_count_max` streams and no more: one more is refused
// at once, so the request thread can answer it `503`. Each stream taken waits
// for its head, from the change count it joined at. Once a slot is free, the
// next stream takes it. No stream thread runs: the handles are only numbers,
// never used for I/O.
test "a full pool refuses one more stream until a slot is free" {
    var streams = test_streams(test_heartbeat_off_ms);
    for (0..limits.stream_count_max) |index| {
        try std.testing.expect(streams.offer(test_http.stream_fake(@intCast(index))));
    }
    const one_more = test_http.stream_fake(limits.stream_count_max);
    try std.testing.expect(!streams.offer(one_more));
    // The refused stream is in no slot: its caller still owns it.
    for (streams.slots, 0..) |slot, index| {
        const open = slot orelse return error.TestUnexpectedResult;
        const handle: std.posix.fd_t = @intCast(index);
        try std.testing.expectEqual(handle, open.stream.socket.handle);
        try std.testing.expectEqual(Phase{ .joining = 0 }, open.phase);
    }

    streams.slots[5] = null;
    try std.testing.expect(streams.offer(one_more));
    const taken = streams.slots[5] orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(one_more.socket.handle, taken.stream.socket.handle);
}
