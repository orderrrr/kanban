//! The event streams (`GET /api/events`, design section 5): a fixed pool of
//! slots, one for each open stream, written by one stream thread. A request
//! thread hands a stream's socket over with `offer` and goes back to its
//! queue at once; neither it nor a change ever waits on a stream's socket.

const std = @import("std");
const limits = @import("limits.zig");
const Client = @import("Client.zig");

const Stream = std.Io.net.Stream;

/// Each open stream; null is a free slot.
slots: [limits.stream_count_max]?Slot = @splat(null),
/// Held for each read or change of the slots, `change_id` and `stopping`,
/// never across a write to a socket.
mutex: std.Io.Mutex = .init,
/// Wakes the stream thread when a stream joins, a change is committed, or
/// the pool stops.
condition: std.Io.Condition = .init,
/// The changes committed since start-up: the ID of the newest event.
change_id: u64 = 0,
/// Set once, under `mutex`, when the pool stops: no more streams are taken.
stopping: bool = false,
/// The io the mutex and condition use: the stream thread is a `std.Thread`,
/// not an io task.
io: std.Io,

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

const Streams = @This();

/// The longest text the pool writes in one go: a head, an event or a
/// heartbeat. Any local socket buffer takes it whole in one send, so a short
/// send means a stuck client.
const text_bytes_max: u32 = 512;

comptime {
    // The pool's slots fit its share of the memory beyond the request
    // threads (`limits.streams_kib_max`).
    std.debug.assert(@sizeOf(Streams) <= limits.streams_kib_max * 1024);
    std.debug.assert(limits.stream_count_max >= 1);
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
    var free_index: ?usize = null;
    for (&streams.slots, 0..) |*slot, index| {
        if (slot.*) |open| {
            // One socket in two slots would be written and closed twice.
            std.debug.assert(open.stream.socket.handle != handle);
        } else if (free_index == null) {
            free_index = index;
        }
    }
    const index = free_index orelse return false;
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

/// Sends `text` to the stream in slot `index`, in either phase (its head
/// goes out through here too), waiting at most its write timeout. A
/// timed-out write, or a client that has gone, frees the slot. Only the
/// stream thread calls it, outside the mutex: no other thread changes an
/// open slot.
fn slot_write(streams: *Streams, index: u32, text: []const u8) void {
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
        error.WriteFailed => streams.slot_free(index),
    };
}

