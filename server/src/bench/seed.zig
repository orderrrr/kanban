//! Writes the bench's boards into new files by SQL, in batched transactions:
//! a `Shape`'s board, and the one-level board. Each gets the rows and every
//! kept count the store's own changes would have written.

const std = @import("std");
const board = @import("board");
const sqlite = @import("sqlite");
const store = @import("store");
const Shape = @import("Shape.zig");

/// The tickets below one ticket, at any depth, by stage: its stage totals.
/// The seed counts them for every ticket before it writes any.
pub const Tally = std.enums.EnumArray(board.Stage, u32);

/// The sub-tickets of the one-level board at full size: with their parent,
/// the board's whole limit.
pub const one_level_sub_ticket_count_full: u32 = board.limits.ticket_count_max - 1;

/// The rows each transaction writes, so no transaction holds the whole board.
const batch_row_count: u32 = 100_000;

/// The time every seeded ticket and comment was made at.
const seed_time: store.time.Time = "2026-11-25T00:00:00.000Z".*;

/// The seed connection's page cache: 1 GiB, for the pages the roll-up rows
/// are written into.
const cache_kib: u32 = 1024 * 1024;

/// The seed connection's settings. A seed that fails leaves a file the
/// caller deletes, so it skips the syncs. Foreign keys stay off (SQLite's
/// default): each check would add lookups to every one of the roll-up rows,
/// and the seed's test proves the references with the counts check.
const seed_settings = std.fmt.comptimePrint(
    \\PRAGMA synchronous = OFF;
    \\PRAGMA cache_size = -{d};
, .{cache_kib});

/// A comment's text: a filler and its number, as long as a real one.
pub const comment_filler = "A comment the bench seeds, about the work, number ";
/// The bytes of each comment's text: about 60, as the shape decided.
const comment_text_bytes: u32 = comment_filler.len + number_digits_max;
/// The digits of the largest `u32`, so `bufPrint` always fits.
pub const number_digits_max: u32 = 10;
/// A comment's text: the filler, then its number padded to
/// `number_digits_max` digits.
const comment_format = std.fmt.comptimePrint("{{s}}{{d:0>{d}}}", .{number_digits_max});
/// A ticket's name: `name_prefix` and its number.
pub const name_prefix = "Ticket ";
/// The longest name: the prefix and any `u32`.
const name_bytes_max: u32 = name_prefix.len + number_digits_max;

/// The SQL both boards' seeds run, one text for each table, so the two
/// cannot drift apart. A ticket is made and last changed at the same time.
const ticket_insert = "INSERT INTO ticket (number, parent, depth, stage, rank, name, " ++
    "comment_count, comment_total, created_at, updated_at) " ++
    "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?9)";
const stage_count_insert = "INSERT INTO stage_count (parent, stage, count) VALUES (?1, ?2, ?3)";
const stage_total_insert = "INSERT INTO stage_total (ticket, stage, count) VALUES (?1, ?2, ?3)";
const totals_update = "UPDATE totals SET tickets = ?1, comments = ?2";

comptime {
    std.debug.assert(comment_text_bytes == 60);
    std.debug.assert(std.math.maxInt(u32) < std.math.pow(u64, 10, number_digits_max));
    std.debug.assert(name_bytes_max <= board.limits.name_bytes_max);
}

/// Writes `shape`'s board into the new file at `path`: the store makes and
/// migrates it, then the seed writes every row. A file that already holds a
/// ticket is `NotEmpty`. Only a finished seed writes the board's totals, so a
/// caller deletes a file whose seed failed. `tallies` is working space, one
/// for each ticket.
pub fn write(path: [:0]const u8, shape: *const Shape, tallies: []Tally) !void {
    std.debug.assert(tallies.len == shape.ticket_count);
    var database = try seed_open(path);
    // Closing undoes a transaction a failure left open.
    defer database.close();

    tallies_fill(shape, tallies);
    var batch: Batch = .{ .database = &database };
    try batch.begin();
    try tickets_write(&batch, shape, tallies);
    try stage_counts_write(&batch, shape);
    try stage_totals_write(&batch, tallies);
    try comments_write(&batch, shape);
    try rollups_write(&batch, shape);
    try batch.run(
        totals_update,
        &.{ .{ .integer = shape.ticket_count }, .{ .integer = shape.comment_count() } },
    );
    try database.commit();
    try search_optimize(&database);
}

