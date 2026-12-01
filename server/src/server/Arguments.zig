//! What the operator passes on the command line.

const std = @import("std");
const board = @import("board");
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
    /// How far one search goes: the most index rows, from `--search-rows`,
    /// and the most milliseconds, from `--search-milliseconds`, each the
    /// board's own when not given. Less is for tests, which reach a limit on
    /// a small board.
    search_limits: store.search.Limits,
};

/// The reader count when `--readers` is not given, as in the design.
pub const reader_count_default = 8;

/// What to print when the arguments are wrong.
pub const usage = std.fmt.comptimePrint(
    "usage: server --db <file> [--readers <1 to {d}>] " ++
        "([--port <{d} to {d}>] [--web <directory>] [--search-rows <1 to {d}>] " ++
        "[--search-milliseconds <0 to {d}>] | --check)",
    .{
        store.Store.reader_count_max,
        api.limits.port_min,
        std.math.maxInt(u16),
        board.limits.search_row_count_max,
        board.limits.search_milliseconds_max,
    },
);

/// The flags that take one value (`--db`, `--readers`, `--port`, `--web`,
/// `--search-rows`, `--search-milliseconds`), and those that take none
/// (`--check`).
const value_flag_count = 6;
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
/// neither `--port`, `--web` nor a search limit, as a check serves nothing.
pub fn parse(arguments: []const [:0]const u8) error{Usage}!Arguments {
    if (arguments.len > argument_count_max) return error.Usage;
    var flags: Flags = .{};
    var index: u8 = 0;
    while (index < arguments.len) {
        const flag = arguments[index];
        if (std.mem.eql(u8, flag, "--check")) {
            if (flags.check) return error.Usage;
            flags.check = true;
            index += 1;
            continue;
        }
        if (index + 1 == arguments.len) return error.Usage; // A flag with no value.
        std.debug.assert(index + 1 < arguments.len);
        try flags.parse_value(flag, arguments[index + 1]);
        index += 2;
    }
    std.debug.assert(index == arguments.len);
    const mode: Mode = if (flags.check) mode: {
        if (flags.port != null) return error.Usage;
        if (flags.web != null) return error.Usage;
        if (flags.search_row_count_max != null) return error.Usage;
        if (flags.search_milliseconds_max != null) return error.Usage;
        break :mode .check;
    } else .{ .serve = .{
        .port = flags.port orelse api.limits.port_default,
        .web = flags.web,
        .search_limits = .{
            .row_count_max = flags.search_row_count_max orelse
                store.search.Limits.full.row_count_max,
            .milliseconds_max = flags.search_milliseconds_max orelse
                store.search.Limits.full.milliseconds_max,
        },
    } };
    const given: Arguments = .{
        .path = flags.path orelse return error.Usage,
        .reader_count = flags.reader_count orelse reader_count_default,
        .mode = mode,
    };
    if (given.reader_count < 1) return error.Usage;
    if (given.reader_count > store.Store.reader_count_max) return error.Usage;
    switch (given.mode) {
        .check => {},
        .serve => |serve| {
            if (serve.port < api.limits.port_min) return error.Usage;
            if (!serve.search_limits.valid()) return error.Usage;
            std.debug.assert(serve.port >= api.limits.port_min);
            std.debug.assert(serve.search_limits.valid());
        },
    }
    std.debug.assert(given.path.len > 0);
    return given;
}

/// The flags `parse` has read so far, each null (or false) until it is
/// given.
const Flags = struct {
    path: ?[:0]const u8 = null,
    reader_count: ?u8 = null,
    port: ?u16 = null,
    web: ?[:0]const u8 = null,
    search_row_count_max: ?u32 = null,
    search_milliseconds_max: ?u32 = null,
    check: bool = false,

    /// Reads `value` for `flag`, a flag that takes one. A flag given twice,
    /// an unknown one, or a value that looks like a flag (a value is missing
    /// before it) is `Usage`.
    fn parse_value(flags: *Flags, flag: []const u8, value: [:0]const u8) error{Usage}!void {
        if (std.mem.startsWith(u8, value, "--")) return error.Usage;
        if (std.mem.eql(u8, flag, "--db")) {
            if (flags.path != null) return error.Usage;
            if (value.len == 0) return error.Usage;
            flags.path = value;
        } else if (std.mem.eql(u8, flag, "--readers")) {
            if (flags.reader_count != null) return error.Usage;
            flags.reader_count = try api.arguments.number_parse(u8, value);
        } else if (std.mem.eql(u8, flag, "--port")) {
            if (flags.port != null) return error.Usage;
            flags.port = try api.arguments.number_parse(u16, value);
        } else if (std.mem.eql(u8, flag, "--web")) {
            if (flags.web != null) return error.Usage;
            if (value.len == 0) return error.Usage;
            flags.web = value;
        } else if (std.mem.eql(u8, flag, "--search-rows")) {
            if (flags.search_row_count_max != null) return error.Usage;
            flags.search_row_count_max = try api.arguments.number_parse(u32, value);
        } else if (std.mem.eql(u8, flag, "--search-milliseconds")) {
            if (flags.search_milliseconds_max != null) return error.Usage;
            flags.search_milliseconds_max = try api.arguments.number_parse(u32, value);
        } else {
            return error.Usage;
        }
    }
};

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

