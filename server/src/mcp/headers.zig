//! The MCP headers checked against the message they come with: the client
//! must say in its headers what its body says, so a proxy can route on them.

const std = @import("std");
const api = @import("api");
const protocol = @import("protocol.zig");
const Envelope = @import("Envelope.zig");

/// Why a request's headers are refused.
pub const Mismatch = union(enum) {
    /// A header is missing, or is not what the body says (`-32020`).
    header_mismatch,
    /// Header and body agree on a version the server does not speak, given
    /// back as the error's `requested` (`-32022`). It is the body's text, so
    /// it lives as long as the parsed body does.
    unsupported_version: []const u8,

    /// The JSON-RPC error a mismatch is answered with.
    pub fn code(mismatch: *const Mismatch) protocol.ErrorCode {
        switch (mismatch.*) {
            .header_mismatch => return .header_mismatch,
            .unsupported_version => |requested| {
                std.debug.assert(requested.len >= 1);
                std.debug.assert(!std.mem.eql(u8, requested, protocol.version));
                return .unsupported_version;
            },
        }
    }
};

/// Checks `headers` against `envelope`, in order: `MCP-Protocol-Version` is
/// there and equals the body's version, which the server speaks; `Mcp-Method`
/// is there and equals the method; for `tools/call` with a tool name in the
/// body, `Mcp-Name` is there and equals it. A `tools/call` with no tool name
/// is left for the call itself to refuse (`-32602`), as the body, not the
/// header, is wrong. Null when every check passes. Values are compared
/// exactly; an `Mcp-Name` in the spec's encoded form is not decoded, as every
/// tool's name is plain ASCII.
pub fn check(headers: *const api.McpCall.Headers, envelope: *const Envelope) ?Mismatch {
    std.debug.assert(envelope.method.len >= 1);
    const version = check_text(&headers.protocol_version) orelse return .header_mismatch;
    if (!std.mem.eql(u8, version, envelope.protocol_version)) return .header_mismatch;
    if (!std.mem.eql(u8, version, protocol.version)) {
        std.debug.assert(version.len >= 1);
        return .{ .unsupported_version = envelope.protocol_version };
    }
    const method = check_text(&headers.method) orelse return .header_mismatch;
    if (!std.mem.eql(u8, method, envelope.method)) return .header_mismatch;
    if (std.mem.eql(u8, envelope.method, "tools/call")) {
        if (envelope.tool_name) |tool_name| {
            const name = check_text(&headers.name) orelse return .header_mismatch;
            if (!std.mem.eql(u8, name, tool_name)) return .header_mismatch;
        }
    }
    std.debug.assert(std.mem.eql(u8, envelope.protocol_version, protocol.version));
    return null;
}

/// The header's text, or null when it was not sent.
fn check_text(value: *const ?api.McpCall.Value) ?[]const u8 {
    const given = if (value.*) |*given| given else return null;
    const text = given.text();
    std.debug.assert(text.len <= api.McpCall.value_bytes_max);
    return text;
}

/// The headers a test's request sends, each null when missing.
const TestHeaders = struct { version: ?[]const u8, method: ?[]const u8, name: ?[]const u8 };

/// `given` as the API copies them.
fn test_headers(given: TestHeaders) api.McpCall.Headers {
    var headers: api.McpCall.Headers = .{};
    // `set` fails only above `value_bytes_max` (128) bytes; every test text
    // is shorter.
    if (given.version) |text| {
        headers.protocol_version = .{};
        headers.protocol_version.?.set(text) catch unreachable;
    }
    if (given.method) |text| {
        headers.method = .{};
        headers.method.?.set(text) catch unreachable;
    }
    if (given.name) |text| {
        headers.name = .{};
        headers.name.?.set(text) catch unreachable;
    }
    return headers;
}

const call: Envelope = .{
    .id = .{ .integer = 1 },
    .method = "tools/call",
    .protocol_version = "2026-07-28",
    .tool_name = "get_level",
};

test "headers that match the message pass" {
    const headers = test_headers(.{
        .version = "2026-07-28",
        .method = "tools/call",
        .name = "get_level",
    });
    try std.testing.expectEqual(null, check(&headers, &call));
    // `Mcp-Name` is needed for `tools/call` only.
    var list = call;
    list.method = "tools/list";
    list.tool_name = null;
    const list_headers = test_headers(.{
        .version = "2026-07-28",
        .method = "tools/list",
        .name = null,
    });
    try std.testing.expectEqual(null, check(&list_headers, &list));
    // A call with no tool name in its body is the call's to refuse.
    var unnamed = call;
    unnamed.tool_name = null;
    try std.testing.expectEqual(null, check(&headers, &unnamed));
}

// Each header missing, or not the body's (values are compared exactly, so
// another case of letters is another value).
test "a missing or unequal header is a header mismatch" {
    const version = "2026-07-28";
    const cases = [_]api.McpCall.Headers{
        test_headers(.{ .version = null, .method = "tools/call", .name = "get_level" }),
        test_headers(.{ .version = version, .method = null, .name = "get_level" }),
        test_headers(.{ .version = version, .method = "tools/call", .name = null }),
        test_headers(.{ .version = version, .method = "tools/list", .name = "get_level" }),
        test_headers(.{ .version = version, .method = "Tools/Call", .name = "get_level" }),
        test_headers(.{ .version = version, .method = "tools/call", .name = "get_ticket" }),
        test_headers(.{ .version = version, .method = "tools/call", .name = "GET_LEVEL" }),
        // A header version that is not the body's, supported or not.
        test_headers(.{ .version = "2025-11-25", .method = "tools/call", .name = "get_level" }),
    };
    for (&cases) |*headers| {
        const mismatch = check(headers, &call).?;
        try std.testing.expectEqual(Mismatch.header_mismatch, mismatch);
        try std.testing.expectEqual(.header_mismatch, mismatch.code());
    }
    // The body's version is not the header's, or there is no header: the
    // mismatch comes before the version's support.
    var old = call;
    old.protocol_version = "2025-11-25";
    const header_cases = [_]api.McpCall.Headers{
        test_headers(.{ .version = version, .method = "tools/call", .name = "get_level" }),
        test_headers(.{ .version = null, .method = "tools/call", .name = "get_level" }),
    };
    for (&header_cases) |*headers| {
        try std.testing.expectEqual(Mismatch.header_mismatch, check(headers, &old).?);
    }
}

test "another version, in the header and the body alike, is unsupported" {
    var old = call;
    old.protocol_version = "2025-11-25";
    const headers = test_headers(.{
        .version = "2025-11-25",
        .method = "tools/call",
        .name = "get_level",
    });
    const mismatch = check(&headers, &old).?;
    try std.testing.expectEqualStrings("2025-11-25", mismatch.unsupported_version);
    try std.testing.expectEqual(.unsupported_version, mismatch.code());
}
