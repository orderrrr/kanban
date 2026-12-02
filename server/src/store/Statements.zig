//! Every SQL statement the store runs, by name. Each connection prepares the
//! whole list once when the store opens and finalizes it when the store
//! closes, so no change or read parses SQL.

const std = @import("std");
const sqlite = @import("sqlite");
const migrations = @import("migrations.zig");
const testing = @import("testing.zig");
const Comment = @import("Comment.zig");
const Decision = @import("Decision.zig");
const PageComment = @import("PageComment.zig");
const Ticket = @import("Ticket.zig");
const TicketCard = @import("TicketCard.zig");

list: std.enums.EnumArray(Name, sqlite.Statement),

/// One statement for each thing the store asks of the file.
///
/// A parent is bound as 0 at the top level, as `stage_count` stores it and as
/// the `ticket_place` index writes it (`coalesce(parent, 0)`), so SQLite can
/// use that index. The one exception is `ticket_insert`, which writes the
/// column itself: null at the top level. A ticket left out is bound as 0 for
/// none, as no ticket has number 0. In the decision roll-up and totals, the
/// whole board is ticket 0, `ticket_board`.
pub const Name = enum(u8) {
    /// Reads ticket ?1, as `Ticket` reads it.
    ticket_get,
    /// Reads the search index's rowids that FTS5 query ?1 finds, highest first.
    search_match,
    /// Reads comment ?1, as `Comment` reads it.
    comment_get,
    /// Reads the depth of ticket ?1: whether it exists, and how deep its
    /// sub-tickets go.
    ticket_depth,
    /// Reads the parent (null at the top), stage and key of ticket ?1: where it
    /// sits.
    ticket_place,
    /// Reads the parent and name of ticket ?1: one step of a trail.
    ticket_trail_step,
    /// Gives a row when ticket ?1 has any sub-ticket.
    ticket_has_sub_ticket,
    /// Adds a ticket under parent ?1 (null at the top) at depth ?2, in stage
    /// ?3 at key ?4, named ?5, from ?6 to ?7 (or two nulls), made at time ?8.
    /// Gives it back as `Ticket` reads it.
    ticket_insert,
    /// Renames ticket ?1 to ?2 at time ?3, and gives it back.
    ticket_rename,
    /// Schedules ticket ?1 from ?2 to ?3 (or two nulls) at time ?4, and gives
    /// it back.
    ticket_set_schedule,
    /// Sets the description of ticket ?1 to ?2 at time ?3, and gives it back.
    ticket_set_description,
    /// Sets the colour of ticket ?1 to ?2 (or null) at time ?3, and gives it back.
    ticket_set_colour,
    /// Moves ticket ?1 to stage ?2 at key ?3 at time ?4, and gives it back.
    ticket_move,
    /// Sets the key of ticket ?1 to ?2 alone, for a re-key.
    ticket_set_rank,
    /// Deletes ticket ?1, and gives back its number.
    ticket_delete,
    /// Reads the largest number ever given; no row before the first ticket.
    number_last,
    /// Reads the first key in stage ?2 under parent ?1, leaving out ticket ?3.
    rank_first,
    /// Reads the last key in stage ?2 under parent ?1, leaving out ticket ?3.
    rank_last,
    /// Reads the keys at index ?4 and the one after, in stage ?2 under parent
    /// ?1, leaving out ticket ?3.
    rank_pair,
    /// Moves every key in stage ?2 under parent ?1 past the alphabet, in the
    /// same order: the first pass of a re-key.
    place_park,
    /// Reads the number of the first parked ticket in stage ?2 under parent
    /// ?1; no row when none is left.
    place_parked_first,
    /// Reads the first ?3 cards in stage ?2 under parent ?1.
    column_first,
    /// Reads the next ?4 cards after key ?3 in stage ?2 under parent ?1.
    column_after,
    /// Reads the sub-tickets of parent ?1 counted by stage.
    stage_counts,
    /// Reads the count of stage ?2 under parent ?1; no row when it has none.
    stage_count,
    /// Adds ?3 (1 or -1) to the count of stage ?2 under parent ?1.
    stage_count_add,
    /// Adds 1 to the re-keys of stage ?2 under parent ?1.
    rekey_count_add,
    /// Reads the re-keys of stage ?2 under parent ?1; no row when the column
    /// was never counted.
    rekey_count,
    /// Deletes the counts under parent ?1, when that ticket is removed.
    stage_counts_delete,
    /// Adds a comment on ticket ?1 with text ?2, received at time ?3. Gives it
    /// back as `Comment` reads it.
    comment_insert,
    /// Adds the roll-up row of comment ?2 under ticket ?1.
    comment_rollup_insert,
    /// Deletes comment ?1, and gives back the ticket it was on; no row when it
    /// is not on the board. Its roll-up rows go by the cascade.
    comment_delete,
    /// Reads the largest comment number ever given; no row before the first.
    comment_number_last,
    /// Reads the count of comments on ticket ?1 itself.
    ticket_comment_count,
    /// Adds ?2 (1 or -1) to the comments on ticket ?1 itself.
    ticket_comment_count_add,
    /// Adds ?2 to the comment total of ticket ?1 (the comments on it and on
    /// every ticket below it), and gives back the ticket: 1 for a comment
    /// added, minus a removed ticket's comments for each ticket above it. No
    /// row when the total would go below 0 (a damaged file).
    ticket_comment_total_add,
    /// Takes 1 off the comment total of each ticket comment ?1 is rolled up
    /// under (its ticket and every ticket above it), and gives back each
    /// ticket it changed. Runs before the comment's roll-up rows go. Always
    /// by 1: a comment counts once in each total on its trail. A total
    /// already at 0 is left out, so the caller finds fewer tickets than the
    /// trail (a damaged file). One set update, not one per ticket.
    ticket_comment_totals_take,
    /// Reads the comment total of ticket ?1.
    ticket_comment_total,
    /// Adds 1 to ticket ?1's total of tickets below it in stage ?2, making
    /// the row at 1 when there is none (a row at 0 is the same as none).
    stage_total_add,
    /// Takes 1 from ticket ?1's total of tickets below it in stage ?2, and
    /// gives back the ticket; no row when that total is not there or is 0 (a
    /// damaged file).
    stage_total_take,
    /// Reads the sum of ticket ?1's stage totals: 0 when it has no ticket
    /// below it.
    stage_total_sum,
    /// Reads ticket ?1's stage totals: its tickets below it at any depth, by
    /// stage; a stage with no row has none.
    stage_totals,
    /// Reads the first ?2 comments rolled up under ticket ?1, newest first.
    comment_page_first,
    /// Reads the next ?3 comments rolled up under ticket ?1, older than
    /// comment ?2, newest first.
    comment_page_after,
    /// Reads the count of comments on the board.
    totals_comments,
    /// Adds ?1 to the count of comments on the board: 1 or -1 for one
    /// comment, or minus a removed ticket's `comment_count`.
    totals_comments_add,
    /// Reads the count of tickets on the board.
    totals_tickets,
    /// Adds ?1 (1 or -1) to the tickets on the board.
    totals_tickets_add,
    /// Adds a decision on ticket ?1 asking ?2, with ?3 options of which the
    /// one at index ?4 is recommended, asked by ?5 at time ?6. Open when ?7
    /// is null; else decided at ?7 with option ?8 or "Other" text ?9 (one of
    /// them null), by agent ?10 (null for the operator), with note ?11. Gives
    /// back its number.
    decision_insert,
    /// Adds option ?2 (its index) of decision ?1, labelled ?3, costing ?4.
    decision_option_insert,
    /// Reads decision ?1 with its ticket's name, or none on the board, as
    /// `Decision` reads it.
    decision_get,
    /// Reads the options of decision ?1 in order, as `Decision` reads them.
    decision_options,
    /// Decides open decision ?1 at time ?2 with option ?3 or "Other" text ?4
    /// (one of them null), by agent ?5 (null for the operator), with note
    /// ?6, and gives back its number. No row when it is already decided.
    decision_decide,
    /// Opens decided decision ?1 again, clearing its answer, who and note,
    /// and gives back its number. No row when it is open.
    decision_reopen,
    /// Reads the largest decision number ever given; no row before the first.
    decision_number_last,
    /// Adds the roll-up row of decision ?3 under ticket ?1 (or
    /// `ticket_board`), open when ?2 is 1.
    decision_rollup_insert,
    /// Sets the state of each roll-up row of decision ?1 that is not yet in
    /// state ?2 (1 for open), and gives back each ticket (or `ticket_board`)
    /// it changed.
    decision_rollup_set_open,
    /// Adds 1 to the decisions in state ?2 (1 for open) of ticket ?1 (or
    /// `ticket_board`), making the row when there is none.
    decision_total_add,
    /// Takes ?3 off the decisions in state ?2 of ticket ?1 (or
    /// `ticket_board`), and gives back the ticket. No row when there are
    /// fewer than ?3 (a damaged file).
    decision_total_take,
    /// Reads the decision counts by state of ticket ?1 (or `ticket_board`).
    decision_totals,
    /// Deletes the decision counts of ticket ?1, when that ticket is removed.
    decision_totals_delete,
    /// Counts the decisions on ticket ?1 itself that are open when ?2 is 1,
    /// or decided when it is 0.
    decision_ticket_count,
    /// Reads the first ?2 open decisions rolled up under ticket ?1 (or
    /// `ticket_board`), oldest first, each with its ticket's name.
    decision_page_open_first,
    /// Reads the next ?3 open decisions under ticket ?1, after decision ?2.
    decision_page_open_after,
    /// Reads the first ?2 decided decisions rolled up under ticket ?1 (or
    /// `ticket_board`), newest first, each with its ticket's name.
    decision_page_decided_first,
    /// Reads the next ?3 decided decisions under ticket ?1, before decision
    /// ?2.
    decision_page_decided_after,
};

