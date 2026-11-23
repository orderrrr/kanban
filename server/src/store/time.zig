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

test "only a time in the shape Date.toISOString writes is a time" {
    try std.testing.expect(is_time("2026-11-23T10:00:00.000Z"));
    const wrong = [_][]const u8{
        "",                         "2026-11-23",               "2026-11-23 10:00:00.000Z",
        "2026-11-2xT10:00:00.000Z", "2026-11-23T10:00:00.000+", "2026-11-23T10:00:00.0000Z",
    };
    for (wrong) |text| try std.testing.expect(!is_time(text));
}
