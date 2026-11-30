//! A diagnostic of the write path, run by hand: its probes skip unless
//! `KANBAN_PROBE_DIR` names a directory holding fresh clones of the kept
//! files: `probe-a.db` and `probe-b.db` of the full board, and
//! `probe-one.db` and `probe-one-off.db` of the one-level board, each with
//! its `-wal`. It drives the store directly, with no server, no HTTP and no
//! other load, so a slow change here is the write path's own. It prints what
//! it measured.
//!
//! - A: changes with SQLite's default auto-checkpoint.
//! - B: the same changes with the auto-checkpoint off, then one checkpoint
//!   of all they wrote, timed.
//! - C: the first moves after opening a file with a large log left over,
//!   with the auto-checkpoint on, and as a control off: when only the first
//!   is slow, the checkpoint of the leftover log is the cost.
//! - D, run on its own with `KANBAN_PROBE_PAGES_DIR` in place of
//!   `KANBAN_PROBE_DIR` and a fresh clone `probe-pages.db` of the full board:
//!   the log frames each kind of change writes, by the table or index of
//!   their page, which is what makes up the bytes a change writes to the log.
//! - E, run on its own with `KANBAN_PROBE_TAIL_DIR` and a fresh clone
//!   `probe-tail.db` of the full board: the slowest of many single changes
//!   that write searchable text, each with the log frames it wrote, whether
//!   it was due merge work in the search index, and whether it finished a
//!   merge.
//! - F, run on its own with `KANBAN_PROBE_READ_DIR` and a fresh clone
//!   `probe-read.db` of the one-level board: the one-level bench's next-page
//!   reads through the store's own reader, timed, on the clone and on two
//!   packed copies it first makes beside it, at the store's page size and
//!   at SQLite's default. Delete the copies, `probe-read-1k.db` and
//!   `probe-read-4k.db`, after each run: a run refuses to start over them.
//!
//! Each run changes its clones and, as the store closes, folds their logs
//! in: make fresh clones before every run (macOS's `/bin/cp -c`), of kept
//! files at the store's page size, or the store rebuilds each clone as it
//! opens it, with a copy beside it. The build
//! caches a test run whatever the environment, so force one with a fresh
//! `--cache-dir`, and leave the four variables unset otherwise, or
//! `zig build test` runs the probes beside the other tests. The tests of
//! D's, E's and F's counting and walking run in the test step.

const std = @import("std");
const store = @import("store");
const sqlite = @import("sqlite");
const Histogram = @import("Histogram.zig");
const Shape = @import("Shape.zig");
const targets = @import("targets.zig");
const files = @import("files.zig");
const seed = @import("seed.zig");
const one_level = @import("one_level.zig");

/// Each probe's rounds: a comment added, a ticket created, a top ticket
/// moved to the top, then the comment and the ticket removed.
const round_count: u32 = 1_000;
/// SQLite's own auto-checkpoint at its default size, 1,000 pages: the pragma
/// puts back SQLite's hook in place of the store's.
const autocheckpoint_sqlite = "PRAGMA wal_autocheckpoint = 1000";
/// No auto-checkpoint at all: the pragma also takes the store's hook away.
const autocheckpoint_off = "PRAGMA wal_autocheckpoint = 0";
/// Which auto-checkpoint a probe runs with: SQLite's own or none.
const Autocheckpoint = enum { sqlite, off };
const kind_count: u32 = std.enums.values(Kind).len;
const change_count: u32 = round_count * kind_count;
/// A change slower than this is a spike: the change target.
const spike_microseconds: u32 = targets.change_microseconds_max;
/// The moves timed after opening a file with a leftover log.
const move_count_after_log: u32 = 5;
/// The readers the store opens: one, the fewest it takes. Idle readers do
/// not change how long a change takes.
const reader_count: u8 = 1;
/// The fixed time each change is stamped with.
const changed_at: store.time.Time = "2026-11-25T00:00:00.000Z".*;
/// A ticket one level above the deepest with no sub-tickets, where the load
/// mix's creates go (`Mix`): the first of them.
const create_parent: u32 = Shape.full.childless_parent(0);

const Kind = enum { comment_add, ticket_create, move_first, comment_remove, ticket_remove };

/// One probe's times, a histogram for each kind of change. At 2 MB it is
/// made in place, on the heap, and emptied with `times.* = .{}`, which writes
/// the defaults straight into it, with no copy on the stack.
const Times = struct {
    histograms: std.EnumArray(Kind, Histogram) = .initFill(.{}),
    spike_count: u32 = 0,

    /// Counts the change of `kind` that started at `started_at`, now done.
    fn change_done(
        times: *Times,
        io: std.Io,
        kind: Kind,
        started_at: std.Io.Timestamp,
    ) error{}!void {
        const count_before = times.histograms.getPtrConst(kind).total_count;
        times.record(kind, Histogram.microseconds_since(io, started_at));
        std.debug.assert(times.histograms.getPtrConst(kind).total_count == count_before + 1);
    }

    fn record(times: *Times, kind: Kind, duration_microseconds: u32) void {
        const histogram = times.histograms.getPtr(kind);
        histogram.record(duration_microseconds);
        if (duration_microseconds > spike_microseconds) times.spike_count += 1;
        std.debug.assert(times.spike_count <= change_count);
    }

    fn print(times: *const Times, name: []const u8) void {
        std.debug.assert(name.len >= 1);
        std.debug.print("{s}: {d} changes; a spike is over {d} us\n", .{
            name,
            change_count,
            spike_microseconds,
        });
        std.debug.print("  spikes: {d}\n", .{times.spike_count});
        for (std.enums.values(Kind)) |kind| {
            const histogram = times.histograms.getPtrConst(kind);
            // Every kind has its rounds' times, so each figure below has one.
            std.debug.assert(histogram.total_count == round_count);
            std.debug.print("  {t:<16} p50 {d:>7} us  p99 {d:>7} us  max {d:>7} us\n", .{
                kind,
                histogram.percentile(50).?,
                histogram.percentile(99).?,
                histogram.duration_max().?,
            });
        }
    }
};

/// Runs `round_count` rounds of changes on the full board in `board_store`,
/// and tells `recorder` of each change as it ends (`change_done`): `Times`
/// times them, `Pages` sorts the log frames they wrote.
fn rounds_run(board_store: *store.Store, io: std.Io, recorder: anytype) !void {
    var prng: std.Random.DefaultPrng = .init(17);
    const random = prng.random();
    const shape = Shape.full;
    for (0..round_count) |_| {
        var comment: store.Comment = undefined;
        var ticket: store.Ticket = undefined;
        var moved: store.Ticket = undefined;
        const commented = random.intRangeAtMost(u32, 1, shape.ticket_count);
        var started_at = std.Io.Clock.awake.now(io);
        try store.comments.add(board_store, commented, "A probe comment.", &changed_at, &comment);
        try recorder.change_done(io, .comment_add, started_at);
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.create(board_store, &.{
            .parent = create_parent,
            .name = "Probe",
            .dates = null,
        }, &changed_at, &ticket);
        try recorder.change_done(io, .ticket_create, started_at);
        std.debug.assert(ticket.parent.? == create_parent);
        const top = random.intRangeAtMost(u32, 1, shape.level_ticket_count());
        const position: store.tickets.Position = .{
            .stage = shape.place(top).stage,
            .index = .{ .at = 0 },
        };
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.move(board_store, top, position, &changed_at, &moved);
        try recorder.change_done(io, .move_first, started_at);
        std.debug.assert(moved.number == top);
        started_at = std.Io.Clock.awake.now(io);
        try store.comments.remove(board_store, comment.number);
        try recorder.change_done(io, .comment_remove, started_at);
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.remove(board_store, ticket.number);
        try recorder.change_done(io, .ticket_remove, started_at);
    }
}

/// Opens the store on an existing clone at `path`: a missing one is an
/// error, not a new empty board. A failure's words go in `diagnostics`, for
/// the test to print once with the error.
fn store_open(
    board_store: *store.Store,
    io: std.Io,
    path: [:0]const u8,
    diagnostics: *store.Diagnostics,
) !void {
    std.debug.assert(path.len >= 1);
    std.debug.assert(diagnostics.text() == null);
    _ = try std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = true });
    try board_store.open(path, reader_count, diagnostics);
}

/// The path of the log beside the file at `path`, in `buffer`.
fn wal_path_print(buffer: *[std.Io.Dir.max_path_bytes]u8, path: []const u8) ![]const u8 {
    std.debug.assert(path.len >= 1);
    const wal_path = try std.fmt.bufPrint(buffer, "{s}-wal", .{path});
    std.debug.assert(wal_path.len == path.len + "-wal".len);
    return wal_path;
}

