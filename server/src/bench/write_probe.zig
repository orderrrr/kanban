//! A diagnostic of the write path, run by hand, not by the test step: it
//! skips unless `KANBAN_PROBE_DIR` names a directory holding fresh clones of
//! the kept files: `probe-a.db` and `probe-b.db` of the full board, and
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
//!
//! Each run changes its clones and, as the store closes, folds their logs
//! in: make fresh clones before every run (`cp -c`). The build caches a test
//! run whatever the environment, so force one with a fresh `--cache-dir`,
//! and leave `KANBAN_PROBE_DIR` unset otherwise, or `zig build test` runs
//! the probe beside the other tests.

const std = @import("std");
const store = @import("store");
const Histogram = @import("Histogram.zig");
const Shape = @import("Shape.zig");
const files = @import("files.zig");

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
const spike_microseconds: u32 = 5_000;
/// The moves timed after opening a file with a leftover log.
const move_count_after_log: u32 = 5;
/// The readers the store opens: one, the fewest it takes. Idle readers do
/// not change how long a change takes.
const reader_count: u8 = 1;
/// The fixed time each change is stamped with.
const changed_at: store.time.Time = "2026-11-25T00:00:00.000Z".*;
/// A ticket one level above the deepest with no sub-tickets, where the load
/// mix's creates go (`Mix`): the first after the level's parents.
const create_parent: u32 = (Shape.full.level_count - 2) * Shape.full.level_ticket_count() + 1 +
    Shape.full.level_parent_count();

comptime {
    std.debug.assert(Shape.full.place(create_parent).depth == Shape.full.level_count - 1);
    std.debug.assert(Shape.full.child_count(create_parent) == 0);
}

const Kind = enum { comment_add, ticket_create, move_first, comment_remove, ticket_remove };

/// One probe's times, a histogram for each kind of change. At 2 MB it is
/// made in place, on the heap, and emptied with `times.* = .{}`, which writes
/// the defaults straight into it, with no copy on the stack.
const Times = struct {
    histograms: std.EnumArray(Kind, Histogram) = .initFill(.{}),
    spike_count: u32 = 0,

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

fn microseconds_since(io: std.Io, started_at: std.Io.Timestamp) u32 {
    const now = std.Io.Clock.awake.now(io);
    const duration_microseconds_signed = started_at.durationTo(now).toMicroseconds();
    std.debug.assert(duration_microseconds_signed >= 0);
    return @intCast(@min(duration_microseconds_signed, std.math.maxInt(u32)));
}

/// Runs `round_count` rounds of changes on the full board in `board_store`,
/// timing each, into empty `times`.
fn rounds_run(board_store: *store.Store, io: std.Io, times: *Times) !void {
    std.debug.assert(times.spike_count == 0);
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
        times.record(.comment_add, microseconds_since(io, started_at));
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.create(board_store, &.{
            .parent = create_parent,
            .name = "Probe",
            .dates = null,
        }, &changed_at, &ticket);
        times.record(.ticket_create, microseconds_since(io, started_at));
        std.debug.assert(ticket.parent.? == create_parent);
        const top = random.intRangeAtMost(u32, 1, shape.level_ticket_count());
        const position: store.tickets.Position = .{
            .stage = shape.place(top).stage,
            .index = .{ .at = 0 },
        };
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.move(board_store, top, position, &changed_at, &moved);
        times.record(.move_first, microseconds_since(io, started_at));
        std.debug.assert(moved.number == top);
        started_at = std.Io.Clock.awake.now(io);
        try store.comments.remove(board_store, comment.number);
        times.record(.comment_remove, microseconds_since(io, started_at));
        started_at = std.Io.Clock.awake.now(io);
        try store.tickets.remove(board_store, ticket.number);
        times.record(.ticket_remove, microseconds_since(io, started_at));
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

/// The size of the log beside the file at `path`, 0 when there is none.
fn wal_bytes(io: std.Io, path: []const u8) !u64 {
    std.debug.assert(path.len >= 1);
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const wal_path = try std.fmt.bufPrint(&buffer, "{s}-wal", .{path});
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
    const duration_microseconds = microseconds_since(io, started_at);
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
    std.debug.print("C, {s}: a {d}-byte log left over, auto-checkpoint {s}\n", .{
        name,
        wal_bytes_before,
        switch (autocheckpoint) {
            .sqlite => "on",
            .off => "off",
        },
    });
    try std.testing.expect(wal_bytes_before >= 1);
    var started_at = std.Io.Clock.awake.now(io);
    var board_store: store.Store = undefined;
    try store_open(&board_store, io, path, diagnostics);
    defer board_store.close();
    std.debug.print("  open: {d} us\n", .{microseconds_since(io, started_at)});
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
            microseconds_since(io, started_at),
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
