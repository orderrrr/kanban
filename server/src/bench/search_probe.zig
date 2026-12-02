//! Probe G (M22a.11), run by hand: what the search index costs at full
//! size. It skips unless `KANBAN_PROBE_SEARCH_DIR` names a directory holding
//! two fresh clones of the full board at the store's page size,
//! `probe-index.db` and `probe-no-index.db`, each with its `-wal`. It drives
//! the store directly, with no server, HTTP or other load, and prints:
//!
//! - the write time the index adds to each kind of change. On the second
//!   clone it first drops the triggers that keep the index (migration 10),
//!   so its changes write no index: the board as it was before M22a. The
//!   two clones then take turns, one round of changes each, the same
//!   changes on both (one seed), so a cold page or a busy moment falls on
//!   both alike. As the server's checkpointer does
//!   (`store.Checkpointer.run_merge_due`), each clone runs a merge step on
//!   the index after every `store.settings.search_merge_commit_count`
//!   changes, untimed. It also folds its log after each step: more often
//!   than the server, which folds at 1,000 log pages or each second, so the
//!   log stays shorter than the server's, on both clones alike. A
//!   ticket's removal is of a new ticket with no comments, as in the load
//!   mix; removing a ticket with comments removes their rows from the index
//!   too, which is not timed here;
//! - the time of the slowest searches, on the first clone after its rounds:
//!   a word whose halves are in every name or every comment but which
//!   matches none, so the search reads every row its halves find. They are
//!   searched as the server searches, within its row cap and time limit (5
//!   s): a run stopped by either is counted as capped; one stopped by the
//!   time limit takes about the limit's time, not the whole search's;
//! - the index's size on the first clone, from `dbstat`, last, as reading
//!   it walks the index's pages.
//!
//! Each run changes its clones: make fresh ones before every run (macOS's
//! `/bin/cp -c`). The build caches a test run whatever the environment, so
//! force one with a fresh `--cache-dir`, and leave the variable unset
//! otherwise. The test of the same steps on a small board runs in the test
//! step.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const sqlite = @import("sqlite");
const Histogram = @import("Histogram.zig");
const Shape = @import("Shape.zig");
const files = @import("files.zig");
const load = @import("load.zig");
const seed = @import("seed.zig");
const write_probe = @import("write_probe.zig");

/// The rounds on each clone: one change of each kind.
const round_count: u32 = 1_000;
/// The seed both clones' rounds draw from, so each gets the same changes.
const rounds_seed: u64 = 29;
/// The times each slow search is run.
const scan_sample_count: u32 = 5;
/// The fixed time each change is stamped with.
const changed_at: store.time.Time = "2026-12-01T00:00:00.000Z".*;
/// The text a rename, a description and a comment write, so the index has
/// words to write for each.
const name_text = "Probe name";
const description_text = "Probe description, a line of words to index.";
const comment_text = "A probe comment.";
/// The slowest searches on the seeded board: "ticketing" shares its first
/// half with every name ("Ticket " and a number), and "commentary" with
/// every comment ("A comment the bench seeds, ..."), and neither matches
/// any, even with a character wrong or missing.
const scan_queries = [_][]const u8{ "ticketing", "commentary" };

/// The triggers of migration 10, which keep the index in each change.
const triggers_drop_sql = "DROP TRIGGER ticket_search__ticket_insert;" ++
    "DROP TRIGGER ticket_search__ticket_update;" ++
    "DROP TRIGGER ticket_search__ticket_delete;" ++
    "DROP TRIGGER ticket_search__comment_insert;" ++
    "DROP TRIGGER ticket_search__comment_delete;";
/// The index's triggers that a file holds.
const triggers_count_sql = "SELECT count(*) FROM sqlite_schema " ++
    "WHERE type = 'trigger' AND name LIKE 'ticket\\_search\\_\\_%' ESCAPE '\\'";