/// Writes the one-level board into the new file at `path`, as `write` does:
/// TL-1 at the top, and `sub_ticket_count` sub-tickets in its Backlog, with
/// no comments. It holds the longest column the board allows (design
/// section 4), for the moves and the re-key that grow with a column.
pub fn write_one_level(path: [:0]const u8, sub_ticket_count: u32) !void {
    std.debug.assert(sub_ticket_count >= 1);
    std.debug.assert(sub_ticket_count <= one_level_sub_ticket_count_full);
    var database = try seed_open(path);
    // Closing undoes a transaction a failure left open.
    defer database.close();

    var batch: Batch = .{ .database = &database };
    try batch.begin();
    var statement = try database.prepare(ticket_insert);
    defer statement.finalize();
    const top_number: u32 = 1;
    const top_depth: u8 = 1;
    const backlog_number = board.Stage.backlog.number();
    // No comments, so both comment counts are 0.
    const comment_count: u32 = 0;
    var rank_buffer: [board.limits.rank_bytes_max]u8 = undefined;
    var name_buffer: [name_bytes_max]u8 = undefined;
    {
        const rank = board.rank.key_even(.{ .index = 0, .ticket_count = 1 }, &rank_buffer);
        try batch.step(&statement, &.{
            .{ .integer = top_number },    .null,
            .{ .integer = top_depth },     .{ .integer = backlog_number },
            .{ .text = rank },             .{ .text = ticket_name(&name_buffer, top_number) },
            .{ .integer = comment_count }, .{ .integer = comment_count },
            .{ .text = &seed_time },
        });
    }
    var index: u32 = 0;
    while (index < sub_ticket_count) : (index += 1) {
        const number = top_number + 1 + index;
        std.debug.assert(number <= board.limits.ticket_count_max);
        const rank = board.rank.key_even(.{
            .index = index,
            .ticket_count = sub_ticket_count,
        }, &rank_buffer);
        try batch.step(&statement, &.{
            .{ .integer = number },        .{ .integer = top_number },
            .{ .integer = top_depth + 1 }, .{ .integer = backlog_number },
            .{ .text = rank },             .{ .text = ticket_name(&name_buffer, number) },
            .{ .integer = comment_count }, .{ .integer = comment_count },
            .{ .text = &seed_time },
        });
    }
    std.debug.assert(index == sub_ticket_count);
    try batch.run(stage_count_insert, &.{
        .{ .integer = store.Statements.parent_top },
        .{ .integer = backlog_number },
        .{ .integer = 1 },
    });
    try batch.run(stage_count_insert, &.{
        .{ .integer = top_number },
        .{ .integer = backlog_number },
        .{ .integer = sub_ticket_count },
    });
    try batch.run(stage_total_insert, &.{
        .{ .integer = top_number },
        .{ .integer = backlog_number },
        .{ .integer = sub_ticket_count },
    });
    try batch.run(totals_update, &.{
        .{ .integer = sub_ticket_count + 1 },
        .{ .integer = comment_count },
    });
    try database.commit();
    try search_optimize(&database);
}

/// Makes and migrates the file at `path` through the store, then opens it
/// for the seed with its settings. A file that holds a ticket is `NotEmpty`.
fn seed_open(path: [:0]const u8) !sqlite.Database {
    try file_create(path);
    var database = try sqlite.Database.open(path, .read_write_create);
    errdefer database.close();
    try database.exec(seed_settings);
    // The search index's triggers call `search_fold` on each ticket and
    // comment the seed writes, so the seed fills the index as the server would.
    try store.search.functions_register(&database);
    try expect_empty(&database);
    std.debug.assert(!database.in_transaction());
    return database;
}

