//! The one-level case (design section 4): on the board whose tickets are all
//! sub-tickets of TL-1 in its Backlog, one client times, one after another
//! and with no other load, the level read, the next page, and moves to index
//! 0, 1,000, the middle (499,999 of the full column's 999,998 others) and the
//! end. Then one full re-key through the public path: moves into one gap,
//! between the column's first two tickets, until the column's re-key count
//! goes up, timing the move that re-keyed it. Before any of it, it reads the
//! level and the pages it will time once, untimed, to warm them.

const std = @import("std");
const api = @import("api");
const sqlite = @import("sqlite");
const Client = @import("Client.zig");
const Cursor = @import("Cursor.zig");
const Mix = @import("Mix.zig");
const ServerProcess = @import("ServerProcess.zig");
const load = @import("load.zig");
const scan = @import("scan.zig");
const seed = @import("seed.zig");
const targets = @import("targets.zig");
const bench_options = @import("bench_options");

/// The times of each operation but the re-key. Moves to the top and the end
/// count up or down on short keys, but the near and the middle moves each go
/// into one gap between two keys, so they stay under the moves that re-key
/// it, and the re-key is the last step. A run that ends there leaves a
/// column of even keys for the next run; one that fails part-way leaves its
/// gaps long in the kept file, and the next run may re-key sooner.
pub const sample_count: u32 = 100;
/// The moves into one gap between two keys that re-key a column: about 300,
/// as a gap's key grows one character for every five moves, up to 64
/// (design section 3).
const gap_move_count_rekey: u32 = 300;
/// The moves into one gap after which a column that has not re-keyed is a
/// fault: several times what a re-key needs.
const rekey_move_count_max: u32 = 2_000;
/// TL-1, the parent of every other ticket.
pub const parent_number: u32 = 1;

const level_target = std.fmt.comptimePrint("/api/levels/TL-{d}", .{parent_number});
const page_format = std.fmt.comptimePrint("{s}/columns/backlog?after={{s}}", .{level_target});

comptime {
    std.debug.assert(sample_count >= 1);
    std.debug.assert(sample_count < gap_move_count_rekey);
    std.debug.assert(rekey_move_count_max > gap_move_count_rekey);
    const cursor_longest: [api.column_cursor.text_bytes_max]u8 = @splat('V');
    std.debug.assert(
        std.fmt.count(page_format, .{&cursor_longest}) <= api.limits.target_bytes_max,
    );
}

/// Whether a walk of next pages records its times.
const Timing = enum { timed, untimed };

/// Where a move goes in the column.
const Position = enum { first, second, near, middle, last };

/// A timed move: where it goes, and the operation it is timed as.
const Move = struct { position: Position, operation: targets.Operation };
const moves = [_]Move{
    .{ .position = .first, .operation = .one_level_move_first },
    .{ .position = .near, .operation = .one_level_move_near },
    .{ .position = .middle, .operation = .one_level_move_middle },
    .{ .position = .last, .operation = .one_level_move_last },
};

/// The operations the case times, `sample_count` times each.
const sampled = [_]targets.Operation{
    .one_level_read,      .one_level_page,      .one_level_move_first,
    .one_level_move_near, .one_level_move_last, .one_level_move_middle,
};

/// Runs the case against the server `client` sends to, on a board of
/// `sub_ticket_count` sub-tickets under TL-1, into empty `records`. Any
/// answer that is not 2xx stops it, as the case is one sequence.
pub fn run(records: *load.Records, io: std.Io, client: *Client, sub_ticket_count: u32) !void {
    std.debug.assert(sub_ticket_count >= 2);
    std.debug.assert(sub_ticket_count <= seed.one_level_sub_ticket_count_full);
    for (sampled) |operation| {
        std.debug.assert(records.histograms.getPtr(operation).total_count == 0);
    }
    std.debug.assert(records.histograms.getPtr(.one_level_rekey).total_count == 0);

    // A fixed seed: each run moves the same tickets.
    var prng: std.Random.DefaultPrng = .init(0);
    var case: Case = .{
        .records = records,
        .io = io,
        .client = client,
        .sub_ticket_count = sub_ticket_count,
        .random = prng.random(),
    };
    const cursor_warm = try case.warm_run();
    // The warm-up records nothing.
    for (sampled) |operation| {
        std.debug.assert(records.histograms.getPtr(operation).total_count == 0);
    }
    std.debug.assert(records.histograms.getPtr(.one_level_rekey).total_count == 0);
    const cursor_first = try case.reads_run();
    // Nothing changed the column in between, so the warm-up read the pages
    // the timed walk reads.
    std.debug.assert(std.mem.eql(u8, cursor_warm.text(), cursor_first.text()));
    try case.pages_run(&cursor_first, .timed);
    try case.moves_run();
    try case.rekey_run();
    for (sampled) |operation| {
        std.debug.assert(records.histograms.getPtr(operation).total_count == sample_count);
    }
    std.debug.assert(records.histograms.getPtr(.one_level_rekey).total_count == 1);
}

