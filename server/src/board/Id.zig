//! An ID as the API writes it: a prefix and a number from 1 to the largest
//! generated number, with no leading zero. Tickets, comments and decisions
//! share the number rule and differ only in the prefix.

const std = @import("std");
const limits = @import("limits.zig");

/// The digits of the largest number, 99,999,999.
const digits_max: u8 = 8;

comptime {
    // Every allowed number fits `digits_max` digits, so `format` fits its buffer...
    std.debug.assert(limits.generated_number_max < std.math.pow(u64, 10, digits_max));
    // ...and `digits_max` is no larger than the largest number needs.
    std.debug.assert(limits.generated_number_max >= std.math.pow(u64, 10, digits_max - 1));
    // Any `digits_max` digits fit a `u32`, so `parse` cannot overflow.
    std.debug.assert(std.math.pow(u64, 10, digits_max) - 1 <= std.math.maxInt(u32));
}

/// The IDs written `prefix` and a number.
pub fn Id(comptime prefix: []const u8) type {
    comptime std.debug.assert(prefix.len >= 1);
    return struct {
        /// The text before the number, such as "TL-".
        pub const id_prefix = prefix;
        /// The longest ID: the prefix and 8 digits.
        pub const id_bytes_max: u8 = prefix.len + digits_max;

        /// The number in the ID `text`: the prefix and 1 to 99,999,999, with no
        /// leading zero and nothing else. Users never type an ID, so a
        /// malformed one means the page or an agent is wrong; the API still
        /// refuses it plainly as `InvalidId`.
        pub fn parse(text: []const u8) error{InvalidId}!u32 {
            if (!std.mem.startsWith(u8, text, prefix)) return error.InvalidId;
            const digits = text[prefix.len..];
            if (digits.len == 0) return error.InvalidId;
            if (digits.len > digits_max) return error.InvalidId;
            if (digits[0] == '0') return error.InvalidId;
            for (digits) |digit| {
                if (!std.ascii.isDigit(digit)) return error.InvalidId;
            }
            // Digits only (checked above), at most `digits_max` of them, and those
            // fit a `u32` (checked at comptime), so `parseInt` cannot fail here.
            const number = std.fmt.parseInt(u32, digits, 10) catch unreachable;
            std.debug.assert(number >= 1);
            if (number > limits.generated_number_max) return error.InvalidId;
            std.debug.assert(number <= limits.generated_number_max);
            return number;
        }

        /// The ID of `number`, written into `buffer`.
        pub fn format(number: u32, buffer: *[id_bytes_max]u8) []const u8 {
            std.debug.assert(number >= 1);
            std.debug.assert(number <= limits.generated_number_max);
            // The comptime check above shows that every allowed number fits.
            const text = std.fmt.bufPrint(buffer, prefix ++ "{d}", .{number}) catch unreachable;
            std.debug.assert(std.mem.startsWith(u8, text, prefix));
            std.debug.assert(text.len > prefix.len);
            return text;
        }
    };
}

/// The three IDs the board writes, for the tests.
const ticket = Id("TL-");
const comment = Id("C-");
const decision = Id("D-");

// The cases of `web/src/lib/types.test.ts`, plus the edges of the number's
// range and other near misses.
test "an ID reads back as its number, from 1 to the largest" {
    try std.testing.expectEqual(1, try ticket.parse("TL-1"));
    try std.testing.expectEqual(109, try ticket.parse("TL-109"));
    try std.testing.expectEqual(120, try ticket.parse("TL-120"));
    try std.testing.expectEqual(1234, try ticket.parse("TL-1234"));
    try std.testing.expectEqual(99_999_999, try ticket.parse("TL-99999999"));
}

test "a malformed ID is refused as InvalidId" {
    const malformed = [_][]const u8{
        "TL-0",  "TL-01", "TL-123456789", "TL-100000000", "tl-1",
        "TL-",   "TL-1 ", " TL-1",        "DEV-1",        "DEV-1234",
        "TL-1a", "TL--1", "TL-+1",        "",             "TL",
    };
    for (malformed) |text| {
        try std.testing.expectError(error.InvalidId, ticket.parse(text));
    }
}

test "a number is written as its ID and reads back as itself" {
    var buffer: [ticket.id_bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings("TL-1", ticket.format(1, &buffer));
    try std.testing.expectEqualStrings("TL-120", ticket.format(120, &buffer));
    try std.testing.expectEqualStrings("TL-99999999", ticket.format(99_999_999, &buffer));
    for ([_]u32{ 1, 120, 99_999_999 }) |number| {
        try std.testing.expectEqual(number, try ticket.parse(ticket.format(number, &buffer)));
    }
}

// The page's rule is `^C-[1-9][0-9]{0,7}$` (`web/src/lib/types.ts`), the same
// number rule as a ticket's ID; the cases are its edges and near misses.
test "a comment ID reads back as its number, from 1 to the largest" {
    try std.testing.expectEqual(1, try comment.parse("C-1"));
    try std.testing.expectEqual(12, try comment.parse("C-12"));
    try std.testing.expectEqual(99_999_999, try comment.parse("C-99999999"));
}

test "a malformed comment ID is refused as InvalidId" {
    const malformed = [_][]const u8{
        "C-0",  "C-01", "C-123456789", "C-100000000", "c-4",
        "C-",   "C-1 ", " C-1",        "TL-1",        "C-1a",
        "C--1", "C-+1", "",            "C",
    };
    for (malformed) |text| {
        try std.testing.expectError(error.InvalidId, comment.parse(text));
    }
}

test "a number is written as its comment ID and reads back as itself" {
    var buffer: [comment.id_bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings("C-1", comment.format(1, &buffer));
    try std.testing.expectEqualStrings("C-99999999", comment.format(99_999_999, &buffer));
    for ([_]u32{ 1, 12, 99_999_999 }) |number| {
        try std.testing.expectEqual(number, try comment.parse(comment.format(number, &buffer)));
    }
}

// A decision's ID follows the same number rule with its own prefix, so the
// cases are the comment ID's edges and near misses with "D-", plus the other
// two prefixes.
test "a decision ID reads back as its number, from 1 to the largest" {
    try std.testing.expectEqual(1, try decision.parse("D-1"));
    try std.testing.expectEqual(3, try decision.parse("D-3"));
    try std.testing.expectEqual(99_999_999, try decision.parse("D-99999999"));
}

test "a malformed decision ID is refused as InvalidId" {
    const malformed = [_][]const u8{
        "D-0",  "D-01", "D-123456789", "D-100000000", "d-4",
        "D-",   "D-1 ", " D-1",        "C-1",         "TL-1",
        "D-1a", "D--1", "D-+1",        "",            "D",
    };
    for (malformed) |text| {
        try std.testing.expectError(error.InvalidId, decision.parse(text));
    }
}

test "a number is written as its decision ID and reads back as itself" {
    var buffer: [decision.id_bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings("D-1", decision.format(1, &buffer));
    try std.testing.expectEqualStrings("D-99999999", decision.format(99_999_999, &buffer));
    for ([_]u32{ 1, 3, 99_999_999 }) |number| {
        try std.testing.expectEqual(number, try decision.parse(decision.format(number, &buffer)));
    }
}
