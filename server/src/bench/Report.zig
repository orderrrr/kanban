//! The bench's report (design section 4): a table of every operation (its
//! count, p50, p99 and longest time, its target, its failures and its
//! verdict), then each server's file, start-up time and memory against
//! their targets, the sends that may have changed the board, and the
//! result. An operation with any failure has missed, whatever its times,
//! as a failed send is an error of the run; an operation with a target and
//! no time has missed too, as it was not measured.

const std = @import("std");
const load = @import("load.zig");
const targets = @import("targets.zig");

/// Both runs' times and failures. Borrowed: the caller keeps them alive
/// while the report is used.
records: *const load.Records,
/// The load run's server, on the full board.
board_server: Served,
/// The one-level case's server, on the one-level board; null when the case
/// stopped on an error, so the load run is still reported. The run then
/// missed.
one_level_server: ?Served,

/// The longest report: a line for each operation and a few more.
pub const text_bytes_max: u32 = 8 * 1024;
/// The longest decimal the report prints: a `u64` and its places.
const decimal_bytes_max: u32 = 24;
const table_head = "Operation                Count   p50 ms   p99 ms   Max ms Target ms Failures" ++
    "  Verdict\n";
const table_line_format = "{s:<22}{d:>8}{s:>9}{s:>9}{s:>9}{s:>10}{d:>9}  {t}\n";
const served_format = "{s} server: {s}, {s} MiB; start-up {s} s (target {s} s): {t};" ++
    " memory {s} MiB (target {s} MiB): {t}\n";
const bytes_per_mebibyte: u64 = 1024 * 1024;

/// The most decimal places the report prints.
const places_max: u8 = 3;

/// The longest operation name the table's first column holds.
const operation_name_bytes_max: u32 = 21;
/// The longest line of the table, and of the rest of the report.
const table_line_bytes_max: u32 = 128;
const other_line_bytes_max: u32 = 512;
/// The report's lines past the table: its head, a blank line, two servers,
/// the held-up sends, the changes, the re-read's two and the result.
const other_line_count: u32 = 9;

comptime {
    const places_format = std.fmt.comptimePrint("{{d}}.{{d:0>{d}}}", .{places_max});
    const part_max = std.math.pow(u64, 10, places_max) - 1;
    const longest = std.fmt.count(places_format, .{ std.math.maxInt(u64), part_max });
    std.debug.assert(longest <= decimal_bytes_max);
    for (std.enums.values(targets.Operation)) |operation| {
        std.debug.assert(@tagName(operation).len <= operation_name_bytes_max);
    }
    // The first column is wider than the longest name, so columns line up.
    std.debug.assert(operation_name_bytes_max < 22);
    const operation_count = std.enums.values(targets.Operation).len;
    const text_bytes = operation_count * table_line_bytes_max +
        other_line_count * other_line_bytes_max;
    std.debug.assert(text_bytes <= text_bytes_max);
    // A table line with the largest values fits its bound.
    const name_longest: [operation_name_bytes_max]u8 = @splat('o');
    const table_line_bytes = std.fmt.count(table_line_format, .{
        &name_longest,
        std.math.maxInt(u32),
        "4294967.29",
        "4294967.29",
        "4294967.29",
        "4294967.29",
        std.math.maxInt(u32),
        targets.Verdict.recorded,
    });
    std.debug.assert(table_line_bytes <= table_line_bytes_max);
}

