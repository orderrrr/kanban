//! When one client sends each request, and whether it is a read or a change:
//! fixed times, the same in every run. A slow answer moves no later send's
//! due time. A send held up by its own previous answer counts from when it
//! was due (open loop); one the operating system woke late counts from when
//! it was sent (`Moments.timed_from`).

const std = @import("std");
const Arguments = @import("Arguments.zig");

/// This client's place among the clients, 0 first.
client_index: u8,
/// How many clients share the run; each one's phase is its share of one gap.
client_count: u8,

/// Each client's rates (design section 4: the default 10 clients send 400
/// reads and 40 changes a second, and 50 send 2,000 and 200).
const reads_per_second: u32 = 40;
const changes_per_second: u32 = 4;
/// Every send, read or change, is due at a fixed slot.
const sends_per_second: u32 = reads_per_second + changes_per_second;
/// One send in this many is a change.
const slots_per_change: u32 = @divExact(sends_per_second, changes_per_second);
/// The time between one client's sends, rounded down.
const gap_nanoseconds: u64 = @divFloor(std.time.ns_per_s, sends_per_second);
/// The sends one client makes in the longest run.
const slot_count_max: u32 = slot_count(Arguments.duration_seconds_max);

comptime {
    std.debug.assert(changes_per_second >= 1);
    std.debug.assert(reads_per_second > changes_per_second);
    std.debug.assert(@as(u32, Arguments.client_count_default) * reads_per_second == 400);
    std.debug.assert(@as(u32, Arguments.client_count_default) * changes_per_second == 40);
}

/// What one send is.
pub const Kind = enum { read, change };

const Pacing = @This();

/// The sends one client makes in a run of `duration_seconds`.
pub fn slot_count(duration_seconds: u16) u32 {
    std.debug.assert(duration_seconds >= 1);
    std.debug.assert(duration_seconds <= Arguments.duration_seconds_max);
    const count = @as(u32, duration_seconds) * sends_per_second;
    std.debug.assert(count >= sends_per_second);
    return count;
}

/// The changes one client sends in a run of `duration_seconds`.
pub fn run_change_count(duration_seconds: u16) u32 {
    const count = @divExact(slot_count(duration_seconds), slots_per_change);
    std.debug.assert(count == @as(u32, duration_seconds) * changes_per_second);
    return count;
}

/// Whether send `slot_index` is a read or a change. Each client's changes are
/// one slot later than the client before it, so the clients' changes are
/// spread over the second and do not come in bursts.
pub fn kind(pacing: *const Pacing, slot_index: u32) Kind {
    pacing.assert_valid();
    std.debug.assert(slot_index < slot_count_max);
    const place = (slot_index + pacing.client_index) % slots_per_change;
    std.debug.assert(place < slots_per_change);
    if (place == slots_per_change - 1) return .change;
    return .read;
}

/// When send `slot_index` is due, from the run's start: its slot's time, plus
/// this client's phase, a share of one gap, so the clients' sends are spread.
pub fn offset_nanoseconds(pacing: *const Pacing, slot_index: u32) u64 {
    pacing.assert_valid();
    std.debug.assert(slot_index < slot_count_max);
    const slot_offset_nanoseconds = @divFloor(
        @as(u64, slot_index) * std.time.ns_per_s,
        sends_per_second,
    );
    const phase_nanoseconds = @divFloor(
        @as(u64, pacing.client_index) * std.time.ns_per_s,
        @as(u64, sends_per_second) * pacing.client_count,
    );
    // The phase is under one gap, and the first client has none.
    std.debug.assert(phase_nanoseconds * sends_per_second < std.time.ns_per_s);
    if (pacing.client_index == 0) std.debug.assert(phase_nanoseconds == 0);
    const due_nanoseconds = slot_offset_nanoseconds + phase_nanoseconds;
    std.debug.assert(due_nanoseconds >= slot_offset_nanoseconds);
    return due_nanoseconds;
}

