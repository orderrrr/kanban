//! The JSON bodies the routes take, parsed into typed values. A body that is
//! not exactly its shape (bad JSON, a missing, unknown or repeated field, a
//! wrong type, or anything after it) is a malformed request. Every string
//! parsed is valid UTF-8, as `board.text` asserts: JSON refuses invalid bytes
//! and a lone half of a surrogate pair. Whether a value keeps the board's
//! rules is the store's call.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const limits = @import("limits.zig");

/// `POST /api/tickets`: `{ name, schedule, parent }`, every field present.
pub const Create = struct {
    name: Text,
    schedule: ?Dates,
    /// The parent's ID, null at the top level.
    parent: ?Text,
};
/// `PUT /api/tickets/{id}/name`.
pub const Name = struct { name: Text };
/// `PUT /api/tickets/{id}/schedule`: null clears the dates.
pub const Schedule = struct { schedule: ?Dates };
/// `PUT /api/tickets/{id}/description`.
pub const Description = struct { description: Text };
/// A schedule's two dates as text; the store checks them (`bad_schedule`).
pub const Dates = struct {
    start: Text,
    due: Text,

    /// The two dates as the store takes them.
    pub fn store_dates(dates: *const Dates) store.tickets.Dates {
        std.debug.assert(dates.start.value.len <= limits.body_bytes_max);
        std.debug.assert(dates.due.value.len <= limits.body_bytes_max);
        return .{ .start = dates.start.value, .due = dates.due.value };
    }
};
/// `POST /api/tickets/{id}/comments`: `{ text }`.
pub const Comment = struct { text: Text };
/// `PUT /api/tickets/{id}/place`: `{ column, index }`.
pub const Place = struct { column: Column, index: Index };
/// `PUT /api/tickets/{id}/colour`: `{ colour }`, a colour's name, or null
/// to clear it. Whether the name is a colour is the store's call
/// (`bad_colour`).
pub const Colour = struct { colour: ?Text };

/// `POST /api/tickets/{id}/decisions`: `{ question, options, askedBy }`.
/// `askedBy` is named as the JSON names it.
pub const Ask = struct {
    question: Text,
    options: Options,
    askedBy: Text,
};
/// `POST /api/tickets/{id}/decisions/recorded`: `{ question, options, agent,
/// answer, note }`, an agent's own decision, recorded decided by it. The
/// note may be left out or null: it is then empty, as in the MCP tool.
pub const Record = struct {
    question: Text,
    options: Options,
    agent: Text,
    answer: Answer,
    note: ?Text = null,
};

/// `PUT /api/decisions/{id}/answer`: `{ answer }`.
pub const Decide = struct { answer: Answer };

/// A decision's options, `[{ label, cost, recommended }, ...]`, each as the
/// board takes it. How many there are, up to `count_max`, and which is
/// recommended, is the store's call (`bad_options`). An array longer than
/// `count_max` is malformed: the options sit in a fixed array, so a body of
/// many small options cannot outgrow the parse buffer.
pub const Options = struct {
    items_buffer: [count_max]board.decision.Option,
    count: u8,

    /// The most options a body may send: well past the most a decision has,
    /// so the store still refuses a few too many as `bad_options`.
    pub const count_max: u8 = 32;

    comptime {
        std.debug.assert(count_max > board.limits.decision_option_count_max);
    }

    /// One option as JSON: every field present, each of its own type.
    const Item = struct { label: Text, cost: Text, recommended: bool };

    /// The options given.
    pub fn items(options: *const Options) []const board.decision.Option {
        std.debug.assert(options.count <= count_max);
        return options.items_buffer[0..options.count];
    }

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        parse_options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!Options {
        if (try source.next() != .array_begin) return error.UnexpectedToken;
        var options: Options = .{ .items_buffer = undefined, .count = 0 };
        // Each pass reads one option or the array's end; one pass past the
        // most is a body too long.
        for (0..count_max + 1) |_| {
            if (try source.peekNextTokenType() == .array_end) {
                _ = try source.next();
                break;
            }
            if (options.count == count_max) return error.UnexpectedToken;
            const item = try std.json.innerParse(Item, allocator, source, parse_options);
            options.items_buffer[options.count] = .{
                .label = item.label.value,
                .cost = item.cost.value,
                .recommended = item.recommended,
            };
            options.count += 1;
        } else unreachable; // The count check returns before a pass past the end.
        std.debug.assert(options.count <= count_max);
        return options;
    }
};

