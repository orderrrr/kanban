//! The text a ticket holds, cleaned as the API stores it.

const std = @import("std");
const limits = @import("limits.zig");

/// The white space the API trims from both ends: ASCII space, tab, carriage
/// return and line feed, and never other Unicode spaces, as the page's fake API
/// does, so the server and the page store the same text.
const trimmed_bytes = " \t\r\n";

/// A ticket's name as stored: `text` trimmed, refused when nothing is left
/// (`Blank`) or when more than `limits.name_chars_max` characters are
/// (`TooLong`). Characters are Unicode code points. `text` is valid UTF-8: the
/// HTTP layer refuses anything else as malformed. The result is a slice of
/// `text`, not a copy.
pub fn clean_name(text: []const u8) error{ Blank, TooLong }![]const u8 {
    std.debug.assert(std.unicode.utf8ValidateSlice(text));
    const name = std.mem.trim(u8, text, trimmed_bytes);
    if (name.len == 0) return error.Blank;
    // A code point takes at most 4 bytes, so more bytes than that many code
    // points allow means too many code points; checking first bounds the count.
    if (name.len > limits.name_bytes_max) return error.TooLong;
    // `text` is valid UTF-8 (asserted above), and trimming ASCII bytes from the
    // ends never splits a sequence, so the count cannot fail.
    const chars: u32 = @intCast(std.unicode.utf8CountCodepoints(name) catch unreachable);
    if (chars > limits.name_chars_max) return error.TooLong;
    std.debug.assert(chars >= 1);
    std.debug.assert(std.mem.indexOfScalar(u8, trimmed_bytes, name[0]) == null);
    std.debug.assert(std.mem.indexOfScalar(u8, trimmed_bytes, name[name.len - 1]) == null);
    return name;
}

test "a name is trimmed of ASCII white space only" {
    try std.testing.expectEqualStrings("Login page", try clean_name(" \t\r\nLogin page\n "));
    // A no-break space (U+00A0) is not trimmed, as in the page's fake API.
    try std.testing.expectEqualStrings("\u{a0}Login\u{a0}", try clean_name("\u{a0}Login\u{a0}"));
}

test "a blank name is refused" {
    for ([_][]const u8{ "", " ", " \t\r\n " }) |text| {
        try std.testing.expectError(error.Blank, clean_name(text));
    }
}

// Checks three things at the limit: the count is of code points (a byte count
// would refuse 32 "é", at 2 bytes each), the trim comes before the count, and
// 32 characters of 4 bytes each (the most bytes a kept name can have) pass.
test "a name of 32 characters is kept and 33 is too long" {
    const thirty_two = comptime repeated("é", 32);
    try std.testing.expectEqualStrings(thirty_two, try clean_name(thirty_two));
    try std.testing.expectError(error.TooLong, clean_name(comptime repeated("é", 33)));
    try std.testing.expectEqualStrings(thirty_two, try clean_name(" " ++ thirty_two ++ "\n"));
    const widest = comptime repeated("😀", 32);
    try std.testing.expectEqualStrings(widest, try clean_name(widest));
    try std.testing.expectError(error.TooLong, clean_name(comptime repeated("😀", 33)));
}

/// `piece` written `count` times, for tests of long text. Call it at comptime.
fn repeated(comptime piece: []const u8, comptime count: u32) *const [piece.len * count]u8 {
    @setEvalBranchQuota(count * 10 + 1_000);
    comptime var whole: [piece.len * count]u8 = undefined;
    comptime var index: u32 = 0;
    inline while (index < count) : (index += 1) {
        @memcpy(whole[index * piece.len ..][0..piece.len], piece);
    }
    const result = whole;
    return &result;
}