/// Merges the search index into one segment, once, after the seed's rows:
/// FTS5's `optimize`, in its own transaction. FTS5's own merge is off since
/// migration 11, so a fresh seed leaves up to 15 segments on each level. On
/// such an index the server's merge steps first work a large merge on a
/// higher level, while level 0 reaches FTS5's crisis merge inside a change's
/// commit. So every seeded board starts with a one-segment index, as a
/// board the merge steps have kept up with would have. The bench times no
/// part of the seed.
fn search_optimize(database: *sqlite.Database) !void {
    std.debug.assert(!database.in_transaction());
    try database.exec("INSERT INTO ticket_search(ticket_search) VALUES('optimize')");
    std.debug.assert(!database.in_transaction());
}

/// Ticket `number`'s name, written into `buffer`.
fn ticket_name(buffer: *[name_bytes_max]u8, number: u32) []const u8 {
    std.debug.assert(number >= 1);
    // The buffer holds the prefix and any `u32` (comptime above).
    return std.fmt.bufPrint(buffer, name_prefix ++ "{d}", .{number}) catch unreachable;
}

/// Makes and migrates the file at `path` through the store, as the server
/// would, then closes it.
fn file_create(path: [:0]const u8) !void {
    var diagnostics: store.Diagnostics = .{};
    var board_store: store.Store = undefined;
    try board_store.open(path, 1, &diagnostics);
    board_store.close();
}

/// `NotEmpty` unless the board holds no ticket.
fn expect_empty(database: *sqlite.Database) !void {
    var statement = try database.prepare("SELECT count(*) FROM ticket");
    defer statement.finalize();
    const step = try statement.step();
    // A count always gives one row.
    std.debug.assert(step == .row);
    if (statement.column_integer(0) != 0) return error.NotEmpty;
}

/// Fills `tallies` with each ticket's stage totals. A ticket's number is
/// above its parent's, so one pass from the last ticket up adds each one, and
/// its own totals, to its parent's before the parent is read.
fn tallies_fill(shape: *const Shape, tallies: []Tally) void {
    std.debug.assert(tallies.len == shape.ticket_count);
    for (tallies) |*tally| tally.* = .initFill(0);
    var top_total: u64 = 0;
    var number = shape.ticket_count;
    while (number >= 1) : (number -= 1) {
        const place = shape.place(number);
        const own = &tallies[number - 1];
        const parent = place.parent orelse {
            top_total += 1 + tally_sum(own);
            continue;
        };
        std.debug.assert(parent < number);
        const tally = &tallies[parent - 1];
        tally.getPtr(place.stage).* += 1;
        for (std.enums.values(board.Stage)) |stage| {
            tally.getPtr(stage).* += own.get(stage);
        }
    }
    // The top level's tickets and all below them are the whole board.
    std.debug.assert(top_total == shape.ticket_count);
}

/// The tickets a tally counts, in every stage.
fn tally_sum(tally: *const Tally) u64 {
    var sum: u64 = 0;
    for (tally.values) |count| sum += count;
    // A tally counts the tickets below one ticket, never that ticket itself.
    std.debug.assert(sum < board.limits.ticket_count_max);
    return sum;
}

