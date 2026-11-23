//! The checks every request passes before its route runs (design section 8).
//! The server listens on `127.0.0.1` only, but any web page in the same
//! browser can still send it requests, so it checks who the request is for
//! (Host) and where it comes from (Origin), and that a change is JSON.

const std = @import("std");
const limits = @import("limits.zig");

/// The names the server answers to, with its port after a colon.
const host_names = [_][]const u8{ "127.0.0.1", "localhost" };

/// The longest of `host_names`, so a buffer can hold any of them.
const host_name_bytes_max: u32 = longest: {
    var bytes_max: u32 = 0;
    for (host_names) |name| bytes_max = @max(bytes_max, name.len);
    break :longest bytes_max;
};

/// Checks that the `Host` header `value` names this server on `port`. A
/// missing Host, another name or another port is `Forbidden`, which blocks
/// DNS rebinding.
pub fn host(value: ?[]const u8, port: u16) error{Forbidden}!void {
    std.debug.assert(port >= 1);
    const given = value orelse return error.Forbidden;
    std.debug.assert(given.len <= limits.head_bytes_max);
    if (!is_own(given, "", port)) return error.Forbidden;
}

/// Checks that the `Origin` header `value`, when the request has one, is this
/// server's own page on `port`. Another origin, or `null` (a sandboxed page, a
/// file, or a page with the `no-referrer` policy), is `Forbidden`.
pub fn origin(value: ?[]const u8, port: u16) error{Forbidden}!void {
    std.debug.assert(port >= 1);
    const given = value orelse return;
    std.debug.assert(given.len <= limits.head_bytes_max);
    if (!is_own(given, "http://", port)) return error.Forbidden;
}

/// Checks that a `POST` or `PUT` says its body is JSON, in its `Content-Type`
/// header `value`: exactly `application/json`, with `charset=utf-8` at most,
/// in any case and with spaces around each part. A plain HTML form cannot send
/// that without a preflight request, which the server does not allow. Any
/// other method needs no Content-Type.
pub fn content_type(method: std.http.Method, value: ?[]const u8) error{Malformed}!void {
    switch (method) {
        .POST, .PUT => {},
        else => return,
    }
    const given = value orelse return error.Malformed;
    std.debug.assert(given.len <= limits.head_bytes_max);
    // Spaces and tabs may surround each part, as a header allows.
    const space = " \t";
    var parts = std.mem.splitScalar(u8, given, ';');
    const media_type = parts.next() orelse unreachable; // A split gives one part at least.
    const json = std.ascii.eqlIgnoreCase(std.mem.trim(u8, media_type, space), "application/json");
    if (!json) return error.Malformed;
    const parameter = parts.next() orelse return;
    const utf8 = std.ascii.eqlIgnoreCase(std.mem.trim(u8, parameter, space), "charset=utf-8");
    if (!utf8) return error.Malformed;
    if (parts.next() != null) return error.Malformed;
}

/// Whether `given` is `scheme`, one of the server's host names, a colon and
/// `port`, with the name in any case (host names are case-insensitive).
fn is_own(given: []const u8, comptime scheme: []const u8, port: u16) bool {
    std.debug.assert(port >= 1);
    for (host_names) |name| {
        var buffer: [scheme.len + host_name_bytes_max + ":65535".len]u8 = undefined;
        const own = std.fmt.bufPrint(&buffer, scheme ++ "{s}:{d}", .{ name, port }) catch {
            unreachable; // The buffer holds the longest name and port.
        };
        std.debug.assert(std.mem.startsWith(u8, own, scheme));
        if (std.ascii.eqlIgnoreCase(given, own)) return true;
    }
    return false;
}

const port_test: u16 = 4180;

test "the server's own host names on its port pass" {
    try host("127.0.0.1:4180", port_test);
    try host("localhost:4180", port_test);
    try host("LocalHost:4180", port_test);
}

// Another port, another name (DNS rebinding), no port, or no Host at all.
test "any other host is forbidden" {
    const cases = [_]?[]const u8{
        null,
        "",
        "127.0.0.1",
        "127.0.0.1:80",
        "127.0.0.1:41800",
        "127.0.0.1:04180",
        "localhost:4181",
        "localhost.:4180",
        "[::1]:4180",
        "0.0.0.0:4180",
        "evil.example:4180",
        "localhost:4180.evil.example",
        " localhost:4180",
    };
    for (cases) |value| {
        std.testing.expectError(error.Forbidden, host(value, port_test)) catch |failure| {
            std.debug.print("case: {?s}\n", .{value});
            return failure;
        };
    }
}

test "no origin, or the server's own, passes" {
    try origin(null, port_test);
    try origin("http://127.0.0.1:4180", port_test);
    try origin("http://localhost:4180", port_test);
    try origin("HTTP://LocalHost:4180", port_test);
}

// A page on another site or port, `null`, https, or a trailing path.
test "any other origin is forbidden" {
    const cases = [_][]const u8{
        "",
        "null",
        "http://evil.example",
        "http://127.0.0.1:4181",
        "http://127.0.0.1",
        "https://127.0.0.1:4180",
        "http://localhost:4180/",
        "http://[::1]:4180",
        "127.0.0.1:4180",
    };
    for (cases) |value| {
        std.testing.expectError(error.Forbidden, origin(value, port_test)) catch |failure| {
            std.debug.print("case: {s}\n", .{value});
            return failure;
        };
    }
}

test "a change with a JSON body passes, and reads and removals need none" {
    try content_type(.POST, "application/json");
    try content_type(.PUT, "application/json; charset=utf-8");
    try content_type(.PUT, "Application/JSON;charset=UTF-8");
    try content_type(.GET, null);
    try content_type(.GET, "text/plain");
    try content_type(.DELETE, null);
}

// What a form can send, a missing type, or JSON with another charset.
test "a change without the JSON content type is malformed" {
    const cases = [_]?[]const u8{
        null,
        "",
        "text/plain",
        "application/x-www-form-urlencoded",
        "multipart/form-data; boundary=x",
        "application/json; charset=latin1",
        "application/json; x=1",
        "application/jsonx",
        "application/json-patch+json",
        "application/json;",
        "application/json; charset=utf-8;",
        "application/json; charset=utf-8; x=1",
    };
    for ([_]std.http.Method{ .POST, .PUT }) |method| {
        for (cases) |value| {
            std.testing.expectError(error.Malformed, content_type(method, value)) catch |failure| {
                std.debug.print("case: {t} {?s}\n", .{ method, value });
                return failure;
            };
        }
    }
}
