//! The bench's entry point: reads the arguments, makes sure both boards are
//! kept in `--dir`, runs the load on the full board and the one-level case
//! on the other, each with its own server, then prints the report, writes it
//! to `--dir`, and exits 1 when a target is missed.

const std = @import("std");
const log = @import("log");
const Arguments = @import("Arguments.zig");
const Client = @import("Client.zig");
const Report = @import("Report.zig");
const ServerProcess = @import("ServerProcess.zig");
const Shape = @import("Shape.zig");
const files = @import("files.zig");
const sqlite = @import("sqlite");
const load = @import("load.zig");
const one_level = @import("one_level.zig");
const seed = @import("seed.zig");
const bench_options = @import("bench_options");

/// The argument buffer holds one more than `parse` reads, so that too many
/// arguments still reach it and are refused there with the usage text.
const argument_buffer_count = Arguments.argument_count_max + 1;
/// The report's file in `--dir`, rewritten by each run.
const report_file_name = "report.txt";

comptime {
    std.debug.assert(argument_buffer_count <= std.math.maxInt(u8));
}

/// Reads the arguments after the program's name, then runs the bench.
pub fn main(init: std.process.Init) u8 {
    var iterator = init.minimal.args.iterate();
    defer iterator.deinit();

    // A parent process may start this one with no program name at all; then
    // there is nothing to skip, and `parse` sees no arguments.
    _ = iterator.skip();
    var buffer: [argument_buffer_count][:0]const u8 = undefined;
    var count: u8 = 0;
    while (iterator.next()) |argument| {
        if (count == buffer.len) break;
        buffer[count] = argument;
        count += 1;
    }
    std.debug.assert(count <= buffer.len);
    const given = Arguments.parse(buffer[0..count]) catch {
        log.Logger.err("wrong arguments\n{s}", .{Arguments.usage}, @src());
        return 1;
    };
    std.debug.assert(given.directory.len > 0);
    log.Logger.info("bench in {s}: {d} s, {d} clients", .{
        given.directory, given.duration_seconds, given.client_count,
    }, @src());
    // The bench's one place that ends on an error: it says what failed.
    const passed = run(init.gpa, init.io, &given) catch |run_error| {
        log.Logger.err("bench stopped: {t}", .{run_error}, @src());
        return 1;
    };
    if (passed) return 0;
    return 1;
}

/// Runs the bench, and gives whether every target was met. A file there is
/// no room for is not met.
fn run(gpa: std.mem.Allocator, io: std.Io, given: *const Arguments) !bool {
    std.debug.assert(given.directory.len >= 1);
    // `df` reads the free space of a directory that exists.
    try std.Io.Dir.cwd().createDirPath(io, given.directory);
    const board: files.Board = .{ .shape = Shape.full };
    const one_level_board: files.Board = .{ .one_level = seed.one_level_sub_ticket_count_full };
    var board_path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var one_level_path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var board_name_buffer: [files.name_bytes_max]u8 = undefined;
    var one_level_name_buffer: [files.name_bytes_max]u8 = undefined;
    const board_name = board.name(&board_name_buffer);
    const one_level_name = one_level_board.name(&one_level_name_buffer);
    const board_path = try path_join(&board_path_buffer, .{
        .directory = given.directory,
        .name = board_name,
    });
    const one_level_path = try path_join(&one_level_path_buffer, .{
        .directory = given.directory,
        .name = one_level_name,
    });
    std.debug.assert(!std.mem.eql(u8, board_name, one_level_name));
    if (!try file_ensure(gpa, io, board_path, &board)) return false;
    if (!try file_ensure(gpa, io, one_level_path, &one_level_board)) return false;

    const records = try gpa.create(load.Records);
    defer gpa.destroy(records);
    records.* = .{};
    const board_server = try load_serve(gpa, io, given, records, board_path, &board.shape);
    // A failed one-level case still leaves the load run to report: it is
    // logged here, and the report says the case did not run and missed.
    const one_level_server: ?Report.Served = one_level_serve(
        gpa,
        io,
        records,
        one_level_path,
        one_level_board.one_level,
    ) catch |one_level_error| one_level_server: {
        log.Logger.err("one-level case stopped: {t}", .{one_level_error}, @src());
        break :one_level_server null;
    };
    const report: Report = .{
        .records = records,
        .board_server = board_server,
        .one_level_server = one_level_server,
    };
    try report_write(io, given.directory, &report);
    return report.passed();
}

/// A file's name in a directory, named, so the two cannot be swapped.
const PathParts = struct { directory: []const u8, name: []const u8 };

/// The parts joined as a path, with its end zero for SQLite.
fn path_join(buffer: *[std.Io.Dir.max_path_bytes]u8, parts: PathParts) ![:0]const u8 {
    std.debug.assert(parts.directory.len >= 1);
    std.debug.assert(parts.name.len >= 1);
    const text = try std.fmt.bufPrint(buffer, "{s}/{s}\x00", .{ parts.directory, parts.name });
    std.debug.assert(text[text.len - 1] == 0);
    return text[0 .. text.len - 1 :0];
}

