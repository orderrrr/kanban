//! The load run (design section 4): `client_count` client threads send the
//! load mix to a server for `duration_seconds`, each at its own fixed times,
//! and record each operation's times. Any send with no answer, or an answer
//! that is not 2xx, is a failure.

const std = @import("std");
const api = @import("api");
const board = @import("board");
const sqlite = @import("sqlite");
const Arguments = @import("Arguments.zig");
const Client = @import("Client.zig");
const Cursor = @import("Cursor.zig");
const Histogram = @import("Histogram.zig");
const Mix = @import("Mix.zig");
const Pacing = @import("Pacing.zig");
const Rereader = @import("Rereader.zig");
const Shape = @import("Shape.zig");
const SlowSends = @import("SlowSends.zig");
const ServerProcess = @import("ServerProcess.zig");
const seed = @import("seed.zig");
const delivery = @import("delivery.zig");
const scan = @import("scan.zig");
const targets = @import("targets.zig");
const bench_options = @import("bench_options");

/// What a run is given.
pub const Options = struct {
    /// The port of the server under load.
    port: u16,
    /// The board in the server's file.
    shape: *const Shape,
    duration_seconds: u16,
    client_count: u8,
};

/// What a run measured, shared by its client threads under `mutex`: one set
/// for the run, not one for each thread, at about 9 MB. It is made in place,
/// once, on the heap, with `records.* = .{}`, as a histogram is too large to
/// copy: Zig writes the defaults straight into `records`, with no copy on the
/// stack.
pub const Records = struct {
    histograms: std.EnumArray(targets.Operation, Histogram) = .initFill(.{}),
    /// Sends with no answer read, an answer that is not 2xx, or one whose ID
    /// or cursor cannot be read.
    failure_counts: std.EnumArray(targets.Operation, u32) = .initFill(0),
    /// Creates, adds and removes whose result is not known, and what a client
    /// still held at the end and could not remove. Each may have changed the
    /// board's size, so the next run may build a new file (it does when the
    /// totals changed).
    changed_count: u32 = 0,
    /// Sends held up by their client's own previous answer, timed from when
    /// they were due, less their connect (`Pacing.Moments.timed_from`): how
    /// often the server's answers made the clients fall behind. A held-up
    /// send whose connect fails is counted as failed, not here.
    held_up_count: u32 = 0,
    /// Connects over `SlowSends.threshold_microseconds`, left out of every
    /// send's time (`Pacing.Moments.connect_at`): whether the operating
    /// system's delay to a new connect is still there (M22.3).
    connect_slow_count: u32 = 0,
    /// The load's slow sends, for lining up with the server's log.
    slow_sends: SlowSends = .{},
    mutex: std.Io.Mutex = .init,

    /// Counts one send of `operation` that took `duration_microseconds`.
    /// Senders on several threads share `records`, so it holds the mutex.
    pub fn record(
        records: *Records,
        io: std.Io,
        operation: targets.Operation,
        duration_microseconds: u32,
    ) void {
        records.mutex.lockUncancelable(io);
        defer records.mutex.unlock(io);
        const histogram = records.histograms.getPtr(operation);
        const count_before = histogram.total_count;
        histogram.record(duration_microseconds);
        std.debug.assert(histogram.total_count == count_before + 1);
    }

    /// Keeps a slow load send (`SlowSends.add`). Only a slow send calls it,
    /// so the other sends take the lock once, in `record`.
    fn slow_send_add(records: *Records, io: std.Io, entry: SlowSends.Entry) void {
        std.debug.assert(SlowSends.slow(entry.duration_microseconds));
        records.mutex.lockUncancelable(io);
        defer records.mutex.unlock(io);
        records.slow_sends.add(entry);
    }

    /// Counts a connect that took over `SlowSends.threshold_microseconds`.
    fn connect_slow_add(records: *Records, io: std.Io) void {
        records.mutex.lockUncancelable(io);
        defer records.mutex.unlock(io);
        std.debug.assert(records.connect_slow_count < std.math.maxInt(u32));
        records.connect_slow_count += 1;
    }

    /// Counts a send its client's own previous answer held up.
    fn held_up_add(records: *Records, io: std.Io) void {
        records.mutex.lockUncancelable(io);
        defer records.mutex.unlock(io);
        std.debug.assert(records.held_up_count < std.math.maxInt(u32));
        records.held_up_count += 1;
    }

    /// Counts `count` failures of `operation` outside the load mix's own
    /// sends: changes a stream never had an event for, failed re-reads and
    /// failed searches.
    pub fn failures_add(
        records: *Records,
        io: std.Io,
        operation: targets.Operation,
        count: u32,
    ) void {
        records.mutex.lockUncancelable(io);
        defer records.mutex.unlock(io);
        const failure_count = records.failure_counts.getPtr(operation);
        std.debug.assert(count >= 1);
        std.debug.assert(failure_count.* <= std.math.maxInt(u32) - count);
        failure_count.* += count;
    }

    /// Counts a failed send of `choice`, and whether the board may have
    /// changed by it, which only a create, an add or a remove can.
    fn fail(records: *Records, io: std.Io, choice: *const Mix.Choice, changed: bool) void {
        if (changed) std.debug.assert(choice.size_change() != .none);
        records.mutex.lockUncancelable(io);
        defer records.mutex.unlock(io);
        const failure_count = records.failure_counts.getPtr(choice.operation());
        std.debug.assert(failure_count.* < std.math.maxInt(u32));
        failure_count.* += 1;
        if (changed) {
            std.debug.assert(records.changed_count < std.math.maxInt(u32));
            records.changed_count += 1;
        }
    }
};

