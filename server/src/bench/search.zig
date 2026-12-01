//! The search case (M22a.11): on the full board, after the load run and on
//! its server, one client times `sample_count` searches one after another,
//! with no other load. The searches take turns through the kinds of `Kind`:
//! a search for text the board holds is timed as `search_found`, one with a
//! character missing or wrong, or for text found nowhere, as `search_fuzzy`.
//! A found search may still read many rows: one whose exact pass finds
//! fewer than 50 tickets runs the fuzzy pass too, and an ID shares a half
//! with about 1% of the IDs, a comment's number with about 100,000 comments.
//!
//! The case first sends the same searches untimed, to warm the pages the
//! timed ones read, as the one-level case does. Each send is timed from when
//! it is sent, its connect left out, as the load's are. A failed timed send
//! is counted as a failure of its operation, and the case goes on: each
//! search stands alone, and the load run's results are kept. Search has no
//! target in design section 4, so its times are only recorded; but a failed
//! search misses the run, as any operation's failure does. A search
//! whose words' halves are common but which matches nothing reads every row
//! its halves find; at full size that can outlast a client's wait, so probe
//! G (`search_probe.zig`) times it on a clone.

const std = @import("std");
const api = @import("api");
const board = @import("board");
const sqlite = @import("sqlite");
const Client = @import("Client.zig");
const Shape = @import("Shape.zig");
const ServerProcess = @import("ServerProcess.zig");
const load = @import("load.zig");
const seed = @import("seed.zig");
const targets = @import("targets.zig");
const bench_options = @import("bench_options");

/// The seed of the numbers the searches draw, the same on each pass and
/// each run.
const searches_seed: u64 = 0;
/// The searches timed: each kind in turn, so about 300 of each operation,
/// and each p99 is about the third-longest of its kind.
pub const sample_count: u32 = 600;

/// The kinds of search, each matched against the seed's text: a ticket's
/// name is "Ticket " and its number, and a comment's text ends "number " and
/// its number in 10 digits.
const Kind = enum {
    /// A ticket by the words of its name.
    name,
    /// A ticket by its ID.
    id,
    /// A comment by its number.
    comment,
    /// "ticket" with a character missing, so it matches only by the fuzzy rule.
    missing,
    /// "ticket" with a character wrong, so it matches only by the fuzzy rule.
    wrong,
    /// A word on no ticket, whose halves are in no text either.
    nowhere,

    /// The operation its time is recorded as.
    fn operation(kind: Kind) targets.Operation {
        return switch (kind) {
            .name, .id, .comment => .search_found,
            .missing, .wrong, .nowhere => .search_fuzzy,
        };
    }
};

/// Whether a pass of the searches records its times.
const Timing = enum { timed, untimed };

/// The searches' targets: a space is sent as `%20`.
const target_prefix = "/api/search?q=";
const ticket_word = "ticket";
const name_prefix = target_prefix ++ ticket_word ++ "%20";
const id_prefix = target_prefix ++ board.ticket_id.id_prefix;
const comment_word = "number";
const comment_prefix = target_prefix ++ comment_word ++ "%20";
const comment_format = std.fmt.comptimePrint("{s}{{d:0>{d}}}", .{
    comment_prefix,
    seed.number_digits_max,
});
const missing_word = "tickt";
const wrong_word = "tocket";
const nowhere_word = "zebra";

comptime {
    // The samples are whole rounds of the kinds, half of them found and
    // half fuzzy, so each operation has `sample_count / 2`.
    std.debug.assert(sample_count % std.enums.values(Kind).len == 0);
    var kind_count_found: u32 = 0;
    for (std.enums.values(Kind)) |kind| {
        if (kind.operation() == .search_found) kind_count_found += 1;
    }
    std.debug.assert(kind_count_found * 2 == std.enums.values(Kind).len);
    // A ticket's name starts with the word the name searches use.
    std.debug.assert(std.ascii.eqlIgnoreCase(seed.name_prefix, ticket_word ++ " "));
    // The longest number fits a target after each prefix.
    for ([_][]const u8{ name_prefix, id_prefix, comment_prefix }) |prefix| {
        std.debug.assert(prefix.len + seed.number_digits_max <= api.limits.target_bytes_max);
    }
    // A comment's number follows "number " in the seed's text.
    std.debug.assert(std.mem.endsWith(u8, seed.comment_filler, comment_word ++ " "));
    // One character missing from "ticket", and one wrong, each forgiven at
    // its length.
    std.debug.assert(missing_word.len + 1 == ticket_word.len);
    std.debug.assert(wrong_word.len == ticket_word.len);
    std.debug.assert(!std.mem.eql(u8, wrong_word, ticket_word));
    std.debug.assert(missing_word.len >= board.search.word_chars_missing_min);
    std.debug.assert(wrong_word.len >= board.search.word_chars_wrong_min);
    std.debug.assert(nowhere_word.len >= board.search.word_chars_indexed_min);
}