/// The triggers migration 10 makes.
const triggers_count_kept: i64 = 5;
/// The bytes of the index's tables: its shadow tables, each named, as
/// `dbstat` uses only an equal name to read one table's pages, not the
/// whole file's. The index keeps no content (`content = ''`).
const index_bytes_sql = "SELECT sum(pgsize) FROM dbstat WHERE name IN " ++
    "('ticket_search_data', 'ticket_search_idx', 'ticket_search_docsize', " ++
    "'ticket_search_config')";

comptime {
    std.debug.assert(round_count >= 1);
    std.debug.assert(scan_sample_count >= 1);
    std.debug.assert(store.settings.search_merge_commit_count >= 1);
    // `std.mem.count` over the drop SQL takes more than the default quota.
    @setEvalBranchQuota(10_000);
    const drop_count = std.mem.count(u8, triggers_drop_sql, "DROP TRIGGER ");
    std.debug.assert(drop_count == triggers_count_kept);
}

test "search probe G (by hand: KANBAN_PROBE_SEARCH_DIR)" {
    const directory_pointer = std.c.getenv("KANBAN_PROBE_SEARCH_DIR") orelse {
        return error.SkipZigTest;
    };
    const directory = std.mem.span(directory_pointer);
    try std.testing.expect(directory.len >= 1);

    const clones = try std.testing.allocator.create(Clones);
    defer std.testing.allocator.destroy(clones);

    const page = try std.testing.allocator.create(store.search.Page);
    defer std.testing.allocator.destroy(page);

    var diagnostics: store.Diagnostics = .{};
    probe_run(std.testing.io, directory, clones, page, &diagnostics) catch |probe_error| {
        // The one place a failure is said: SQLite's words, when a store did
        // not open, beside the error the test runner shows.
        std.debug.print("search probe failed: {s}\n", .{diagnostics.text() orelse "-"});
        return probe_error;
    };
}

/// Runs the probe on the two clones in `directory`, and prints what it
/// measured.
fn probe_run(
    io: std.Io,
    directory: []const u8,
    clones: *Clones,
    page: *store.search.Page,
    diagnostics: *store.Diagnostics,
) !void {
    std.debug.assert(directory.len >= 1);
    var path_buffer_kept: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_kept = try files.path_join(&path_buffer_kept, .{
        .directory = directory,
        .name = "probe-index.db",
    });
    var path_buffer_dropped: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_dropped = try files.path_join(&path_buffer_dropped, .{
        .directory = directory,
        .name = "probe-no-index.db",
    });

    try clones.open(io, .{ .kept = path_kept, .dropped = path_dropped }, diagnostics);
    defer clones.close();

    try clones.rounds_run(io, &Shape.full, round_count);
    clones.times_print();
    for (scan_queries) |query| {
        const scan = try scan_run(io, &clones.kept.board_store.readers[0], query, page);
        std.debug.print("  search \"{s}\": {d} found, {d} of {d} capped, {d} to {d} us\n", .{
            query,
            scan.result_count,
            scan.capped_count,
            scan_sample_count,
            scan.duration_microseconds_min,
            scan.duration_microseconds_max,
        });
    }
    const database_kept = &clones.kept.board_store.writer.database;
    const index_bytes = try write_probe.integer_read(database_kept, index_bytes_sql);
    std.debug.print("  the index: {d} bytes\n", .{index_bytes});
}

/// Each kind of change a round makes: the six that write the index, and a
/// move, which writes none, as a control.
const Kind = enum {
    rename,
    description,
    comment_add,
    comment_remove,
    ticket_create,
    ticket_remove,
    move_first,
};

/// Whether a clone keeps the index's triggers, or has them dropped.
const Triggers = enum { kept, dropped };

/// One clone's changes' times. About 3 MB, so it is reset in place, with
/// `clone.times = .{}`.
const Times = struct {
    histograms: std.EnumArray(Kind, Histogram) = .initFill(.{}),

    /// Counts the change of `kind` that started at `started_at`, now done.
    fn change_done(times: *Times, io: std.Io, kind: Kind, started_at: std.Io.Timestamp) void {
        const histogram = times.histograms.getPtr(kind);
        const count_before = histogram.total_count;
        histogram.record(Histogram.microseconds_since(io, started_at));
        std.debug.assert(histogram.total_count == count_before + 1);
    }

    /// Whether every kind has `count` times.
    fn counted(times: *const Times, count: u32) bool {
        for (std.enums.values(Kind)) |kind| {
            if (times.histograms.getPtrConst(kind).total_count != count) return false;
        }
        return true;
    }
};