/// Every ticket, in number order, with its key in its column and its comment
/// counts: its own, and those on it and on every ticket below it.
fn tickets_write(batch: *Batch, shape: *const Shape, tallies: []const Tally) !void {
    std.debug.assert(tallies.len == shape.ticket_count);
    var statement = try batch.database.prepare(ticket_insert);
    defer statement.finalize();
    var name_buffer: [name_bytes_max]u8 = undefined;
    var rank_buffer: [board.limits.rank_bytes_max]u8 = undefined;
    var number: u32 = 1;
    while (number <= shape.ticket_count) : (number += 1) {
        const place = shape.place(number);
        const column_ticket_count = shape.column_ticket_count(place.parent, place.stage);
        std.debug.assert(place.column_index < column_ticket_count);
        const rank = board.rank.key_even(.{
            .index = place.column_index,
            .ticket_count = column_ticket_count,
        }, &rank_buffer);
        const name = ticket_name(&name_buffer, number);
        const subtree_count = 1 + tally_sum(&tallies[number - 1]);
        std.debug.assert(subtree_count <= shape.ticket_count);
        try batch.step(&statement, &.{
            .{ .integer = number },
            if (place.parent) |parent| .{ .integer = parent } else .null,
            .{ .integer = place.depth },
            .{ .integer = place.stage.number() },
            .{ .text = rank },
            .{ .text = name },
            .{ .integer = shape.comments_per_ticket },
            .{ .integer = @intCast(shape.comments_per_ticket * subtree_count) },
            .{ .text = &seed_time },
        });
    }
}

/// One count row for each column that holds tickets: the top level's (as
/// parent 0) and each ticket's.
fn stage_counts_write(batch: *Batch, shape: *const Shape) !void {
    std.debug.assert(shape.ticket_count >= 1);
    var statement = try batch.database.prepare(stage_count_insert);
    defer statement.finalize();
    try stage_counts_write_under(batch, &statement, shape, null);
    var number: u32 = 1;
    while (number <= shape.ticket_count) : (number += 1) {
        try stage_counts_write_under(batch, &statement, shape, number);
    }
}

/// The count rows of the columns under `parent` (null for the top).
fn stage_counts_write_under(
    batch: *Batch,
    statement: *sqlite.Statement,
    shape: *const Shape,
    parent: ?u32,
) !void {
    const sibling_count = shape.child_count(parent);
    var written: u32 = 0;
    for (std.enums.values(board.Stage)) |stage| {
        const count = shape.column_ticket_count(parent, stage);
        if (count == 0) continue;
        written += count;
        try batch.step(statement, &.{
            .{ .integer = parent orelse store.Statements.parent_top },
            .{ .integer = stage.number() },
            .{ .integer = count },
        });
    }
    // The columns hold every sub-ticket once.
    std.debug.assert(written == sibling_count);
}

/// One stage total row for each ticket and stage with tickets below it.
fn stage_totals_write(batch: *Batch, tallies: []const Tally) !void {
    std.debug.assert(tallies.len <= board.limits.ticket_count_max);
    var statement = try batch.database.prepare(stage_total_insert);
    defer statement.finalize();
    for (tallies, 1..) |*tally, number| {
        for (std.enums.values(board.Stage)) |stage| {
            const count = tally.get(stage);
            if (count == 0) continue;
            std.debug.assert(count < tallies.len);
            try batch.step(&statement, &.{
                .{ .integer = @intCast(number) },
                .{ .integer = stage.number() },
                .{ .integer = count },
            });
        }
    }
}

/// Every comment, in number order, on the ticket the shape puts it on.
fn comments_write(batch: *Batch, shape: *const Shape) !void {
    var statement = try batch.database.prepare(
        "INSERT INTO comment (number, ticket, text, at) VALUES (?1, ?2, ?3, ?4)",
    );
    defer statement.finalize();
    var text_buffer: [comment_text_bytes]u8 = undefined;
    var number: u32 = 1;
    while (number <= shape.comment_count()) : (number += 1) {
        // The buffer holds the filler and any `u32`, zero-padded (comptime
        // above).
        const text = std.fmt.bufPrint(&text_buffer, comment_format, .{
            comment_filler,
            number,
        }) catch unreachable;
        std.debug.assert(text.len == comment_text_bytes);
        try batch.step(&statement, &.{
            .{ .integer = number },
            .{ .integer = shape.comment_ticket(number) },
            .{ .text = text },
            .{ .text = &seed_time },
        });
    }
}

