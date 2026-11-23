//! The HTTP layer's limits: what one request may hold, and how long and how
//! many connections may wait. They are not board rules, so the page does not
//! share them (the board's are in `board.limits`). The design, sections 4 and
//! 8, gives the targets.

const std = @import("std");
const board = @import("board");
const store = @import("store");

/// The longest request body. It holds the longest text a request carries, a
/// description, even with every character escaped.
pub const body_bytes_max: u32 = 64 * 1024;
/// The memory one body's JSON parse may use: the copy of a string grows to
/// about 1.5 times its length while it is decoded, so twice the body holds
/// any body's copies.
pub const parse_bytes_max: u32 = 2 * body_bytes_max;
/// The socket writer's buffer, which every answer goes through: it goes to
/// the socket each time it fills, so no answer needs a buffer of its own size.
pub const answer_buffer_bytes: u32 = 16 * 1024;
/// The longest request target (path and query) a route takes. The target is
/// copied out of the head before the body is read, as reading the body
/// reuses the head's buffer. A longer target is a malformed request.
pub const target_bytes_max: u32 = 1024;
/// The stack of one request thread. Its large memory is in its worker, not on
/// the stack. Measured by the TCP tests: a Debug build overflows at
/// 512 KiB in SQLite's parser, on the first prepare of a statement, and
/// passes at 576 KiB; Release builds pass at 128 KiB. 1 MiB gives Debug
/// about twice its need.
pub const thread_stack_bytes: u32 = 1024 * 1024;
/// The longest request head: the request line and every header.
pub const head_bytes_max: u32 = 16 * 1024;
/// How long one read from, or one write to, a client's socket may wait: an
/// idle client holds a request thread for this long at most (each read gets
/// its own wait, so one that sends a little at a time can hold it longer).
pub const socket_timeout_ms: u32 = 10_000;
/// The accepted connections that may wait for a request thread. One more is
/// answered `503` at once.
pub const connection_queue_count: u32 = 64;
/// The port when `--port` is not given.
pub const port_default: u16 = 4180;
/// The lowest port the server listens on: a browser leaves port 80 out of
/// its Host header, which the Host check would then refuse, and the ports
/// below 1,024 are the system's.
pub const port_min: u16 = 1024;
/// The fixed memory of one request thread, at most: its stack and its worker
/// (its head, target, body, JSON parse and answer buffers, and its space for
/// one store call's result), made at start-up. `Worker` checks it.
pub const request_kib_max: u32 = 2 * 1024;
/// The memory the server holds beyond the page caches and the request
/// threads: the accept thread, SQLite's own memory (schemas, statements, the
/// WAL index, in-memory sorts), the live event streams and the binary.
/// The design's bench measures the real total.
pub const other_kib_reserve: u32 = 24 * 1024;
/// The longest JSON escape of one character: a surrogate pair such as
/// `\uD83D\uDE00`.
const escape_bytes_max: u32 = 12;

comptime {
    // The longest description's body fits even when a client escapes every
    // character.
    const description_body_bytes_max =
        "{\"description\":\"\"}".len + board.limits.description_chars_max * escape_bytes_max;
    std.debug.assert(description_body_bytes_max <= body_bytes_max);
    std.debug.assert(socket_timeout_ms >= 1_000);
    // Every request thread can have a connection waiting for it.
    std.debug.assert(connection_queue_count >= store.Store.reader_count_max);
    std.debug.assert(port_default >= port_min);
    // One request thread for each reader fits the memory target beside the
    // store's caches and the reserve (`Worker` checks a thread's own memory).
    std.debug.assert(store.Store.cache_kib_max +
        store.Store.reader_count_max * request_kib_max + other_kib_reserve <=
        store.settings.memory_kib_max);
}
