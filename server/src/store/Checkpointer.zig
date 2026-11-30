//! Folds the writer's WAL into the board's file on its own thread, so no
//! change pays for it inside its commit (the measured cost is in `settings`,
//! beside `wal_autocheckpoint = 0`). It runs a PASSIVE checkpoint, which
//! waits for no reader and no lock, on its own connection, when the WAL reaches
//! `settings.wal_pages_trigger` pages, or when it has new commits and
//! `settings.checkpoint_interval_ms` has passed. A checkpoint counts only
//! when it folded the whole WAL; otherwise it is tried again. The writer's
//! hook (`Wal.on_commit`) gives it the WAL's size, and folds the WAL itself
//! past `settings.wal_pages_bound`. The checkpointer logs each of its
//! checkpoints that takes over `settings.checkpoint_slow_ms`, with its
//! wall-clock start, so a stall a client saw can be lined up with it.
//! It also runs a small merge step on the search index every few commits
//! (`search.merge_step`), which FTS5 no longer does inside a commit
//! (migration 11), and logs a slow one the same way.

const std = @import("std");
const units = @import("units");
const sqlite = @import("sqlite");
const log = @import("log");
const settings = @import("settings.zig");
const Store = @import("Store.zig");
const Wal = @import("Wal.zig");
const search = @import("search.zig");

database: sqlite.Database,
/// The writer's WAL, in the store, which outlives the checkpointer.
wal: *const Wal,
/// The store's writer lock, taken around each merge step.
writer_lock: *std.Io.Mutex,
io: std.Io,
options: Options,
stop_requested: std.atomic.Value(bool) = .init(false),
/// The checkpoints that folded the whole WAL.
checkpoint_count: std.atomic.Value(u32) = .init(0),
/// The checkpoints, complete or not, that took over `options.slow_ms`: each
/// is also logged (`run_slow_log`). It wraps, as the store's other u32
/// counters do (see `Wal`).
checkpoint_count_slow: std.atomic.Value(u32) = .init(0),
/// The writer's commit count at the newest complete checkpoint: the commits
/// it folded. It starts at the count when the checkpointer starts; `run`
/// folds what the board was opened with whatever the counts.
commit_count_folded: std.atomic.Value(u32),
/// Merge steps run on the search index, and those over `options.slow_ms`.
merge_count: std.atomic.Value(u32) = .init(0),
merge_count_slow: std.atomic.Value(u32) = .init(0),
thread: std.Thread,

/// When it checkpoints; the settings' values unless a test needs others.
pub const Options = struct {
    pages_trigger: u32 = settings.wal_pages_trigger,
    interval_ms: u32 = settings.checkpoint_interval_ms,
    /// A checkpoint or merge step over this is slow; at 0, every one that
    /// takes any time.
    slow_ms: u32 = settings.checkpoint_slow_ms,
};

/// A checkpoint, with when it started on the wall clock and how long it took.
const Timed = struct {
    checkpoint: sqlite.Database.Checkpoint,
    started_wall: std.Io.Timestamp,
    duration: std.Io.Duration,
};

/// The writer's commits a merge step was last run after, and now.
const Commits = struct { merged: u32, now: u32 };

/// The pause between two looks at the WAL: short against the interval, and
/// a look is a few atomic loads, so 100 a second cost nothing measurable.
const look_pause_ms: u32 = 10;
/// The thread's stack: a checkpoint's own use is SQLite's, a few KiB deep.
const thread_stack_bytes: u32 = 256 * 1024;
/// Its memory beyond the binary, at most: its page cache and its stack.
/// `api.limits` counts it in the memory beyond the page caches.
pub const memory_kib_max: u32 = settings.cache_kib_checkpointer +
    @divExact(thread_stack_bytes, 1024);

comptime {
    std.debug.assert(look_pause_ms < settings.checkpoint_interval_ms);
}

const Checkpointer = @This();