/// What one server was run on, and what it took.
pub const Served = struct {
    /// Its file's name in the bench's directory. Borrowed: the caller keeps
    /// it alive while the report is used.
    file_name: []const u8,
    file_bytes: u64,
    start_up_microseconds: u64,
    /// Its peak memory, read when it stopped.
    memory_bytes_peak: u64,

    fn start_up_verdict(served: *const Served) targets.Verdict {
        std.debug.assert(served.start_up_microseconds >= 1);
        std.debug.assert(targets.start_up_microseconds_max >= 1);
        return targets.verdict_measured(.{
            .measured = served.start_up_microseconds,
            .target = targets.start_up_microseconds_max,
        });
    }

    fn memory_verdict(served: *const Served) targets.Verdict {
        std.debug.assert(served.memory_bytes_peak >= 1);
        std.debug.assert(targets.memory_bytes_max >= 1);
        return targets.verdict_measured(.{
            .measured = served.memory_bytes_peak,
            .target = targets.memory_bytes_max,
        });
    }

    /// Its line of the report, as the `name` server.
    fn write(served: *const Served, writer: *std.Io.Writer, name: []const u8) !void {
        std.debug.assert(name.len >= 1);
        std.debug.assert(served.file_name.len >= 1);
        var size_buffer: [decimal_bytes_max]u8 = undefined;
        var start_up_buffer: [decimal_bytes_max]u8 = undefined;
        var start_up_target_buffer: [decimal_bytes_max]u8 = undefined;
        var memory_buffer: [decimal_bytes_max]u8 = undefined;
        var memory_target_buffer: [decimal_bytes_max]u8 = undefined;
        const microseconds_per_second: u64 = std.time.us_per_s;
        try writer.print(served_format, .{
            name,
            served.file_name,
            decimal_print(&size_buffer, .{
                .value = served.file_bytes,
                .unit = bytes_per_mebibyte,
            }, 1),
            decimal_print(&start_up_buffer, .{
                .value = served.start_up_microseconds,
                .unit = microseconds_per_second,
            }, 3),
            decimal_print(
                &start_up_target_buffer,
                .{ .value = targets.start_up_microseconds_max, .unit = microseconds_per_second },
                0,
            ),
            served.start_up_verdict(),
            decimal_print(&memory_buffer, .{
                .value = served.memory_bytes_peak,
                .unit = bytes_per_mebibyte,
            }, 1),
            decimal_print(
                &memory_target_buffer,
                .{ .value = targets.memory_bytes_max, .unit = bytes_per_mebibyte },
                0,
            ),
            served.memory_verdict(),
        });
    }
};

/// A value and the unit it is printed in.
const Decimal = struct { value: u64, unit: u64 };

const Report = @This();

/// `operation`'s verdict: missed when any send of it failed, else its times
/// against its target.
pub fn operation_verdict(report: *const Report, operation: targets.Operation) targets.Verdict {
    const failure_count = report.records.failure_counts.get(operation);
    if (failure_count >= 1) return .missed;
    const histogram = report.records.histograms.getPtrConst(operation);
    const verdict = operation.verdict(histogram);
    std.debug.assert(failure_count == 0);
    if (verdict == .met) std.debug.assert(histogram.total_count >= 1);
    return verdict;
}

/// Whether the run met every target: the one-level case ran, no operation
/// missed, and each server started and stayed within its memory target.
pub fn passed(report: *const Report) bool {
    std.debug.assert(report.board_server.start_up_microseconds >= 1);
    const one_level_server = report.one_level_server orelse return false;
    std.debug.assert(one_level_server.start_up_microseconds >= 1);
    for (std.enums.values(targets.Operation)) |operation| {
        if (report.operation_verdict(operation) == .missed) return false;
    }
    for ([_]*const Served{ &report.board_server, &one_level_server }) |served| {
        if (served.start_up_verdict() == .missed) return false;
        if (served.memory_verdict() == .missed) return false;
    }
    return true;
}

/// Writes the whole report to `writer`.
pub fn write(report: *const Report, writer: *std.Io.Writer) !void {
    if (report.one_level_server) |one_level_server| {
        std.debug.assert(!std.mem.eql(
            u8,
            report.board_server.file_name,
            one_level_server.file_name,
        ));
    }
    try writer.writeAll(table_head);
    for (std.enums.values(targets.Operation)) |operation| {
        try report.write_operation(writer, operation);
    }
    try writer.writeAll("\n");
    try report.board_server.write(writer, "board");
    if (report.one_level_server) |*one_level_server| {
        try one_level_server.write(writer, "one-level");
    } else {
        // The case may have stopped part-way, after some of its rows, or
        // only in the server's stop: it did not always fail to run.
        try writer.writeAll("one-level server: stopped on an error (see the log)\n");
    }
    const changed_count = report.records.changed_count;
    try writer.print("Sends held up by their own previous answer: {d}.\n", .{
        report.records.held_up_count,
    });
    try writer.print("Sends that may have changed the board's size: {d}", .{changed_count});
    if (changed_count >= 1) {
        try writer.writeAll(", so the next run may build a new file (it does when the" ++
            " totals changed)");
    }
    try writer.writeAll(".\n");
    try writer.writeAll("The re-read (re_read) runs during the load run, so the load's times" ++
        " include its requests.\nIt joins the costliest level and sidebar re-reads, so it is an" ++
        " upper bound on a page's re-read.\n");
    const result = if (report.passed()) "passed" else "missed";
    try writer.print("Result: {s}\n", .{result});
}

