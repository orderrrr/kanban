//! One JSON-RPC message read from a `POST /mcp` body: its ID (none for a
//! notification), its method, the protocol version in its `params._meta`, and
//! the tool it names, if any. Members it does not read (the tool's arguments,
//! `clientInfo`, any other) are skipped, not parsed.

const std = @import("std");
const protocol = @import("protocol.zig");
const api = @import("api");

/// The request's ID, or null for a notification, which gets no answer.
id: ?Id,
/// The method, such as `tools/call`.
method: []const u8,
/// `params._meta["io.modelcontextprotocol/protocolVersion"]`.
protocol_version: []const u8,
/// `params.name` when it is a string (the tool of a `tools/call`), else null.
tool_name: ?[]const u8,

/// A request's ID: a JSON integer or string (JSON-RPC 2.0; MCP allows no null).
pub const Id = union(enum) {
    integer: i64,
    string: []const u8,

    /// Writes the ID as the request gave it: an integer or a string.
    pub fn jsonStringify(id: Id, json: anytype) !void {
        switch (id) {
            .integer => |integer| try json.write(integer),
            .string => |string| {
                std.debug.assert(string.len <= api.limits.body_bytes_max);
                try json.write(string);
            },
        }
    }
};

/// A body refused before its method is served, with the JSON-RPC error and
/// the request's ID, or null when none could be read.
pub const Refused = struct { code: protocol.ErrorCode, id: ?Id };

/// What a body gives: one message, or the error it is refused with.
pub const Parsed = union(enum) { message: Envelope, refused: Refused };

/// The body as first read: each member is kept whatever its type, so a
/// mistyped one is refused by the checks in order, with the ID when it was
/// read.
const Raw = struct {
    jsonrpc: Text = .absent,
    id: RawId = .absent,
    method: Text = .absent,
    params: Params = .absent,

    /// The checks on the members, in order, once the body is one JSON object.
    fn envelope(raw: *const Raw) Parsed {
        // An ID that is there but not a string or an integer cannot be given
        // back, so it is refused with none.
        const id: ?Id = switch (raw.id) {
            .absent => null,
            .integer => |integer| .{ .integer = integer },
            .string => |string| .{ .string = string },
            .wrong => return .{ .refused = .{ .code = .invalid_request, .id = null } },
        };
        const jsonrpc = raw.jsonrpc.text() orelse
            return .{ .refused = .{ .code = .invalid_request, .id = id } };
        if (!std.mem.eql(u8, jsonrpc, "2.0")) {
            return .{ .refused = .{ .code = .invalid_request, .id = id } };
        }
        const method = raw.method.text() orelse
            return .{ .refused = .{ .code = .invalid_request, .id = id } };
        const meta = raw.params.meta() orelse
            return .{ .refused = .{ .code = .invalid_params, .id = id } };
        const version = meta.@"io.modelcontextprotocol/protocolVersion".text() orelse
            return .{ .refused = .{ .code = .invalid_params, .id = id } };
        if (meta.@"io.modelcontextprotocol/clientCapabilities" != .object) {
            return .{ .refused = .{ .code = .invalid_params, .id = id } };
        }
        const message: Envelope = .{
            .id = id,
            .method = method,
            .protocol_version = version,
            .tool_name = raw.params.tool_name(),
        };
        // Each string is the body's or its copy, so no longer than the body.
        std.debug.assert(message.method.len <= api.limits.body_bytes_max);
        std.debug.assert(message.protocol_version.len <= api.limits.body_bytes_max);
        if (message.tool_name) |name| std.debug.assert(name.len <= api.limits.body_bytes_max);
        return .{ .message = message };
    }
};

/// A member that should be a string: its text, `wrong` for another value,
/// or `absent`.
const Text = union(enum) {
    absent,
    wrong,
    string: []const u8,

    fn text(given: *const Text) ?[]const u8 {
        const string = switch (given.*) {
            .string => |string| string,
            .absent, .wrong => return null,
        };
        std.debug.assert(string.len <= api.limits.body_bytes_max);
        return string;
    }

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!Text {
        assert_options(&options);
        if (try source.peekNextTokenType() != .string) {
            try source.skipValue();
            return .wrong;
        }
        const token = try source.nextAllocMax(
            allocator,
            options.allocate.?,
            options.max_value_len.?,
        );
        const parsed: Text = switch (token) {
            .string, .allocated_string => |string| .{ .string = string },
            // The next token was peeked as a string.
            else => unreachable,
        };
        // A parser runs only for a member that is there.
        std.debug.assert(parsed != .absent);
        return parsed;
    }
};

