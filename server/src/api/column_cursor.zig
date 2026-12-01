//! A column cursor as the API writes it: `<number>.<rekey_count>.<key>`, the
//! last card's number, the column's re-key count when the page was read, and
//! the card's key. It uses only `0-9`, `A-Z`, `a-z` and `.`, so it needs no
//! encoding in a URL. Clients treat it as opaque.

const std = @import("std");
const board = @import("board");
const store = @import("store");

const Cursor = store.levels.Cursor;

/// The longest cursor text: the largest number, the largest re-key count and
/// the longest key.
pub const text_bytes_max: u32 = std.fmt.count("{d}.{d}.", .{
    board.limits.generated_number_max,
    std.math.maxInt(u32),
}) + board.limits.rank_bytes_max;

/// `cursor` as text, in `buffer`.
pub fn format(cursor: *const Cursor, buffer: *[text_bytes_max]u8) []const u8 {
    std.debug.assert(cursor.number >= 1);
    std.debug.assert(cursor.number <= board.limits.generated_number_max);
    std.debug.assert(board.rank.is_key(cursor.rank()));
    const text = std.fmt.bufPrint(buffer, "{d}.{d}.{s}", .{
        cursor.number,
        cursor.rekey_count,
        cursor.rank(),
    }) catch unreachable; // `text_bytes_max` holds the largest of each part.
    std.debug.assert(text.len <= text_bytes_max);
    return text;
}

/// The cursor in `text`. A missing part, a number out of range or with a
/// leading zero, or a key that `board.rank.is_key` refuses is `Malformed`:
/// the server never gives such a cursor.
pub fn parse(text: []const u8) error{Malformed}!Cursor {
    var parts = std.mem.splitScalar(u8, text, '.');
    const number_text = parts.next() orelse unreachable; // A split gives one part at least.
    const rekey_text = parts.next() orelse return error.Malformed;
    const key = parts.next() orelse return error.Malformed;
    if (parts.next() != null) return error.Malformed;

    const number = try parse_count(number_text);
    if (number == 0) return error.Malformed;
    if (number > board.limits.generated_number_max) return error.Malformed;
    const rekey_count = try parse_count(rekey_text);
    if (!board.rank.is_key(key)) return error.Malformed;

    var cursor: Cursor = .{
        .number = number,
        .rekey_count = rekey_count,
        .rank_buffer = undefined,
        .rank_bytes = @intCast(key.len),
    };
    @memcpy(cursor.rank_buffer[0..key.len], key);
    std.debug.assert(std.mem.eql(u8, cursor.rank(), key));
    std.debug.assert(cursor.number >= 1);
    std.debug.assert(cursor.number <= board.limits.generated_number_max);
    std.debug.assert(board.rank.is_key(cursor.rank()));
    std.debug.assert(text.len <= text_bytes_max);
    return cursor;
}

/// The count in `text`: decimal digits only, with no leading zero (but `0`
/// itself), that fit a `u32`.
pub fn parse_count(text: []const u8) error{Malformed}!u32 {
    // Checked first, as the leading zero check reads the first digit.
    if (text.len == 0) return error.Malformed;
    if (text[0] == '0') {
        if (text.len > 1) return error.Malformed;
    }
    // Only digits, as `parseInt` alone would also take a sign or `_`.
    for (text) |digit| if (!std.ascii.isDigit(digit)) return error.Malformed;
    const count = std.fmt.parseInt(u32, text, 10) catch return error.Malformed;
    std.debug.assert(text.len <= std.fmt.count("{d}", .{std.math.maxInt(u32)}));
    if (count == 0) std.debug.assert(text.len == 1);
    return count;
}

fn test_cursor(number: u32, rekey_count: u32, key: []const u8) Cursor {
    var cursor: Cursor = .{
        .number = number,
        .rekey_count = rekey_count,
        .rank_buffer = undefined,
        .rank_bytes = @intCast(key.len),
    };
    @memcpy(cursor.rank_buffer[0..key.len], key);
    return cursor;
}

// A cursor written and read back is the same cursor, at the smallest and the
// largest of each part.
test "a cursor round-trips through its text" {
    const longest_key: [board.limits.rank_bytes_max]u8 = @splat('V');
    const cases = [_]Cursor{
        test_cursor(1, 0, "1"),
        test_cursor(12, 3, "V0V"),
        test_cursor(board.limits.generated_number_max, std.math.maxInt(u32), &longest_key),
    };
    for (&cases) |*cursor| {
        var buffer: [text_bytes_max]u8 = undefined;
        const text = format(cursor, &buffer);
        const parsed = try parse(text);
        try std.testing.expectEqual(cursor.number, parsed.number);
        try std.testing.expectEqual(cursor.rekey_count, parsed.rekey_count);
        try std.testing.expectEqualStrings(cursor.rank(), parsed.rank());
    }
}

test "a cursor is written as its number, re-key count and key" {
    var buffer: [text_bytes_max]u8 = undefined;
    try std.testing.expectEqualStrings("12.3.V0V", format(&test_cursor(12, 3, "V0V"), &buffer));
}

// Each part wrong in turn: missing, empty, out of range, a leading zero, a
// sign, or a key `is_key` refuses (a trailing `0`, a character outside the
// digits, too long).
test "a cursor the server could not have given is malformed" {
    const too_long_key: [board.limits.rank_bytes_max + 1]u8 = @splat('V');
    const cases = [_][]const u8{
        "",
        "12",
        "12.3",
        "12.3.",
        ".3.V",
        "12..V",
        "12.3.V.",
        "12.3.V.V",
        "0.3.V",
        "012.3.V",
        "100000000.3.V",
        "+12.3.V",
        "12.03.V",
        "12.4294967296.V",
        "12.-1.V",
        "12.3.V0",
        "12.3.V-V",
        "12.3." ++ too_long_key,
    };
    for (cases) |text| {
        std.testing.expectError(error.Malformed, parse(text)) catch |failure| {
            std.debug.print("case: {s}\n", .{text});
            return failure;
        };
    }
}