/// The size of the log beside the file at `path`, 0 when there is none.
fn wal_bytes(io: std.Io, path: []const u8) !u64 {
    std.debug.assert(path.len >= 1);
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const wal_path = try wal_path_print(&buffer, path);
    const options: std.Io.Dir.StatFileOptions = .{ .follow_symlinks = true };
    const stat = std.Io.Dir.cwd().statFile(io, wal_path, options) catch |stat_error| {
        switch (stat_error) {
            error.FileNotFound => return 0,
            else => return stat_error,
        }
    };
    return stat.size;
}

/// A: the default auto-checkpoint.
fn probe_autocheckpoint_sqlite(
    io: std.Io,
    directory: []const u8,
    times: *Times,
    diagnostics: *store.Diagnostics,
) !void {
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try files.path_join(&path_buffer, .{
        .directory = directory,
        .name = "probe-a.db",
    });
    var board_store: store.Store = undefined;
    try store_open(&board_store, io, path, diagnostics);
    defer board_store.close();
    // SQLite's own auto-checkpoint, as before the store's checkpointer.
    try board_store.writer.database.exec(autocheckpoint_sqlite);
    var setting = try board_store.writer.database.prepare("PRAGMA wal_autocheckpoint");
    defer setting.finalize();
    try std.testing.expectEqual(.row, try setting.step());
    std.debug.print("wal_autocheckpoint: {d} pages; log at start {d} bytes\n", .{
        setting.column_integer(0),
        try wal_bytes(io, path),
    });
    times.* = .{};
    std.debug.assert(times.spike_count == 0);
    try rounds_run(&board_store, io, times);
    times.print("A, default auto-checkpoint");
}

/// B: no auto-checkpoint, then one checkpoint of everything, timed.
fn probe_autocheckpoint_off(
    io: std.Io,
    directory: []const u8,
    times: *Times,
    diagnostics: *store.Diagnostics,
) !void {
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try files.path_join(&path_buffer, .{
        .directory = directory,
        .name = "probe-b.db",
    });
    var board_store: store.Store = undefined;
    try store_open(&board_store, io, path, diagnostics);
    defer board_store.close();
    // No checkpoint at all.
    try board_store.writer.database.exec(autocheckpoint_off);
    const wal_bytes_before = try wal_bytes(io, path);
    times.* = .{};
    std.debug.assert(times.spike_count == 0);
    try rounds_run(&board_store, io, times);
    times.print("B, auto-checkpoint off");
    const wal_bytes_after = try wal_bytes(io, path);
    // With no checkpoint, the log only grows.
    try std.testing.expect(wal_bytes_after >= wal_bytes_before);
    std.debug.print("  log grew {d} -> {d} bytes ({d} bytes a change)\n", .{
        wal_bytes_before,
        wal_bytes_after,
        @divFloor(wal_bytes_after - wal_bytes_before, change_count),
    });
    const started_at = std.Io.Clock.awake.now(io);
    var checkpoint = try board_store.writer.database.prepare("PRAGMA wal_checkpoint(PASSIVE)");
    defer checkpoint.finalize();

    try std.testing.expectEqual(.row, try checkpoint.step());
    const duration_microseconds = Histogram.microseconds_since(io, started_at);
    const log_frames = checkpoint.column_integer(1);
    const checkpointed_frames = checkpoint.column_integer(2);
    std.debug.print("  one checkpoint of it: {d} us; busy {d}, {d} of {d} frames\n", .{
        duration_microseconds,
        checkpoint.column_integer(0),
        checkpointed_frames,
        log_frames,
    });
    // The whole log was folded in, so the time is of all of it.
    try std.testing.expectEqual(log_frames, checkpointed_frames);
}

/// C: the first moves after opening the clone `name`, which has a large log
/// left over, with SQLite's auto-checkpoint or none.
fn probe_leftover_wal(
    io: std.Io,
    directory: []const u8,
    name: []const u8,
    autocheckpoint: Autocheckpoint,
    diagnostics: *store.Diagnostics,
) !void {
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try files.path_join(&path_buffer, .{ .directory = directory, .name = name });
    const wal_bytes_before = try wal_bytes(io, path);
    // The enum's own name, so the line says what the code calls it.
    std.debug.print("C, {s}: a {d}-byte log left over, auto-checkpoint {t}\n", .{
        name,
        wal_bytes_before,
        autocheckpoint,
    });
    try std.testing.expect(wal_bytes_before >= 1);
    var started_at = std.Io.Clock.awake.now(io);
    var board_store: store.Store = undefined;
    try store_open(&board_store, io, path, diagnostics);
    defer board_store.close();
    std.debug.print("  open: {d} us\n", .{Histogram.microseconds_since(io, started_at)});
    // On: SQLite's own auto-checkpoint, as when the outlier was seen; off:
    // none at all. Either pragma takes the store's hook away.
    const pragma: [:0]const u8 = switch (autocheckpoint) {
        .sqlite => autocheckpoint_sqlite,
        .off => autocheckpoint_off,
    };
    try board_store.writer.database.exec(pragma);
    // TL-1's first sub-tickets, in its Backlog, moved to its top.
    var move_index: u32 = 0;
    while (move_index < move_count_after_log) : (move_index += 1) {
        var moved: store.Ticket = undefined;
        const number = 2 + move_index;
        const position: store.tickets.Position = .{ .stage = .backlog, .index = .{ .at = 0 } };
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.move(&board_store, number, position, &changed_at, &moved);
        std.debug.print("  move {d} to the top: {d} us\n", .{
            move_index + 1,
            Histogram.microseconds_since(io, started_at),
        });
    }
}

test "write probe (by hand: KANBAN_PROBE_DIR)" {
    const directory_pointer = std.c.getenv("KANBAN_PROBE_DIR") orelse return error.SkipZigTest;
    const directory = std.mem.span(directory_pointer);
    try std.testing.expect(directory.len >= 1);
    const io = std.testing.io;
    const times = try std.testing.allocator.create(Times);
    defer std.testing.allocator.destroy(times);
    var diagnostics: store.Diagnostics = .{};
    probes_run(io, directory, times, &diagnostics) catch |probe_error| {
        // The one place a failure is said: SQLite's words, when a store did
        // not open, beside the error the test runner shows.
        std.debug.print("write probe failed: {s}\n", .{diagnostics.text() orelse "-"});
        return probe_error;
    };
}

fn probes_run(
    io: std.Io,
    directory: []const u8,
    times: *Times,
    diagnostics: *store.Diagnostics,
) !void {
    std.debug.assert(directory.len >= 1);
    try probe_autocheckpoint_sqlite(io, directory, times, diagnostics);
    try probe_autocheckpoint_off(io, directory, times, diagnostics);
    try probe_leftover_wal(io, directory, "probe-one.db", .sqlite, diagnostics);
    try probe_leftover_wal(io, directory, "probe-one-off.db", .off, diagnostics);
}

/// A log (WAL) frame's header: the page's number (big-endian, from byte 0)
/// and five more 4-byte fields.
const wal_frame_head_bytes: u32 = 24;
/// The log's own header, before its first frame.
const wal_head_bytes: u32 = 32;
/// The most tables and indexes the probe tells apart: the schema has about
/// 20 (`dbstat` names each).
const name_count_max: u8 = 64;
/// A table's or index's longest name the probe keeps.
const name_bytes_max: u8 = 64;
/// The store's page size: of every file probes A to E open, and of F's clone
/// and first copy. The store rebuilds a file made with another size as it
/// opens it; F reads its 4 KiB copy through a reader alone, which does not.
const page_bytes: u32 = store.settings.page_bytes;
/// One log frame of a page of the probe's files: its header and the page.
const wal_frame_bytes: u32 = wal_frame_head_bytes + page_bytes;
/// The most log bytes one change may write: 4,000 frames, far past the about
/// 60 the largest change writes.
const change_log_bytes_max: u32 = 4_000 * wal_frame_bytes;

comptime {
    // A whole number of frames.
    std.debug.assert(change_log_bytes_max % wal_frame_bytes == 0);
}
/// Decimal kilobytes, the unit of the write-size target (61 KB a change).
const bytes_per_kb_float: f64 = 1000;

