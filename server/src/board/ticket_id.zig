//! A ticket's ID as the API writes it: "TL-" and its number.

const std = @import("std");
const limits = @import("limits.zig");

/// What comes before the number.
const prefix = "TL-";
/// The digits of the largest number, 99,999,999.
const digits_max: u8 = 8;
/// The longest ID, "TL-99999999".
pub const id_bytes_max: u8 = prefix.len + digits_max;

comptime {
    // Every allowed number fits `digits_max` digits, so `format` fits its buffer...
    std.debug.assert(limits.generated_number_max < std.math.pow(u64, 10, digits_max));
    // ...and `digits_max` is no larger than the largest number needs.
    std.debug.assert(limits.generated_number_max >= std.math.pow(u64, 10, digits_max - 1));
    // Any `digits_max` digits fit a `u32`, so `parse` cannot overflow.
    std.debug.assert(std.math.pow(u64, 10, digits_max) - 1 <= std.math.maxInt(u32));
}

/// The number in the ID `text`: "TL-" and 1 to 99,999,999, with no leading
/// zero and nothing else. Users never type an ID, so a malformed one means the
/// page or an agent is wrong; the API still refuses it plainly as `InvalidId`.
pub fn parse(text: []const u8) error{InvalidId}!u32 {
    if (!std.mem.startsWith(u8, text, prefix)) return error.InvalidId;
    const digits = text[prefix.len..];
    if (digits.len == 0) return error.InvalidId;
    if (digits.len > digits_max) return error.InvalidId;
    if (digits[0] == '0') return error.InvalidId;
    for (digits) |digit| {
        if (!std.ascii.isDigit(digit)) return error.InvalidId;
    }
    // Digits only (checked above), at most `digits_max` of them, and those fit a
    // `u32` (checked at comptime), so `parseInt` cannot fail here.
    const number = std.fmt.parseInt(u32, digits, 10) catch unreachable;
    std.debug.assert(number >= 1);
    if (number > limits.generated_number_max) return error.InvalidId;
    std.debug.assert(number <= limits.generated_number_max);
    return number;
}

/// The ID of ticket `number`, written into `buffer`.
pub fn format(number: u32, buffer: *[id_bytes_max]u8) []const u8 {
    std.debug.assert(number >= 1);
    std.debug.assert(number <= limits.generated_number_max);
    // The comptime check above shows that every allowed number fits.
    const text = std.fmt.bufPrint(buffer, prefix ++ "{d}", .{number}) catch unreachable;
    std.debug.assert(std.mem.startsWith(u8, text, prefix));
    std.debug.assert(text.len > prefix.len);
    return text;
}

// The cases of `web/src/lib/types.test.ts`, plus the edges of the number's
// range and other near misses.
test "an ID reads back as its number, from 1 to the largest" {
    try std.testing.expectEqual(1, try parse("TL-1"));
    try std.testing.expectEqual(109, try parse("TL-109"));
    try std.testing.expectEqual(120, try parse("TL-120"));
    try std.testing.expectEqual(1234, try parse("TL-1234"));
    try std.testing.expectEqual(99_999_999, try parse("TL-99999999"));
}

test "a malformed ID is refused as InvalidId" {
    const malformed = [_][]const u8{
        "TL-0",  "TL-01", "TL-123456789", "TL-100000000", "tl-1",
        "TL-",   "TL-1 ", " TL-1",        "DEV-1",        "DEV-1234",
        "TL-1a", "TL--1", "TL-+1",        "",             "TL",
    };
    for (malformed) |text| {
        try std.testing.expectError(error.InvalidId, parse(text));
    }
}

test "a number is written as its ID and reads back as itself" {
    var buffer: [id_bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings("TL-1", format(1, &buffer));
    try std.testing.expectEqualStrings("TL-120", format(120, &buffer));
    try std.testing.expectEqualStrings("TL-99999999", format(99_999_999, &buffer));
    for ([_]u32{ 1, 120, 99_999_999 }) |number| {
        try std.testing.expectEqual(number, try parse(format(number, &buffer)));
    }
}
