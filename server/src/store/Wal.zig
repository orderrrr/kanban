//! The writer's WAL as its hook sees it after each commit: what the
//! checkpointer (`Checkpointer`) reads to know when to fold it, and the bound
//! past which the writer folds it itself, inside the commit. The u32
//! counters wrap: a reader compares them only for a change, or for zero where
//! a wrap back to zero does no harm. `checkpoint_count_writer` is a u64, so it
//! never wraps back to zero, which its assert in `on_checkpoint_failed` would
//! take for no checkpoint.

const std = @import("std");
const sqlite = @import("sqlite");
const settings = @import("settings.zig");

/// The pages in the WAL after the newest commit.
pages: std.atomic.Value(u32) = .init(0),
/// The commits so far: a new commit, even one that leaves the same page
/// count after the WAL started again, is new work to fold.
commit_count: std.atomic.Value(u32) = .init(0),
/// The pages past which the writer folds the WAL itself. A store's tests may
/// lower it once the store is open, before a checkpointer starts.
pages_bound: u32 = settings.wal_pages_bound,
/// The checkpoints the writer asked for itself, past the bound, Busy and
/// failed ones too.
checkpoint_count_writer: std.atomic.Value(u64) = .init(0),
/// The writer's own checkpoints that failed for a reason other than Busy
/// (another checkpoint has the lock): the checkpointer says so in the log.
checkpoint_count_failed: std.atomic.Value(u32) = .init(0),

const Wal = @This();

/// The writer's hook: notes the commit and the WAL's pages, and asks for a
/// checkpoint inside the commit once they pass the bound. Runs on the
/// writer's thread; the checkpointer only reads the atomics.
pub fn on_commit(wal: *Wal, pages: u32) sqlite.Database.WalAction {
    std.debug.assert(wal.pages_bound >= 1);
    std.debug.assert(pages >= 1);
    wal.pages.store(pages, .release);
    _ = wal.commit_count.fetchAdd(1, .release);
    if (pages <= wal.pages_bound) return .none;
    _ = wal.checkpoint_count_writer.fetchAdd(1, .monotonic);
    return .checkpoint;
}

/// The writer's checkpoint past the bound failed: the WAL stays as it was,
/// for the checkpointer or the next commit past the bound.
pub fn on_checkpoint_failed(wal: *Wal) void {
    // Only a commit past the bound asks for a checkpoint.
    std.debug.assert(wal.pages.load(.monotonic) > wal.pages_bound);
    std.debug.assert(wal.checkpoint_count_writer.load(.monotonic) >= 1);
    _ = wal.checkpoint_count_failed.fetchAdd(1, .monotonic);
}

const testing = @import("testing.zig");
const Store = @import("Store.zig");

// With no checkpointer, the writer folds the WAL itself once it passes the
// bound (lowered here), so from an empty WAL it never passes the bound by
// more than one commit's pages, and starts again after each fold.
test "the writer bounds the WAL when nothing else folds it" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    // Opening the store writes the schema, which can pass the lowered bound.
    // The fold calls no hook, so `wal.pages` keeps the schema's count until
    // the next commit; the test counts from 0, the WAL's size after it.
    try testing.log_empty(&store.writer.database);
    const pages_bound: u32 = 64;
    store.wal.pages_bound = pages_bound;
    var pages_max: u32 = 0;
    var pages_before: u32 = 0;
    var pages_commit_max: u32 = 0;
    var restart_count: u32 = 0;
    for (0..200) |_| {
        try testing.tickets_make(&store, 1);
        const pages = store.wal.pages.load(.monotonic);
        if (pages > pages_before) pages_commit_max = @max(pages_commit_max, pages - pages_before);
        if (pages < pages_before) restart_count += 1;
        pages_max = @max(pages_max, pages);
        pages_before = pages;
    }
    try std.testing.expect(store.wal.checkpoint_count_writer.load(.monotonic) >= 1);
    try std.testing.expect(restart_count >= 1);
    try std.testing.expect(pages_max <= pages_bound + pages_commit_max);
}

// A reader that holds a snapshot stops a fold at it, so the WAL grows past
// the bound while the snapshot is held: the bound holds while reads are
// short. Once the reader ends, the next fold starts the WAL again.
test "a held snapshot lets the WAL pass the bound until it ends" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    const pages_bound: u32 = 64;
    store.wal.pages_bound = pages_bound;
    try testing.tickets_make(&store, 1);
    const reader = try testing.snapshot_hold(&store);
    try testing.tickets_make(&store, 100);
    const pages_held = store.wal.pages.load(.monotonic);
    try std.testing.expect(pages_held > pages_bound);
    try reader.rollback();
    try testing.tickets_make(&store, 2);
    try std.testing.expect(store.wal.pages.load(.monotonic) < pages_held);
}
