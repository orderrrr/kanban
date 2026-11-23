//! The JSON bodies the routes take, parsed into typed values. A body that is
//! not exactly its shape (bad JSON, a missing, unknown or repeated field, a
//! wrong type, or anything after it) is a malformed request. Every string
//! parsed is valid UTF-8, as `board.text` asserts: JSON refuses invalid bytes
//! and a lone half of a surrogate pair. Whether a value keeps the board's
//! rules is the store's call.

const std = @import("std");
const board = @import("board");
const limits = @import("limits.zig");

/// `POST /api/tickets`: `{ name, schedule, parent }`, every field present.
pub const Create = struct {
    name: []const u8,
    schedule: ?Dates,
    /// The parent's ID, null at the top level.
    parent: ?[]const u8,
};
/// `PUT /api/tickets/{id}/name`.
pub const Name = struct { name: []const u8 };
/// `PUT /api/tickets/{id}/schedule`: null clears the dates.
pub const Schedule = struct { schedule: ?Dates };
/// `PUT /api/tickets/{id}/description`.
pub const Description = struct { description: []const u8 };
/// A schedule's two dates as text; the store checks them (`bad_schedule`).
pub const Dates = board.Schedule.DateTexts;

/// `json` parsed as a `Body`, its strings in `buffer` or in `json` itself.
pub fn parse(
    comptime Body: type,
    json: []const u8,
    buffer: *[limits.parse_bytes_max]u8,
) error{Malformed}!Body {
    std.debug.assert(json.len <= limits.body_bytes_max);
    var parse_arena: std.heap.FixedBufferAllocator = .init(buffer);
    const options: std.json.ParseOptions = .{
        // A repeated or unknown field is a malformed request, not one to guess at.
        .duplicate_field_behavior = .@"error",
        .ignore_unknown_fields = false,
        // A string without escapes stays in `json`; only escaped ones are copied.
        .allocate = .alloc_if_needed,
        .max_value_len = limits.body_bytes_max,
    };
    const allocator = parse_arena.allocator();
    return std.json.parseFromSliceLeaky(Body, allocator, json, options) catch |failure| {
        switch (failure) {
            // A string's copy grows in place, as the last allocation, to
            // about 1.5 times its length, so a body-long string fits twice
            // the body.
            error.OutOfMemory => unreachable,
            else => return error.Malformed,
        }
    };
}

fn expect_malformed(comptime Body: type, cases: []const []const u8) !void {
    var buffer: [limits.parse_bytes_max]u8 = undefined;
    for (cases) |json| {
        std.testing.expectError(error.Malformed, parse(Body, json, &buffer)) catch |failure| {
            std.debug.print("case: {s}\n", .{json});
            return failure;
        };
    }
}

test "a create body is read with or without a schedule and a parent" {
    var buffer: [limits.parse_bytes_max]u8 = undefined;
    const top_json = "{\"name\":\"Login\",\"schedule\":null,\"parent\":null}";
    const top = try parse(Create, top_json, &buffer);
    try std.testing.expectEqualStrings("Login", top.name);
    try std.testing.expectEqual(null, top.schedule);
    try std.testing.expectEqual(null, top.parent);
    const json =
        \\{ "parent": "TL-4", "name": "Form \"A\"\n",
        \\  "schedule": { "start": "2026-11-23", "due": "2026-12-01" } }
    ;
    const sub = try parse(Create, json, &buffer);
    try std.testing.expectEqualStrings("Form \"A\"\n", sub.name);
    try std.testing.expectEqualStrings("2026-11-23", sub.schedule.?.start);
    try std.testing.expectEqualStrings("2026-12-01", sub.schedule.?.due);
    try std.testing.expectEqualStrings("TL-4", sub.parent.?);
}

// The text is kept as sent: trimming and the limits are the store's rules.
test "each one-field body is read, its text as sent" {
    var buffer: [limits.parse_bytes_max]u8 = undefined;
    const name = try parse(Name, "{\"name\":\"  \"}", &buffer);
    try std.testing.expectEqualStrings("  ", name.name);
    const cleared = try parse(Schedule, "{\"schedule\":null}", &buffer);
    try std.testing.expectEqual(null, cleared.schedule);
    const dates = try parse(Schedule, "{\"schedule\":{\"start\":\"x\",\"due\":\"y\"}}", &buffer);
    try std.testing.expectEqualStrings("x", dates.schedule.?.start);
    const escaped = "{\"description\":\"\\u00e9\\ud83d\\ude00\"}";
    const description = try parse(Description, escaped, &buffer);
    try std.testing.expectEqualStrings("é😀", description.description);
}

// The worst body for the parse's memory: one escape, so the whole string is
// copied, then plain text up to the body limit.
test "a body at the size limit parses within the buffer" {
    var buffer: [limits.parse_bytes_max]u8 = undefined;
    const head = "{\"description\":\"\\n";
    const tail = "\"}";
    var json: [limits.body_bytes_max]u8 = @splat('a');
    @memcpy(json[0..head.len], head);
    @memcpy(json[json.len - tail.len ..], tail);
    const description = try parse(Description, &json, &buffer);
    const text_bytes = limits.body_bytes_max - head.len - tail.len + "\n".len;
    try std.testing.expectEqual(text_bytes, description.description.len);
    try std.testing.expectEqual('\n', description.description[0]);
}

// Each cause in the file's doc in turn: bad JSON, a missing, unknown or
// repeated field, a wrong type, and text after the body.
test "a body not exactly its shape is malformed" {
    try expect_malformed(Create, &.{
        "",
        "{",
        "null",
        "[]",
        "\"Login\"",
        "{\"name\":\"Login\",\"schedule\":null}",
        "{\"name\":\"Login\",\"parent\":null}",
        "{\"name\":\"Login\",\"schedule\":null,\"parent\":null,\"x\":1}",
        "{\"name\":\"Login\",\"name\":\"Form\",\"schedule\":null,\"parent\":null}",
        "{\"name\":7,\"schedule\":null,\"parent\":null}",
        "{\"name\":null,\"schedule\":null,\"parent\":null}",
        "{\"name\":\"Login\",\"schedule\":null,\"parent\":4}",
        "{\"name\":\"Login\",\"schedule\":\"2026-11-23\",\"parent\":null}",
        "{\"name\":\"Login\",\"schedule\":{\"start\":\"2026-11-23\"},\"parent\":null}",
        "{\"name\":\"Login\",\"schedule\":{\"start\":1,\"due\":2},\"parent\":null}",
        "{\"name\":\"Login\",\"schedule\":null,\"parent\":null} x",
        "{\"name\":\"Login\",\"schedule\":null,\"parent\":null}{}",
        "{'name':'Login','schedule':null,'parent':null}",
        "{\"name\":\"\xff\",\"schedule\":null,\"parent\":null}",
        "{\"name\":\"\\ud83d\",\"schedule\":null,\"parent\":null}",
        "{\"name\":\"\\ude00\",\"schedule\":null,\"parent\":null}",
    });
    try expect_malformed(Name, &.{
        "{}",
        "{\"name\":null}",
        "{\"name\":[\"Login\"]}",
        "{\"Name\":\"Login\"}",
    });
    try expect_malformed(Schedule, &.{
        "{}",
        "{\"schedule\":{}}",
        "{\"schedule\":false}",
        "{\"schedule\":{\"start\":\"a\",\"due\":\"b\",\"x\":1}}",
        "{\"schedule\":{\"start\":\"a\",\"start\":\"a\",\"due\":\"b\"}}",
    });
    try expect_malformed(Description, &.{ "{}", "{\"description\":null}", "{\"description\":1}" });
}