/// An answer, `{ option: n }` or `{ other: "text" }`, exactly one field. An
/// option's index is a safe integer as `Index` reads it; one past any option
/// a decision can have is the store's call (`bad_answer`), not malformed.
pub const Answer = struct {
    value: board.decision.Answer,

    /// One past the most options, for an index no option has.
    const beyond: u8 = board.limits.decision_option_count_max;

    comptime {
        std.debug.assert(beyond >= board.limits.decision_option_count_max);
    }

    const Given = union(enum) { option: Index, other: Text };

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!Answer {
        const given = try std.json.innerParse(Given, allocator, source, options);
        const answer: Answer = .{ .value = switch (given) {
            .option => |index| .{
                .option_index = std.math.cast(u8, index.value) orelse beyond,
            },
            .other => |words| .{ .other = words.value },
        } };
        switch (answer.value) {
            .option_index => {},
            .other => |words| std.debug.assert(words.len <= limits.body_bytes_max),
        }
        return answer;
    }
};

/// A string, only as a JSON string: `std.json` alone would also take an
/// array of numbers as a string's bytes.
pub const Text = struct {
    /// Borrowed: in the parsed JSON, or in the parse buffer when the string
    /// has escapes. It lives only as long as both of them.
    value: []const u8,

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!Text {
        // Every parse here and in `mcp` sets both options, so neither is null.
        const allocate = options.allocate.?;
        const value_len_max = options.max_value_len.?;
        // Every parse reads a body, so no value is longer than one.
        std.debug.assert(value_len_max <= limits.body_bytes_max);
        const token = try source.nextAllocMax(allocator, allocate, value_len_max);
        switch (token) {
            .string, .allocated_string => |string| {
                std.debug.assert(string.len <= value_len_max);
                return .{ .value = string };
            },
            else => return error.UnexpectedToken,
        }
    }
};

/// A column by its name (`backlog`, `todo`, `in_progress` or `done`), only
/// as a JSON string: `std.json` alone would also take an enum's number.
pub const Column = struct {
    stage: board.Stage,

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!Column {
        // Every parse here and in `mcp` sets both options, so neither is null.
        const allocate = options.allocate.?;
        const token = try source.nextAllocMax(allocator, allocate, options.max_value_len.?);
        const name = switch (token) {
            .string, .allocated_string => |text| text,
            else => return error.UnexpectedToken,
        };
        const stage = board.Stage.from_name(name) orelse return error.InvalidEnumTag;
        std.debug.assert(std.mem.eql(u8, stage.name(), name));
        return .{ .stage = stage };
    }
};

