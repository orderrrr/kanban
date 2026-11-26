//! The times of one operation: a count for each 10 µs up to 1 s, one count
//! for all the times past it, and the exact longest. Its size is fixed (400
//! KB) however long the bench runs, and each percentile up to 1 s is at most
//! 9 µs over the real one, never under it. A time goes in the bucket whose
//! top is at or just above it, so a time on a multiple of 10 µs, as every
//! target is, is exact. `u32` counts hold the longest run: 64 clients sending
//! 44 requests a second for an hour is about 10 million. At 400 KB, a
//! histogram is never a stack local: it is made in place, once.

const std = @import("std");

/// Each bucket's count of times.
counts: [bucket_count]u32 = @splat(0),
/// Times past `buckets_microseconds_max`.
over_count: u32 = 0,
/// The longest time counted, and 0 before any: read it with `duration_max`,
/// which gives null then, as 0 is also a real time.
duration_microseconds_max: u32 = 0,
/// Every time counted: the buckets' counts and `over_count` together.
total_count: u32 = 0,

/// The times each bucket counts: 10 µs, 0.2% of the 5 ms target. Bucket `i`
/// holds the times over `10 × (i - 1)` and up to `10 × i`; bucket 0 holds 0.
pub const bucket_width_microseconds: u32 = 10;
/// One bucket for 0, and one for each 10 µs up to 1 s.
pub const bucket_count: u32 = 100_001;
/// The longest time in a bucket, the last one's top: 1 s, five times the
/// longest operation target (an SSE delivery, 200 ms; asserted in `targets`),
/// so every time that can meet a target is in a bucket.
pub const buckets_microseconds_max: u32 = bucket_width_microseconds * (bucket_count - 1);

const Histogram = @This();

comptime {
    std.debug.assert(bucket_count <= @divFloor(std.math.maxInt(u32), bucket_width_microseconds));
}

/// Counts one time of `duration_microseconds`.
pub fn record(histogram: *Histogram, duration_microseconds: u32) void {
    std.debug.assert(histogram.total_count < std.math.maxInt(u32));
    if (duration_microseconds <= buckets_microseconds_max) {
        // Rounded up, so the bucket's top is at or just above the time.
        const index = std.math.divCeil(
            u32,
            duration_microseconds,
            bucket_width_microseconds,
        ) catch {
            unreachable; // The divisor is not 0.
        };
        std.debug.assert(index < bucket_count);
        histogram.counts[index] += 1;
    } else {
        histogram.over_count += 1;
    }
    histogram.total_count += 1;
    histogram.duration_microseconds_max = @max(
        histogram.duration_microseconds_max,
        duration_microseconds,
    );
    std.debug.assert(histogram.duration_microseconds_max >= duration_microseconds);
    std.debug.assert(histogram.over_count <= histogram.total_count);
}

/// The microseconds from `started_at` until now, on the awake clock: the
/// unit and type a histogram counts, so every time the bench takes is taken
/// the same way. It takes no histogram, but lives here as the histogram
/// defines the bench's unit of time, `u32` microseconds. It saturates at the
/// largest `u32` (over an hour), far past any target or wait of the bench.
pub fn microseconds_since(io: std.Io, started_at: std.Io.Timestamp) u32 {
    const now = std.Io.Clock.awake.now(io);
    // A start on another clock, or in the future, would give a wrong time.
    std.debug.assert(started_at.nanoseconds <= now.nanoseconds);
    const duration_microseconds = started_at.durationTo(now).toMicroseconds();
    std.debug.assert(duration_microseconds >= 0);
    return @intCast(@min(duration_microseconds, std.math.maxInt(u32)));
}

/// The longest time counted, or null when no time was counted, as
/// `percentile` gives.
pub fn duration_max(histogram: *const Histogram) ?u32 {
    if (histogram.total_count == 0) {
        std.debug.assert(histogram.duration_microseconds_max == 0);
        return null;
    }
    // A time past the buckets is the longest whenever there is one.
    if (histogram.over_count >= 1) {
        std.debug.assert(histogram.duration_microseconds_max > buckets_microseconds_max);
    }
    return histogram.duration_microseconds_max;
}