/// The time from the run's start to the clients' first sends: room to start
/// every thread, so the first sends are not late.
const start_delay_milliseconds: u32 = 100;
/// Each thread's stack: a sender's and a listener's buffers are small; a
/// sender's answer buffer is on the heap.
const thread_stack_bytes: u32 = 1024 * 1024;
/// Every bench thread's settings: the senders' and the listeners'.
const thread_config: std.Thread.SpawnConfig = .{
    .stack_size = thread_stack_bytes,
    .allocator = null,
};
/// What a client can hold at the end: a ticket and a comment, each removed
/// by one more change.
const held_count_max: u32 = 2;
/// A sleep ends at or after its time, or a clock tick early; a second pass
/// covers that tick. After it, the send goes at once.
const wait_pass_count_max: u32 = 2;

/// The requests' targets and bodies, written into each client's buffers.
const target_level_format = "/api/levels/TL-{d}";
pub const target_page_format = "/api/levels/top/columns/{s}?after={s}";
const target_ticket_format = "/api/tickets/TL-{d}";
pub const target_ticket_part_format = "/api/tickets/TL-{d}/{s}";
const target_comment_format = "/api/comments/C-{d}";
pub const body_move_format = "{{\"column\":\"{s}\",\"index\":{d}}}";
const body_name_format = "{{\"name\":\"Bench {d}\"}}";
const body_description_format = "{{\"description\":\"Set by the bench, {d}.\"}}";
const body_create_format = "{{\"name\":\"Bench\",\"schedule\":null,\"parent\":\"TL-{d}\"}}";
const body_schedule = "{\"schedule\":{\"start\":\"2026-11-25\",\"due\":\"2026-12-25\"}}";
const body_comment = "{\"text\":\"A comment from the bench.\"}";
/// The longest change body: a create or a description with its largest
/// number.
pub const body_bytes_max: u32 = 64;

comptime {
    const number_max = board.limits.generated_number_max;
    const u32_max = std.math.maxInt(u32);
    const cursor_longest: [api.column_cursor.text_bytes_max]u8 = @splat('V');
    const stage_longest = "in_progress";
    const target_max = api.limits.target_bytes_max;
    std.debug.assert(std.fmt.count(target_level_format, .{number_max}) <= target_max);
    const page_count = std.fmt.count(target_page_format, .{ stage_longest, &cursor_longest });
    std.debug.assert(page_count <= target_max);
    std.debug.assert(std.fmt.count(target_ticket_format, .{number_max}) <= target_max);
    const part_count = std.fmt.count(target_ticket_part_format, .{ number_max, "description" });
    std.debug.assert(part_count <= target_max);
    std.debug.assert(std.fmt.count(target_comment_format, .{number_max}) <= target_max);
    const move_count = std.fmt.count(body_move_format, .{ stage_longest, u32_max });
    std.debug.assert(move_count <= body_bytes_max);
    std.debug.assert(std.fmt.count(body_name_format, .{u32_max}) <= body_bytes_max);
    std.debug.assert(std.fmt.count(body_description_format, .{u32_max}) <= body_bytes_max);
    std.debug.assert(std.fmt.count(body_create_format, .{number_max}) <= body_bytes_max);
    std.debug.assert(body_schedule.len <= body_bytes_max);
    std.debug.assert(body_comment.len <= body_bytes_max);
    std.debug.assert(body_bytes_max <= api.limits.body_bytes_max);
    // A rename's name is within the board's limit.
    std.debug.assert(std.fmt.count("Bench {d}", .{u32_max}) <= board.limits.name_bytes_max);
}