/// The SQL of each statement.
pub const sql = std.enums.EnumArray(Name, [:0]const u8).init(.{
    .ticket_get = "SELECT " ++ Ticket.columns ++ " FROM ticket WHERE number = ?1",
    .search_match = "SELECT rowid FROM ticket_search WHERE ticket_search MATCH ?1 " ++
        "ORDER BY rowid DESC",
    .comment_get = "SELECT " ++ Comment.columns ++ " FROM comment WHERE number = ?1",
    .ticket_depth = "SELECT depth FROM ticket WHERE number = ?1",
    .ticket_place = "SELECT parent, stage, rank FROM ticket WHERE number = ?1",
    .ticket_trail_step = "SELECT parent, name FROM ticket WHERE number = ?1",
    .ticket_has_sub_ticket = "SELECT 1 FROM ticket WHERE parent = ?1 LIMIT 1",
    .ticket_insert = "INSERT INTO ticket (parent, depth, stage, rank, name, start_date, " ++
        "due_date, created_at, updated_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8) " ++
        "RETURNING " ++ Ticket.columns,
    .ticket_rename = "UPDATE ticket SET name = ?2, updated_at = ?3 WHERE number = ?1 " ++
        "RETURNING " ++ Ticket.columns,
    .ticket_set_schedule = "UPDATE ticket SET start_date = ?2, due_date = ?3, " ++
        "updated_at = ?4 WHERE number = ?1 RETURNING " ++ Ticket.columns,
    .ticket_set_description = "UPDATE ticket SET description = ?2, updated_at = ?3 " ++
        "WHERE number = ?1 RETURNING " ++ Ticket.columns,
    .ticket_set_colour = "UPDATE ticket SET colour = ?2, updated_at = ?3 WHERE number = ?1 " ++
        "RETURNING " ++ Ticket.columns,
    .ticket_move = "UPDATE ticket SET stage = ?2, rank = ?3, updated_at = ?4 " ++
        "WHERE number = ?1 RETURNING " ++ Ticket.columns,
    .ticket_set_rank = "UPDATE ticket SET rank = ?2 WHERE number = ?1",
    .ticket_delete = "DELETE FROM ticket WHERE number = ?1 RETURNING number",
    .number_last = "SELECT seq FROM sqlite_sequence WHERE name = 'ticket'",
    .rank_first = "SELECT rank FROM ticket WHERE " ++ place ++ " AND number != ?3 " ++
        "ORDER BY rank LIMIT 1",
    .rank_last = "SELECT rank FROM ticket WHERE " ++ place ++ " AND number != ?3 " ++
        "ORDER BY rank DESC LIMIT 1",
    .rank_pair = "SELECT rank FROM ticket WHERE " ++ place ++ " AND number != ?3 " ++
        "ORDER BY rank LIMIT 2 OFFSET ?4",
    // "~" sorts after every character of the alphabet, so parked keys keep
    // their order, never meet a real key, and are never a key `is_key` keeps.
    .place_park = "UPDATE ticket SET rank = '~' || rank WHERE " ++ place,
    .place_parked_first = "SELECT number FROM ticket WHERE " ++ place ++ " AND rank >= '~' " ++
        "ORDER BY rank LIMIT 1",
    .column_first = "SELECT " ++ TicketCard.columns ++ " FROM ticket WHERE " ++ place ++
        " ORDER BY rank LIMIT ?3",
    .column_after = "SELECT " ++ TicketCard.columns ++ " FROM ticket WHERE " ++ place ++
        " AND rank > ?3 ORDER BY rank LIMIT ?4",
    .stage_counts = "SELECT stage, count FROM stage_count WHERE parent = ?1",
    .stage_count = "SELECT count FROM stage_count WHERE parent = ?1 AND stage = ?2",
    .stage_count_add = "INSERT INTO stage_count (parent, stage, count) VALUES (?1, ?2, ?3) " ++
        "ON CONFLICT (parent, stage) DO UPDATE SET count = count + excluded.count",
    .rekey_count_add = "UPDATE stage_count SET rekey_count = rekey_count + 1 " ++
        "WHERE parent = ?1 AND stage = ?2",
    .rekey_count = "SELECT rekey_count FROM stage_count WHERE parent = ?1 AND stage = ?2",
    .stage_counts_delete = "DELETE FROM stage_count WHERE parent = ?1",
    .comment_insert = "INSERT INTO comment (ticket, text, at) VALUES (?1, ?2, ?3) " ++
        "RETURNING " ++ Comment.columns,
    .comment_rollup_insert = "INSERT INTO comment_rollup (ancestor, comment) VALUES (?1, ?2)",
    .comment_delete = "DELETE FROM comment WHERE number = ?1 RETURNING ticket",
    .comment_number_last = "SELECT seq FROM sqlite_sequence WHERE name = 'comment'",
    .ticket_comment_count = "SELECT comment_count FROM ticket WHERE number = ?1",
    .ticket_comment_count_add = "UPDATE ticket SET comment_count = comment_count + ?2 " ++
        "WHERE number = ?1",
    .ticket_comment_total_add = "UPDATE ticket SET comment_total = comment_total + ?2 " ++
        "WHERE number = ?1 AND comment_total + ?2 >= 0 RETURNING number",
    .ticket_comment_totals_take = "UPDATE ticket SET comment_total = comment_total - 1 " ++
        "WHERE number IN (SELECT ancestor FROM comment_rollup WHERE comment = ?1) " ++
        "AND comment_total >= 1 RETURNING number",
    .ticket_comment_total = "SELECT comment_total FROM ticket WHERE number = ?1",
    .stage_total_add = "INSERT INTO stage_total (ticket, stage, count) VALUES (?1, ?2, 1) " ++
        "ON CONFLICT (ticket, stage) DO UPDATE SET count = count + 1",
    .stage_total_take = "UPDATE stage_total SET count = count - 1 " ++
        "WHERE ticket = ?1 AND stage = ?2 AND count >= 1 RETURNING ticket",
    .stage_total_sum = "SELECT coalesce(sum(count), 0) FROM stage_total WHERE ticket = ?1",
    .stage_totals = "SELECT stage, count FROM stage_total WHERE ticket = ?1",
    .comment_page_first = "SELECT " ++ PageComment.columns ++ " FROM comment_rollup " ++
        "JOIN comment ON comment.number = comment_rollup.comment " ++
        "JOIN ticket ON ticket.number = comment.ticket " ++
        "WHERE comment_rollup.ancestor = ?1 ORDER BY comment_rollup.comment DESC LIMIT ?2",
    .comment_page_after = "SELECT " ++ PageComment.columns ++ " FROM comment_rollup " ++
        "JOIN comment ON comment.number = comment_rollup.comment " ++
        "JOIN ticket ON ticket.number = comment.ticket " ++
        "WHERE comment_rollup.ancestor = ?1 AND comment_rollup.comment < ?2 " ++
        "ORDER BY comment_rollup.comment DESC LIMIT ?3",
    .totals_comments = "SELECT comments FROM totals",
    .totals_comments_add = "UPDATE totals SET comments = comments + ?1",
    .totals_tickets = "SELECT tickets FROM totals",
    .totals_tickets_add = "UPDATE totals SET tickets = tickets + ?1",
    .decision_insert = "INSERT INTO decision (ticket, question, option_count, recommended, " ++
        "asked_by, asked_at, decided_at, chosen, other, decided_by_agent, note) " ++
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11) RETURNING number",
    .decision_option_insert = "INSERT INTO decision_option (decision, option_index, label, " ++
        "cost) VALUES (?1, ?2, ?3, ?4)",
    .decision_get = Decision.select ++ "WHERE decision.number = ?1",
    .decision_options = "SELECT " ++ Decision.option_columns ++ " FROM decision_option " ++
        "WHERE decision = ?1 ORDER BY option_index",
    .decision_decide = "UPDATE decision SET decided_at = ?2, chosen = ?3, other = ?4, " ++
        "decided_by_agent = ?5, note = ?6 WHERE number = ?1 AND decided_at IS NULL " ++
        "RETURNING number",
    .decision_reopen = "UPDATE decision SET decided_at = NULL, chosen = NULL, other = NULL, " ++
        "decided_by_agent = NULL, note = '' WHERE number = ?1 AND decided_at IS NOT NULL " ++
        "RETURNING number",
    .decision_number_last = "SELECT seq FROM sqlite_sequence WHERE name = 'decision'",
    .decision_rollup_insert = "INSERT INTO decision_rollup (ancestor, open, decision) " ++
        "VALUES (?1, ?2, ?3)",
    .decision_rollup_set_open = "UPDATE decision_rollup SET open = ?2 WHERE decision = ?1 " ++
        "AND open != ?2 RETURNING ancestor",
    .decision_total_add = "INSERT INTO decision_total (ticket, open, count) " ++
        "VALUES (?1, ?2, 1) ON CONFLICT (ticket, open) DO UPDATE SET count = count + 1",
    .decision_total_take = "UPDATE decision_total SET count = count - ?3 " ++
        "WHERE ticket = ?1 AND open = ?2 AND count >= ?3 RETURNING ticket",
    .decision_totals = "SELECT open, count FROM decision_total WHERE ticket = ?1",
    .decision_totals_delete = "DELETE FROM decision_total WHERE ticket = ?1",
    .decision_ticket_count = "SELECT count(*) FROM decision WHERE ticket = ?1 " ++
        "AND (decided_at IS NULL) = ?2",
    .decision_page_open_first = decision_page ++ "AND decision_rollup.open = 1 " ++
        "ORDER BY decision_rollup.decision LIMIT ?2",
    .decision_page_open_after = decision_page ++ "AND decision_rollup.open = 1 " ++
        "AND decision_rollup.decision > ?2 ORDER BY decision_rollup.decision LIMIT ?3",
    .decision_page_decided_first = decision_page ++ "AND decision_rollup.open = 0 " ++
        "ORDER BY decision_rollup.decision DESC LIMIT ?2",
    .decision_page_decided_after = decision_page ++ "AND decision_rollup.open = 0 " ++
        "AND decision_rollup.decision < ?2 ORDER BY decision_rollup.decision DESC LIMIT ?3",
});