/// The time at the `percent` percentile, by nearest rank: the smallest time
/// that at least `percent` of the times are at or below, given as the top of
/// its bucket (or the longest time, if that is less). A rank past the last
/// bucket gives the longest time, as an upper bound. Null when no time was
/// counted, which the report shows as such.
pub fn percentile(histogram: *const Histogram, percent: u8) ?u32 {
    std.debug.assert(percent >= 1);
    std.debug.assert(percent <= 100);
    if (histogram.total_count == 0) return null;
    // The rank is the count's `percent` share, rounded up: at least 1.
    const rank = std.math.divCeil(u64, @as(u64, histogram.total_count) * percent, 100) catch {
        unreachable; // The divisor is not 0.
    };
    std.debug.assert(rank >= 1);
    std.debug.assert(rank <= histogram.total_count);
    var count_at_or_below: u64 = 0;
    for (histogram.counts, 0..) |bucket, index| {
        count_at_or_below += bucket;
        if (count_at_or_below >= rank) {
            const bucket_top: u32 = @intCast(index * bucket_width_microseconds);
            return @min(bucket_top, histogram.duration_microseconds_max);
        }
    }
    // The rank is past every bucket, so it is among the times past them.
    std.debug.assert(count_at_or_below + histogram.over_count == histogram.total_count);
    std.debug.assert(histogram.over_count >= 1);
    std.debug.assert(histogram.duration_microseconds_max > buckets_microseconds_max);
    return histogram.duration_microseconds_max;
}

// Times of 1 to 100 ms in steps of 1 ms: the 50th percentile is the 50th time
// and the 99th the 99th, by nearest rank, each exact, as each is the top of
// its bucket; the longest is 100 ms.
test "percentiles are the times at their nearest rank" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    for (1..101) |milliseconds| histogram.record(@intCast(milliseconds * 1000));
    try std.testing.expectEqual(100, histogram.total_count);
    try std.testing.expectEqual(50_000, histogram.percentile(50));
    try std.testing.expectEqual(99_000, histogram.percentile(99));
    try std.testing.expectEqual(100_000, histogram.percentile(100));
    try std.testing.expectEqual(100_000, histogram.duration_max());
}

// The SSE target is 200 ms: 99 deliveries at 150 ms and one stray at 300 ms
// give a 99th percentile of 150 ms, not the stray.
test "a time past 100 ms is still exact to its bucket" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    for (0..99) |_| histogram.record(150_000);
    histogram.record(300_000);
    try std.testing.expectEqual(150_000, histogram.percentile(99));
    try std.testing.expectEqual(300_000, histogram.percentile(100));
}

// The last bucket's top and the first time past it, on either side of the
// edge: the 100th percentile is past every bucket, so it is the longest.
test "the edge between the last bucket and the times past it" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    histogram.record(buckets_microseconds_max);
    histogram.record(buckets_microseconds_max + 1);
    try std.testing.expectEqual(1, histogram.counts[bucket_count - 1]);
    try std.testing.expectEqual(1, histogram.over_count);
    try std.testing.expectEqual(buckets_microseconds_max, histogram.percentile(50));
    try std.testing.expectEqual(buckets_microseconds_max + 1, histogram.percentile(100));
}

// A time between two bucket tops goes in the upper bucket: 5,001 µs gives
// 5,010, over the real time and never under it; 0 has a bucket of its own.
test "a time between bucket tops is counted at the top above it" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    histogram.record(0);
    histogram.record(5_001);
    histogram.record(6_000);
    try std.testing.expectEqual(1, histogram.counts[0]);
    try std.testing.expectEqual(1, histogram.counts[501]);
    try std.testing.expectEqual(0, histogram.percentile(1));
    try std.testing.expectEqual(5_010, histogram.percentile(50));
}

// A percentile whose rank lands past the last bucket gives the longest time.
test "a rank past the last bucket gives the longest time" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    histogram.record(10);
    histogram.record(2_500_000);
    histogram.record(4_000_000);
    try std.testing.expectEqual(10, histogram.percentile(1));
    try std.testing.expectEqual(4_000_000, histogram.percentile(50));
    try std.testing.expectEqual(1, histogram.counts[1]);
    try std.testing.expectEqual(2, histogram.over_count);
}

test "an empty histogram has no percentile" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    try std.testing.expectEqual(null, histogram.percentile(99));
    try std.testing.expectEqual(null, histogram.duration_max());
}

// A histogram of only 0 µs times has a longest time of 0, not none.
test "a longest time of 0 is a time" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    histogram.record(0);
    try std.testing.expectEqual(0, histogram.duration_max());
}
