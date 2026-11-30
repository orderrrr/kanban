//! What the store's tests and the write probe share: a fixed time, a store
//! on a new file, text at a limit, tickets made one commit each, a reader's
//! snapshot held, a board rebuilt at SQLite's default page size, a WAL folded
//! and emptied, and the search index's segment count.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const Store = @import("Store.zig");
const Diagnostics = @import("Diagnostics.zig");
const tickets = @import("tickets.zig");
const Ticket = @import("Ticket.zig");
const Comment = @import("Comment.zig");
const comments = @import("comments.zig");
const lookup = @import("lookup.zig");
const time = @import("time.zig");
const settings = @import("settings.zig");
const migrations = @import("migrations.zig");

/// Rebuilds the board at `path`, closed, with SQLite's default page size, as
/// a board made before the store's own page size: one the store rebuilds.
pub fn page_bytes_sqlite_set(path: [:0]const u8) !void {
    std.debug.assert(path.len >= 1);
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try database.exec(std.fmt.comptimePrint(
        "PRAGMA journal_mode = DELETE; PRAGMA page_size = {d}; VACUUM; PRAGMA journal_mode = WAL;",
        .{settings.page_bytes_sqlite_default},
    ));
    const page_bytes = try migrations.page_bytes_read(&database);
    try std.testing.expectEqual(settings.page_bytes_sqlite_default, page_bytes);
}

/// A temporary directory for one test's file.
pub const temporary_directory = sqlite.testing.temporary_directory;

/// The time the tests make every change at.
pub const now: time.Time = "2026-11-23T10:00:00.000Z".*;

/// Folds in what the WAL of `database` holds and empties it, so it starts
/// again at its header: a clone may come with a WAL, or one its migrations
/// left. A reader's snapshot that stops the fold is `CheckpointBusy`.
pub fn log_empty(database: *sqlite.Database) !void {
    var truncate = try database.prepare("PRAGMA wal_checkpoint(TRUNCATE)");
    defer truncate.finalize();

    // SQLite answers the checkpoint with one row.
    const answer = try truncate.step();
    std.debug.assert(answer == .row);
    if (truncate.column_integer(0) != 0) return error.CheckpointBusy;
    // A whole fold leaves no frames.
    std.debug.assert(truncate.column_integer(1) == 0);
}

/// The segments the search index holds now: each has rows in its `_idx`
/// table.
pub fn search_segment_count(database: *sqlite.Database) !u32 {
    var segments = try database.prepare("SELECT count(DISTINCT segid) FROM ticket_search_idx");
    defer segments.finalize();

    const result = try segments.step();
    std.debug.assert(result == .row);
    const count = segments.column_integer(0);
    std.debug.assert(count >= 0);
    return @intCast(count);
}

/// Opens a store with one reader on a new file in `directory`.
pub fn store_open(store: *Store, directory: *std.testing.TmpDir) !void {
    try store_open_readers(store, directory, 1);
}

/// Opens a store with `reader_count` readers on a new file in `directory`.
pub fn store_open_readers(store: *Store, directory: *std.testing.TmpDir, reader_count: u8) !void {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, directory, "board.db");
    var diagnostics: Diagnostics = .{};
    try store.open(path, reader_count, &diagnostics);
}

/// Makes a chain of `depth` tickets named "Level", each under the one before
/// (TL-1 at the top, TL-`depth` the deepest), for a test.
pub fn chain_make(store: *Store, depth: u32) !void {
    std.debug.assert(depth >= 1);
    std.debug.assert(depth <= board.limits.depth_max);
    var made: Ticket = undefined;
    var parent: ?u32 = null;
    for (0..depth) |_| {
        const new: tickets.New = .{ .parent = parent, .name = "Level", .dates = null };
        try tickets.create(store, &new, &now, &made);
        parent = made.number;
    }
    std.debug.assert(made.number == depth);
}

/// `piece` written `count` times, for tests of long text: the board's own,
/// so the two cannot drift apart. Call it at comptime.
pub const repeated = board.text.repeated;