/// The `id` member: an integer, a string, `wrong` for any other value
/// (`null` included), or `absent` for a notification.
const RawId = union(enum) {
    absent,
    wrong,
    integer: i64,
    string: []const u8,

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!RawId {
        assert_options(&options);
        const token_type = try source.peekNextTokenType();
        switch (token_type) {
            .string, .number => {},
            else => {
                try source.skipValue();
                return .wrong;
            },
        }
        const token = try source.nextAllocMax(
            allocator,
            options.allocate.?,
            options.max_value_len.?,
        );
        const parsed: RawId = switch (token) {
            .string, .allocated_string => |string| .{ .string = string },
            // A fraction or an exponent is not an integer's text.
            .number, .allocated_number => |number| .{
                .integer = std.fmt.parseInt(i64, number, 10) catch return .wrong,
            },
            // The next token was peeked as a string or a number.
            else => unreachable,
        };
        // A parser runs only for a member that is there.
        std.debug.assert(parsed != .absent);
        return parsed;
    }
};

/// The `params` member: an object, read for its `_meta` and `name`, `wrong`
/// for any other value, or `absent`.
const Params = union(enum) {
    absent,
    wrong,
    object: Object,

    const Object = struct { _meta: Meta = .absent, name: Text = .absent };

    fn meta(params: *const Params) ?*const Meta.Object {
        const object = switch (params.*) {
            .object => |*object| object,
            .absent, .wrong => return null,
        };
        return switch (object._meta) {
            .object => |*meta_object| meta_object,
            .absent, .wrong => null,
        };
    }

    fn tool_name(params: *const Params) ?[]const u8 {
        const object = switch (params.*) {
            .object => |*object| object,
            .absent, .wrong => return null,
        };
        const name = object.name.text() orelse return null;
        std.debug.assert(name.len <= api.limits.body_bytes_max);
        return name;
    }

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!Params {
        assert_options(&options);
        if (try source.peekNextTokenType() != .object_begin) {
            try source.skipValue();
            return .wrong;
        }
        const object = try std.json.innerParse(Object, allocator, source, options);
        // A parser runs only for a member that is there.
        const parsed: @This() = .{ .object = object };
        std.debug.assert(parsed != .absent);
        return parsed;
    }
};

/// The `_meta` member: an object, read for the version and the client's
/// capabilities, `wrong` for any other value, or `absent`.
const Meta = union(enum) {
    absent,
    wrong,
    object: Object,

    const Object = struct {
        @"io.modelcontextprotocol/protocolVersion": Text = .absent,
        @"io.modelcontextprotocol/clientCapabilities": Shape = .absent,
    };

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!Meta {
        assert_options(&options);
        if (try source.peekNextTokenType() != .object_begin) {
            try source.skipValue();
            return .wrong;
        }
        const object = try std.json.innerParse(Object, allocator, source, options);
        // A parser runs only for a member that is there.
        const parsed: @This() = .{ .object = object };
        std.debug.assert(parsed != .absent);
        return parsed;
    }
};

/// A member checked only for its shape, an object; its contents are skipped.
const Shape = enum {
    absent,
    wrong,
    object,

    pub fn jsonParse(
        allocator: std.mem.Allocator,
        source: anytype,
        options: std.json.ParseOptions,
    ) std.json.ParseError(@TypeOf(source.*))!Shape {
        _ = allocator;
        assert_options(&options);
        const token_type = try source.peekNextTokenType();
        try source.skipValue();
        const shape: Shape = if (token_type == .object_begin) .object else .wrong;
        // A parser runs only for a member that is there.
        std.debug.assert(shape != .absent);
        return shape;
    }
};

const Envelope = @This();

/// The options both reads of a body use (the envelope's here, a tool's
/// arguments' in `arguments`): a member a read does not name is skipped, and
/// a repeated one is refused.
pub const body_options: std.json.ParseOptions = .{
    .duplicate_field_behavior = .@"error",
    .ignore_unknown_fields = true,
    // A string without escapes stays in the body; only escaped ones are copied.
    .allocate = .alloc_if_needed,
    .max_value_len = api.limits.body_bytes_max,
    // A number is read by the type that takes it (`RawId`), not as a float.
    .parse_numbers = true,
};

comptime {
    // The parse buffer holds the longest body's strings, copied.
    std.debug.assert(api.limits.parse_bytes_max >= 2 * api.limits.body_bytes_max);
}

/// The custom parsers read both options, which `body_options` sets.
pub fn assert_options(options: *const std.json.ParseOptions) void {
    std.debug.assert(options.allocate != null);
    std.debug.assert(options.max_value_len != null);
}

