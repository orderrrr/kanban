//! A whole number printed in a larger unit with a fixed count of decimal
//! places, rounded down: 1,234 µs in milliseconds to 3 places is "1.234".
//! The bench's report and slow sends and the server's log of slow checkpoints
//! print through it, so their numbers read alike and line up; it sits in
//! `board`, the std-only module every other module imports.

const std = @import("std");

value: u64,
/// How many of `value` make one of the printed unit: 1,000 for
/// microseconds printed as milliseconds.
unit: u64,
/// The decimal places printed, at most `places_max`; 0 prints no point.
places: u8,

/// The most places: microseconds printed as seconds.
pub const places_max: u8 = 6;
/// The longest text: a `u64`'s 20 digits, the point and `places_max` places.
pub const bytes_max: u32 = 20 + 1 + places_max;

const Decimal = @This();

comptime {
    const longest = std.fmt.count("{d}.{d:0>6}", .{ std.math.maxInt(u64), 999_999 });
    std.debug.assert(longest == bytes_max);
    std.debug.assert(std.math.pow(u64, 10, places_max) - 1 == 999_999);
}

/// `microseconds` since 1970 in Unix seconds to the microsecond: how the
/// bench's slow sends and the server's slow checkpoints print their starts,
/// so the two line up.
pub fn unix_seconds(microseconds: u64) Decimal {
    const decimal: Decimal = .{ .value = microseconds, .unit = std.time.us_per_s, .places = 6 };
    // To the microsecond: one place for each power of ten in the unit.
    std.debug.assert(std.math.pow(u64, 10, decimal.places) == decimal.unit);
    return decimal;
}

/// `microseconds` in milliseconds to the microsecond: how the bench's slow
/// sends and the server's slow checkpoints print how long they took.
pub fn milliseconds(microseconds: u64) Decimal {
    const decimal: Decimal = .{ .value = microseconds, .unit = std.time.us_per_ms, .places = 3 };
    // To the microsecond: one place for each power of ten in the unit.
    std.debug.assert(std.math.pow(u64, 10, decimal.places) == decimal.unit);
    return decimal;
}

/// Prints `decimal` with `{f}`.
pub fn format(decimal: *const Decimal, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    std.debug.assert(decimal.unit >= 1);
    std.debug.assert(decimal.places <= places_max);
    const whole = @divFloor(decimal.value, decimal.unit);
    if (decimal.places == 0) return writer.print("{d}", .{whole});
    const scale = std.math.pow(u64, 10, decimal.places);
    // The rest scaled to the places, in u128 so a large unit cannot overflow.
    const rest: u128 = decimal.value % decimal.unit;
    const part: u64 = @intCast(@divFloor(rest * scale, decimal.unit));
    std.debug.assert(part < scale);
    try writer.print("{d}.", .{whole});
    // The part with its leading zeros: `places` digits in all.
    try writer.printInt(part, 10, .lower, .{
        .precision = null,
        .width = decimal.places,
        .alignment = .right,
        .fill = '0',
    });
}

/// `decimal` printed into `buffer`.
pub fn print(decimal: *const Decimal, buffer: *[bytes_max]u8) []const u8 {
    // `bytes_max` holds a u64's 20 digits, the point and `places_max` places
    // (checked at comptime above), so the text always fits.
    const text = std.fmt.bufPrint(buffer, "{f}", .{decimal}) catch unreachable;
    std.debug.assert(text.len >= 1);
    return text;
}

fn test_expect(expected: []const u8, decimal: *const Decimal) !void {
    var buffer: [bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings(expected, decimal.print(&buffer));
}

// Worked by hand.
test "a value prints in its unit with its places, rounded down" {
    try test_expect("12.345", &.{ .value = 12_345, .unit = 1_000, .places = 3 });
    try test_expect("5.001", &.{ .value = 5_001, .unit = 1_000, .places = 3 });
    try test_expect("0.05", &.{ .value = 59, .unit = 1_000, .places = 2 });
    try test_expect("1795605933.000250", &.{
        .value = 1_795_605_933_000_250,
        .unit = 1_000_000,
        .places = 6,
    });
    try test_expect("3", &.{ .value = 3_999, .unit = 1_000, .places = 0 });
    try test_expect("18446744073709551615.000000", &.{
        .value = std.math.maxInt(u64),
        .unit = 1,
        .places = 6,
    });
}

// Worked by hand: the shared formats of the bench's slow sends and the
// server's slow checkpoints.
test "a start prints in Unix seconds, and a time in milliseconds" {
    try test_expect("1700000000.123456", &Decimal.unix_seconds(1_700_000_000_123_456));
    try test_expect("5.001", &Decimal.milliseconds(5_001));
    try test_expect("0.000", &Decimal.milliseconds(0));
}