/// Of the refusals a request breaks, the one the board gives: the first in
/// `board.refusal.order`.
pub fn first_in_order(refusals: []const board.refusal.Refusal) board.refusal.Refusal {
    std.debug.assert(refusals.len >= 1);
    for (board.refusal.order) |refusal| {
        if (std.mem.indexOfScalar(board.refusal.Refusal, refusals, refusal) != null) return refusal;
    }
    unreachable; // Every refusal is in the order.
}

/// The tables a statement may read whole: each holds a row or two.
const scan_tables_allowed = [_][]const u8{ "sqlite_sequence", "totals" };

/// The column of an `EXPLAIN QUERY PLAN` row that says what one step does
/// (after id, parent and an unused column).
const explain_detail_column: u16 = 3;

/// The most rows one statement's plan has: a statement reads at most a few
/// tables, with a foreign key's action on each.
const explain_row_count_max: u32 = 16;

/// The bytes of one `EXPLAIN QUERY PLAN` text: the longest statement is about
/// 300 bytes, and a longer one fails the test with `NoSpaceLeft`.
const explain_bytes_max: u32 = 1024;

/// The steps of one statement's `EXPLAIN QUERY PLAN`, read one at a time.
/// Some statements (an upsert) have no steps, and nested foreign-key actions
/// (a cascade's own cascade) do not show in a plan. Public for the bench's
/// read probe, which prints a plan.
pub const Plan = struct {
    explain: sqlite.Statement,
    row_count: u32 = 0,

    pub fn init(plan: *Plan, database: *sqlite.Database, statement_sql: []const u8) !void {
        var buffer: [explain_bytes_max]u8 = undefined;
        const explain_sql = try std.fmt.bufPrintSentinel(&buffer, "EXPLAIN QUERY PLAN {s}", .{
            statement_sql,
        }, 0);
        plan.* = .{ .explain = try database.prepare(explain_sql) };
    }

    pub fn deinit(plan: *Plan) void {
        plan.explain.finalize();
        plan.* = undefined;
    }

    /// What the next step does, or null after the last.
    pub fn next_detail(plan: *Plan) !?[]const u8 {
        if (try plan.explain.step() == .done) return null;
        std.debug.assert(plan.row_count < explain_row_count_max);
        plan.row_count += 1;
        return plan.explain.column_text(explain_detail_column);
    }
};

/// How many steps of `statement_sql`'s plan on `database` read a whole table
/// that grows with the board: a `SCAN` of any table but the allowed ones, or
/// an automatic index, which SQLite builds by reading a whole table.
pub fn plan_scan_count(database: *sqlite.Database, statement_sql: []const u8) !u32 {
    var plan: Plan = undefined;
    try plan.init(database, statement_sql);
    defer plan.deinit();

    var scan_count: u32 = 0;
    while (try plan.next_detail()) |detail| {
        if (std.mem.indexOf(u8, detail, "AUTOMATIC") != null) scan_count += 1;
        if (!std.mem.startsWith(u8, detail, "SCAN ")) continue;
        const table = std.mem.sliceTo(detail["SCAN ".len..], ' ');
        if (scan_allowed(table)) continue;
        if (full_text_match(detail)) continue;
        scan_count += 1;
    }
    return scan_count;
}

/// Whether a step of `statement_sql`'s plan on `database` names `text`, such
/// as the index it should use.
pub fn plan_names(database: *sqlite.Database, statement_sql: []const u8, text: []const u8) !bool {
    std.debug.assert(text.len >= 1);
    var plan: Plan = undefined;
    try plan.init(database, statement_sql);
    defer plan.deinit();

    while (try plan.next_detail()) |detail| {
        if (std.mem.indexOf(u8, detail, text) != null) return true;
    }
    return false;
}

