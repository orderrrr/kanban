//! A next-page cursor as the server wrote it, kept for the next page's
//! request.

const std = @import("std");
const api = @import("api");

bytes: [api.column_cursor.text_bytes_max]u8,
len: u8,

const Cursor = @This();

comptime {
    // A cursor's length fits `len`.
    std.debug.assert(api.column_cursor.text_bytes_max <= std.math.maxInt(u8));
}

pub fn text(cursor: *const Cursor) []const u8 {
    std.debug.assert(cursor.len >= 1);
    std.debug.assert(cursor.len <= cursor.bytes.len);
    return cursor.bytes[0..cursor.len];
}

pub fn set(cursor: *Cursor, text_given: []const u8) void {
    std.debug.assert(text_given.len >= 1);
    std.debug.assert(text_given.len <= cursor.bytes.len);
    @memcpy(cursor.bytes[0..text_given.len], text_given);
    cursor.len = @intCast(text_given.len);
}