test "the search cap is the cap unless --search-rows gives fewer" {
    const default = try Arguments.parse(&.{ "--db", "board.db" });
    const cap = board.limits.search_row_count_max;
    try std.testing.expectEqual(cap, default.mode.serve.search_limits.row_count_max);
    const fewest = try Arguments.parse(&.{ "--db", "board.db", "--search-rows", "1" });
    try std.testing.expectEqual(1, fewest.mode.serve.search_limits.row_count_max);
    const most = try Arguments.parse(&.{ "--search-rows", "100000", "--db", "board.db" });
    try std.testing.expectEqual(cap, most.mode.serve.search_limits.row_count_max);
}

// 0 ms stops a search at its first look at the clock, for a test.
test "the search time limit is 5 s unless --search-milliseconds gives less" {
    const default = try Arguments.parse(&.{ "--db", "board.db" });
    const limit = board.limits.search_milliseconds_max;
    try std.testing.expectEqual(limit, default.mode.serve.search_limits.milliseconds_max);
    const least = try Arguments.parse(&.{ "--db", "board.db", "--search-milliseconds", "0" });
    try std.testing.expectEqual(0, least.mode.serve.search_limits.milliseconds_max);
    const most = try Arguments.parse(&.{ "--search-milliseconds", "5000", "--db", "board.db" });
    try std.testing.expectEqual(limit, most.mode.serve.search_limits.milliseconds_max);
}

test "a check is read with the file and its readers" {
    const given = try Arguments.parse(&.{ "--check", "--readers", "2", "--db", "board.db" });
    try std.testing.expectEqual(.check, std.meta.activeTag(given.mode));
    try std.testing.expectEqual(2, given.reader_count);
}

// The most arguments: every flag once, with its value (a check takes no
// port, web build or search limit, so the most is with those).
test "the most arguments are read" {
    const given = try Arguments.parse(&.{
        "--db",  "board.db", "--readers",             "8", "--port",        "4180",
        "--web", "w",        "--search-milliseconds", "7", "--search-rows", "5",
    });
    try std.testing.expectEqualStrings("w", given.mode.serve.web.?);
    try std.testing.expectEqual(5, given.mode.serve.search_limits.row_count_max);
    try std.testing.expectEqual(7, given.mode.serve.search_limits.milliseconds_max);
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
        &.{ "--db", "board.db", "--search-rows", "0" },
        &.{ "--db", "board.db", "--search-rows", "100001" },
        &.{ "--db", "board.db", "--search-rows", "4294967296" },
        &.{ "--db", "board.db", "--search-rows", "1", "--search-rows", "1" },
        &.{ "--db", "board.db", "--check", "--search-rows", "5" },
        &.{ "--db", "board.db", "--search-milliseconds", "5001" },
        &.{ "--db", "board.db", "--search-milliseconds", "-1" },
        &.{ "--db", "board.db", "--search-milliseconds", "1", "--search-milliseconds", "1" },
        &.{ "--db", "board.db", "--check", "--search-milliseconds", "5" },
        // Unknown flags, with a value and without.
        &.{ "--db", "board.db", "--host", "x" },
        &.{ "--db", "board.db", "--verbose" },
        // One argument past the most.
        &.{
            "--db",          "board.db", "--readers",             "8", "--port",  "4180", "--web", "w",
            "--search-rows", "5",        "--search-milliseconds", "7", "--check", "x",
        },
    };
    for (wrong) |arguments| {
        try std.testing.expectError(error.Usage, Arguments.parse(arguments));
    }
}