/// Whether a plan's step reads an FTS5 table through its full-text index: a
/// virtual table "scan" whose index string holds `M`, FTS5's mark for MATCH.
/// Without a MATCH, FTS5 reads every row, and the step counts as a scan.
fn full_text_match(detail: []const u8) bool {
    std.debug.assert(detail.len >= 1);
    const marker = "VIRTUAL TABLE INDEX ";
    const at = std.mem.indexOf(u8, detail, marker) orelse return false;
    const index = detail[at + marker.len ..];
    const colon = std.mem.indexOfScalar(u8, index, ':') orelse return false;
    const index_string = index[colon + 1 ..];
    // SQLite writes one colon; a plan with another is not one this reads.
    if (std.mem.indexOfScalar(u8, index_string, ':') != null) return false;
    return std.mem.indexOfScalar(u8, index_string, 'M') != null;
}

/// Whether `table` is one a statement may read whole.
fn scan_allowed(table: []const u8) bool {
    for (scan_tables_allowed) |allowed| {
        if (std.mem.eql(u8, table, allowed)) return true;
    }
    return false;
}

/// The queries the counts check runs, each giving how many counts disagree
/// with the tickets, comments and decisions themselves.
const count_checks = [_][:0]const u8{
    // A column of tickets whose count is missing or wrong.
    \\SELECT count(*) FROM (
    \\  SELECT coalesce(parent, 0) AS parent, stage, count(*) AS tickets
    \\  FROM ticket GROUP BY 1, 2) AS real
    \\LEFT JOIN stage_count USING (parent, stage)
    \\WHERE stage_count.count IS NOT real.tickets
    ,
    // A count row whose column holds another number of tickets.
    \\SELECT count(*) FROM stage_count
    \\WHERE count != (SELECT count(*) FROM ticket
    \\  WHERE coalesce(ticket.parent, 0) = stage_count.parent
    \\    AND ticket.stage = stage_count.stage)
    ,
    // A count row under a parent that is not on the board.
    \\SELECT count(*) FROM stage_count
    \\WHERE parent != 0 AND parent NOT IN (SELECT number FROM ticket)
    ,
    // The board's total, missing or wrong.
    \\SELECT (SELECT tickets FROM totals) IS NOT (SELECT count(*) FROM ticket)
    ,
    // A ticket whose own comment count is wrong.
    \\SELECT count(*) FROM ticket
    \\WHERE comment_count != (SELECT count(*) FROM comment WHERE comment.ticket = ticket.number)
    ,
    // The board's total of comments, missing or wrong.
    \\SELECT (SELECT comments FROM totals) IS NOT (SELECT count(*) FROM comment)
    ,
    // Roll-up rows that are not exactly a comment's ticket and every ticket
    // above it: each row missing from the real chain, and each row on it that
    // is not on the chain (a wrong ticket, or one no longer on the board).
    // The chain is the comment's own ticket and at most
    // `ancestor_count_max` above it, so the walk stops there: a damaged
    // parent chain cannot loop.
    std.fmt.comptimePrint(
        \\WITH RECURSIVE chain(comment, ancestor, hops) AS (
        \\  SELECT number, ticket, 0 FROM comment
        \\  UNION ALL
        \\  SELECT chain.comment, ticket.parent, chain.hops + 1 FROM chain
        \\  JOIN ticket ON ticket.number = chain.ancestor
        \\  WHERE ticket.parent IS NOT NULL AND chain.hops < {d})
        \\SELECT (SELECT count(*) FROM (SELECT comment, ancestor FROM chain
        \\    EXCEPT SELECT comment, ancestor FROM comment_rollup))
        \\  + (SELECT count(*) FROM (SELECT comment, ancestor FROM comment_rollup
        \\    EXCEPT SELECT comment, ancestor FROM chain))
    , .{lookup.ancestor_count_max}),
    // A ticket whose comment total is not its count of roll-up rows: the
    // comments on it and on every ticket below it.
    \\SELECT count(*) FROM ticket
    \\WHERE comment_total != (SELECT count(*) FROM comment_rollup
    \\  WHERE comment_rollup.ancestor = ticket.number)
    ,
    // A ticket's stage total that is not its count of the tickets below it in
    // that stage, at any depth: each wrong or missing total, and each total
    // with no ticket below in its stage. A row at 0 is the same as no row. A
    // ticket has at most `ancestor_count_max` tickets above it, so the walk
    // stops there, as migration 5's does: a damaged parent chain cannot loop.
    std.fmt.comptimePrint(
        \\WITH RECURSIVE trail(ancestor, stage, hops) AS (
        \\  SELECT parent, stage, 1 FROM ticket WHERE parent IS NOT NULL
        \\  UNION ALL
        \\  SELECT ticket.parent, trail.stage, trail.hops + 1 FROM trail
        \\  JOIN ticket ON ticket.number = trail.ancestor
        \\  WHERE ticket.parent IS NOT NULL AND trail.hops < {d}),
        \\real AS (SELECT ancestor AS ticket, stage, count(*) AS count FROM trail GROUP BY 1, 2),
        \\kept AS (SELECT ticket, stage, count FROM stage_total WHERE count != 0)
        \\SELECT (SELECT count(*) FROM real LEFT JOIN kept USING (ticket, stage)
        \\    WHERE kept.count IS NOT real.count)
        \\  + (SELECT count(*) FROM kept LEFT JOIN real USING (ticket, stage)
        \\    WHERE real.count IS NULL)
    , .{lookup.ancestor_count_max}),
    // Decision roll-up rows that are not exactly a decision's ticket, every
    // ticket above it and the board (ticket 0), each in the decision's state:
    // each row missing from the real chain, and each row not on it. The walk
    // stops at the deepest level, as the comment chain's does.
    std.fmt.comptimePrint(
        \\WITH RECURSIVE chain(decision, ancestor, open, hops) AS (
        \\  SELECT number, ticket, decided_at IS NULL, 0 FROM decision
        \\  UNION ALL
        \\  SELECT chain.decision, ticket.parent, chain.open, chain.hops + 1 FROM chain
        \\  JOIN ticket ON ticket.number = chain.ancestor
        \\  WHERE ticket.parent IS NOT NULL AND chain.hops < {d}),
        \\real AS (SELECT decision, ancestor, open FROM chain
        \\  UNION ALL SELECT number, 0, decided_at IS NULL FROM decision)
        \\SELECT (SELECT count(*) FROM (SELECT decision, ancestor, open FROM real
        \\    EXCEPT SELECT decision, ancestor, open FROM decision_rollup))
        \\  + (SELECT count(*) FROM (SELECT decision, ancestor, open FROM decision_rollup
        \\    EXCEPT SELECT decision, ancestor, open FROM real))
    , .{lookup.ancestor_count_max}),
    // A decision total, of a ticket or the board, that is not its count of
    // roll-up rows in that state: each wrong or missing total, and each total
    // with no rows. A row at 0 is the same as no row.
    \\WITH real AS (SELECT ancestor AS ticket, open, count(*) AS count FROM decision_rollup
    \\  GROUP BY 1, 2),
    \\kept AS (SELECT ticket, open, count FROM decision_total WHERE count != 0)
    \\SELECT (SELECT count(*) FROM real LEFT JOIN kept USING (ticket, open)
    \\    WHERE kept.count IS NOT real.count)
    \\  + (SELECT count(*) FROM kept LEFT JOIN real USING (ticket, open)
    \\    WHERE real.count IS NULL)
    ,
    // A decision total row of a ticket not on the board: a removed ticket
    // takes its rows, even those at 0.
    \\SELECT count(*) FROM decision_total
    \\WHERE ticket != 0 AND ticket NOT IN (SELECT number FROM ticket)
    ,
};