/// The log frames of one kind of change: by the table or index of their
/// page, on a page free when the probe began, or on a page the file grew by.
const Counts = struct {
    by_name: [name_count_max]u32 = @splat(0),
    free: u32 = 0,
    grown: u32 = 0,

    /// What `frames_add` counts: whole frames of a log, and the name index
    /// of each page of the file, the first page first, or null for a page
    /// free when the probe began.
    const Frames = struct {
        log: []const u8,
        page_bytes: u32,
        page_names: []const ?u8,
    };

    fn total(counts: *const Counts) u64 {
        var sum: u64 = @as(u64, counts.free) + counts.grown;
        for (counts.by_name) |count| sum += count;
        return sum;
    }

    /// Adds the frames in `frames.log`, each by the name of its page, as
    /// free, or as grown for a page past `frames.page_names`. Gives the
    /// frames added.
    fn frames_add(counts: *Counts, frames: Frames) u32 {
        std.debug.assert(frames.page_bytes >= 1);
        const frame_bytes = wal_frame_head_bytes + frames.page_bytes;
        // Only whole frames: the caller reads from frame to frame.
        std.debug.assert(frames.log.len % frame_bytes == 0);
        const frame_count: u32 = @intCast(@divExact(frames.log.len, frame_bytes));
        const total_before = counts.total();
        for (0..frame_count) |frame_index| {
            const head = frames.log[frame_index * frame_bytes ..][0..4];
            const page_number = std.mem.readInt(u32, head, .big);
            // Page numbers start at 1.
            std.debug.assert(page_number >= 1);
            const page_index = page_number - 1;
            if (page_index < frames.page_names.len) {
                if (frames.page_names[page_index]) |name| {
                    std.debug.assert(name < name_count_max);
                    counts.by_name[name] += 1;
                } else {
                    counts.free += 1;
                }
            } else {
                counts.grown += 1;
            }
        }
        std.debug.assert(counts.total() == total_before + frame_count);
        return frame_count;
    }
};

/// The tables' and indexes' names, as `dbstat` gives them, each kept once.
const Names = struct {
    texts: [name_count_max][name_bytes_max]u8 = undefined,
    lengths: [name_count_max]u8 = undefined,
    count: u8 = 0,

    /// The index of `name`, which is added when it is new.
    fn intern(names: *Names, name: []const u8) !u8 {
        std.debug.assert(name.len >= 1);
        std.debug.assert(names.count <= name_count_max);
        for (0..names.count) |kept_index| {
            const kept_name = names.text(@intCast(kept_index));
            if (std.mem.eql(u8, kept_name, name)) return @intCast(kept_index);
        }
        if (names.count == name_count_max) return error.NamesTooMany;
        if (name.len > name_bytes_max) return error.NameTooLong;
        const added = names.count;
        @memcpy(names.texts[added][0..name.len], name);
        names.lengths[added] = @intCast(name.len);
        names.count += 1;
        std.debug.assert(added < names.count);
        return added;
    }

    fn text(names: *const Names, name_index: u8) []const u8 {
        std.debug.assert(name_index < names.count);
        std.debug.assert(names.lengths[name_index] >= 1);
        return names.texts[name_index][0..names.lengths[name_index]];
    }
};

/// The log frames each kind of change writes, by the table or index of their
/// page: what makes up the bytes a change writes to the log. It maps every
/// page of the file to its table or index once, through `dbstat`; a page the
/// run frees and uses again keeps its first name, a small error over 1,000
/// rounds. Page 1 is named `sqlite_schema`, but a change also writes it for
/// the file's header (its free-page list and change counter). Made in place,
/// on the heap (its log buffer is about 4 MB), with `init`.
const Pages = struct {
    allocator: std.mem.Allocator,
    names: Names = .{},
    /// Each page's name index, the first page first, or null for a page free
    /// when the probe began.
    page_names: []?u8,
    kind_counts: std.EnumArray(Kind, Counts) = .initFill(.{}),
    /// The log beside the file, read from `log_offset` on after each change.
    log: std.Io.File,
    log_offset: u64 = wal_head_bytes,
    log_buffer: [change_log_bytes_max]u8 = undefined,

    /// Takes over the log of the file `board_store` has open, at `log_path`:
    /// turns its checkpoints off, so every frame stays to be read, and folds
    /// in and empties what it holds. Then maps every page to its table or
    /// index through `dbstat`, which reads the whole file.
    fn init(
        pages: *Pages,
        allocator: std.mem.Allocator,
        io: std.Io,
        board_store: *store.Store,
        log_path: []const u8,
    ) !void {
        std.debug.assert(log_path.len >= 1);
        const database = &board_store.writer.database;
        // Also takes the store's hook away, so nothing folds the log.
        try database.exec(autocheckpoint_off);

        try log_empty(database);
        // The store opened the file at its page size, the log buffer's.
        const page_bytes_opened = try store.migrations.page_bytes_read(database);
        std.debug.assert(page_bytes_opened == page_bytes);
        const page_count: u32 = @intCast(try pragma_integer(database, "PRAGMA page_count"));
        std.debug.assert(page_count >= 1);

        const page_names = try allocator.alloc(?u8, page_count);
        errdefer allocator.free(page_names);
        @memset(page_names, null);

        const log = try std.Io.Dir.cwd().openFile(io, log_path, .{
            .mode = .read_only,
            .allow_directory = false,
            .path_only = false,
        });
        errdefer log.close(io);

        if (try log.length(io) != 0) return error.LogNotEmpty;
        pages.* = .{
            .allocator = allocator,
            .page_names = page_names,
            .log = log,
        };
        try pages.names_read(database);
    }

    fn deinit(pages: *Pages, io: std.Io) void {
        std.debug.assert(pages.page_names.len >= 1);
        std.debug.assert(pages.log_offset >= wal_head_bytes);
        pages.log.close(io);
        pages.allocator.free(pages.page_names);
        pages.* = undefined;
    }

    /// Reads every page's table or index from `dbstat`.
    fn names_read(pages: *Pages, database: *sqlite.Database) !void {
        var statement = try database.prepare("SELECT name, pageno FROM dbstat");
        defer statement.finalize();

        var named_count: u32 = 0;
        while (try statement.step() == .row) {
            const page_number: u32 = @intCast(statement.column_integer(1));
            std.debug.assert(page_number >= 1);
            std.debug.assert(page_number <= pages.page_names.len);
            // Each page is in one table or index, so the loop names each once.
            std.debug.assert(named_count < pages.page_names.len);
            std.debug.assert(pages.page_names[page_number - 1] == null);
            pages.page_names[page_number - 1] = try pages.names.intern(statement.column_text(0));
            named_count += 1;
        }
        std.debug.assert(named_count <= pages.page_names.len);
        std.debug.print("pages: {d} of {d} in {d} tables and indexes, the rest free\n", .{
            named_count,
            pages.page_names.len,
            pages.names.count,
        });
    }

    /// Counts the frames the change of `kind` wrote to the log. The recorder
    /// interface's `started_at` is for `Times`: the frames need no time.
    fn change_done(pages: *Pages, io: std.Io, kind: Kind, started_at: std.Io.Timestamp) !void {
        _ = started_at;
        const log_bytes = try pages.log.length(io);
        // No checkpoint runs, so the log only grows.
        std.debug.assert(log_bytes >= pages.log_offset);
        const growth = log_bytes - pages.log_offset;
        if (growth > pages.log_buffer.len) return error.ChangeLogTooLarge;
        const log = pages.log_buffer[0..@intCast(growth)];
        const read = try pages.log.readPositionalAll(io, log, pages.log_offset);
        std.debug.assert(read == log.len);
        const counted = pages.kind_counts.getPtr(kind).frames_add(.{
            .log = log,
            .page_bytes = page_bytes,
            .page_names = pages.page_names,
        });
        // Every change writes at least its own page.
        std.debug.assert(counted >= 1);
        pages.log_offset = log_bytes;
    }

    /// Prints each kind's log frames and kilobytes a change, on average, and
    /// the tables and indexes they went to, the most first.
    fn print(pages: *const Pages) void {
        std.debug.assert(pages.names.count >= 1);
        var all_frames: u64 = 0;
        for (std.enums.values(Kind)) |kind| {
            const counts = pages.kind_counts.getPtrConst(kind);
            const kind_frames = counts.total();
            // Each change wrote at least one frame (`change_done`).
            std.debug.assert(kind_frames >= round_count);
            all_frames += kind_frames;
            const frames: Share = .{ .total = kind_frames, .count = round_count };
            const bytes: Share = .{ .total = kind_frames * wal_frame_bytes, .count = round_count };
            std.debug.print("{s}: {d:.1} frames, {d:.1} KB a change\n", .{
                @tagName(kind),
                frames.per_change(),
                bytes.per_change() / bytes_per_kb_float,
            });
            pages.print_names(counts);
        }
        std.debug.assert(all_frames >= change_count);
        const all_bytes: Share = .{ .total = all_frames * wal_frame_bytes, .count = change_count };
        std.debug.print("all {d} changes: {d:.1} KB a change\n", .{
            change_count,
            all_bytes.per_change() / bytes_per_kb_float,
        });
    }

    /// Prints the names with frames in `counts`, the most first, then the
    /// pages free at the start and the pages the file grew by.
    fn print_names(pages: *const Pages, counts: *const Counts) void {
        std.debug.assert(pages.names.count >= 1);
        std.debug.assert(pages.names.count <= name_count_max);
        var printed: [name_count_max]bool = @splat(false);
        for (0..pages.names.count) |_| {
            var most: ?u8 = null;
            for (0..pages.names.count) |index| {
                if (printed[index]) continue;
                if (counts.by_name[index] == 0) continue;
                if (most) |kept| {
                    if (counts.by_name[index] <= counts.by_name[kept]) continue;
                }
                most = @intCast(index);
            }
            const index = most orelse break;
            printed[index] = true;
            print_names_line(pages.names.text(index), counts.by_name[index]);
        }
        if (counts.free >= 1) print_names_line("(pages free at the start)", counts.free);
        if (counts.grown >= 1) print_names_line("(pages the file grew by)", counts.grown);
    }
};