/// Opens its own connection to the file `store` has open, and starts its
/// thread, into `checkpointer`, in place: the thread holds a pointer to
/// `checkpointer`, which must not move until `stop`. On a failure
/// `checkpointer` is undefined.
pub fn start(
    checkpointer: *Checkpointer,
    io: std.Io,
    store: *Store,
    options: Options,
) (settings.Error || std.Thread.SpawnError)!void {
    std.debug.assert(options.pages_trigger >= 1);
    std.debug.assert(options.interval_ms >= 1);
    // Each look pauses for `look_pause_ms`, so a shorter interval could not
    // work as it says.
    std.debug.assert(options.interval_ms > look_pause_ms);
    std.debug.assert(options.pages_trigger < store.wal.pages_bound);
    // A store's file is on disk, never in memory, so it has a path.
    const path = store.writer.database.filename().?;

    var database = try sqlite.Database.open(path, .read_write_create);
    errdefer database.close();

    try settings.apply_checkpointer(&database);
    checkpointer.* = .{
        .database = database,
        .wal = &store.wal,
        .writer_lock = &store.writer_lock,
        .io = io,
        .options = options,
        .commit_count_folded = .init(store.wal.commit_count.load(.acquire)),
        .thread = undefined,
    };
    errdefer checkpointer.* = undefined;

    const config: std.Thread.SpawnConfig = .{ .stack_size = thread_stack_bytes, .allocator = null };
    checkpointer.thread = try std.Thread.spawn(config, run, .{checkpointer});
}

/// Stops the thread and closes its connection. Call it before the store
/// closes, so the store's writer is the last connection and folds the WAL.
pub fn stop(checkpointer: *Checkpointer) void {
    std.debug.assert(!checkpointer.stop_requested.load(.acquire));
    checkpointer.stop_requested.store(true, .release);
    checkpointer.thread.join();
    std.debug.assert(checkpointer.stop_requested.load(.acquire));
    checkpointer.database.close();
    checkpointer.* = undefined;
}

/// Looks at the WAL every `look_pause_ms` until stopped. Not bounded by a
/// count: `stop` ends it.
fn run(checkpointer: *Checkpointer) void {
    std.debug.assert(checkpointer.options.pages_trigger >= 1);
    std.debug.assert(checkpointer.options.pages_trigger < checkpointer.wal.pages_bound);
    // As if tried one interval ago, so the first look folds at once what the
    // board was opened with: the migrations' WAL, or a large one a crashed
    // server left, before a commit takes it past the bound and folds it
    // inside that commit.
    const interval: std.Io.Duration = .fromMilliseconds(checkpointer.options.interval_ms);
    var tried_at = std.Io.Clock.awake.now(checkpointer.io).subDuration(interval);
    // Logged once each: the writer's checkpoints past the bound, this thread's checkpoints, and
    // its merge steps, whose Busy is not logged (`run_merge_failure_log` says why).
    var writer_failure_logged = false;
    var thread_failure_logged = false;
    var merge_failure_logged = false;
    var commit_count_merged = checkpointer.commit_count_folded.load(.monotonic);
    // Only this thread counts checkpoints, so none is counted before it runs.
    std.debug.assert(checkpointer.checkpoint_count.load(.monotonic) == 0);
    // The first look runs as soon as the thread starts; the pause comes after
    // each look, `continue` too. The thread is never cancelled; `stop` ends it.
    const pause: std.Io.Duration = .fromMilliseconds(look_pause_ms);
    while (!checkpointer.stop_requested.load(.acquire)) : ({
        checkpointer.io.sleep(pause, .awake) catch unreachable;
    }) {
        checkpointer.run_writer_failure_log(&writer_failure_logged);
        const commit_count = checkpointer.wal.commit_count.load(.acquire);
        const commits: Commits = .{ .merged = commit_count_merged, .now = commit_count };
        if (checkpointer.run_merge_due(commits)) |merged| {
            if (merged) commit_count_merged = commit_count;
        } else |failure| {
            // Tried again after the next commits, not at every look, so a
            // step that keeps failing does not take the lock 100 times a
            // second.
            commit_count_merged = commit_count;
            run_merge_failure_log(failure, &merge_failure_logged);
        }
        // Until a complete checkpoint has folded the WAL the board was opened
        // with, each due look tries one whatever the counts: that WAL has no
        // commits of this run to show it. A try that is busy or stopped
        // part-way is tried again when due, as any other.
        if (checkpointer.checkpoint_count.load(.monotonic) >= 1) {
            if (commit_count == checkpointer.commit_count_folded.load(.monotonic)) continue;
        }
        const now = std.Io.Clock.awake.now(checkpointer.io);
        std.debug.assert(tried_at.nanoseconds <= now.nanoseconds);
        if (!checkpointer.run_due(tried_at.durationTo(now))) continue;
        tried_at = now;
        const timed = checkpointer.run_checkpoint() catch |failure| {
            // Busy: another checkpoint (the writer's, past the bound) has the
            // lock. Busy or not, it is tried again when due; a failure other
            // than Busy is said once.
            if (failure == error.Busy) continue;
            if (thread_failure_logged) continue;
            log.Logger.warn("a checkpoint failed ({t}); the next ones try again", .{
                failure,
            }, @src());
            thread_failure_logged = true;
            continue;
        };
        if (checkpointer.run_slow(timed.duration)) {
            _ = checkpointer.checkpoint_count_slow.fetchAdd(1, .monotonic);
            checkpointer.run_slow_log(&timed);
        }
        // A reader's snapshot stopped it part-way: tried again when due.
        if (!timed.checkpoint.complete()) continue;
        // Counted before it is published: a reader that sees the fold with
        // `.acquire` sees the count too.
        _ = checkpointer.checkpoint_count.fetchAdd(1, .monotonic);
        checkpointer.commit_count_folded.store(commit_count, .release);
    }
}

