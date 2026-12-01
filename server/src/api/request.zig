//! One request, from its head to its answer: the checks every request
//! passes, its route, its body, and the answer, written as the request
//! thread's only output. Every answer closes the connection. An events
//! request is the one not answered here: after the checks, its socket goes to
//! the stream pool, which writes the stream.

const std = @import("std");
const board = @import("board");
const log = @import("log");
const store = @import("store");
const checks = @import("checks.zig");
const limits = @import("limits.zig");
const status = @import("status.zig");
const Route = @import("route.zig").Route;
const Query = @import("Query.zig");
const routes = @import("routes.zig");
const respond = @import("respond.zig");
const Worker = @import("Worker.zig");
const Changes = @import("Changes.zig");
const Streams = @import("Streams.zig");
const Site = @import("Site.zig");
const McpCall = @import("McpCall.zig");
const web = @import("web.zig");

const Stream = std.Io.net.Stream;

/// The longest refused answer's body, `{"code":"..."}` with the longest code.
const code_json_bytes_max: u32 = longest: {
    var code_bytes_max: u32 = 0;
    for (board.refusal.order) |refusal| {
        code_bytes_max = @max(code_bytes_max, board.refusal.code(refusal).len);
    }
    break :longest "{\"code\":\"\"}".len + code_bytes_max;
};

/// How a request ended: answered on its connection, which the caller then
/// finishes and closes, or handed to the stream pool, which now owns the
/// socket (`GET /api/events`).
pub const Ending = enum { answered, handed_off };

/// What one request is served with: the server's site and shared changes,
/// and the request thread's own reader, memory and connection.
pub const Served = struct {
    // Shared by every request thread.
    /// The port and the web build.
    site: *const Site,
    /// The writer's turns, and the event streams.
    changes: *Changes,
    // The request thread's own.
    reader: *store.Connection,
    worker: *Worker,
    /// The connection's socket, which only an events request hands over.
    stream: Stream,
};

/// Serves the one request on `in`, answering on `out`, with what `served`
/// gives. It never fails: a fault is answered, or logged when it cannot be.
pub fn handle(served: *const Served, in: *std.Io.Reader, out: *std.Io.Writer) Ending {
    std.debug.assert(served.site.port >= 1);
    std.debug.assert(served.stream.socket.handle >= 0);
    std.debug.assert(in.buffer.len >= 1);
    var server: std.http.Server = .init(in, out);
    var request = server.receiveHead() catch |cause| switch (cause) {
        // The client left, or its time ran out: no one to answer.
        error.HttpConnectionClosing, error.HttpRequestTruncated, error.ReadFailed => {
            return .answered;
        },
        error.HttpHeadersOversize, error.HttpHeadersInvalid => {
            handle_head_refuse(out);
            return .answered;
        },
    };
    const ending = handle_route(served, &request) catch |cause| {
        handle_fail(&request, cause);
        return .answered;
    };
    // Only an events request, a `GET`, hands its socket over.
    if (ending == .handed_off) std.debug.assert(request.head.method == .GET);
    return ending;
}

const Error = routes.RouteError;

/// The checks every request passes, in order, then its body and its route.
/// Strings in the head are valid only until the body is read, so everything
/// that reads them comes first.
fn handle_route(served: *const Served, request: *std.http.Server.Request) Error!Ending {
    const headers = try HandleRouteHeaders.read(request);
    try checks.host(headers.host, served.site.port);
    try checks.origin(headers.origin, served.site.port);
    const target = try handle_route_target_copy(request.head.target, &served.worker.target_buffer);
    const parsed = try Route.parse(request.head.method, target);
    try checks.content_type(request.head.method, request.head.content_type);
    // Copied now, as reading the body reuses the head's buffer; only `/mcp`
    // reads them, so no other route is refused for them.
    var mcp_headers: McpCall.Headers = .{};
    if (parsed.route == .mcp) try mcp_headers.read(request);
    const body = try handle_route_body_read(served.worker, request);
    std.debug.assert(target.len <= limits.target_bytes_max);
    std.debug.assert(body.len <= limits.body_bytes_max);
    const query = &parsed.query;
    switch (parsed.route) {
        .events => return handle_route_events(served.changes, request, query, served.stream),
        .web => |path| try web.serve(served.site, served.worker, request, path),
        .mcp => try handle_route_mcp(served.site, query, &.{
            .request = request,
            .headers = &mcp_headers,
            .body = body,
            .changes = served.changes,
            .reader = served.reader,
            .worker = served.worker,
            .search_row_count_max = served.site.search_row_count_max,
        }),
        else => try handle_route_api(served, request, &parsed.route, query, body),
    }
    return .answered;
}