/// One line of the probe's report: a name and its frames a change.
fn print_names_line(name: []const u8, frame_count: u32) void {
    std.debug.assert(name.len >= 1);
    const frames: Share = .{ .total = frame_count, .count = round_count };
    const average = frames.per_change();
    std.debug.print("  {s:<28} {d:.2}\n", .{ name, average });
}

/// A total and the changes it is over.
const Share = struct {
    total: u64,
    count: u64,

    /// `share.total` over `share.count`, as a decimal for the probe's lines.
    fn per_change(share: Share) f64 {
        std.debug.assert(share.count >= 1);
        return @as(f64, @floatFromInt(share.total)) / @as(f64, @floatFromInt(share.count));
    }
};

/// Folds in what the log holds and empties it, so it starts again at its
/// header: a clone may come with a log, or one its migrations left.
fn log_empty(database: *sqlite.Database) !void {
    var truncate = try database.prepare("PRAGMA wal_checkpoint(TRUNCATE)");
    defer truncate.finalize();

    // SQLite answers the checkpoint with one row.
    const answer = try truncate.step();
    std.debug.assert(answer == .row);
    if (truncate.column_integer(0) != 0) return error.CheckpointBusy;
}

/// The one integer a pragma gives.
fn pragma_integer(database: *sqlite.Database, pragma: [:0]const u8) !i64 {
    std.debug.assert(std.mem.startsWith(u8, pragma, "PRAGMA "));
    var statement = try database.prepare(pragma);
    defer statement.finalize();

    // A pragma that gives a value gives it in one row.
    const answer = try statement.step();
    std.debug.assert(answer == .row);
    return statement.column_integer(0);
}

/// D: the log frames of each kind of change, by table or index.
fn probe_pages(
    allocator: std.mem.Allocator,
    io: std.Io,
    directory: []const u8,
    diagnostics: *store.Diagnostics,
) !void {
    std.debug.assert(directory.len >= 1);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try files.path_join(&path_buffer, .{
        .directory = directory,
        .name = "probe-pages.db",
    });
    var board_store: store.Store = undefined;
    try store_open(&board_store, io, path, diagnostics);
    defer board_store.close();

    var log_path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const log_path = try wal_path_print(&log_path_buffer, path);
    const pages = try allocator.create(Pages);
    defer allocator.destroy(pages);

    try pages.init(allocator, io, &board_store, log_path);
    defer pages.deinit(io);
    std.debug.print("D, log frames by table or index ({d}-byte pages):\n", .{page_bytes});

    try rounds_run(&board_store, io, pages);
    pages.print();
}

test "write probe by table or index (by hand: KANBAN_PROBE_PAGES_DIR)" {
    const variable = "KANBAN_PROBE_PAGES_DIR";
    const directory_pointer = std.c.getenv(variable) orelse return error.SkipZigTest;
    const directory = std.mem.span(directory_pointer);
    try std.testing.expect(directory.len >= 1);
    var diagnostics: store.Diagnostics = .{};
    const allocator = std.testing.allocator;
    probe_pages(allocator, std.testing.io, directory, &diagnostics) catch |probe_error| {
        std.debug.print("write probe failed: {s}\n", .{diagnostics.text() orelse "-"});
        return probe_error;
    };
}

// Worked by hand, with 16-byte pages (40-byte frames): pages 1 and 2 are in
// name 0, page 3 in name 1, page 4 is free. Frames for pages 2, 3, 2, 4, 5
// and 9 count 2 for name 0, 1 for name 1, 1 free, and 2 grown (5, the first
// past the 4 pages, and 9).
test "log frames are counted by the table or index of their page" {
    const test_page_bytes: u32 = 16;
    const frame_bytes = wal_frame_head_bytes + test_page_bytes;
    var log: [6 * frame_bytes]u8 = @splat(0xaa);
    for ([_]u32{ 2, 3, 2, 4, 5, 9 }, 0..) |page_number, index| {
        std.mem.writeInt(u32, log[index * frame_bytes ..][0..4], page_number, .big);
    }
    const page_names = [_]?u8{ 0, 0, 1, null };
    var counts: Counts = .{};
    const frames: Counts.Frames = .{
        .log = &log,
        .page_bytes = test_page_bytes,
        .page_names = &page_names,
    };
    try std.testing.expectEqual(6, counts.frames_add(frames));
    try std.testing.expectEqualSlices(u32, &.{ 2, 1 }, counts.by_name[0..2]);
    try std.testing.expectEqual(1, counts.free);
    try std.testing.expectEqual(2, counts.grown);
    var none = frames;
    none.log = log[0..0];
    try std.testing.expectEqual(0, counts.frames_add(none));
}

// On a small board (with `dbstat` in the build), a comment added writes
// frames to the `comment` table, and the frames counted are the frames
// SQLite says its log holds.
test "a change's log frames are counted by table on a small board" {
    var directory = store.testing.temporary_directory();
    defer directory.cleanup();
    var board_store: store.Store = undefined;
    try store.testing.store_open(&board_store, &directory);
    defer board_store.close();

    try store.testing.tickets_make(&board_store, 1);
    // The store's file is on disk, so it has a path.
    const path = board_store.writer.database.filename().?;
    var log_path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const log_path = try wal_path_print(&log_path_buffer, path);
    const io = std.testing.io;
    const pages = try std.testing.allocator.create(Pages);
    defer std.testing.allocator.destroy(pages);

    try pages.init(std.testing.allocator, io, &board_store, log_path);
    defer pages.deinit(io);

    var comment: store.Comment = undefined;
    const started_at = std.Io.Clock.awake.now(io);
    try store.comments.add(&board_store, 1, "A probe comment.", &changed_at, &comment);
    try pages.change_done(io, .comment_add, started_at);
    const counts = pages.kind_counts.getPtrConst(.comment_add);
    var comment_name: ?u8 = null;
    for (0..pages.names.count) |index| {
        const name = pages.names.text(@intCast(index));
        if (std.mem.eql(u8, name, "comment")) comment_name = @intCast(index);
    }
    try std.testing.expect(comment_name != null);
    try std.testing.expect(counts.by_name[comment_name.?] >= 1);
    // SQLite's own count of the log's frames, the second column.
    var checkpoint = try board_store.writer.database.prepare("PRAGMA wal_checkpoint(PASSIVE)");
    defer checkpoint.finalize();
    try std.testing.expectEqual(.row, try checkpoint.step());
    try std.testing.expectEqual(@as(i64, @intCast(counts.total())), checkpoint.column_integer(1));
}

/// E's changes of each kind.
const tail_change_count: u32 = 1_000;
/// The slowest changes E keeps of each kind: with `tail_change_count`
/// changes, the last of them is the p99 at nearest rank (`Histogram`).
const tail_kept_count: u32 = tail_change_count / 100 + 1;
/// The search index's structure record (SQLite's `fts5StructureDecode`): a
/// 4-byte cookie, a 4-byte version 2 mark, then three varints: the level
/// count, the segment count, and the write counter, the leaf pages written
/// so far. The counts are at most `structure_segment_count_max`, 2 bytes
/// each; the counter is up to 9.
const structure_cookie_bytes: u32 = 4;
const structure_version_2_mark = [4]u8{ 0xff, 0x00, 0x00, 0x01 };
/// SQLite's `FTS5_MAX_SEGMENT`.
const structure_segment_count_max: u32 = 2_000;
const structure_count_bytes_max: u32 = 2;
const varint_bytes_max: u32 = 9;
const structure_head_bytes: u32 = structure_cookie_bytes + structure_version_2_mark.len +
    2 * structure_count_bytes_max + varint_bytes_max;
/// The record is at rowid 10 of the index's `_data` table
/// (`FTS5_STRUCTURE_ROWID`); E reads its head as hex text.
const structure_query = std.fmt.comptimePrint(
    "SELECT hex(substr(block, 1, {d})) FROM ticket_search_data WHERE id = 10",
    .{structure_head_bytes},
);
/// The leaf pages of one unit of FTS5's automatic merge work
/// (`FTS5_WORK_UNIT`). A change whose writes cross a multiple of it is due
/// merge work: SQLite then merges up to 64 leaf pages times the level
/// count for each unit crossed, on the levels it picks, but only when a level has a merge in
/// progress, `automerge` (4) or more segments, or enough deleted rows
/// (`deletemerge`). A merge may take many changes to finish.
const merge_work_leaf_count: u64 = 64;
/// The text of E's changes, and its longest, with a u32's most digits.
const tail_text_format = "Probe text {d}.";
const tail_text_bytes_max: u32 = std.fmt.count(tail_text_format, .{std.math.maxInt(u32)});

