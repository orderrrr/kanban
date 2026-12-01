//! The targets of design section 4, and the verdict on each measurement.

const std = @import("std");
const Histogram = @import("Histogram.zig");

/// Each operation the bench times, and its target.
pub const Operation = enum {
    // The load mix's reads, on the full-size file.
    level_read,
    column_page,
    comment_page,
    // Its changes.
    move_first,
    move_near,
    move_last,
    rename,
    schedule,
    description,
    comment_add,
    comment_remove,
    ticket_create,
    ticket_remove,
    // On the one-level file.
    one_level_read,
    one_level_page,
    one_level_move_first,
    one_level_move_near,
    one_level_move_last,
    one_level_move_middle,
    one_level_rekey,
    // Live updates, during the load mix.
    sse_delivery,
    re_read,
    // On the full-size file, after the load mix: searches that find their
    // text exactly, and those that match by the fuzzy rule or not at all.
    search_found,
    search_fuzzy,

    /// Its 99th percentile target, or null for one that is only recorded: the
    /// move to the middle of a column and the re-key grow with the column
    /// (design section 3), the re-read informs the choice of how live
    /// updates work after this (design section 10), and search has no target
    /// (M22a: its times at full size are recorded).
    pub fn target_microseconds(operation: Operation) ?u32 {
        return switch (operation) {
            .level_read,
            .column_page,
            .comment_page,
            .one_level_read,
            .one_level_page,
            => read_microseconds_max,
            .move_first,
            .move_near,
            .move_last,
            .rename,
            .schedule,
            .description,
            .comment_add,
            .comment_remove,
            .ticket_create,
            .ticket_remove,
            .one_level_move_first,
            .one_level_move_near,
            .one_level_move_last,
            => change_microseconds_max,
            .sse_delivery => delivery_microseconds_max,
            .one_level_move_middle, .one_level_rekey, .re_read => null,
            .search_found, .search_fuzzy => null,
        };
    }

    /// The verdict on its times in `histogram`: a target with no time counted
    /// was not measured, which is a miss.
    pub fn verdict(operation: Operation, histogram: *const Histogram) Verdict {
        const target = operation.target_microseconds() orelse return .recorded;
        const duration_microseconds_p99 = histogram.percentile(99) orelse return .missed;
        std.debug.assert(histogram.total_count >= 1);
        std.debug.assert(duration_microseconds_p99 <= histogram.duration_max().?);
        return verdict_measured(.{ .measured = duration_microseconds_p99, .target = target });
    }
};

/// What a measurement came to.
pub const Verdict = enum {
    /// It is at or under its target.
    met,
    /// It is over its target, or it has a target and nothing was measured.
    missed,
    /// It has no target, so it is only recorded.
    recorded,
};

/// A read, at the 99th percentile: 10 ms.
pub const read_microseconds_max: u32 = 10_000;
/// A change: 5 ms.
pub const change_microseconds_max: u32 = 5_000;
/// A change reaching an open stream: 200 ms.
pub const delivery_microseconds_max: u32 = 200_000;
/// Start-up on a full-size file: 1 s.
pub const start_up_microseconds_max: u64 = 1_000_000;
/// The server process's memory at full size: 256 MiB.
pub const memory_bytes_max: u64 = 256 * 1024 * 1024;

comptime {
    // Every time that can meet an operation's target is in a histogram's
    // buckets with room to spare, and each target is a bucket's top, so a
    // 99th percentile at its target is exact.
    for (std.enums.values(Operation)) |operation| {
        if (operation.target_microseconds()) |target| {
            std.debug.assert(5 * target <= Histogram.buckets_microseconds_max);
            std.debug.assert(target % Histogram.bucket_width_microseconds == 0);
        }
    }
}

/// One measured value and its target, in the same unit: a 99th percentile, the
/// start-up time or the memory. A struct, so that the two cannot be swapped.
pub const Measurement = struct {
    measured: u64,
    target: u64,
};