/// Makes sure the file at `path` holds `board`, and whether it does: a disk
/// with too little room is said with the bytes it needs.
fn file_ensure(
    gpa: std.mem.Allocator,
    io: std.Io,
    path: [:0]const u8,
    board: *const files.Board,
) !bool {
    std.debug.assert(path.len >= 1);
    log.Logger.info("ensuring {s}", .{path}, @src());
    switch (try files.ensure(gpa, io, path, board)) {
        .kept => log.Logger.info("kept {s}", .{path}, @src()),
        .built => log.Logger.info("built {s}", .{path}, @src()),
        .no_room => |room| {
            log.Logger.err("no room for {s}: {d} bytes needed, {d} free", .{
                path, room.bytes_needed, room.bytes_free,
            }, @src());
            return false;
        },
    }
    return true;
}

/// Serves the full board and runs the load on it into `records`.
fn load_serve(
    gpa: std.mem.Allocator,
    io: std.Io,
    given: *const Arguments,
    records: *load.Records,
    path: [:0]const u8,
    shape: *const Shape,
) !Report.Served {
    std.debug.assert(path.len >= 1);
    std.debug.assert(shape.ticket_count >= 1);
    var server: ServerProcess = undefined;
    try server.start(io, .{
        .server_path = bench_options.server_path,
        .database_path = path,
    });
    // Only until `stop`, which ends the process itself.
    const file_bytes = file_bytes: {
        errdefer ServerProcess.abort(&server.child, io);
        const options: load.Options = .{
            .port = server.port,
            .shape = shape,
            .duration_seconds = given.duration_seconds,
            .client_count = given.client_count,
        };
        try load.run(records, gpa, io, &options);
        break :file_bytes try file_bytes_read(io, path);
    };
    return served_stop(io, &server, path, file_bytes);
}

/// Serves the one-level board of `sub_ticket_count` sub-tickets at `path`
/// and runs the one-level case on it into `records`.
fn one_level_serve(
    gpa: std.mem.Allocator,
    io: std.Io,
    records: *load.Records,
    path: [:0]const u8,
    sub_ticket_count: u32,
) !Report.Served {
    std.debug.assert(path.len >= 1);
    std.debug.assert(sub_ticket_count >= 2);
    const answer_buffer = try gpa.create([Client.answer_bytes_max]u8);
    defer gpa.destroy(answer_buffer);

    var server: ServerProcess = undefined;
    try server.start(io, .{
        .server_path = bench_options.server_path,
        .database_path = path,
    });
    // Only until `stop`, which ends the process itself.
    const file_bytes = file_bytes: {
        errdefer ServerProcess.abort(&server.child, io);
        var client: Client = .{ .port = server.port, .answer_buffer = answer_buffer };
        try one_level.run(records, io, &client, sub_ticket_count);
        break :file_bytes try file_bytes_read(io, path);
    };
    return served_stop(io, &server, path, file_bytes);
}

fn file_bytes_read(io: std.Io, path: [:0]const u8) !u64 {
    std.debug.assert(path.len >= 1);
    const stat = try std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = true });
    std.debug.assert(stat.size >= 1);
    return stat.size;
}

/// Stops `server` and gives what it was run on, the file at `path`, and
/// what it took. Its start-up time is read first, as `stop` ends the value.
/// The name borrows from `path`.
fn served_stop(
    io: std.Io,
    server: *ServerProcess,
    path: [:0]const u8,
    file_bytes: u64,
) !Report.Served {
    const name = std.fs.path.basename(path);
    std.debug.assert(name.len >= 1);
    const start_up_microseconds = server.start_up_microseconds;
    std.debug.assert(start_up_microseconds >= 1);
    const memory_bytes_peak = try server.stop(io);
    std.debug.assert(memory_bytes_peak >= 1);
    return .{
        .file_name = name,
        .file_bytes = file_bytes,
        .start_up_microseconds = start_up_microseconds,
        .memory_bytes_peak = memory_bytes_peak,
    };
}

/// Prints the report and writes it to `report_file_name` in `directory`.
fn report_write(io: std.Io, directory: []const u8, report: *const Report) !void {
    var buffer: [Report.text_bytes_max]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write(&writer);
    const text = writer.buffered();
    std.debug.assert(text.len >= 1);
    std.debug.assert(text.len <= Report.text_bytes_max);
    try std.Io.File.stdout().writeStreamingAll(io, text);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try path_join(&path_buffer, .{ .directory = directory, .name = report_file_name });
    // Rewritten by each run.
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = path,
        .data = text,
        .flags = .{ .truncate = true },
    });
}

// A one-level board of 4,000 sub-tickets, served and run as `main` does: its
// start-up time is read before the server stops, so it is a real time under
// the start-up wait, and the file's size and the server's memory are
// counted.
test "a served board gives its start-up time, memory and size" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    const sub_ticket_count = 4_000;
    try seed.write_one_level(path, sub_ticket_count);
    const records = try std.testing.allocator.create(load.Records);
    defer std.testing.allocator.destroy(records);
    records.* = .{};
    const io = std.testing.io;
    const served = try one_level_serve(std.testing.allocator, io, records, path, sub_ticket_count);
    try std.testing.expect(served.start_up_microseconds >= 1);
    try std.testing.expect(served.start_up_microseconds < 60 * std.time.us_per_s);
    try std.testing.expect(served.memory_bytes_peak >= 1);
    try std.testing.expect(served.file_bytes >= 1);
    try std.testing.expectEqualStrings("board.db", served.file_name);
}