/// Serves an `/api` route other than `/api/events`, once `handle_route` has
/// checked the request and read its body.
fn handle_route_api(
    served: *const Served,
    request: *std.http.Server.Request,
    route: *const Route,
    query: *const Query,
    body: []const u8,
) Error!void {
    std.debug.assert(body.len <= limits.body_bytes_max);
    std.debug.assert(route.* != .events);
    std.debug.assert(route.* != .web);
    std.debug.assert(route.* != .mcp);
    switch (route.*) {
        .level => |level| {
            try routes.level(served.reader, served.worker, request, query, level.parent);
        },
        .column => |column| {
            try routes.column(served.reader, served.worker, request, query, &column);
        },
        .ticket_get => |id| try routes.ticket_get(served.reader, served.worker, request, query, id),
        .ticket_create => {
            try routes.ticket_create(served.changes, served.worker, request, query, body);
        },
        .ticket_name => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.ticket_name(served.changes, served.worker, request, query, &change);
        },
        .ticket_schedule => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.ticket_schedule(served.changes, served.worker, request, query, &change);
        },
        .ticket_description => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.ticket_description(served.changes, served.worker, request, query, &change);
        },
        .ticket_place => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.ticket_place(served.changes, served.worker, request, query, &change);
        },
        .ticket_colour => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.ticket_colour(served.changes, served.worker, request, query, &change);
        },
        .ticket_remove => |id| try routes.ticket_remove(served.changes, request, query, id),
        .comment_list => |id| {
            try routes.comment_list(served.reader, served.worker, request, query, id);
        },
        .comment_add => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.comment_add(served.changes, served.worker, request, query, &change);
        },
        .comment_remove => |id| try routes.comment_remove(served.changes, request, query, id),
        .search => {
            const row_count_max = served.site.search_row_count_max;
            try routes.search(served.reader, served.worker, request, query, row_count_max);
        },
        .decision_list,
        .decision_get,
        .decision_decide,
        .decision_reopen,
        .decision_ask,
        .decision_record,
        => try handle_route_api_decision(served, request, route, query, body),
        // `handle_route` serves these itself.
        .events, .web, .mcp => unreachable,
    }
}

/// Serves a decision route, for `handle_route_api`.
fn handle_route_api_decision(
    served: *const Served,
    request: *std.http.Server.Request,
    route: *const Route,
    query: *const Query,
    body: []const u8,
) Error!void {
    std.debug.assert(body.len <= limits.body_bytes_max);
    switch (route.*) {
        .decision_list => |list| {
            try routes.decision_list(served.reader, served.worker, request, query, &list);
        },
        .decision_get => |id| {
            try routes.decision_get(served.reader, served.worker, request, query, id);
        },
        .decision_decide => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.decision_decide(served.changes, served.worker, request, query, &change);
        },
        .decision_reopen => |id| {
            try routes.decision_reopen(served.changes, served.worker, request, query, id);
        },
        .decision_ask => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.decision_ask(served.changes, served.worker, request, query, &change);
        },
        .decision_record => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.decision_record(served.changes, served.worker, request, query, &change);
        },
        // `handle_route` serves `.events`, `.web` and `.mcp`; `handle_route_api` the rest.
        .events,
        .web,
        .mcp,
        .level,
        .column,
        .ticket_get,
        .ticket_create,
        .ticket_name,
        .ticket_schedule,
        .ticket_description,
        .ticket_place,
        .ticket_colour,
        .ticket_remove,
        .comment_list,
        .comment_add,
        .comment_remove,
        .search,
        => unreachable,
    }
}

