//! What the operator passes on the command line.

const std = @import("std");
const store = @import("store");

/// The board's SQLite file, from `--db`. It is borrowed from the slice given to
/// `parse`, which must outlive this value; the process's arguments do.
path: [:0]const u8,
/// How many read connections the store opens, from `--readers`.
reader_count: u8,

/// The reader count when `--readers` is not given, as in the design.
pub const reader_count_default = 8;

/// What to print when the arguments are wrong.
pub const usage = std.fmt.comptimePrint(
    "usage: server --db <file> [--readers <1 to {d}>]",
    .{store.Store.reader_count_max},
);

/// The most arguments `parse` reads: two flags, each with one value.
pub const argument_count_max = 4;

const Arguments = @This();

comptime {
    std.debug.assert(reader_count_default >= 1);
    std.debug.assert(reader_count_default <= store.Store.reader_count_max);
}

/// Reads the arguments after the program's name. Each flag is given once and
/// takes one value; `--db` is required.
pub fn parse(arguments: []const [:0]const u8) error{Usage}!Arguments {
    if (arguments.len > argument_count_max) return error.Usage;
    // Flags and values come in pairs.
    if (arguments.len % 2 == 1) return error.Usage;
    std.debug.assert(arguments.len <= argument_count_max);
    var path: ?[:0]const u8 = null;
    var reader_count: ?u8 = null;
    var index: u8 = 0;
    while (index < arguments.len) : (index += 2) {
        std.debug.assert(index + 1 < arguments.len);
        const flag = arguments[index];
        const value = arguments[index + 1];
        // A value that looks like a flag means a value is missing before it.
        if (std.mem.startsWith(u8, value, "--")) return error.Usage;
        if (std.mem.eql(u8, flag, "--db")) {
            if (path != null) return error.Usage;
            if (value.len == 0) return error.Usage;
            path = value;
        } else if (std.mem.eql(u8, flag, "--readers")) {
            if (reader_count != null) return error.Usage;
            reader_count = try parse_count(value);
        } else {
            return error.Usage;
        }
    }
    const given: Arguments = .{
        .path = path orelse return error.Usage,
        .reader_count = reader_count orelse reader_count_default,
    };
    if (given.reader_count < 1) return error.Usage;
    if (given.reader_count > store.Store.reader_count_max) return error.Usage;
    std.debug.assert(given.path.len > 0);
    return given;
}

/// A count written only in the digits 0 to 9. `std.fmt.parseInt` alone also
/// takes a sign and underscores, which an operator never means here.
fn parse_count(value: []const u8) error{Usage}!u8 {
    if (value.len == 0) return error.Usage;
    for (value) |byte| {
        if (!std.ascii.isDigit(byte)) return error.Usage;
    }
    // Leading zeros are allowed ("08"), so the length says nothing more here.
    std.debug.assert(std.ascii.isDigit(value[0]));
    return std.fmt.parseInt(u8, value, 10) catch return error.Usage;
}

test "the file and the reader count are read in either order" {
    const given = try Arguments.parse(&.{ "--readers", "4", "--db", "board.db" });
    try std.testing.expectEqualStrings("board.db", given.path);
    try std.testing.expectEqual(4, given.reader_count);
}

test "a count with leading zeros is read as its number" {
    const given = try Arguments.parse(&.{ "--db", "board.db", "--readers", "0008" });
    try std.testing.expectEqual(8, given.reader_count);
}

test "the reader count defaults to 8" {
    const given = try Arguments.parse(&.{ "--db", "board.db" });
    try std.testing.expectEqual(8, given.reader_count);
}

test "the reader count may be 1 or the most a store opens" {
    const fewest = try Arguments.parse(&.{ "--db", "board.db", "--readers", "1" });
    try std.testing.expectEqual(1, fewest.reader_count);
    const most = try Arguments.parse(&.{ "--db", "board.db", "--readers", "12" });
    try std.testing.expectEqual(store.Store.reader_count_max, most.reader_count);
}

test "wrong arguments are a usage error" {
    const wrong = [_][]const [:0]const u8{
        &.{},
        &.{"--readers"},
        &.{ "--readers", "8" },
        &.{"--db"},
        &.{ "--db", "" },
        &.{ "--db", "board.db", "--port", "80" },
        &.{ "--db", "board.db", "--readers", "0" },
        &.{ "--db", "board.db", "--readers", "13" },
        &.{ "--db", "board.db", "--readers", "eight" },
        &.{ "--db", "board.db", "--db", "other.db" },
        &.{ "--readers", "4", "--readers", "4" },
        &.{ "--db", "board.db", "--readers", "256" },
        &.{ "--db", "board.db", "--readers", "+8" },
        &.{ "--db", "board.db", "--readers", "0_8" },
        &.{ "--db", "--readers" },
        &.{ "--db", "board.db", "--readers", "8", "--db", "board.db" },
    };
    for (wrong) |arguments| {
        try std.testing.expectError(error.Usage, Arguments.parse(arguments));
    }
}
