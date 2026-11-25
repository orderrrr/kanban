//! The bench's one setting on a connection's socket.

const std = @import("std");

/// Makes each read on `stream` fail with `WouldBlock` after `seconds`, so a
/// server that stops sending cannot stop the bench.
pub fn read_timeout_set(stream: std.Io.net.Stream, seconds: u16) !void {
    std.debug.assert(seconds >= 1);
    const handle = stream.socket.handle;
    std.debug.assert(handle >= 0);
    const timeout: std.c.timeval = .{ .sec = seconds, .usec = 0 };
    const bytes = std.mem.asBytes(&timeout);
    const length: std.c.socklen_t = @intCast(bytes.len);
    if (std.c.setsockopt(handle, std.c.SOL.SOCKET, std.c.SO.RCVTIMEO, bytes.ptr, length) != 0) {
        return error.SocketOption;
    }
}