/// Says once, in `logged.*`, that a checkpoint of the writer's past the bound
/// failed.
fn run_writer_failure_log(checkpointer: *const Checkpointer, logged: *bool) void {
    if (logged.*) return;
    if (checkpointer.wal.checkpoint_count_failed.load(.monotonic) == 0) return;
    log.Logger.warn("the writer's checkpoint failed; the next ones try again", .{}, @src());
    logged.* = true;
    std.debug.assert(logged.*);
}

/// Says once, in `logged.*`, that a merge step failed. A failed step is tried
/// again after the next `settings.search_merge_commit_count` commits. Busy
/// is not said (under the writer lock, only another program holding the
/// file can make a step Busy), so a later failure of another kind still is.
fn run_merge_failure_log(failure: sqlite.Error, logged: *bool) void {
    if (failure == error.Busy) return;
    if (logged.*) return;
    std.debug.assert(failure != error.Busy);
    const text = "a search merge step failed ({t}); the next ones try again";
    log.Logger.warn(text, .{failure}, @src());
    logged.* = true;
    std.debug.assert(logged.*);
}

/// Runs a merge step on the search index under the store's writer lock, and
/// logs it when slow, once `settings.search_merge_commit_count` commits have
/// come since `commits.merged`; gives back whether it ran one. Its time
/// starts once it holds the lock, so it is how long a change waits for it.
fn run_merge_due(checkpointer: *Checkpointer, commits: Commits) sqlite.Error!bool {
    // The count wraps after 4 billion commits; the difference stays right.
    const commit_count_unmerged = commits.now -% commits.merged;
    if (commit_count_unmerged < settings.search_merge_commit_count) return false;
    checkpointer.writer_lock.lockUncancelable(checkpointer.io);
    defer checkpointer.writer_lock.unlock(checkpointer.io);
    // Held for the step, as a change holds it (`api.Changes`).
    std.debug.assert(checkpointer.writer_lock.state.load(.monotonic) != .unlocked);
    const started_wall = std.Io.Clock.real.now(checkpointer.io);
    const started_awake = std.Io.Clock.awake.now(checkpointer.io);
    try search.merge_step(&checkpointer.database, settings.search_merge_page_count);
    const duration = started_awake.durationTo(std.Io.Clock.awake.now(checkpointer.io));
    std.debug.assert(duration.nanoseconds >= 0);
    _ = checkpointer.merge_count.fetchAdd(1, .monotonic);
    if (!checkpointer.run_slow(duration)) return true;
    _ = checkpointer.merge_count_slow.fetchAdd(1, .monotonic);
    run_merge_slow_log(started_wall, duration);
    return true;
}

/// Logs a slow merge step with its wall-clock start, as `run_slow_log` does
/// a checkpoint. A wall clock before 1970 has no start to print, and says so.
fn run_merge_slow_log(started_wall: std.Io.Timestamp, duration: std.Io.Duration) void {
    std.debug.assert(duration.nanoseconds >= 0);
    const took = units.Decimal.milliseconds(@intCast(duration.toMicroseconds()));
    const started_microseconds = started_wall.toMicroseconds();
    if (started_microseconds < 0) {
        const text = "slow search merge: started before 1970 (wrong wall clock), took {f} ms";
        log.Logger.info(text, .{took}, @src());
        return;
    }
    log.Logger.info("slow search merge: started {f} (Unix s), took {f} ms", .{
        units.Decimal.unix_seconds(@intCast(started_microseconds)),
        took,
    }, @src());
}