/// `GET /api/events`: hands the socket to the stream pool, which writes the
/// stream's head and every event; this thread writes nothing more. A full
/// pool is `503`, answered here.
fn handle_route_events(
    changes: *Changes,
    request: *const std.http.Server.Request,
    query: *const Query,
    stream: Stream,
) Error!Ending {
    std.debug.assert(stream.socket.handle >= 0);
    // `Route.parse` gives the events route for a `GET` only.
    std.debug.assert(request.head.method == .GET);
    // As on every API route, a query is malformed: no client sends one.
    try query.expect_empty();
    // The socket is the pool's exactly when the request says it was handed
    // off: the caller then neither finishes nor closes it.
    if (changes.streams.offer(stream)) return .handed_off;
    return error.StreamsFull;
}

/// `POST /mcp`: the MCP hook's answer, or `404` on a site with none.
fn handle_route_mcp(site: *const Site, query: *const Query, call: *const McpCall) Error!void {
    // `Route.parse` gives `/mcp` for `POST` only.
    std.debug.assert(call.request.head.method == .POST);
    std.debug.assert(call.body.len <= limits.body_bytes_max);
    // As on every API route, a query is malformed: no client sends one.
    try query.expect_empty();
    const mcp_handle = site.mcp orelse return error.McpNotServed;
    try mcp_handle(call);
}

/// `target` copied into `buffer`, as reading the body reuses the head's
/// buffer. A target too long for any route is `Malformed`.
fn handle_route_target_copy(
    target: []const u8,
    buffer: *[limits.target_bytes_max]u8,
) error{Malformed}![]const u8 {
    if (target.len > buffer.len) return error.Malformed;
    @memcpy(buffer[0..target.len], target);
    const copy = buffer[0..target.len];
    std.debug.assert(copy.len == target.len);
    std.debug.assert(copy.len <= limits.target_bytes_max);
    return copy;
}

/// The headers the checks need, each at most once: a second Host or Origin
/// is `Malformed` (RFC 9112), rather than a guess at which one counts.
const HandleRouteHeaders = struct {
    host: ?[]const u8,
    origin: ?[]const u8,

    fn read(request: *const std.http.Server.Request) error{Malformed}!HandleRouteHeaders {
        var headers: HandleRouteHeaders = .{ .host = null, .origin = null };
        var iterator = request.iterateHeaders();
        while (iterator.next()) |header| {
            std.debug.assert(header.value.len <= limits.head_bytes_max);
            if (std.ascii.eqlIgnoreCase(header.name, "host")) {
                if (headers.host != null) return error.Malformed;
                headers.host = header.value;
            }
            if (std.ascii.eqlIgnoreCase(header.name, "origin")) {
                if (headers.origin != null) return error.Malformed;
                headers.origin = header.value;
            }
        }
        return headers;
    }
};

/// The request's body in the worker's body buffer: empty for a route that
/// takes none. A `POST` or `PUT` says its length or sends chunks; a body over
/// `limits.body_bytes_max` is `BodyTooLarge`, found from the head when it can
/// be, before a byte of it is read.
fn handle_route_body_read(worker: *Worker, request: *std.http.Server.Request) Error![]const u8 {
    switch (request.head.method) {
        .POST, .PUT => {},
        else => {
            if (request.head.transfer_encoding != .none) return error.Malformed;
            if ((request.head.content_length orelse 0) != 0) return error.Malformed;
            // With no body there is nothing to continue to, and the answer
            // must not say "100 Continue"; an expectation the server does not
            // know is still the client's fault.
            if (request.head.expect) |expect| {
                if (!std.mem.eql(u8, expect, "100-continue")) return error.Malformed;
            }
            request.head.expect = null;
            return "";
        },
    }
    // A `POST` or `PUT` with neither a length nor chunks has no body
    // (RFC 9112, section 6.3), and every such route needs one.
    if (request.head.content_length == null) {
        if (request.head.transfer_encoding == .none) return error.Malformed;
    }
    const length = request.head.content_length;
    if ((length orelse 0) > limits.body_bytes_max) return error.BodyTooLarge;

    const reader = request.readerExpectContinue(&worker.parse_buffer) catch |cause| {
        switch (cause) {
            // An `Expect` other than `100-continue` is the client's fault.
            error.HttpExpectationFailed => return error.Malformed,
            error.WriteFailed => return error.WriteFailed,
        }
    };
    // A broken or cut chunk fails the read.
    const body_bytes = reader.readSliceShort(&worker.body_buffer) catch return error.Malformed;
    if (body_bytes == worker.body_buffer.len) {
        var past_limit: [1]u8 = undefined;
        const past_bytes = reader.readSliceShort(&past_limit) catch return error.Malformed;
        if (past_bytes != 0) return error.BodyTooLarge;
    }
    // A body cut short of its length ends the read early, not in an error.
    if (length) |expected_bytes| {
        if (body_bytes != expected_bytes) return error.Malformed;
    }
    std.debug.assert(body_bytes <= limits.body_bytes_max);
    std.debug.assert(body_bytes <= worker.body_buffer.len);
    return worker.body_buffer[0..body_bytes];
}