/// Reads one JSON-RPC message from `body`, its escaped strings copied into
/// `parse_arena`, a fresh arena on the parse buffer, which a tool's arguments
/// may later use too: the strings read here (the ID, method, version and tool
/// name) are not among the arguments, so no string is copied twice, and the
/// arena holds both. Refused, in order: a body that is not JSON
/// (`parse_error`); one that is not one request object, with `jsonrpc:
/// "2.0"`, a string or integer `id` or none, and a string `method`
/// (`invalid_request`); a request without the version and the client's
/// capabilities (an object) in `params._meta` (`invalid_params`).
pub fn parse(body: []const u8, parse_arena: *std.heap.FixedBufferAllocator) Parsed {
    std.debug.assert(body.len <= api.limits.body_bytes_max);
    // The `unreachable`s below rest on a fresh arena of the parse buffer's size.
    std.debug.assert(parse_arena.end_index == 0);
    std.debug.assert(parse_arena.buffer.len >= api.limits.parse_bytes_max);
    const allocator = parse_arena.allocator();
    // `validate` fails only when out of memory: its scanner's stack holds one
    // bit per level of nesting, at most the body's length in bits, and is
    // freed in place, as the arena's last allocation.
    const json_valid = std.json.validate(allocator, body) catch unreachable;
    if (!json_valid) return .{ .refused = .{ .code = .parse_error, .id = null } };
    const raw = std.json.parseFromSliceLeaky(Raw, allocator, body, body_options) catch |cause| {
        switch (cause) {
            // A string's copy grows in place, as the last allocation, to
            // about 1.5 times its length, so a body-long one fits the parse
            // buffer, twice the body.
            error.OutOfMemory => unreachable,
            else => return .{ .refused = .{ .code = .invalid_request, .id = null } },
        }
    };
    return raw.envelope();
}

/// The parse buffer of the tests, the size of a request thread's.
var test_buffer: [api.limits.parse_bytes_max]u8 = undefined;

fn expect_message(json: []const u8) !Envelope {
    const buffer = &test_buffer;
    var parse_arena: std.heap.FixedBufferAllocator = .init(buffer);
    return switch (parse(json, &parse_arena)) {
        .message => |envelope| envelope,
        .refused => |refused| {
            std.debug.print("refused {t}: {s}\n", .{ refused.code, json });
            return error.TestUnexpectedResult;
        },
    };
}

fn expect_refused(json: []const u8, code: protocol.ErrorCode, id: ?Id) !void {
    const buffer = &test_buffer;
    var parse_arena: std.heap.FixedBufferAllocator = .init(buffer);
    const refused = switch (parse(json, &parse_arena)) {
        .refused => |refused| refused,
        .message => {
            std.debug.print("not refused: {s}\n", .{json});
            return error.TestUnexpectedResult;
        },
    };
    std.testing.expectEqual(code, refused.code) catch |failure| {
        std.debug.print("case: {s}\n", .{json});
        return failure;
    };
    try std.testing.expectEqualDeep(id, refused.id);
}

const meta_json =
    \\"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28",
    \\"io.modelcontextprotocol/clientCapabilities":{},
    \\"io.modelcontextprotocol/clientInfo":{"name":"claude-code","version":"2.1.330"}}
;