/// Runs one PASSIVE checkpoint, timed on the awake clock and dated on the
/// wall clock.
fn run_checkpoint(checkpointer: *Checkpointer) sqlite.Error!Timed {
    const started_wall = std.Io.Clock.real.now(checkpointer.io);
    const started_awake = std.Io.Clock.awake.now(checkpointer.io);
    const checkpoint = try checkpointer.database.checkpoint_passive();
    const duration = started_awake.durationTo(std.Io.Clock.awake.now(checkpointer.io));
    // The awake clock never goes back.
    std.debug.assert(duration.nanoseconds >= 0);
    std.debug.assert(checkpoint.frames_folded <= checkpoint.frames_wal);
    return .{ .checkpoint = checkpoint, .started_wall = started_wall, .duration = duration };
}

/// Whether a checkpoint or merge step that took `duration` is slow: over
/// `options.slow_ms`, as the bench's slow sends are over their threshold.
fn run_slow(checkpointer: *const Checkpointer, duration: std.Io.Duration) bool {
    std.debug.assert(duration.nanoseconds >= 0);
    const threshold_nanoseconds = @as(i96, checkpointer.options.slow_ms) * std.time.ns_per_ms;
    return duration.nanoseconds > threshold_nanoseconds;
}

/// Logs a slow checkpoint with its wall-clock start, as the bench's
/// slow-sends.txt prints its sends, so a stall a client saw can be lined up
/// with it. A wall clock before 1970 has no start to print, and says so.
fn run_slow_log(checkpointer: *const Checkpointer, timed: *const Timed) void {
    std.debug.assert(checkpointer.run_slow(timed.duration));
    std.debug.assert(timed.checkpoint.frames_folded <= timed.checkpoint.frames_wal);
    const took = units.Decimal.milliseconds(@intCast(timed.duration.toMicroseconds()));
    const started_microseconds = timed.started_wall.toMicroseconds();
    if (started_microseconds < 0) {
        const text = "slow checkpoint: started before 1970 (wrong wall clock), took {f} ms," ++
            " folded {d} of {d} frames";
        log.Logger.info(text, .{
            took,
            timed.checkpoint.frames_folded,
            timed.checkpoint.frames_wal,
        }, @src());
        return;
    }
    const text = "slow checkpoint: started {f} (Unix s), took {f} ms, folded {d} of {d} frames";
    log.Logger.info(text, .{
        units.Decimal.unix_seconds(@intCast(started_microseconds)),
        took,
        timed.checkpoint.frames_folded,
        timed.checkpoint.frames_wal,
    }, @src());
}

/// Whether a checkpoint is due, with new commits since the last complete one
/// and `waited` since the last try: the WAL has reached its trigger, or
/// `waited` has passed the interval.
fn run_due(checkpointer: *const Checkpointer, waited: std.Io.Duration) bool {
    std.debug.assert(checkpointer.options.interval_ms >= 1);
    const pages = checkpointer.wal.pages.load(.acquire);
    if (pages >= checkpointer.options.pages_trigger) return true;
    return waited.toMilliseconds() >= checkpointer.options.interval_ms;
}

const testing = @import("testing.zig");