/// Answers a failed request: its status, and its code when the board refused
/// it. A server fault is logged once, here. A client that left gets nothing.
fn handle_fail(request: *std.http.Server.Request, cause: Error) void {
    if (cause == error.WriteFailed) return;
    std.debug.assert(cause != error.WriteFailed);
    const failure = status.of(cause);
    std.debug.assert(@backingInt(failure.status) >= 400);
    if (failure.status == .internal_server_error) {
        log.Logger.err("request failed: {t}", .{cause}, @src());
    }
    // An answer before the body is read needs no "100 Continue" first.
    request.head.expect = null;
    var code_json_buffer: [code_json_bytes_max]u8 = undefined;
    const code_json = if (failure.code) |code| code_json: {
        const printed = std.fmt.bufPrint(&code_json_buffer, "{{\"code\":\"{s}\"}}", .{code});
        break :code_json printed catch unreachable; // The buffer holds the longest code.
    } else "";
    std.debug.assert((code_json.len == 0) == (failure.code == null));
    // A length, as the whole answer is in hand. A `405` names the method
    // allowed: `POST`, as `/mcp` is the only path that refuses a method.
    if (failure.status == .method_not_allowed) std.debug.assert(cause == error.MethodNotAllowed);
    const headers: []const std.http.Header = if (failure.code != null)
        &respond.headers_json
    else switch (failure.status) {
        .method_not_allowed => &respond.headers_not_allowed,
        else => &respond.headers_empty,
    };
    const head = respond.options(failure.status, .length, headers);
    request.respond(code_json, head) catch |respond_error| switch (respond_error) {
        error.WriteFailed => return, // The client left.
        // `expect` was cleared above: no "100 Continue" is due.
        error.HttpExpectationFailed => unreachable,
    };
}

/// Answers a head that is not HTTP, or too long, with `400`: there is no
/// request to answer through.
fn handle_head_refuse(out: *std.Io.Writer) void {
    out.writeAll(respond.head_refused) catch return; // The client left.
    out.flush() catch return;
}

const test_http = @import("test_http.zig");

// The checks on every request, in order: the head, the Host, the Origin, the
// target's length, then the route.
test "each refused request gets its status and no body" {
    const host = test_http.host;
    // A target too long for a route: refused only after the Host and Origin.
    const target_long: [limits.target_bytes_max]u8 = @splat('a');
    const Case = struct { status: u16, request: []const u8 };
    const cases = [_]Case{
        // A head that is not HTTP.
        .{ .status = 400, .request = "hello\r\n\r\n" },
        // Host: missing, another name, another port, or twice.
        .{ .status = 403, .request = "GET /api/levels/top HTTP/1.1\r\n\r\n" },
        .{
            .status = 403,
            .request = "GET /api/levels/top HTTP/1.1\r\nHost: evil.example:4180\r\n\r\n",
        },
        .{ .status = 403, .request = "GET /api/levels/top HTTP/1.1\r\nHost: localhost:80\r\n\r\n" },
        .{
            .status = 403,
            .request = "GET /" ++ target_long ++ " HTTP/1.1\r\nHost: evil.example:4180\r\n\r\n",
        },
        .{ .status = 400, .request = "GET /api/levels/top HTTP/1.1\r\n" ++ host ++ host ++ "\r\n" },
        // Origin: another page, `null`, or twice.
        .{
            .status = 403,
            .request = "GET /api/levels/top HTTP/1.1\r\n" ++ host ++
                "Origin: http://evil.example\r\n\r\n",
        },
        .{
            .status = 403,
            .request = "DELETE /api/comments/C-1 HTTP/1.1\r\n" ++ host ++ "Origin: null\r\n\r\n",
        },
        .{
            .status = 400,
            .request = "GET /api/levels/top HTTP/1.1\r\n" ++ host ++
                "Origin: http://127.0.0.1:4180\r\nOrigin: http://127.0.0.1:4180\r\n\r\n",
        },
        // An unknown route or method.
        .{ .status = 400, .request = "GET /api/unknown HTTP/1.1\r\n" ++ host ++ "\r\n" },
        .{ .status = 400, .request = "PATCH /api/tickets/TL-1 HTTP/1.1\r\n" ++ host ++ "\r\n" },
    };
    for (cases) |case| try test_http.expect_status(case.status, case.request);
}