/// The start of a page of decisions rolled up under ticket ?1 (or
/// `ticket_board`), each with its ticket's name, or none on the board, as
/// `Decision` reads them.
const decision_page = "SELECT " ++ Decision.columns ++ " FROM decision_rollup " ++
    "JOIN decision ON decision.number = decision_rollup.decision " ++ Decision.ticket_join ++
    "WHERE decision_rollup.ancestor = ?1 ";

/// A place: the tickets with one parent (?1, 0 at the top) in one stage (?2).
const place = "coalesce(parent, 0) = ?1 AND stage = ?2";

const Statements = @This();

/// The parent bound for the top level in every statement but `ticket_insert`.
pub const parent_top: i64 = 0;
/// The ticket bound as left out when no ticket is.
pub const ticket_none: i64 = 0;
/// The ticket bound for the whole board in the decision roll-up and totals.
pub const ticket_board: i64 = 0;

/// Prepares every statement on `database`. On a failure, the ones already
/// prepared are finalized, and SQLite's words stay on the connection for the
/// caller.
pub fn prepare(statements: *Statements, database: *sqlite.Database) sqlite.Error!void {
    const names = std.enums.values(Name);
    var prepared_count: u8 = 0;
    errdefer for (names[0..prepared_count]) |name| statements.list.getPtr(name).finalize();
    for (names) |name| {
        statements.list.set(name, try database.prepare_kept(sql.get(name)));
        prepared_count += 1;
    }
    std.debug.assert(prepared_count == names.len);
}