/// An index as the page sends it: a JSON integer within JavaScript's safe
/// range (`Number.isSafeInteger`), written as an integer (`-0` is 0).
/// `std.json` alone would also take `1e3` or `1000.0` as 1000. A safe index
/// the store cannot hold (below 0 or above `maxInt(u32)`) is not malformed:
/// `at` gives it as past every column, so the store refuses it as
/// `bad_position`, after `not_found`, as it does an index past the end.
pub const Index = struct {
    value: i64,

    /// The largest safe integer, 2^53 − 1.
    pub const safe_max: i64 = (1 << 53) - 1;

    /// The index given for a safe index the store cannot hold (below 0, or
    /// past a `u32`): past every column, so the store refuses it as it does
    /// any index past the end, after `not_found`.
    const beyond: u32 = std.math.maxInt(u32);

    comptime {
        std.debug.assert(beyond > board.limits.ticket_count_max);
    }

    /// The store's index for this one: at it, or past every column when the
    /// store cannot hold it.
    pub fn at(index: Index) store.tickets.Index {
        std.debug.assert(index.value <= safe_max);
        std.debug.assert(index.value >= -safe_max);
        return .{ .at = std.math.cast(u32, index.value) orelse beyond };
    }

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!Index {
        // Every parse here and in `mcp` sets both options, so neither is null.
        const allocate = options.allocate.?;
        const token = try source.nextAllocMax(allocator, allocate, options.max_value_len.?);
        const text = switch (token) {
            .number, .allocated_number => |number_text| number_text,
            else => return error.UnexpectedToken,
        };
        std.debug.assert(text.len >= 1);
        // A fraction or an exponent (`1.5`, `1e3`, `1000.0`) is not an
        // integer's text, so `parseInt` refuses it.
        const value = try std.fmt.parseInt(i64, text, 10);
        if (value > safe_max) return error.Overflow;
        if (value < -safe_max) return error.Overflow;
        std.debug.assert(value <= safe_max);
        std.debug.assert(value >= -safe_max);
        return .{ .value = value };
    }
};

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

// `std.json` alone reads an array of numbers as a string's bytes, so
// `[65]` would be the text "A".
test "a text is read only from a JSON string" {
    const Body = struct { text: Text };
    var buffer: [limits.parse_bytes_max]u8 = undefined;
    const plain = try parse(Body, "{\"text\":\"Login\"}", &buffer);
    try std.testing.expectEqualStrings("Login", plain.text.value);
    const escaped = try parse(Body, "{\"text\":\"Form \\\"A\\\"\"}", &buffer);
    try std.testing.expectEqualStrings("Form \"A\"", escaped.text.value);
    const empty = try parse(Body, "{\"text\":\"\"}", &buffer);
    try std.testing.expectEqualStrings("", empty.text.value);
    try expect_malformed(Body, &.{
        "{\"text\":[65]}",
        "{\"text\":[]}",
        "{\"text\":7}",
        "{\"text\":null}",
        "{\"text\":true}",
        "{\"text\":{}}",
    });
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
    try std.testing.expectEqualStrings("Login", top.name.value);
    try std.testing.expectEqual(null, top.schedule);
    try std.testing.expectEqual(null, top.parent);
    const json =
        \\{ "parent": "TL-4", "name": "Form \"A\"\n",
        \\  "schedule": { "start": "2026-11-23", "due": "2026-12-01" } }
    ;
    const sub = try parse(Create, json, &buffer);
    try std.testing.expectEqualStrings("Form \"A\"\n", sub.name.value);
    try std.testing.expectEqualStrings("2026-11-23", sub.schedule.?.start.value);
    try std.testing.expectEqualStrings("2026-12-01", sub.schedule.?.due.value);
    try std.testing.expectEqualStrings("TL-4", sub.parent.?.value);
}

// The text is kept as sent: trimming and the limits are the store's rules.
test "each one-field body is read, its text as sent" {
    var buffer: [limits.parse_bytes_max]u8 = undefined;
    const name = try parse(Name, "{\"name\":\"  \"}", &buffer);
    try std.testing.expectEqualStrings("  ", name.name.value);
    const cleared = try parse(Schedule, "{\"schedule\":null}", &buffer);
    try std.testing.expectEqual(null, cleared.schedule);
    const dates = try parse(Schedule, "{\"schedule\":{\"start\":\"x\",\"due\":\"y\"}}", &buffer);
    try std.testing.expectEqualStrings("x", dates.schedule.?.start.value);
    const escaped = "{\"description\":\"\\u00e9\\ud83d\\ude00\"}";
    const description = try parse(Description, escaped, &buffer);
    try std.testing.expectEqualStrings("é😀", description.description.value);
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
    try std.testing.expectEqual(text_bytes, description.description.value.len);
    try std.testing.expectEqual('\n', description.description.value[0]);
}

