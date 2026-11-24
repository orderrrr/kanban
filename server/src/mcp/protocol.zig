//! The MCP revision the server speaks, its name, and the JSON-RPC errors it
//! answers with, each with its HTTP status.

const std = @import("std");
const build_options = @import("build_options");

/// The one MCP revision the server speaks: it needs no handshake, session or
/// `ping`, so it serves one revision only, and refuses another with
/// `unsupported_version`.
pub const version = "2026-07-28";
/// The server's name in every result's `serverInfo`.
pub const server_name = "kanban";
/// The server's version in every result's `serverInfo`: the one in
/// `build.zig.zon`.
pub const server_version: []const u8 = build_options.version;

/// The JSON-RPC errors the server answers with, by their codes. The server
/// needs no client capability, so it never sends `-32021`.
pub const ErrorCode = enum(i32) {
    /// The body is not JSON.
    parse_error = -32700,
    /// The body is JSON but not one JSON-RPC request or notification.
    invalid_request = -32600,
    /// A method the server does not serve.
    method_not_found = -32601,
    /// A method's params are wrong, or a tool is unknown.
    invalid_params = -32602,
    /// The server's own fault.
    internal_error = -32603,
    /// An MCP header is missing or does not match the body.
    header_mismatch = -32020,
    /// A protocol version the server does not speak.
    unsupported_version = -32022,

    /// The error's message: JSON-RPC 2.0's own words for its codes.
    pub fn message(code: ErrorCode) []const u8 {
        const text = switch (code) {
            .parse_error => "Parse error",
            .invalid_request => "Invalid Request",
            .method_not_found => "Method not found",
            .invalid_params => "Invalid params",
            .internal_error => "Internal error",
            .header_mismatch => "Header mismatch",
            .unsupported_version => "Unsupported protocol version",
        };
        std.debug.assert(text.len >= 1);
        return text;
    }

    /// The HTTP status an answer with this error has.
    pub fn status(code: ErrorCode) std.http.Status {
        return switch (code) {
            .parse_error,
            .invalid_request,
            .invalid_params,
            .header_mismatch,
            .unsupported_version,
            => .bad_request,
            .method_not_found => .not_found,
            .internal_error => .internal_server_error,
        };
    }
};

/// Writes the members of `server/discover`'s result, inside the open result:
/// the one version spoken, the tools capability (no options: the tool list
/// never changes while the server runs), and how long the client may keep it.
pub fn discover_write(json: *std.json.Stringify) std.json.Stringify.Error!void {
    // Inside the result, inside the message.
    std.debug.assert(json.indent_level >= 2);
    const indent_level = json.indent_level;
    try json.objectField("supportedVersions");
    try json.write([_][]const u8{version});
    try json.objectField("capabilities");
    try json.beginObject();
    try json.objectField("tools");
    try json.beginObject();
    try json.endObject();
    try json.endObject();
    try cache_write(json);
    std.debug.assert(json.indent_level == indent_level);
}

/// Writes how long a client may keep a `server/discover` or `tools/list`
/// result: not at all (`ttlMs: 0`), so a new binary's tools show at once, and
/// the same for every client (`public`), as there is no login.
pub fn cache_write(json: *std.json.Stringify) std.json.Stringify.Error!void {
    // Inside the result, inside the message.
    std.debug.assert(json.indent_level >= 2);
    const indent_level = json.indent_level;
    try json.objectField("ttlMs");
    try json.write(@as(u32, 0));
    try json.objectField("cacheScope");
    try json.write("public");
    std.debug.assert(json.indent_level == indent_level);
}