/// Runs the load. It reads the top level once, untimed, for each column's
/// first next-page cursor, and opens the listening streams and starts the
/// re-reader (`Rereader`). Then one thread for each client sends the mix at
/// its times for `duration_seconds` and removes what it still holds. When
/// every client has ended, it waits for the streams to have every change,
/// and counts as failed each one a stream never had. A thread that fails to
/// start ends the run once the started ones have run their full time. The
/// server must make no change but the run's, as the delivery times rest on
/// its event IDs counting them.
pub fn run(records: *Records, gpa: std.mem.Allocator, io: std.Io, options: *const Options) !void {
    std.debug.assert(options.port >= 1);
    std.debug.assert(options.client_count >= 1);
    std.debug.assert(options.client_count <= Arguments.client_count_max);
    // One for each client, and the last for the re-reader.
    const answer_buffers = try gpa.alloc([Client.answer_bytes_max]u8, options.client_count + 1);
    defer gpa.free(answer_buffers);

    var cursors_first: Cursors = undefined;
    var top_client: Client = .{ .port = options.port, .answer_buffer = &answer_buffers[0] };
    try cursors_first_read(&top_client, io, &cursors_first);

    const change_count_max = options.client_count *
        (Pacing.run_change_count(options.duration_seconds) + held_count_max);
    const answer_entries = try gpa.alloc(delivery.Answers.Entry, change_count_max);
    defer gpa.free(answer_entries);
    var answers: delivery.Answers = .{ .entries = answer_entries };

    var stop: std.atomic.Value(bool) = .init(false);
    var listeners: [delivery.stream_count]delivery.Listener = undefined;
    var opened_count: u8 = 0;
    defer for (listeners[0..opened_count]) |*listener| listener.close();
    while (opened_count < delivery.stream_count) : (opened_count += 1) {
        try listeners[opened_count].open(io, options.port, records, &answers, &stop);
    }
    // The listeners' threads, then the re-reader's, which follows the first
    // listener's events.
    var background_threads: [delivery.stream_count + 1]std.Thread = undefined;
    var background_count: u8 = 0;
    // On success the run stops and joins them itself, before it reads what
    // they delivered.
    errdefer {
        stop.store(true, .release);
        for (background_threads[0..background_count]) |thread| thread.join();
    }
    while (background_count < delivery.stream_count) : (background_count += 1) {
        const listener = &listeners[background_count];
        const thread = try std.Thread.spawn(thread_config, delivery.Listener.run, .{listener});
        background_threads[background_count] = thread;
    }
    var rereader: Rereader = .{
        .records = records,
        .io = io,
        .client = .{ .port = options.port, .answer_buffer = &answer_buffers[options.client_count] },
        .stop = &stop,
        .listener = &listeners[0],
    };
    std.debug.assert(background_count == delivery.stream_count);
    const rereader_thread = try std.Thread.spawn(thread_config, Rereader.run, .{&rereader});
    background_threads[background_count] = rereader_thread;
    background_count += 1;

    const sender_buffers = answer_buffers[0..options.client_count];
    try senders_run(records, gpa, io, options, sender_buffers, &cursors_first, &answers);
    answers.bounds_cap(io);
    delivery.wait(io, &listeners, &answers);
    stop.store(true, .release);
    for (background_threads[0..background_count]) |thread| thread.join();

    const committed_count = answers.answered_count_read(io);
    for (&listeners) |*listener| {
        const delivered_count = listener.delivered_count_read();
        if (delivered_count < committed_count) {
            records.failures_add(io, .sse_delivery, committed_count - delivered_count);
        }
    }
}