comptime {
    std.debug.assert(tail_kept_count * 100 > tail_change_count);
    std.debug.assert((tail_kept_count - 1) * 100 == tail_change_count);
    std.debug.assert(structure_head_bytes == 21);
    std.debug.assert(structure_segment_count_max < 1 << (7 * structure_count_bytes_max));
}

/// The kinds of change E times: the two that write searchable text and
/// stalled in the gate's run.
const TailKind = enum { description, comment_add };

/// The search index's state E reads before and after each change.
const Structure = struct {
    segment_count: u32,
    /// The leaf pages flushed to new segments, and the rows deleted, since
    /// the index was made (`nWriteCounter`).
    write_count: u64,
};

/// The start of a statement's SQL E keeps: enough to tell the store's
/// statements apart.
const statement_sql_bytes_max: u8 = 60;

/// One statement E keeps: the start of its SQL and how long it ran.
const KeptStatement = struct {
    sql_buffer: [statement_sql_bytes_max]u8,
    sql_bytes: u8,
    duration_nanoseconds: u64,

    fn sql(kept: *const KeptStatement) []const u8 {
        std.debug.assert(kept.sql_bytes >= 1);
        std.debug.assert(kept.sql_bytes <= statement_sql_bytes_max);
        return kept.sql_buffer[0..kept.sql_bytes];
    }
};

/// The statements of a change E keeps: its longest. The outer statement
/// counts the time of FTS5's statements inside it, so with several kept, the
/// gap between COMMIT and its FTS5 statements is the log write's.
const longest_kept_count_max: u8 = 4;

/// A change's longest statements as SQLite's profile hook reports them,
/// longest first, and how many statements it ran.
const Longest = struct {
    kept: [longest_kept_count_max]KeptStatement = undefined,
    kept_count: u8 = 0,
    statement_count: u32 = 0,

    fn on_statement(longest: *Longest, time: *const sqlite.Database.StatementTime) void {
        std.debug.assert(time.sql.len >= 1);
        std.debug.assert(longest.kept_count <= longest_kept_count_max);
        longest.statement_count += 1;
        // Where it goes among the kept, longest first.
        var index: u8 = longest.kept_count;
        while (index > 0) : (index -= 1) {
            if (longest.kept[index - 1].duration_nanoseconds >= time.duration_nanoseconds) break;
        }
        if (index == longest_kept_count_max) return;
        const last_index: u8 = @min(longest.kept_count, longest_kept_count_max - 1);
        var move_index: u8 = last_index;
        while (move_index > index) : (move_index -= 1) {
            longest.kept[move_index] = longest.kept[move_index - 1];
        }
        const sql = time.sql[0..@min(time.sql.len, statement_sql_bytes_max)];
        longest.kept[index] = .{
            .sql_buffer = undefined,
            .sql_bytes = @intCast(sql.len),
            .duration_nanoseconds = time.duration_nanoseconds,
        };
        @memcpy(longest.kept[index].sql_buffer[0..sql.len], sql);
        longest.kept_count = last_index + 1;
        std.debug.assert(longest.kept_count >= 1);
    }

    fn slice(longest: *const Longest) []const KeptStatement {
        std.debug.assert(longest.kept_count <= longest_kept_count_max);
        return longest.kept[0..longest.kept_count];
    }
};

/// One change E timed: how long it took, the log frames it wrote, the pages
/// it read that the writer's cache did not hold, the reads it sent to the
/// disk, its longest statements, and the search index's structure before
/// and after it.
const TailChange = struct {
    duration_microseconds: u32,
    frame_count: u32,
    cache_miss_count: u64,
    disk_read_count: u64,
    longest: Longest,
    before: Structure,
    after: Structure,

    /// It finished a merge: fewer segments after it. A merge of deleted
    /// rows in a level of one segment leaves the count the same, so it does
    /// not show here.
    fn merge_finished(change: *const TailChange) bool {
        std.debug.assert(change.before.segment_count <= structure_segment_count_max);
        std.debug.assert(change.after.segment_count <= structure_segment_count_max);
        return change.after.segment_count < change.before.segment_count;
    }

    /// It was due merge work: its writes crossed a unit of merge work
    /// (`merge_work_leaf_count`), whether or not a level had any to do.
    fn merge_due(change: *const TailChange) bool {
        std.debug.assert(change.after.write_count >= change.before.write_count);
        const units_before = change.before.write_count / merge_work_leaf_count;
        const units_after = change.after.write_count / merge_work_leaf_count;
        std.debug.assert(units_after >= units_before);
        return units_after != units_before;
    }

    fn slower(_: void, left: TailChange, right: TailChange) bool {
        return left.duration_microseconds > right.duration_microseconds;
    }
};

/// The slowest changes of one kind, in no order, how many of all its changes
/// were due merge work, and all its changes' cache misses and disk reads,
/// the baseline the slowest are read against.
const Slowest = struct {
    kept: [tail_kept_count]TailChange = undefined,
    kept_count: u32 = 0,
    added_count: u32 = 0,
    merge_due_count: u32 = 0,
    cache_miss_total: u64 = 0,
    disk_read_total: u64 = 0,

    /// Counts `change`, and keeps it in place of the fastest kept when it is
    /// slower, or when fewer than `tail_kept_count` are kept.
    fn add(slowest: *Slowest, change: TailChange) void {
        std.debug.assert(slowest.kept_count <= tail_kept_count);
        std.debug.assert(slowest.merge_due_count <= slowest.added_count);
        std.debug.assert(slowest.added_count < tail_change_count);
        slowest.added_count += 1;
        if (change.merge_due()) slowest.merge_due_count += 1;
        slowest.cache_miss_total += change.cache_miss_count;
        slowest.disk_read_total += change.disk_read_count;
        if (slowest.kept_count < tail_kept_count) {
            slowest.kept[slowest.kept_count] = change;
            slowest.kept_count += 1;
            return;
        }
        var fastest_index: u32 = 0;
        for (slowest.kept, 0..) |candidate, index| {
            const fastest_microseconds = slowest.kept[fastest_index].duration_microseconds;
            if (candidate.duration_microseconds < fastest_microseconds) {
                fastest_index = @intCast(index);
            }
        }
        const fastest = &slowest.kept[fastest_index];
        if (change.duration_microseconds > fastest.duration_microseconds) fastest.* = change;
        std.debug.assert(slowest.kept_count == tail_kept_count);
    }

    /// Prints the kept changes, slowest first; the last is the p99.
    fn print(slowest: *Slowest, kind: TailKind) void {
        std.debug.assert(slowest.kept_count == tail_kept_count);
        std.debug.assert(slowest.added_count == tail_change_count);
        const kept = slowest.kept[0..slowest.kept_count];
        std.mem.sort(TailChange, kept, {}, TailChange.slower);
        const heading_format = "{t}: {d} of {d} were due merge work;" ++
            " the {d} slowest (the last is the p99):\n";
        std.debug.print(heading_format, .{
            kind,
            slowest.merge_due_count,
            slowest.added_count,
            slowest.kept_count,
        });
        std.debug.print("  all its changes: {d} cache misses, {d} disk reads\n", .{
            slowest.cache_miss_total,
            slowest.disk_read_total,
        });
        for (kept) |*change| {
            const line_format = "  {d:>7} us {d:>6} frames {d:>5} misses {d:>5} disk" ++
                "  segments {d} -> {d}{s}{s}\n";
            std.debug.print(line_format, .{
                change.duration_microseconds,
                change.frame_count,
                change.cache_miss_count,
                change.disk_read_count,
                change.before.segment_count,
                change.after.segment_count,
                if (change.merge_due()) "  merge due" else "",
                if (change.merge_finished()) ", finished" else "",
            });
            std.debug.print("    {d} statements, the longest:\n", .{
                change.longest.statement_count,
            });
            for (change.longest.slice()) |*statement| {
                std.debug.print("      {d} ms: {s}\n", .{
                    @divFloor(statement.duration_nanoseconds, std.time.ns_per_ms),
                    statement.sql(),
                });
            }
        }
    }
};

/// The reads this process has sent to a storage device since it began
/// (`getrusage`'s `ru_inblock`): reads the system's file cache could not
/// serve. macOS counts one for each read it sends, not for each block, and
/// counts its read-ahead too, so a change can be charged for pages a later
/// one uses. E runs on one thread, so the count's growth over a change is
/// the change's.
fn disk_read_count() u64 {
    const usage = std.posix.getrusage(std.posix.rusage.SELF);
    std.debug.assert(usage.inblock >= 0);
    return @intCast(usage.inblock);
}