/// How many counts disagree with the tickets, comments and decisions: the
/// column counts, the count rows of removed parents, the board's totals, each
/// ticket's own comment count, each comment's roll-up rows, each ticket's
/// comment total, each ticket's stage totals, each decision's roll-up rows, the
/// decision totals of each ticket and the board, and the decision total rows of
/// removed tickets. `rekey_count` counts no tickets, so no ticket row says what
/// it should be, and it is not checked. It reads on the writer, so it also sees
/// a test's own open changes. It is one of the tests' own SQL reads: no store
/// read gives the real counts.
pub fn mismatch_count(store: *Store) !u32 {
    var mismatches: u32 = 0;
    for (count_checks) |sql| {
        var check = try store.writer.database.prepare(sql);
        defer check.finalize();

        try std.testing.expectEqual(.row, try check.step());
        mismatches += @intCast(check.column_integer(0));
        try std.testing.expectEqual(.done, try check.step());
    }
    return mismatches;
}

/// Checks that every count agrees with the tickets, comments and decisions.
/// Each change test ends with it.
pub fn expect_counts(store: *Store) !void {
    try std.testing.expectEqual(0, try mismatch_count(store));
}

// A sound board has no mismatch; each count changed by SQL is found.
test "the counts check finds every count that disagrees with the tickets or comments" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    try tickets.create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &now, &made);
    try tickets.create(&store, &.{ .parent = 1, .name = "Form", .dates = null }, &now, &made);
    try tickets.create(&store, &.{ .parent = 1, .name = "Field", .dates = null }, &now, &made);
    var comment: Comment = undefined;
    try comments.add(&store, 2, "Looks good", &now, &comment);
    try comments.add(&store, 3, "Noted", &now, &comment);
    try std.testing.expectEqual(0, try mismatch_count(&store));
    // Each case with the number of checks that find it, so each check has a
    // case that it alone finds.
    const Case = struct { sql: [:0]const u8, mismatches: u32 };
    const damaged = [_]Case{
        // A wrong count on a column with tickets: the first two checks.
        .{ .sql = "UPDATE stage_count SET count = 2 WHERE parent = 0", .mismatches = 2 },
        // A missing count for a column with tickets: the first check alone.
        .{ .sql = "DELETE FROM stage_count WHERE parent = 1", .mismatches = 1 },
        // A count on an empty column: the second check alone.
        .{ .sql = "INSERT INTO stage_count VALUES (0, 3, 1, 0)", .mismatches = 1 },
        // A count row under a parent not on the board: the third check alone.
        .{ .sql = "INSERT INTO stage_count VALUES (9, 0, 0, 0)", .mismatches = 1 },
        // A wrong board total of tickets: the fourth check alone.
        .{ .sql = "UPDATE totals SET tickets = 4", .mismatches = 1 },
        // A ticket's own comment count wrong: the fifth check alone.
        .{ .sql = "UPDATE ticket SET comment_count = 5 WHERE number = 2", .mismatches = 1 },
        // A wrong board total of comments: the sixth check alone.
        .{ .sql = "UPDATE totals SET comments = 7", .mismatches = 1 },
        // A comment missing a roll-up row: the seventh check, and the eighth
        // for the ticket whose total counts it.
        .{
            .sql = "DELETE FROM comment_rollup WHERE ancestor = 1 AND comment = 1",
            .mismatches = 2,
        },
        // A roll-up row on a sibling in place of the comment's own ticket: the
        // seventh check, for the row missing and the row on the wrong ticket,
        // and the eighth for the two tickets' totals.
        .{ .sql = "UPDATE comment_rollup SET ancestor = 3 WHERE ancestor = 2", .mismatches = 4 },
        // A roll-up row given to the other comment on the same ticket count:
        // the seventh check alone, for the row missing and the row extra.
        .{ .sql = "UPDATE comment_rollup SET comment = 2 WHERE ancestor = 2", .mismatches = 2 },
        // A ticket's comment total wrong: the eighth check alone.
        .{ .sql = "UPDATE ticket SET comment_total = 5 WHERE number = 1", .mismatches = 1 },
        // A missing stage total (TL-1 has 2 in Backlog), and one at 0 where
        // tickets are below, which is the same: the ninth check alone.
        .{ .sql = "DELETE FROM stage_total WHERE ticket = 1", .mismatches = 1 },
        .{ .sql = "UPDATE stage_total SET count = 0 WHERE ticket = 1", .mismatches = 1 },
        // A ticket's stage total wrong (TL-1 has 2 in Backlog): the ninth
        // check alone.
        .{ .sql = "UPDATE stage_total SET count = 5 WHERE ticket = 1", .mismatches = 1 },
        // A stage total on a ticket with none below it: the ninth alone.
        .{
            .sql = "INSERT INTO stage_total (ticket, stage, count) VALUES (3, 1, 1)",
            .mismatches = 1,
        },
        // A total at 0 is the same as no row: no mismatch.
        .{
            .sql = "INSERT INTO stage_total (ticket, stage, count) VALUES (3, 1, 0)",
            .mismatches = 0,
        },
        // No totals row at all: both totals checks.
        .{ .sql = "DELETE FROM totals", .mismatches = 2 },
    };
    for (damaged) |case| {
        try store.writer.database.exec("SAVEPOINT damage");
        try store.writer.database.exec(case.sql);
        std.testing.expectEqual(case.mismatches, try mismatch_count(&store)) catch |failure| {
            std.debug.print("case: {s}\n", .{case.sql});
            return failure;
        };
        try store.writer.database.exec("ROLLBACK TO damage");
        try store.writer.database.exec("RELEASE damage");
    }
}

