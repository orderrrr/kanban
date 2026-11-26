//! How long a change takes to reach an open event stream (design section 4:
//! 200 ms at the 99th percentile). Streams listen on `GET /api/events` during
//! the load run, and each change is timed from its answer to each stream's
//! first event that covers it.
//!
//! The server counts each committed change and sends `id: <n>` for the
//! newest, so an event with ID n covers the server's first n changes. The
//! run's changes are the only ones its server makes, but the bench cannot
//! learn a change's number from its answer, and answers made at once can
//! come back out of commit order. So each change waits for an event whose ID
//! is at least an upper bound on its number: the changes the run had begun
//! to send when its answer came, less those already refused (a refused
//! change commits nothing). Its time is never under the real one. It is over
//! it by the time the server takes to commit and announce the changes still
//! in flight when the answer came, up to one for each client. An event that
//! came before the answer counts 0: the change reached the stream first.
//!
//! A change sent with no answer read, or answered 5xx, stays counted, as it
//! may have committed. If it did not, every later change is timed one
//! commit late, and the run's last changes show as failed deliveries; the
//! send is already a failure of its own.
//!
//! The bounds rest on the run's changes being the only ones its server
//! makes; an event ID past every change the run began is an error.

const std = @import("std");
const api = @import("api");
const load = @import("load.zig");
const log = @import("log");
const Client = @import("Client.zig");
const targets = @import("targets.zig");

/// The streams that listen during the load run (design section 4: "two
/// listening clients").
pub const stream_count: u32 = 2;
/// A stream's read waits this long, so a listener sees the stop soon after
/// it is set.
const read_wait_seconds: u16 = 1;
/// The bytes a listener holds of what it has read and not yet parsed: a join
/// text, or a few events (each under 40 bytes).
const buffer_bytes: u32 = 4096;
/// The request for the stream: the server answers only a Host that names its
/// own port.
const request_format = "GET /api/events HTTP/1.1\r\nHost: localhost:{d}\r\n\r\n";
/// What a joining stream gets after its head: its reconnect time.
const retry_text = std.fmt.comptimePrint("retry: {d}\n\n", .{api.limits.stream_retry_ms});
/// The end of an event, a heartbeat or the reconnect field.
const block_end = "\n\n";

comptime {
    // The streams join before the clients start and leave the connection
    // queue at once, handed to the stream pool, which holds them: so up to
    // `Arguments.client_count_max` clients, the whole queue, still fit it.
    std.debug.assert(stream_count <= api.limits.stream_count_max);
    std.debug.assert(std.fmt.count(request_format, .{std.math.maxInt(u16)}) <= buffer_bytes);
}

/// The pauses while the run waits for the streams to have every change, and
/// how many: 2 s in all, ten times the delivery target, so a change past it
/// is a fault, not a slow delivery.
const wait_pause_milliseconds: u32 = 10;
const wait_pause_count_max: u32 = 200;

comptime {
    const wait_milliseconds = wait_pause_milliseconds * wait_pause_count_max;
    std.debug.assert(wait_milliseconds * 1000 >= 10 * targets.delivery_microseconds_max);
}

