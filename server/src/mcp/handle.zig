//! The MCP server's answer to one `POST /mcp`: the hook `api.Site.mcp` calls
//! after the API's checks. It reads the message and checks its headers, then
//! answers it, every fault included.

const std = @import("std");
const api = @import("api");
const log = @import("log");
const Envelope = @import("Envelope.zig");
const headers = @import("headers.zig");
const reply = @import("reply.zig");
const tools = @import("tools.zig");
const protocol = @import("protocol.zig");

/// Answers the message in `call`'s body. It fails only when the client left.
pub fn handle(call: *const api.McpCall) error{WriteFailed}!void {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    // The body is copied out of the parse buffer before this runs, so the
    // buffer is free for the message's strings.
    var parse_arena: std.heap.FixedBufferAllocator = .init(&call.worker.parse_buffer);
    const envelope = switch (Envelope.parse(call.body, &parse_arena)) {
        .message => |message| message,
        .refused => |refused| {
            const failure: reply.Failure = .{
                .id = refused.id,
                .problem = .{ .refused = refused.code },
            };
            return handle_error(call.request, &failure);
        },
    };
    if (headers.check(call.headers, &envelope)) |mismatch| {
        const failure: reply.Failure = .{ .id = envelope.id, .problem = .{ .mismatch = mismatch } };
        return handle_error(call.request, &failure);
    }
    // A notification gets no answer of its own.
    const id = envelope.id orelse return handle_accepted(call.request);
    const method = std.meta.stringToEnum(Method, envelope.method) orelse {
        const failure: reply.Failure = .{ .id = id, .problem = .{ .refused = .method_not_found } };
        return handle_error(call.request, &failure);
    };
    switch (method) {
        .@"server/discover" => return handle_result(call.request, &id, protocol.discover_write),
        .@"tools/list" => return handle_result(call.request, &id, tools.list_write),
        .@"tools/call" => {},
    }
    // A call that names no tool, or one the server does not have, has bad
    // params.
    const unknown: reply.Failure = .{ .id = id, .problem = .{ .refused = .invalid_params } };
    const name = envelope.tool_name orelse return handle_error(call.request, &unknown);
    const tool = tools.find(name) orelse return handle_error(call.request, &unknown);
    const outcome = tool.call(call, &parse_arena) catch |fault| {
        log.Logger.err("MCP tool {s} failed: {t}", .{ tool.name, fault }, @src());
        const failure: reply.Failure = .{ .id = id, .problem = .{ .refused = .internal_error } };
        return handle_error(call.request, &failure);
    };
    var answer: reply.Answer = undefined;
    try answer.start_result(call.request);
    try reply.result_begin(&answer.json, &id);
    try outcome.write(&answer.json);
    try reply.result_end(&answer.json);
    try answer.finish();
}

/// The methods the server serves; any other is not found (`initialize` and
/// `ping` are gone in this revision).
const Method = enum { @"server/discover", @"tools/list", @"tools/call" };

/// Answers request `id` with a result whose members `write` writes.
fn handle_result(
    request: *std.http.Server.Request,
    id: *const Envelope.Id,
    comptime write: fn (*reply.Json) reply.Json.Error!void,
) error{WriteFailed}!void {
    var answer: reply.Answer = undefined;
    try answer.start_result(request);
    try reply.result_begin(&answer.json, id);
    // Inside the result, inside the message, before and after the members.
    std.debug.assert(answer.json.indent_level == 2);
    try write(&answer.json);
    std.debug.assert(answer.json.indent_level == 2);
    try reply.result_end(&answer.json);
    try answer.finish();
}

/// Answers `failure` with its status.
fn handle_error(
    request: *std.http.Server.Request,
    failure: *const reply.Failure,
) error{WriteFailed}!void {
    var answer: reply.Answer = undefined;
    try answer.start_error(request, failure);
    try failure.write(&answer.json);
    try answer.finish();
}

