//! The event streams (`GET /api/events`, design section 5): a fixed pool of
//! slots, one for each open stream, written by one stream thread. A request
//! thread hands a stream's socket over with `offer` and goes back to its
//! queue at once; neither it nor a change ever waits on a stream's socket.

const std = @import("std");
const limits = @import("limits.zig");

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
    handle: std.posix.fd_t,
    phase: Phase,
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

comptime {
    // The pool's slots fit its share of the memory beyond the request
    // threads (`limits.streams_kib_max`).
    std.debug.assert(@sizeOf(Streams) <= limits.streams_kib_max * 1024);
    std.debug.assert(limits.stream_count_max >= 1);
}

/// Takes the stream on `handle` into a free slot and wakes the stream thread,
/// which writes its head. False when every slot is full or the pool is
/// stopping: the caller then still owns `handle`, and answers `503`.
pub fn offer(streams: *Streams, handle: std.posix.fd_t) bool {
    std.debug.assert(handle >= 0);
    streams.mutex.lockUncancelable(streams.io);
    defer streams.mutex.unlock(streams.io);

    if (streams.stopping) return false;
    var free_index: ?usize = null;
    for (&streams.slots, 0..) |*slot, index| {
        if (slot.*) |open| {
            // One socket in two slots would be written and closed twice.
            std.debug.assert(open.handle != handle);
        } else if (free_index == null) {
            free_index = index;
        }
    }
    const index = free_index orelse return false;
    const slot = &streams.slots[index];
    std.debug.assert(slot.* == null);
    slot.* = .{ .handle = handle, .phase = .{ .joining = streams.change_id } };
    std.debug.assert(slot.*.?.handle == handle);
    streams.condition.signal(streams.io);
    return true;
}

/// Counts one committed change and wakes the stream thread, which sends
/// every stream that joined before it one event with the newest count as its
/// ID.
/// It never waits on a socket: the thread writes outside the mutex.
pub fn changed(streams: *Streams) void {
    streams.mutex.lockUncancelable(streams.io);
    defer streams.mutex.unlock(streams.io);

    // A count that wrapped would send old IDs again. At a million changes
    // a second, `u64` lasts over 500,000 years.
    std.debug.assert(streams.change_id < std.math.maxInt(u64));
    streams.change_id += 1;
    streams.condition.signal(streams.io);
}

// Each change adds 1 to the count, which is the next event's ID, from 1. A
// stream keeps the count it joined at, so it gets only the changes after it.
test "each change adds one to the change count" {
    var streams: Streams = .{ .io = std.testing.io };
    try std.testing.expect(streams.offer(3));
    for ([_]u64{ 1, 2, 3 }) |expected_id| {
        streams.changed();
        try std.testing.expectEqual(expected_id, streams.change_id);
    }
    // The change leaves the slots as they were.
    try std.testing.expectEqual(@as(std.posix.fd_t, 3), streams.slots[0].?.handle);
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
        try std.testing.expect(streams.offer(@intCast(index)));
    }
    const one_more: std.posix.fd_t = limits.stream_count_max;
    try std.testing.expect(!streams.offer(one_more));
    // The refused stream is in no slot: its caller still owns it.
    for (streams.slots, 0..) |slot, index| {
        const open = slot orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(std.posix.fd_t, @intCast(index)), open.handle);
        try std.testing.expectEqual(Phase{ .joining = 0 }, open.phase);
    }

    streams.slots[5] = null;
    try std.testing.expect(streams.offer(one_more));
    try std.testing.expectEqual(one_more, streams.slots[5].?.handle);
}
