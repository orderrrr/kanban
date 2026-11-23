//! What the operator passes on the command line.

const std = @import("std");
const store = @import("store");
const api = @import("api");

/// The board's SQLite file, from `--db`. It is borrowed from the slice given to
/// `parse`, which must outlive this value; the process's arguments do.
path: [:0]const u8,
/// How many read connections the store opens, from `--readers`.
reader_count: u8,
/// What the server does with the file once it is open.
mode: Mode,

/// Check the file (`--check`: open and migrate it, then exit), or serve it.
pub const Mode = union(enum) {
    check,
    serve: Serve,
};

/// How the server serves.
pub const Serve = struct {
    /// The port it listens on, from `--port`.
    port: u16,
    /// The web build's directory, from `--web`, borrowed as `path` is; null
    /// to serve no web files.
    web: ?[:0]const u8,
};

/// The reader count when `--readers` is not given, as in the design.
pub const reader_count_default = 8;

/// What to print when the arguments are wrong.
pub const usage = std.fmt.comptimePrint(
    "usage: server --db <file> [--readers <1 to {d}>] " ++
        "([--port <{d} to {d}>] [--web <directory>] | --check)",
    .{ store.Store.reader_count_max, api.limits.port_min, std.math.maxInt(u16) },
);

/// The flags that take one value (`--db`, `--readers`, `--port`, `--web`),
/// and those that take none (`--check`).
const value_flag_count = 4;
const bare_flag_count = 1;
/// The most arguments `parse` reads: every flag once, with its value.
pub const argument_count_max = value_flag_count * 2 + bare_flag_count;

const Arguments = @This();

comptime {
    std.debug.assert(reader_count_default >= 1);
    std.debug.assert(reader_count_default <= store.Store.reader_count_max);
}

/// Reads the arguments after the program's name. Each flag is given once;
/// each but `--check` takes one value; `--db` is required; `--check` takes
/// neither `--port` nor `--web`, as a check serves nothing.
pub fn parse(arguments: []const [:0]const u8) error{Usage}!Arguments {
    if (arguments.len > argument_count_max) return error.Usage;
    var path: ?[:0]const u8 = null;
    var reader_count: ?u8 = null;
    var port: ?u16 = null;
    var web: ?[:0]const u8 = null;
    var check = false;
    var index: u8 = 0;
    while (index < arguments.len) {
        const flag = arguments[index];
        if (std.mem.eql(u8, flag, "--check")) {
            if (check) return error.Usage;
            check = true;
            index += 1;
            continue;
        }
        if (index + 1 == arguments.len) return error.Usage; // A flag with no value.
        std.debug.assert(index + 1 < arguments.len);
        const value = arguments[index + 1];
        index += 2;
        // A value that looks like a flag means a value is missing before it.
        if (std.mem.startsWith(u8, value, "--")) return error.Usage;
        if (std.mem.eql(u8, flag, "--db")) {
            if (path != null) return error.Usage;
            if (value.len == 0) return error.Usage;
            path = value;
        } else if (std.mem.eql(u8, flag, "--readers")) {
            if (reader_count != null) return error.Usage;
            reader_count = try parse_number(u8, value);
        } else if (std.mem.eql(u8, flag, "--port")) {
            if (port != null) return error.Usage;
            port = try parse_number(u16, value);
        } else if (std.mem.eql(u8, flag, "--web")) {
            if (web != null) return error.Usage;
            if (value.len == 0) return error.Usage;
            web = value;
        } else {
            return error.Usage;
        }
    }
    std.debug.assert(index == arguments.len);
    const mode: Mode = if (check) mode: {
        if (port != null) return error.Usage;
        if (web != null) return error.Usage;
        break :mode .check;
    } else .{ .serve = .{ .port = port orelse api.limits.port_default, .web = web } };
    const given: Arguments = .{
        .path = path orelse return error.Usage,
        .reader_count = reader_count orelse reader_count_default,
        .mode = mode,
    };
    if (given.reader_count < 1) return error.Usage;
    if (given.reader_count > store.Store.reader_count_max) return error.Usage;
    switch (given.mode) {
        .check => {},
        .serve => |serve| {
            if (serve.port < api.limits.port_min) return error.Usage;
            std.debug.assert(serve.port >= api.limits.port_min);
        },
    }
    std.debug.assert(given.path.len > 0);
    return given;
}

