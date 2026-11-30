//! The load's sends that took over 5 ms, each with its wall-clock start, so a
//! run's stalls can be lined up with the server's log. Only sends that
//! succeeded are kept: a failed one has no time, and the report counts it.
//! It keeps at most `count_max` sends, a fixed size however long the run, and
//! counts the ones past it.

const std = @import("std");
const units = @import("units");
const store = @import("store");
const targets = @import("targets.zig");

/// The sends kept, in the order they finished, not the order they started.
entries: [count_max]Entry = undefined,
/// How many of `entries` hold a send.
count: u32 = 0,
/// Slow sends past `count_max`, counted but not kept.
dropped_count: u32 = 0,

/// A send's time past which it is slow: the change target, 5 ms, as a read
/// that takes this long is also far above its usual 1 to 3 ms.
pub const threshold_microseconds: u32 = targets.change_microseconds_max;
/// The sends kept: the 60 s runs at 10 clients had at most a few hundred
/// over the threshold, and 4,096 entries take 64 KiB.
pub const count_max: u32 = 4_096;

/// One slow send.
pub const Entry = struct {
    /// When its time started counting, on the wall clock, in microseconds
    /// since 1970 (`Clocks.wall_microseconds_of`).
    started_wall_microseconds: u64,
    duration_microseconds: u32,
    operation: targets.Operation,
    client_index: u8,
    /// Its client's previous answer held it up, so its time and start count
    /// from when it was due, moved on by its connect (`Pacing.Moments`), and
    /// include that wait: one stall can then make
    /// several slow sends in a row on one client, so to count stalls, count
    /// only the first of such a run.
    held_up: bool,
};

/// One moment, before the run's start, on both clocks: the awake clock
/// times sends, and the wall clock lines them up with the server's log.
pub const Clocks = struct {
    awake: std.Io.Timestamp,
    /// The same moment on the wall clock, in microseconds since 1970.
    wall_microseconds: u64,

    /// Reads both clocks, one right after the other: the few microseconds
    /// between the two reads shift every wall-clock start by as much, far
    /// under the 5 ms that makes a send slow. A wall clock before 1970 is
    /// refused, as no start then can be written.
    pub fn read(io: std.Io) error{ClockBeforeEpoch}!Clocks {
        const awake = std.Io.Clock.awake.now(io);
        const wall = std.Io.Clock.real.now(io).toMicroseconds();
        if (wall < 0) return error.ClockBeforeEpoch;
        const clocks: Clocks = .{ .awake = awake, .wall_microseconds = @intCast(wall) };
        std.debug.assert(clocks.wall_microseconds == wall);
        return clocks;
    }

    /// The wall-clock moment, in microseconds since 1970, of `moment`, an
    /// awake-clock moment at or after `clocks.awake`.
    pub fn wall_microseconds_of(clocks: *const Clocks, moment: std.Io.Timestamp) u64 {
        const since = clocks.awake.durationTo(moment).toMicroseconds();
        std.debug.assert(since >= 0);
        const wall = clocks.wall_microseconds + @as(u64, @intCast(since));
        std.debug.assert(wall >= clocks.wall_microseconds);
        return wall;
    }
};

const SlowSends = @This();

comptime {
    // The server logs a checkpoint over the same threshold, so the two lists
    // line up.
    const checkpoint_slow_microseconds = store.settings.checkpoint_slow_ms * std.time.us_per_ms;
    std.debug.assert(checkpoint_slow_microseconds == threshold_microseconds);
    // 15 bytes of fields, in order of size, and 1 byte of padding.
    std.debug.assert(@sizeOf(Entry) == 16);
    std.debug.assert(count_max * @sizeOf(Entry) == 64 * 1024);
}

/// Whether a send that took `duration_microseconds` is slow: over the
/// threshold, not at it.
pub fn slow(duration_microseconds: u32) bool {
    return duration_microseconds > threshold_microseconds;
}

/// Keeps `entry`, a slow send, or counts it when `entries` is full.
pub fn add(slow_sends: *SlowSends, entry: Entry) void {
    std.debug.assert(slow(entry.duration_microseconds));
    std.debug.assert(slow_sends.count <= count_max);
    // Sends are dropped only once `entries` is full.
    if (slow_sends.dropped_count >= 1) std.debug.assert(slow_sends.count == count_max);
    // In u64, so the sum cannot overflow inside the asserts.
    const seen_before = @as(u64, slow_sends.count) + slow_sends.dropped_count;
    if (slow_sends.count == count_max) {
        std.debug.assert(slow_sends.dropped_count < std.math.maxInt(u32));
        slow_sends.dropped_count += 1;
    } else {
        slow_sends.entries[slow_sends.count] = entry;
        slow_sends.count += 1;
    }
    std.debug.assert(@as(u64, slow_sends.count) + slow_sends.dropped_count == seen_before + 1);
}

