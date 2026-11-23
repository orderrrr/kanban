//! The board's changes: the request threads take turns at the store's one
//! writer, each change stamped with the time it is made.

const std = @import("std");
const store_module = @import("store");
const Store = store_module.Store;
const Time = store_module.time.Time;

/// The store whose writer the changes run on.
store: *Store,
/// Held for the whole of one change, so one thread writes at a time.
lock: std.Io.Mutex = .init,
io: std.Io,
/// Gives the time a change is made: `store.time.clock_real`, or a fixed
/// clock in tests.
clock: *const fn (io: std.Io) Time,

const Changes = @This();

/// Locks the writer for one change and gives the time it is made at. The
/// caller calls `end` after the change.
pub fn begin(changes: *Changes) Time {
    changes.lock.lockUncancelable(changes.io);
    const now = changes.clock(changes.io);
    std.debug.assert(store_module.time.is_time(&now));
    return now;
}

/// Unlocks the writer after a change `begin` started.
pub fn end(changes: *Changes) void {
    changes.lock.unlock(changes.io);
}
