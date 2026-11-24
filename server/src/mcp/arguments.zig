//! Each tool's arguments, read strictly from a `tools/call` body into a typed
//! struct: a missing, unknown, repeated or mistyped member is a bad-arguments
//! result, which the agent can correct, not a JSON-RPC error. What the tool's
//! route finds malformed is a bad argument here; what the route refuses (an
//! ID that is not one, dates out of order) the tool refuses the same way.

const std = @import("std");
const store = @import("store");
const api = @import("api");
const Envelope = @import("Envelope.zig");
const tools = @import("tools.zig");

/// `get_level`: the level under `parent`, or the top.
pub const GetLevel = struct { parent: ?Text = null };
/// `list_column`: the page of `column` under `parent` after the cursor `after`.
pub const ListColumn = struct { parent: ?Text = null, column: api.body.Column, after: Text };
/// `get_ticket`.
pub const GetTicket = struct { id: Text };
/// `create_ticket`: its dates are both given or neither.
pub const CreateTicket = struct {
    name: Text,
    parent: ?Text,
    dates: ?store.tickets.Dates,

    /// As a client sends it.
    pub const Raw = struct {
        name: Text,
        parent: ?Text = null,
        start: ?Text = null,
        due: ?Text = null,
    };

    /// The arguments `raw` gives, or null when only one date is given.
    fn from_raw(raw: *const Raw) ?CreateTicket {
        const dates: ?store.tickets.Dates = switch (Dates.of(raw.start, raw.due)) {
            .both => |both| both,
            .neither => null,
            .one => return null,
        };
        return .{ .name = raw.name, .parent = raw.parent, .dates = dates };
    }
};
/// `rename_ticket`.
pub const RenameTicket = struct { id: Text, name: Text };
/// `set_schedule`: both dates, or null to clear them.
pub const SetSchedule = struct {
    id: Text,
    dates: ?store.tickets.Dates,

    /// As a client sends it: both dates, or both null; neither is left out.
    pub const Raw = struct { id: Text, start: ?Text, due: ?Text };

    /// The arguments `raw` gives, or null when only one date is null.
    fn from_raw(raw: *const Raw) ?SetSchedule {
        const dates: ?store.tickets.Dates = switch (Dates.of(raw.start, raw.due)) {
            .both => |both| both,
            .neither => null,
            .one => return null,
        };
        return .{ .id = raw.id, .dates = dates };
    }
};

/// What a client gave of a schedule's two dates: both, neither, or one,
/// which the route's `schedule` (both or null) cannot be.
const Dates = union(enum) {
    both: store.tickets.Dates,
    neither,
    one,

    fn of(start: ?Text, due: ?Text) Dates {
        const start_text = start orelse {
            if (due == null) return .neither;
            return .one;
        };
        const due_text = due orelse return .one;
        return .{ .both = .{ .start = start_text.value, .due = due_text.value } };
    }
};
/// `set_description`.
pub const SetDescription = struct { id: Text, description: Text };
/// `move_ticket`: to `index`, or to the bottom when it is left out.
pub const MoveTicket = struct { id: Text, column: api.body.Column, index: ?api.body.Index = null };
/// `remove_ticket`.
pub const RemoveTicket = struct { id: Text };
/// `list_comments`: before the comment `before`, or from the newest.
pub const ListComments = struct { ticket_id: Text, before: ?Text = null };
/// `add_comment`.
pub const AddComment = struct { ticket_id: Text, text: Text };
/// `remove_comment`.
pub const RemoveComment = struct { id: Text };

/// A string argument, only as a JSON string: `std.json` alone would also
/// take an array of numbers as a string's bytes.
pub const Text = struct {
    value: []const u8,

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!Text {
        // Both reads set both options.
        std.debug.assert(options.allocate != null);
        std.debug.assert(options.max_value_len != null);
        const token = try source.nextAllocMax(
            allocator,
            options.allocate.?,
            options.max_value_len.?,
        );
        switch (token) {
            .string, .allocated_string => |string| {
                std.debug.assert(string.len <= options.max_value_len.?);
                return .{ .value = string };
            },
            else => return error.UnexpectedToken,
        }
    }
};