/// Writes two head lines, then one line for each kept send: its wall-clock
/// start in Unix seconds to the microsecond (`units.Decimal`), its
/// operation, client, time and whether it was held up.
pub fn write(slow_sends: *const SlowSends, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    std.debug.assert(slow_sends.count <= count_max);
    if (slow_sends.dropped_count >= 1) std.debug.assert(slow_sends.count == count_max);
    try writer.print("# sends over {d} ms, finish order: start (Unix s), operation, client," ++
        " ms, held\n# a held send starts when it was due, plus its connect\n", .{
        @divExact(threshold_microseconds, std.time.us_per_ms),
    });
    for (slow_sends.entries[0..slow_sends.count]) |*entry| {
        std.debug.assert(slow(entry.duration_microseconds));
        try writer.print("{f} {t} {d} {f} {s}\n", .{
            units.Decimal.unix_seconds(entry.started_wall_microseconds),
            entry.operation,
            entry.client_index,
            units.Decimal.milliseconds(entry.duration_microseconds),
            if (entry.held_up) "held" else "-",
        });
    }
    if (slow_sends.dropped_count >= 1) {
        try writer.print("# {d} more not kept\n", .{slow_sends.dropped_count});
    }
}

fn test_entry(duration_microseconds: u32) Entry {
    return .{
        .started_wall_microseconds = 1_795_605_933_000_250,
        .duration_microseconds = duration_microseconds,
        .operation = .rename,
        .client_index = 3,
        .held_up = false,
    };
}

test "a send over 5 ms is slow, and one at 5 ms is not" {
    try std.testing.expect(!slow(5_000));
    try std.testing.expect(slow(5_001));
}

test "slow sends past the last entry are counted, not kept" {
    const slow_sends = try std.testing.allocator.create(SlowSends);
    defer std.testing.allocator.destroy(slow_sends);
    slow_sends.* = .{};

    for (0..count_max + 2) |_| slow_sends.add(test_entry(6_000));
    try std.testing.expectEqual(count_max, slow_sends.count);
    try std.testing.expectEqual(2, slow_sends.dropped_count);
    var text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer text.deinit();
    try slow_sends.write(&text.writer);
    try std.testing.expect(std.mem.endsWith(u8, text.written(), "6.000 -\n# 2 more not kept\n"));
}

// Worked by hand: 1,795,605,933,000,250 µs is 1,795,605,933 s and 250 µs;
// 12,345 µs is 12.345 ms; 5,001 µs is 5.001 ms.
test "each slow send is a line with its start, operation, client and time" {
    const slow_sends = try std.testing.allocator.create(SlowSends);
    defer std.testing.allocator.destroy(slow_sends);
    slow_sends.* = .{};

    slow_sends.add(test_entry(12_345));
    var second = test_entry(5_001);
    second.operation = .level_read;
    second.client_index = 0;
    second.held_up = true;
    slow_sends.add(second);
    var buffer: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try slow_sends.write(&writer);
    try std.testing.expectEqualStrings(
        \\# sends over 5 ms, finish order: start (Unix s), operation, client, ms, held
        \\# a held send starts when it was due, plus its connect
        \\1795605933.000250 rename 3 12.345 -
        \\1795605933.000250 level_read 0 5.001 held
        \\
    , writer.buffered());
}

// Worked by hand: an anchor at awake 1,000,000 ns and wall 50,000,000 µs;
// a moment 2,500 µs later on the awake clock is 50,002,500 µs on the wall,
// and the anchor itself maps to the anchor's wall time.
test "an awake-clock moment maps to its wall-clock moment" {
    const clocks: Clocks = .{
        .awake = .fromNanoseconds(1_000_000),
        .wall_microseconds = 50_000_000,
    };
    try std.testing.expectEqual(50_000_000, clocks.wall_microseconds_of(clocks.awake));
    const later: std.Io.Timestamp = .fromNanoseconds(1_000_000 + 2_500_000);
    try std.testing.expectEqual(50_002_500, clocks.wall_microseconds_of(later));
}

test "with no slow sends, only the head lines are written" {
    const slow_sends = try std.testing.allocator.create(SlowSends);
    defer std.testing.allocator.destroy(slow_sends);
    slow_sends.* = .{};

    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try slow_sends.write(&writer);
    const text = writer.buffered();
    try std.testing.expect(std.mem.startsWith(u8, text, "# sends over 5 ms"));
    // The two head lines and nothing else.
    try std.testing.expectEqual(2, std.mem.countScalar(u8, text, '\n'));
}
