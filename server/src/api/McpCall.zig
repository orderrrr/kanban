//! One `POST /mcp` that passed the API's checks, as the MCP hook gets it:
//! the request to answer through, its MCP headers and body, and the request
//! thread's store connections and memory. The `api` module knows only this
//! hook, so it never imports `mcp`, which imports `api`.

const std = @import("std");
const store = @import("store");
const Changes = @import("Changes.zig");
const Site = @import("Site.zig");
const Worker = @import("Worker.zig");
const limits = @import("limits.zig");

/// The request, to answer through; its head's text is gone, as the body was
/// read.
request: *std.http.Server.Request,
/// The MCP headers, copied out of the head before the body was read.
headers: *const Headers,
/// The body, in the worker's body buffer.
body: []const u8,
/// The store's writer, for a change.
changes: *Changes,
/// The request thread's own reader, for a read.
reader: *store.Connection,
/// The request thread's memory: its parse buffer and its result slot.
worker: *Worker,
/// What the request thread serves: a search's limits and the io its time is
/// read through.
site: *const Site,

/// The function that answers a `POST /mcp`. It answers every call itself,
/// faults included; it fails only when the client left.
pub const Handle = *const fn (call: *const McpCall) error{WriteFailed}!void;

/// The longest MCP header value kept. Every value the server can match is
/// far shorter (a version, a method or a tool name), so a longer one is
/// malformed.
pub const value_bytes_max: u8 = 128;

comptime {
    // A header value is in the head, so the head's limit bounds it first.
    std.debug.assert(value_bytes_max <= limits.head_bytes_max);
}

/// The MCP headers a request gave, each null when it was not sent.
pub const Headers = struct {
    /// `MCP-Protocol-Version`.
    protocol_version: ?Value = null,
    /// `Mcp-Method`.
    method: ?Value = null,
    /// `Mcp-Name`.
    name: ?Value = null,

    /// The header names read, each with its field, in any case of letters.
    const names = [_]struct { []const u8, []const u8 }{
        .{ "mcp-protocol-version", "protocol_version" },
        .{ "mcp-method", "method" },
        .{ "mcp-name", "name" },
    };

    /// Copies the MCP headers out of `request`'s head into `headers`, which
    /// starts with none. A repeated one is `Malformed` rather than a guess at
    /// which one counts, as is a value longer than `value_bytes_max`.
    pub fn read(
        headers: *Headers,
        request: *const std.http.Server.Request,
    ) error{Malformed}!void {
        inline for (names) |name| std.debug.assert(@field(headers, name[1]) == null);
        var iterator = request.iterateHeaders();
        // Each header takes a line of the head, so there are fewer than its
        // bytes.
        for (0..limits.head_bytes_max) |_| {
            const header = iterator.next() orelse return;
            std.debug.assert(header.value.len <= limits.head_bytes_max);
            inline for (names) |name| {
                if (std.ascii.eqlIgnoreCase(header.name, name[0])) {
                    if (@field(headers, name[1]) != null) return error.Malformed;
                    @field(headers, name[1]) = .{};
                    try @field(headers, name[1]).?.set(header.value);
                    std.debug.assert(@field(headers, name[1]).?.text().len == header.value.len);
                }
            }
        }
        unreachable; // The head is at most `head_bytes_max` bytes, so it ended.
    }
};

/// One header's value, copied, at most `value_bytes_max` bytes. The bytes
/// past it stay zero, so a copy of the value carries nothing else.
pub const Value = struct {
    bytes: [value_bytes_max]u8 = @splat(0),
    bytes_count: u8 = 0,

    /// Sets the value to `given`, in place, or fails `Malformed` when it is
    /// too long.
    pub fn set(value: *Value, given: []const u8) error{Malformed}!void {
        std.debug.assert(value.bytes_count == 0);
        if (given.len > value_bytes_max) return error.Malformed;
        @memcpy(value.bytes[0..given.len], given);
        value.bytes_count = @intCast(given.len);
        std.debug.assert(value.bytes_count == given.len);
    }

    /// The value's text.
    pub fn text(value: *const Value) []const u8 {
        std.debug.assert(value.bytes_count <= value_bytes_max);
        return value.bytes[0..value.bytes_count];
    }
};

const McpCall = @This();