/// The options both reads of the body share: a repeated member is refused,
/// strings without escapes stay in the body, and none is longer than it.
const options_base: std.json.ParseOptions = .{
    .duplicate_field_behavior = .@"error",
    .ignore_unknown_fields = true,
    .allocate = .alloc_if_needed,
    .max_value_len = api.limits.body_bytes_max,
    .parse_numbers = true,
};

/// Reads `params.arguments` of the `tools/call` `body` as `Arguments`, or
/// null when they are not of its shape. A missing or null `arguments` is an
/// empty object. Its escaped strings go in `parse_arena`, after the
/// envelope's: the envelope copied none of the arguments' strings, so the
/// parse buffer, twice the body, holds both.
pub fn parse(
    comptime Arguments: type,
    body: []const u8,
    parse_arena: *std.heap.FixedBufferAllocator,
) ?Arguments {
    std.debug.assert(body.len <= api.limits.body_bytes_max);
    std.debug.assert(parse_arena.buffer.len >= api.limits.parse_bytes_max);
    const allocator = parse_arena.allocator();
    // Arguments a client sends in another shape than the call takes are read
    // as their `Raw` shape first.
    const Read = Shape(Arguments);
    const Body = struct { params: struct { arguments: ?Strict(Read) = null } };
    const read = std.json.parseFromSliceLeaky(Body, allocator, body, options_base) catch |cause| {
        switch (cause) {
            // A string's copy grows in place, as the last allocation, to
            // about 1.5 times its length; the envelope's copies and these
            // are of different strings, so together they fit twice the body.
            error.OutOfMemory => unreachable,
            else => return null,
        }
    };
    const arguments = if (read.params.arguments) |strict| strict.value else empty: {
        // `{}` is an object of no members: it parses, or misses a member.
        const empty = std.json.parseFromSliceLeaky(Read, allocator, "{}", options_strict);
        break :empty empty catch |cause| switch (cause) {
            // The scanner of `{}` needs a few bytes; the buffer holds twice
            // the body.
            error.OutOfMemory => unreachable,
            else => return null,
        };
    };
    if (Read == Arguments) return arguments;
    return Arguments.from_raw(&arguments);
}

/// The shape a client sends `Arguments` in: its `Raw`, or itself.
pub fn Shape(comptime Arguments: type) type {
    if (@hasDecl(Arguments, "Raw")) return Arguments.Raw;
    return Arguments;
}

/// The arguments' own options: an unknown member is refused, not skipped.
const options_strict: std.json.ParseOptions = options: {
    var options = options_base;
    options.ignore_unknown_fields = false;
    break :options options;
};

/// `Arguments` read with `options_strict`, inside a body read leniently.
fn Strict(comptime Arguments: type) type {
    return struct {
        value: Arguments,

        pub fn jsonParse(
            allocator: std.mem.Allocator,
            source: anytype,
            options: std.json.ParseOptions,
        ) std.json.ParseError(@TypeOf(source.*))!@This() {
            std.debug.assert(options.ignore_unknown_fields);
            const value = try std.json.innerParse(Arguments, allocator, source, options_strict);
            return .{ .value = value };
        }
    };
}

/// The plain sentence a bad-arguments result gives for the tool `tool_name`,
/// which takes `Arguments`: each argument's name, in order, and whether it
/// can be left out.
pub fn sentence(comptime Arguments: type, comptime tool_name: []const u8) []const u8 {
    comptime {
        var text: []const u8 = "The arguments do not fit " ++ tool_name ++ ": it takes ";
        const info = @typeInfo(Shape(Arguments)).@"struct";
        std.debug.assert(info.field_names.len >= 1);
        for (info.field_names, info.field_attrs, 0..) |name, attrs, index| {
            if (index >= 1) text = text ++ ", ";
            text = text ++ name;
            if (attrs.default_value_ptr != null) text = text ++ " (optional)";
        }
        return text ++ ".";
    }
}