/// Each comment's roll-up rows: one on its ticket and one on each ticket
/// above it, at most `level_count` in all. At full size that is about 165
/// million rows (10 comments on each of 999,680 tickets, 16.5 levels deep
/// on average), written in comment order, so each comment's rows land in up
/// to 32 places in the table's key order: its time is the seed's largest.
fn rollups_write(batch: *Batch, shape: *const Shape) !void {
    var statement = try batch.database.prepare(
        "INSERT INTO comment_rollup (ancestor, comment) VALUES (?1, ?2)",
    );
    defer statement.finalize();
    var comment: u32 = 1;
    while (comment <= shape.comment_count()) : (comment += 1) {
        var next: ?u32 = shape.comment_ticket(comment);
        var row_count: u32 = 0;
        while (next) |ancestor| : (row_count += 1) {
            std.debug.assert(row_count < shape.level_count);
            try batch.step(&statement, &.{ .{ .integer = ancestor }, .{ .integer = comment } });
            next = shape.place(ancestor).parent;
        }
        std.debug.assert(row_count >= 1);
    }
}

/// The open transaction of a seed, committed and begun again after each
/// `batch_row_count` rows.
const Batch = struct {
    database: *sqlite.Database,
    row_count: u32 = 0,

    fn begin(batch: *Batch) !void {
        std.debug.assert(!batch.database.in_transaction());
        try batch.database.begin_immediate();
        std.debug.assert(batch.database.in_transaction());
        batch.row_count = 0;
    }

    /// Runs `statement` once with `values`: an INSERT or an UPDATE, which
    /// gives no row back.
    fn step(
        batch: *Batch,
        statement: *sqlite.Statement,
        values: []const sqlite.Statement.Value,
    ) !void {
        std.debug.assert(batch.database.in_transaction());
        std.debug.assert(batch.row_count < batch_row_count);
        try statement.bind_all(values);
        defer statement.reset();
        const result = try statement.step();
        std.debug.assert(result == .done);
        batch.row_count += 1;
        if (batch.row_count == batch_row_count) {
            try batch.database.commit();
            try batch.begin();
        }
    }

    /// Prepares `sql` and runs it once with `values`.
    fn run(batch: *Batch, sql: [:0]const u8, values: []const sqlite.Statement.Value) !void {
        std.debug.assert(sql.len >= 1);
        var statement = try batch.database.prepare(sql);
        defer statement.finalize();
        try batch.step(&statement, values);
    }
};

// A small board, seeded then read through the store: 32 levels of 256
// tickets, 50 children for each parent and 2 comments on each ticket. Its top
// columns hold 64 tickets, so a column has a next page. The counts check
// passes; the top level's Backlog holds 64, its first page ends at TL-197
// (every fourth ticket from TL-1) and the next page holds TL-201 to TL-253.
// The deepest ticket's comment page holds its two comments, newest first;
// TL-1's starts with the newest comment of the board, on the deepest ticket.
// The search index is one segment (`search_optimize`).
test "a seeded board passes the counts check and reads back through the store" {
    const shape: Shape = .{
        .ticket_count = 8_192,
        .level_count = 32,
        .children_per_parent = 50,
        .comments_per_ticket = 2,
    };
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    const tallies = try std.testing.allocator.alloc(Tally, shape.ticket_count);
    defer std.testing.allocator.free(tallies);
    try write(path, &shape, tallies);

    var board_store: store.Store = undefined;
    var diagnostics: store.Diagnostics = .{};
    try board_store.open(path, 1, &diagnostics);
    defer board_store.close();
    try store.testing.expect_counts(&board_store);
    try std.testing.expectEqual(1, try store.search.segment_count(&board_store.writer.database));

    const reader = &board_store.readers[0];
    var level: store.levels.Level = undefined;
    try store.levels.get_level(reader, null, &level);
    const backlog = level.columns.getPtr(.backlog);
    try std.testing.expectEqual(64, backlog.count);
    try std.testing.expectEqual(1, backlog.page.cards[0].number);
    try std.testing.expectEqual(197, backlog.page.next.?.number);
    var page: store.levels.ColumnPage = undefined;
    const column: store.levels.Column = .{ .parent = null, .stage = .backlog };
    try store.levels.list_column(
        reader,
        column,
        &backlog.page.next.?,
        board.limits.column_page_card_count,
        &page,
    );
    try std.testing.expectEqual(14, page.card_count);
    try std.testing.expectEqual(201, page.cards[0].number);
    try std.testing.expectEqual(253, page.cards[13].number);
    try std.testing.expectEqual(null, page.next);

    var comment_page: store.levels.CommentPage = undefined;
    const deepest: store.levels.CommentCursor = .{ .ticket = 8_192, .before = null };
    try store.levels.list_comments(reader, &deepest, &comment_page);
    try std.testing.expectEqual(2, comment_page.comment_count);
    try std.testing.expectEqual(16_384, comment_page.comments[0].comment.number);
    try std.testing.expectEqual(16_383, comment_page.comments[1].comment.number);
    const top: store.levels.CommentCursor = .{ .ticket = 1, .before = null };
    try store.levels.list_comments(reader, &top, &comment_page);
    try std.testing.expectEqual(16_384, comment_page.comments[0].comment.number);
    try std.testing.expect(comment_page.next != null);
}