/// Starts one sender thread for each client and waits until every one has
/// ended.
fn senders_run(
    records: *Records,
    gpa: std.mem.Allocator,
    io: std.Io,
    options: *const Options,
    answer_buffers: [][Client.answer_bytes_max]u8,
    cursors_first: *const Cursors,
    answers: *delivery.Answers,
) !void {
    std.debug.assert(answer_buffers.len == options.client_count);
    const senders = try gpa.alloc(Sender, options.client_count);
    defer gpa.free(senders);

    // Every client is free from before the start: its first send counts from
    // when it really sent, even if its thread wakes a tick early.
    const clocks: SlowSends.Clocks = try .read(io);
    const start = clocks.awake.addDuration(.fromMilliseconds(start_delay_milliseconds));
    const slot_count = Pacing.slot_count(options.duration_seconds);
    var threads: [Arguments.client_count_max]std.Thread = undefined;
    var started_count: u8 = 0;
    defer for (threads[0..started_count]) |thread| thread.join();

    while (started_count < options.client_count) : (started_count += 1) {
        const sender = &senders[started_count];
        sender.* = .{
            .records = records,
            .answers = answers,
            .io = io,
            .start = start,
            .clocks = clocks,
            .slot_count = slot_count,
            .client = .{ .port = options.port, .answer_buffer = &answer_buffers[started_count] },
            .pacing = .{ .client_index = started_count, .client_count = options.client_count },
            .mix = .{ .shape = options.shape },
            .pages = .{ .next = cursors_first.*, .first = cursors_first },
            .free_at = clocks.awake,
        };
        threads[started_count] = try std.Thread.spawn(thread_config, Sender.run, .{sender});
    }
    std.debug.assert(started_count == options.client_count);
}

/// One cursor for each of the top level's columns.
const Cursors = std.EnumArray(board.Stage, Cursor);

/// Reads the top level, untimed, for each column's first next-page cursor. A
/// board whose top columns have no next page is not one the mix reads.
fn cursors_first_read(client: *Client, io: std.Io, cursors: *Cursors) !void {
    const request: Client.Request = .{ .method = .GET, .target = "/api/levels/top" };
    const answer = try client.send(io, &request, std.Io.Clock.awake.now(io));
    if (answer.status != 200) return error.AnswerStatus;
    for (std.enums.values(board.Stage)) |stage| {
        const next = try scan.column_next(answer.body, stage) orelse return error.ColumnShort;
        cursors.getPtr(stage).set(next);
    }
    for (std.enums.values(board.Stage)) |stage| {
        std.debug.assert(cursors.getPtrConst(stage).length >= 1);
    }
}

/// Where a client is in each of the top level's columns: the cursor of each
/// next page, and the first one, where a column read to its end starts again.
const Pages = struct {
    next: Cursors,
    first: *const Cursors,

    fn advance(pages: *Pages, stage: board.Stage, next: ?[]const u8) void {
        const text = next orelse pages.first.getPtrConst(stage).text();
        pages.next.getPtr(stage).set(text);
    }
};