/// Finalizes every statement, which `prepare` prepared.
pub fn finalize(statements: *Statements) void {
    for (&statements.list.values) |*statement| statement.finalize();
    statements.* = undefined;
}

/// The statement `name`, ready to bind.
pub fn get(statements: *Statements, name: Name) *sqlite.Statement {
    return statements.list.getPtr(name);
}

test "every statement prepares on the newest schema" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();
    try migrations.test_schema_make(&database);

    var statements: Statements = undefined;
    try statements.prepare(&database);
    defer statements.finalize();
}

// A schema without `totals` fails part way: the statements before it are
// finalized (a Debug build asserts on a missed or doubled finalize, and the
// connection would not close), and SQLite's words name the table.
test "a statement that fails to prepare finalizes the ones before it" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();
    try migrations.test_schema_make(&database);
    try database.exec("DROP TABLE totals");

    var statements: Statements = undefined;
    try std.testing.expectError(error.Other, statements.prepare(&database));
    try std.testing.expect(std.mem.indexOf(u8, database.message().?, "totals") != null);
}

// Asks SQLite how it would run each statement on the newest schema, with the
// writer's foreign keys on, and fails on any step that reads a whole table
// that grows with the board. A `SEARCH` uses an index; a `SCAN` reads every
// row, which a board of a million tickets cannot afford on each request.
// Known scans, written plainly, with an alias and through an automatic index,
// show the check finds each kind.
test "no statement reads a whole table that grows" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();
    try migrations.test_schema_make(&database);
    try database.exec("PRAGMA foreign_keys = ON");

    for (std.enums.values(Name)) |name| {
        const scan_count = try testing.plan_scan_count(&database, sql.get(name));
        if (scan_count != 0) {
            std.debug.print("{t} reads a whole table\n", .{name});
            return error.TestUnexpectedResult;
        }
    }
    const known_scans = [_][]const u8{
        "SELECT number FROM ticket WHERE name = ?1",
        "SELECT t.number FROM ticket AS t WHERE t.parent + 0 = ?1",
        "SELECT count(*) FROM stage_count WHERE count = ?1",
        "SELECT a.number FROM ticket AS a, comment AS b WHERE a.name = b.text",
        // The search index read without a MATCH reads every row.
        "SELECT rowid FROM ticket_search ORDER BY rowid DESC",
    };
    for (known_scans) |known| {
        try std.testing.expect(try testing.plan_scan_count(&database, known) >= 1);
    }
}

