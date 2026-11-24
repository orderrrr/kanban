//! One comment in a page of comments, and the name of the ticket it is on
//! itself, read from the same joined row.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const migrations = @import("migrations.zig");
const row = @import("row.zig");
const Comment = @import("Comment.zig");

comment: Comment,
/// The name is the first `ticket_name_bytes` bytes, and the rest is zero.
ticket_name_buffer: [board.limits.name_bytes_max]u8,
ticket_name_bytes: u8,

/// The columns `read` takes, in its order: the comment's, then the ticket's
/// name, for a `SELECT` that joins `comment` to `ticket`. The comment's are
/// named with their table, as both tables have a `number`.
pub const columns = Comment.columns_qualified ++ ", ticket.name";
/// The ticket's name comes right after the comment's columns.
const name_column: u16 = Comment.column_count;

const PageComment = @This();

/// The comment's ticket's name.
pub fn ticket_name(page_comment: *const PageComment) []const u8 {
    std.debug.assert(page_comment.ticket_name_bytes >= 1);
    std.debug.assert(page_comment.ticket_name_bytes <= board.limits.name_bytes_max);
    return page_comment.ticket_name_buffer[0..page_comment.ticket_name_bytes];
}

/// Fills `page_comment` from the current row of `statement`, a `SELECT` of
/// `columns`. A row the store could not have written is `Corrupt`.
pub fn read(page_comment: *PageComment, statement: *const sqlite.Statement) error{Corrupt}!void {
    try page_comment.comment.read(statement);
    page_comment.ticket_name_bytes = try row.name(
        statement,
        name_column,
        &page_comment.ticket_name_buffer,
    );
    std.debug.assert(page_comment.comment.number >= 1);
    std.debug.assert(page_comment.ticket_name_bytes >= 1);
    std.debug.assert(page_comment.ticket_name_bytes <= board.limits.name_bytes_max);
}

/// A comment row on ticket 1, joined to it, as a page's statement reads it.
const test_select = "SELECT " ++ columns ++
    " FROM comment JOIN ticket ON ticket.number = comment.ticket";

/// The rows `test_board` writes, with the ticket's name as SQL in `{s}`.
const test_rows =
    \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
    \\VALUES (1, NULL, 1, 0, 'V', {s}, 't', 't');
    \\INSERT INTO comment (number, ticket, text, at)
    \\VALUES (7, 1, 'Noted', '2026-11-23T10:00:00.000Z');
;

/// A board with ticket 1 named `name` and one comment on it, for the tests.
/// Foreign keys are off, so no other row needs to agree.
fn test_board(database: *sqlite.Database, name: []const u8) !void {
    for (migrations.all) |migration| try database.exec(migration.sql);
    try database.exec("PRAGMA foreign_keys = OFF");
    var insert_buffer: [512]u8 = undefined;
    const insert = try std.fmt.bufPrintSentinel(&insert_buffer, test_rows, .{name}, 0);
    try database.exec(insert);
}

test "a joined comment row reads back with its ticket's name" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_board(&database, "'Login'");
    var rows = try database.prepare(test_select);
    defer rows.finalize();

    var page_comment: PageComment = undefined;
    try std.testing.expectEqual(.row, try rows.step());
    try page_comment.read(&rows);
    try std.testing.expectEqual(7, page_comment.comment.number);
    try std.testing.expectEqual(1, page_comment.comment.ticket);
    try std.testing.expectEqualStrings("Noted", page_comment.comment.text());
    try std.testing.expectEqualStrings("2026-11-23T10:00:00.000Z", &page_comment.comment.at);
    try std.testing.expectEqualStrings("Login", page_comment.ticket_name());
    try std.testing.expect(std.mem.allEqual(u8, page_comment.ticket_name_buffer[5..], 0));
    try std.testing.expectEqual(.done, try rows.step());
}

// A ticket name the store could not have written makes the row `Corrupt`.
test "a joined comment row with a ticket name the store could not have written is Corrupt" {
    const damaged = [_][]const u8{
        "''",
        "' Padded'",
        "printf('%.33c', 'x')",
        "x'41'",
        "CAST(x'FF' AS TEXT)",
    };
    for (damaged) |name| {
        var database = try sqlite.Database.open(":memory:", .read_write_create);
        defer database.close();

        try test_board(&database, name);
        var rows = try database.prepare(test_select);
        defer rows.finalize();

        var page_comment: PageComment = undefined;
        try std.testing.expectEqual(.row, try rows.step());
        std.testing.expectError(error.Corrupt, page_comment.read(&rows)) catch |failure| {
            std.debug.print("not refused: {s}\n", .{name});
            return failure;
        };
    }
}
