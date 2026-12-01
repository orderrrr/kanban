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
/// The longest request target (path and query) a route takes: it holds the
/// longest search, 100 characters of 4 bytes each, percent-encoded, which is
/// 1,214 bytes (checked below), rounded up to 2 KiB. The target is copied
/// out of the head before the body is read, as reading the body reuses the
/// head's buffer. A longer target is a malformed request. The limit counts the
/// target as sent, before the query is decoded and trimmed, so spaces round a
/// query count too: a search of 100 four-byte characters with more than 278
/// spaces sent as `%20` round it is malformed, though its trimmed query fits.
pub const target_bytes_max: u32 = 2 * 1024;
/// The stack of one request thread, and of the accept thread and the stream
/// thread. A request thread's large memory is in its worker, not on
/// the stack. Measured by the TCP tests: a Debug build overflows at
/// 512 KiB in SQLite's parser, on the first prepare of a statement, and
/// passes at 576 KiB; Release builds pass at 128 KiB. 1 MiB gives Debug
/// about twice its need.
pub const thread_stack_bytes: u32 = 1024 * 1024;
/// The longest request head: the request line and every header.
pub const head_bytes_max: u32 = 16 * 1024;
/// How long one read from, or one write to, a client's socket may wait, once
/// its first byte has come (each read gets its own wait, so a client that
/// sends a little at a time can hold its thread longer). A client that sends
/// nothing has `first_byte_timeout_ms`.
pub const socket_timeout_ms: u32 = 10_000;
/// How long a new connection may wait before its first byte: a browser's
/// spare connection, which sends nothing, then frees its request thread
/// within a second, not the full `socket_timeout_ms`.
pub const first_byte_timeout_ms: u32 = 1_000;
/// The accepted connections that may wait for a request thread. One more is
/// answered `503` at once.
pub const connection_queue_count: u32 = 64;
/// The event streams (`GET /api/events`) open at once, each in its own slot
/// of the stream pool. One more is answered `503` (design section 5).
pub const stream_count_max: u32 = 64;
/// How often the stream thread writes the comment line `:` to every stream,
/// and checks for streams whose client has left: often enough that a closed
/// tab frees its slot soon, and that a proxy keeps an idle stream open.
pub const stream_heartbeat_ms: u32 = 15_000;
/// How long one write to an event stream may wait. Each write is a few bytes,
/// which a reading client's socket buffer takes at once, so only a stuck
/// client waits this long; it is short because the one stream thread writes
/// every stream, and a stuck one holds the others back.
pub const stream_write_timeout_ms: u32 = 1_000;
/// How long a browser waits to reconnect a stream that dropped, sent as the
/// stream's `retry` field: after a server restart, the page comes back in
/// about a second, not after the browser's own default (15 s in Zen).
pub const stream_retry_ms: u32 = 1_000;
/// The stream pool's fixed memory, at most: its slots, made once with the
/// server. Each slot holds a socket and a few numbers, never a buffer, as
/// each write is a short text sent straight to the socket. `Streams` checks
/// it.
pub const streams_kib_max: u32 = 16;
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
/// threads: the accept thread, the stream thread, the store's checkpointer
/// (its cache and stack), SQLite's own memory (schemas, statements, the WAL
/// index, in-memory sorts), the live event streams and the binary.
/// The design's bench measures the real total.
pub const other_kib_reserve: u32 = 24 * 1024;
/// The longest JSON escape of one character: a surrogate pair such as
/// `\uD83D\uDE00`.
const escape_bytes_max: u32 = 12;

comptime {
    // The longest search's target fits: each byte of a 4-byte character is
    // sent as `%XX`.
    const search_target_bytes_max =
        "/api/search?q=".len + board.limits.search_query_chars_max * 4 * "%XX".len;
    std.debug.assert(search_target_bytes_max == 1_214);
    std.debug.assert(search_target_bytes_max <= target_bytes_max);
    // The spaces sent as `%20` that fit round it, as `target_bytes_max` says.
    std.debug.assert(@divFloor(target_bytes_max - search_target_bytes_max, "%20".len) == 278);
    // The longest description's body fits even when a client escapes every
    // character.
    const description_body_bytes_max =
        "{\"description\":\"\"}".len + board.limits.description_chars_max * escape_bytes_max;
    std.debug.assert(description_body_bytes_max <= body_bytes_max);
    std.debug.assert(socket_timeout_ms >= 1_000);
    // A search stops at its time limit well inside a client's wait.
    std.debug.assert(board.limits.search_milliseconds_max * 2 <= socket_timeout_ms);
    // A write timeout of 0 would mean none: one stuck client would stop
    // every stream.
    std.debug.assert(stream_write_timeout_ms >= 1);
    // One stuck write ends before the next heartbeat is due. If every stream
    // is stuck at once, one pass of the stream thread takes about
    // `stream_count_max` × `stream_write_timeout_ms` (64 s): each stuck
    // stream is closed after its first timeout. A client that reads slowly
    // can make each of its writes in the pass wait just under the timeout:
    // a stream that joins in a pass with a change and a heartbeat gets three
    // (head, event, heartbeat), a live one two at most; so three times that
    // at worst. A stop ends the pass at its next stream.
    std.debug.assert(stream_write_timeout_ms < stream_heartbeat_ms);
    // A stream waits on a stuck client less than a request does.
    std.debug.assert(stream_write_timeout_ms < socket_timeout_ms);
    // A reconnect time near 0 would make every open page reconnect in a
    // tight loop while the server is down; under the heartbeat, a dropped
    // stream comes back before the next one is due.
    std.debug.assert(stream_retry_ms >= 100);
    std.debug.assert(stream_retry_ms < stream_heartbeat_ms);
    // After a restart, every stream's browser reconnects at about the same
    // moment, `stream_retry_ms` after the drop: the whole burst waits in the
    // queue, as a `503` ends an `EventSource` for good.
    std.debug.assert(connection_queue_count >= stream_count_max);
    // A timeout of 0 would mean none, and a silent connection must free its
    // thread sooner than a client that has begun.
    std.debug.assert(first_byte_timeout_ms >= 1);
    std.debug.assert(first_byte_timeout_ms < socket_timeout_ms);
    std.debug.assert(stream_count_max >= 1);
    // The stream pool and the checkpointer are part of the memory beyond the
    // request threads.
    std.debug.assert(streams_kib_max + store.Checkpointer.memory_kib_max <= other_kib_reserve);
    // Every request thread can have a connection waiting for it.
    std.debug.assert(connection_queue_count >= store.Store.reader_count_max);
    std.debug.assert(port_default >= port_min);
    // One request thread for each reader fits the memory target beside the
    // store's caches and the reserve (`Worker` checks a thread's own memory).
    std.debug.assert(store.Store.cache_kib_max +
        store.Store.reader_count_max * request_kib_max + other_kib_reserve <=
        store.settings.memory_kib_max);
}
