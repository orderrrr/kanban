//! Words for the operator about why the store did not open. They are written
//! where the failure is found, which may be deep in the store, and logged once
//! by the caller with the error.

const std = @import("std");
const sqlite = @import("sqlite");

text_buffer: [text_bytes_max]u8 = undefined,
text_bytes: u16 = 0,

/// Room for a full path and a sentence about it.
pub const text_bytes_max = std.Io.Dir.max_path_bytes + 256;

const Diagnostics = @This();

comptime {
    std.debug.assert(text_bytes_max <= std.math.maxInt(u16));
}

/// Keeps the text from `format` and `arguments`, in place of any text before.
pub fn record(diagnostics: *Diagnostics, comptime format: []const u8, arguments: anytype) void {
    comptime std.debug.assert(format.len > 0);
    var writer: std.Io.Writer = .fixed(&diagnostics.text_buffer);
    writer.print(format, arguments) catch |print_error| switch (print_error) {
        // The only failure is a full buffer. The text is cut at its end and
        // still says what failed.
        error.WriteFailed => {},
    };
    std.debug.assert(writer.end <= text_bytes_max);
    diagnostics.text_bytes = @intCast(writer.end);
    // Callers pass non-empty words, so a record is never empty.
    std.debug.assert(diagnostics.text_bytes > 0);
}

/// Keeps SQLite's message from `connection`, after `context` (such as
/// "migration 2") when there is one, if `failure` came from SQLite and nothing
/// was recorded first. The store's own errors (`SchemaNewer` and the like)
/// leave the connection's message as it was before, so it is not theirs. Call
/// it straight after the failure, before anything else runs on `connection`.
pub fn record_sqlite_failure(
    diagnostics: *Diagnostics,
    connection: *const sqlite.Database,
    failure: anyerror,
    context: ?[]const u8,
) void {
    std.debug.assert(diagnostics.text_bytes <= text_bytes_max);
    if (diagnostics.text()) |_| return;
    if (came_from_sqlite(failure)) {
        // An error with one of SQLite's names can still come with no failure
        // on this connection (Zig's error names are global); then there are no
        // words to keep.
        const message = connection.message() orelse return;
        if (context) |words| {
            diagnostics.record("{s}: {s}", .{ words, message });
        } else {
            diagnostics.record("{s}", .{message});
        }
        std.debug.assert(diagnostics.text() != null);
    } else {
        // Not SQLite's failure, so SQLite has nothing to say about it.
    }
}

/// Whether `failure` has one of `sqlite.Error`'s names. Zig's error names are
/// global, so store code that returns one of these names itself must record
/// its own words first.
pub fn came_from_sqlite(failure: anyerror) bool {
    const sqlite_error_names = @typeInfo(sqlite.Error).error_set.error_names.?;
    comptime std.debug.assert(sqlite_error_names.len > 0);
    inline for (sqlite_error_names) |name| {
        if (failure == @field(anyerror, name)) return true;
    }
    return false;
}

/// The recorded text, or null when nothing was recorded.
pub fn text(diagnostics: *const Diagnostics) ?[]const u8 {
    std.debug.assert(diagnostics.text_bytes <= text_bytes_max);
    if (diagnostics.text_bytes == 0) return null;
    return diagnostics.text_buffer[0..diagnostics.text_bytes];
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

test "SQLite's words are kept for SQLite's failures only" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    const failure = database.exec("CREATE TABLE;");
    try std.testing.expectError(error.Other, failure);

    var store_failure: Diagnostics = .{};
    store_failure.record_sqlite_failure(&database, error.SchemaNewer, null);
    try std.testing.expectEqual(null, store_failure.text());

    var sqlite_failure: Diagnostics = .{};
    sqlite_failure.record_sqlite_failure(&database, error.Other, "migration 2");
    const recorded = sqlite_failure.text().?;
    try std.testing.expect(std.mem.startsWith(u8, recorded, "migration 2: "));
    try std.testing.expect(std.mem.indexOf(u8, recorded, "syntax error") != null);
}

test "a record already made is kept" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    // SQLite has words on this connection, so only the earlier record can keep
    // them out.
    const failure = database.exec("CREATE TABLE;");
    try std.testing.expectError(error.Other, failure);

    var earlier_record: Diagnostics = .{};
    earlier_record.record("first", .{});
    earlier_record.record_sqlite_failure(&database, error.Other, null);
    try std.testing.expectEqualStrings("first", earlier_record.text().?);
}

test "a connection with no failure gives no words" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    diagnostics.record_sqlite_failure(&database, error.Other, null);
    try std.testing.expectEqual(null, diagnostics.text());
}