/// One client's run: its times, its draws, what it holds, and its pages.
const Sender = struct {
    records: *Records,
    /// Where each committed change's answer time goes, for the streams.
    answers: *delivery.Answers,
    io: std.Io,
    /// When the run's times count from, on the awake clock.
    start: std.Io.Timestamp,
    /// The moment the senders were made, before `start`, on both clocks: the
    /// anchor for a slow send's wall-clock start. A send may time from just
    /// before `start`, as a sleep to `start` may end a tick early.
    clocks: SlowSends.Clocks,
    slot_count: u32,
    client: Client,
    pacing: Pacing,
    mix: Mix,
    held: Mix.Held = .{},
    pages: Pages,
    /// When the client's last send ended, with an answer or a failure, or
    /// before the run's start: the moment it was free to send again.
    free_at: std.Io.Timestamp,

    fn run(sender: *Sender) void {
        // Each client draws its own fixed sequence.
        var prng: std.Random.DefaultPrng = .init(sender.pacing.client_index);
        const random = prng.random();
        const until_start = std.Io.Clock.awake.now(sender.io).durationTo(sender.start);
        if (until_start.toNanoseconds() > 0) sender.sleep(until_start);
        var slot_index: u32 = 0;
        while (slot_index < sender.slot_count) : (slot_index += 1) {
            sender.send(random, slot_index);
        }
        sender.held_remove();
        std.debug.assert(sender.held.ticket == null);
        std.debug.assert(sender.held.comment == null);
    }

    fn sleep(sender: *const Sender, duration: std.Io.Duration) void {
        sender.io.sleep(duration, .awake) catch unreachable; // The bench never cancels.
    }

    /// Sends slot `slot_index` at its due time, and records its time, or its
    /// failure. A time is recorded only for a send that fully succeeded.
    fn send(sender: *Sender, random: std.Random, slot_index: u32) void {
        std.debug.assert(slot_index < sender.slot_count);
        const kind = sender.pacing.kind(slot_index);
        const due_at = sender.wait_until_due(slot_index);
        const choice = sender.mix.choose(random, kind, sender.held);
        std.debug.assert(choice.kind() == kind);
        var target_buffer: [api.limits.target_bytes_max]u8 = undefined;
        var body_buffer: [body_bytes_max]u8 = undefined;
        const request = sender.request_build(&choice, slot_index, &target_buffer, &body_buffer);
        const size_change = choice.size_change();
        const connect_at = std.Io.Clock.awake.now(sender.io);
        const stream = sender.client.connect(sender.io) catch {
            // Nothing is sent, so the board does not change.
            sender.free_at = std.Io.Clock.awake.now(sender.io);
            sender.records.fail(sender.io, &choice, false);
            return;
        };
        defer stream.close(sender.io);

        const moments: Pacing.Moments = .{
            .due_at = due_at,
            .free_at = sender.free_at,
            .connect_at = connect_at,
            .sent_at = std.Io.Clock.awake.now(sender.io),
        };
        if (moments.held_up()) sender.records.held_up_add(sender.io);
        const connect_microseconds = moments.connect_duration().toMicroseconds();
        // A connect is far under an hour, so it fits a u32 in microseconds.
        std.debug.assert(connect_microseconds <= std.math.maxInt(u32));
        if (SlowSends.slow(@intCast(connect_microseconds))) {
            sender.records.connect_slow_add(sender.io);
        }
        const timed_from = moments.timed_from();
        // Counted before it is sent, so an answer's bound covers it. It takes
        // the answers' lock inside the timed time, which a listener holds for
        // microseconds while it records.
        if (kind == .change) sender.answers.begin(sender.io);
        const answer_result = sender.client.send_on(sender.io, stream, &request, timed_from);
        // Free less this send's connect, so a connect the operating system
        // delayed does not hold up the next send either.
        sender.free_at = std.Io.Clock.awake.now(sender.io).subDuration(moments.connect_duration());
        std.debug.assert(moments.connect_at.nanoseconds <= sender.free_at.nanoseconds);
        const answer = answer_result catch {
            // A create, an add or a remove with no answer may still be made.
            sender.held_forget(&choice);
            sender.records.fail(sender.io, &choice, size_change != .none);
            return;
        };
        if (!answer.success()) {
            // A refused change commits nothing; a refused remove leaves what
            // it held on the board.
            if (kind == .change) {
                if (answer.refused()) sender.answers.refuse(sender.io);
            }
            sender.held_forget(&choice);
            sender.records.fail(sender.io, &choice, size_change == .removes);
            return;
        }
        if (kind == .change) sender.answer_add(timed_from, answer.duration_microseconds);
        sender.answer_use(&choice, answer.body) catch {
            // A create or an add whose ID cannot be read is left on the board.
            sender.records.fail(sender.io, &choice, size_change == .makes);
            return;
        };
        sender.send_record(&choice, &moments, timed_from, answer.duration_microseconds);
    }

    /// Records a send that fully succeeded: its time, and the send itself
    /// when it was slow.
    fn send_record(
        sender: *Sender,
        choice: *const Mix.Choice,
        moments: *const Pacing.Moments,
        timed_from: std.Io.Timestamp,
        duration_microseconds: u32,
    ) void {
        // The caller's one computation of it, passed so it is not done twice.
        std.debug.assert(timed_from.nanoseconds == moments.timed_from().nanoseconds);
        sender.records.record(sender.io, choice.operation(), duration_microseconds);
        if (!SlowSends.slow(duration_microseconds)) return;
        sender.records.slow_send_add(sender.io, .{
            .started_wall_microseconds = sender.clocks.wall_microseconds_of(timed_from),
            .duration_microseconds = duration_microseconds,
            .operation = choice.operation(),
            .client_index = sender.pacing.client_index,
            .held_up = moments.held_up(),
        });
    }

    /// Adds a committed change's answer, read `duration_microseconds` after
    /// `timed_from`, the moment its time counts from.
    fn answer_add(sender: *Sender, timed_from: std.Io.Timestamp, duration_microseconds: u32) void {
        std.debug.assert(timed_from.nanoseconds <= std.Io.Clock.awake.now(sender.io).nanoseconds);
        std.debug.assert(sender.answers.entries.len >= 1);
        const duration: std.Io.Duration = .fromMicroseconds(duration_microseconds);
        sender.answers.add(sender.io, timed_from.addDuration(duration));
    }

    /// Sleeps until slot `slot_index` is due, and gives when it was due. A
    /// send already due waits for nothing. Which moment its time counts from
    /// is `Pacing.Moments.timed_from`'s.
    fn wait_until_due(sender: *const Sender, slot_index: u32) std.Io.Timestamp {
        const due_nanoseconds = sender.pacing.offset_nanoseconds(slot_index);
        const due_at = sender.start.addDuration(.fromNanoseconds(due_nanoseconds));
        std.debug.assert(sender.start.nanoseconds <= due_at.nanoseconds);
        for (0..wait_pass_count_max) |_| {
            const elapsed = sender.start.durationTo(std.Io.Clock.awake.now(sender.io));
            // Never under 0 after the sleep to the start, but for a wake a
            // tick early.
            const elapsed_nanoseconds: u64 = @intCast(@max(0, elapsed.toNanoseconds()));
            const pacing = &sender.pacing;
            const wait_nanoseconds = pacing.wait_nanoseconds(slot_index, elapsed_nanoseconds);
            if (wait_nanoseconds == 0) return due_at;
            sender.sleep(.fromNanoseconds(wait_nanoseconds));
        }
        // Woken early on every pass: it sends at once, timed from then.
        std.debug.assert(due_at.nanoseconds - sender.start.nanoseconds == due_nanoseconds);
        return due_at;
    }

    /// The request for `choice`, its target and body written into the
    /// buffers; each fits (asserted at comptime).
    fn request_build(
        sender: *const Sender,
        choice: *const Mix.Choice,
        slot_index: u32,
        target_buffer: *[api.limits.target_bytes_max]u8,
        body_buffer: *[body_bytes_max]u8,
    ) Client.Request {
        const request: Client.Request = .{
            .method = request_build_method(choice),
            .target = sender.request_build_target(choice, target_buffer),
            .body = request_build_body(choice, slot_index, body_buffer),
        };
        std.debug.assert(request.target[0] == '/');
        std.debug.assert(request.target.len <= api.limits.target_bytes_max);
        if (request.method == .GET) std.debug.assert(request.body.len == 0);
        return request;
    }

    fn request_build_target(
        sender: *const Sender,
        choice: *const Mix.Choice,
        buffer: *[api.limits.target_bytes_max]u8,
    ) []const u8 {
        const print = std.fmt.bufPrint;
        const part = target_ticket_part_format;
        return switch (choice.*) {
            .level_read => |parent| if (parent) |number|
                print(buffer, target_level_format, .{number}) catch unreachable
            else
                "/api/levels/top",
            .column_page => |stage| print(buffer, target_page_format, .{
                stage.name(),
                sender.pages.next.getPtrConst(stage).text(),
            }) catch unreachable,
            .comment_page, .comment_add => |number| print(buffer, part, .{
                number, "comments",
            }) catch unreachable,
            .move_first, .move_near, .move_last => |move| print(buffer, part, .{
                move.ticket, "place",
            }) catch unreachable,
            .rename => |number| print(buffer, part, .{ number, "name" }) catch unreachable,
            .schedule => |number| print(buffer, part, .{ number, "schedule" }) catch unreachable,
            .description => |number| print(buffer, part, .{
                number, "description",
            }) catch unreachable,
            .comment_remove => |number| print(buffer, target_comment_format, .{
                number,
            }) catch unreachable,
            .ticket_create => "/api/tickets",
            .ticket_remove => |number| print(buffer, target_ticket_format, .{
                number,
            }) catch unreachable,
        };
    }

    /// Takes what a 2xx answer gives: the ID of what a create or an add made,
    /// or the next cursor of a page.
    fn answer_use(sender: *Sender, choice: *const Mix.Choice, body: []const u8) !void {
        switch (choice.*) {
            .ticket_create => {
                std.debug.assert(sender.held.ticket == null);
                sender.held.ticket = try scan.id(body, "TL-");
            },
            .comment_add => {
                std.debug.assert(sender.held.comment == null);
                sender.held.comment = try scan.id(body, "C-");
            },
            .ticket_remove => sender.held.ticket = null,
            .comment_remove => sender.held.comment = null,
            .column_page => |stage| sender.pages.advance(stage, try scan.next(body)),
            .level_read,
            .comment_page,
            .move_first,
            .move_near,
            .move_last,
            .rename,
            .schedule,
            .description,
            => {},
        }
    }

    /// After a failed remove, forgets what it held: the failure is counted,
    /// and the next change of that kind makes a new one.
    fn held_forget(sender: *Sender, choice: *const Mix.Choice) void {
        switch (choice.*) {
            .ticket_remove => sender.held.ticket = null,
            .comment_remove => sender.held.comment = null,
            else => std.debug.assert(choice.size_change() != .removes),
        }
    }

    /// Removes what the client still holds, untimed, so the board ends the
    /// run at its size. What it cannot remove has changed the board.
    fn held_remove(sender: *Sender) void {
        var target_buffer: [api.limits.target_bytes_max]u8 = undefined;
        const removes = [_]?Mix.Choice{
            if (sender.held.comment) |number| .{ .comment_remove = number } else null,
            if (sender.held.ticket) |number| .{ .ticket_remove = number } else null,
        };
        for (removes) |remove| {
            const choice = remove orelse continue;
            std.debug.assert(choice.size_change() == .removes);
            const request: Client.Request = .{
                .method = .DELETE,
                .target = sender.request_build_target(&choice, &target_buffer),
            };
            sender.answers.begin(sender.io);
            const now = std.Io.Clock.awake.now(sender.io);
            const answer = sender.client.send(sender.io, &request, now) catch {
                sender.records.fail(sender.io, &choice, true);
                continue;
            };
            if (!answer.success()) {
                if (answer.refused()) sender.answers.refuse(sender.io);
                sender.records.fail(sender.io, &choice, true);
                continue;
            }
            sender.answer_add(now, answer.duration_microseconds);
        }
        sender.held = .{};
    }
};