/// The two clones: the one that keeps the index's triggers, and the one
/// with them dropped, so the two cannot be swapped. Made in place, on the
/// heap.
const Clones = struct {
    kept: Clone,
    dropped: Clone,

    /// The clones' two paths, named, so they cannot be swapped.
    const Paths = struct { kept: [:0]const u8, dropped: [:0]const u8 };

    /// Opens the clone at `paths.kept` with its triggers, and the one at
    /// `paths.dropped` with them dropped. SQLite's words for a store that
    /// does not open go in `diagnostics`.
    fn open(
        clones: *Clones,
        io: std.Io,
        paths: Paths,
        diagnostics: *store.Diagnostics,
    ) !void {
        std.debug.assert(!std.mem.eql(u8, paths.kept, paths.dropped));
        try clones.kept.open(io, paths.kept, .kept, diagnostics);
        errdefer clones.kept.close();

        try clones.dropped.open(io, paths.dropped, .dropped, diagnostics);
        std.debug.assert(clones.kept.times.counted(0));
        std.debug.assert(clones.dropped.times.counted(0));
    }

    fn close(clones: *Clones) void {
        clones.dropped.close();
        clones.kept.close();
        clones.* = undefined;
    }

    /// Runs `count` rounds on the board of `shape`, a round on the kept
    /// clone then one on the dropped clone, each time.
    fn rounds_run(clones: *Clones, io: std.Io, shape: *const Shape, count: u32) !void {
        std.debug.assert(count >= 1);
        std.debug.assert(clones.kept.times.counted(0));
        std.debug.assert(clones.dropped.times.counted(0));
        for (0..count) |_| {
            try clones.kept.round_run(io, shape);
            try clones.dropped.round_run(io, shape);
        }
        std.debug.assert(clones.kept.times.counted(count));
        std.debug.assert(clones.dropped.times.counted(count));
    }

    /// Prints each kind's p50 and p99 with the index and without, and the
    /// difference of each pair, in microseconds.
    fn times_print(clones: *const Clones) void {
        std.debug.print("G, the search index's write time ({d} rounds; us; " ++
            "'added' is the difference of two percentiles):\n", .{round_count});
        std.debug.print("  {s:<16} {s:>8} {s:>8} {s:>8} {s:>8} {s:>8} {s:>8}\n", .{
            "kind", "p50 on", "p50 off", "added", "p99 on", "p99 off", "added",
        });
        for (std.enums.values(Kind)) |kind| {
            const histogram_kept = clones.kept.times.histograms.getPtrConst(kind);
            const histogram_dropped = clones.dropped.times.histograms.getPtrConst(kind);
            std.debug.assert(histogram_kept.total_count == round_count);
            std.debug.assert(histogram_dropped.total_count == round_count);
            // Unsigned, so a time prints with no sign; a difference is
            // signed, so it prints with its sign.
            const p50_kept: u32 = histogram_kept.percentile(50).?;
            const p50_dropped: u32 = histogram_dropped.percentile(50).?;
            const p99_kept: u32 = histogram_kept.percentile(99).?;
            const p99_dropped: u32 = histogram_dropped.percentile(99).?;
            std.debug.print("  {t:<16} {d:>8} {d:>8} {d:>8} {d:>8} {d:>8} {d:>8}\n", .{
                kind,
                p50_kept,
                p50_dropped,
                @as(i64, p50_kept) - p50_dropped,
                p99_kept,
                p99_dropped,
                @as(i64, p99_kept) - p99_dropped,
            });
        }
    }
};

