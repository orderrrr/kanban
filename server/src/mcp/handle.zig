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
    if (!std.mem.eql(u8, envelope.method, "tools/call")) {
        const failure: reply.Failure = .{ .id = id, .problem = .{ .refused = .method_not_found } };
        return handle_error(call.request, &failure);
    }
    // A call that names no tool, or one the server does not have, has bad
    // params.
    const unknown: reply.Failure = .{ .id = id, .problem = .{ .refused = .invalid_params } };
    const name = envelope.tool_name orelse return handle_error(call.request, &unknown);
    const tool = tools.find(name) orelse return handle_error(call.request, &unknown);
    const tool_call = tool.call orelse return handle_error(call.request, &unknown);
    const outcome = tool_call(call, &parse_arena) catch |fault| {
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