/// Reads SQLite's varint at `index.*` in `bytes` and moves `index.*` past
/// it: big-endian, 7 bits a byte while the top bit is set, at most 9 bytes,
/// the ninth with all 8 bits (`sqlite3Fts5GetVarint`).
fn varint_read(bytes: []const u8, index: *u32) error{Truncated}!u64 {
    std.debug.assert(index.* <= bytes.len);
    const start = index.*;
    var value: u64 = 0;
    for (0..varint_bytes_max) |position| {
        if (index.* == bytes.len) return error.Truncated;
        const byte = bytes[index.*];
        index.* += 1;
        if (position == varint_bytes_max - 1) {
            value = (value << 8) | byte;
            break;
        }
        value = (value << 7) | (byte & 0x7f);
        if (byte & 0x80 == 0) break;
    }
    std.debug.assert(index.* - start >= 1);
    std.debug.assert(index.* - start <= varint_bytes_max);
    return value;
}

/// The segment count and write counter in `head`, the start of a structure
/// record.
fn structure_parse(head: []const u8) error{ Truncated, Corrupt }!Structure {
    std.debug.assert(head.len <= structure_head_bytes);
    if (head.len < structure_cookie_bytes) return error.Truncated;
    var index: u32 = structure_cookie_bytes;
    const mark = &structure_version_2_mark;
    if (head.len >= index + mark.len) {
        if (std.mem.eql(u8, head[index..][0..mark.len], mark)) index += mark.len;
    }
    _ = try varint_read(head, &index);
    const segment_count = try varint_read(head, &index);
    const write_count = try varint_read(head, &index);
    std.debug.assert(index <= head.len);
    if (segment_count > structure_segment_count_max) return error.Corrupt;
    return .{ .segment_count = @intCast(segment_count), .write_count = write_count };
}

/// The search index's structure now.
fn structure_read(database: *sqlite.Database) !Structure {
    var statement = try database.prepare(structure_query);
    defer statement.finalize();
    if (try statement.step() != .row) return error.NoSearchStructure;
    var head: [structure_head_bytes]u8 = undefined;
    const bytes = try std.fmt.hexToBytes(&head, statement.column_text(0));
    std.debug.assert(bytes.len <= structure_head_bytes);
    const structure = try structure_parse(bytes);
    std.debug.assert(structure.segment_count <= structure_segment_count_max);
    return structure;
}

/// One change for E to make: its kind, the ticket it changes, and the
/// number its text names.
const TailOptions = struct { kind: TailKind, ticket_number: u32, text_index: u32 };

/// Makes the change `options` names, and gives back its time, its frames,
/// the pages it read that the writer's cache did not hold, the reads it sent
/// to the disk, and the index's structure before and after. Nothing folds
/// the log while E runs, so the log's growth is the change's frames.
fn tail_change(
    board_store: *store.Store,
    io: std.Io,
    path: []const u8,
    options: TailOptions,
) !TailChange {
    std.debug.assert(options.ticket_number >= 1);
    var text_buffer: [tail_text_bytes_max]u8 = undefined;
    // `tail_text_bytes_max` holds the longest text.
    const text = std.fmt.bufPrint(&text_buffer, tail_text_format, .{options.text_index}) catch
        unreachable;
    const database = &board_store.writer.database;
    const before = try structure_read(database);
    const log_bytes_before = try wal_bytes(io, path);
    const cache_miss_count_before = database.cache_miss_count();
    const disk_read_count_before = disk_read_count();
    var longest: Longest = .{};
    const duration_microseconds = timed: {
        database.profile_set(Longest, &longest, Longest.on_statement);
        // The hook holds a pointer to `longest`, and the readings after the
        // change are not its statements.
        defer database.profile_clear();
        const started_at = std.Io.Clock.awake.now(io);
        try tail_change_make(board_store, options, text);
        break :timed Histogram.microseconds_since(io, started_at);
    };
    std.debug.assert(longest.kept_count >= 1);
    const cache_miss_count_after = database.cache_miss_count();
    // SQLite's count only grows: it is read, never reset.
    std.debug.assert(cache_miss_count_after >= cache_miss_count_before);
    const disk_read_count_after = disk_read_count();
    std.debug.assert(disk_read_count_after >= disk_read_count_before);
    const log_bytes_after = try wal_bytes(io, path);
    return .{
        .duration_microseconds = duration_microseconds,
        .frame_count = try tail_frame_count(log_bytes_before, log_bytes_after),
        .cache_miss_count = cache_miss_count_after - cache_miss_count_before,
        .disk_read_count = disk_read_count_after - disk_read_count_before,
        .longest = longest,
        .before = before,
        .after = try structure_read(database),
    };
}

/// Makes the change `options` names, with `text`.
fn tail_change_make(board_store: *store.Store, options: TailOptions, text: []const u8) !void {
    std.debug.assert(options.ticket_number >= 1);
    std.debug.assert(text.len >= 1);
    switch (options.kind) {
        .description => {
            var ticket: store.Ticket = undefined;
            try store.tickets.set_description(
                board_store,
                options.ticket_number,
                text,
                &changed_at,
                &ticket,
            );
        },
        .comment_add => {
            var comment: store.Comment = undefined;
            try store.comments.add(
                board_store,
                options.ticket_number,
                text,
                &changed_at,
                &comment,
            );
        },
    }
}

/// The log frames a change wrote: the log's growth over it, from `log_bytes_before`
/// to `log_bytes_after`, less the log's own header when it began empty.
fn tail_frame_count(log_bytes_before: u64, log_bytes_after: u64) !u32 {
    std.debug.assert(log_bytes_after > log_bytes_before);
    // An empty log gains its own header with its first frame.
    const log_header_bytes: u64 = if (log_bytes_before == 0) wal_head_bytes else 0;
    const change_log_bytes = log_bytes_after - log_bytes_before - log_header_bytes;
    // A measured size: a change past the bound ends the run with an error.
    if (change_log_bytes > change_log_bytes_max) return error.ChangeTooLarge;
    // Every change writes at least its own page.
    std.debug.assert(change_log_bytes >= wal_frame_bytes);
    return @intCast(@divExact(change_log_bytes, wal_frame_bytes));
}

/// E: `tail_change_count` changes of each kind, on random tickets of the
/// full board in the clone `probe-tail.db`, from an empty log with no
/// auto-checkpoint.
fn probe_tail(io: std.Io, directory: []const u8, diagnostics: *store.Diagnostics) !void {
    std.debug.assert(directory.len >= 1);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try files.path_join(&path_buffer, .{
        .directory = directory,
        .name = "probe-tail.db",
    });
    var board_store: store.Store = undefined;
    try store_open(&board_store, io, path, diagnostics);
    defer board_store.close();
    try board_store.writer.database.exec(autocheckpoint_off);
    try log_empty(&board_store.writer.database);
    std.debug.print("E, single changes ({d}-byte pages):\n", .{page_bytes});

    var prng: std.Random.DefaultPrng = .init(23);
    const random = prng.random();
    var slowest: std.EnumArray(TailKind, Slowest) = .initFill(.{});
    for (0..tail_change_count) |index| {
        for (std.enums.values(TailKind)) |kind| {
            const change = try tail_change(&board_store, io, path, .{
                .kind = kind,
                .ticket_number = random.intRangeAtMost(u32, 1, Shape.full.ticket_count),
                .text_index = @intCast(index),
            });
            slowest.getPtr(kind).add(change);
        }
    }
    for (std.enums.values(TailKind)) |kind| {
        std.debug.assert(slowest.getPtrConst(kind).added_count == tail_change_count);
        slowest.getPtr(kind).print(kind);
    }
}

test "write probe E (by hand: KANBAN_PROBE_TAIL_DIR)" {
    const directory_pointer = std.c.getenv("KANBAN_PROBE_TAIL_DIR") orelse {
        return error.SkipZigTest;
    };
    const directory = std.mem.span(directory_pointer);
    try std.testing.expect(directory.len >= 1);
    var diagnostics: store.Diagnostics = .{};
    probe_tail(std.testing.io, directory, &diagnostics) catch |probe_error| {
        std.debug.print("write probe failed: {s}\n", .{diagnostics.text() orelse "-"});
        return probe_error;
    };
}

