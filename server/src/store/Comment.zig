//! One comment as `add` returns it and the comment reads give it.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const migrations = @import("migrations.zig");
const row = @import("row.zig");
const time = @import("time.zig");

number: u32,
/// The ticket the comment is on itself.
ticket: u32,
/// The text is the first `text_bytes` bytes, and the rest is zero.
text_buffer: [board.limits.comment_bytes_max]u8,
text_bytes: u16,
/// When the store received it.
at: time.Time,

/// The names of the columns `read` takes, in its order.
const column_names = [_][]const u8{ "number", "ticket", "text", "at" };
/// The columns `read` takes, in its order, for a `SELECT` on `comment`.
pub const columns = columns_list("");
/// The same columns named with their table, for a `SELECT` that joins
/// `comment` to another table.
pub const columns_qualified = columns_list("comment.");
/// How many columns `read` takes: the next column of a row is the first one
/// after them.
pub const column_count: u16 = column_names.len;

const Comment = @This();

/// `column_names`, each after `prefix`, joined with commas.
fn columns_list(comptime prefix: []const u8) []const u8 {
    comptime {
        var list: []const u8 = "";
        for (column_names, 0..) |name, index| {
            if (index >= 1) list = list ++ ", ";
            list = list ++ prefix ++ name;
        }
        return list;
    }
}

comptime {
    // The plain list goes into a `RETURNING` clause, where a column named
    // with its table is not allowed: it must stay plain.
    std.debug.assert(std.mem.eql(u8, columns, "number, ticket, text, at"));
}

/// Fills `comment` from the current row of `statement`, a `SELECT` of
/// `columns`. A row the store could not have written is `Corrupt`.
pub fn read(comment: *Comment, statement: *const sqlite.Statement) error{Corrupt}!void {
    comment.number = try row.number(statement, 0);
    comment.ticket = try row.number(statement, 1);
    comment.text_bytes = try row.comment_text(statement, 2, &comment.text_buffer);
    comment.at = try row.timestamp(statement, 3);
    std.debug.assert(comment.text_bytes >= 1);
    std.debug.assert(comment.text_bytes <= board.limits.comment_bytes_max);
}

/// The comment's text.
pub fn text(comment: *const Comment) []const u8 {
    std.debug.assert(comment.text_bytes >= 1);
    std.debug.assert(comment.text_bytes <= board.limits.comment_bytes_max);
    return comment.text_buffer[0..comment.text_bytes];
}

/// The `comment` columns a test row fills, in the order of its `VALUES`.
const test_insert = "INSERT INTO comment (number, ticket, text, at) VALUES ";

/// A board with tickets 1 and 2, for the tests.
fn test_board(database: *sqlite.Database) !void {
    for (migrations.all) |migration| try database.exec(migration.sql);
    try database.exec(
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\VALUES (1, NULL, 1, 0, 'V', 'Login', 't', 't'), (2, 1, 2, 0, 'V', 'Form', 't', 't');
    );
}

test "a comment row reads back into a Comment" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_board(&database);
    try database.exec(test_insert ++
        \\(1, 2, 'Looks good' || char(10) || 'Ship it', '2026-11-23T10:00:00.000Z'),
        \\(2, 1, 'Next', '2026-11-23T10:05:00.000Z'),
        \\(3, 1, replace(hex(zeroblob(2000)), '00', '😀'), '2026-11-23T10:10:00.000Z');
    );
    var rows = try database.prepare("SELECT " ++ columns ++ " FROM comment ORDER BY number");
    defer rows.finalize();

    var comment: Comment = undefined;
    try std.testing.expectEqual(.row, try rows.step());
    try comment.read(&rows);
    try std.testing.expectEqual(1, comment.number);
    try std.testing.expectEqual(2, comment.ticket);
    try std.testing.expectEqualStrings("Looks good\nShip it", comment.text());
    try std.testing.expectEqualStrings("2026-11-23T10:00:00.000Z", &comment.at);

    try std.testing.expectEqual(.row, try rows.step());
    try comment.read(&rows);
    try std.testing.expectEqualStrings("Next", comment.text());
    // The buffer used again holds nothing of the earlier, longer text.
    try std.testing.expect(std.mem.allEqual(u8, comment.text_buffer[comment.text_bytes..], 0));

    // The longest comment: 2,000 characters of 4 bytes, the whole buffer.
    try std.testing.expectEqual(.row, try rows.step());
    try comment.read(&rows);
    try std.testing.expectEqual(board.limits.comment_bytes_max, comment.text().len);
}

// Each row breaks one thing the store keeps to, one row at a time. Foreign
// keys are off, as another program might write a comment on no ticket.
test "a comment row the store could not have written is Corrupt" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try test_board(&database);
    try database.exec("PRAGMA foreign_keys = OFF");
    const damaged = [_][:0]const u8{
        "(0, 1, 'Text', '2026-11-23T10:00:00.000Z')",
        "(1, 0, 'Text', '2026-11-23T10:00:00.000Z')",
        "(1, 'x', 'Text', '2026-11-23T10:00:00.000Z')",
        "(1, 1, '', '2026-11-23T10:00:00.000Z')",
        "(1, 1, ' Padded', '2026-11-23T10:00:00.000Z')",
        "(1, 1, printf('%.2001c', 'x'), '2026-11-23T10:00:00.000Z')",
        "(1, 1, x'41', '2026-11-23T10:00:00.000Z')",
        "(100000000, 1, 'Text', '2026-11-23T10:00:00.000Z')",
        "(1, 100000000, 'Text', '2026-11-23T10:00:00.000Z')",
        "(1, 1, CAST(x'FF' AS TEXT), '2026-11-23T10:00:00.000Z')",
        "(1, 1, 'Text', '2026-11-23')",
        "(1, 1, 'Text', '2026-11-2xT10:00:00.000Z')",
        "(1, 1, 'Text', '2026-11-23T10:00:00.000+')",
        "(1, 1, 'Text', '2026-11-23 10:00:00.000Z')",
        "(1, 1, 'Text', 5)",
    };
    for (damaged) |values| {
        try database.exec("DELETE FROM comment");
        var insert_buffer: [256]u8 = undefined;
        const insert = try std.fmt.bufPrintSentinel(&insert_buffer, "{s}{s}", .{
            test_insert,
            values,
        }, 0);
        try database.exec(insert);
        var rows = try database.prepare("SELECT " ++ columns ++ " FROM comment");
        defer rows.finalize();

        var comment: Comment = undefined;
        try std.testing.expectEqual(.row, try rows.step());
        std.testing.expectError(error.Corrupt, comment.read(&rows)) catch |failure| {
            std.debug.print("not refused: {s}\n", .{values});
            return failure;
        };
    }
}
