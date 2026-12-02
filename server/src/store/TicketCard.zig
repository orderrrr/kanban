//! One ticket as a card on a level: no description, but its position key, its
//! comment total and the counts by stage of the tickets below it.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const migrations = @import("migrations.zig");
const row = @import("row.zig");

number: u32,
/// Null at the top level.
parent: ?u32,
stage: board.Stage,
schedule: board.Schedule,
/// The name is the first `name_bytes` bytes, and the rest is zero.
name_buffer: [board.limits.name_bytes_max]u8,
name_bytes: u8,
/// The position key is the first `rank_bytes` bytes, and the rest is zero.
/// Clients only compare it, to place a ticket among the cards they hold.
rank_buffer: [board.limits.rank_bytes_max]u8,
rank_bytes: u8,
/// The comments on this ticket and on every ticket below it.
comment_total: u32,
/// The tickets below it at any depth, by stage.
progress: Progress,
/// The open decisions on it and on every ticket below it.
decision_open_count: u32,
/// Null for none.
colour: ?board.Colour,

/// Ticket counts, by stage.
pub const Progress = std.enums.EnumArray(board.Stage, u32);

/// The columns `read` takes, in its order, for a `SELECT` on `ticket`.
pub const columns = "number, parent, stage, name, start_date, due_date, rank, comment_total, " ++
    "colour";

const TicketCard = @This();

/// Fills `card` from the current row of `statement`, a `SELECT` of `columns`,
/// with `progress` as the tickets below it at any depth, by stage, which the
/// level read takes from `stage_total`, and `decision_open_count` as the open
/// decisions on it and below it, from `decision_total`. A row the store could
/// not have written is `Corrupt`.
pub fn read(
    card: *TicketCard,
    statement: *const sqlite.Statement,
    progress: Progress,
    decision_open_count: u32,
) error{Corrupt}!void {
    card.number = try row.number(statement, 0);
    card.parent = try row.parent(statement, 1, card.number);
    card.stage = try row.stage(statement, 2);
    card.name_bytes = try row.name(statement, 3, &card.name_buffer);
    card.schedule = try row.schedule(statement, 4);
    card.rank_bytes = try row.rank(statement, 6, &card.rank_buffer);
    card.comment_total = try row.count(statement, 7);
    if (card.comment_total > board.limits.comment_count_max) return error.Corrupt;
    card.colour = try row.colour(statement, 8);
    card.progress = progress;
    card.decision_open_count = decision_open_count;
    std.debug.assert(card.name_bytes >= 1);
    std.debug.assert(card.rank_bytes >= 1);
}

/// The ticket's name.
pub fn name(card: *const TicketCard) []const u8 {
    std.debug.assert(card.name_bytes >= 1);
    return card.name_buffer[0..card.name_bytes];
}

/// The ticket's position key.
pub fn rank(card: *const TicketCard) []const u8 {
    std.debug.assert(card.rank_bytes >= 1);
    return card.rank_buffer[0..card.rank_bytes];
}

/// The `ticket` columns a test row fills, in the order of its `VALUES`.
const test_insert = "INSERT INTO ticket (number, parent, depth, stage, rank, name, " ++
    "start_date, due_date, description, comment_count, created_at, updated_at) VALUES ";

/// The `ticket` table with every column a card reads.
fn test_schema(database: *sqlite.Database) !void {
    try database.exec(migrations.all[0].sql);
    // Migration 4 (index 3) adds the comment total, and 7 (index 6) the colour.
    try database.exec(migrations.all[3].sql);
    try database.exec(migrations.all[6].sql);
}

test "a ticket row reads back into a TicketCard" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_schema(&database);
    try database.exec(test_insert ++
        \\(7, NULL, 1, 1, 'V001', 'Search index', '2026-11-29', '2026-12-06',
        \\  'Not on a card.', 3, 't', 't'),
        \\(8, NULL, 1, 1, printf('%.64c', 'V'), 'Longest key', NULL, NULL, '', 0, 't', 't');
        \\UPDATE ticket SET colour = 4, comment_total = 12 WHERE number = 7;
    );
    // The second row counts exactly the board's limit, the most a card reads.
    try database.exec(std.fmt.comptimePrint(
        "UPDATE ticket SET comment_total = {d} WHERE number = 8",
        .{board.limits.comment_count_max},
    ));
    var rows = try database.prepare("SELECT " ++ columns ++ " FROM ticket ORDER BY number");
    defer rows.finalize();

    var card: TicketCard = undefined;
    const progress = Progress.init(.{ .backlog = 1, .todo = 0, .in_progress = 2, .done = 3 });
    try std.testing.expectEqual(.row, try rows.step());
    try card.read(&rows, progress, 0);
    try std.testing.expectEqual(7, card.number);
    try std.testing.expectEqual(board.Stage.todo, card.stage);
    try std.testing.expectEqualStrings("Search index", card.name());
    try std.testing.expectEqualStrings("2026-11-29", &card.schedule.dates.start);
    try std.testing.expectEqualStrings("V001", card.rank());
    // The card counts the comments below it too, not only its own 3.
    try std.testing.expectEqual(12, card.comment_total);
    try std.testing.expectEqual(3, card.progress.get(.done));
    try std.testing.expectEqual(board.Colour.blue, card.colour.?);

    try std.testing.expectEqual(.row, try rows.step());
    try card.read(&rows, progress, 0);
    try std.testing.expectEqual(board.limits.rank_bytes_max, card.rank().len);
    try std.testing.expectEqual(board.limits.comment_count_max, card.comment_total);
    try std.testing.expectEqual(null, card.colour);
}

// Each row breaks one thing only cards read: the key and the comment total.
// The columns cards share with tickets are tested in `Ticket.zig`.
// Migration 4's CHECK refuses a negative total, so that row turns the CHECK off.
test "a card row the store could not have written is Corrupt" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_schema(&database);
    const sound = "(1, NULL, 1, 0, 'V', 'Name', NULL, NULL, '', 0, 't', 't');";
    const damaged = [_][:0]const u8{
        "(1, NULL, 1, 0, 'V0', 'Name', NULL, NULL, '', 0, 't', 't')",
        "(1, NULL, 1, 0, printf('%.65c', 'V'), 'Name', NULL, NULL, '', 0, 't', 't')",
        "(1, NULL, 1, 0, 'V-1', 'Name', NULL, NULL, '', 0, 't', 't')",
        sound ++ "UPDATE ticket SET comment_total = 'x'",
        sound ++ "PRAGMA ignore_check_constraints = 1; UPDATE ticket SET comment_total = -1;" ++
            "PRAGMA ignore_check_constraints = 0",
        sound ++ std.fmt.comptimePrint(
            "UPDATE ticket SET comment_total = {d}",
            .{board.limits.comment_count_max + 1},
        ),
    };
    for (damaged) |values| {
        try database.exec("DELETE FROM ticket");
        var insert_buffer: [512]u8 = undefined;
        const insert = try std.fmt.bufPrintSentinel(&insert_buffer, "{s}{s}", .{
            test_insert,
            values,
        }, 0);
        try database.exec(insert);
        var rows = try database.prepare("SELECT " ++ columns ++ " FROM ticket");
        defer rows.finalize();

        var card: TicketCard = undefined;
        try std.testing.expectEqual(.row, try rows.step());
        const progress = Progress.initFill(0);
        std.testing.expectError(error.Corrupt, card.read(&rows, progress, 0)) catch |failure| {
            std.debug.print("not refused: {s}\n", .{values});
            return failure;
        };
    }
}