/// Waits up to 2 s for `checkpointer` to have made `checkpoint_count_min`
/// complete checkpoints and folded every commit of `store` so far. The count
/// is waited for too, as the folded commits equal the commits from the start.
fn test_fold_wait(
    checkpointer: *Checkpointer,
    store: *const Store,
    checkpoint_count_min: u32,
) !void {
    std.debug.assert(checkpoint_count_min >= 1);
    const commit_count = store.wal.commit_count.load(.acquire);
    for (0..200) |_| {
        // Loaded first: a fold counts before it publishes its commits.
        const folded = checkpointer.commit_count_folded.load(.acquire);
        const checkpoint_count = checkpointer.checkpoint_count.load(.monotonic);
        if (folded == commit_count) {
            if (checkpoint_count >= checkpoint_count_min) return;
        }
        try std.testing.io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.TestNoCheckpoint;
}

// The writer folds nothing itself, and the WAL grows; once it reaches the
// trigger (a few pages here), the checkpointer folds it, long before its
// interval (an hour here). The first look's fold is waited for first, so the
// second fold can only come from the size.
test "the checkpointer folds the WAL once it reaches its size" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var checkpointer: Checkpointer = undefined;
    try checkpointer.start(std.testing.io, &store, .{
        .pages_trigger = 8,
        .interval_ms = 3_600_000,
    });
    defer checkpointer.stop();

    try test_fold_wait(&checkpointer, &store, 1);
    const reader = try testing.snapshot_hold(&store);
    try testing.tickets_make(&store, 20);
    try reader.rollback();
    try test_fold_wait(&checkpointer, &store, 2);
    // A look that read the commit count before the last commit can fold
    // once more, with nothing left; every fold after the first came from the
    // size, as the interval is an hour.
    try std.testing.expect(checkpointer.checkpoint_count.load(.monotonic) >= 2);
    // After a complete checkpoint, the next commit starts the WAL again: its
    // pages fall below those before, which proves the fold.
    const pages_before = store.wal.pages.load(.monotonic);
    try testing.tickets_make(&store, 1);
    try std.testing.expect(store.wal.pages.load(.monotonic) < pages_before);
    try std.testing.expectEqual(0, store.wal.checkpoint_count_writer.load(.monotonic));
}

// A WAL that has grown a little, under its trigger, is folded once the
// interval has passed. The first look has folded what the migrations left
// first, so the second fold can only come from the interval.
test "the checkpointer folds a small WAL once its interval passes" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var checkpointer: Checkpointer = undefined;
    try checkpointer.start(std.testing.io, &store, .{
        .pages_trigger = 1_000,
        .interval_ms = 50,
    });
    defer checkpointer.stop();

    try test_fold_wait(&checkpointer, &store, 1);
    try testing.tickets_make(&store, 1);
    try test_fold_wait(&checkpointer, &store, 2);
    try std.testing.expectEqual(2, checkpointer.checkpoint_count.load(.monotonic));
}

// A board just opened has the migrations' WAL (or one a crashed server left),
// below the trigger: the first look folds it at once, without waiting for the
// interval (an hour here).
test "the checkpointer folds what the migrations left" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var checkpointer: Checkpointer = undefined;
    try checkpointer.start(std.testing.io, &store, .{
        .pages_trigger = 1_000,
        .interval_ms = 3_600_000,
    });
    defer checkpointer.stop();

    // The hook saw the migrations' commits.
    try std.testing.expect(store.wal.commit_count.load(.monotonic) >= 1);
    try test_fold_wait(&checkpointer, &store, 1);
    try std.testing.expectEqual(1, checkpointer.checkpoint_count.load(.monotonic));
}

// At a threshold of 0 every checkpoint that takes any time is slow, so each
// one that returns is counted (and logged), complete or not.
test "every checkpoint is slow at a threshold of 0" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var checkpointer: Checkpointer = undefined;
    try checkpointer.start(std.testing.io, &store, .{
        .pages_trigger = 1_000,
        .interval_ms = 50,
        .slow_ms = 0,
    });
    defer checkpointer.stop();

    try test_fold_wait(&checkpointer, &store, 1);
    try testing.tickets_make(&store, 1);
    try test_fold_wait(&checkpointer, &store, 2);
    // `test_fold_wait` saw the second fold with `.acquire`, which the thread
    // published with `.release` after counting both folds as slow.
    try std.testing.expect(checkpointer.checkpoint_count_slow.load(.monotonic) >= 2);
}

// At a threshold no small board's checkpoint reaches, none is counted.
test "a fast checkpoint is not counted as slow" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var checkpointer: Checkpointer = undefined;
    try checkpointer.start(std.testing.io, &store, .{
        .pages_trigger = 1_000,
        .interval_ms = 50,
        .slow_ms = 60_000,
    });
    defer checkpointer.stop();

    try test_fold_wait(&checkpointer, &store, 1);
    try std.testing.expectEqual(0, checkpointer.checkpoint_count_slow.load(.monotonic));
}