/// The verdict on one measured value against its target.
pub fn verdict_measured(measurement: Measurement) Verdict {
    std.debug.assert(measurement.target >= 1);
    if (measurement.measured <= measurement.target) return .met;
    std.debug.assert(measurement.measured > measurement.target);
    return .missed;
}

// Each operation has its section 4 target, written out here, not taken from
// the switch.
test "each operation has its section 4 target" {
    const Case = struct { operation: Operation, target: ?u32 };
    const cases = [_]Case{
        .{ .operation = .level_read, .target = 10_000 },
        .{ .operation = .column_page, .target = 10_000 },
        .{ .operation = .comment_page, .target = 10_000 },
        .{ .operation = .move_first, .target = 5_000 },
        .{ .operation = .move_near, .target = 5_000 },
        .{ .operation = .move_last, .target = 5_000 },
        .{ .operation = .rename, .target = 5_000 },
        .{ .operation = .schedule, .target = 5_000 },
        .{ .operation = .description, .target = 5_000 },
        .{ .operation = .comment_add, .target = 5_000 },
        .{ .operation = .comment_remove, .target = 5_000 },
        .{ .operation = .ticket_create, .target = 5_000 },
        .{ .operation = .ticket_remove, .target = 5_000 },
        .{ .operation = .one_level_read, .target = 10_000 },
        .{ .operation = .one_level_page, .target = 10_000 },
        .{ .operation = .one_level_move_first, .target = 5_000 },
        .{ .operation = .one_level_move_near, .target = 5_000 },
        .{ .operation = .one_level_move_last, .target = 5_000 },
        .{ .operation = .one_level_move_middle, .target = null },
        .{ .operation = .one_level_rekey, .target = null },
        .{ .operation = .sse_delivery, .target = 200_000 },
        .{ .operation = .re_read, .target = null },
        .{ .operation = .search_found, .target = null },
        .{ .operation = .search_fuzzy, .target = null },
    };
    try std.testing.expectEqual(std.enums.values(Operation).len, cases.len);
    for (cases) |case| {
        try std.testing.expectEqual(case.target, case.operation.target_microseconds());
    }
}

// For each operation target, 99 times at the target and one stray over it are
// met; 99 times one bucket (10 µs) over it, and the stray, are missed.
test "each operation target is met at it and missed one bucket over" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    const operations = [_]Operation{ .level_read, .rename, .sse_delivery };
    for (operations) |operation| {
        const target = operation.target_microseconds().?;
        histogram.* = .{};
        for (0..99) |_| histogram.record(target);
        histogram.record(target * 2);
        try std.testing.expectEqual(.met, operation.verdict(histogram));
        histogram.* = .{};
        for (0..99) |_| histogram.record(target + 10);
        histogram.record(target * 2);
        try std.testing.expectEqual(.missed, operation.verdict(histogram));
    }
}

// An operation with a target and no time counted was not measured, which is a
// miss; one with no target is recorded, with or without times.
test "a target with no times is missed, and no target is recorded" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    try std.testing.expectEqual(.missed, Operation.level_read.verdict(histogram));
    try std.testing.expectEqual(.recorded, Operation.one_level_rekey.verdict(histogram));
    histogram.record(2_000_000);
    try std.testing.expectEqual(.recorded, Operation.one_level_rekey.verdict(histogram));
}

// The start-up time and the memory are met at their targets and missed one
// unit over.
test "start-up and memory are met at their targets and missed one over" {
    const start_up = start_up_microseconds_max;
    const memory = memory_bytes_max;
    try std.testing.expectEqual(
        .met,
        verdict_measured(.{ .measured = start_up, .target = start_up }),
    );
    try std.testing.expectEqual(
        .missed,
        verdict_measured(.{ .measured = start_up + 1, .target = start_up }),
    );
    try std.testing.expectEqual(.met, verdict_measured(.{ .measured = memory, .target = memory }));
    try std.testing.expectEqual(
        .missed,
        verdict_measured(.{ .measured = memory + 1, .target = memory }),
    );
}
