//! One request, from its head to its answer: the checks every request
//! passes, its route, its body, and the answer, written as the request
//! thread's only output. Every answer closes the connection.

const std = @import("std");
const board = @import("board");
const log = @import("log");
const store = @import("store");
const checks = @import("checks.zig");
const limits = @import("limits.zig");
const status = @import("status.zig");
const Route = @import("route.zig").Route;
const routes = @import("routes.zig");
const respond = @import("respond.zig");
const Worker = @import("Worker.zig");
const Changes = @import("Changes.zig");
const Site = @import("Site.zig");
const web = @import("web.zig");

/// The longest refused answer's body, `{"code":"..."}` with the longest code.
const code_json_bytes_max: u32 = longest: {
    var code_bytes_max: u32 = 0;
    for (board.refusal.order) |refusal| {
        code_bytes_max = @max(code_bytes_max, board.refusal.code(refusal).len);
    }
    break :longest "{\"code\":\"\"}".len + code_bytes_max;
};

/// Serves the one request on `in`, answering on `out`, with `worker`'s
/// memory, the thread's own `reader` and the shared `changes`, for a server
/// on `site`. It never fails: a fault is answered, or logged when it cannot
/// be.
pub fn handle(
    site: *const Site,
    changes: *Changes,
    reader: *store.Connection,
    worker: *Worker,
    in: *std.Io.Reader,
    out: *std.Io.Writer,
) void {
    std.debug.assert(site.port >= 1);
    std.debug.assert(in.buffer.len >= 1);
    var server: std.http.Server = .init(in, out);
    var request = server.receiveHead() catch |cause| switch (cause) {
        // The client left, or its time ran out: no one to answer.
        error.HttpConnectionClosing, error.HttpRequestTruncated, error.ReadFailed => return,
        error.HttpHeadersOversize, error.HttpHeadersInvalid => {
            handle_head_refuse(out);
            return;
        },
    };
    handle_route(site, changes, reader, worker, &request) catch |cause| {
        handle_fail(&request, cause);
    };
}

const Error = routes.RouteError;

/// The checks every request passes, in order, then its body and its route.
/// Strings in the head are valid only until the body is read, so everything
/// that reads them comes first.
fn handle_route(
    site: *const Site,
    changes: *Changes,
    reader: *store.Connection,
    worker: *Worker,
    request: *std.http.Server.Request,
) Error!void {
    const headers = try HandleRouteHeaders.read(request);
    try checks.host(headers.host, site.port);
    try checks.origin(headers.origin, site.port);
    const target = try handle_route_target_copy(request.head.target, &worker.target_buffer);
    const parsed = try Route.parse(request.head.method, target);
    try checks.content_type(request.head.method, request.head.content_type);
    const body = try handle_route_body_read(worker, request);
    std.debug.assert(target.len <= limits.target_bytes_max);
    std.debug.assert(body.len <= limits.body_bytes_max);
    const query = &parsed.query;
    switch (parsed.route) {
        .level => |level| try routes.level(reader, worker, request, query, level.parent),
        .column => |column| try routes.column(reader, worker, request, query, &column),
        .ticket_get => |id| try routes.ticket_get(reader, worker, request, query, id),
        .ticket_create => try routes.ticket_create(changes, worker, request, query, body),
        .ticket_name => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.ticket_name(changes, worker, request, query, &change);
        },
        .ticket_schedule => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.ticket_schedule(changes, worker, request, query, &change);
        },
        .ticket_description => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.ticket_description(changes, worker, request, query, &change);
        },
        .ticket_place => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.ticket_place(changes, worker, request, query, &change);
        },
        .ticket_remove => |id| try routes.ticket_remove(changes, request, query, id),
        .comment_list => |id| try routes.comment_list(reader, worker, request, query, id),
        .comment_add => |id| {
            const change: routes.Change = .{ .id = id, .body_text = body };
            try routes.comment_add(changes, worker, request, query, &change);
        },
        .comment_remove => |id| try routes.comment_remove(changes, request, query, id),
        .board_tickets => try routes.board_tickets(reader, request, query),
        .board_comments => try routes.board_comments(reader, request, query),
        .web => |path| try web.serve(site, worker, request, path),
        .mcp => {
            // `Route.parse` gives `/mcp` for `POST` only.
            std.debug.assert(request.head.method == .POST);
            // As on every API route, a query is malformed: no client sends one.
            try query.expect_empty();
            return error.McpNotServed;
        },
    }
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
        .{ .status = 403, .request = "GET /api/board HTTP/1.1\r\n\r\n" },
        .{ .status = 403, .request = "GET /api/board HTTP/1.1\r\nHost: evil.example:4180\r\n\r\n" },
        .{ .status = 403, .request = "GET /api/board HTTP/1.1\r\nHost: localhost:80\r\n\r\n" },
        .{
            .status = 403,
            .request = "GET /" ++ target_long ++ " HTTP/1.1\r\nHost: evil.example:4180\r\n\r\n",
        },
        .{ .status = 400, .request = "GET /api/board HTTP/1.1\r\n" ++ host ++ host ++ "\r\n" },
        // Origin: another page, `null`, or twice.
        .{
            .status = 403,
            .request = "GET /api/board HTTP/1.1\r\n" ++ host ++
                "Origin: http://evil.example\r\n\r\n",
        },
        .{
            .status = 403,
            .request = "DELETE /api/comments/C-1 HTTP/1.1\r\n" ++ host ++ "Origin: null\r\n\r\n",
        },
        .{
            .status = 400,
            .request = "GET /api/board HTTP/1.1\r\n" ++ host ++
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
            .request = "GET /api/board HTTP/1.1\r\n" ++ host ++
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