/// Sends all of `bytes` on `handle` in one call, waiting at most the
/// socket's write timeout once. A short send, a timed-out one, or a client
/// that has gone is `WriteFailed`: the pool's texts fit a socket buffer
/// whole, so only a stuck or slow client takes less.
fn send_once(handle: std.posix.fd_t, bytes: []const u8) error{WriteFailed}!void {
    std.debug.assert(handle >= 0);
    std.debug.assert(bytes.len >= 1);
    const result = std.c.send(handle, bytes.ptr, bytes.len, Client.send_flags);
    // A signal (no handler here interrupts these threads) fails it too.
    if (result < 0) return error.WriteFailed;
    std.debug.assert(@as(usize, @intCast(result)) <= bytes.len);
    if (@as(usize, @intCast(result)) != bytes.len) return error.WriteFailed;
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
/// left as it is. The
/// end (a read of 0 bytes) or a reset is gone; bytes waiting, or none yet,
/// are not. A client sends nothing after its request, so bytes waiting are
/// rare; if it then closed, a later write finds it instead. Only the stream
/// thread calls it, outside the mutex.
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

/// A stream on `handle`: a number only, or one end of a `TestPair`.
fn test_stream(handle: std.posix.fd_t) Stream {
    std.debug.assert(handle >= 0);
    return .{ .socket = .{ .handle = handle, .address = undefined } };
}

/// The short write timeout of the tests' streams.
const test_write_timeout_ms: u32 = 50;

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
            .pool = test_stream(handles[0]),
            .client = test_stream(handles[1]),
        };
        errdefer pair.pool.close(std.testing.io);
        errdefer pair.client_close();

        try Client.options_set(handles[0], test_write_timeout_ms);
        try Client.options_set(handles[1], 1_000);
        return pair;
    }

    /// Reads exactly `expected.len` bytes and checks they are `expected`.
    fn expect_read(pair: *const TestPair, expected: []const u8) !void {
        var buffer: [256]u8 = undefined;
        std.debug.assert(expected.len <= buffer.len);
        var read_bytes: usize = 0;
        // Each read gives a byte at least, or fails.
        for (0..expected.len) |_| {
            if (read_bytes == expected.len) break;
            const rest = buffer[read_bytes..expected.len];
            const count = try std.posix.read(pair.client.socket.handle, rest);
            if (count == 0) return error.EndOfStream;
            read_bytes += count;
        }
        try std.testing.expectEqualStrings(expected, buffer[0..read_bytes]);
    }

    /// Reads what the pool sent until the end, which the pool's close gives:
    /// at most `bytes_max`, so a pool that never closes fails the read's
    /// timeout rather than hang.
    fn expect_end(pair: *const TestPair, bytes_max: usize) !void {
        var buffer: [64 * 1024]u8 = undefined;
        var read_bytes: usize = 0;
        // Each read gives a byte at least, the end, or fails.
        for (0..bytes_max + 1) |_| {
            const count = try std.posix.read(pair.client.socket.handle, &buffer);
            if (count == 0) return;
            read_bytes += count;
            if (read_bytes > bytes_max) break;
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
    var streams: Streams = .{ .io = std.testing.io };
    const pair = try TestPair.open();
    defer pair.client_close();
    try std.testing.expect(streams.offer(pair.pool));
    defer if (streams.slots[0] != null) streams.slot_free(0);

    streams.slot_write(0, "id: 1\n");
    try pair.expect_read("id: 1\n");
    try std.testing.expect(streams.slots[0] != null);
}

// A client that has gone frees its slot at the next write.
test "a slot write to a client that left frees the slot" {
    var streams: Streams = .{ .io = std.testing.io };
    const pair = try TestPair.open();
    try std.testing.expect(streams.offer(pair.pool));
    defer if (streams.slots[0] != null) streams.slot_free(0);
    pair.client_close();

    streams.slot_write(0, ":\n\n");
    try std.testing.expectEqual(null, streams.slots[0]);
}

// A client that never reads fills its socket buffer, one heartbeat at a
// time; the write that no longer fits waits the write timeout, fails, and
// frees the slot, closing its socket: the client then reads what was sent,
// and the end.
test "a slot write to a client that never reads frees the slot after the timeout" {
    var streams: Streams = .{ .io = std.testing.io };
    const pair = try TestPair.open();
    defer pair.client_close();
    try std.testing.expect(streams.offer(pair.pool));
    defer if (streams.slots[0] != null) streams.slot_free(0);

    const text = ":\n\n";
    const bytes_max: usize = 4 * 1024 * 1024; // Past any local socket buffer.
    var write_count: usize = 0;
    var last_write_ms: i64 = 0;
    for (0..bytes_max / text.len) |_| {
        if (streams.slots[0] == null) break;
        const start = std.Io.Timestamp.now(std.testing.io, .awake);
        streams.slot_write(0, text);
        last_write_ms = start.untilNow(std.testing.io, .awake).toMilliseconds();
        write_count += 1;
    }
    try std.testing.expectEqual(null, streams.slots[0]);
    try std.testing.expect(last_write_ms >= test_write_timeout_ms);
    try pair.expect_end(write_count * text.len);
}

// A client that is still there is not gone, even when it has sent bytes
// (which the pool never reads); one that closed its end is. A local pair
// cannot reset, so the TCP tests reach that case. A client that sent bytes
// and then closed is not found here, by design: a later write finds it.
test "a slot whose client closed is gone, and only then" {
    var streams: Streams = .{ .io = std.testing.io };
    const staying = try TestPair.open();
    defer staying.client_close();
    try std.testing.expect(streams.offer(staying.pool));
    defer streams.slot_free(0);

    const leaving = try TestPair.open();
    try std.testing.expect(streams.offer(leaving.pool));
    defer streams.slot_free(1);
    leaving.client_close();

    try std.testing.expect(!streams.slot_gone(0));
    try send_once(staying.client.socket.handle, "x");
    try std.testing.expect(!streams.slot_gone(0));
    try std.testing.expect(streams.slot_gone(1));
}

// Each change adds 1 to the count, which is the next event's ID, from 1. A
// stream keeps the count it joined at, so it gets only the changes after it.
test "each change adds one to the change count" {
    var streams: Streams = .{ .io = std.testing.io };
    try std.testing.expect(streams.offer(test_stream(3)));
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
    var streams: Streams = .{ .io = std.testing.io };
    for (0..limits.stream_count_max) |index| {
        try std.testing.expect(streams.offer(test_stream(@intCast(index))));
    }
    const one_more = test_stream(limits.stream_count_max);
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