/// The run's change sends and answers, shared by its senders and its
/// listeners under `mutex`, which also guards each listener's progress.
pub const Answers = struct {
    mutex: std.Io.Mutex = .init,
    /// One for each change the run can send; the first `answered_count` are
    /// filled, in the order the answers came. Borrowed: the run allocates
    /// and frees it.
    entries: []Entry,
    answered_count: u32 = 0,
    /// The changes begun and not refused: an upper bound on the server's
    /// commits so far.
    sent_count: u32 = 0,

    /// A committed change: when its answer came, on the awake clock, and the
    /// highest number it can have on the server.
    pub const Entry = struct { answered_at: std.Io.Timestamp, number_max: u32 };

    /// Counts a change about to be sent.
    pub fn begin(answers: *Answers, io: std.Io) void {
        answers.mutex.lockUncancelable(io);
        defer answers.mutex.unlock(io);
        std.debug.assert(answers.sent_count < answers.entries.len);
        answers.sent_count += 1;
        std.debug.assert(answers.sent_count >= answers.answered_count);
    }

    /// Takes back a change the server refused: it committed nothing.
    pub fn refuse(answers: *Answers, io: std.Io) void {
        answers.mutex.lockUncancelable(io);
        defer answers.mutex.unlock(io);
        std.debug.assert(answers.sent_count >= 1);
        answers.sent_count -= 1;
        std.debug.assert(answers.sent_count >= answers.answered_count);
    }

    /// Adds the answer of a change that committed, which came at
    /// `answered_at`. Its number is at most the changes begun and not
    /// refused by now. A refusal can lower that count after an earlier
    /// answer took it, so the bound is never under the one before: still an
    /// upper bound, and the entries' bounds rise.
    pub fn add(answers: *Answers, io: std.Io, answered_at: std.Io.Timestamp) void {
        answers.mutex.lockUncancelable(io);
        defer answers.mutex.unlock(io);
        std.debug.assert(answers.answered_count < answers.entries.len);
        std.debug.assert(answers.sent_count > answers.answered_count);
        var number_max = answers.sent_count;
        if (answers.answered_count >= 1) {
            number_max = @max(number_max, answers.entries[answers.answered_count - 1].number_max);
        }
        std.debug.assert(number_max > answers.answered_count);
        answers.entries[answers.answered_count] = .{
            .answered_at = answered_at,
            .number_max = number_max,
        };
        answers.answered_count += 1;
    }

    /// Once every send has ended, lowers each bound to the changes begun and
    /// not refused in the whole run, which no commit number can pass. A
    /// refusal still in flight when an answer came no longer leaves that
    /// answer's bound past the server's last event.
    pub fn bounds_cap(answers: *Answers, io: std.Io) void {
        answers.mutex.lockUncancelable(io);
        defer answers.mutex.unlock(io);
        std.debug.assert(answers.sent_count >= answers.answered_count);
        for (answers.entries[0..answers.answered_count]) |*entry| {
            entry.number_max = @min(entry.number_max, answers.sent_count);
        }
        if (answers.answered_count >= 1) {
            const last = answers.entries[answers.answered_count - 1];
            std.debug.assert(last.number_max <= answers.sent_count);
        }
    }

    /// The changes answered so far.
    pub fn answered_count_read(answers: *Answers, io: std.Io) u32 {
        answers.mutex.lockUncancelable(io);
        defer answers.mutex.unlock(io);
        std.debug.assert(answers.answered_count <= answers.entries.len);
        std.debug.assert(answers.answered_count <= answers.sent_count);
        return answers.answered_count;
    }
};