// A second seed into a file that already holds a board is refused.
test "a seed into a file that holds a board is NotEmpty" {
    const shape: Shape = .{
        .ticket_count = 12,
        .level_count = 3,
        .children_per_parent = 2,
        .comments_per_ticket = 1,
    };
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    var tallies: [12]Tally = undefined;
    try write(path, &shape, &tallies);
    try std.testing.expectError(error.NotEmpty, write(path, &shape, &tallies));
}

// TL-1 with 200 sub-tickets in its Backlog and no comments, so there is no
// comment page to read. The counts check passes; TL-1's card counts 200
// below it; under TL-1 the Backlog holds 200, its first page TL-2 to TL-51
// and the next page TL-52 to TL-151, with a cursor after it. The search
// index is one segment (`search_optimize`).
test "a one-level board passes the counts check and reads back through the store" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    try write_one_level(path, 200);

    var board_store: store.Store = undefined;
    var diagnostics: store.Diagnostics = .{};
    try board_store.open(path, 1, &diagnostics);
    defer board_store.close();
    try store.testing.expect_counts(&board_store);
    try std.testing.expectEqual(1, try store.search.segment_count(&board_store.writer.database));

    const reader = &board_store.readers[0];
    var level: store.levels.Level = undefined;
    try store.levels.get_level(reader, null, &level);
    const top = level.columns.getPtr(.backlog);
    try std.testing.expectEqual(1, top.count);
    try std.testing.expectEqual(200, top.page.cards[0].progress.get(.backlog));
    try store.levels.get_level(reader, 1, &level);
    const backlog = level.columns.getPtr(.backlog);
    try std.testing.expectEqual(200, backlog.count);
    try std.testing.expectEqual(0, level.columns.getPtr(.done).count);
    try std.testing.expectEqual(2, backlog.page.cards[0].number);
    try std.testing.expectEqual(51, backlog.page.next.?.number);
    var page: store.levels.ColumnPage = undefined;
    const column: store.levels.Column = .{ .parent = 1, .stage = .backlog };
    try store.levels.list_column(
        reader,
        column,
        &backlog.page.next.?,
        board.limits.column_page_card_count,
        &page,
    );
    try std.testing.expectEqual(100, page.card_count);
    try std.testing.expectEqual(52, page.cards[0].number);
    try std.testing.expectEqual(151, page.next.?.number);
}

// A second one-level seed into a file that already holds a board is refused.
test "a one-level seed into a file that holds a board is NotEmpty" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    try write_one_level(path, 2);
    try std.testing.expectError(error.NotEmpty, write_one_level(path, 2));
}