/// Runs the case against the server `client` sends to, on a board of
/// `shape`, into `records`, whose search times and failures are empty.
pub fn run(records: *load.Records, io: std.Io, client: *Client, shape: *const Shape) void {
    std.debug.assert(shape.ticket_count >= 1);
    std.debug.assert(shape.comment_count() >= 1);
    for ([_]targets.Operation{ .search_found, .search_fuzzy }) |operation| {
        std.debug.assert(records.histograms.getPtr(operation).total_count == 0);
        std.debug.assert(records.failure_counts.get(operation) == 0);
    }
    searches_run(records, io, client, shape, .untimed);
    for ([_]targets.Operation{ .search_found, .search_fuzzy }) |operation| {
        std.debug.assert(records.histograms.getPtr(operation).total_count == 0);
        std.debug.assert(records.failure_counts.get(operation) == 0);
    }
    searches_run(records, io, client, shape, .timed);
    var send_count: u32 = 0;
    for ([_]targets.Operation{ .search_found, .search_fuzzy }) |operation| {
        send_count += records.histograms.getPtr(operation).total_count;
        send_count += records.failure_counts.get(operation);
    }
    std.debug.assert(send_count == sample_count);
}

/// Sends the `sample_count` searches, the same ones on each pass (a fixed
/// seed), and records their times, and their failures, when `timing` says
/// so: a send with no answer, or an answer that is not 2xx, is a failure.
fn searches_run(
    records: *load.Records,
    io: std.Io,
    client: *Client,
    shape: *const Shape,
    comptime timing: Timing,
) void {
    std.debug.assert(shape.ticket_count >= 1);
    var prng: std.Random.DefaultPrng = .init(searches_seed);
    const random = prng.random();
    var target_buffer: [api.limits.target_bytes_max]u8 = undefined;
    const kinds = std.enums.values(Kind);
    // Whole rounds of the kinds (asserted at comptime).
    for (0..@divExact(sample_count, kinds.len)) |_| {
        for (kinds) |kind| {
            const target = query_target(kind, shape, random, &target_buffer);
            const request: Client.Request = .{ .method = .GET, .target = target };
            const sent = client.send_now_connect_untimed(io, &request);
            switch (timing) {
                .timed => searches_run_record(records, io, kind.operation(), sent),
                // A warm-up failure is not counted: the timed pass sends the
                // same search, and counts it.
                .untimed => {},
            }
        }
    }
}

/// Records a timed search's time as `operation`, or, when `sent` failed (no
/// connection, no answer, or an answer that is not 2xx), a failure of it.
fn searches_run_record(
    records: *load.Records,
    io: std.Io,
    operation: targets.Operation,
    sent: anyerror!Client.Answer,
) void {
    std.debug.assert(operation == .search_found or operation == .search_fuzzy);
    const answer = sent catch {
        records.failures_add(io, operation, 1);
        return;
    };
    records.record(io, operation, answer.duration_microseconds);
}

/// The target of a search of kind `kind`, with a ticket's or a comment's
/// number drawn from `shape` when it takes one, written into `buffer`.
fn query_target(
    kind: Kind,
    shape: *const Shape,
    random: std.Random,
    buffer: *[api.limits.target_bytes_max]u8,
) []const u8 {
    std.debug.assert(shape.ticket_count >= 1);
    std.debug.assert(shape.comment_count() >= 1);
    // Each fits with the longest number (asserted at comptime).
    const target = switch (kind) {
        .name => std.fmt.bufPrint(buffer, name_prefix ++ "{d}", .{
            random.intRangeAtMost(u32, 1, shape.ticket_count),
        }) catch unreachable,
        .id => std.fmt.bufPrint(buffer, id_prefix ++ "{d}", .{
            random.intRangeAtMost(u32, 1, shape.ticket_count),
        }) catch unreachable,
        .comment => std.fmt.bufPrint(buffer, comment_format, .{
            random.intRangeAtMost(u32, 1, shape.comment_count()),
        }) catch unreachable,
        .missing => target_prefix ++ missing_word,
        .wrong => target_prefix ++ wrong_word,
        .nowhere => target_prefix ++ nowhere_word,
    };
    std.debug.assert(std.mem.startsWith(u8, target, target_prefix));
    std.debug.assert(target.len <= api.limits.target_bytes_max);
    return target;
}

