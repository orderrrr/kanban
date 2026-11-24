//! The transport, end to end through `api.request.handle` with the MCP hook:
//! the API's checks before MCP, each header check, each JSON-RPC error a
//! body can get, and the statuses they come with.

const std = @import("std");
const tools = @import("tools.zig");
const test_mcp = @import("test_mcp.zig");

/// A `tools/list` request's headers and body, as a client sends them.
const list_headers = test_mcp.request_headers("tools/list", test_mcp.version);
const list_body = test_mcp.request_body("tools/list", test_mcp.version);

// The checks every API request passes come first, and answer with no body:
// a foreign Host or Origin, a body that is not JSON, one over 64 KiB, and a
// method other than POST.
test "the API's checks refuse a request before MCP reads it" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    const json = "Content-Type: application/json\r\n";
    const length = "Content-Length: " ++ std.fmt.comptimePrint("{d}", .{list_body.len}) ++ "\r\n";
    const host = test_mcp.host;
    const Case = struct { status: u16, request: []const u8 };
    const cases = [_]Case{
        .{
            .status = 403,
            .request = "POST /mcp HTTP/1.1\r\nHost: evil.example:4180\r\n" ++ json ++
                list_headers ++ length ++ "\r\n" ++ list_body,
        },
        .{
            .status = 403,
            .request = "POST /mcp HTTP/1.1\r\n" ++ host ++ "Origin: http://evil.example\r\n" ++
                json ++ list_headers ++ length ++ "\r\n" ++ list_body,
        },
        .{
            .status = 400,
            .request = "POST /mcp HTTP/1.1\r\n" ++ host ++ "Content-Type: text/plain\r\n" ++
                list_headers ++ length ++ "\r\n" ++ list_body,
        },
        .{
            .status = 400,
            .request = "POST /mcp HTTP/1.1\r\n" ++ host ++ list_headers ++ length ++ "\r\n" ++
                list_body,
        },
        .{
            .status = 413,
            .request = "POST /mcp HTTP/1.1\r\n" ++ host ++ json ++ list_headers ++
                "Content-Length: 65537\r\n\r\n",
        },
        .{ .status = 405, .request = "GET /mcp HTTP/1.1\r\n" ++ host ++ "\r\n" },
        .{ .status = 405, .request = "DELETE /mcp HTTP/1.1\r\n" ++ host ++ "\r\n" },
    };
    for (cases) |case| {
        var answer = try board_test.serve(case.request);
        defer answer.deinit();
        std.testing.expectEqual(case.status, answer.status) catch |failure| {
            std.debug.print("request: {s}\n", .{case.request});
            return failure;
        };
        try std.testing.expectEqualStrings("", answer.body);
    }
}

// Header names ignore case, as HTTP's do; the request passes.
test "the MCP headers are read in any case of letters" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    const headers = "mcp-protocol-version: 2026-07-28\r\nMCP-METHOD: tools/list\r\n";
    var answer = try board_test.post(headers, list_body);
    defer answer.deinit();
    const listed = (try answer.result()).get("tools").?.array.items;
    try std.testing.expectEqual(tools.table.len, listed.len);
}

// Each header missing or not the body's is a mismatch (`-32020`); a version
// the server does not speak, in the header and the body alike, is
// unsupported (`-32022`), with the versions in `data`. Each is `400`, with
// the request's ID.
test "each header error is answered with its JSON-RPC error" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    const version = "MCP-Protocol-Version: 2026-07-28\r\n";
    const old_version = "MCP-Protocol-Version: 2025-11-25\r\n";
    const call_name = "Mcp-Method: tools/call\r\nMcp-Name: get_ticket\r\n";
    const call_body = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{" ++
        "\"name\":\"get_level\",\"arguments\":{}," ++
        comptime test_mcp.meta(test_mcp.version) ++ "}}";
    const Case = struct { headers: []const u8, body: []const u8 };
    const mismatches = [_]Case{
        .{ .headers = "Mcp-Method: tools/list\r\n", .body = list_body },
        .{ .headers = old_version ++ "Mcp-Method: tools/list\r\n", .body = list_body },
        .{ .headers = version, .body = list_body },
        .{ .headers = version ++ "Mcp-Method: tools/call\r\n", .body = list_body },
        .{ .headers = version ++ "Mcp-Method: tools/call\r\n", .body = call_body },
        .{ .headers = version ++ call_name, .body = call_body },
    };
    for (mismatches) |case| {
        var answer = try board_test.post(case.headers, case.body);
        defer answer.deinit();
        try std.testing.expectEqual(400, answer.status);
        try std.testing.expectEqual(-32020, try answer.error_code());
        try std.testing.expectEqual(3, answer.json.?.value.object.get("id").?.integer);
    }

    const old_headers = test_mcp.request_headers("tools/list", "2025-11-25");
    const old_body = test_mcp.request_body("tools/list", "2025-11-25");
    var old = try board_test.post(old_headers, old_body);
    defer old.deinit();
    try std.testing.expectEqual(400, old.status);
    try std.testing.expectEqual(-32022, try old.error_code());
    const data = old.json.?.value.object.get("error").?.object.get("data").?.object;
    try std.testing.expectEqualStrings("2026-07-28", data.get("supported").?.array.items[0].string);
    try std.testing.expectEqualStrings("2025-11-25", data.get("requested").?.string);
}

// A body that is not JSON, not one request, or without its `_meta`: each
// `400` with its JSON-RPC error, and the ID when it could be read.
test "each body error is answered with its JSON-RPC error" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    const Case = struct { body: []const u8, code: i64, id: ?i64 };
    const cases = [_]Case{
        .{ .body = "{\"jsonrpc\":", .code = -32700, .id = null },
        .{ .body = "[" ++ list_body ++ "]", .code = -32600, .id = null },
        .{
            .body = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\"}",
            .code = -32602,
            .id = 3,
        },
    };
    for (cases) |case| {
        var answer = try board_test.post(list_headers, case.body);
        defer answer.deinit();
        try std.testing.expectEqual(400, answer.status);
        try std.testing.expectEqual(case.code, try answer.error_code());
        const id = answer.json.?.value.object.get("id").?;
        if (case.id) |expected| {
            try std.testing.expectEqual(expected, id.integer);
        } else {
            try std.testing.expectEqual(.null, std.meta.activeTag(id));
        }
    }
}
