//! The fixed memory of one request thread: its buffers and its space for one
//! store call's result. The server makes one worker for each reader at
//! start-up and keeps them off the threads' stacks: a page of 20 decisions
//! alone is about 512 KB, and a page of 50 comments about 400 KB.

const std = @import("std");
const store = @import("store");
const limits = @import("limits.zig");

/// The socket reader's buffer, which holds the request's head. Reading the
/// body reuses it, so the head's text is valid only until then.
head_buffer: [limits.head_bytes_max]u8,
/// The request target (path and query), copied out of the head before the
/// body is read, so the route's IDs and query outlast the head.
target_buffer: [limits.target_bytes_max]u8,
/// The request's body. A web file, which has none, is read through it.
body_buffer: [limits.body_bytes_max]u8,
/// The memory the body's JSON parse may use. Until the body is read, it is
/// also the body reader's transfer buffer: the body is copied out whole
/// before any parse. A web file, which has no body to parse, goes out
/// through it.
parse_buffer: [limits.parse_bytes_max]u8,
/// The socket writer's buffer. A JSON answer goes through it straight:
/// `respondStreaming` with an empty buffer of its own and no transfer
/// encoding, as the connection closes after the answer. A web file gives its
/// length, and its body writer has the parse buffer, as a file streams from
/// one buffer into another.
answer_buffer: [limits.answer_buffer_bytes]u8,
/// The result of the request's one store call.
result: Result,

/// The result of one store call: only one is in use at a time.
pub const Result = union {
    level: store.levels.Level,
    column_page: store.levels.ColumnPage,
    comment_page: store.levels.CommentPage,
    ticket_trail: TicketTrail,
    ticket: store.Ticket,
    comment: store.Comment,
    decision: store.Decision,
    decision_page: store.decisions.Page,
    search_page: store.search.Page,
};

/// A ticket and the tickets above it, as `get_ticket` reads them.
pub const TicketTrail = struct { ticket: store.Ticket, trail: store.Trail };

const Worker = @This();

comptime {
    // A worker and its thread's stack fit the request thread's memory.
    std.debug.assert(@sizeOf(Worker) + limits.thread_stack_bytes <= limits.request_kib_max * 1024);
}