fn write_operation(
    report: *const Report,
    writer: *std.Io.Writer,
    operation: targets.Operation,
) !void {
    const histogram = report.records.histograms.getPtrConst(operation);
    var p50_buffer: [decimal_bytes_max]u8 = undefined;
    var p99_buffer: [decimal_bytes_max]u8 = undefined;
    var duration_microseconds_max_buffer: [decimal_bytes_max]u8 = undefined;
    var target_buffer: [decimal_bytes_max]u8 = undefined;
    if (histogram.total_count == 0) std.debug.assert(histogram.percentile(50) == null);
    try writer.print(table_line_format, .{
        @tagName(operation),
        histogram.total_count,
        milliseconds_or_dash(&p50_buffer, histogram.percentile(50)),
        milliseconds_or_dash(&p99_buffer, histogram.percentile(99)),
        milliseconds_or_dash(&duration_microseconds_max_buffer, histogram.duration_max()),
        milliseconds_or_dash(&target_buffer, operation.target_microseconds()),
        report.records.failure_counts.get(operation),
        report.operation_verdict(operation),
    });
}

/// `microseconds` in milliseconds to 0.01 ms, rounded down, or "-" for none.
fn milliseconds_or_dash(buffer: *[decimal_bytes_max]u8, microseconds: ?u32) []const u8 {
    const value = microseconds orelse return "-";
    const text = decimal_print(buffer, .{ .value = value, .unit = std.time.us_per_ms }, 2);
    std.debug.assert(text.len >= "0.00".len);
    return text;
}

/// `decimal.value` in units of `decimal.unit`, with `places` decimal places,
/// rounded down.
fn decimal_print(
    buffer: *[decimal_bytes_max]u8,
    decimal: Decimal,
    comptime places: u8,
) []const u8 {
    comptime std.debug.assert(places <= places_max);
    std.debug.assert(decimal.unit >= 1);
    const scale = comptime std.math.pow(u64, 10, places);
    const whole = @divFloor(decimal.value, decimal.unit);
    // The rest scaled to the places, in u128 so a large unit cannot overflow.
    const rest: u128 = decimal.value % decimal.unit;
    const part: u64 = @intCast(@divFloor(rest * scale, decimal.unit));
    std.debug.assert(part < scale);
    // A u64 and its places fit the buffer (`decimal_bytes_max`).
    if (places == 0) return std.fmt.bufPrint(buffer, "{d}", .{whole}) catch unreachable;
    const format = std.fmt.comptimePrint("{{d}}.{{d:0>{d}}}", .{places});
    return std.fmt.bufPrint(buffer, format, .{ whole, part }) catch unreachable;
}