// Any method but `POST` on `/mcp` is not allowed, and the answer says which
// method is (RFC 9110). Without an MCP server, `POST /mcp` is not found; with
// a query, it is malformed, as on every API route.
test "/mcp allows POST only, and is not found on a server with no MCP" {
    const host = test_http.host;
    inline for (.{ "GET", "DELETE", "PUT" }) |method| {
        var answer_buffer: [4096]u8 = undefined;
        const request_text = method ++ " /mcp HTTP/1.1\r\n" ++ host ++ "\r\n";
        const answer = try test_http.serve(request_text, &answer_buffer);
        try std.testing.expectEqual(405, answer.status);
        try std.testing.expect(answer.has_header("allow: POST"));
        try std.testing.expectEqualStrings("", answer.body);
    }
    const body = test_http.json ++ "Content-Length: 2\r\n\r\n{}";
    try test_http.expect_status(404, "POST /mcp HTTP/1.1\r\n" ++ host ++ body);
    try test_http.expect_status(400, "POST /mcp?x=1 HTTP/1.1\r\n" ++ host ++ body);
}

/// What the test hook saw of the last `POST /mcp` it was given: its body and
/// its MCP headers, copied, as the call's own text is gone after it.
const test_hook = struct {
    var call_count: u32 = 0;
    var body_buffer: [64]u8 = undefined;
    var body: []const u8 = "";
    var method_buffer: [64]u8 = undefined;
    var method: ?[]const u8 = null;

    fn handle(call: *const McpCall) error{WriteFailed}!void {
        call_count += 1;
        @memcpy(body_buffer[0..call.body.len], call.body);
        body = body_buffer[0..call.body.len];
        method = null;
        if (call.headers.method) |*value| {
            @memcpy(method_buffer[0..value.text().len], value.text());
            method = method_buffer[0..value.text().len];
        }
        const head = respond.options(.ok, .length, &respond.headers_empty);
        call.request.respond("", head) catch |cause| switch (cause) {
            error.WriteFailed => return error.WriteFailed,
            // The expectation was met or refused before the hook ran.
            error.HttpExpectationFailed => unreachable,
        };
    }
};

/// Serves `request_text` on a site whose MCP hook is the test hook.
fn test_hook_serve(request_text: []const u8) !test_http.Answer {
    var answer_buffer: [4096]u8 = undefined;
    var directory = store.testing.temporary_directory();
    defer directory.cleanup();

    var board_store: store.Store = undefined;
    try store.testing.store_open(&board_store, &directory);
    defer board_store.close();

    // It only counts changes: its thread never runs.
    var streams: Streams = .{ .io = std.testing.io };
    var changes: Changes = undefined;
    test_http.changes_init(&changes, &board_store, &streams);
    var site = test_http.site_none;
    site.mcp = test_hook.handle;
    const answer = try test_http.serve_on(
        &site,
        &changes,
        &board_store.readers[0],
        request_text,
        &answer_buffer,
    );
    // The answer's text is in this frame's buffer: only its status leaves.
    return .{ .continued = answer.continued, .status = answer.status, .head = "", .body = "" };
}