/// One run of the case with one client.
const Case = struct {
    records: *load.Records,
    io: std.Io,
    client: *Client,
    sub_ticket_count: u32,
    random: std.Random,

    /// Times `sample_count` level reads, and gives the Backlog's first
    /// next-page cursor.
    fn reads_run(case: *Case) !Cursor {
        var cursor_first: Cursor = undefined;
        for (0..sample_count) |_| {
            cursor_first.set(try case.backlog_next_read(.timed));
        }
        std.debug.assert(cursor_first.length >= 1);
        return cursor_first;
    }

    /// Reads the level and the pages the timed walk reads, untimed, so the
    /// timed reads find the file in the system's file cache, as the board's
    /// reads find theirs after its load, and gives the Backlog's first
    /// next-page cursor. The case runs after the board's run, which likely
    /// pushes this file out of the cache, and a cold read of a page takes up
    /// to about 20 ms (design section 4).
    fn warm_run(case: *Case) !Cursor {
        var cursor_first: Cursor = undefined;
        cursor_first.set(try case.backlog_next_read(.untimed));
        try case.pages_run(&cursor_first, .untimed);
        std.debug.assert(cursor_first.length >= 1);
        return cursor_first;
    }

    /// Reads the level, timed as `timing` says, and gives the Backlog's
    /// next-page cursor, valid until the next send.
    fn backlog_next_read(case: *Case, comptime timing: Timing) ![]const u8 {
        const request: Client.Request = .{ .method = .GET, .target = level_target };
        const answer = try case.send(timing, .one_level_read, &request);
        const next = try scan.column_next(answer.body, .backlog) orelse {
            return error.ColumnShort;
        };
        std.debug.assert(next.len >= 1);
        return next;
    }

    /// Reads `sample_count` next pages, timed as `timing` says, walking the
    /// column from its first cursor and starting again at the first when it
    /// reaches the end.
    fn pages_run(case: *Case, cursor_first: *const Cursor, comptime timing: Timing) !void {
        std.debug.assert(cursor_first.length >= 1);
        var cursor = cursor_first.*;
        var target_buffer: [api.limits.target_bytes_max]u8 = undefined;
        for (0..sample_count) |_| {
            const target = std.fmt.bufPrint(&target_buffer, page_format, .{cursor.text()}) catch {
                unreachable; // The longest cursor fits (asserted at comptime).
            };
            const request: Client.Request = .{ .method = .GET, .target = target };
            const answer = try case.send(timing, .one_level_page, &request);
            cursor.set(try scan.next(answer.body) orelse cursor_first.text());
        }
        std.debug.assert(cursor.length >= 1);
    }

    /// Times `sample_count` moves to each of the four indexes.
    fn moves_run(case: *Case) !void {
        var target_buffer: [api.limits.target_bytes_max]u8 = undefined;
        var body_buffer: [load.body_bytes_max]u8 = undefined;
        for (moves) |move| {
            for (0..sample_count) |_| {
                const request = case.move_request(move.position, &target_buffer, &body_buffer);
                _ = try case.send_timed(move.operation, &request);
            }
        }
    }

    /// Moves sub-tickets between the first two, one at a time, until the
    /// column's re-key count goes up, and records only the move that
    /// re-keyed it. The count comes from the cursor of an untimed level read
    /// after each move.
    fn rekey_run(case: *Case) !void {
        const rekey_count_before = try case.rekey_count_read();
        var target_buffer: [api.limits.target_bytes_max]u8 = undefined;
        var body_buffer: [load.body_bytes_max]u8 = undefined;
        for (0..rekey_move_count_max) |_| {
            const request = case.move_request(.second, &target_buffer, &body_buffer);
            const answer = try case.send_untimed(&request);
            const rekey_count = try case.rekey_count_read();
            // A count that goes down is the server's fault, not a re-key.
            if (rekey_count < rekey_count_before) return error.AnswerMalformed;
            if (rekey_count == rekey_count_before) continue;
            case.records.record(case.io, .one_level_rekey, answer.duration_microseconds);
            return;
        }
        return error.NoRekey;
    }

    /// The move of a random sub-ticket to `position` among the column's
    /// other tickets, written into the buffers with the load run's formats.
    fn move_request(
        case: *Case,
        position: Position,
        target_buffer: *[api.limits.target_bytes_max]u8,
        body_buffer: *[load.body_bytes_max]u8,
    ) Client.Request {
        std.debug.assert(case.sub_ticket_count >= 2);
        // The sub-tickets are TL-2 to TL-(count + 1); a move keeps the
        // column's count, so the others are one fewer.
        const ticket_last = case.sub_ticket_count + 1;
        const ticket = case.random.intRangeAtMost(u32, parent_number + 1, ticket_last);
        std.debug.assert(ticket > parent_number);
        std.debug.assert(ticket <= ticket_last);
        const other_count = case.sub_ticket_count - 1;
        const index = switch (position) {
            .first => 0,
            .second => 1,
            .near => @min(Mix.move_near_index_max, other_count),
            .middle => @divFloor(other_count, 2),
            .last => other_count,
        };
        std.debug.assert(index <= other_count);
        // Each fits its buffer (asserted at comptime in `load`).
        const target = std.fmt.bufPrint(target_buffer, load.target_ticket_part_format, .{
            ticket, "place",
        }) catch unreachable;
        const body = std.fmt.bufPrint(body_buffer, load.body_move_format, .{
            "backlog", index,
        }) catch unreachable;
        return .{ .method = .PUT, .target = target, .body = body };
    }

    /// The column's re-key count, from the cursor of a level read.
    fn rekey_count_read(case: *Case) !u32 {
        // The column re-keys only with a gap between two sub-tickets to move into.
        std.debug.assert(case.sub_ticket_count >= 2);
        const next = try case.backlog_next_read(.untimed);
        const cursor = api.column_cursor.parse(next) catch return error.AnswerMalformed;
        // A Backlog cursor's ticket is one of the sub-tickets.
        if (cursor.number <= parent_number) return error.AnswerMalformed;
        if (cursor.number > case.sub_ticket_count + 1) return error.AnswerMalformed;
        return cursor.rekey_count;
    }

    /// Sends `request` now, and records its time as `operation` when
    /// `timing` says so.
    fn send(
        case: *Case,
        comptime timing: Timing,
        operation: targets.Operation,
        request: *const Client.Request,
    ) !Client.Answer {
        std.debug.assert(request.target.len >= 1);
        return switch (timing) {
            .timed => case.send_timed(operation, request),
            .untimed => case.send_untimed(request),
        };
    }

    /// Sends `request` now and records its time as `operation`.
    fn send_timed(
        case: *Case,
        operation: targets.Operation,
        request: *const Client.Request,
    ) !Client.Answer {
        const histogram = case.records.histograms.getPtr(operation);
        const count_before = histogram.total_count;
        const answer = try case.send_untimed(request);
        case.records.record(case.io, operation, answer.duration_microseconds);
        std.debug.assert(histogram.total_count == count_before + 1);
        return answer;
    }

    /// Sends `request` now; an answer that is not 2xx is an error.
    fn send_untimed(case: *Case, request: *const Client.Request) !Client.Answer {
        std.debug.assert(request.target[0] == '/');
        return case.client.send_now(case.io, request);
    }
};

