//! The times of one operation: a count for each 10 µs up to 1 s, one count
//! for all the times past it, and the exact longest. Its size is fixed (400
//! KB) however long the bench runs, and each percentile below 1 s is at most
//! 9 µs over the real one, never under it. `u32` counts hold the longest run:
//! 64 clients sending 44 requests a second for an hour is about 10 million.
//! At 400 KB, a histogram is never a stack local: it is made in place, once.

const std = @import("std");

/// Each bucket's count of times.
counts: [bucket_count]u32 = @splat(0),
/// Times of `buckets_microseconds_max` or more.
over_count: u32 = 0,
duration_microseconds_max: u32 = 0,
/// Every time counted: the buckets' counts and `over_count` together.
total_count: u32 = 0,

/// The times each bucket counts: 10 µs, 0.2% of the 5 ms target.
pub const bucket_width_microseconds: u32 = 10;
/// One bucket for each 10 µs from 0 to 999,999 µs.
pub const bucket_count: u32 = 100_000;
/// The first time past the last bucket: 1 s, five times the longest target
/// (an SSE delivery, 200 ms), so every time that can meet a target is in a
/// bucket.
pub const buckets_microseconds_max: u32 = bucket_width_microseconds * bucket_count;

const Histogram = @This();

comptime {
    std.debug.assert(bucket_count <= std.math.maxInt(u32) / bucket_width_microseconds);
    std.debug.assert(buckets_microseconds_max >= 5 * 200_000);
}

/// Counts one time of `duration_microseconds`.
pub fn record(histogram: *Histogram, duration_microseconds: u32) void {
    std.debug.assert(histogram.total_count < std.math.maxInt(u32));
    if (duration_microseconds < buckets_microseconds_max) {
        histogram.counts[duration_microseconds / bucket_width_microseconds] += 1;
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

/// Adds `other`'s times to this one's, as when each client thread kept its
/// own.
pub fn merge(histogram: *Histogram, other: *const Histogram) void {
    std.debug.assert(histogram != other);
    std.debug.assert(histogram.total_count <= std.math.maxInt(u32) - other.total_count);
    for (&histogram.counts, other.counts) |*bucket, other_bucket| bucket.* += other_bucket;
    histogram.over_count += other.over_count;
    histogram.total_count += other.total_count;
    histogram.duration_microseconds_max = @max(
        histogram.duration_microseconds_max,
        other.duration_microseconds_max,
    );
    std.debug.assert(histogram.over_count <= histogram.total_count);
    if (histogram.over_count >= 1) {
        std.debug.assert(histogram.duration_microseconds_max >= buckets_microseconds_max);
    }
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
            const bucket_top: u32 = @intCast((index + 1) * bucket_width_microseconds - 1);
            return @min(bucket_top, histogram.duration_microseconds_max);
        }
    }
    // The rank is past every bucket, so it is among the times past them.
    std.debug.assert(count_at_or_below + histogram.over_count == histogram.total_count);
    std.debug.assert(histogram.over_count >= 1);
    std.debug.assert(histogram.duration_microseconds_max >= buckets_microseconds_max);
    return histogram.duration_microseconds_max;
}

// Times of 1 to 100 ms in steps of 1 ms: the 50th percentile is the 50th time
// and the 99th the 99th, by nearest rank, each the top of its 10 µs bucket;
// the longest is 100 ms.
test "percentiles are the times at their nearest rank" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    for (1..101) |milliseconds| histogram.record(@intCast(milliseconds * 1000));
    try std.testing.expectEqual(100, histogram.total_count);
    try std.testing.expectEqual(50_009, histogram.percentile(50));
    try std.testing.expectEqual(99_009, histogram.percentile(99));
    try std.testing.expectEqual(100_000, histogram.percentile(100));
    try std.testing.expectEqual(100_000, histogram.duration_microseconds_max);
}

// The SSE target is 200 ms: 99 deliveries at 150 ms and one stray at 300 ms
// give a 99th percentile of 150 ms, not the stray.
test "a time past 100 ms is still exact to its bucket" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    for (0..99) |_| histogram.record(150_000);
    histogram.record(300_000);
    try std.testing.expectEqual(150_009, histogram.percentile(99));
    try std.testing.expectEqual(300_000, histogram.percentile(100));
}

// The last bucket's last time and the first time past it, on either side of
// the edge: the 100th percentile is past every bucket, so it is the longest.
test "the edge between the last bucket and the times past it" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    histogram.record(buckets_microseconds_max - 1);
    histogram.record(buckets_microseconds_max);
    try std.testing.expectEqual(1, histogram.counts[bucket_count - 1]);
    try std.testing.expectEqual(1, histogram.over_count);
    try std.testing.expectEqual(buckets_microseconds_max - 1, histogram.percentile(50));
    try std.testing.expectEqual(buckets_microseconds_max, histogram.percentile(100));
}

// A percentile whose rank lands past the last bucket gives the longest time.
test "a rank past the last bucket gives the longest time" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    histogram.record(10);
    histogram.record(2_500_000);
    histogram.record(4_000_000);
    try std.testing.expectEqual(19, histogram.percentile(1));
    try std.testing.expectEqual(4_000_000, histogram.percentile(50));
    try std.testing.expectEqual(1, histogram.counts[1]);
    try std.testing.expectEqual(2, histogram.over_count);
}

test "an empty histogram has no percentile" {
    const histogram = try std.testing.allocator.create(Histogram);
    defer std.testing.allocator.destroy(histogram);
    histogram.* = .{};
    try std.testing.expectEqual(null, histogram.percentile(99));
}

// Two threads' histograms merge to the one a single thread would have kept.
test "merged histograms count every time and keep the longest" {
    const histograms = try std.testing.allocator.alloc(Histogram, 2);
    defer std.testing.allocator.free(histograms);
    histograms[0] = .{};
    histograms[1] = .{};
    histograms[0].record(3);
    histograms[0].record(1_200_000);
    histograms[1].record(3);
    histograms[1].record(27);
    histograms[0].merge(&histograms[1]);
    try std.testing.expectEqual(4, histograms[0].total_count);
    try std.testing.expectEqual(2, histograms[0].counts[0]);
    try std.testing.expectEqual(1, histograms[0].counts[2]);
    try std.testing.expectEqual(1, histograms[0].over_count);
    try std.testing.expectEqual(1_200_000, histograms[0].duration_microseconds_max);
    try std.testing.expectEqual(29, histograms[0].percentile(75));
}
