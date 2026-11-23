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

/// The headers of an answer with no body, and of a JSON answer.
pub const headers_empty = [_]std.http.Header{no_sniff};
pub const headers_json = [_]std.http.Header{ json_type, no_sniff };

/// A refusal written before there is a request to answer through (a head
/// that is not HTTP, or too long): `400`, no body.
pub const head_refused = "HTTP/1.1 400 Bad Request\r\nconnection: close\r\n" ++
    "x-content-type-options: nosniff\r\ncontent-length: 0\r\n\r\n";
/// The accept thread's answer when every request thread is busy and the
/// queue is full: `503`, no body.
pub const busy = "HTTP/1.1 503 Service Unavailable\r\nconnection: close\r\n" ++
    "x-content-type-options: nosniff\r\ncontent-length: 0\r\n\r\n";

/// The head of an answer with `status`: HTTP/1.1, the status's own phrase,
/// and no keep-alive, as every answer closes its connection. A null
/// `transfer_encoding` gives a length; `.none` gives neither length nor
/// chunks (the body ends when the connection closes).
pub fn options(
    status: std.http.Status,
    transfer_encoding: ?std.http.TransferEncoding,
    extra_headers: []const std.http.Header,
) Request.RespondOptions {
    std.debug.assert(extra_headers.len >= 1);
    std.debug.assert(@backingInt(status) >= 200);
    return .{
        .version = .@"HTTP/1.1",
        .status = status,
        .reason = null,
        .keep_alive = false,
        .transfer_encoding = transfer_encoding,
        .extra_headers = extra_headers,
    };
}

/// Writes the head of a streamed answer and gives its body's writer, which
/// writes through `buffer` (empty: straight through). `content_length` is
/// the body's length, or null for none.
pub fn streaming(
    request: *Request,
    buffer: []u8,
    content_length: ?u64,
    head: Request.RespondOptions,
) error{WriteFailed}!std.http.BodyWriter {
    std.debug.assert(request.head.expect == null);
    std.debug.assert(!head.keep_alive);
    return request.respondStreaming(buffer, .{
        .content_length = content_length,
        .respond_options = head,
    }) catch |cause| switch (cause) {
        error.WriteFailed => return error.WriteFailed,
        // The expectation was met or refused before the route ran.
        error.HttpExpectationFailed => unreachable,
    };
}

comptime {
    std.debug.assert(std.mem.endsWith(u8, head_refused, "\r\n\r\n"));
    std.debug.assert(std.mem.endsWith(u8, busy, "\r\n\r\n"));
}