fn request_build_method(choice: *const Mix.Choice) Client.Request.Method {
    return switch (choice.*) {
        .level_read, .column_page, .comment_page => .GET,
        .move_first, .move_near, .move_last, .rename, .schedule, .description => .PUT,
        .comment_add, .ticket_create => .POST,
        .comment_remove, .ticket_remove => .DELETE,
    };
}

fn request_build_body(
    choice: *const Mix.Choice,
    slot_index: u32,
    buffer: *[body_bytes_max]u8,
) []const u8 {
    const print = std.fmt.bufPrint;
    // Each body format fits `body_bytes_max` with its largest values (comptime
    // above), so no print below runs out of room.
    return switch (choice.*) {
        .level_read, .column_page, .comment_page, .comment_remove, .ticket_remove => "",
        .move_first, .move_near, .move_last => |move| print(buffer, body_move_format, .{
            move.stage.name(),
            move.index,
        }) catch unreachable,
        .rename => print(buffer, body_name_format, .{slot_index}) catch unreachable,
        .schedule => body_schedule,
        .description => print(buffer, body_description_format, .{slot_index}) catch unreachable,
        .comment_add => body_comment,
        .ticket_create => |parent| print(buffer, body_create_format, .{parent}) catch unreachable,
    };
}

/// The small board of the seam tests, the search case's and probe G's too:
/// 4 levels of 1,600, 50 children a parent, so its top columns of 400 hold a
/// level's first 50 and three next pages of 100, as the re-reader reads.
pub const test_shape: Shape = .{
    .ticket_count = 6_400,
    .level_count = 4,
    .children_per_parent = 50,
    .comments_per_ticket = 2,
};

