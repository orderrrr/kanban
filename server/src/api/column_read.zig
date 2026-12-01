//! What a column read asks for, from its query: the page after a cursor an
//! earlier page gave (`after=`), or the column's first cards (`first=`).
//! A query has one of the two names, never both.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const column_cursor = @import("column_cursor.zig");
const Query = @import("Query.zig");

/// What a column read asks for: the page after a cursor, or the column's
/// first `first` cards, 1 to `column_first_card_count_max`.
pub const ColumnRead = union(enum) {
    after: store.levels.Cursor,
    first: u32,

    /// The column read `query` asks for. Neither name or both, a cursor the
    /// server never gives, or a count of 0, over the cap or not written
    /// plainly in decimal digits (`01`, `1e3`, `+5`) is `Malformed`.
    pub fn read(query: *const Query) error{Malformed}!ColumnRead {
        const name = try query.name_first();
        var buffer: [Query.value_bytes_max]u8 = undefined;
        // `required` refuses a pair with any other name, so the two never mix.
        const text = try query.required(name, &buffer);
        switch (name) {
            .after => return .{ .after = try column_cursor.parse(text) },
            .first => {
                const count = try column_cursor.parse_count(text);
                if (count == 0) return error.Malformed;
                if (count > board.limits.column_first_card_count_max) return error.Malformed;
                std.debug.assert(count >= 1);
                std.debug.assert(count <= board.limits.column_first_card_count_max);
                return .{ .first = count };
            },
            .before, .q => return error.Malformed,
        }
    }
};

// Each malformed form of "The new read" in the plan, in turn: both names,
// neither, a count of 0 or over the cap, a count not written plainly, and a
// cursor the server never gives.
test "a malformed column query is refused" {
    const over_cap = std.fmt.comptimePrint("first={d}", .{
        board.limits.column_first_card_count_max + 1,
    });
    const cases = [_]?[]const u8{
        null,
        "",
        "first=5&after=1.0.V",
        "after=1.0.V&first=5",
        "first=5&first=5",
        "first=",
        "first=0",
        over_cap,
        "first=01",
        "first=1e3",
        "first=+5",
        "first=-5",
        "first=5.0",
        "first=%35x",
        "first=99999999999",
        "after=x",
        "before=C-1",
    };
    for (cases) |text| {
        const query: Query = .{ .text = text };
        std.testing.expectError(error.Malformed, ColumnRead.read(&query)) catch |failure| {
            std.debug.print("case: {?s}\n", .{text});
            return failure;
        };
    }
}

// The two good forms: a cursor, and a count at each end of its range, one
// percent-encoded.
test "a column query gives a cursor or a count" {
    const cursor_query: Query = .{ .text = "after=12.3.V0V" };
    const after = (try ColumnRead.read(&cursor_query)).after;
    try std.testing.expectEqual(12, after.number);
    try std.testing.expectEqual(3, after.rekey_count);
    try std.testing.expectEqualStrings("V0V", after.rank());
    const smallest: Query = .{ .text = "first=1" };
    try std.testing.expectEqual(1, (try ColumnRead.read(&smallest)).first);
    const largest_text = std.fmt.comptimePrint("first={d}", .{
        board.limits.column_first_card_count_max,
    });
    const largest: Query = .{ .text = largest_text };
    const largest_read = try ColumnRead.read(&largest);
    try std.testing.expectEqual(board.limits.column_first_card_count_max, largest_read.first);
    const encoded: Query = .{ .text = "first=%32%30" };
    try std.testing.expectEqual(20, (try ColumnRead.read(&encoded)).first);
}
