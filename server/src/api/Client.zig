//! One client's connection, read and written straight on its socket with the
//! socket's own timeouts (`SO_RCVTIMEO`, `SO_SNDTIMEO`), so a slow client
//! holds its thread one timeout (`limits.socket_timeout_ms` in the server) at
//! most for each read or write, and one that sends nothing holds it
//! `limits.first_byte_timeout_ms`. `std.Io`'s socket stream is not used: it
//! takes the timeout's `EAGAIN` for a bug.

const std = @import("std");
const limits = @import("limits.zig");

/// The socket, which the caller opened and closes.
handle: std.posix.fd_t,
/// Reads the request; its buffer holds the head.
reader: std.Io.Reader,
/// Writes the answer through its buffer.
writer: std.Io.Writer,
/// Set when a write timed out or found the client gone: the client is stuck
/// or has left, so nothing more is sent or read.
write_failed: bool = false,
/// The read timeout to set once the first byte has come: until then a read
/// waits only `limits.first_byte_timeout_ms`, so a connection that sends
/// nothing frees its thread soon. Null once it is set.
read_timeout_pending_ms: ?u32,

const Client = @This();

/// A connection's socket settings: its read and write timeout (the first read
/// waits at most `limits.first_byte_timeout_ms`), and its send buffer (see
/// `Server.Options.send_buffer_bytes`).
pub const Settings = struct { timeout_ms: u32, send_buffer_bytes: ?u32 = null };

/// A socket's read and write timeouts, named, so the two cannot be swapped.
pub const Timeouts = struct { read_timeout_ms: u32, write_timeout_ms: u32 };

/// Which of a socket's two timeouts `timeout_set` sets. An enum, not the
/// `SO` constant, as those are untyped and could take the timeout's place.
pub const Direction = enum { read, write };

/// Whether a write must ask not to be signalled when the client has gone:
/// on Linux, which has no socket option for it.
pub const send_flags: u32 = if (@hasDecl(std.c.SO, "NOSIGPIPE")) 0 else std.c.MSG.NOSIGNAL;

/// How long `finish` waits for each read of what the client still sends:
/// short, as nothing is owed to that client any more.
const finish_read_timeout_ms: u32 = 100;
/// The most reads `finish` makes, so it drops at most `body_bytes_max` and
/// waits `finish_read_count_max` × `finish_read_timeout_ms` at most.
const finish_read_count_max: u32 = 16;
const finish_read_bytes: u32 = limits.body_bytes_max / finish_read_count_max;

/// The reader reads the socket; for the rest, std's own buffering, named here
/// so a change in std's defaults cannot change it unseen.
const reader_vtable: std.Io.Reader.VTable = .{
    .stream = stream,
    .discard = std.Io.Reader.defaultDiscard,
    .readVec = std.Io.Reader.defaultReadVec,
    .rebase = std.Io.Reader.defaultRebase,
};
/// The writer writes the socket; for the rest, std's own buffering, named
/// here as the reader's is. No file is sent straight to the socket.
const writer_vtable: std.Io.Writer.VTable = .{
    .drain = drain,
    .sendFile = std.Io.Writer.unimplementedSendFile,
    .flush = std.Io.Writer.defaultFlush,
    .rebase = std.Io.Writer.defaultRebase,
};

comptime {
    std.debug.assert(finish_read_count_max * finish_read_bytes == limits.body_bytes_max);
}

