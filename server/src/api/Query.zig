//! A request's query: the `name=value` pairs after `?`. A request gives at
//! most one name, which its route must take (a column read takes one of two),
//! so any other name is a malformed request.

const std = @import("std");
const board = @import("board");
const column_cursor = @import("column_cursor.zig");
const limits = @import("limits.zig");

/// The text after `?`, or null when the request target has no `?`.
text: ?[]const u8,

const Query = @This();

/// The names a route takes: `after` (a column's cursor), `before` (a
/// comment's ID), `first` (how many of a column's first cards) and `q` (a
/// search's text).
pub const Name = enum { after, before, first, q };

/// The longest value, decoded: as long as the longest target, so every value
/// a target can carry is read. A search's text over 100 characters that fits
/// a target is then refused as too long by the board; a longer target is
/// malformed.
pub const value_bytes_max: u32 = limits.target_bytes_max;

comptime {
    std.debug.assert(column_cursor.text_bytes_max <= value_bytes_max);
    std.debug.assert(board.comment_id.id_bytes_max <= value_bytes_max);
    // The longest search text fits, even when every character is 4 bytes of
    // UTF-8.
    std.debug.assert(board.limits.search_query_chars_max * 4 <= value_bytes_max);
}

/// The value of `name` in the query, decoded into `buffer`, or null when the
/// query does not have it. Any other name, `name` twice, a pair without `=`,
/// an empty pair, a value over `value_bytes_max` or bad percent-encoding is
/// `Malformed`.
pub fn value(
    query: *const Query,
    name: Name,
    buffer: *[value_bytes_max]u8,
) error{Malformed}!?[]const u8 {
    const text = query.text orelse return null;
    if (text.len == 0) return null;
    var found: ?[]const u8 = null;
    var pairs = std.mem.splitScalar(u8, text, '&');
    while (pairs.next()) |pair| {
        const equals_index = std.mem.indexOfScalar(u8, pair, '=') orelse return error.Malformed;
        if (!std.mem.eql(u8, pair[0..equals_index], @tagName(name))) return error.Malformed;
        if (found != null) return error.Malformed;
        found = try value_decode(pair[equals_index + 1 ..], buffer);
    }
    if (found) |decoded| std.debug.assert(decoded.len <= value_bytes_max);
    return found;
}

/// The name of the query's first pair, for a route that takes one of two
/// names; `value` then checks that every pair has it. A missing or empty
/// query, a first pair without `=`, or a name no route takes is `Malformed`.
pub fn name_first(query: *const Query) error{Malformed}!Name {
    const text = query.text orelse return error.Malformed;
    if (text.len == 0) return error.Malformed;
    const pair_end = std.mem.indexOfScalar(u8, text, '&') orelse text.len;
    std.debug.assert(pair_end <= text.len);
    const pair = text[0..pair_end];
    const equals_index = std.mem.indexOfScalar(u8, pair, '=') orelse return error.Malformed;
    std.debug.assert(equals_index < pair.len);
    const name_text = pair[0..equals_index];
    return std.meta.stringToEnum(Name, name_text) orelse error.Malformed;
}

/// The value of `name` in the query, as `value` gives it, and `Malformed`
/// when the query does not have it.
pub fn required(
    query: *const Query,
    name: Name,
    buffer: *[value_bytes_max]u8,
) error{Malformed}![]const u8 {
    const decoded = try query.value(name, buffer) orelse return error.Malformed;
    std.debug.assert(decoded.len <= value_bytes_max);
    return decoded;
}

/// Refuses any pair, for the routes that take no query.
pub fn expect_empty(query: *const Query) error{Malformed}!void {
    const text = query.text orelse return;
    if (text.len != 0) return error.Malformed;
    std.debug.assert(text.len == 0);
}

/// `encoded` with each `%XX` turned into its byte, in `buffer`. A `%` without
/// two hex digits after it, or a result over `value_bytes_max`, is
/// `Malformed`.
fn value_decode(encoded: []const u8, buffer: *[value_bytes_max]u8) error{Malformed}![]const u8 {
    var decoded_bytes: u32 = 0;
    var index: u32 = 0;
    while (index < encoded.len) : (decoded_bytes += 1) {
        if (decoded_bytes == value_bytes_max) return error.Malformed;
        if (encoded[index] == '%') {
            if (encoded.len - index < 3) return error.Malformed;
            const hex = encoded[index + 1 ..][0..2];
            // Only hex digits, as `parseInt` alone would also take a sign. Two
            // hex digits are at most 0xFF, so the result always fits a `u8`.
            for (hex) |digit| if (!std.ascii.isHex(digit)) return error.Malformed;
            buffer[decoded_bytes] = std.fmt.parseInt(u8, hex, 16) catch unreachable;
            index += 3;
        } else {
            buffer[decoded_bytes] = encoded[index];
            index += 1;
        }
    }
    std.debug.assert(decoded_bytes <= encoded.len);
    std.debug.assert(decoded_bytes <= value_bytes_max);
    return buffer[0..decoded_bytes];
}