/// How long to wait before send `slot_index`, `elapsed_nanoseconds` after the
/// run's start: until it is due, or not at all when it is already due. A late
/// send keeps its due time; which moment its time counts from is
/// `Moments.timed_from`'s.
pub fn wait_nanoseconds(pacing: *const Pacing, slot_index: u32, elapsed_nanoseconds: u64) u64 {
    const due_nanoseconds = pacing.offset_nanoseconds(slot_index);
    if (elapsed_nanoseconds < due_nanoseconds) {
        const wait = due_nanoseconds - elapsed_nanoseconds;
        std.debug.assert(wait <= due_nanoseconds);
        std.debug.assert(elapsed_nanoseconds + wait == due_nanoseconds);
        return wait;
    }
    return 0;
}

/// The moments one send's time can count from, named, as four timestamps
/// in a row could be swapped.
pub const Moments = struct {
    /// When the send was due.
    due_at: std.Io.Timestamp,
    /// When the client was free to send: its previous send ended, less that
    /// send's connect.
    free_at: std.Io.Timestamp,
    /// When it began to connect, which is untimed: the operating system
    /// holds up a connect now and then at the load's rate of new
    /// connections, and that is not the server's time.
    connect_at: std.Io.Timestamp,
    /// When it really sent, once connected.
    sent_at: std.Io.Timestamp,

    /// Whether the client's own previous answer held the send up: it was
    /// free only after the send was due.
    pub fn held_up(moments: *const Moments) bool {
        moments.assert_ordered();
        return moments.free_at.nanoseconds > moments.due_at.nanoseconds;
    }

    /// The moment a send's time counts from, with its connect left out. When
    /// its own previous answer held it up, from when it was due, moved on by
    /// the connect's time: a slow answer delays the next send, and that delay
    /// counts (open loop), with the bench's own work on that answer. When the
    /// client was free by then, from when it really sent: a late wake from
    /// its sleep is the operating system's, not the server's, and so is a
    /// slow connect.
    pub fn timed_from(moments: *const Moments) std.Io.Timestamp {
        moments.assert_ordered();
        if (moments.held_up()) {
            std.debug.assert(moments.due_at.nanoseconds < moments.connect_at.nanoseconds);
            const timed_from_held = moments.due_at.addDuration(moments.connect_duration());
            std.debug.assert(timed_from_held.nanoseconds <= moments.sent_at.nanoseconds);
            return timed_from_held;
        }
        return moments.sent_at;
    }

    /// How long the connect took, which no time counts.
    pub fn connect_duration(moments: *const Moments) std.Io.Duration {
        moments.assert_ordered();
        return moments.connect_at.durationTo(moments.sent_at);
    }

    fn assert_ordered(moments: *const Moments) void {
        std.debug.assert(moments.free_at.nanoseconds <= moments.connect_at.nanoseconds);
        std.debug.assert(moments.connect_at.nanoseconds <= moments.sent_at.nanoseconds);
    }
};

fn assert_valid(pacing: *const Pacing) void {
    std.debug.assert(pacing.client_count >= 1);
    std.debug.assert(pacing.client_count <= Arguments.client_count_max);
    std.debug.assert(pacing.client_index < pacing.client_count);
}

// One client alone: its sends are 1/44 s apart, the 45th at 1 s exactly;
// slots 10, 21, 32 and 43 are changes, 4 of the first 44, and the rest reads.
// A 60 s run is 2,640 sends: 2,400 reads and 240 changes.
test "one client's times and kinds, worked by hand" {
    const pacing: Pacing = .{ .client_index = 0, .client_count = 1 };
    try std.testing.expectEqual(0, pacing.offset_nanoseconds(0));
    try std.testing.expectEqual(22_727_272, pacing.offset_nanoseconds(1));
    try std.testing.expectEqual(1_000_000_000, pacing.offset_nanoseconds(44));
    var change_count: u32 = 0;
    for (0..44) |slot_index| {
        if (pacing.kind(@intCast(slot_index)) == .change) change_count += 1;
    }
    try std.testing.expectEqual(4, change_count);
    try std.testing.expectEqual(.change, pacing.kind(10));
    try std.testing.expectEqual(.read, pacing.kind(11));
    try std.testing.expectEqual(2_640, slot_count(60));
    try std.testing.expectEqual(240, run_change_count(60));
}

// The second of two clients sends half a gap after the first, 1/88 s, and
// its changes are one slot earlier: 9, 20, 31 and 42.
test "each client starts at its own phase" {
    const pacing: Pacing = .{ .client_index = 1, .client_count = 2 };
    try std.testing.expectEqual(11_363_636, pacing.offset_nanoseconds(0));
    try std.testing.expectEqual(11_363_636 + 22_727_272, pacing.offset_nanoseconds(1));
    try std.testing.expectEqual(.change, pacing.kind(9));
    try std.testing.expectEqual(.read, pacing.kind(10));
}