// A `POST /mcp` that passes the API's checks reaches the hook with its body
// and its MCP headers, copied out of the head before the body was read (in
// any case of letters). A foreign Host or Origin, a missing Content-Type, a
// repeated or overlong MCP header, are refused before the hook.
test "a POST /mcp reaches the MCP hook only after the API's checks" {
    const head = "POST /mcp HTTP/1.1\r\n";
    const body = "Content-Length: 7\r\n\r\n{\"a\":1}";
    const method = "mcp-method: tools/list\r\n";
    test_hook.call_count = 0;

    const passed = try test_hook_serve(head ++ test_http.host ++ test_http.json ++ method ++ body);
    try std.testing.expectEqual(200, passed.status);
    try std.testing.expectEqual(1, test_hook.call_count);
    try std.testing.expectEqualStrings("{\"a\":1}", test_hook.body);
    try std.testing.expectEqualStrings("tools/list", test_hook.method.?);

    // A value at the limit reaches the hook; one past it does not.
    const value_at_limit: [McpCall.value_bytes_max]u8 = @splat('a');
    const at_limit = head ++ test_http.host ++ test_http.json ++ "Mcp-Name: " ++
        value_at_limit ++ "\r\n" ++ body;
    try std.testing.expectEqual(200, (try test_hook_serve(at_limit)).status);
    try std.testing.expectEqual(2, test_hook.call_count);

    const long_value: [McpCall.value_bytes_max + 1]u8 = @splat('a');
    const Case = struct { status: u16, request: []const u8 };
    const cases = [_]Case{
        .{
            .status = 403,
            .request = head ++ "Host: evil.example:4180\r\n" ++ test_http.json ++ body,
        },
        .{
            .status = 403,
            .request = head ++ test_http.host ++ "Origin: http://evil.example\r\n" ++
                test_http.json ++ body,
        },
        .{ .status = 400, .request = head ++ test_http.host ++ body },
        .{
            .status = 400,
            .request = head ++ test_http.host ++ test_http.json ++ method ++ method ++ body,
        },
        .{
            .status = 400,
            .request = head ++ test_http.host ++ test_http.json ++ "Mcp-Name: " ++ long_value ++
                "\r\n" ++ body,
        },
    };
    for (cases) |case| {
        const refused = try test_hook_serve(case.request);
        try std.testing.expectEqual(case.status, refused.status);
    }
    try std.testing.expectEqual(2, test_hook.call_count);
}

// The MCP headers mean nothing on another route: a repeated or overlong one
// there is not refused.
test "the MCP headers are read on /mcp only" {
    const long_value: [McpCall.value_bytes_max + 1]u8 = @splat('a');
    const method = "Mcp-Method: tools/list\r\n";
    const request_text = "DELETE /api/comments/C-1 HTTP/1.1\r\n" ++ test_http.host ++ method ++
        method ++ "Mcp-Name: " ++ long_value ++ "\r\n\r\n";
    // Past every check, the comment is not on the board.
    const passed = try test_http.expect_passes(request_text);
    try std.testing.expectEqual(404, passed.status);
}

// The checks on a change's body, in order: the Content-Type, the size, then
// the body itself.
test "each refused body gets its status and no body" {
    const host = test_http.host;
    const json = test_http.json;
    const Case = struct { status: u16, request: []const u8 };
    const cases = [_]Case{
        // A change that is not JSON.
        .{
            .status = 400,
            .request = "PUT /api/tickets/TL-1/name HTTP/1.1\r\n" ++ host ++
                "Content-Type: text/plain\r\nContent-Length: 2\r\n\r\n{}",
        },
        .{
            .status = 400,
            .request = "POST /api/tickets HTTP/1.1\r\n" ++ host ++ "Content-Length: 2\r\n\r\n{}",
        },
        // A body over 64 KiB, said in the head, with or without asking to
        // continue: no "100 Continue" goes out first.
        .{
            .status = 413,
            .request = "PUT /api/tickets/TL-1/description HTTP/1.1\r\n" ++ host ++ json ++
                "Content-Length: 65537\r\n\r\n",
        },
        .{
            .status = 413,
            .request = "PUT /api/tickets/TL-1/description HTTP/1.1\r\n" ++ host ++ json ++
                "Expect: 100-continue\r\nContent-Length: 65537\r\n\r\n",
        },
        // A body on a route that takes none, as a length or as chunks.
        .{
            .status = 400,
            .request = "DELETE /api/tickets/TL-1 HTTP/1.1\r\n" ++ host ++
                "Content-Length: 2\r\n\r\n{}",
        },
        .{
            .status = 400,
            .request = "GET /api/levels/top HTTP/1.1\r\n" ++ host ++
                "Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
        },
        // A change with no body: neither a length nor chunks.
        .{ .status = 400, .request = "POST /api/tickets HTTP/1.1\r\n" ++ host ++ json ++ "\r\n" },
        // A body cut short of its length, a broken chunk, a cut chunk.
        .{
            .status = 400,
            .request = "PUT /api/tickets/TL-1/name HTTP/1.1\r\n" ++ host ++ json ++
                "Content-Length: 20\r\n\r\n{\"name\":\"x\"}",
        },
        .{
            .status = 400,
            .request = "PUT /api/tickets/TL-1/name HTTP/1.1\r\n" ++ host ++ json ++
                "Transfer-Encoding: chunked\r\n\r\nzz\r\n",
        },
        .{
            .status = 400,
            .request = "PUT /api/tickets/TL-1/name HTTP/1.1\r\n" ++ host ++ json ++
                "Transfer-Encoding: chunked\r\n\r\n5\r\nab",
        },
        // An expectation the server does not know.
        .{
            .status = 400,
            .request = "PUT /api/tickets/TL-1/name HTTP/1.1\r\n" ++ host ++ json ++
                "Expect: later\r\nContent-Length: 2\r\n\r\n{}",
        },
    };
    for (cases) |case| try test_http.expect_status(case.status, case.request);
}