/// Sets up `client` on `handle` in place, reading through `read_buffer` and
/// writing through `write_buffer`, and sets the socket's options: the read
/// and write timeouts (`settings.timeout_ms`, but at most
/// `limits.first_byte_timeout_ms` for the first byte), the send buffer when
/// `settings.send_buffer_bytes` is set, and on systems that have it, no
/// `SIGPIPE` when writing to a client that has gone (else it would end the
/// server). The reader and writer find the client from their own addresses,
/// so they are used where they are, inside the client, never copied out.
pub fn init(
    client: *Client,
    handle: std.posix.fd_t,
    read_buffer: []u8,
    write_buffer: []u8,
    settings: Settings,
) error{SocketOption}!void {
    std.debug.assert(handle >= 0);
    std.debug.assert(read_buffer.len >= 1);
    std.debug.assert(settings.timeout_ms >= 1);
    // The read timeout is shortened for the first byte, on purpose; the
    // first read lengthens it again (`read_timeout_pending_ms`).
    const first_read_timeout_ms = @min(limits.first_byte_timeout_ms, settings.timeout_ms);
    try options_set(handle, .{
        .read_timeout_ms = first_read_timeout_ms,
        .write_timeout_ms = settings.timeout_ms,
    });
    if (settings.send_buffer_bytes) |bytes| {
        std.debug.assert(bytes >= 1);
        std.debug.assert(bytes <= std.math.maxInt(c_int));
        const value: c_int = @intCast(bytes);
        try option_set(handle, std.c.SO.SNDBUF, std.mem.asBytes(&value));
    }
    client.* = .{
        .handle = handle,
        .reader = .{ .vtable = &reader_vtable, .buffer = read_buffer, .seek = 0, .end = 0 },
        .writer = .{ .vtable = &writer_vtable, .buffer = write_buffer, .end = 0 },
        // Nothing to set later when the first read already has the full time
        // (a short timeout, in tests).
        .read_timeout_pending_ms = if (first_read_timeout_ms < settings.timeout_ms)
            settings.timeout_ms
        else
            null,
    };
}

/// Sets the socket's read and write timeouts, and on systems that have it,
/// no `SIGPIPE` when writing to a client that has gone (else it would end the
/// server). The stream pool calls it again on each socket it takes, with its
/// own write timeout for both.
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

/// Ends the connection well after the answer: it sends what is left, says it
/// sends no more, then drops what the client still sends, briefly (at most
/// `finish_read_count_max` short reads). Closing with unread bytes would send
/// a reset, which can lose an answer given before the body was read (a
/// `403`, a `413`). A client whose write failed is stuck or gone: nothing
/// more is tried, so it holds the thread one timeout at most.
pub fn finish(client: *Client) void {
    if (client.write_failed) return;
    client.writer.flush() catch return; // The client left, or stopped reading.
    std.debug.assert(client.writer.end == 0);
    // The short wait is set first: some systems refuse an option on a socket
    // that has shut down its sending side.
    timeout_set(client.handle, .read, finish_read_timeout_ms) catch return;
    // A shutdown that fails means the client has gone: nothing to drop.
    if (std.c.shutdown(client.handle, std.c.SHUT.WR) != 0) return;
    var dropped: [finish_read_bytes]u8 = undefined;
    for (0..finish_read_count_max) |_| {
        const read_bytes = std.posix.read(client.handle, &dropped) catch return;
        if (read_bytes == 0) return;
    }
}