/// A test run's load: the mix's shape (the seeded one, or one the file does
/// not hold), its length and its clients, named, so the two counts cannot be
/// swapped.
const TestLoad = struct { mix_shape: *const Shape, duration_seconds: u16, client_count: u8 };

/// Seeds `test_shape` at `path`, serves it, and runs `test_load` into
/// `records`. The server is stopped before the caller checks anything.
fn test_run(path: [:0]const u8, test_load: TestLoad, records: *Records) !void {
    const tallies = try std.testing.allocator.alloc(seed.Tally, test_shape.ticket_count);
    defer std.testing.allocator.free(tallies);
    try seed.write(path, &test_shape, tallies);
    const io = std.testing.io;
    var server: ServerProcess = undefined;
    try server.start(io, .{ .server_path = bench_options.server_path, .database_path = path });
    errdefer server.abort(io);
    records.* = .{};
    const options: Options = .{
        .port = server.port,
        .shape = test_load.mix_shape,
        .duration_seconds = test_load.duration_seconds,
        .client_count = test_load.client_count,
    };
    try run(records, std.testing.allocator, io, &options);
    // `stop` ends the process on every path, and is the last step that fails.
    _ = try server.stop(io);
}

/// Checks the file at `path` still holds `test_shape`'s tickets and comments.
fn test_expect_size(path: [:0]const u8) !void {
    var database = try sqlite.Database.open(path, .read_only);
    defer database.close();
    var statement = try database.prepare("SELECT tickets, comments FROM totals");
    defer statement.finalize();
    try std.testing.expectEqual(.row, try statement.step());
    try std.testing.expectEqual(test_shape.ticket_count, statement.column_integer(0));
    try std.testing.expectEqual(test_shape.comment_count(), statement.column_integer(1));
}

