//! A next-page cursor as the server wrote it, kept for the next page's
//! request.

const std = @import("std");
const api = @import("api");

bytes: [api.column_cursor.text_bytes_max]u8,
/// The bytes of `bytes` the cursor holds, from the start.
length: u8,

const Cursor = @This();

comptime {
    // A cursor's length fits `length`.
    std.debug.assert(api.column_cursor.text_bytes_max <= std.math.maxInt(u8));
}

/// The cursor's text, for a request's target. Borrowed from `cursor`, so it
/// is valid until the next `set`.
pub fn text(cursor: *const Cursor) []const u8 {
    std.debug.assert(cursor.length >= 1);
    std.debug.assert(cursor.length <= cursor.bytes.len);
    return cursor.bytes[0..cursor.length];
}

/// Copies `text_given`, a cursor an answer held, into `cursor`, so it outlives
/// the answer's buffer.
pub fn set(cursor: *Cursor, text_given: []const u8) void {
    std.debug.assert(text_given.len >= 1);
    std.debug.assert(text_given.len <= cursor.bytes.len);
    @memcpy(cursor.bytes[0..text_given.len], text_given);
    cursor.length = @intCast(text_given.len);
}
