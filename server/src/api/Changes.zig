//! The board's changes: the request threads take turns at the store's
//! writer, under its writer lock, each change stamped with the time it is
//! made, and each committed change counted for the event streams.

const std = @import("std");
const store_module = @import("store");
const Store = store_module.Store;
const Time = store_module.time.Time;
const Streams = @import("Streams.zig");

/// The store whose writer the changes run on.
store: *Store,
/// The event streams, which each committed change wakes.
streams: *Streams,
io: std.Io,
/// Gives the time a change is made: `store.time.clock_real`, or a fixed
/// clock in tests.
clock: *const fn (io: std.Io) Time,

const Changes = @This();

/// Locks the writer (`Store.writer_lock`) for one change and gives the time
/// it is made at. The caller ends the change with `end_committed` once the
/// store call has succeeded, and with `end_refused` (an `errdefer`) when it
/// fails, so a change is counted exactly when it committed.
pub fn begin(changes: *Changes) Time {
    changes.store.writer_lock.lockUncancelable(changes.io);
    // Held until `end_committed` or `end_refused`, which assert it.
    std.debug.assert(changes.store.writer_lock.state.load(.monotonic) != .unlocked);
    const now = changes.clock(changes.io);
    std.debug.assert(store_module.time.is_time(&now));
    return now;
}

/// Ends a change that has committed: counts it, so every open event stream
/// gets an event, then unlocks the writer. The count is made under the
/// writer, so it follows the changes' order; it never waits on a stream's
/// socket. The writer is always taken before the pool's mutex, and the pool
/// never takes the writer, so the two cannot deadlock.
pub fn end_committed(changes: *Changes) void {
    // Only inside a change `begin` started.
    std.debug.assert(changes.store.writer_lock.state.load(.monotonic) != .unlocked);
    changes.streams.changed();
    changes.store.writer_lock.unlock(changes.io);
}

/// Ends a change the store refused: it committed nothing, so it is not
/// counted. Unlocks the writer.
pub fn end_refused(changes: *Changes) void {
    // Only inside a change `begin` started.
    std.debug.assert(changes.store.writer_lock.state.load(.monotonic) != .unlocked);
    changes.store.writer_lock.unlock(changes.io);
}
