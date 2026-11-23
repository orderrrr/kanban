//! One request, from its head to its answer: the checks every request
//! passes, its route, its body, and the answer, written as the request
//! thread's only output. Every answer closes the connection.

const std = @import("std");
const board = @import("board");
const log = @import("log");
const checks = @import("checks.zig");
const limits = @import("limits.zig");
const status = @import("status.zig");
const Route = @import("route.zig").Route;
const Worker = @import("Worker.zig");

/// The longest refused answer's body, `{"code":"..."}` with the longest code.
const code_json_bytes_max: u32 = longest: {
    var code_bytes_max: u32 = 0;
    for (board.refusal.order) |refusal| {
        code_bytes_max = @max(code_bytes_max, board.refusal.code(refusal).len);
    }
    break :longest "{\"code\":\"\"}".len + code_bytes_max;
};

/// Serves the one request on `in`, answering on `out`, with `worker`'s
/// memory, for a server on `port`. It never fails: a fault is answered, or
/// logged when it cannot be.
pub fn handle(port: u16, worker: *Worker, in: *std.Io.Reader, out: *std.Io.Writer) void {
    std.debug.assert(port >= 1);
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
    handle_route(port, worker, &request) catch |cause| handle_fail(&request, cause);
}

/// What a request's checks and its route can fail with.
const Error = status.Known || error{
    /// The client left while its answer was written.
    WriteFailed,
    /// The route is not served yet.
    RouteNotBuilt,
};

/// The checks every request passes, in order, then its body and its route.
/// Strings in the head are valid only until the body is read, so everything
/// that reads them comes first.
fn handle_route(port: u16, worker: *Worker, request: *std.http.Server.Request) Error!void {
    const target = try handle_route_target_copy(request.head.target, &worker.target_buffer);
    const headers = try HandleRouteHeaders.read(request);
    try checks.host(headers.host, port);
    try checks.origin(headers.origin, port);
    const parsed = try Route.parse(request.head.method, target);
    try checks.content_type(request.head.method, request.head.content_type);
    const body = try handle_route_body_read(worker, request);
    std.debug.assert(target.len <= limits.target_bytes_max);
    std.debug.assert(body.len <= limits.body_bytes_max);
    _ = parsed;
    return error.RouteNotBuilt;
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
            return "";
        },
    }
    // A `POST` or `PUT` with neither a length nor chunks has no body
    // (RFC 9112, section 6.3), and every such route needs one.
    const no_length = request.head.content_length == null;
    if (no_length and request.head.transfer_encoding == .none) return error.Malformed;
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
    const json_type: std.http.Header = .{ .name = "content-type", .value = "application/json" };
    request.respond(code_json, .{
        .version = .@"HTTP/1.1",
        .status = failure.status,
        // The status's own phrase.
        .reason = null,
        // Every answer closes the connection: no keep-alive, and a length,
        // not chunks, as the whole answer is in hand.
        .keep_alive = false,
        .transfer_encoding = null,
        .extra_headers = if (failure.code != null) &.{json_type} else &.{},
    }) catch return; // The client left.
}

/// Answers a head that is not HTTP, or too long, with `400`: there is no
/// request to answer through.
fn handle_head_refuse(out: *std.Io.Writer) void {
    const answer = "HTTP/1.1 400 Bad Request\r\nconnection: close\r\ncontent-length: 0\r\n\r\n";
    std.debug.assert(std.mem.endsWith(u8, answer, "\r\n\r\n"));
    out.writeAll(answer) catch return; // The client left.
    out.flush() catch return;
}

