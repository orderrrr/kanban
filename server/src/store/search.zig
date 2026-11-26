//! The search index, `ticket_search`: where each ticket and comment sits in
//! it, and the SQL function that folds its text to lower case.

const std = @import("std");
const board = @import("board");
const sqlite = @import("sqlite");

/// A comment's rowid is its ticket's number times this, plus its own number.
/// Ticket and comment numbers are under it, so every comment's rowid is above
/// every ticket's (a ticket's rowid is its number), and reading rowids highest
/// first gives the newest ticket first and, within a ticket, its newest
/// comment first. Migration 9 writes it as a number.
pub const comment_rowid_base: i64 = 1 << 27;

comptime {
    std.debug.assert(board.limits.generated_number_max < comment_rowid_base);
    // The largest comment rowid fits SQLite's signed 64-bit rowid.
    const rowid_max = board.limits.generated_number_max * comment_rowid_base +
        board.limits.generated_number_max;
    std.debug.assert(rowid_max <= std.math.maxInt(i64));
}

/// A comment's place in the index: its ticket's number and its own. A struct,
/// so the two numbers cannot be swapped at a call.
pub const CommentPlace = struct { ticket_number: u32, comment_number: u32 };

/// The rowid of the comment at `place`.
pub fn comment_rowid(place: CommentPlace) i64 {
    std.debug.assert(place.ticket_number >= 1);
    std.debug.assert(place.ticket_number <= board.limits.generated_number_max);
    std.debug.assert(place.comment_number >= 1);
    std.debug.assert(place.comment_number <= board.limits.generated_number_max);
    const rowid = @as(i64, place.ticket_number) * comment_rowid_base + place.comment_number;
    std.debug.assert(rowid > board.limits.generated_number_max);
    return rowid;
}

/// The SQL function `search_fold(text)`: `board.fold.fold` of the text. The
/// index holds folded text, so it finds what search rule 2 finds; FTS5's own
/// folding is older and differs (it does not fold "İ" to "i").
const SearchFold = struct {
    pub const input_bytes_max = board.fold.text_bytes_max;

    pub fn bytes_max(input_bytes: u32) u32 {
        return board.fold.bytes_max(input_bytes);
    }

    pub fn apply(input: []const u8, output: []u8) []const u8 {
        return board.fold.fold(input, output);
    }
};

/// Adds `search_fold` to `database`. Migration 9 calls it to fill the index,
/// so the connection that runs that migration needs it: without it the
/// migration fails with "no such function".
pub fn functions_register(database: *sqlite.Database) sqlite.Error!void {
    try database.text_function_create("search_fold", SearchFold);
}

test "search_fold folds as the search does" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try functions_register(&database);
    var rows = try database.prepare("SELECT search_fold('İstanbul ÉTÉ ᲐᲑᲒ'), search_fold(NULL)");
    defer rows.finalize();

    try std.testing.expectEqual(.row, try rows.step());
    try std.testing.expectEqualStrings("istanbul été აბგ", rows.column_text(0));
    try std.testing.expect(rows.column_is_null(1));
}

test "a comment's rowid sorts by its ticket, then by itself, above every ticket" {
    const number_max = board.limits.generated_number_max;
    const first = comment_rowid(.{ .ticket_number = 1, .comment_number = 1 });
    try std.testing.expect(first > number_max);
    const next_ticket = comment_rowid(.{ .ticket_number = 2, .comment_number = 1 });
    const last_on_first = comment_rowid(.{ .ticket_number = 1, .comment_number = number_max });
    try std.testing.expect(next_ticket > last_on_first);
    const newer = comment_rowid(.{ .ticket_number = 1, .comment_number = 5 });
    const older = comment_rowid(.{ .ticket_number = 1, .comment_number = 4 });
    try std.testing.expect(newer > older);
    const last = comment_rowid(.{ .ticket_number = number_max, .comment_number = number_max });
    try std.testing.expectEqual(number_max * comment_rowid_base + number_max, last);
}
