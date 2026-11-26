//! Socket options, on a raw handle: the server's client connections, its
//! listener, the bench and the tests all set them here, so one implementation
//! checks every `setsockopt` result.

const std = @import("std");

/// Which of a socket's two timeouts `timeout_set` sets. An enum, not the
/// `SO` constant, as those are untyped and could take the timeout's place.
pub const Direction = enum { read, write };

/// Sets the socket's read or write timeout to `timeout_ms`. A timed-out
/// read or write fails with `WouldBlock`.
pub fn timeout_set(
    handle: std.posix.fd_t,
    direction: Direction,
    timeout_ms: u32,
) error{SocketOption}!void {
    std.debug.assert(handle >= 0);
    std.debug.assert(timeout_ms >= 1);
    const option: u32 = switch (direction) {
        .read => std.c.SO.RCVTIMEO,
        .write => std.c.SO.SNDTIMEO,
    };
    const timeout: std.c.timeval = .{
        .sec = @intCast(@divFloor(timeout_ms, std.time.ms_per_s)),
        .usec = @intCast(@mod(timeout_ms, std.time.ms_per_s) * std.time.us_per_ms),
    };
    try option_set(handle, option, std.mem.asBytes(&timeout));
}

/// Sets the socket option `option` to `value`. A failure (the peer has
/// gone, say) is `SocketOption`: `std.posix.setsockopt` would take some of
/// those failures for bugs.
pub fn option_set(handle: std.posix.fd_t, option: u32, value: []const u8) error{SocketOption}!void {
    std.debug.assert(handle >= 0);
    std.debug.assert(value.len >= 1);
    const length: std.c.socklen_t = @intCast(value.len);
    const result = std.c.setsockopt(handle, std.c.SOL.SOCKET, option, value.ptr, length);
    if (result != 0) return error.SocketOption;
}