// A plan shows a foreign key's own action but not the cascade that action
// fires in turn. A ticket's delete cascades to its comments, and each comment
// to its roll-up rows. The test above plans every statement, the two deletes
// included; this one checks the second step through the delete it stands
// for, `DELETE FROM comment WHERE ticket = ?1`, with the writer's foreign
// keys on: no whole-table read, and the roll-up rows found by their index.
test "the cascade from a removed ticket's comments reads no whole table" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();
    try migrations.test_schema_make(&database);
    try database.exec("PRAGMA foreign_keys = ON");

    const nested = "DELETE FROM comment WHERE ticket = ?1";
    try std.testing.expectEqual(0, try testing.plan_scan_count(&database, nested));
    const rollup_index_name = "comment_rollup_comment";
    try std.testing.expect(try testing.plan_names(&database, nested, rollup_index_name));
}

// A search reads the index through FTS5's MATCH, never every row, and FTS5
// gives the rows in rowid order, highest first, itself: index number 192 is
// FTS5's rowid order (64) and descending (128), so no sort runs. Each row's
// ticket and comment are then read by their key.
test "a search reads the index by MATCH, newest first without a sort, each row by its key" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();
    try migrations.test_schema_make(&database);

    const match = sql.get(.search_match);
    try std.testing.expectEqual(0, try testing.plan_scan_count(&database, match));
    try std.testing.expect(try testing.plan_names(&database, match, "VIRTUAL TABLE INDEX 192:M"));
    try std.testing.expect(!try testing.plan_names(&database, match, "TEMP B-TREE"));
    for ([_]Name{ .ticket_get, .comment_get }) |name| {
        const by_key = "USING INTEGER PRIMARY KEY";
        if (!try testing.plan_names(&database, sql.get(name), by_key)) {
            std.debug.print("{t} is not read by its key\n", .{name});
            return error.TestUnexpectedResult;
        }
    }
}