/// Ends a connection the server refused (`503`) without waiting on the
/// client at all: the refusal runs on the one accept thread. It sends the
/// answer, says it sends no more, and drops only what has already arrived.
/// A body still arriving may then turn the close into a reset; under load,
/// for a refusal, that is the price of never stalling the accepts.
pub fn finish_refused(client: *Client) void {
    if (client.write_failed) return;
    client.writer.flush() catch return; // The client left, or stopped reading.
    if (std.c.shutdown(client.handle, std.c.SHUT.WR) != 0) return; // The client left.
    var dropped: [finish_read_bytes]u8 = undefined;
    const result = std.c.recv(client.handle, &dropped, dropped.len, std.c.MSG.DONTWAIT);
    // Whatever came, or nothing: the socket closes next either way.
    std.debug.assert(result <= @as(isize, dropped.len));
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

/// Sets the socket option `option` to `value`. A failure (the client has
/// gone, say) is `SocketOption`: `std.posix.setsockopt` would take some of
/// those failures for bugs.
pub fn option_set(handle: std.posix.fd_t, option: u32, value: []const u8) error{SocketOption}!void {
    std.debug.assert(handle >= 0);
    std.debug.assert(value.len >= 1);
    const length: std.c.socklen_t = @intCast(value.len);
    const result = std.c.setsockopt(handle, std.c.SOL.SOCKET, option, value.ptr, length);
    if (result != 0) return error.SocketOption;
}

fn stream(
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    limit: std.Io.Limit,
) std.Io.Reader.StreamError!usize {
    const client: *Client = @alignCast(@fieldParentPtr("reader", reader));
    const destination = limit.slice(try writer.writableSliceGreedy(1));
    // A zero limit asks for nothing: a read of 0 bytes would look like the
    // end of the connection.
    if (destination.len == 0) return 0;
    // A timed-out read (`WouldBlock`), a reset or any other fault ends it.
    const read_bytes = std.posix.read(client.handle, destination) catch return error.ReadFailed;
    if (read_bytes == 0) return error.EndOfStream;
    std.debug.assert(read_bytes <= destination.len);
    // The client has begun, so the rest of its request gets the full time.
    if (client.read_timeout_pending_ms) |timeout_ms| {
        // `init` sets it only when the first byte's timeout is shorter.
        std.debug.assert(timeout_ms > limits.first_byte_timeout_ms);
        timeout_set(client.handle, .read, timeout_ms) catch return error.ReadFailed;
        client.read_timeout_pending_ms = null;
    }
    writer.advance(read_bytes);
    return read_bytes;
}

fn drain(writer: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
    const client: *Client = @alignCast(@fieldParentPtr("writer", writer));
    std.debug.assert(data.len >= 1);
    try client.drain_send(writer.buffered());
    writer.end = 0;
    var consumed_bytes: usize = 0;
    for (data[0 .. data.len - 1]) |bytes| {
        try client.drain_send(bytes);
        consumed_bytes += bytes.len;
    }
    const pattern = data[data.len - 1];
    std.debug.assert(writer.end == 0);
    consumed_bytes += try client.drain_splat(writer.buffer, pattern, splat);
    std.debug.assert(writer.end == 0);
    return consumed_bytes;
}

/// Sends `pattern` `splat` times, batched through `buffer` (empty after the
/// buffered bytes went out) when it holds more than one copy. Gives the
/// bytes sent.
fn drain_splat(
    client: *Client,
    buffer: []u8,
    pattern: []const u8,
    splat: usize,
) error{WriteFailed}!usize {
    std.debug.assert(!client.write_failed);
    if (pattern.len == 0) return 0;
    const copies_per_send = buffer.len / pattern.len;
    if (copies_per_send <= 1) {
        for (0..splat) |_| try client.drain_send(pattern);
        return pattern.len * splat;
    }
    var copies_left = splat;
    while (copies_left > 0) {
        const copies = @min(copies_left, copies_per_send);
        for (0..copies) |copy| @memcpy(buffer[copy * pattern.len ..][0..pattern.len], pattern);
        try client.drain_send(buffer[0 .. copies * pattern.len]);
        copies_left -= copies;
    }
    std.debug.assert(copies_left == 0);
    return pattern.len * splat;
}

/// Sends all of `bytes`. A timed-out write, or a client that has gone, is
/// `WriteFailed`, and marks the client so nothing more is tried.
fn drain_send(client: *Client, bytes: []const u8) error{WriteFailed}!void {
    std.debug.assert(!client.write_failed);
    var sent_bytes: usize = 0;
    // Each pass sends a byte at least, or is interrupted by a signal (no
    // handler here interrupts these threads); a run of interruptions fails
    // the write rather than hang.
    for (0..2 * bytes.len + 1) |_| {
        if (sent_bytes == bytes.len) return;
        const rest = bytes[sent_bytes..];
        const result = std.c.send(client.handle, rest.ptr, rest.len, send_flags);
        if (result < 0) {
            switch (std.posix.errno(result)) {
                .INTR => continue,
                else => {
                    client.write_failed = true;
                    return error.WriteFailed;
                },
            }
        }
        std.debug.assert(@as(usize, @intCast(result)) <= rest.len);
        sent_bytes += @intCast(result);
    }
    if (sent_bytes == bytes.len) return;
    client.write_failed = true;
    return error.WriteFailed;
}
