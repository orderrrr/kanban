//! One client's connection, read and written straight on its socket with the
//! socket's own timeouts (`SO_RCVTIMEO`, `SO_SNDTIMEO`), so a slow or idle
//! client holds its thread one timeout (`limits.socket_timeout_ms` in the
//! server) at most for each read or write. `std.Io`'s socket stream is not
//! used: it takes the timeout's `EAGAIN` for a bug.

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

const Client = @This();

/// Whether a write must ask not to be signalled when the client has gone:
/// on Linux, which has no socket option for it.
const send_flags: u32 = if (@hasDecl(std.c.SO, "NOSIGPIPE")) 0 else std.c.MSG.NOSIGNAL;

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
/// and write timeouts (`timeout_ms`), and on systems that have it, no
/// `SIGPIPE` when writing to a client that has gone (else it would end the
/// server). The reader and writer find the client from their own addresses,
/// so they are used where they are, inside the client, never copied out.
pub fn init(
    client: *Client,
    handle: std.posix.fd_t,
    read_buffer: []u8,
    write_buffer: []u8,
    timeout_ms: u32,
) error{SocketOption}!void {
    std.debug.assert(handle >= 0);
    std.debug.assert(read_buffer.len >= 1);
    try options_set(handle, timeout_ms);
    client.* = .{
        .handle = handle,
        .reader = .{ .vtable = &reader_vtable, .buffer = read_buffer, .seek = 0, .end = 0 },
        .writer = .{ .vtable = &writer_vtable, .buffer = write_buffer, .end = 0 },
    };
}

/// Sets the socket's read and write timeouts to `timeout_ms`, and on systems
/// that have it, no `SIGPIPE` when writing to a client that has gone (else it
/// would end the server). The stream pool calls it again on each socket it
/// takes, with its own write timeout.
pub fn options_set(handle: std.posix.fd_t, timeout_ms: u32) error{SocketOption}!void {
    std.debug.assert(handle >= 0);
    std.debug.assert(timeout_ms >= 1);
    try timeout_set(handle, std.c.SO.RCVTIMEO, timeout_ms);
    try timeout_set(handle, std.c.SO.SNDTIMEO, timeout_ms);
    if (@hasDecl(std.c.SO, "NOSIGPIPE")) {
        const on: c_int = 1;
        try option_set(handle, std.c.SO.NOSIGPIPE, std.mem.asBytes(&on));
    }
}

/// Sends all of `bytes` on `handle` in one call, waiting at most the
/// socket's write timeout once. A short send, a timed-out one, or a client
/// that has gone is `WriteFailed`: for a text that fits a socket buffer
/// whole, as the stream pool's do, only a stuck or slow client sends less,
/// and one that reads a byte at a time cannot hold the caller for a timeout
/// a byte.
pub fn send_once(handle: std.posix.fd_t, bytes: []const u8) error{WriteFailed}!void {
    std.debug.assert(handle >= 0);
    std.debug.assert(bytes.len >= 1);
    const result = std.c.send(handle, bytes.ptr, bytes.len, send_flags);
    // A signal (no handler here interrupts these threads) fails it too.
    if (result < 0) return error.WriteFailed;
    std.debug.assert(@as(usize, @intCast(result)) <= bytes.len);
    if (@as(usize, @intCast(result)) != bytes.len) return error.WriteFailed;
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
    timeout_set(client.handle, std.c.SO.RCVTIMEO, finish_read_timeout_ms) catch return;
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

/// Sets the socket's read or write timeout, `option`, to `timeout_ms`.
fn timeout_set(handle: std.posix.fd_t, option: u32, timeout_ms: u32) error{SocketOption}!void {
    std.debug.assert(timeout_ms >= 1);
    const timeout: std.c.timeval = .{
        .sec = @intCast(timeout_ms / std.time.ms_per_s),
        .usec = @intCast((timeout_ms % std.time.ms_per_s) * std.time.us_per_ms),
    };
    try option_set(handle, option, std.mem.asBytes(&timeout));
}

/// Sets the socket option `option` to `value`. A failure (the client has
/// gone, say) is `SocketOption`: `std.posix.setsockopt` would take some of
/// those failures for bugs.
fn option_set(handle: std.posix.fd_t, option: u32, value: []const u8) error{SocketOption}!void {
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