// Seam 3, at the full rate a client sends: 8 clients for 2 s against a real
// server on the small board, long enough that every operation of the mix
// comes up. Every send answers 2xx, every operation is timed, every slot is
// counted once, every committed change reaches both listening streams, the
// page's re-read runs, and the board ends with the tickets and comments it began with.
test "the load run drives a real server, and the board keeps its size" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    const records = try std.testing.allocator.create(Records);
    defer std.testing.allocator.destroy(records);
    try test_run(path, .{
        .mix_shape = &test_shape,
        .duration_seconds = 2,
        .client_count = 8,
    }, records);

    for (std.enums.values(targets.Operation)) |operation| {
        try std.testing.expectEqual(0, records.failure_counts.get(operation));
    }
    try std.testing.expectEqual(0, records.changed_count);
    const mix_operations = [_]targets.Operation{
        .level_read,     .column_page,   .comment_page,  .move_first,  .move_near,
        .move_last,      .rename,        .schedule,      .description, .comment_add,
        .comment_remove, .ticket_create, .ticket_remove,
    };
    var total_count: u32 = 0;
    for (mix_operations) |operation| {
        const count = records.histograms.getPtr(operation).total_count;
        try std.testing.expect(count >= 1);
        total_count += count;
    }
    try std.testing.expectEqual(8 * Pacing.slot_count(2), total_count);
    // A send its own answer held up is one of those slots.
    try std.testing.expect(records.held_up_count <= total_count);
    try std.testing.expect(records.connect_slow_count <= total_count);
    // Every committed change reached both streams: the timed changes, and
    // the removes of what the clients held at the end.
    var change_timed_count: u32 = 0;
    // The changes follow the three reads.
    const read_operation_count = 3;
    std.debug.assert(mix_operations[read_operation_count] == .move_first);
    for (mix_operations[read_operation_count..]) |operation| {
        change_timed_count += records.histograms.getPtr(operation).total_count;
    }
    // Each stream had every committed change (no delivery failed): the timed
    // ones and the removes of what the clients held at the end.
    const deliveries = records.histograms.getPtr(.sse_delivery);
    try std.testing.expectEqual(0, deliveries.total_count % delivery.stream_count);
    const committed_count = @divExact(deliveries.total_count, delivery.stream_count);
    try std.testing.expect(committed_count >= change_timed_count);
    try std.testing.expect(committed_count <= change_timed_count + 8 * held_count_max);
    // Every delivery came within a client's longest wait for an answer. A
    // tighter bound fails on a loaded machine; the late ones are counted as
    // failures, which the check above finds.
    const delivery_wait_microseconds_max: u32 =
        @as(u32, Client.answer_wait_seconds_max) * std.time.us_per_s;
    try std.testing.expect(deliveries.duration_max().? < delivery_wait_microseconds_max);
    // The page's re-read ran after the events, and none failed.
    try std.testing.expect(records.histograms.getPtr(.re_read).total_count >= 1);
    try test_expect_size(path);
}

// A mix for a board twice the file's size sends for tickets the file does
// not hold: those answer 404 and are failures, not times. Its creates go
// under parents the file does not hold, so none is made, and the board
// keeps its size: no failure changed it. Every slot is either timed or a
// failure.
test "a send that is not 2xx is a failure, and changes nothing it did not make" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    const records = try std.testing.allocator.create(Records);
    defer std.testing.allocator.destroy(records);
    var larger = test_shape;
    larger.ticket_count *= 2;
    try test_run(path, .{
        .mix_shape = &larger,
        .duration_seconds = 1,
        .client_count = 2,
    }, records);

    var failure_count: u32 = 0;
    var timed_count: u32 = 0;
    for (std.enums.values(targets.Operation)) |operation| {
        // A delivery is timed for each stream and a re-read for an event,
        // not for a slot.
        if (operation == .sse_delivery) continue;
        if (operation == .re_read) continue;
        failure_count += records.failure_counts.get(operation);
        timed_count += records.histograms.getPtr(operation).total_count;
    }
    try std.testing.expectEqual(0, records.failure_counts.get(.sse_delivery));
    try std.testing.expect(failure_count >= 1);
    try std.testing.expectEqual(0, records.histograms.getPtr(.ticket_create).total_count);
    try std.testing.expectEqual(0, records.changed_count);
    try std.testing.expectEqual(2 * Pacing.slot_count(1), timed_count + failure_count);
    try test_expect_size(path);
}
