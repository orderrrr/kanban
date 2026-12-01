//! Lower case for search: each code point as its Unicode 16.0 simple lower
//! case, so "É" matches "é" and "İ" matches "i" (search rule 2). The search
//! index holds folded text and a query is folded the same way.

const std = @import("std");
const limits = @import("limits.zig");
const table = @import("lower_case_table.zig");

/// The longest text `fold` takes: the longest the board holds, a description.
pub const text_bytes_max: u32 = limits.description_bytes_max;

/// The steps `lower`'s search takes at most: each step leaves at most half the
/// range, rounded down, so after `log2_int(len)` steps it holds at most one
/// pair; the next step finds that pair or empties the range, and the step after
/// sees it empty.
const lower_step_count_max: u32 = std.math.log2_int(u32, table.pairs.len) + 2;

comptime {
    @setEvalBranchQuota(100_000);
    std.debug.assert(table.pairs.len >= 1);
    // In code point order, so `lower` can search it by halves.
    for (table.pairs[0 .. table.pairs.len - 1], table.pairs[1..]) |before, after| {
        std.debug.assert(before[0] < after[0]);
    }
    // A lower case is at most half as long again as its code point in UTF-8,
    // so `bytes_max` holds any folded text.
    for (table.pairs) |pair| {
        // Every code point in Unicode's table is a scalar value, so each has a
        // UTF-8 length.
        const upper_bytes = std.unicode.utf8CodepointSequenceLength(pair[0]) catch unreachable;
        const lower_bytes = std.unicode.utf8CodepointSequenceLength(pair[1]) catch unreachable;
        std.debug.assert(2 * @as(u32, lower_bytes) <= 3 * @as(u32, upper_bytes));
    }
    // Every text the board holds, and every query, fits.
    std.debug.assert(text_bytes_max >= limits.name_bytes_max);
    std.debug.assert(text_bytes_max >= limits.comment_bytes_max);
    std.debug.assert(text_bytes_max >= limits.search_query_chars_max * 4);
}

/// The bytes `fold` may need for a text of `text_bytes` bytes.
pub fn bytes_max(text_bytes: u32) u32 {
    std.debug.assert(text_bytes <= text_bytes_max);
    // Rounded down: each code point grows by at most half its bytes, rounded
    // down (checked above), so the text grows by at most half its bytes,
    // rounded down.
    const bytes = text_bytes + @divFloor(text_bytes, 2);
    std.debug.assert(bytes >= text_bytes);
    return bytes;
}

/// The simple lower case of `code_point`, or the code point itself when it has
/// none.
pub fn lower(code_point: u21) u21 {
    var low: u32 = 0;
    var high: u32 = table.pairs.len;
    for (0..lower_step_count_max) |_| {
        std.debug.assert(low <= high);
        std.debug.assert(high <= table.pairs.len);
        if (low == high) return code_point;
        const middle = low + @divFloor(high - low, 2);
        const pair = table.pairs[middle];
        if (pair[0] == code_point) return pair[1];
        if (pair[0] < code_point) low = middle + 1 else high = middle;
    } else unreachable; // By then the range is empty or its pair is found.
}

/// `text`, of at most `text_bytes_max` bytes, with each code point in lower case,
/// written into `buffer`, which holds at least `bytes_max(text.len)` bytes. A
/// byte that is not part of a whole UTF-8 code point is kept as it is.
pub fn fold(text: []const u8, buffer: []u8) []const u8 {
    std.debug.assert(text.len <= text_bytes_max);
    std.debug.assert(buffer.len >= bytes_max(@intCast(text.len)));
    var read: u32 = 0;
    var written: u32 = 0;
    while (read < text.len) {
        if (code_point_at(text[read..])) |found| {
            const lowered = lower(found.code_point);
            // `utf8Decode` gives scalar values only, and the table maps scalar
            // values to scalar values, so `lowered` encodes; `bytes_max` makes
            // room for it.
            written += std.unicode.utf8Encode(lowered, buffer[written..]) catch unreachable;
            read += found.bytes;
        } else {
            buffer[written] = text[read];
            written += 1;
            read += 1;
        }
    }
    std.debug.assert(written <= bytes_max(@intCast(text.len)));
    return buffer[0..written];
}

/// The whole UTF-8 code point at the start of `text`, and its bytes, or null
/// when `text` does not start with one.
fn code_point_at(text: []const u8) ?struct { code_point: u21, bytes: u3 } {
    std.debug.assert(text.len >= 1);
    const bytes = std.unicode.utf8ByteSequenceLength(text[0]) catch return null;
    if (bytes > text.len) return null;
    const code_point = std.unicode.utf8Decode(text[0..bytes]) catch return null;
    return .{ .code_point = code_point, .bytes = bytes };
}

test "each code point folds to its simple lower case" {
    const Case = struct { text: []const u8, folded: []const u8 };
    const cases = [_]Case{
        .{ .text = "Login PAGE 42", .folded = "login page 42" },
        .{ .text = "Éclair ÉTÉ", .folded = "éclair été" },
        // Its full lower case is two code points; its simple one is "i".
        .{ .text = "İstanbul", .folded = "istanbul" },
        // Georgian Mtavruli, new in Unicode 11, which SQLite's own table lacks.
        .{ .text = "ᲐᲑᲒ", .folded = "აბგ" },
        .{ .text = "ΣΟΦΙΑ", .folded = "σοφια" },
        // Already lower case, or with no case at all.
        .{ .text = "ß 🙂 漢字", .folded = "ß 🙂 漢字" },
        .{ .text = "", .folded = "" },
    };
    for (cases) |case| {
        var buffer: [64]u8 = undefined;
        try std.testing.expectEqualStrings(case.folded, fold(case.text, &buffer));
    }
}

// U+023A (2 bytes) folds to U+2C65 (3 bytes): the longest growth, so a text
// of only such code points needs `bytes_max` exactly.
test "a text that grows when folded fits bytes_max" {
    const text = "ȺȺȺȺ";
    var buffer: [bytes_max(text.len)]u8 = undefined;
    const folded = fold(text, &buffer);
    try std.testing.expectEqualStrings("ⱥⱥⱥⱥ", folded);
    try std.testing.expectEqual(bytes_max(text.len), folded.len);
}

test "bytes that are not whole UTF-8 code points are kept" {
    const text = "A\xffB\xc3";
    var buffer: [bytes_max(text.len)]u8 = undefined;
    try std.testing.expectEqualStrings("a\xffb\xc3", fold(text, &buffer));
}

test "a code point with no lower case is itself" {
    try std.testing.expectEqual('a', lower('A'));
    try std.testing.expectEqual('a', lower('a'));
    try std.testing.expectEqual(0x10FFFF, lower(0x10FFFF));
    try std.testing.expectEqual(0, lower(0));
}
