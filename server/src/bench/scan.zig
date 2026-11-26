//! Values read out of the server's JSON answers by small text scans, which
//! the bench's answers allow (`api/answer.zig`): an ID is a ticket's or a
//! comment's first field, cards have no `next`, and a cursor needs no
//! escapes.

const std = @import("std");
const api = @import("api");
const board = @import("board");

/// The longest stage name, and a level answer's column key: `"<stage>":{`.
const stage_name_bytes_max: u32 = "in_progress".len;
const column_key_bytes_max: u32 = stage_name_bytes_max + "\"\":{".len;

comptime {
    for (std.enums.values(board.Stage)) |stage| {
        std.debug.assert(stage.name().len <= stage_name_bytes_max);
    }
}

/// The number in an answer's first `"id":"<prefix><digits>"`: a created
/// ticket's or an added comment's own ID comes first in its answer.
pub fn id(body: []const u8, prefix: []const u8) !u32 {
    std.debug.assert(prefix.len >= 1);
    const key = "\"id\":\"";
    const key_index = std.mem.indexOf(u8, body, key) orelse return error.AnswerMalformed;
    const id_text = body[key_index + key.len ..];
    if (!std.mem.startsWith(u8, id_text, prefix)) return error.AnswerMalformed;
    const digits = id_text[prefix.len..];
    const end = std.mem.indexOfScalar(u8, digits, '"') orelse return error.AnswerMalformed;
    const number = std.fmt.parseInt(u32, digits[0..end], 10) catch return error.AnswerMalformed;
    if (number == 0) return error.AnswerMalformed;
    std.debug.assert(number >= 1);
    return number;
}

/// A level answer from its `stage` column's object on: the column's `next`
/// is the first after it, as cards have no `next`.
pub fn column(body: []const u8, stage: board.Stage) ![]const u8 {
    var key_buffer: [column_key_bytes_max]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buffer, "\"{s}\":{{", .{stage.name()}) catch {
        unreachable; // `column_key_bytes_max` holds the longest stage name's key.
    };
    std.debug.assert(key.len <= column_key_bytes_max);
    const key_index = std.mem.indexOf(u8, body, key) orelse return error.AnswerMalformed;
    const rest = body[key_index + key.len ..];
    std.debug.assert(rest.len < body.len);
    return rest;
}

/// The first `"next":` in `body`: a cursor, or null at a column's end. A
/// cursor needs no escapes (`api.column_cursor`).
pub fn next(body: []const u8) !?[]const u8 {
    const key = "\"next\":";
    const key_index = std.mem.indexOf(u8, body, key) orelse return error.AnswerMalformed;
    const value = body[key_index + key.len ..];
    if (std.mem.startsWith(u8, value, "null")) return null;
    if (!std.mem.startsWith(u8, value, "\"")) return error.AnswerMalformed;
    const end = std.mem.indexOfScalarPos(u8, value, 1, '"') orelse return error.AnswerMalformed;
    const text = value[1..end];
    if (text.len == 0) return error.AnswerMalformed;
    if (text.len > api.column_cursor.text_bytes_max) return error.AnswerMalformed;
    std.debug.assert(text.len >= 1);
    std.debug.assert(text.len <= api.column_cursor.text_bytes_max);
    return text;
}

/// The next-page cursor of a level answer's `stage` column, or null when the
/// column has no more.
pub fn column_next(body: []const u8, stage: board.Stage) !?[]const u8 {
    return next(try column(body, stage));
}

// The answers' IDs and cursors, read as the server writes them, and what
// is not one.
test "an answer's ID and next cursor are read" {
    try std.testing.expectEqual(5, try id("{\"id\":\"TL-5\",\"name\":\"New\"}", "TL-"));
    const comment = "{\"id\":\"C-189\",\"ticketId\":\"TL-1\"}";
    try std.testing.expectEqual(189, try id(comment, "C-"));
    try std.testing.expectError(error.AnswerMalformed, id("{\"id\":\"C-1\"}", "TL-"));
    try std.testing.expectError(error.AnswerMalformed, id("{\"name\":\"x\"}", "TL-"));
    try std.testing.expectError(error.AnswerMalformed, id("{\"id\":\"TL-x\"}", "TL-"));
    try std.testing.expectError(error.AnswerMalformed, id("{\"id\":\"TL-0\"}", "TL-"));
    const level =
        \\{"columns":{"backlog":{"count":3,"cards":[{"id":"TL-1"}],"next":"1.0.V"},
        \\"todo":{"count":1,"cards":[{"id":"TL-2"}],"next":null}}}
    ;
    const backlog = try column(level, .backlog);
    try std.testing.expectEqualStrings("1.0.V", (try next(backlog)).?);
    try std.testing.expectEqual(null, try next(try column(level, .todo)));
    try std.testing.expectError(error.AnswerMalformed, column(level, .done));
    try std.testing.expectError(error.AnswerMalformed, next("{\"next\":1}"));
    try std.testing.expectError(error.AnswerMalformed, next("{\"next\":\"\"}"));
    try std.testing.expectError(error.AnswerMalformed, next("{\"cards\":[]}"));
}