/// The sends `client_count` clients make in 1 s, in all and in each slot, as
/// a test expects them.
const TestRates = struct {
    read_count: u32,
    change_count: u32,
    slot_change_count_min: u32,
    slot_change_count_max: u32,
};

fn test_expect_rates(client_count: u8, expected: TestRates) !void {
    std.debug.assert(client_count >= 1);
    std.debug.assert(client_count <= Arguments.client_count_max);
    std.debug.assert(expected.slot_change_count_min <= expected.slot_change_count_max);
    var read_count: u32 = 0;
    var change_count: u32 = 0;
    var slot_change_counts: [sends_per_second]u32 = @splat(0);
    for (0..client_count) |client_index| {
        const pacing: Pacing = .{
            .client_index = @intCast(client_index),
            .client_count = client_count,
        };
        for (0..slot_count(1)) |slot_index| {
            switch (pacing.kind(@intCast(slot_index))) {
                .read => read_count += 1,
                .change => {
                    change_count += 1;
                    slot_change_counts[slot_index] += 1;
                },
            }
        }
    }
    try std.testing.expectEqual(expected.read_count, read_count);
    try std.testing.expectEqual(expected.change_count, change_count);
    for (slot_change_counts) |count| {
        try std.testing.expect(count >= expected.slot_change_count_min);
        try std.testing.expect(count <= expected.slot_change_count_max);
    }
}

// The default clients for 1 s send the load mix: 400 reads and 40 changes,
// at most one change in a slot (10 clients over 11 places), so no burst.
test "the default clients send the load mix's rates, spread over the second" {
    try test_expect_rates(Arguments.client_count_default, .{
        .read_count = 400,
        .change_count = 40,
        .slot_change_count_min = 0,
        .slot_change_count_max = 1,
    });
}

// 50 clients, more than the change places, for 1 s send 2,000 reads and 200
// changes, 4 or 5 changes in each slot (50 clients over 11 places).
test "fifty clients send 2,000 reads and 200 changes, spread over the second" {
    try test_expect_rates(50, .{
        .read_count = 2_000,
        .change_count = 200,
        .slot_change_count_min = 4,
        .slot_change_count_max = 5,
    });
}

// For every client count up to the largest, the phase starts at 0, rises
// with each client and stays under one gap, so the clients' sends interleave.
test "every client count spreads its clients within one gap" {
    for (1..Arguments.client_count_max + 1) |client_count| {
        var phase_nanoseconds_before: ?u64 = null;
        for (0..client_count) |client_index| {
            const pacing: Pacing = .{
                .client_index = @intCast(client_index),
                .client_count = @intCast(client_count),
            };
            const phase_nanoseconds = pacing.offset_nanoseconds(0);
            try std.testing.expect(phase_nanoseconds < gap_nanoseconds);
            if (phase_nanoseconds_before) |before| {
                try std.testing.expect(phase_nanoseconds > before);
            } else {
                try std.testing.expectEqual(0, phase_nanoseconds);
            }
            phase_nanoseconds_before = phase_nanoseconds;
        }
    }
}

// The last send of the longest run (3,600 s, 158,400 sends) is due at
// 158,399 / 44 s, rounded down to the nanosecond.
test "the last send of the longest run" {
    const pacing: Pacing = .{ .client_index = 0, .client_count = 1 };
    try std.testing.expectEqual(158_400, slot_count_max);
    try std.testing.expectEqual(3_599_977_272_727, pacing.offset_nanoseconds(slot_count_max - 1));
}

// A send that is due or overdue waits for nothing; one ahead of time waits
// until it is due. At 200 ms, slot 5 (due at 113.6 ms) is overdue, and slot 9
// keeps its due time of 204.5 ms: a late answer moves no later send.
test "a send waits only until it is due" {
    const pacing: Pacing = .{ .client_index = 0, .client_count = 1 };
    try std.testing.expectEqual(22_727_272, pacing.wait_nanoseconds(1, 0));
    try std.testing.expectEqual(0, pacing.wait_nanoseconds(1, 22_727_272));
    try std.testing.expectEqual(0, pacing.wait_nanoseconds(1, 30_000_000));
    try std.testing.expectEqual(45_454_545 - 30_000_000, pacing.wait_nanoseconds(2, 30_000_000));
    try std.testing.expectEqual(0, pacing.wait_nanoseconds(5, 200_000_000));
    try std.testing.expectEqual(204_545_454 - 200_000_000, pacing.wait_nanoseconds(9, 200_000_000));
}