// Worked by hand: a version 2 head (cookie 5, the mark), 3 levels, 0x81 0x04
// segments (1 × 128 + 4 = 132), then a write counter of 0x82 0x80 0x00
// (2 × 128² = 32,768); a version 1 head with 2 levels, 5 segments and a
// counter of 7; and a head cut inside its counter.
test "a structure record's head gives its segments and write counter" {
    const version_2 = [_]u8{ 0, 0, 0, 5, 0xff, 0, 0, 1, 3, 0x81, 0x04, 0x82, 0x80, 0x00 };
    const parsed = try structure_parse(&version_2);
    try std.testing.expectEqual(132, parsed.segment_count);
    try std.testing.expectEqual(32_768, parsed.write_count);
    const version_1 = [_]u8{ 0, 0, 0, 5, 2, 5, 7 };
    const expected: Structure = .{ .segment_count = 5, .write_count = 7 };
    try std.testing.expectEqual(expected, try structure_parse(&version_1));
    try std.testing.expectError(error.Truncated, structure_parse(version_2[0..12]));
    try std.testing.expectError(error.Truncated, structure_parse(version_2[0..3]));
    // 0x8f 0x51 is 15 × 128 + 81 = 2,001 segments, one past the most.
    const too_many = [_]u8{ 0, 0, 0, 5, 2, 0x8f, 0x51, 7 };
    try std.testing.expectError(error.Corrupt, structure_parse(&too_many));
}

// Worked by hand: times 3, 1, 5, 2, 4 and 0 ms keep 5, 4, 3 and 2, longest
// first; six statements counted.
test "a change keeps its longest statements, longest first" {
    var longest: Longest = .{};
    for ([_]u64{ 3, 1, 5, 2, 4, 0 }) |milliseconds| {
        const time: sqlite.Database.StatementTime = .{
            .sql = "SELECT 1",
            .duration_nanoseconds = milliseconds * std.time.ns_per_ms,
        };
        longest.on_statement(&time);
    }
    try std.testing.expectEqual(6, longest.statement_count);
    try std.testing.expectEqual(longest_kept_count_max, longest.kept_count);
    var kept_milliseconds: [longest_kept_count_max]u64 = undefined;
    for (longest.slice(), 0..) |kept, index| {
        kept_milliseconds[index] = @divExact(kept.duration_nanoseconds, std.time.ns_per_ms);
    }
    try std.testing.expectEqualSlices(u64, &.{ 5, 4, 3, 2 }, &kept_milliseconds);
}

// Worked by hand: nine bytes, eight of 0xff (7 bits each, 56 ones) and a
// ninth of 0xff (8 bits), is 2^64 - 1.
test "a nine-byte varint takes all eight bits of its last byte" {
    const bytes: [9]u8 = @splat(0xff);
    var index: u32 = 0;
    try std.testing.expectEqual(std.math.maxInt(u64), try varint_read(&bytes, &index));
    try std.testing.expectEqual(9, index);
}

// Worked by hand: a change from 63 to 64 leaf pages crosses a unit of merge
// work, one from 64 to 127 does not.
test "the slowest changes are kept, and every change due merge work is counted" {
    var slowest: Slowest = .{};
    for (0..tail_change_count) |index| {
        const worked = index % 100 == 0;
        slowest.add(.{
            .duration_microseconds = @intCast(index),
            .frame_count = 1,
            .cache_miss_count = 2,
            .disk_read_count = 1,
            .longest = .{},
            .before = .{ .segment_count = 4, .write_count = if (worked) 63 else 64 },
            .after = .{ .segment_count = 5, .write_count = if (worked) 64 else 127 },
        });
    }
    try std.testing.expectEqual(tail_kept_count, slowest.kept_count);
    try std.testing.expectEqual(10, slowest.merge_due_count);
    try std.testing.expectEqual(2 * tail_change_count, slowest.cache_miss_total);
    try std.testing.expectEqual(tail_change_count, slowest.disk_read_total);
    for (slowest.kept) |change| {
        try std.testing.expect(change.duration_microseconds >= tail_change_count - tail_kept_count);
    }
}

// On a small board, from an empty log, a description change's frames are
// the frames SQLite says its log holds, its header left out, and the
// index's write counter grows.
test "a single change's frames and structure on a small board" {
    var directory = store.testing.temporary_directory();
    defer directory.cleanup();
    var board_store: store.Store = undefined;
    try store.testing.store_open(&board_store, &directory);
    defer board_store.close();

    try store.testing.tickets_make(&board_store, 1);
    const database = &board_store.writer.database;
    try database.exec(autocheckpoint_off);
    try log_empty(database);
    const path = database.filename().?;
    const change = try tail_change(&board_store, std.testing.io, path, .{
        .kind = .description,
        .ticket_number = 1,
        .text_index = 0,
    });
    try std.testing.expect(change.after.write_count > change.before.write_count);
    // At least the change's own update and its commit, each reported.
    try std.testing.expect(change.longest.statement_count >= 2);
    try std.testing.expect(change.longest.kept_count >= 2);
    try std.testing.expect(change.longest.slice()[0].sql().len >= 1);
    // SQLite's own count of the log's frames, the second column.
    var checkpoint = try database.prepare("PRAGMA wal_checkpoint(PASSIVE)");
    defer checkpoint.finalize();
    try std.testing.expectEqual(.row, try checkpoint.step());
    try std.testing.expectEqual(@as(i64, change.frame_count), checkpoint.column_integer(1));
}

/// F's next pages in each walk: ten times the one-level bench's samples, so
/// its p99 (the 11th-longest page) is not decided by one or two pages. With
/// one reader, warmer than the server's pool, it is a floor for the store's
/// part of the bench's time, not that time.
const walk_page_count: u32 = 10 * one_level.sample_count;
/// The column F walks: the one-level board's parent's Backlog, where every
/// sub-ticket is, as the one-level bench reads it.
const walk_column: store.levels.Column = .{
    .parent = one_level.parent_number,
    .stage = .backlog,
};
/// The files F walks, in order: the clone as the bench left it, then two
/// copies `VACUUM INTO` packs from it, at the store's page size and at
/// SQLite's default. The clone against the first copy shows what the
/// bench's changes did to the file; the two copies show the page size.
const ReadFile = struct { name: []const u8, page_bytes_expected: u32, copied: bool };
const read_files = [_]ReadFile{
    .{ .name = "probe-read.db", .page_bytes_expected = page_bytes, .copied = false },
    .{ .name = "probe-read-1k.db", .page_bytes_expected = page_bytes, .copied = true },
    .{
        .name = "probe-read-4k.db",
        .page_bytes_expected = store.settings.page_bytes_sqlite_default,
        .copied = true,
    },
};

comptime {
    std.debug.assert(walk_page_count >= 100);
    // The names say 1k and 4k.
    std.debug.assert(page_bytes == 1024);
    std.debug.assert(store.settings.page_bytes_sqlite_default == 4096);
    // The clone is first: every copy is made from it.
    std.debug.assert(!read_files[0].copied);
    for (read_files[1..]) |file| std.debug.assert(file.copied);
}

/// What a walk saw beyond its times: where its slowest page was, how many
/// pages missed the read target, and how many times it went back to the
/// column's start.
const Walk = struct { slowest_index: u32 = 0, missed_count: u32 = 0, wrap_count: u32 = 0 };

/// The level and page a walk reads into, made once, as each is too large
/// for the stack.
const WalkBuffers = struct { level: *store.levels.Level, page: *store.levels.ColumnPage };

/// Times `walk_page_count` next pages of `walk_column` on `reader` into
/// empty `times`, from the cursor the level read gives on, and back to it
/// at the column's end, as the one-level bench walks them.
fn read_walk(
    reader: *store.Connection,
    io: std.Io,
    buffers: WalkBuffers,
    times: *Histogram,
) !Walk {
    std.debug.assert(times.total_count == 0);
    std.debug.assert(!reader.database.in_transaction());
    try store.levels.get_level(reader, walk_column.parent, buffers.level);
    const cursor_first = buffers.level.columns.getPtrConst(.backlog).page.next orelse {
        return error.ColumnShort;
    };
    var cursor = cursor_first;
    var walk: Walk = .{};
    var duration_microseconds_max: u32 = 0;
    for (0..walk_page_count) |index| {
        const started_at = std.Io.Clock.awake.now(io);
        try store.levels.list_column(reader, walk_column, &cursor, buffers.page);
        const duration_microseconds = Histogram.microseconds_since(io, started_at);
        times.record(duration_microseconds);
        if (duration_microseconds > targets.read_microseconds_max) walk.missed_count += 1;
        if (duration_microseconds > duration_microseconds_max) {
            duration_microseconds_max = duration_microseconds;
            walk.slowest_index = @intCast(index);
        }
        if (buffers.page.next) |next| {
            cursor = next;
        } else {
            cursor = cursor_first;
            walk.wrap_count += 1;
        }
    }
    std.debug.assert(times.total_count == walk_page_count);
    std.debug.assert(walk.missed_count <= walk_page_count);
    std.debug.assert(walk.wrap_count <= walk_page_count);
    std.debug.assert(walk.slowest_index < walk_page_count);
    return walk;
}

/// Prints the plan SQLite gives the next-page query on `database`. The
/// page's other reads are key lookups.
fn read_plan_print(database: *sqlite.Database) !void {
    std.debug.assert(!database.in_transaction());
    var plan: store.testing.Plan = undefined;
    try plan.init(database, store.Statements.sql.get(.column_after));
    defer plan.deinit();
    while (try plan.next_detail()) |detail| std.debug.print("  plan: {s}\n", .{detail});
    std.debug.assert(plan.row_count >= 1);
}