const test_http = struct {
    const port: u16 = 4180;
    const host = "Host: 127.0.0.1:4180\r\n";
    const json = "Content-Type: application/json\r\n";
    const continue_line = "HTTP/1.1 100 Continue\r\n\r\n";

    /// An answer as a test reads it: whether a "100 Continue" came first,
    /// then the final status and body.
    const Answer = struct { continued: bool, status: u16, body: []const u8 };

    /// Serves `request_text` and reads back the answer.
    fn serve(request_text: []const u8, answer_buffer: []u8) !Answer {
        const worker = try std.testing.allocator.create(Worker);
        defer std.testing.allocator.destroy(worker);

        var in: std.Io.Reader = .fixed(request_text);
        var out: std.Io.Writer = .fixed(answer_buffer);
        handle(port, worker, &in, &out);
        var written = out.buffered();
        const continued = std.mem.startsWith(u8, written, continue_line);
        if (continued) written = written[continue_line.len..];
        // "HTTP/1.1 200 OK\r\n..." then a blank line, then the body.
        if (written.len < "HTTP/1.1 200".len) return error.NoAnswer;
        const code = try std.fmt.parseInt(u16, written["HTTP/1.1 ".len.."HTTP/1.1 200".len], 10);
        const head_end = std.mem.indexOf(u8, written, "\r\n\r\n") orelse return error.NoAnswer;
        const head = written[0..head_end];
        try std.testing.expect(std.mem.indexOf(u8, head, "connection: close") != null);
        return .{ .continued = continued, .status = code, .body = written[head_end + 4 ..] };
    }

    fn expect_status(expected: u16, request_text: []const u8) !void {
        var answer_buffer: [4096]u8 = undefined;
        const answer = serve(request_text, &answer_buffer) catch |cause| {
            std.debug.print("request: {s}\n", .{request_text});
            return cause;
        };
        std.testing.expectEqual(expected, answer.status) catch |cause| {
            std.debug.print("request: {s}\n", .{request_text});
            return cause;
        };
        // A fault in the request has no body, and no "100 Continue" first.
        try std.testing.expectEqualStrings("", answer.body);
        try std.testing.expect(!answer.continued);
    }

    /// Checks that `request_text` passes every check: no 400, 403 or 413.
    fn expect_passes(request_text: []const u8) !Answer {
        var answer_buffer: [4096]u8 = undefined;
        const answer = try serve(request_text, &answer_buffer);
        for ([_]u16{ 400, 403, 413 }) |refused| {
            std.testing.expect(answer.status != refused) catch |cause| {
                std.debug.print("request: {s}\n", .{request_text});
                return cause;
            };
        }
        return answer;
    }
};

// Each check in the order `handle` runs them: the head, the Host, the Origin,
// the route, the Content-Type, then the body.
test "each refused request gets its status and no body" {
    const host = test_http.host;
    const json = test_http.json;
    const Case = struct { status: u16, request: []const u8 };
    const cases = [_]Case{
        // A head that is not HTTP.
        .{ .status = 400, .request = "hello\r\n\r\n" },
        // Host: missing, another name, another port, or twice.
        .{ .status = 403, .request = "GET /api/board HTTP/1.1\r\n\r\n" },
        .{ .status = 403, .request = "GET /api/board HTTP/1.1\r\nHost: evil.example:4180\r\n\r\n" },
        .{ .status = 403, .request = "GET /api/board HTTP/1.1\r\nHost: localhost:80\r\n\r\n" },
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
// "100 Continue" before its answer.
test "a request from the server's own page passes the checks" {
    const head = "PUT /api/tickets/TL-1/name HTTP/1.1\r\n" ++ test_http.host ++ test_http.json;
    _ = try test_http.expect_passes(head ++ "Origin: http://localhost:4180\r\n" ++
        "Content-Length: 2\r\n\r\n{}");
    const continued = try test_http.expect_passes(head ++ "Expect: 100-continue\r\n" ++
        "Content-Length: 2\r\n\r\n{}");
    try std.testing.expect(continued.continued);
}

// The target is copied before the body is read, so one over its buffer is
// refused, and one that fills it passes.
test "a request target over its limit is malformed, and one at it passes" {
    const allocator = std.testing.allocator;
    const path = "/api/board?";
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
// in chunks; a body of exactly 64 KiB passes the checks.
test "a body over 64 KiB is refused, and one of 64 KiB passes" {
    const head = "PUT /api/tickets/TL-1/description HTTP/1.1\r\n" ++ test_http.host ++
        test_http.json;
    const allocator = std.testing.allocator;
    const body: [limits.body_bytes_max + 1]u8 = @splat('a');

    const chunks = "{s}Transfer-Encoding: chunked\r\n\r\n{x}\r\n{s}\r\n0\r\n\r\n";
    const chunked = try std.fmt.allocPrint(allocator, chunks, .{ head, body.len, &body });
    defer allocator.free(chunked);

    try test_http.expect_status(413, chunked);

    const at_limit = body[0..limits.body_bytes_max];
    const exact = try std.fmt.allocPrint(allocator, "{s}Content-Length: {d}\r\n\r\n{s}", .{
        head, at_limit.len, at_limit,
    });
    defer allocator.free(exact);

    _ = try test_http.expect_passes(exact);
}