// Slow is over the threshold, not at it, as for the bench's slow sends.
test "a checkpoint is slow only over its threshold" {
    var wal: Wal = .{};
    var checkpointer: Checkpointer = .{
        .database = undefined,
        .wal = &wal,
        .writer_lock = undefined,
        .io = undefined,
        .options = .{ .slow_ms = 5 },
        .commit_count_folded = .init(0),
        .thread = undefined,
    };
    try std.testing.expect(!checkpointer.run_slow(.fromMilliseconds(5)));
    try std.testing.expect(checkpointer.run_slow(.fromNanoseconds(5 * std.time.ns_per_ms + 1)));
    checkpointer.options.slow_ms = 0;
    try std.testing.expect(!checkpointer.run_slow(.fromNanoseconds(0)));
    try std.testing.expect(checkpointer.run_slow(.fromNanoseconds(1)));
}

// Whether a look is due, without a thread or a clock: below the trigger only
// once the interval has passed, and at the trigger at once.
test "a look is due at the trigger or after the interval, and not before" {
    var wal: Wal = .{};
    const checkpointer: Checkpointer = .{
        .database = undefined,
        .wal = &wal,
        .writer_lock = undefined,
        .io = undefined,
        .options = .{ .pages_trigger = 8, .interval_ms = 1_000 },
        .commit_count_folded = .init(0),
        .thread = undefined,
    };
    wal.pages.store(7, .monotonic);
    try std.testing.expect(!checkpointer.run_due(.fromMilliseconds(10)));
    try std.testing.expect(!checkpointer.run_due(.fromMilliseconds(999)));
    try std.testing.expect(checkpointer.run_due(.fromMilliseconds(1_000)));
    wal.pages.store(8, .monotonic);
    try std.testing.expect(checkpointer.run_due(.fromMilliseconds(0)));
}

// With FTS5's own merge off, each ticket made adds a segment. 15 tickets stay
// under FTS5's crisis merge, which would leave 15 segments; the checkpointer's
// steps, one every 4 commits (at least one is asked, as the thread's looks
// drift against the commits), leave at most 2 steps' worth.
test "the checkpointer merges the search index every few commits" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var checkpointer: Checkpointer = undefined;
    try checkpointer.start(std.testing.io, &store, .{ .interval_ms = 50 });
    defer checkpointer.stop();

    const ticket_count: u32 = 15;
    for (0..ticket_count) |_| {
        try testing.tickets_make(&store, 1);
        // A pause a look long, so the thread sees the commits in step.
        try std.testing.io.sleep(.fromMilliseconds(look_pause_ms), .awake);
    }
    comptime std.debug.assert(ticket_count < settings.search_segment_count_crisis);
    // The bound below only steps give: without them, 15 segments stay.
    comptime std.debug.assert(2 * settings.search_merge_commit_count < ticket_count);
    // The thread can trail the last commits by a few looks: waited for.
    const segment_count_max = 2 * settings.search_merge_commit_count;
    for (0..200) |_| {
        const segment_count = try search.segment_count(&store.writer.database);
        if (segment_count <= segment_count_max) break;
        try std.testing.io.sleep(.fromMilliseconds(10), .awake);
    } else return error.TestSegmentsUnmerged;
    try std.testing.expect(checkpointer.merge_count.load(.monotonic) >= 1);
}

// At a threshold of 0 every merge step that takes any time is slow, so a step
// is counted (and logged, through `run_merge_slow_log`) as slow.
test "every merge step is slow at a threshold of 0" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var checkpointer: Checkpointer = undefined;
    try checkpointer.start(std.testing.io, &store, .{ .interval_ms = 50, .slow_ms = 0 });
    defer checkpointer.stop();

    // Enough commits for a step, each a look apart, so the thread sees them.
    for (0..settings.search_merge_commit_count) |_| {
        try testing.tickets_make(&store, 1);
        try std.testing.io.sleep(.fromMilliseconds(look_pause_ms), .awake);
    }
    // The step counts itself before it counts itself slow: waited for.
    for (0..200) |_| {
        if (checkpointer.merge_count_slow.load(.monotonic) >= 1) break;
        try std.testing.io.sleep(.fromMilliseconds(10), .awake);
    } else return error.TestNoSlowMerge;
    try std.testing.expect(checkpointer.merge_count.load(.monotonic) >= 1);
}