// The own Origin passes, and so does a request that asks to continue: it gets
// "100 Continue" before its answer. Each names a ticket not on the board, so
// it ends in `not_found`, past every check.
test "a request from the server's own page passes the checks" {
    const head = "PUT /api/tickets/TL-1/name HTTP/1.1\r\n" ++ test_http.host ++ test_http.json;
    const name = "Content-Length: 12\r\n\r\n{\"name\":\"A\"}";
    const own = try test_http.expect_passes(head ++ "Origin: http://localhost:4180\r\n" ++ name);
    try std.testing.expectEqual(404, own.status);
    const continued = try test_http.expect_passes(head ++ "Expect: 100-continue\r\n" ++ name);
    try std.testing.expectEqual(404, continued.status);
    try std.testing.expect(continued.continued);
}

// The target is copied before the body is read, so one over its buffer is
// refused, and one that fills it passes (a web file's path).
test "a request target over its limit is malformed, and one at it passes" {
    const allocator = std.testing.allocator;
    const path = "/";
    for ([_]u32{ limits.target_bytes_max, limits.target_bytes_max + 1 }) |target_bytes| {
        var target: [limits.target_bytes_max + 1]u8 = @splat('a');
        @memcpy(target[0..path.len], path);

        const parts = [_][]const u8{
            "GET ", target[0..target_bytes], " HTTP/1.1\r\n", test_http.host, "\r\n",
        };
        const request_text = try std.mem.concat(allocator, u8, &parts);
        defer allocator.free(request_text);

        if (target_bytes == limits.target_bytes_max) {
            _ = try test_http.expect_passes(request_text);
        } else {
            try test_http.expect_status(400, request_text);
        }
    }
}

// The body limit holds whether the head gives the length or the body comes
// in chunks; a body of exactly 64 KiB passes the checks (and names a ticket
// not on the board).
test "a body over 64 KiB is refused, and one of 64 KiB passes" {
    const head = "PUT /api/tickets/TL-1/description HTTP/1.1\r\n" ++ test_http.host ++
        test_http.json;
    const allocator = std.testing.allocator;
    const body: [limits.body_bytes_max + 1]u8 = @splat('a');

    const chunks = "{s}Transfer-Encoding: chunked\r\n\r\n{x}\r\n{s}\r\n0\r\n\r\n";
    const chunked = try std.fmt.allocPrint(allocator, chunks, .{ head, body.len, &body });
    defer allocator.free(chunked);

    try test_http.expect_status(413, chunked);

    var at_limit = body[0..limits.body_bytes_max].*;
    const framing_head = "{\"description\":\"";
    @memcpy(at_limit[0..framing_head.len], framing_head);
    @memcpy(at_limit[at_limit.len - 2 ..], "\"}");
    const exact = try std.fmt.allocPrint(allocator, "{s}Content-Length: {d}\r\n\r\n{s}", .{
        head, at_limit.len, &at_limit,
    });
    defer allocator.free(exact);

    const passed = try test_http.expect_passes(exact);
    try std.testing.expectEqual(404, passed.status);
}

