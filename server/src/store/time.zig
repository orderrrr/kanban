//! A time as the store keeps it: UTC, as `Date.toISOString` writes it.

const std = @import("std");

/// A UTC time as `Date.toISOString` writes it: `2026-11-23T10:00:00.000Z`.
/// The caller gives the time of each change, so tests can fix it.
pub const Time = [time_shape.len]u8;

/// The shape of a time: `d` for a digit, else that very character.
const time_shape = "dddd-dd-ddTdd:dd:dd.dddZ";

/// Whether `text` has a time's shape. The store asserts it of every time it
/// writes and checks it of every time it reads, so the two cannot differ.
pub fn is_time(text: []const u8) bool {
    if (text.len != time_shape.len) return false;
    for (text, time_shape) |character, shape| {
        const kept = if (shape == 'd') std.ascii.isDigit(character) else character == shape;
        if (!kept) return false;
    }
    return true;
}

/// The latest time `Time` can hold, 9999-12-31T23:59:59.999Z, in nanoseconds
/// since 1970.
const nanoseconds_max: i96 = 253_402_300_799_999 * std.time.ns_per_ms;

/// The time now: the system's real clock, in UTC. A clock set before 1970
/// or after 9999, which a `Time` cannot hold, gives the nearest time it can.
pub fn clock_real(io: std.Io) Time {
    const nanoseconds = std.Io.Timestamp.now(io, .real).nanoseconds;
    const held = std.math.clamp(nanoseconds, 0, nanoseconds_max);
    std.debug.assert(held >= 0);
    return time_from_nanoseconds(held);
}

/// The time `nanoseconds` after 1970 in UTC, as `Date.toISOString` writes it:
/// to the millisecond, cut, not rounded.
pub fn time_from_nanoseconds(nanoseconds: i96) Time {
    std.debug.assert(nanoseconds >= 0);
    std.debug.assert(nanoseconds <= nanoseconds_max);
    const seconds: u64 = @intCast(@divFloor(nanoseconds, std.time.ns_per_s));
    const second_nanoseconds = @mod(nanoseconds, std.time.ns_per_s);
    const milliseconds: u16 = @intCast(@divFloor(second_nanoseconds, std.time.ns_per_ms));
    const epoch_seconds: std.time.epoch.EpochSeconds = .{ .secs = seconds };
    const year_day = epoch_seconds.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_seconds = epoch_seconds.getDaySeconds();
    var text: Time = undefined;
    _ = std.fmt.bufPrint(&text, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
        year_day.year,
        month_day.month.numeric(),
        month_day.day_index + 1,
        day_seconds.getHoursIntoDay(),
        day_seconds.getMinutesIntoHour(),
        day_seconds.getSecondsIntoMinute(),
        milliseconds,
    }) catch unreachable; // Up to 9999, each part has its width, which is `Time`'s.
    std.debug.assert(is_time(&text));
    return text;
}

test "a time is written as Date.toISOString writes it" {
    const Case = struct { nanoseconds: i96, text: []const u8 };
    const cases = [_]Case{
        .{ .nanoseconds = 0, .text = "1970-01-01T00:00:00.000Z" },
        .{ .nanoseconds = 1_795_428_000 * std.time.ns_per_s, .text = "2026-11-23T10:00:00.000Z" },
        .{
            .nanoseconds = 1_835_481_599 * std.time.ns_per_s + 999_999_999,
            .text = "2028-02-29T23:59:59.999Z",
        },
        .{ .nanoseconds = nanoseconds_max, .text = "9999-12-31T23:59:59.999Z" },
    };
    for (cases) |case| {
        const text = time_from_nanoseconds(case.nanoseconds);
        try std.testing.expectEqualStrings(case.text, &text);
    }
}

test "only a time in the shape Date.toISOString writes is a time" {
    try std.testing.expect(is_time("2026-11-23T10:00:00.000Z"));
    const wrong = [_][]const u8{
        "",                         "2026-11-23",               "2026-11-23 10:00:00.000Z",
        "2026-11-2xT10:00:00.000Z", "2026-11-23T10:00:00.000+", "2026-11-23T10:00:00.0000Z",
    };
    for (wrong) |text| try std.testing.expect(!is_time(text));
}
