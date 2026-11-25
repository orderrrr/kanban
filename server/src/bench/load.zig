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
const Histogram = @import("Histogram.zig");
const Mix = @import("Mix.zig");
const Pacing = @import("Pacing.zig");
const Shape = @import("Shape.zig");
const ServerProcess = @import("ServerProcess.zig");
const seed = @import("seed.zig");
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
/// once, by `init`, as a histogram is too large to copy.
pub const Records = struct {
    histograms: std.EnumArray(targets.Operation, Histogram),
    /// Sends with no answer read, an answer that is not 2xx, or one whose ID
    /// or cursor cannot be read.
    failure_counts: std.EnumArray(targets.Operation, u32),
    /// Creates, adds and removes whose result is not known, and what a client
    /// still held at the end and could not remove. Each may have changed the
    /// board's size, so the next run builds a new file.
    changed_count: u32,
    mutex: std.Io.Mutex,

    pub fn init(records: *Records) void {
        for (&records.histograms.values) |*histogram| histogram.* = .{};
        records.failure_counts = .initFill(0);
        records.changed_count = 0;
        records.mutex = .init;
        std.debug.assert(records.histograms.getPtr(.level_read).total_count == 0);
        std.debug.assert(records.failure_counts.get(.level_read) == 0);
    }

    fn record(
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
const start_delay_milliseconds = 100;
/// Each client thread's stack: its buffers are small; the answer buffer is
/// on the heap.
const thread_stack_bytes = 1024 * 1024;
/// A sleep ends at or after its time, or a clock tick early; a second pass
/// covers that tick. After it, the send goes at once.
const wait_pass_count_max = 2;

/// The requests' targets and bodies, written into each client's buffers.
const target_level_format = "/api/levels/TL-{d}";
const target_page_format = "/api/levels/top/columns/{s}?after={s}";
const target_ticket_format = "/api/tickets/TL-{d}";
const target_ticket_part_format = "/api/tickets/TL-{d}/{s}";
const target_comment_format = "/api/comments/C-{d}";
const body_move_format = "{{\"column\":\"{s}\",\"index\":{d}}}";
const body_name_format = "{{\"name\":\"Bench {d}\"}}";
const body_description_format = "{{\"description\":\"Set by the bench, {d}.\"}}";
const body_create_format = "{{\"name\":\"Bench\",\"schedule\":null,\"parent\":\"TL-{d}\"}}";
const body_schedule = "{\"schedule\":{\"start\":\"2026-11-25\",\"due\":\"2026-12-25\"}}";
const body_comment = "{\"text\":\"A comment from the bench.\"}";
/// The longest change body: a create or a description with its largest
/// number.
const body_bytes_max = 64;

/// The longest stage name, and a level answer's column key: `"<stage>":{`.
const stage_name_bytes_max = "in_progress".len;
const column_key_bytes_max = stage_name_bytes_max + "\"\":{".len;

comptime {
    for (std.enums.values(board.Stage)) |stage| {
        std.debug.assert(stage.name().len <= stage_name_bytes_max);
    }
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
    // A cursor's length fits `Cursor.len`.
    std.debug.assert(api.column_cursor.text_bytes_max <= std.math.maxInt(u8));
}

/// Runs the load. It reads the top level once, untimed, for each column's
/// first next-page cursor; then one thread for each client sends the mix at
/// its times for `duration_seconds` and removes what it still holds. Returns
/// when every thread has ended. A thread that fails to start ends the run
/// once the started ones have run their full time.
pub fn run(records: *Records, gpa: std.mem.Allocator, io: std.Io, options: *const Options) !void {
    std.debug.assert(options.port >= 1);
    std.debug.assert(options.client_count >= 1);
    std.debug.assert(options.client_count <= Arguments.client_count_max);
    const answer_buffers = try gpa.alloc([Client.answer_bytes_max]u8, options.client_count);
    defer gpa.free(answer_buffers);

    const senders = try gpa.alloc(Sender, options.client_count);
    defer gpa.free(senders);

    var cursors_first: Cursors = undefined;
    var top_client: Client = .{ .port = options.port, .answer_buffer = &answer_buffers[0] };
    try cursors_first_read(&top_client, io, &cursors_first);

    const start = std.Io.Clock.awake.now(io).addDuration(
        .fromMilliseconds(start_delay_milliseconds),
    );
    const slot_count = Pacing.slot_count(options.duration_seconds);
    var threads: [Arguments.client_count_max]std.Thread = undefined;
    var started_count: u8 = 0;
    defer for (threads[0..started_count]) |thread| thread.join();

    const config: std.Thread.SpawnConfig = .{ .stack_size = thread_stack_bytes, .allocator = null };
    while (started_count < options.client_count) : (started_count += 1) {
        const sender = &senders[started_count];
        sender.* = .{
            .records = records,
            .io = io,
            .start = start,
            .slot_count = slot_count,
            .client = .{ .port = options.port, .answer_buffer = &answer_buffers[started_count] },
            .pacing = .{ .client_index = started_count, .client_count = options.client_count },
            .mix = .{ .shape = options.shape },
            .pages = .{ .next = cursors_first, .first = &cursors_first },
        };
        threads[started_count] = try std.Thread.spawn(config, Sender.run, .{sender});
    }
    std.debug.assert(started_count == options.client_count);
}

/// A next-page cursor as the server wrote it.
const Cursor = struct {
    bytes: [api.column_cursor.text_bytes_max]u8,
    len: u8,

    fn text(cursor: *const Cursor) []const u8 {
        std.debug.assert(cursor.len >= 1);
        return cursor.bytes[0..cursor.len];
    }

    fn set(cursor: *Cursor, text_given: []const u8) void {
        std.debug.assert(text_given.len >= 1);
        std.debug.assert(text_given.len <= cursor.bytes.len);
        @memcpy(cursor.bytes[0..text_given.len], text_given);
        cursor.len = @intCast(text_given.len);
    }
};

/// One cursor for each of the top level's columns.
const Cursors = std.EnumArray(board.Stage, Cursor);

/// Reads the top level, untimed, for each column's first next-page cursor. A
/// board whose top columns have no next page is not one the mix reads.
fn cursors_first_read(client: *Client, io: std.Io, cursors: *Cursors) !void {
    const request: Client.Request = .{ .method = .GET, .target = "/api/levels/top" };
    const answer = try client.send(io, &request, std.Io.Clock.awake.now(io));
    if (answer.status != 200) return error.AnswerStatus;
    for (std.enums.values(board.Stage)) |stage| {
        const column = try answer_column(answer.body, stage);
        const next = try answer_next(column) orelse return error.ColumnShort;
        cursors.getPtr(stage).set(next);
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
    io: std.Io,
    /// When the run's times count from, on the awake clock.
    start: std.Io.Timestamp,
    slot_count: u32,
    client: Client,
    pacing: Pacing,
    mix: Mix,
    held: Mix.Held = .{},
    pages: Pages,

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
        const planned_at = sender.wait_until_due(slot_index);
        const choice = sender.mix.choose(random, kind, sender.held);
        std.debug.assert(choice.kind() == kind);
        var target_buffer: [api.limits.target_bytes_max]u8 = undefined;
        var body_buffer: [body_bytes_max]u8 = undefined;
        const request = sender.request_build(&choice, slot_index, &target_buffer, &body_buffer);
        const size_change = choice.size_change();
        const answer = sender.client.send(sender.io, &request, planned_at) catch {
            // A create, an add or a remove with no answer may still be made.
            sender.held_forget(&choice);
            sender.records.fail(sender.io, &choice, size_change != .none);
            return;
        };
        if (!status_success(answer.status)) {
            // A refused remove leaves what it held on the board.
            sender.held_forget(&choice);
            sender.records.fail(sender.io, &choice, size_change == .removes);
            return;
        }
        sender.answer_use(&choice, answer.body) catch {
            // A create or an add whose ID cannot be read is left on the board.
            sender.records.fail(sender.io, &choice, size_change == .makes);
            return;
        };
        sender.records.record(sender.io, choice.operation(), answer.duration_microseconds);
    }

    /// Sleeps until slot `slot_index` is due, and gives its planned time: when
    /// it was due, or now if a wake a tick early made it send before then. A
    /// send already due waits for nothing, so its time counts from when it
    /// was due.
    fn wait_until_due(sender: *const Sender, slot_index: u32) std.Io.Timestamp {
        const due_nanoseconds = sender.pacing.offset_nanoseconds(slot_index);
        const due_at = sender.start.addDuration(.fromNanoseconds(due_nanoseconds));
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
        const now = std.Io.Clock.awake.now(sender.io);
        if (now.nanoseconds < due_at.nanoseconds) return now;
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
                sender.held.ticket = try answer_id(body, "TL-");
            },
            .comment_add => {
                std.debug.assert(sender.held.comment == null);
                sender.held.comment = try answer_id(body, "C-");
            },
            .ticket_remove => sender.held.ticket = null,
            .comment_remove => sender.held.comment = null,
            .column_page => |stage| sender.pages.advance(stage, try answer_next(body)),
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
            const now = std.Io.Clock.awake.now(sender.io);
            const answer = sender.client.send(sender.io, &request, now) catch {
                sender.records.fail(sender.io, &choice, true);
                continue;
            };
            if (!status_success(answer.status)) sender.records.fail(sender.io, &choice, true);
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

/// Whether an answer succeeded: a 2xx status.
fn status_success(status: u16) bool {
    if (status < 200) return false;
    return status <= 299;
}

/// The number in an answer's first `"id":"<prefix><digits>"`: a created
/// ticket's or an added comment's own ID comes first in its answer.
fn answer_id(body: []const u8, prefix: []const u8) !u32 {
    std.debug.assert(prefix.len >= 1);
    const key = "\"id\":\"";
    const key_index = std.mem.indexOf(u8, body, key) orelse return error.AnswerMalformed;
    const id_text = body[key_index + key.len ..];
    if (!std.mem.startsWith(u8, id_text, prefix)) return error.AnswerMalformed;
    const digits = id_text[prefix.len..];
    const end = std.mem.indexOfScalar(u8, digits, '"') orelse return error.AnswerMalformed;
    const number = std.fmt.parseInt(u32, digits[0..end], 10) catch return error.AnswerMalformed;
    if (number == 0) return error.AnswerMalformed;
    return number;
}

/// A level answer from its `stage` column's object on: the column's `next`
/// is the first after it, as cards have no `next`.
fn answer_column(body: []const u8, stage: board.Stage) ![]const u8 {
    var key_buffer: [column_key_bytes_max]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buffer, "\"{s}\":{{", .{stage.name()}) catch {
        unreachable; // `column_key_bytes_max` holds the longest stage name's key.
    };
    const key_index = std.mem.indexOf(u8, body, key) orelse return error.AnswerMalformed;
    const column = body[key_index + key.len ..];
    std.debug.assert(column.len < body.len);
    return column;
}

/// The first `"next":` in `body`: a cursor, or null at a column's end. A
/// cursor needs no escapes (`api.column_cursor`).
fn answer_next(body: []const u8) !?[]const u8 {
    const key = "\"next\":";
    const key_index = std.mem.indexOf(u8, body, key) orelse return error.AnswerMalformed;
    const value = body[key_index + key.len ..];
    if (std.mem.startsWith(u8, value, "null")) return null;
    if (!std.mem.startsWith(u8, value, "\"")) return error.AnswerMalformed;
    const end = std.mem.indexOfScalarPos(u8, value, 1, '"') orelse return error.AnswerMalformed;
    const text = value[1..end];
    if (text.len == 0) return error.AnswerMalformed;
    if (text.len > api.column_cursor.text_bytes_max) return error.AnswerMalformed;
    return text;
}

// The answers' IDs and cursors, read as the server writes them, and what
// is not one.
test "an answer's ID and next cursor are read" {
    try std.testing.expectEqual(5, try answer_id("{\"id\":\"TL-5\",\"name\":\"New\"}", "TL-"));
    const comment = "{\"id\":\"C-189\",\"ticketId\":\"TL-1\"}";
    try std.testing.expectEqual(189, try answer_id(comment, "C-"));
    try std.testing.expectError(error.AnswerMalformed, answer_id("{\"id\":\"C-1\"}", "TL-"));
    try std.testing.expectError(error.AnswerMalformed, answer_id("{\"name\":\"x\"}", "TL-"));
    try std.testing.expectError(error.AnswerMalformed, answer_id("{\"id\":\"TL-x\"}", "TL-"));
    try std.testing.expectError(error.AnswerMalformed, answer_id("{\"id\":\"TL-0\"}", "TL-"));
    const level =
        \\{"columns":{"backlog":{"count":3,"cards":[{"id":"TL-1"}],"next":"1.0.V"},
        \\"todo":{"count":1,"cards":[{"id":"TL-2"}],"next":null}}}
    ;
    const backlog = try answer_column(level, .backlog);
    try std.testing.expectEqualStrings("1.0.V", (try answer_next(backlog)).?);
    try std.testing.expectEqual(null, try answer_next(try answer_column(level, .todo)));
    try std.testing.expectError(error.AnswerMalformed, answer_column(level, .done));
    try std.testing.expectError(error.AnswerMalformed, answer_next("{\"next\":1}"));
    try std.testing.expectError(error.AnswerMalformed, answer_next("{\"next\":\"\"}"));
    try std.testing.expectError(error.AnswerMalformed, answer_next("{\"cards\":[]}"));
}

/// The small board of the seam tests: 32 levels of 256, 50 children a
/// parent, so its top columns of 64 have next pages.
const test_shape: Shape = .{
    .ticket_count = 8_192,
    .level_count = 32,
    .children_per_parent = 50,
    .comments_per_ticket = 2,
};

/// Seeds `test_shape` at `path`, serves it, and runs the load with
/// `mix_shape` (the seeded one, or one the file does not hold) into
/// `records`. The server is stopped before the caller checks anything.
fn test_run(
    path: [:0]const u8,
    mix_shape: *const Shape,
    duration_seconds: u16,
    client_count: u8,
    records: *Records,
) !void {
    const tallies = try std.testing.allocator.alloc(seed.Tally, test_shape.ticket_count);
    defer std.testing.allocator.free(tallies);
    try seed.write(path, &test_shape, tallies);
    const io = std.testing.io;
    var server: ServerProcess = undefined;
    try server.start(io, .{ .server_path = bench_options.server_path, .database_path = path });
    errdefer server.child.kill(io);
    records.init();
    const options: Options = .{
        .port = server.port,
        .shape = mix_shape,
        .duration_seconds = duration_seconds,
        .client_count = client_count,
    };
    try run(records, std.testing.allocator, io, &options);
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
// counted once, and the board ends with the tickets and comments it began
// with.
test "the load run drives a real server, and the board keeps its size" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    const records = try std.testing.allocator.create(Records);
    defer std.testing.allocator.destroy(records);
    try test_run(path, &test_shape, 2, 8, records);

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
    try test_run(path, &larger, 1, 2, records);

    var failure_count: u32 = 0;
    var timed_count: u32 = 0;
    for (std.enums.values(targets.Operation)) |operation| {
        failure_count += records.failure_counts.get(operation);
        timed_count += records.histograms.getPtr(operation).total_count;
    }
    try std.testing.expect(failure_count >= 1);
    try std.testing.expectEqual(0, records.histograms.getPtr(.ticket_create).total_count);
    try std.testing.expectEqual(0, records.changed_count);
    try std.testing.expectEqual(2 * Pacing.slot_count(1), timed_count + failure_count);
    try test_expect_size(path);
}
