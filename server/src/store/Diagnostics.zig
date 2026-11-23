//! Words for the operator about why the store did not open. They are written
//! where the failure is found, which may be deep in the store, and logged once
//! by the caller with the error.

const std = @import("std");

text_buffer: [text_bytes_max]u8 = undefined,
text_length: u16 = 0,

/// Room for a full path and a sentence about it.
pub const text_bytes_max = std.Io.Dir.max_path_bytes + 256;

const Diagnostics = @This();

comptime {
    std.debug.assert(text_bytes_max <= std.math.maxInt(u16));
}

/// Keeps the text from `format` and `arguments`, in place of any text before.
pub fn record(diagnostics: *Diagnostics, comptime format: []const u8, arguments: anytype) void {
    var writer: std.Io.Writer = .fixed(&diagnostics.text_buffer);
    writer.print(format, arguments) catch |print_error| switch (print_error) {
        // The only failure is a full buffer. The text is cut at its end and
        // still says what failed.
        error.WriteFailed => {},
    };
    std.debug.assert(writer.end <= text_bytes_max);
    diagnostics.text_length = @intCast(writer.end);
}

/// The recorded text, or null when nothing was recorded.
pub fn text(diagnostics: *const Diagnostics) ?[]const u8 {
    std.debug.assert(diagnostics.text_length <= text_bytes_max);
    if (diagnostics.text_length == 0) return null;
    return diagnostics.text_buffer[0..diagnostics.text_length];
}

test "a recorded text reads back, and nothing recorded reads as null" {
    var diagnostics: Diagnostics = .{};
    try std.testing.expectEqual(null, diagnostics.text());
    diagnostics.record("a copy is in the way: {s}", .{"board.db.before-2"});
    const expected = "a copy is in the way: board.db.before-2";
    try std.testing.expectEqualStrings(expected, diagnostics.text().?);
}

test "a text longer than the buffer is cut at its end" {
    var diagnostics: Diagnostics = .{};
    const long: [text_bytes_max + 10]u8 = @splat('x');
    diagnostics.record("{s}", .{&long});
    try std.testing.expectEqual(text_bytes_max, diagnostics.text().?.len);
}