// Known records, worked by hand. Level reads of 1, 2 and 3 ms: p50 by
// nearest rank is the 2nd (2 ms), p99 the 3rd (3 ms), met. One move to the
// top of 6 ms: missed. One rename of 1 ms, under its target, with one
// failure: missed. One comment add that failed and no time: missed. One
// re-read of 50 ms: recorded. Two sends may have changed the board. The
// one-level server started in 1.5 s and used 300 MiB: both missed. So the
// run missed.
test "a report from known records" {
    const records = try std.testing.allocator.create(load.Records);
    defer std.testing.allocator.destroy(records);
    records.* = .{};
    const level_reads = records.histograms.getPtr(.level_read);
    for ([_]u32{ 1_000, 2_000, 3_000 }) |duration_microseconds| {
        level_reads.record(duration_microseconds);
    }
    records.histograms.getPtr(.move_first).record(6_000);
    records.histograms.getPtr(.rename).record(1_000);
    records.failure_counts.set(.rename, 1);
    records.failure_counts.set(.comment_add, 1);
    records.histograms.getPtr(.re_read).record(50_000);
    records.changed_count = 2;
    records.held_up_count = 3;
    const report: Report = .{
        .records = records,
        .board_server = .{
            .file_name = "board.db",
            .file_bytes = 10 * bytes_per_mebibyte,
            .start_up_microseconds = 312_000,
            .memory_bytes_peak = 100 * bytes_per_mebibyte,
        },
        .one_level_server = .{
            .file_name = "one.db",
            .file_bytes = 5 * bytes_per_mebibyte + @divExact(bytes_per_mebibyte, 2),
            .start_up_microseconds = 1_500_000,
            .memory_bytes_peak = 300 * bytes_per_mebibyte,
        },
    };
    try std.testing.expectEqual(.met, report.operation_verdict(.level_read));
    try std.testing.expectEqual(.missed, report.operation_verdict(.rename));
    try std.testing.expectEqual(.missed, report.operation_verdict(.comment_add));
    try std.testing.expectEqual(.recorded, report.operation_verdict(.re_read));
    try std.testing.expect(!report.passed());

    var buffer: [text_bytes_max]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write(&writer);
    const text = writer.buffered();
    const lines = [_][]const u8{
        "Operation                Count   p50 ms   p99 ms   Max ms Target ms Failures  Verdict",
        "level_read                   3     2.00     3.00     3.00     10.00        0  met",
        "move_first                   1     6.00     6.00     6.00      5.00        0  missed",
        "rename                       1     1.00     1.00     1.00      5.00        1  missed",
        "comment_add                  0        -        -        -      5.00        1  missed",
        "re_read                      1    50.00    50.00    50.00         -        0  recorded",
        "board server: board.db, 10.0 MiB; start-up 0.312 s (target 1 s): met; memory 100.0 MiB" ++
            " (target 256 MiB): met",
        "one-level server: one.db, 5.5 MiB; start-up 1.500 s (target 1 s): missed; memory 300.0" ++
            " MiB (target 256 MiB): missed",
        "Sends held up by their own previous answer: 3.",
        "Sends that may have changed the board's size: 2, so the next run may build a new file" ++
            " (it does when the totals changed).",
        "The re-read (re_read) runs during the load run, so the load's times include its requests.",
        "It joins the costliest level and sidebar re-reads, so it is an upper bound on a page's" ++
            " re-read.",
        "Result: missed",
    };
    // Each is a whole line of the report.
    var line_buffer: [256]u8 = undefined;
    for (lines) |line_text| {
        const line = try std.fmt.bufPrint(&line_buffer, "{s}\n", .{line_text});
        if (std.mem.indexOf(u8, text, line) == null) {
            std.debug.print("missing line:\n{s}\nin:\n{s}\n", .{ line, text });
            return error.TestExpectedEqual;
        }
    }
}

// A run where every operation met its target, or has none, and both servers
// met theirs at their limits, passed.
test "a report where everything met passes" {
    const records = try std.testing.allocator.create(load.Records);
    defer std.testing.allocator.destroy(records);
    records.* = .{};
    for (std.enums.values(targets.Operation)) |operation| {
        records.histograms.getPtr(operation).record(10);
    }
    const served: Served = .{
        .file_name = "board.db",
        .file_bytes = 1,
        .start_up_microseconds = targets.start_up_microseconds_max,
        .memory_bytes_peak = targets.memory_bytes_max,
    };
    const report: Report = .{
        .records = records,
        .board_server = served,
        .one_level_server = served,
    };
    try std.testing.expect(report.passed());
}

// The one-level case stopped on an error after the load run, which met
// every target: the load run is still reported, the one-level server's line
// says it stopped on an error, its operations have no times, and the run
// missed.
test "a report without the one-level case missed" {
    const records = try std.testing.allocator.create(load.Records);
    defer std.testing.allocator.destroy(records);
    records.* = .{};
    for (std.enums.values(targets.Operation)) |operation| {
        if (std.mem.startsWith(u8, @tagName(operation), "one_level_")) continue;
        records.histograms.getPtr(operation).record(10);
    }
    const report: Report = .{
        .records = records,
        .board_server = .{
            .file_name = "board.db",
            .file_bytes = 1,
            .start_up_microseconds = targets.start_up_microseconds_max,
            .memory_bytes_peak = targets.memory_bytes_max,
        },
        .one_level_server = null,
    };
    try std.testing.expectEqual(.met, report.operation_verdict(.level_read));
    try std.testing.expectEqual(.missed, report.operation_verdict(.one_level_read));
    try std.testing.expect(!report.passed());

    var buffer: [text_bytes_max]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write(&writer);
    const text = writer.buffered();
    const lines = [_][]const u8{
        "one_level_read               0        -        -        -     10.00        0  missed\n",
        "board server: board.db, 0.0 MiB; start-up 1.000 s (target 1 s): met; memory 256.0" ++
            " MiB (target 256 MiB): met\n",
        "one-level server: stopped on an error (see the log)\n",
        "Result: missed\n",
    };
    for (lines) |line| {
        if (std.mem.indexOf(u8, text, line) == null) {
            std.debug.print("missing line:\n{s}\nin:\n{s}\n", .{ line, text });
            return error.TestExpectedEqual;
        }
    }
}
