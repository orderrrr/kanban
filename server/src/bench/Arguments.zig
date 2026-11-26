//! What the operator passes to the bench on the command line.

const std = @import("std");
const api = @import("api");

/// The directory the bench keeps its files in, from `--dir`. It is borrowed
/// from the slice given to `parse`, which must outlive this value; the
/// process's arguments do.
directory: [:0]const u8,
/// How long the load mix runs, from `--seconds`.
duration_seconds: u16,
/// How many client threads send it, from `--clients`.
client_count: u8,

/// The load mix's length and clients when they are not given, as in the
/// design (section 4). The targets are measured at 10 clients on one 10-core
/// machine. The clients run beside the server, so 50 clients there measure
/// contention for the cores, not the server (the operator's decision of
/// 26/11/2026).
pub const duration_seconds_default: u16 = 60;
pub const client_count_default: u8 = 10;
/// The longest run, one hour: a longer one only repeats what it measured.
pub const duration_seconds_max: u16 = 3600;
/// The most clients: the server's connection queue holds 64, so more would
/// measure only its `503`.
pub const client_count_max: u32 = api.limits.connection_queue_count;

/// What to print when the arguments are wrong.
pub const usage = std.fmt.comptimePrint(
    "usage: bench --dir <directory> [--seconds <1 to {d}>] [--clients <1 to {d}>]",
    .{ duration_seconds_max, client_count_max },
);

/// The flags, each of which takes one value.
const flag_count: u32 = 3;
/// The most arguments `parse` reads: every flag once, with its value.
pub const argument_count_max: u32 = flag_count * 2;

const Arguments = @This();

comptime {
    std.debug.assert(duration_seconds_default >= 1);
    std.debug.assert(duration_seconds_default <= duration_seconds_max);
    std.debug.assert(client_count_default >= 1);
    std.debug.assert(client_count_default <= client_count_max);
    std.debug.assert(client_count_max <= std.math.maxInt(u8));
}

/// Reads the arguments after the program's name. Each flag is given once,
/// with one value; `--dir` is required.
pub fn parse(arguments: []const [:0]const u8) error{Usage}!Arguments {
    if (arguments.len > argument_count_max) return error.Usage;
    var directory: ?[:0]const u8 = null;
    var duration_seconds: ?u16 = null;
    var client_count: ?u8 = null;
    var index: u8 = 0;
    while (index < arguments.len) {
        const flag = arguments[index];
        if (index + 1 == arguments.len) return error.Usage; // A flag with no value.
        std.debug.assert(index + 1 < arguments.len);
        const value = arguments[index + 1];
        index += 2;
        // A value that looks like a flag means a value is missing before it.
        if (std.mem.startsWith(u8, value, "--")) return error.Usage;
        if (std.mem.eql(u8, flag, "--dir")) {
            if (directory != null) return error.Usage;
            if (value.len == 0) return error.Usage;
            directory = value;
        } else if (std.mem.eql(u8, flag, "--seconds")) {
            if (duration_seconds != null) return error.Usage;
            duration_seconds = try parse_number(u16, value);
        } else if (std.mem.eql(u8, flag, "--clients")) {
            if (client_count != null) return error.Usage;
            client_count = try parse_number(u8, value);
        } else {
            return error.Usage;
        }
    }
    std.debug.assert(index == arguments.len);
    const given: Arguments = .{
        .directory = directory orelse return error.Usage,
        .duration_seconds = duration_seconds orelse duration_seconds_default,
        .client_count = client_count orelse client_count_default,
    };
    if (given.duration_seconds < 1) return error.Usage;
    if (given.duration_seconds > duration_seconds_max) return error.Usage;
    if (given.client_count < 1) return error.Usage;
    if (given.client_count > client_count_max) return error.Usage;
    std.debug.assert(given.directory.len > 0);
    return given;
}

/// A number written only in the digits 0 to 9, that fits `Number`.
/// `std.fmt.parseInt` alone also takes a sign and underscores, which an
/// operator never means here; it refuses an empty value. A copy of the
/// server's own (`server/Arguments.zig`), as the bench does not import the
/// server's executable module: a change to the rule goes in both.
fn parse_number(comptime Number: type, value: []const u8) error{Usage}!Number {
    for (value) |byte| {
        if (!std.ascii.isDigit(byte)) return error.Usage;
    }
    return std.fmt.parseInt(Number, value, 10) catch return error.Usage;
}

test "the directory, the length and the clients are read in any order" {
    const given = try Arguments.parse(&.{ "--clients", "8", "--dir", "bench", "--seconds", "5" });
    try std.testing.expectEqualStrings("bench", given.directory);
    try std.testing.expectEqual(5, given.duration_seconds);
    try std.testing.expectEqual(8, given.client_count);
}

test "the length and the clients default to 60 seconds and 10 clients" {
    const given = try Arguments.parse(&.{ "--dir", "bench" });
    try std.testing.expectEqual(60, given.duration_seconds);
    try std.testing.expectEqual(10, given.client_count);
}

test "a number with leading zeros is read as its number" {
    const given = try Arguments.parse(&.{ "--dir", "b", "--clients", "0050" });
    try std.testing.expectEqual(50, given.client_count);
}

test "the length and the clients may be 1 or their most" {
    const fewest = try Arguments.parse(&.{ "--dir", "b", "--seconds", "1", "--clients", "1" });
    try std.testing.expectEqual(1, fewest.duration_seconds);
    try std.testing.expectEqual(1, fewest.client_count);
    const most = try Arguments.parse(&.{ "--dir", "b", "--seconds", "3600", "--clients", "64" });
    try std.testing.expectEqual(duration_seconds_max, most.duration_seconds);
    try std.testing.expectEqual(client_count_max, most.client_count);
}

test "wrong arguments are a usage error" {
    const wrong = [_][]const [:0]const u8{
        &.{},
        &.{"--dir"},
        &.{ "--dir", "" },
        &.{ "--seconds", "5" },
        &.{ "--dir", "b", "--dir", "c" },
        &.{ "--dir", "b", "--seconds", "0" },
        &.{ "--dir", "b", "--seconds", "3601" },
        &.{ "--dir", "b", "--seconds", "-5" },
        &.{ "--dir", "b", "--seconds", "+5" },
        &.{ "--dir", "b", "--seconds", "1_0" },
        &.{ "--dir", "b", "--seconds", "" },
        &.{ "--dir", "b", "--clients", "0" },
        &.{ "--dir", "b", "--clients", "65" },
        &.{ "--dir", "b", "--clients", "many" },
        // Too large for the field's type, refused by the parse itself.
        &.{ "--dir", "b", "--seconds", "70000" },
        &.{ "--dir", "b", "--clients", "256" },
        // A missing value before the next flag.
        &.{ "--dir", "b", "--seconds", "--clients", "5" },
        &.{ "--dir", "b", "--clients", "5", "--clients", "6" },
        &.{ "--dir", "--seconds", "5" },
        &.{ "--dir", "b", "--verbose", "1" },
        &.{ "--dir", "b", "--seconds" },
        &.{ "--dir", "b", "--seconds", "5", "--clients", "5", "--dir" },
        // One argument past the most.
        &.{ "--dir", "b", "--seconds", "5", "--clients", "5", "x" },
    };
    for (wrong) |arguments| {
        try std.testing.expectError(error.Usage, Arguments.parse(arguments));
    }
}
