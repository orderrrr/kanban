//! How every answer's head is written: one place for the rule that each
//! answer closes its connection, and for the headers every answer carries.

const std = @import("std");

const Request = std.http.Server.Request;

/// A JSON body.
pub const json_type: std.http.Header = .{ .name = "content-type", .value = "application/json" };
/// The browser keeps to the Content-Type given, and guesses none.
pub const no_sniff: std.http.Header = .{ .name = "x-content-type-options", .value = "nosniff" };
/// No other site may show the page in a frame, where a click meant for that
/// site could change the board (clickjacking). Two headers, for old and new
/// browsers.
pub const no_frame: std.http.Header = .{ .name = "x-frame-options", .value = "DENY" };
pub const no_frame_policy: std.http.Header = .{
    .name = "content-security-policy",
    .value = "frame-ancestors 'none'",
};

/// The one method `/mcp` allows, which a `405` must name (RFC 9110).
pub const allow_post: std.http.Header = .{ .name = "allow", .value = "POST" };

/// The headers of an answer with no body, of a JSON answer, and of a `405`.
pub const headers_empty = [_]std.http.Header{no_sniff};
pub const headers_json = [_]std.http.Header{ json_type, no_sniff };
pub const headers_not_allowed = [_]std.http.Header{ allow_post, no_sniff };

/// The head of an answer with no body that has no request to answer through:
/// the status line, then the lines every such answer has.
fn head_bare(comptime status_line: []const u8) []const u8 {
    return status_line ++ "\r\nconnection: close\r\n" ++
        no_sniff.name ++ ": " ++ no_sniff.value ++ "\r\ncontent-length: 0\r\n\r\n";
}

/// A refusal written before there is a request to answer through (a head
/// that is not HTTP, or too long): `400`, no body.
pub const head_refused = head_bare("HTTP/1.1 400 Bad Request");
/// The accept thread's answer when every request thread is busy and the
/// queue is full: `503`, no body.
pub const busy = head_bare("HTTP/1.1 503 Service Unavailable");

/// How an answer's body ends. Never chunks: the connection closes after it.
pub const Framing = enum {
    /// A `content-length` (the whole body is in hand).
    length,
    /// No length: the body ends when the connection closes (or there is none,
    /// as for `204`).
    until_close,
};

/// The head of an answer with `status`: HTTP/1.1, the status's own phrase,
/// and no keep-alive, as every answer closes its connection.
pub fn options(
    status: std.http.Status,
    framing: Framing,
    extra_headers: []const std.http.Header,
) Request.RespondOptions {
    std.debug.assert(extra_headers.len >= 1);
    std.debug.assert(@backingInt(status) >= 200);
    return .{
        .version = .@"HTTP/1.1",
        .status = status,
        .reason = null,
        .keep_alive = false,
        // Null is a length given by `respond` or `respondStreaming`.
        .transfer_encoding = switch (framing) {
            .length => null,
            .until_close => .none,
        },
        .extra_headers = extra_headers,
    };
}

/// Writes the head of a streamed answer with `status` and `extra_headers`,
/// and gives its body's writer, which writes through `buffer` (empty:
/// straight through). A body with a known length (`content_length_known`)
/// says it; one with none ends when the connection closes.
pub fn streaming(
    request: *Request,
    buffer: []u8,
    status: std.http.Status,
    extra_headers: []const std.http.Header,
    content_length_known: ?u64,
) error{WriteFailed}!std.http.BodyWriter {
    std.debug.assert(request.head.expect == null);
    const framing: Framing = if (content_length_known) |_| .length else .until_close;
    const head = options(status, framing, extra_headers);
    // With neither a length nor `.none`, std would send chunks.
    if (content_length_known) |_| {
        std.debug.assert(head.transfer_encoding == null);
    } else {
        std.debug.assert(head.transfer_encoding.? == .none);
    }
    return request.respondStreaming(buffer, .{
        .content_length = content_length_known,
        .respond_options = head,
    }) catch |cause| switch (cause) {
        error.WriteFailed => return error.WriteFailed,
        // The expectation was met or refused before the route ran.
        error.HttpExpectationFailed => unreachable,
    };
}

/// Writes the head of a JSON answer with `status` and gives its body's
/// writer: no length or chunks, as the connection closes after it.
pub fn json_start(
    request: *Request,
    status: std.http.Status,
) error{WriteFailed}!std.http.BodyWriter {
    std.debug.assert(@backingInt(status) >= 200);
    std.debug.assert(@backingInt(status) != 204);
    return streaming(request, &.{}, status, &headers_json, null);
}

comptime {
    // Searching the two heads takes more steps than comptime's default.
    @setEvalBranchQuota(10_000);
    const no_sniff_line = "\r\n" ++ no_sniff.name ++ ": " ++ no_sniff.value ++ "\r\n";
    for ([_][]const u8{ head_refused, busy }) |head| {
        std.debug.assert(std.mem.endsWith(u8, head, "\r\n\r\n"));
        std.debug.assert(std.mem.indexOf(u8, head, "\r\nconnection: close\r\n") != null);
        std.debug.assert(std.mem.indexOf(u8, head, no_sniff_line) != null);
    }
}