// The case at small size, served by the real server: every search is timed
// once, as found or fuzzy by its kind, and every answer is 2xx.
test "the search case drives a real server on a small board" {
    const shape = &load.test_shape;
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");

    const tallies = try std.testing.allocator.alloc(seed.Tally, shape.ticket_count);
    defer std.testing.allocator.free(tallies);

    try seed.write(path, shape, tallies);

    const answer_buffer = try std.testing.allocator.create([Client.answer_bytes_max]u8);
    defer std.testing.allocator.destroy(answer_buffer);

    const records = try std.testing.allocator.create(load.Records);
    defer std.testing.allocator.destroy(records);

    records.* = .{};

    const io = std.testing.io;
    var server: ServerProcess = undefined;
    try server.start(io, .{ .server_path = bench_options.server_path, .database_path = path });
    var client: Client = .{ .port = server.port, .answer_buffer = answer_buffer };
    run(records, io, &client, shape);
    _ = try server.stop(io);

    // Half the kinds are found, half fuzzy (asserted at comptime).
    const sample_count_found = records.histograms.getPtr(.search_found).total_count;
    const sample_count_fuzzy = records.histograms.getPtr(.search_fuzzy).total_count;
    try std.testing.expectEqual(@divExact(sample_count, 2), sample_count_found);
    try std.testing.expectEqual(@divExact(sample_count, 2), sample_count_fuzzy);
}

// Each search's target, with its number in place: a name's and an ID's from
// the tickets, a comment's in 10 digits from the comments.
test "each search's target holds a number of its kind" {
    const shape = &load.test_shape;
    var prng: std.Random.DefaultPrng = .init(0);
    const random = prng.random();
    var buffer: [api.limits.target_bytes_max]u8 = undefined;
    const name = query_target(.name, shape, random, &buffer);
    const name_number = try std.fmt.parseInt(u32, name[name_prefix.len..], 10);
    try std.testing.expect(name_number >= 1);
    try std.testing.expect(name_number <= shape.ticket_count);
    const id = query_target(.id, shape, random, &buffer);
    const id_number = try std.fmt.parseInt(u32, id[id_prefix.len..], 10);
    try std.testing.expect(id_number >= 1);
    try std.testing.expect(id_number <= shape.ticket_count);
    const comment = query_target(.comment, shape, random, &buffer);
    const comment_text = comment[comment_prefix.len..];
    try std.testing.expectEqual(seed.number_digits_max, comment_text.len);
    const comment_number = try std.fmt.parseInt(u32, comment_text, 10);
    try std.testing.expect(comment_number >= 1);
    try std.testing.expect(comment_number <= shape.comment_count());
    const nowhere = query_target(.nowhere, shape, random, &buffer);
    try std.testing.expectEqualStrings(target_prefix ++ nowhere_word, nowhere);
}

// A search with no server to answer is a failure of its operation, not an
// error: the case counts every send and goes on, so the load run's results
// are kept. Port 1 is a system port no test server listens on.
test "a failed search is counted, and the case goes on" {
    const shape = &load.test_shape;

    const answer_buffer = try std.testing.allocator.create([Client.answer_bytes_max]u8);
    defer std.testing.allocator.destroy(answer_buffer);

    const records = try std.testing.allocator.create(load.Records);
    defer std.testing.allocator.destroy(records);

    records.* = .{};
    const io = std.testing.io;
    var client: Client = .{ .port = 1, .answer_buffer = answer_buffer };
    run(records, io, &client, shape);
    for ([_]targets.Operation{ .search_found, .search_fuzzy }) |operation| {
        try std.testing.expectEqual(0, records.histograms.getPtr(operation).total_count);
        const failure_count = records.failure_counts.get(operation);
        try std.testing.expectEqual(@divExact(sample_count, 2), failure_count);
    }
}