test "a place body is read with each column and a safe index" {
    var buffer: [limits.parse_bytes_max]u8 = undefined;
    for (std.enums.values(board.Stage)) |stage| {
        var json: [64]u8 = undefined;
        const text = try std.fmt.bufPrint(&json, "{{\"column\":\"{s}\",\"index\":0}}", .{
            stage.name(),
        });
        const place = try parse(Place, text, &buffer);
        try std.testing.expectEqual(stage, place.column.stage);
        try std.testing.expectEqual(0, place.index.value);
    }
    const Case = struct { json: []const u8, index: i64 };
    const cases = [_]Case{
        .{ .json = "{\"column\":\"done\",\"index\":7}", .index = 7 },
        .{ .json = "{\"index\":-1,\"column\":\"done\"}", .index = -1 },
        .{ .json = "{\"column\":\"done\",\"index\":-0}", .index = 0 },
        .{ .json = "{\"column\":\"d\\u006fne\",\"index\":3}", .index = 3 },
        .{ .json = "{\"column\":\"done\",\"index\":9007199254740991}", .index = Index.safe_max },
        .{ .json = "{\"column\":\"done\",\"index\":-9007199254740991}", .index = -Index.safe_max },
    };
    for (cases) |case| {
        const place = try parse(Place, case.json, &buffer);
        try std.testing.expectEqual(case.index, place.index.value);
    }
}

// An index that is not a safe whole number, or a column that is not one of
// the four names as a string.
test "a place body with a bad index or column is malformed" {
    try expect_malformed(Place, &.{
        "{\"column\":\"done\",\"index\":1.5}",
        "{\"column\":\"done\",\"index\":1e3}",
        "{\"column\":\"done\",\"index\":1000.0}",
        "{\"column\":\"done\",\"index\":-0.0}",
        "{\"column\":\"done\",\"index\":9007199254740992}",
        "{\"column\":\"done\",\"index\":-9007199254740992}",
        "{\"column\":\"done\",\"index\":99999999999999999999}",
        "{\"column\":\"done\",\"index\":\"1\"}",
        "{\"column\":\"done\",\"index\":null}",
        "{\"column\":\"done\",\"index\":true}",
        "{\"column\":\"done\"}",
        "{\"column\":\"later\",\"index\":0}",
        "{\"column\":\"Done\",\"index\":0}",
        "{\"column\":3,\"index\":0}",
        "{\"column\":null,\"index\":0}",
        "{\"index\":0}",
        "{\"column\":\"done\",\"index\":0,\"x\":1}",
    });
}

// The text is kept as sent, line breaks and spaces too. Empty or blank text
// is a well-formed body: refusing it (`blank`) is the store's call.
test "a comment body is read, its text as sent" {
    var buffer: [limits.parse_bytes_max]u8 = undefined;
    const comment = try parse(Comment, "{\"text\":\" Looks\\ngood \"}", &buffer);
    try std.testing.expectEqualStrings(" Looks\ngood ", comment.text.value);
    const empty = try parse(Comment, "{\"text\":\"\"}", &buffer);
    try std.testing.expectEqualStrings("", empty.text.value);
    const blank = try parse(Comment, "{\"text\":\"  \"}", &buffer);
    try std.testing.expectEqualStrings("  ", blank.text.value);
}

test "a comment body not exactly its shape is malformed" {
    try expect_malformed(Comment, &.{
        "{}",
        "{\"text\":null}",
        "{\"text\":7}",
        "{\"text\":[\"a\"]}",
        "{\"text\":\"a\",\"ticketId\":\"TL-1\"}",
        "{\"Text\":\"a\"}",
    });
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