/// One listening stream: it reads events until `stop` is set, and records
/// the delivery time of each change an event covers.
pub const Listener = struct {
    records: *load.Records,
    answers: *Answers,
    io: std.Io,
    stop: *const std.atomic.Value(bool),
    stream: std.Io.net.Stream,
    /// The entries of `answers` it has timed, the first ones. Guarded by
    /// the answers' mutex, as is `newest`.
    delivered_count: u32 = 0,
    /// The newest event, for entries added after it; null before the first.
    newest: ?Event = null,
    buffer: [buffer_bytes]u8 = undefined,
    /// The bytes read into `buffer` and not yet parsed.
    buffered_count: u32 = 0,

    /// An event: its ID and when it came, on the awake clock.
    const Event = struct { id: u32, arrived_at: std.Io.Timestamp };

    /// Opens the stream on the server at `port`, into `listener`, and reads
    /// until it has joined: its head and its reconnect time. It then gets
    /// every change after this one.
    pub fn open(
        listener: *Listener,
        io: std.Io,
        port: u16,
        records: *load.Records,
        answers: *Answers,
        stop: *const std.atomic.Value(bool),
    ) !void {
        std.debug.assert(port >= 1);
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
        const stream = try address.connect(io, .{
            .mode = .stream,
            .protocol = .tcp,
            .timeout = .none,
        });
        errdefer stream.close(io);
        try Client.read_timeout_set(stream, read_wait_seconds);
        var request_buffer: [buffer_bytes]u8 = undefined;
        const request = std.fmt.bufPrint(&request_buffer, request_format, .{port}) catch {
            unreachable; // The longest port fits (asserted at comptime).
        };
        var write_buffer: [buffer_bytes]u8 = undefined;
        var writer = stream.writer(io, &write_buffer);
        try writer.interface.writeAll(request);
        try writer.interface.flush();
        listener.* = .{
            .records = records,
            .answers = answers,
            .io = io,
            .stop = stop,
            .stream = stream,
        };
        try listener.join_read();
        std.debug.assert(listener.delivered_count == 0);
        std.debug.assert(listener.newest == null);
    }

    pub fn close(listener: *Listener) void {
        std.debug.assert(listener.buffered_count <= buffer_bytes);
        listener.stream.close(listener.io);
    }

    /// Reads until the head and the reconnect time have come, and keeps what
    /// came after them. A server that sends anything else is `JoinRefused`.
    fn join_read(listener: *Listener) !void {
        // Each pass reads at least one byte, or fails, so the passes are
        // bounded by the buffer.
        const head_end_text = "\r\n\r\n";
        for (0..buffer_bytes) |_| {
            const read_bytes = listener.buffer[0..listener.buffered_count];
            const head_end = std.mem.indexOf(u8, read_bytes, head_end_text) orelse {
                if (try listener.read_more() == 0) return error.JoinRefused;
                continue;
            };
            if (!std.mem.startsWith(u8, read_bytes, "HTTP/1.1 200 ")) return error.JoinRefused;
            const after_head = read_bytes[head_end + head_end_text.len ..];
            if (after_head.len < retry_text.len) {
                if (try listener.read_more() == 0) return error.JoinRefused;
                continue;
            }
            if (!std.mem.startsWith(u8, after_head, retry_text)) return error.JoinRefused;
            listener.consume(@intCast(head_end + head_end_text.len + retry_text.len));
            std.debug.assert(listener.delivered_count == 0);
            std.debug.assert(listener.newest == null);
            return;
        }
        return error.JoinRefused;
    }

    /// Reads events until `stop` is set or the server closes the stream.
    /// Not bounded by a count: the run sets `stop` when its clients and the
    /// wait have ended, and each read waits at most `read_wait_seconds`.
    pub fn run(listener: *Listener) void {
        std.debug.assert(listener.buffered_count <= buffer_bytes);
        while (!listener.stop.load(.acquire)) {
            // A stream that fails or closes ends here: the run counts each
            // change it never had as a failed delivery, as it counts a failed
            // send. A failure is logged once, as it ends the stream, so its
            // cause (`EventAhead` above all: a change the run did not make)
            // reaches the operator.
            const read_count = listener.read_more() catch |read_error| switch (read_error) {
                error.WouldBlock => continue, // No event within the wait.
                else => {
                    log.Logger.err("an event stream's read failed ({t}); it stops", .{
                        read_error,
                    }, @src());
                    return;
                },
            };
            if (read_count == 0) return; // The server closed the stream.
            const arrived_at = std.Io.Clock.awake.now(listener.io);
            listener.blocks_parse(arrived_at) catch |parse_error| {
                log.Logger.err("an event stream's events are wrong ({t}); it stops", .{
                    parse_error,
                }, @src());
                return;
            };
        }
    }

    /// Reads what has come into the free end of the buffer, and gives its
    /// length: 0 when the server closed the stream.
    fn read_more(listener: *Listener) !u32 {
        if (listener.buffered_count == buffer_bytes) return error.BufferFull;
        const free = listener.buffer[listener.buffered_count..];
        std.debug.assert(free.len >= 1);
        const count = try std.posix.read(listener.stream.socket.handle, free);
        std.debug.assert(count <= free.len);
        listener.buffered_count += @intCast(count);
        return @intCast(count);
    }

    /// Takes each whole block from the buffer: an event's ID is recorded as
    /// delivered at `arrived_at`; a heartbeat is skipped.
    fn blocks_parse(listener: *Listener, arrived_at: std.Io.Timestamp) !void {
        std.debug.assert(listener.buffered_count <= buffer_bytes);
        for (0..buffer_bytes) |_| {
            const read_bytes = listener.buffer[0..listener.buffered_count];
            const end = std.mem.indexOf(u8, read_bytes, block_end) orelse return;
            const block = read_bytes[0..end];
            if (std.mem.startsWith(u8, block, "id: ")) {
                const line_end = std.mem.indexOfScalar(u8, block, '\n') orelse block.len;
                const id = std.fmt.parseInt(u32, block["id: ".len..line_end], 10) catch {
                    return error.EventMalformed;
                };
                try listener.deliver(.{ .id = id, .arrived_at = arrived_at });
            }
            listener.consume(@intCast(end + block_end.len));
        }
        unreachable; // Each pass takes at least one byte from the buffer.
    }

    /// Drops the first `count` bytes of the buffer.
    fn consume(listener: *Listener, count: u32) void {
        std.debug.assert(count <= listener.buffered_count);
        const buffered_before = listener.buffered_count;
        const rest = listener.buffer[count..listener.buffered_count];
        std.mem.copyForwards(u8, listener.buffer[0..rest.len], rest);
        listener.buffered_count = @intCast(rest.len);
        std.debug.assert(listener.buffered_count == buffered_before - count);
    }

    /// Takes `event` and times each change it covers. The server's IDs rise
    /// (`EventOutOfOrder` when one does not) and never pass the changes
    /// begun and not refused (`EventAhead`, which a change the run did not
    /// make would cause: the run must be its server's only changes).
    fn deliver(listener: *Listener, event: Event) !void {
        const answers = listener.answers;
        answers.mutex.lockUncancelable(listener.io);
        defer answers.mutex.unlock(listener.io);
        if (listener.newest) |newest| {
            if (event.id <= newest.id) return error.EventOutOfOrder;
        }
        if (event.id > answers.sent_count) return error.EventAhead;
        // Entries added since the last event that it already covered.
        listener.deliver_locked();
        listener.newest = event;
        listener.deliver_locked();
        std.debug.assert(listener.newest.?.id == event.id);
    }

    /// Under the answers' mutex: times each entry the newest event covers,
    /// in order, from its answer to that event, or 0 when the event came
    /// first.
    fn deliver_locked(listener: *Listener) void {
        const answers = listener.answers;
        std.debug.assert(listener.delivered_count <= answers.answered_count);
        const newest = listener.newest orelse return;
        while (listener.delivered_count < answers.answered_count) {
            const entry = &answers.entries[listener.delivered_count];
            if (entry.number_max > newest.id) return;
            const duration = entry.answered_at.durationTo(newest.arrived_at).toMicroseconds();
            const duration_clamped = std.math.clamp(duration, 0, std.math.maxInt(u32));
            const duration_microseconds: u32 = @intCast(duration_clamped);
            listener.records.record(listener.io, .sse_delivery, duration_microseconds);
            listener.delivered_count += 1;
        }
        std.debug.assert(listener.delivered_count == answers.answered_count);
    }

    /// The newest event's ID, null before the first, read under the
    /// answers' mutex.
    pub fn event_id_newest_read(listener: *Listener) ?u32 {
        listener.answers.mutex.lockUncancelable(listener.io);
        defer listener.answers.mutex.unlock(listener.io);
        const newest = listener.newest orelse return null;
        std.debug.assert(newest.id >= 1);
        // An ID never passes the changes begun (`deliver`).
        std.debug.assert(newest.id <= listener.answers.sent_count);
        return newest.id;
    }

    /// The entries this listener has timed, read under the answers' mutex
    /// after it times any its newest event already covers.
    pub fn delivered_count_read(listener: *Listener) u32 {
        const answers = listener.answers;
        answers.mutex.lockUncancelable(listener.io);
        defer answers.mutex.unlock(listener.io);
        listener.deliver_locked();
        std.debug.assert(listener.delivered_count <= answers.answered_count);
        return listener.delivered_count;
    }
};