/// The server checkpointer's rule for the index, on a clone: a merge step
/// after every `search_merge_commit_count` changes, on a connection of its
/// own, as `store.Checkpointer.start` opens it. A fold of the log follows
/// each step, which the server does less often.
const Merger = struct {
    database: sqlite.Database,
    /// Changes since the last merge step.
    change_count_unmerged: u32 = 0,

    fn open(merger: *Merger, path: [:0]const u8) !void {
        std.debug.assert(path.len >= 1);
        merger.* = .{ .database = try sqlite.Database.open(path, .read_write_create) };
        errdefer merger.database.close();

        try store.settings.apply_checkpointer(&merger.database);
        std.debug.assert(merger.change_count_unmerged == 0);
    }

    fn close(merger: *Merger) void {
        std.debug.assert(merger.change_count_unmerged < store.settings.search_merge_commit_count);
        merger.database.close();
        merger.* = undefined;
    }

    /// Counts one change, and merges and folds when the rule says so.
    fn change_done(merger: *Merger) !void {
        std.debug.assert(merger.change_count_unmerged < store.settings.search_merge_commit_count);
        merger.change_count_unmerged += 1;
        if (merger.change_count_unmerged == store.settings.search_merge_commit_count) {
            try store.search.merge_step(&merger.database, store.settings.search_merge_page_count);
            try merger.database.exec("PRAGMA wal_checkpoint(PASSIVE)");
            merger.change_count_unmerged = 0;
        }
        std.debug.assert(merger.change_count_unmerged < store.settings.search_merge_commit_count);
    }
};

/// One clone under the probe: its store, its merge steps and its changes'
/// times. Made in place, on the heap, with `open`.
const Clone = struct {
    board_store: store.Store,
    merger: Merger,
    times: Times,
    prng: std.Random.DefaultPrng,

    /// Opens the clone at `path`, folds the log it was cloned with, and
    /// drops the index's triggers when `triggers` says so. SQLite's words
    /// for a store that does not open go in `diagnostics`. A clone whose
    /// triggers are not those of a board with the index is refused.
    fn open(
        clone: *Clone,
        io: std.Io,
        path: [:0]const u8,
        triggers: Triggers,
        diagnostics: *store.Diagnostics,
    ) !void {
        std.debug.assert(path.len >= 1);
        try write_probe.store_open(&clone.board_store, io, path, diagnostics);
        errdefer clone.board_store.close();

        const database = &clone.board_store.writer.database;
        try store.testing.wal_empty(database);
        const count_before = try write_probe.integer_read(database, triggers_count_sql);
        if (count_before != triggers_count_kept) return error.TriggersUnexpected;
        switch (triggers) {
            .kept => {},
            .dropped => try database.exec(triggers_drop_sql),
        }
        const count_after = try write_probe.integer_read(database, triggers_count_sql);
        switch (triggers) {
            .kept => std.debug.assert(count_after == triggers_count_kept),
            .dropped => std.debug.assert(count_after == 0),
        }

        try clone.merger.open(path);
        clone.times = .{};
        clone.prng = .init(rounds_seed);
    }

    fn close(clone: *Clone) void {
        std.debug.assert(clone.board_store.writer.database.filename() != null);
        clone.merger.close();
        clone.board_store.close();
        clone.* = undefined;
    }

    /// Counts the change of `kind` that started at `started_at`, now done,
    /// then lets the merger merge, untimed.
    fn change_done(clone: *Clone, io: std.Io, kind: Kind, started_at: std.Io.Timestamp) !void {
        clone.times.change_done(io, kind, started_at);
        try clone.merger.change_done();
    }

    /// One round on the board of `shape`: a change of each kind, timed.
    fn round_run(clone: *Clone, io: std.Io, shape: *const Shape) !void {
        std.debug.assert(shape.ticket_count >= 1);
        std.debug.assert(shape.level_ticket_count() >= 1);
        const random = clone.prng.random();
        var ticket: store.Ticket = undefined;
        const number_edited = random.intRangeAtMost(u32, 1, shape.ticket_count);
        var started_at = std.Io.Clock.awake.now(io);
        try store.tickets.rename(
            &clone.board_store,
            number_edited,
            name_text,
            &changed_at,
            &ticket,
        );
        try clone.change_done(io, .rename, started_at);
        std.debug.assert(ticket.number == number_edited);
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.set_description(
            &clone.board_store,
            number_edited,
            description_text,
            &changed_at,
            &ticket,
        );
        try clone.change_done(io, .description, started_at);
        std.debug.assert(ticket.number == number_edited);
        var comment: store.Comment = undefined;
        started_at = std.Io.Clock.awake.now(io);
        try store.comments.add(
            &clone.board_store,
            number_edited,
            comment_text,
            &changed_at,
            &comment,
        );
        try clone.change_done(io, .comment_add, started_at);
        std.debug.assert(comment.ticket == number_edited);
        started_at = std.Io.Clock.awake.now(io);
        try store.comments.remove(&clone.board_store, comment.number);
        try clone.change_done(io, .comment_remove, started_at);
        const number_parent = shape.childless_parent(0);
        const ticket_new: store.tickets.New = .{
            .parent = number_parent,
            .name = "Probe",
            .dates = null,
        };
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.create(&clone.board_store, &ticket_new, &changed_at, &ticket);
        try clone.change_done(io, .ticket_create, started_at);
        std.debug.assert(ticket.parent.? == number_parent);
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.remove(&clone.board_store, ticket.number);
        try clone.change_done(io, .ticket_remove, started_at);
        const number_top = random.intRangeAtMost(u32, 1, shape.level_ticket_count());
        const position: store.tickets.Position = .{
            .stage = shape.place(number_top).stage,
            .index = .{ .at = 0 },
        };
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.move(&clone.board_store, number_top, position, &changed_at, &ticket);
        try clone.change_done(io, .move_first, started_at);
        std.debug.assert(ticket.number == number_top);
    }
};