// Plain and percent-encoded values, an empty value, and the longest.
test "a value is read and decoded" {
    var buffer: [value_bytes_max]u8 = undefined;
    const plain: Query = .{ .text = "before=C-9" };
    try std.testing.expectEqualStrings("C-9", (try plain.value(.before, &buffer)).?);
    const encoded: Query = .{ .text = "before=C%2d9" };
    try std.testing.expectEqualStrings("C-9", (try encoded.value(.before, &buffer)).?);
    const space: Query = .{ .text = "after=a%20b" };
    try std.testing.expectEqualStrings("a b", (try space.value(.after, &buffer)).?);
    const blank: Query = .{ .text = "after=" };
    try std.testing.expectEqualStrings("", (try blank.value(.after, &buffer)).?);
    const longest: [value_bytes_max]u8 = @splat('x');
    const longest_query: Query = .{ .text = "after=" ++ longest };
    try std.testing.expectEqualStrings(&longest, (try longest_query.value(.after, &buffer)).?);
}

// No `?`, or a `?` with nothing after it, has no value.
test "a missing query or name gives null, or Malformed when required" {
    var buffer: [value_bytes_max]u8 = undefined;
    const none: Query = .{ .text = null };
    const blank: Query = .{ .text = "" };
    try std.testing.expectEqual(null, try none.value(.before, &buffer));
    try std.testing.expectEqual(null, try blank.value(.before, &buffer));
    try std.testing.expectError(error.Malformed, none.required(.after, &buffer));
    try std.testing.expectError(error.Malformed, blank.required(.after, &buffer));
    const cursor: Query = .{ .text = "after=1.0.V" };
    try std.testing.expectEqualStrings("1.0.V", try cursor.required(.after, &buffer));
}

// Each cause of `Malformed` in `value`'s doc, in turn, with the value one byte
// over `value_bytes_max`.
test "each malformed query is refused" {
    var buffer: [value_bytes_max]u8 = undefined;
    const too_long: [value_bytes_max + 1]u8 = @splat('x');
    const cases = [_][]const u8{
        // Another name, the name twice, or the name in another case.
        "after=1.0.V",
        "before=C-1&before=C-2",
        "before=C-1&after=1.0.V",
        "Before=C-1",
        // A pair without `=`, or an empty pair.
        "before",
        "before=C-1&",
        "&before=C-1",
        // Bad percent-encoding.
        "before=C%2",
        "before=C%G1",
        "before=C%+1",
        "before=%",
        // Too long.
        "before=" ++ too_long,
    };
    for (cases) |text| {
        const query: Query = .{ .text = text };
        std.testing.expectError(error.Malformed, query.value(.before, &buffer)) catch |failure| {
            std.debug.print("case: {s}\n", .{text});
            return failure;
        };
    }
}

// The first pair's name, for each name a route takes; and `Malformed` for no
// query, a pair without `=`, an unknown name, or one in another case.
test "the first pair's name is read" {
    const none: Query = .{ .text = null };
    try std.testing.expectError(error.Malformed, none.name_first());
    const blank: Query = .{ .text = "" };
    try std.testing.expectError(error.Malformed, blank.name_first());
    for (std.enums.values(Name)) |name| {
        var buffer: [16]u8 = undefined;
        const text = try std.fmt.bufPrint(&buffer, "{s}=1&x", .{@tagName(name)});
        const query: Query = .{ .text = text };
        try std.testing.expectEqual(name, try query.name_first());
    }
    for ([_][]const u8{ "first", "x=1", "First=1", "=1", "&first=1" }) |text| {
        const query: Query = .{ .text = text };
        try std.testing.expectError(error.Malformed, query.name_first());
    }
}

// The routes with no query name take no `?`, or an empty one.
test "a route that takes no query refuses any pair" {
    const none: Query = .{ .text = null };
    try none.expect_empty();
    const blank: Query = .{ .text = "" };
    try blank.expect_empty();
    for ([_][]const u8{ "x=1", "&", "before" }) |text| {
        const query: Query = .{ .text = text };
        try std.testing.expectError(error.Malformed, query.expect_empty());
    }
}