/// Answers a notification: `202` and no body.
fn handle_accepted(request: *std.http.Server.Request) error{WriteFailed}!void {
    const head = api.respond.options(.accepted, .length, &api.respond.headers_empty);
    request.respond("", head) catch |cause| switch (cause) {
        error.WriteFailed => return error.WriteFailed,
        // The API met or refused the expectation before the hook ran.
        error.HttpExpectationFailed => unreachable,
    };
}

const test_mcp = @import("test_mcp.zig");

/// The `_meta` every request carries.
const test_meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"," ++
    "\"io.modelcontextprotocol/clientCapabilities\":{}}";

/// The headers of a request with no tool, for `method`.
fn test_headers(comptime method: []const u8) []const u8 {
    return "MCP-Protocol-Version: 2026-07-28\r\nMcp-Method: " ++ method ++ "\r\n";
}

/// The body of a request with ID 5 for `method`, with no params but `_meta`.
fn test_body(comptime method: []const u8) []const u8 {
    return "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"" ++ method ++ "\",\"params\":{" ++
        test_meta ++ "}}";
}

// The methods a client discovers the server and its tools with.
test "server/discover and tools/list give the server and its tools" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    const discover_method = "server/discover";
    var discover = try board_test.post(test_headers(discover_method), test_body(discover_method));
    defer discover.deinit();
    const discovered = try discover.result();
    try std.testing.expectEqualStrings("complete", discovered.get("resultType").?.string);
    const versions = discovered.get("supportedVersions").?.array.items;
    try std.testing.expectEqualStrings("2026-07-28", versions[0].string);
    try std.testing.expectEqual(5, discover.json.?.value.object.get("id").?.integer);

    var list = try board_test.post(test_headers("tools/list"), test_body("tools/list"));
    defer list.deinit();
    const listed = try list.result();
    try std.testing.expectEqual(12, listed.get("tools").?.array.items.len);
    try std.testing.expectEqual(0, listed.get("ttlMs").?.integer);
}

// A notification has no ID: it gets `202` and no body.
test "a notification is accepted with no answer" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    const body = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{" ++
        test_meta ++ "}}";
    var answer = try board_test.post(test_headers("notifications/cancelled"), body);
    defer answer.deinit();
    try std.testing.expectEqual(202, answer.status);
    try std.testing.expectEqualStrings("", answer.body);
}

// Methods the server does not serve, `initialize` and `ping` included (gone
// in this revision), are not found; a call to a tool it does not have, or to
// none, has bad params.
test "an unknown method is not found, and an unknown tool is bad params" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    inline for (.{ "initialize", "ping", "resources/list" }) |method| {
        var answer = try board_test.post(test_headers(method), test_body(method));
        defer answer.deinit();
        try std.testing.expectEqual(404, answer.status);
        try std.testing.expectEqual(-32601, try answer.error_code());
        try std.testing.expectEqual(5, answer.json.?.value.object.get("id").?.integer);
    }
    var unknown = try board_test.call("delete_board", "{}");
    defer unknown.deinit();
    try std.testing.expectEqual(400, unknown.status);
    try std.testing.expectEqual(-32602, try unknown.error_code());

    var unnamed = try board_test.post(test_headers("tools/call"), test_body("tools/call"));
    defer unnamed.deinit();
    try std.testing.expectEqual(400, unnamed.status);
    try std.testing.expectEqual(-32602, try unnamed.error_code());
}

// A store that fails (here, counts damaged on purpose) is the server's
// fault: `500` with `-32603`, which is logged.
test "a store fault is an internal error" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_comment(1, "First");
    try board_test.store.writer.database.exec("UPDATE ticket SET comment_count = 0");
    var answer = try board_test.call("remove_comment", "{\"id\":\"C-1\"}");
    defer answer.deinit();
    try std.testing.expectEqual(500, answer.status);
    try std.testing.expectEqual(-32603, try answer.error_code());
}