/// The shortest and longest time of one slow search, what its first run
/// found, and how many of its runs stopped early, at its row cap or its time
/// limit.
const Scan = struct {
    duration_microseconds_min: u32,
    duration_microseconds_max: u32,
    result_count: u32,
    capped_count: u32,
};

/// Runs `query` `scan_sample_count` times on `reader`, through `page`.
fn scan_run(
    io: std.Io,
    reader: *store.Connection,
    query: []const u8,
    page: *store.search.Page,
) !Scan {
    std.debug.assert(query.len >= 1);
    const duration_microseconds_first = try scan_run_once(io, reader, query, page);
    const result_count = page.result_count;
    const capped_first = page.capped;
    var capped_count: u32 = @intFromBool(capped_first);
    var duration_microseconds_min = duration_microseconds_first;
    var duration_microseconds_max = duration_microseconds_first;
    for (1..scan_sample_count) |_| {
        const duration_microseconds = try scan_run_once(io, reader, query, page);
        duration_microseconds_min = @min(duration_microseconds_min, duration_microseconds);
        duration_microseconds_max = @max(duration_microseconds_max, duration_microseconds);
        capped_count += @intFromBool(page.capped);
        // The same search on the same board finds the same, unless a run
        // stopped early: `capped` does not say which limit stopped it, and
        // how far a run stopped by its time limit got depends on the load.
        if (capped_first) continue;
        if (page.capped) continue;
        std.debug.assert(page.result_count == result_count);
    }
    std.debug.assert(capped_count <= scan_sample_count);
    const scan: Scan = .{
        .duration_microseconds_min = duration_microseconds_min,
        .duration_microseconds_max = duration_microseconds_max,
        .result_count = result_count,
        .capped_count = capped_count,
    };
    std.debug.assert(scan.duration_microseconds_min <= scan.duration_microseconds_max);
    return scan;
}

/// Times `query` once on `reader`, through `page`, and gives its time.
fn scan_run_once(
    io: std.Io,
    reader: *store.Connection,
    query: []const u8,
    page: *store.search.Page,
) !u32 {
    std.debug.assert(query.len >= 1);
    const started_at = std.Io.Clock.awake.now(io);
    try store.search.search(reader, io, query, .{}, page);
    const duration_microseconds = Histogram.microseconds_since(io, started_at);
    std.debug.assert(page.result_count <= board.limits.search_result_count_max);
    return duration_microseconds;
}