test "a request is read with its ID, method, version and tool name" {
    const call = try expect_message(
        \\{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"get_level",
        \\"arguments":{"parent":"TL-1"},
    ++ meta_json ++ "}}");
    try std.testing.expectEqualDeep(@as(?Id, .{ .integer = 7 }), call.id);
    try std.testing.expectEqualStrings("tools/call", call.method);
    try std.testing.expectEqualStrings("2026-07-28", call.protocol_version);
    try std.testing.expectEqualStrings("get_level", call.tool_name.?);

    const list = try expect_message(
        \\{"params":{
    ++ meta_json ++
        \\},"method":"tools/list","id":"a\"1","jsonrpc":"2.0","extra":[1]}
    );
    try std.testing.expectEqualDeep(@as(?Id, .{ .string = "a\"1" }), list.id);
    try std.testing.expectEqualStrings("tools/list", list.method);
    try std.testing.expectEqual(null, list.tool_name);
}

test "a message with no ID is a notification" {
    const notification = try expect_message(
        \\{"jsonrpc":"2.0","method":"notifications/cancelled","params":{
    ++ meta_json ++ "}}");
    try std.testing.expectEqual(null, notification.id);
    try std.testing.expectEqualStrings("notifications/cancelled", notification.method);
}

test "a body that is not JSON is a parse error with no ID" {
    for ([_][]const u8{ "", "{", "{\"jsonrpc\":\"2.0\",}", "[1,2", "nul" }) |json| {
        try expect_refused(json, .parse_error, null);
    }
}

// Not one request object: a batch, another JSON value, a missing or
// mistyped `jsonrpc`, `id` or `method`, or a repeated member. The ID is given
// back when it could be read.
test "a body that is not one JSON-RPC request is an invalid request" {
    const v2 = "\"jsonrpc\":\"2.0\",";
    const list = "\"method\":\"tools/list\"";
    const tail = ",\"params\":{" ++ meta_json ++ "}}";
    const Case = struct { json: []const u8, id: ?Id };
    const cases = [_]Case{
        .{ .json = "[{" ++ v2 ++ "\"id\":1," ++ list ++ tail ++ "]", .id = null },
        .{ .json = "\"tools/list\"", .id = null },
        .{ .json = "7", .id = null },
        .{ .json = "{\"id\":1," ++ list ++ tail, .id = .{ .integer = 1 } },
        .{ .json = "{\"jsonrpc\":\"1.0\",\"id\":\"x\"," ++ list ++ tail, .id = .{ .string = "x" } },
        .{ .json = "{\"jsonrpc\":2,\"id\":1," ++ list ++ tail, .id = .{ .integer = 1 } },
        .{ .json = "{" ++ v2 ++ "\"id\":1" ++ tail, .id = .{ .integer = 1 } },
        .{ .json = "{" ++ v2 ++ "\"id\":1,\"method\":7" ++ tail, .id = .{ .integer = 1 } },
        .{ .json = "{" ++ v2 ++ "\"id\":null," ++ list ++ tail, .id = null },
        .{ .json = "{" ++ v2 ++ "\"id\":1.5," ++ list ++ tail, .id = null },
        .{ .json = "{" ++ v2 ++ "\"id\":true," ++ list ++ tail, .id = null },
        .{ .json = "{" ++ v2 ++ "\"id\":{}," ++ list ++ tail, .id = null },
        .{ .json = "{" ++ v2 ++ "\"id\":1,\"id\":2," ++ list ++ tail, .id = null },
        .{
            .json = "{" ++ v2 ++ "\"id\":1," ++ list ++
                ",\"params\":{\"name\":\"a\",\"name\":\"b\"}}",
            .id = null,
        },
    };
    for (cases) |case| try expect_refused(case.json, .invalid_request, case.id);
}

// The server needs the version and the client's capabilities in every
// request's `params._meta`; without them, the params are invalid.
test "a request without its _meta keys has invalid params" {
    const head = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\"";
    const version = "\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"";
    const capabilities = "\"io.modelcontextprotocol/clientCapabilities\":{}";
    const cases = [_][]const u8{
        head ++ "}",
        head ++ ",\"params\":{}}",
        head ++ ",\"params\":[]}",
        head ++ ",\"params\":{\"_meta\":7}}",
        head ++ ",\"params\":{\"_meta\":{" ++ version ++ "}}}",
        head ++ ",\"params\":{\"_meta\":{" ++ capabilities ++ "}}}",
        head ++ ",\"params\":{\"_meta\":{" ++ capabilities ++
            ",\"io.modelcontextprotocol/protocolVersion\":20260728}}}",
        head ++ ",\"params\":{\"_meta\":{" ++ version ++
            ",\"io.modelcontextprotocol/clientCapabilities\":null}}}",
    };
    for (cases) |json| try expect_refused(json, .invalid_params, .{ .integer = 3 });
}

test "a tool name that is not a string is no tool name" {
    const call = try expect_message(
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":7,
    ++ meta_json ++ "}}");
    try std.testing.expectEqual(null, call.tool_name);
}

// The worst case for the parse buffer: a body at its limit whose method is
// one escaped string as long as the body, so all of it is copied.
test "a body at the size limit parses within the parse buffer" {
    const json_head = "{\"jsonrpc\":\"2.0\",\"id\":1,\"params\":{" ++ meta_json ++
        "},\"method\":\"\\n";
    const json_tail = "\"}";
    var body: [api.limits.body_bytes_max]u8 = @splat('a');
    @memcpy(body[0..json_head.len], json_head);
    @memcpy(body[body.len - json_tail.len ..], json_tail);
    const message = try expect_message(&body);
    // The `\n` is one byte once decoded.
    const method_bytes = body.len - json_head.len - json_tail.len + 1;
    try std.testing.expectEqual(method_bytes, message.method.len);
    try std.testing.expectEqual('\n', message.method[0]);
}