/// The parse buffer of the tests, the size of a request thread's.
var test_buffer: [api.limits.parse_bytes_max]u8 = undefined;

/// `arguments` (a JSON object's text) as a `tools/call` body, read first as
/// the envelope, as `handle` reads it, then as `Arguments`.
fn test_parse(comptime Arguments: type, comptime arguments: []const u8) ?Arguments {
    const body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{" ++
        "\"name\":\"a_tool\",\"arguments\":" ++ arguments ++ ",\"_meta\":{" ++
        "\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"," ++
        "\"io.modelcontextprotocol/clientCapabilities\":{}}}}";
    var parse_arena: std.heap.FixedBufferAllocator = .init(&test_buffer);
    std.debug.assert(Envelope.parse(body, &parse_arena) == .message);
    return parse(Arguments, body, &parse_arena);
}

test "each tool's arguments are read into its struct" {
    const level = test_parse(GetLevel, "{\"parent\":\"TL-4\"}").?;
    try std.testing.expectEqualStrings("TL-4", level.parent.?.value);
    try std.testing.expectEqual(null, test_parse(GetLevel, "{}").?.parent);
    try std.testing.expectEqual(null, test_parse(GetLevel, "{\"parent\":null}").?.parent);

    const column = test_parse(ListColumn, "{\"column\":\"in_progress\",\"after\":\"x\"}").?;
    try std.testing.expectEqual(.in_progress, column.column.stage);
    try std.testing.expectEqualStrings("x", column.after.value);

    const create = test_parse(
        CreateTicket,
        "{\"name\":\"A\\n\",\"start\":\"2026-11-24\",\"due\":\"2026-11-30\"}",
    ).?;
    try std.testing.expectEqualStrings("A\n", create.name.value);
    try std.testing.expectEqualStrings("2026-11-24", create.dates.?.start);
    try std.testing.expectEqualStrings("2026-11-30", create.dates.?.due);
    try std.testing.expectEqual(null, test_parse(CreateTicket, "{\"name\":\"A\"}").?.dates);

    const schedule = test_parse(SetSchedule, "{\"id\":\"TL-1\",\"start\":null,\"due\":null}").?;
    try std.testing.expectEqual(null, schedule.dates);

    const moved = test_parse(MoveTicket, "{\"id\":\"TL-1\",\"column\":\"done\"}").?;
    try std.testing.expectEqual(null, moved.index);
    const placed = test_parse(MoveTicket, "{\"id\":\"TL-1\",\"column\":\"done\",\"index\":-3}").?;
    try std.testing.expectEqual(-3, placed.index.?.value);

    _ = test_parse(GetTicket, "{\"id\":\"TL-1\"}").?;
    _ = test_parse(RenameTicket, "{\"id\":\"TL-1\",\"name\":\"B\"}").?;
    _ = test_parse(SetDescription, "{\"id\":\"TL-1\",\"description\":\"\"}").?;
    _ = test_parse(RemoveTicket, "{\"id\":\"TL-1\"}").?;
    _ = test_parse(ListComments, "{\"ticket_id\":\"TL-1\",\"before\":\"C-3\"}").?;
    _ = test_parse(AddComment, "{\"ticket_id\":\"TL-1\",\"text\":\"Hi\"}").?;
    _ = test_parse(RemoveComment, "{\"id\":\"C-1\"}").?;
}

// For each tool: a missing member, an unknown one, and a mistyped one.
test "arguments not of the tool's shape are bad arguments" {
    const cases = .{
        .{ GetLevel, "{\"parents\":\"TL-1\"}" },
        .{ GetLevel, "{\"parent\":4}" },
        .{ GetLevel, "[]" },
        .{ ListColumn, "{\"column\":\"done\"}" },
        .{ ListColumn, "{\"column\":\"later\",\"after\":\"x\"}" },
        .{ ListColumn, "{\"column\":3,\"after\":\"x\"}" },
        .{ ListColumn, "{\"column\":\"done\",\"after\":\"x\",\"page\":2}" },
        .{ GetTicket, "{}" },
        .{ GetTicket, "{\"id\":1}" },
        .{ GetTicket, "{\"id\":\"TL-1\",\"trail\":true}" },
        .{ CreateTicket, "{\"parent\":\"TL-1\"}" },
        .{ CreateTicket, "{\"name\":[\"A\"]}" },
        .{ CreateTicket, "{\"name\":\"A\",\"owner\":\"me\"}" },
        .{ CreateTicket, "{\"name\":[65]}" },
        .{ CreateTicket, "{\"name\":\"A\",\"start\":\"2026-11-24\"}" },
        .{ CreateTicket, "{\"name\":\"A\",\"due\":\"2026-11-24\"}" },
        .{ RenameTicket, "{\"id\":\"TL-1\"}" },
        .{ RenameTicket, "{\"id\":\"TL-1\",\"name\":null}" },
        .{ RenameTicket, "{\"id\":\"TL-1\",\"name\":\"B\",\"title\":\"B\"}" },
        .{ SetSchedule, "{\"id\":\"TL-1\",\"start\":null}" },
        .{ SetSchedule, "{\"id\":\"TL-1\",\"start\":1,\"due\":null}" },
        .{ SetSchedule, "{\"id\":\"TL-1\",\"start\":null,\"due\":null,\"at\":0}" },
        .{ SetSchedule, "{\"id\":\"TL-1\",\"start\":null,\"due\":\"2026-11-24\"}" },
        .{ SetSchedule, "{\"id\":\"TL-1\",\"start\":\"2026-11-24\",\"due\":null}" },
        .{ SetDescription, "{\"description\":\"x\"}" },
        .{ SetDescription, "{\"id\":\"TL-1\",\"description\":false}" },
        .{ SetDescription, "{\"id\":\"TL-1\",\"description\":\"x\",\"text\":\"x\"}" },
        .{ MoveTicket, "{\"id\":\"TL-1\"}" },
        .{ MoveTicket, "{\"id\":\"TL-1\",\"column\":\"done\",\"index\":1.5}" },
        .{ MoveTicket, "{\"id\":\"TL-1\",\"column\":\"done\",\"index\":\"1\"}" },
        .{ MoveTicket, "{\"id\":\"TL-1\",\"column\":\"done\",\"at\":1}" },
        .{ RemoveTicket, "{}" },
        .{ RemoveTicket, "{\"id\":[]}" },
        .{ RemoveTicket, "{\"id\":\"TL-1\",\"force\":true}" },
        .{ ListComments, "{\"before\":\"C-1\"}" },
        .{ ListComments, "{\"ticket_id\":\"TL-1\",\"before\":2}" },
        .{ ListComments, "{\"ticket_id\":\"TL-1\",\"after\":\"C-1\"}" },
        .{ AddComment, "{\"ticket_id\":\"TL-1\"}" },
        .{ AddComment, "{\"ticket_id\":\"TL-1\",\"text\":{}}" },
        .{ AddComment, "{\"ticket_id\":\"TL-1\",\"text\":\"x\",\"author\":\"x\"}" },
        .{ RemoveComment, "{}" },
        .{ RemoveComment, "{\"id\":true}" },
        .{ RemoveComment, "{\"id\":\"C-1\",\"ticket_id\":\"TL-1\"}" },
    };
    inline for (cases) |case| {
        std.testing.expectEqual(null, test_parse(case[0], case[1])) catch |failure| {
            std.debug.print("case: {s}\n", .{case[1]});
            return failure;
        };
    }
}

// Left out, or null, the arguments are an empty object: a tool with no
// required argument runs, any other is told what it takes.
test "no arguments are an empty object" {
    const body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{" ++
        "\"name\":\"get_level\",\"_meta\":{}}}";
    var parse_arena: std.heap.FixedBufferAllocator = .init(&test_buffer);
    try std.testing.expectEqual(null, parse(GetLevel, body, &parse_arena).?.parent);
    try std.testing.expectEqual(null, parse(GetTicket, body, &parse_arena));
    try std.testing.expectEqual(null, test_parse(GetLevel, "null").?.parent);
}

// The sentence names each argument and whether it can be left out.
test "a bad-arguments sentence names the tool's arguments" {
    try std.testing.expectEqualStrings(
        "The arguments do not fit get_level: it takes parent (optional).",
        comptime sentence(GetLevel, "get_level"),
    );
    try std.testing.expectEqualStrings(
        "The arguments do not fit move_ticket: it takes id, column, index (optional).",
        comptime sentence(MoveTicket, "move_ticket"),
    );
}

/// Each tool's arguments, by its name in the tool table.
const test_tools = .{
    .{ "get_level", GetLevel },
    .{ "list_column", ListColumn },
    .{ "get_ticket", GetTicket },
    .{ "create_ticket", CreateTicket },
    .{ "rename_ticket", RenameTicket },
    .{ "set_schedule", SetSchedule },
    .{ "set_description", SetDescription },
    .{ "move_ticket", MoveTicket },
    .{ "remove_ticket", RemoveTicket },
    .{ "list_comments", ListComments },
    .{ "add_comment", AddComment },
    .{ "remove_comment", RemoveComment },
};

// The struct and the schema a client is given name the same arguments, and
// the same ones are required (no default), so neither drifts from the other.
test "each tool's arguments match its input schema" {
    try std.testing.expectEqual(tools.table.len, test_tools.len);
    inline for (test_tools) |pair| {
        const tool = tools.find(pair[0]).?;
        const options: std.json.ParseOptions = .{
            .duplicate_field_behavior = .@"error",
            .ignore_unknown_fields = false,
            .allocate = .alloc_always,
        };
        const allocator = std.testing.allocator;
        const schema_text = tool.input_schema;
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, schema_text, options);
        defer parsed.deinit();

        const schema = parsed.value.object;
        const info = @typeInfo(Shape(pair[1])).@"struct";
        const properties = schema.get("properties").?.object;
        try std.testing.expectEqual(info.field_names.len, properties.count());
        var required_count: u32 = 0;
        inline for (info.field_names, info.field_attrs) |name, attrs| {
            try std.testing.expect(properties.contains(name));
            if (attrs.default_value_ptr == null) required_count += 1;
        }
        const required = schema.get("required").?.array.items;
        try std.testing.expectEqual(required_count, required.len);
        for (required) |required_name| {
            var found = false;
            inline for (info.field_names, info.field_attrs) |name, attrs| {
                if (std.mem.eql(u8, name, required_name.string)) {
                    try std.testing.expectEqual(null, attrs.default_value_ptr);
                    found = true;
                }
            }
            try std.testing.expect(found);
        }
    }
}

// The worst case for the second read: a body at its limit whose argument is
// one escaped string as long as the rest of the body, so all of it is copied
// after the envelope's read.
test "arguments in a body at the size limit parse within the parse buffer" {
    const json_head = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{" ++
        "\"name\":\"add_comment\",\"_meta\":{" ++
        "\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"," ++
        "\"io.modelcontextprotocol/clientCapabilities\":{}}," ++
        "\"arguments\":{\"ticket_id\":\"TL-1\",\"text\":\"\\n";
    const json_tail = "\"}}}";
    var body: [api.limits.body_bytes_max]u8 = @splat('a');
    @memcpy(body[0..json_head.len], json_head);
    @memcpy(body[body.len - json_tail.len ..], json_tail);
    var parse_arena: std.heap.FixedBufferAllocator = .init(&test_buffer);
    try std.testing.expect(Envelope.parse(&body, &parse_arena) == .message);
    const comment = parse(AddComment, &body, &parse_arena).?;
    // The `\n` is one byte once decoded.
    const text_bytes = body.len - json_head.len - json_tail.len + 1;
    try std.testing.expectEqual(text_bytes, comment.text.value.len);
}
