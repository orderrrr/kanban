//! The accepted connections that wait for a request thread: a bounded queue
//! between the accept thread and the request threads. When it is full, the
//! accept thread answers `503` itself, so a burst of clients cannot grow the
//! server's memory.

const std = @import("std");
const limits = @import("limits.zig");

const Stream = std.Io.net.Stream;

/// The queue's room: `limits.connection_queue_count` connections.
streams: [limits.connection_queue_count]Stream,
queue: std.Io.Queue(Stream),

const Connections = @This();

/// Sets up the queue in place, as it holds a pointer to its own room: the
/// struct must not move after.
pub fn init(connections: *Connections) void {
    connections.queue = .init(&connections.streams);
    connections.assert_in_place();
}

/// Adds `stream` without waiting. False when the queue is full, or closed:
/// the caller then still owns `stream`, and answers `503` and closes it.
pub fn offer(connections: *Connections, io: std.Io, stream: Stream) bool {
    std.debug.assert(stream.socket.handle >= 0);
    connections.assert_in_place();
    // With no minimum, the put adds what fits now and never waits.
    const queue = &connections.queue;
    const added_count = queue.putUncancelable(io, &.{stream}, 0) catch |cause| switch (cause) {
        error.Closed => return false,
    };
    std.debug.assert(added_count <= 1);
    return added_count == 1;
}

/// The next connection, waiting for one; null once the queue is closed and
/// empty.
pub fn take(connections: *Connections, io: std.Io) ?Stream {
    connections.assert_in_place();
    const stream = connections.queue.getOneUncancelable(io) catch |cause| switch (cause) {
        error.Closed => return null,
    };
    std.debug.assert(stream.socket.handle >= 0);
    return stream;
}

/// Closes the queue: no more connections are taken in, and every thread
/// waiting in `take` wakes once the queue is empty.
pub fn close(connections: *Connections, io: std.Io) void {
    connections.assert_in_place();
    connections.queue.close(io);
}

/// The queue points at this struct's own room: it was set up in place and
/// has not moved since.
fn assert_in_place(connections: *const Connections) void {
    const room: [*]const u8 = @ptrCast(&connections.streams);
    std.debug.assert(connections.queue.type_erased.buffer.ptr == room);
    std.debug.assert(connections.queue.capacity() == limits.connection_queue_count);
}

/// A connection with `handle`, never used for I/O in these tests.
fn test_stream(handle: std.posix.fd_t) Stream {
    std.debug.assert(handle >= 0);
    return .{ .socket = .{ .handle = handle, .address = undefined } };
}

/// How many threads wait in `take` now, from the queue's own list of them.
fn test_waiting_count(connections: *Connections, io: std.Io) usize {
    const queue = &connections.queue.type_erased;
    queue.mutex.lockUncancelable(io);
    defer queue.mutex.unlock(io);

    return queue.getters.len();
}

/// Waits, for a bounded time, until `count` threads wait in `take`.
fn test_wait_for_waiting(connections: *Connections, io: std.Io, count: usize) !void {
    for (0..1_000_000) |_| {
        if (test_waiting_count(connections, io) == count) return;
        std.Thread.yield() catch {};
    }
    return error.TestTimedOut;
}

// Connections offered 0, 1, 2 come out 0, 1, 2: first in, first out.
test "connections are taken in the order they came" {
    var connections: Connections = undefined;
    connections.init();
    const io = std.testing.io;
    for (0..3) |index| try std.testing.expect(connections.offer(io, test_stream(@intCast(index))));
    for (0..3) |index| {
        const stream = connections.take(io) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(std.posix.fd_t, @intCast(index)), stream.socket.handle);
    }
}

// The queue holds its room and no more: one more is refused at once, without
// waiting, so the accept thread can answer it `503`.
test "a full queue refuses one more connection at once" {
    var connections: Connections = undefined;
    connections.init();
    const io = std.testing.io;
    for (0..limits.connection_queue_count) |index| {
        try std.testing.expect(connections.offer(io, test_stream(@intCast(index))));
    }
    const one_more = test_stream(limits.connection_queue_count);
    try std.testing.expect(!connections.offer(io, one_more));
    _ = connections.take(io) orelse return error.TestUnexpectedResult;
    try std.testing.expect(connections.offer(io, one_more));
}

// Three threads wait in `take` (checked in the queue's own list) before one
// connection is offered and taken; the other two still wait when the queue
// closes, and both wake with null. A closed queue takes no more.
test "a closed queue wakes every waiting thread" {
    var connections: Connections = undefined;
    connections.init();
    const io = std.testing.io;

    const Waiter = struct {
        fn wait(waiting: *Connections, taken_count: *std.atomic.Value(u32)) void {
            // Each takes at most the one connection offered, then null.
            for (0..2) |_| {
                _ = waiting.take(std.testing.io) orelse return;
                _ = taken_count.fetchAdd(1, .monotonic);
            }
            unreachable; // A second connection was never offered.
        }
    };
    var taken_count: std.atomic.Value(u32) = .init(0);
    var threads: [3]std.Thread = undefined;
    for (&threads) |*thread| {
        const config: std.Thread.SpawnConfig = .{ .stack_size = 64 * 1024, .allocator = null };
        thread.* = try std.Thread.spawn(config, Waiter.wait, .{ &connections, &taken_count });
    }
    try test_wait_for_waiting(&connections, io, 3);
    try std.testing.expect(connections.offer(io, test_stream(7)));
    // The thread that took it waits again: three wait once more.
    try test_wait_for_waiting(&connections, io, 3);
    try std.testing.expectEqual(1, taken_count.load(.monotonic));

    connections.close(io);
    for (threads) |thread| thread.join();
    try std.testing.expectEqual(1, taken_count.load(.monotonic));
    try std.testing.expect(!connections.offer(io, test_stream(8)));
}
