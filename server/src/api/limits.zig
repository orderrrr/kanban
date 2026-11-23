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
/// The longest request head: the request line and every header.
pub const head_bytes_max: u32 = 16 * 1024;
/// How long one read from, or one write to, a client's socket may wait, so a
/// slow or idle client holds a request thread for this long at most.
pub const socket_timeout_ms: u32 = 10_000;
/// The accepted connections that may wait for a request thread. One more is
/// answered `503` at once.
pub const connection_queue_count: u32 = 64;
/// The port when `--port` is not given.
pub const port_default: u16 = 4180;
/// The fixed memory of one request thread, at most: its stack, its head, body
/// and JSON parse buffers, and its space for one read's page. The thread and
/// its worker (made at start-up) are checked against it.
pub const request_kib_max: u32 = 2 * 1024;
/// The memory the server holds beyond the page caches and the request
/// threads: the accept thread, SQLite's own memory (schemas, statements, the
/// WAL index, in-memory sorts), the event streams (M21) and the binary.
/// The bench (M20) measures the real total.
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
    std.debug.assert(port_default >= 1024);
    // A request thread's head and body fit its memory, and one such thread
    // for each reader fits the memory target beside the store's caches and
    // the reserve.
    std.debug.assert(head_bytes_max + body_bytes_max + parse_bytes_max <= request_kib_max * 1024);
    std.debug.assert(store.Store.cache_kib_max +
        store.Store.reader_count_max * request_kib_max + other_kib_reserve <=
        store.settings.memory_kib_max);
}
