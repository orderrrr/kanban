//! Socket options, and the flags each write needs, on a raw handle: the
//! server's client connections, its stream pool, its listener, the bench and
//! the tests all set them here, so one implementation checks every
//! `setsockopt` result.

const std = @import("std");

/// A socket's read and write timeouts, named, so the two cannot be swapped.
pub const Timeouts = struct { read_timeout_ms: u32, write_timeout_ms: u32 };

/// Which of a socket's two timeouts `timeout_set` sets. An enum, not the
/// `SO` constant, as those are untyped and could take the timeout's place.
pub const Direction = enum { read, write };

/// The flags each write passes: `MSG.NOSIGNAL` where the system has no
/// `SO.NOSIGPIPE` (Linux), so a write to a peer that has gone raises no
/// `SIGPIPE`; elsewhere none, as `options_set` sets `SO.NOSIGPIPE`.
pub const send_flags: u32 = if (@hasDecl(std.c.SO, "NOSIGPIPE")) 0 else std.c.MSG.NOSIGNAL;

/// Sets the socket's read and write timeouts, and on systems that have it,
/// no `SIGPIPE` when writing to a peer that has gone (else it would end the
/// server).
pub fn options_set(handle: std.posix.fd_t, timeouts: Timeouts) error{SocketOption}!void {
    std.debug.assert(handle >= 0);
    std.debug.assert(timeouts.read_timeout_ms >= 1);
    std.debug.assert(timeouts.write_timeout_ms >= 1);
    try timeout_set(handle, .read, timeouts.read_timeout_ms);
    try timeout_set(handle, .write, timeouts.write_timeout_ms);
    if (@hasDecl(std.c.SO, "NOSIGPIPE")) {
        const on: c_int = 1;
        try option_set(handle, std.c.SO.NOSIGPIPE, std.mem.asBytes(&on));
    }
}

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