// The probe's steps on two copies of a small board: each kind is timed once
// a round on both, only the copy that keeps its triggers indexes the
// rename's text, the slow searches find nothing and are not capped, and the
// index has a size.
test "probe G's steps on a small board" {
    const shape = &load.test_shape;

    const tallies = try std.testing.allocator.alloc(seed.Tally, shape.ticket_count);
    defer std.testing.allocator.free(tallies);

    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    const clones = try std.testing.allocator.create(Clones);
    defer std.testing.allocator.destroy(clones);

    const page = try std.testing.allocator.create(store.search.Page);
    defer std.testing.allocator.destroy(page);

    var path_buffer_kept: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_kept = sqlite.testing.temporary_path(&path_buffer_kept, &directory, "kept.db");
    try seed.write(path_kept, shape, tallies);
    var path_buffer_dropped: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path_dropped = sqlite.testing.temporary_path(
        &path_buffer_dropped,
        &directory,
        "dropped.db",
    );
    try seed.write(path_dropped, shape, tallies);
    var diagnostics: store.Diagnostics = .{};

    const io = std.testing.io;
    try clones.open(io, .{ .kept = path_kept, .dropped = path_dropped }, &diagnostics);
    defer clones.close();

    const round_count_test: u32 = 3;
    try clones.rounds_run(io, shape, round_count_test);
    const found_sql = "SELECT count(*) FROM ticket_search " ++
        "WHERE ticket_search MATCH '\"probe name\"'";
    const database_kept = &clones.kept.board_store.writer.database;
    const database_dropped = &clones.dropped.board_store.writer.database;
    const result_count_kept = try write_probe.integer_read(database_kept, found_sql);
    try std.testing.expect(result_count_kept >= 1);
    const result_count_dropped = try write_probe.integer_read(database_dropped, found_sql);
    try std.testing.expectEqual(0, result_count_dropped);
    // The cap counts the rows of both passes together, and the small
    // board's index read once in each pass is fewer rows than the cap, so a
    // scan below reads at most the whole index and a scan that finds nothing
    // is not capped. In each pass a search reads at most one row a ticket for
    // each field but the comment field, and at most one row a comment. The
    // rounds above add and remove the same tickets and comments, so the
    // seeded counts still hold.
    comptime {
        // Every field is read from the ticket rows but `.comment`, the one
        // field read from the comment rows.
        const ticket_field_count: u32 = std.enums.values(store.search.Field).len - 1;
        const pass_count: u32 = std.enums.values(board.search.Kind).len;
        std.debug.assert(pass_count * (ticket_field_count * shape.ticket_count +
            shape.comment_count()) < board.limits.search_row_count_max);
    }
    for (scan_queries) |query| {
        const scan = try scan_run(io, &clones.kept.board_store.readers[0], query, page);
        try std.testing.expectEqual(0, scan.result_count);
        try std.testing.expectEqual(0, scan.capped_count);
    }
    const index_bytes = try write_probe.integer_read(database_kept, index_bytes_sql);
    try std.testing.expect(index_bytes >= 1);
}

// A clone whose index triggers are gone already is not a board with the
// index, so it is refused, not measured.
test "a clone without the index's triggers is refused" {
    const shape = &load.test_shape;

    const tallies = try std.testing.allocator.alloc(seed.Tally, shape.ticket_count);
    defer std.testing.allocator.free(tallies);

    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    const clone = try std.testing.allocator.create(Clone);
    defer std.testing.allocator.destroy(clone);

    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    try seed.write(path, shape, tallies);
    var diagnostics: store.Diagnostics = .{};

    const io = std.testing.io;
    try clone.open(io, path, .dropped, &diagnostics);
    clone.close();
    // A reopen that wrongly succeeds is closed before the test fails.
    if (clone.open(io, path, .kept, &diagnostics)) |_| {
        clone.close();
        return error.TestUnexpectedResult;
    } else |open_error| {
        try std.testing.expectEqual(error.TriggersUnexpected, open_error);
    }
}