/// A moment `nanoseconds` after a start one second past the clock's 0, for
/// the tests: away from 0, so no moment is negative.
fn test_at_nanoseconds(nanoseconds: u64) std.Io.Timestamp {
    return .fromNanoseconds(@as(i96, nanoseconds) + std.time.ns_per_s);
}

fn test_at(milliseconds: u32) std.Io.Timestamp {
    return test_at_nanoseconds(@as(u64, milliseconds) * std.time.ns_per_ms);
}

// A send due at 100 ms. Held up by its own previous answer until 120 ms, it
// is timed from 100 ms, whether sent at 120 ms or a little later, at 125 ms:
// those 20 or 25 ms count. Free 1 ns after it was due, it is held up too.
// Free at 90 ms, but woken late and sent at 106 ms, it is timed from 106 ms:
// the 6 ms are the sleep's. Free at exactly 100 ms is not held up. Woken a
// tick early, at 99 ms, it is timed from when it was sent. These connect at
// once.
test "a send is timed from its due moment only when its own answer held it up" {
    const due_at = test_at(100);
    const free_late = test_at_nanoseconds(100 * std.time.ns_per_ms + 1);
    const Case = struct { moments: Moments, timed_from: std.Io.Timestamp };
    const cases = [_]Case{
        .{
            .moments = .{
                .due_at = due_at,
                .free_at = test_at(120),
                .connect_at = test_at(120),
                .sent_at = test_at(120),
            },
            .timed_from = due_at,
        },
        .{
            .moments = .{
                .due_at = due_at,
                .free_at = test_at(120),
                .connect_at = test_at(125),
                .sent_at = test_at(125),
            },
            .timed_from = due_at,
        },
        .{
            .moments = .{
                .due_at = due_at,
                .free_at = free_late,
                .connect_at = test_at(101),
                .sent_at = test_at(101),
            },
            .timed_from = due_at,
        },
        .{
            .moments = .{
                .due_at = due_at,
                .free_at = test_at(90),
                .connect_at = test_at(106),
                .sent_at = test_at(106),
            },
            .timed_from = test_at(106),
        },
        .{
            .moments = .{
                .due_at = due_at,
                .free_at = due_at,
                .connect_at = test_at(103),
                .sent_at = test_at(103),
            },
            .timed_from = test_at(103),
        },
        .{
            .moments = .{
                .due_at = due_at,
                .free_at = test_at(90),
                .connect_at = test_at(99),
                .sent_at = test_at(99),
            },
            .timed_from = test_at(99),
        },
    };
    for (cases) |case| {
        try std.testing.expectEqual(case.timed_from, case.moments.timed_from());
    }
}

// A connect of 13 ms is left out of a send's time: free at 90 ms, due at
// 100 ms, connecting then and sent at 113 ms, it is timed from 113 ms; held
// up until 120 ms, connecting then and sent at 133 ms, it is timed from
// 113 ms (due, 100, plus the 13 ms connect).
test "a send's connect is left out of its time" {
    const due_at = test_at(100);
    const Case = struct { moments: Moments, timed_from: std.Io.Timestamp };
    const cases = [_]Case{
        .{
            .moments = .{
                .due_at = due_at,
                .free_at = test_at(90),
                .connect_at = test_at(100),
                .sent_at = test_at(113),
            },
            .timed_from = test_at(113),
        },
        .{
            .moments = .{
                .due_at = due_at,
                .free_at = test_at(120),
                .connect_at = test_at(120),
                .sent_at = test_at(133),
            },
            .timed_from = test_at(113),
        },
    };
    for (cases) |case| {
        try std.testing.expectEqual(case.timed_from, case.moments.timed_from());
        const connect_duration = case.moments.connect_duration();
        try std.testing.expectEqual(13 * std.time.ns_per_ms, connect_duration.nanoseconds);
    }
}
