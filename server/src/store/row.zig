//! Reading the columns of a ticket, comment or decision row, checked against
//! what the store writes. SQLite does not enforce declared types, and another
//! program may write the file, so a value the store could not have written, of
//! any type, means a damaged file: `Corrupt`.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const time = @import("time.zig");

/// The integer in `column`, refused unless SQLite holds an integer there.
pub fn integer(statement: *const sqlite.Statement, column: u16) error{Corrupt}!i64 {
    if (statement.column_type(column) != .integer) return error.Corrupt;
    return statement.column_integer(column);
}

/// The text in `column`, refused unless SQLite holds UTF-8 text there.
pub fn text(statement: *const sqlite.Statement, column: u16) error{Corrupt}![]const u8 {
    if (statement.column_type(column) != .text) return error.Corrupt;
    const value = statement.column_text(column);
    if (!std.unicode.utf8ValidateSlice(value)) return error.Corrupt;
    return value;
}

/// A ticket's or comment's number in `column`: 1 to the largest generated
/// number.
pub fn number(statement: *const sqlite.Statement, column: u16) error{Corrupt}!u32 {
    const value = try integer(statement, column);
    if (value < 1) return error.Corrupt;
    if (value > board.limits.generated_number_max) return error.Corrupt;
    return @intCast(value);
}

/// The parent's number in `column`, or null at the top level. A parent is
/// made before its sub-tickets and never changes, so its number is always the
/// smaller one.
pub fn parent(
    statement: *const sqlite.Statement,
    column: u16,
    child_number: u32,
) error{Corrupt}!?u32 {
    std.debug.assert(child_number >= 1);
    if (statement.column_is_null(column)) return null;
    const parent_number = try number(statement, column);
    if (parent_number >= child_number) return error.Corrupt;
    return parent_number;
}

/// A stage in `column`.
pub fn stage(statement: *const sqlite.Statement, column: u16) error{Corrupt}!board.Stage {
    const value = try integer(statement, column);
    if (value < 0) return error.Corrupt;
    if (value > std.math.maxInt(u8)) return error.Corrupt;
    return board.Stage.from_number(@intCast(value)) orelse error.Corrupt;
}

/// A colour in `column`, or null for none.
pub fn colour(statement: *const sqlite.Statement, column: u16) error{Corrupt}!?board.Colour {
    if (statement.column_is_null(column)) return null;
    const value = try integer(statement, column);
    if (value < 0) return error.Corrupt;
    if (value > std.math.maxInt(u8)) return error.Corrupt;
    return board.Colour.from_number(@intCast(value)) orelse error.Corrupt;
}

/// A schedule from the dates in `start_column` and the column after it: both
/// null, or both real dates in order. One date alone is refused: the store
/// never writes it, though only the schema's CHECK stops another program.
pub fn schedule(
    statement: *const sqlite.Statement,
    start_column: u16,
) error{Corrupt}!board.Schedule {
    const due_column = start_column + 1;
    const start_is_null = statement.column_is_null(start_column);
    if (start_is_null != statement.column_is_null(due_column)) return error.Corrupt;
    if (start_is_null) return .none;
    return board.Schedule.parse_dates(&.{
        .start = try text(statement, start_column),
        .due = try text(statement, due_column),
    }) catch error.Corrupt;
}

/// The name in `column` copied into `buffer`, kept only if the store's rule
/// would keep it as it is. Gives its bytes.
pub fn name(
    statement: *const sqlite.Statement,
    column: u16,
    buffer: *[board.limits.name_bytes_max]u8,
) error{Corrupt}!u8 {
    return @intCast(try clean_text(statement, column, board.text.clean_name, buffer));
}

/// The description in `column` copied into `buffer`, kept only if the store's
/// rule would keep it as it is. Gives its bytes.
pub fn description(
    statement: *const sqlite.Statement,
    column: u16,
    buffer: *[board.limits.description_bytes_max]u8,
) error{Corrupt}!u16 {
    return try clean_text(statement, column, board.text.clean_description, buffer);
}

/// The position key in `column` copied into `buffer`, if it is a key the
/// store could have written. Gives its bytes.
pub fn rank(
    statement: *const sqlite.Statement,
    column: u16,
    buffer: *[board.limits.rank_bytes_max]u8,
) error{Corrupt}!u8 {
    const value = try text(statement, column);
    if (!board.rank.is_key(value)) return error.Corrupt;
    copy(value, buffer);
    return @intCast(value.len);
}

/// The comment text in `column` copied into `buffer`, kept only if the
/// store's rule would keep it as it is. Gives its bytes.
pub fn comment_text(
    statement: *const sqlite.Statement,
    column: u16,
    buffer: *[board.limits.comment_bytes_max]u8,
) error{Corrupt}!u16 {
    return try clean_text(statement, column, board.text.clean_comment, buffer);
}

/// The text in `column` copied into `buffer`, kept only if `clean`, one of
/// `board.text`'s rules, would keep it as it is. Gives its bytes.
pub fn clean_text(
    statement: *const sqlite.Statement,
    column: u16,
    comptime clean: anytype,
    buffer: []u8,
) error{Corrupt}!u16 {
    std.debug.assert(buffer.len <= std.math.maxInt(u16));
    const value = try text(statement, column);
    const kept = clean(value) catch return error.Corrupt;
    if (kept.len != value.len) return error.Corrupt;
    copy(value, buffer);
    std.debug.assert(value.len <= buffer.len);
    return @intCast(value.len);
}

/// A UTC time in `column`, written as `Date.toISOString` writes it:
/// `2026-11-23T10:00:00.000Z`, the shape `time.is_time` checks, which the
/// store asserts of every time it writes.
pub fn timestamp(statement: *const sqlite.Statement, column: u16) error{Corrupt}!time.Time {
    const value = try text(statement, column);
    if (!time.is_time(value)) return error.Corrupt;
    return value[0..@sizeOf(time.Time)].*;
}

/// A count in `column`, such as a ticket's comments: 0 or more.
pub fn count(statement: *const sqlite.Statement, column: u16) error{Corrupt}!u32 {
    const value = try integer(statement, column);
    if (value < 0) return error.Corrupt;
    if (value > std.math.maxInt(u32)) return error.Corrupt;
    return @intCast(value);
}

/// Copies `value` to the start of `buffer` and zeroes the rest, so a buffer
/// used again never holds bytes from an earlier row.
fn copy(value: []const u8, buffer: []u8) void {
    std.debug.assert(value.len <= buffer.len);
    @memcpy(buffer[0..value.len], value);
    @memset(buffer[value.len..], 0);
}

comptime {
    std.debug.assert(board.limits.name_bytes_max <= std.math.maxInt(u8));
    std.debug.assert(board.limits.description_bytes_max <= std.math.maxInt(u16));
    std.debug.assert(board.limits.comment_bytes_max <= std.math.maxInt(u16));
}