comptime {
    // The revision is a date, `YYYY-MM-DD`, as the spec names revisions.
    std.debug.assert(version.len == "YYYY-MM-DD".len);
    for (version, 0..) |character, index| {
        switch (index) {
            4, 7 => std.debug.assert(character == '-'),
            else => std.debug.assert(std.ascii.isDigit(character)),
        }
    }
    // The build's version is a semantic version, as `build.zig.zon` needs.
    _ = std.SemanticVersion.parse(server_version) catch unreachable;
    // Every error is a client error (4xx), except the server's own fault (5xx).
    for (std.enums.values(ErrorCode)) |code| {
        const status_code = @backingInt(code.status());
        std.debug.assert(status_code >= 400);
        if (code == .internal_error) {
            std.debug.assert(status_code >= 500);
        } else {
            std.debug.assert(status_code < 500);
        }
    }
}

// Each error's code and status, written out from the MCP spec (2026-07-28)
// and JSON-RPC 2.0, not from the code's own switch.
test "each JSON-RPC error has its code and its HTTP status" {
    const Case = struct { code: ErrorCode, code_value: i32, status: std.http.Status };
    const cases = [_]Case{
        .{ .code = .parse_error, .code_value = -32700, .status = .bad_request },
        .{ .code = .invalid_request, .code_value = -32600, .status = .bad_request },
        .{ .code = .method_not_found, .code_value = -32601, .status = .not_found },
        .{ .code = .invalid_params, .code_value = -32602, .status = .bad_request },
        .{ .code = .internal_error, .code_value = -32603, .status = .internal_server_error },
        .{ .code = .header_mismatch, .code_value = -32020, .status = .bad_request },
        .{ .code = .unsupported_version, .code_value = -32022, .status = .bad_request },
    };
    try std.testing.expectEqual(std.enums.values(ErrorCode).len, cases.len);
    for (cases) |case| {
        try std.testing.expectEqual(case.code_value, @backingInt(case.code));
        try std.testing.expectEqual(case.status, case.code.status());
    }
}

test "the server is kanban at the pinned revision" {
    try std.testing.expectEqualStrings("2026-07-28", version);
    try std.testing.expectEqualStrings("kanban", server_name);
}

// Each code's message, from JSON-RPC 2.0 and the MCP spec.
test "each error has its message" {
    const Case = struct { code: ErrorCode, message: []const u8 };
    const cases = [_]Case{
        .{ .code = .parse_error, .message = "Parse error" },
        .{ .code = .invalid_request, .message = "Invalid Request" },
        .{ .code = .method_not_found, .message = "Method not found" },
        .{ .code = .invalid_params, .message = "Invalid params" },
        .{ .code = .internal_error, .message = "Internal error" },
        .{ .code = .header_mismatch, .message = "Header mismatch" },
        .{ .code = .unsupported_version, .message = "Unsupported protocol version" },
    };
    try std.testing.expectEqual(std.enums.values(ErrorCode).len, cases.len);
    for (cases) |case| try std.testing.expectEqualStrings(case.message, case.code.message());
}

/// The discover members, inside a result inside a message, as they are
/// written.
fn test_discover_json(json: *std.json.Stringify) std.json.Stringify.Error!void {
    try json.beginObject();
    try json.objectField("result");
    try json.beginObject();
    try discover_write(json);
    try json.endObject();
    try json.endObject();
}

// The members of `server/discover`'s result, from the spec: the one version,
// the tools capability with no options, and a cache time of 0, the same for
// every client.
test "server/discover gives the version, the tools and no cache time" {
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    // The answers' options (`api.answer.options`), written out, as this file
    // does not import the API.
    var json: std.json.Stringify = .{ .writer = &writer, .options = .{
        .whitespace = .minified,
        .emit_null_optional_fields = true,
        .emit_strings_as_arrays = false,
        .escape_unicode = false,
        .emit_nonportable_numbers_as_strings = false,
    } };
    try test_discover_json(&json);
    try std.testing.expectEqualStrings(
        "{\"result\":{\"supportedVersions\":[\"2026-07-28\"]," ++
            "\"capabilities\":{\"tools\":{}},\"ttlMs\":0,\"cacheScope\":\"public\"}}",
        writer.buffered(),
    );
}