// A parent loop, which only a damaged file holds: 1 under 2 and 2 under 1.
// Each walk up the tree stops at the deepest level, so the counts check
// ends, and it finds the damage.
test "the counts check ends on a parent loop" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    try tickets.create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &now, &made);
    try tickets.create(&store, &.{ .parent = 1, .name = "Form", .dates = null }, &now, &made);
    var comment: Comment = undefined;
    try comments.add(&store, 2, "Looks good", &now, &comment);
    try store.writer.database.exec("UPDATE ticket SET parent = 2 WHERE number = 1");
    try std.testing.expect(try mismatch_count(&store) >= 1);
}

/// One `stage_total` row, for a test.
pub const StageTotal = struct { ticket: u32, stage: board.Stage, count: u32 };

/// Checks every `stage_total` row in `database`, by ticket then stage,
/// against `expected`: no store read gives every ticket's totals.
pub fn expect_stage_totals(database: *sqlite.Database, expected: []const StageTotal) !void {
    var rows = try database.prepare(
        "SELECT ticket, stage, count FROM stage_total ORDER BY ticket, stage",
    );
    defer rows.finalize();

    for (expected) |total| {
        try std.testing.expectEqual(.row, try rows.step());
        try std.testing.expectEqual(@as(i64, total.ticket), rows.column_integer(0));
        try std.testing.expectEqual(@as(i64, total.stage.number()), rows.column_integer(1));
        try std.testing.expectEqual(@as(i64, total.count), rows.column_integer(2));
    }
    try std.testing.expectEqual(.done, try rows.step());
}

/// Makes `count` tickets at the top, each its own commit.
pub fn tickets_make(store: *Store, count: u32) !void {
    std.debug.assert(count >= 1);
    for (0..count) |_| {
        var made: Ticket = undefined;
        const new: tickets.New = .{ .parent = null, .name = "Ticket", .dates = null };
        try tickets.create(store, &new, &now, &made);
    }
}

/// Starts a read on the store's first reader and reads a row, which takes
/// its snapshot: no checkpoint folds past it until `rollback`.
pub fn snapshot_hold(store: *Store) !*sqlite.Database {
    std.debug.assert(store.reader_count >= 1);
    const reader = &store.readers[0].database;
    try reader.begin_read();
    // A read transaction holds no change, so its rollback cannot fail.
    errdefer reader.rollback() catch unreachable;

    var count_rows = try reader.prepare("SELECT count(*) FROM ticket");
    defer count_rows.finalize();

    try std.testing.expectEqual(.row, try count_rows.step());
    std.debug.assert(reader.in_transaction());
    return reader;
}