// The pool in these tests never runs, so the sockets they hand over are
// only numbers.
const test_events = struct {
    /// What serving one request gave: how it ended, and what it wrote.
    const Outcome = struct { ending: Ending, written: []const u8 };

    /// Serves `request_text` as if it came on `stream`, with `streams` as the
    /// pool, and writes any answer into `answer_buffer`.
    fn serve(
        streams: *Streams,
        stream: Stream,
        request_text: []const u8,
        answer_buffer: []u8,
    ) !Outcome {
        var directory = store.testing.temporary_directory();
        defer directory.cleanup();

        var board_store: store.Store = undefined;
        try store.testing.store_open(&board_store, &directory);
        defer board_store.close();

        const worker = try std.testing.allocator.create(Worker);
        defer std.testing.allocator.destroy(worker);

        var changes: Changes = undefined;
        test_http.changes_init(&changes, &board_store, streams);
        var in: std.Io.Reader = .fixed(request_text);
        var out: std.Io.Writer = .fixed(answer_buffer);
        const served: Served = .{
            .site = &test_http.site_none,
            .changes = &changes,
            .reader = &board_store.readers[0],
            .worker = worker,
            .stream = stream,
        };
        const ending = handle(&served, &in, &out);
        return .{ .ending = ending, .written = out.buffered() };
    }

    const request_head = "GET /api/events HTTP/1.1\r\n" ++ test_http.host;
};

// A request for the events passes the usual checks, then its socket goes to
// the pool: the request thread writes nothing. The pool writes the head,
// which the TCP tests check.
test "an events request is handed to the pool, with nothing written" {
    // It is never run: the stream stays a number in its slot.
    var streams: Streams = .{ .io = std.testing.io };
    var answer_buffer: [1024]u8 = undefined;
    const stream = test_http.stream_fake(7);
    const request_text = test_events.request_head ++ "\r\n";
    const outcome = try test_events.serve(&streams, stream, request_text, &answer_buffer);
    try std.testing.expectEqual(Ending.handed_off, outcome.ending);
    try std.testing.expectEqualStrings("", outcome.written);
    const slot = streams.slots[0] orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(stream.socket.handle, slot.stream.socket.handle);
}

// A refused request is answered, and its socket is not handed over: a foreign
// Host or Origin (`403`), a query (`400`), a full pool (`503`).
test "a refused events request is answered, not handed over" {
    const Case = struct { status: u16, request: []const u8 };
    const cases = [_]Case{
        .{
            .status = 403,
            .request = "GET /api/events HTTP/1.1\r\nHost: evil.example:4180\r\n\r\n",
        },
        .{
            .status = 403,
            .request = test_events.request_head ++ "Origin: http://evil.example\r\n\r\n",
        },
        .{
            .status = 400,
            .request = "GET /api/events?since=1 HTTP/1.1\r\n" ++ test_http.host ++ "\r\n",
        },
    };
    for (cases) |case| {
        var streams: Streams = .{ .io = std.testing.io };
        var answer_buffer: [1024]u8 = undefined;
        const stream = test_http.stream_fake(7);
        const outcome = try test_events.serve(&streams, stream, case.request, &answer_buffer);
        try std.testing.expectEqual(Ending.answered, outcome.ending);
        try std.testing.expectEqual(case.status, try test_http.status_of(outcome.written));
        for (streams.slots) |slot| try std.testing.expectEqual(null, slot);
    }

    var streams: Streams = .{ .io = std.testing.io };
    for (0..limits.stream_count_max) |index| {
        try std.testing.expect(streams.offer(test_http.stream_fake(@intCast(100 + index))));
    }
    var answer_buffer: [1024]u8 = undefined;
    const request_text = test_events.request_head ++ "\r\n";
    const stream = test_http.stream_fake(7);
    const outcome = try test_events.serve(&streams, stream, request_text, &answer_buffer);
    try std.testing.expectEqual(Ending.answered, outcome.ending);
    try std.testing.expectEqual(503, try test_http.status_of(outcome.written));
    try std.testing.expect(std.mem.indexOf(u8, outcome.written, "connection: close") != null);
}