/// Waits until every listener has had every change the run's answers
/// counted, or for the wait's limit.
pub fn wait(io: std.Io, listeners: *[stream_count]Listener, answers: *Answers) void {
    const change_count = answers.answered_count_read(io);
    std.debug.assert(change_count <= answers.entries.len);
    for (0..wait_pause_count_max) |_| {
        var waiting_count: u32 = 0;
        for (listeners) |*listener| {
            if (listener.delivered_count_read() < change_count) waiting_count += 1;
        }
        std.debug.assert(waiting_count <= stream_count);
        if (waiting_count == 0) return;
        // The bench never cancels.
        io.sleep(.fromMilliseconds(wait_pause_milliseconds), .awake) catch unreachable;
    }
}

/// A time `milliseconds` after an arbitrary start, for the tests.
fn test_at(milliseconds: u32) std.Io.Timestamp {
    return .fromNanoseconds(@as(i96, milliseconds) * std.time.ns_per_ms + std.time.ns_per_s);
}

// Worked by hand. Three changes begin; A answers at 10 ms with a bound of 3.
// B is refused, which lowers the count to 2, but C, answering at 12 ms,
// keeps the bound of 3. Only A and C committed, so the server's events stop
// at 2: event 1 (11 ms) and event 2 (15 ms) cover neither, until the bounds
// are capped at the run's 2 changes; then event 2 covers both, A in 5 ms and
// C in 3 ms. D begins; event 3 comes at 20 ms, before D's answer at 21 ms,
// so D counts 0. An ID that does not rise, or that passes the changes
// begun, is the server's fault.
test "each change is timed to the first event its bound reaches" {
    const io = std.testing.io;
    const records = try std.testing.allocator.create(load.Records);
    defer std.testing.allocator.destroy(records);
    records.* = .{};
    var entries: [4]Answers.Entry = undefined;
    var answers: Answers = .{ .entries = &entries };
    var stop: std.atomic.Value(bool) = .init(false);
    var listener: Listener = .{
        .records = records,
        .answers = &answers,
        .io = io,
        .stop = &stop,
        .stream = undefined,
    };
    const histogram = records.histograms.getPtr(.sse_delivery);
    for (0..3) |_| answers.begin(io);
    answers.add(io, test_at(10));
    answers.refuse(io);
    answers.add(io, test_at(12));
    try std.testing.expectEqual(3, entries[1].number_max);
    try listener.deliver(.{ .id = 1, .arrived_at = test_at(11) });
    try listener.deliver(.{ .id = 2, .arrived_at = test_at(15) });
    try std.testing.expectEqual(0, histogram.total_count);
    answers.bounds_cap(io);
    try std.testing.expectEqual(2, listener.delivered_count_read());
    try std.testing.expectEqual(2, histogram.total_count);
    try std.testing.expectEqual(5_000, histogram.duration_max());
    try std.testing.expectEqual(1, histogram.counts[300]);
    answers.begin(io);
    try listener.deliver(.{ .id = 3, .arrived_at = test_at(20) });
    answers.add(io, test_at(21));
    try std.testing.expectEqual(3, listener.delivered_count_read());
    try std.testing.expectEqual(3, histogram.total_count);
    try std.testing.expectEqual(1, histogram.counts[0]);
    const repeated: Listener.Event = .{ .id = 3, .arrived_at = test_at(30) };
    try std.testing.expectError(error.EventOutOfOrder, listener.deliver(repeated));
    const ahead: Listener.Event = .{ .id = 5, .arrived_at = test_at(30) };
    try std.testing.expectError(error.EventAhead, listener.deliver(ahead));
}