// Seam 3 at small size: TL-1 and 4,000 sub-tickets, served by the real
// server. The near index (1,000) and the middle (1,999) are far apart. Every
// operation of the case is timed, 100 times each and the re-key once, every
// answer is 2xx, and the board keeps its tickets.
test "the one-level case drives a real server on a small column" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    const sub_ticket_count = 4_000;
    try seed.write_one_level(path, sub_ticket_count);

    const io = std.testing.io;
    const answer_buffer = try std.testing.allocator.create([Client.answer_bytes_max]u8);
    defer std.testing.allocator.destroy(answer_buffer);
    const records = try std.testing.allocator.create(load.Records);
    defer std.testing.allocator.destroy(records);
    records.* = .{};
    var server: ServerProcess = undefined;
    try server.start(io, .{ .server_path = bench_options.server_path, .database_path = path });
    // Only until `stop`, which ends the process itself and leaves `server`
    // undefined; the checks come after it.
    {
        errdefer server.abort(io);
        var client: Client = .{ .port = server.port, .answer_buffer = answer_buffer };
        try run(records, io, &client, sub_ticket_count);
    }
    _ = try server.stop(io);

    for (sampled) |operation| {
        try std.testing.expectEqual(sample_count, records.histograms.getPtr(operation).total_count);
    }
    try std.testing.expectEqual(1, records.histograms.getPtr(.one_level_rekey).total_count);

    var database = try sqlite.Database.open(path, .read_only);
    defer database.close();
    var statement = try database.prepare("SELECT tickets FROM totals");
    defer statement.finalize();
    try std.testing.expectEqual(.row, try statement.step());
    try std.testing.expectEqual(sub_ticket_count + 1, statement.column_integer(0));
}
