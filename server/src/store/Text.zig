//! Text of a fixed largest size, in a buffer of its own, read from a row and
//! checked against the store's rule for it.

const std = @import("std");
const sqlite = @import("sqlite");
const row = @import("row.zig");

/// Text of at most `bytes_max` bytes, in a buffer of its own: the text is the
/// first `bytes` bytes, and the rest is zero.
pub fn Text(comptime bytes_max: u16) type {
    return struct {
        buffer: [bytes_max]u8,
        bytes: u16,

        const TextOf = @This();

        /// The text.
        pub fn slice(text: *const TextOf) []const u8 {
            std.debug.assert(text.bytes <= bytes_max);
            return text.buffer[0..text.bytes];
        }

        /// Copies the text in `column` of `statement`, refused as `Corrupt`
        /// unless `clean` would keep it as it is.
        pub fn read(
            text: *TextOf,
            statement: *const sqlite.Statement,
            column: u16,
            comptime clean: anytype,
        ) error{Corrupt}!void {
            text.bytes = @intCast(try row.clean_text(statement, column, clean, &text.buffer));
            std.debug.assert(text.bytes <= bytes_max);
        }
    };
}