/// The paths of a copy and the file it is made from.
const CopyPaths = struct { source_path: [:0]const u8, target_path: [:0]const u8 };

/// Makes `paths.target_path`, a packed copy of the file at
/// `paths.source_path` with `page_bytes_copy` pages, in WAL mode as the store
/// reads it. `VACUUM INTO` writes its copy at the connection's page size and
/// refuses a target that is there, so a copy left over is refused first
/// (`CopyExists`).
fn read_copy_make(io: std.Io, paths: CopyPaths, page_bytes_copy: u32) !void {
    std.debug.assert(!std.mem.eql(u8, paths.source_path, paths.target_path));
    std.debug.assert(page_bytes_copy >= store.settings.page_bytes_min);
    if (std.Io.Dir.cwd().statFile(io, paths.target_path, .{ .follow_symlinks = true })) |_| {
        return error.CopyExists;
    } else |stat_error| switch (stat_error) {
        error.FileNotFound => {},
        else => return stat_error,
    }
    {
        var source = try sqlite.Database.open(paths.source_path, .read_only);
        defer source.close();
        var pragma_buffer: [32]u8 = undefined;
        const pragma_format = "PRAGMA page_size = {d}";
        const pragma = try std.fmt.bufPrintSentinel(&pragma_buffer, pragma_format, .{
            page_bytes_copy,
        }, 0);
        try source.exec(pragma);
        var vacuum = try source.prepare("VACUUM INTO ?1");
        defer vacuum.finalize();
        try vacuum.bind_all(&.{.{ .text = paths.target_path }});
        const result = try vacuum.step();
        std.debug.assert(result == .done);
    }
    var target = try sqlite.Database.open(paths.target_path, .read_write_create);
    defer target.close();
    const wal = try store.settings.journal_mode_is(&target, "PRAGMA journal_mode = WAL", "wal");
    if (!wal) return error.JournalMode;
}

/// Opens the file at `path`, which must be there (a read-only open makes
/// none), as one of the store's
/// readers, with the store's reader settings, whatever its page size.
fn read_reader_open(path: [:0]const u8, reader: *store.Connection) !void {
    std.debug.assert(path.len >= 1);
    var database = try sqlite.Database.open(path, .read_only);
    errdefer database.close();
    try store.Store.open_reader(reader, &database);
    std.debug.assert(!reader.database.in_transaction());
}

/// Walks the file at `path`, which must have `page_bytes_expected` pages,
/// twice through the store's reader, timing each walk into `times`, and
/// prints both. The first walk reads cold pages into the reader's cache;
/// the second finds many there, which the bench, reading each page once,
/// does not.
fn read_file_probe(
    io: std.Io,
    path: [:0]const u8,
    page_bytes_expected: u32,
    buffers: WalkBuffers,
    times: *Histogram,
) !void {
    std.debug.assert(path.len >= 1);
    std.debug.assert(page_bytes_expected >= store.settings.page_bytes_min);
    var reader: store.Connection = undefined;
    try read_reader_open(path, &reader);
    defer reader.deinit();
    const page_bytes_opened = try store.migrations.page_bytes_read(&reader.database);
    if (page_bytes_opened != page_bytes_expected) return error.PageSize;
    std.debug.print("{s}, {d}-byte pages:\n", .{ path, page_bytes_opened });
    try read_plan_print(&reader.database);
    for ([_][]const u8{ "first", "second" }) |walk_name| {
        times.* = .{};
        const walk = try read_walk(&reader, io, buffers, times);
        std.debug.print("  {s} walk: p50 {d} us, p99 {d} us, max {d} us at page {d}, " ++
            "over {d} us: {d}\n", .{
            walk_name,
            times.percentile(50).?,
            times.percentile(99).?,
            times.duration_max().?,
            walk.slowest_index,
            targets.read_microseconds_max,
            walk.missed_count,
        });
    }
    std.debug.assert(times.total_count == walk_page_count);
}

/// F: makes both copies of the one-level board in `probe-read.db`, which
/// reads every page of it, so all three files start alike in the system's
/// file cache; then walks each.
fn probe_read(
    allocator: std.mem.Allocator,
    io: std.Io,
    directory: []const u8,
    times: *Histogram,
) !void {
    std.debug.assert(directory.len >= 1);
    var path_buffers: [read_files.len][std.Io.Dir.max_path_bytes]u8 = undefined;
    var paths: [read_files.len][:0]const u8 = undefined;
    for (read_files, 0..) |file, index| {
        paths[index] = try files.path_join(&path_buffers[index], .{
            .directory = directory,
            .name = file.name,
        });
    }
    // SQLite's read-only open refuses a missing clone too, but only as
    // `CantOpen`: a missing clone is the operator's likeliest slip.
    _ = try std.Io.Dir.cwd().statFile(io, paths[0], .{ .follow_symlinks = true });
    for (read_files[1..], paths[1..]) |file, path| {
        const copy_paths: CopyPaths = .{ .source_path = paths[0], .target_path = path };
        try read_copy_make(io, copy_paths, file.page_bytes_expected);
    }
    const level = try allocator.create(store.levels.Level);
    defer allocator.destroy(level);
    const page = try allocator.create(store.levels.ColumnPage);
    defer allocator.destroy(page);

    std.debug.print("F, next-page reads of the one-level board, {d} a walk:\n", .{
        walk_page_count,
    });
    const buffers: WalkBuffers = .{ .level = level, .page = page };
    for (read_files, paths) |file, path| {
        try read_file_probe(io, path, file.page_bytes_expected, buffers, times);
    }
    std.debug.assert(times.total_count == walk_page_count);
}

test "write probe F (by hand: KANBAN_PROBE_READ_DIR)" {
    const directory_pointer = std.c.getenv("KANBAN_PROBE_READ_DIR") orelse {
        return error.SkipZigTest;
    };
    const directory = std.mem.span(directory_pointer);
    try std.testing.expect(directory.len >= 1);
    const allocator = std.testing.allocator;
    const times = try allocator.create(Histogram);
    defer allocator.destroy(times);
    probe_read(allocator, std.testing.io, directory, times) catch |probe_error| {
        // The one place the refusal is said, with what to do.
        if (probe_error == error.CopyExists) {
            std.debug.print("delete {s} and {s} first\n", .{
                read_files[1].name,
                read_files[2].name,
            });
        }
        return probe_error;
    };
}

/// The sub-tickets of the tests' small one-level board: three and a half
/// pages after the level read's first 50, so a walk wraps.
const test_sub_ticket_count: u32 = 350;

// On a small one-level board, F makes both copies at their page sizes, in
// WAL mode, and walks all three files; a second run over the copies is
// refused.
test "probe F on a small one-level board" {
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, read_files[0].name);
    try seed.write_one_level(path, test_sub_ticket_count);
    // The temporary directory, as the probe takes it: the clone's folder.
    const directory_text = std.fs.path.dirname(path).?;
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const times = try allocator.create(Histogram);
    defer allocator.destroy(times);

    try probe_read(allocator, io, directory_text, times);
    try std.testing.expectError(error.CopyExists, probe_read(allocator, io, directory_text, times));
    var copy_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_path = sqlite.testing.temporary_path(&copy_buffer, &directory, read_files[2].name);
    var copy = try sqlite.Database.open(copy_path, .read_only);
    defer copy.close();
    const page_bytes_copy = try store.migrations.page_bytes_read(&copy);
    try std.testing.expectEqual(read_files[2].page_bytes_expected, page_bytes_copy);
    var mode = try copy.prepare("PRAGMA journal_mode");
    defer mode.finalize();
    try std.testing.expectEqual(.row, try mode.step());
    try std.testing.expectEqualStrings("wal", mode.column_text(0));
}

// Worked by hand: the level read gives the first 50 of 350 sub-tickets,
// then pages of 100 hold 51 to 150, 151 to 250 and 251 to 350, the last
// with no next page. So the walk goes back to the start every third page:
// 333 times in 1,000 pages.
test "a walk goes back to the column's start after its last page" {
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "one.db");
    try seed.write_one_level(path, test_sub_ticket_count);
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var reader: store.Connection = undefined;
    try read_reader_open(path, &reader);
    defer reader.deinit();
    const level = try allocator.create(store.levels.Level);
    defer allocator.destroy(level);
    const page = try allocator.create(store.levels.ColumnPage);
    defer allocator.destroy(page);
    const times = try allocator.create(Histogram);
    defer allocator.destroy(times);

    times.* = .{};
    const walk = try read_walk(&reader, io, .{ .level = level, .page = page }, times);
    // The worked count holds for this walk's length.
    comptime std.debug.assert(walk_page_count == 1_000);
    try std.testing.expectEqual(333, walk.wrap_count);
}