// The same for decisions: a ticket's delete cascades to its decisions, and
// each decision to its options and roll-up rows. The second step, through
// the delete it stands for, reads no whole table and finds the roll-up rows
// by their index.
test "the cascade from a removed ticket's decisions reads no whole table" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();
    try migrations.test_schema_make(&database);
    try database.exec("PRAGMA foreign_keys = ON");

    const nested = "DELETE FROM decision WHERE ticket = ?1";
    try std.testing.expectEqual(0, try testing.plan_scan_count(&database, nested));
    const rollup_index_name = "decision_rollup_decision";
    try std.testing.expect(try testing.plan_names(&database, nested, rollup_index_name));
}

// The decision statements that change or count many rows find them through
// the index meant for them, and no page sorts its rows: each reads the
// roll-up's own key in order. A sort would read every row of the range
// before the first one is given.
test "the decision statements find their rows by index and sort none" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();
    try migrations.test_schema_make(&database);
    try database.exec("PRAGMA foreign_keys = ON");

    const Expected = struct { name: Name, index: []const u8 };
    const expected = [_]Expected{
        .{ .name = .decision_rollup_set_open, .index = "decision_rollup_decision" },
        .{ .name = .decision_ticket_count, .index = "decision_ticket" },
    };
    for (expected) |case| {
        const found = try testing.plan_names(&database, sql.get(case.name), case.index);
        if (!found) {
            std.debug.print("{t} does not use {s}\n", .{ case.name, case.index });
            return error.TestUnexpectedResult;
        }
    }
    const pages = [_]Name{
        .decision_page_open_first,
        .decision_page_open_after,
        .decision_page_decided_first,
        .decision_page_decided_after,
    };
    for (pages) |name| {
        if (try testing.plan_names(&database, sql.get(name), "TEMP B-TREE")) {
            std.debug.print("{t} sorts its rows\n", .{name});
            return error.TestUnexpectedResult;
        }
        // The joins read their rows by key too, so the roll-up's own line
        // is matched.
        const own_key = "SEARCH decision_rollup USING PRIMARY KEY";
        if (!try testing.plan_names(&database, sql.get(name), own_key)) {
            std.debug.print("{t} does not read the roll-up by its key\n", .{name});
            return error.TestUnexpectedResult;
        }
    }
    // A known sort, so the check finds one.
    const sorted = "SELECT decision FROM decision_rollup ORDER BY open, decision";
    try std.testing.expect(try testing.plan_names(&database, sorted, "TEMP B-TREE"));
}