/// A number written only in the digits 0 to 9, that fits `Number`.
/// `std.fmt.parseInt` alone also takes a sign and underscores, which an
/// operator never means here.
fn parse_number(comptime Number: type, value: []const u8) error{Usage}!Number {
    if (value.len == 0) return error.Usage;
    for (value) |byte| {
        if (!std.ascii.isDigit(byte)) return error.Usage;
    }
    // Leading zeros are allowed ("08"), so the length says nothing more here.
    std.debug.assert(std.ascii.isDigit(value[0]));
    return std.fmt.parseInt(Number, value, 10) catch return error.Usage;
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

test "the server serves on the default port with no web build" {
    const given = try Arguments.parse(&.{ "--db", "board.db" });
    try std.testing.expectEqual(api.limits.port_default, given.mode.serve.port);
    try std.testing.expectEqual(null, given.mode.serve.web);
}

// The port takes 1,024 to 65,535: a browser leaves out port 80 in Host, and
// the ports below 1,024 are the system's.
test "the port and the web build are read" {
    const given = try Arguments.parse(&.{
        "--web", "../web/build", "--port", "1024", "--db", "board.db",
    });
    try std.testing.expectEqual(1024, given.mode.serve.port);
    try std.testing.expectEqualStrings("../web/build", given.mode.serve.web.?);
    const highest = try Arguments.parse(&.{ "--db", "board.db", "--port", "65535" });
    try std.testing.expectEqual(65535, highest.mode.serve.port);
}

test "a check is read with the file and its readers" {
    const given = try Arguments.parse(&.{ "--check", "--readers", "2", "--db", "board.db" });
    try std.testing.expectEqual(.check, std.meta.activeTag(given.mode));
    try std.testing.expectEqual(2, given.reader_count);
}

// The most arguments: every flag once, with its value (a check takes no
// port or web build, so the most is with `--port` and `--web`).
test "the most arguments are read" {
    const given = try Arguments.parse(&.{
        "--db", "board.db", "--readers", "8", "--port", "4180", "--web", "w",
    });
    try std.testing.expectEqualStrings("w", given.mode.serve.web.?);
}

test "wrong arguments are a usage error" {
    const wrong = [_][]const [:0]const u8{
        &.{},
        &.{"--readers"},
        &.{ "--readers", "8" },
        &.{"--db"},
        &.{ "--db", "" },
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
        &.{ "--db", "board.db", "--port", "80" },
        &.{ "--db", "board.db", "--port", "1023" },
        &.{ "--db", "board.db", "--port", "65536" },
        &.{ "--db", "board.db", "--port", "0" },
        &.{ "--db", "board.db", "--port", "-1" },
        &.{ "--db", "board.db", "--port" },
        &.{ "--db", "board.db", "--port", "4180", "--port", "4181" },
        &.{ "--db", "board.db", "--web" },
        &.{ "--db", "board.db", "--web", "" },
        &.{ "--db", "board.db", "--web", "a", "--web", "b" },
        &.{ "--db", "board.db", "--check", "--check" },
        &.{ "--db", "board.db", "--check", "yes" },
        &.{ "--check", "--db" },
        &.{ "--db", "board.db", "--check", "--port", "4180" },
        &.{ "--db", "board.db", "--check", "--web", "w" },
        // Unknown flags, with a value and without.
        &.{ "--db", "board.db", "--host", "x" },
        &.{ "--db", "board.db", "--verbose" },
        // One argument past the most.
        &.{ "--db", "board.db", "--readers", "8", "--port", "4180", "--web", "w", "--check", "x" },
    };
    for (wrong) |arguments| {
        try std.testing.expectError(error.Usage, Arguments.parse(arguments));
    }
}
