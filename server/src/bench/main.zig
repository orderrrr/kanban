//! The bench's entry point: reads the arguments, makes sure both boards are
//! kept in `--dir`, runs the load and then the search case on the full
//! board, and the one-level case on the other, each board with its own
//! server, then prints the report, writes it to `--dir`, and exits 1 when a
//! target is missed.

const std = @import("std");
const log = @import("log");
const Arguments = @import("Arguments.zig");
const Client = @import("Client.zig");
const Report = @import("Report.zig");
const ServerProcess = @import("ServerProcess.zig");
const Shape = @import("Shape.zig");
const SlowSends = @import("SlowSends.zig");
const files = @import("files.zig");
const sqlite = @import("sqlite");
const load = @import("load.zig");
const one_level = @import("one_level.zig");
const search = @import("search.zig");
const seed = @import("seed.zig");
const bench_options = @import("bench_options");

/// The argument buffer holds one more than `parse` reads, so that too many
/// arguments still reach it and are refused there with the usage text.
const argument_buffer_count: u32 = Arguments.argument_count_max + 1;
/// The report's file in `--dir`, rewritten by each run.
const report_file_name = "report.txt";
/// The load's slow sends (`SlowSends`), in `--dir`, rewritten by each run.
const slow_sends_file_name = "slow-sends.txt";
/// The buffer the slow sends are written through: 4 KiB, about 80 lines,
/// so a full file of `SlowSends.count_max` lines takes about 50 writes.
const slow_sends_buffer_bytes: u32 = 4 * 1024;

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
    const board_path = try files.path_join(&board_path_buffer, .{
        .directory = given.directory,
        .name = board_name,
    });
    const one_level_path = try files.path_join(&one_level_path_buffer, .{
        .directory = given.directory,
        .name = one_level_name,
    });
    std.debug.assert(!std.mem.eql(u8, board_name, one_level_name));
    if (!try file_ensure(gpa, io, board_path, &board)) return false;
    if (!try file_ensure(gpa, io, one_level_path, &one_level_board)) return false;

    const records = try gpa.create(load.Records);
    defer gpa.destroy(records);
    records.* = .{};
    const load_case: Case = .{ .load = .{
        .shape = &board.shape,
        .duration_seconds = given.duration_seconds,
        .client_count = given.client_count,
    } };
    const board_server = try serve(gpa, io, records, board_path, &load_case);
    // A failed one-level case still leaves the load run to report: it is
    // logged here, and the report says the case stopped on an error and
    // missed. It may have stopped part-way, after some of its rows.
    const one_level_case: Case = .{ .one_level = one_level_board.one_level };
    const one_level_server: ?Report.Served = serve(
        gpa,
        io,
        records,
        one_level_path,
        &one_level_case,
    ) catch |one_level_error| one_level_server: {
        log.Logger.err("one-level case stopped: {t}", .{one_level_error}, @src());
        break :one_level_server null;
    };
    const report: Report = .{
        .records = records,
        .board_server = board_server,
        .one_level_server = one_level_server,
    };
    // The slow sends first: a failed report then leaves no slow sends of an
    // earlier run that look like this one's.
    try slow_sends_write(io, given.directory, &records.slow_sends);
    try report_write(io, given.directory, &report);
    return report.passed();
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

/// One served board's case, with only its own inputs: the load on a shape's
/// board, or the one-level case on the one-level board, which has a fixed
/// length and one client.
const Case = union(enum) {
    load: struct { shape: *const Shape, duration_seconds: u16, client_count: u8 },
    /// How many sub-tickets TL-1 has, as `seed.write_one_level` makes it.
    one_level: u32,
};

/// Serves the board file at `path` and runs `case` on it into `records`.
fn serve(
    gpa: std.mem.Allocator,
    io: std.Io,
    records: *load.Records,
    path: [:0]const u8,
    case: *const Case,
) !Report.Served {
    std.debug.assert(path.len >= 1);
    // A board file, as `files` names it, never the directory or the report.
    std.debug.assert(std.mem.endsWith(u8, path, ".db"));
    var server: ServerProcess = undefined;
    try server.start(io, .{
        .server_path = bench_options.server_path,
        .database_path = path,
    });
    // Only until `stop`, which ends the process itself.
    const file_bytes = file_bytes: {
        errdefer server.abort(io);
        try serve_case_run(gpa, io, records, server.port, case);
        break :file_bytes try file_bytes_read(io, path);
    };
    return served_stop(io, &server, path, file_bytes);
}

/// Runs `case` on the server at `port` into `records`.
fn serve_case_run(
    gpa: std.mem.Allocator,
    io: std.Io,
    records: *load.Records,
    port: u16,
    case: *const Case,
) !void {
    std.debug.assert(port >= 1);

    const answer_buffer = try gpa.create([Client.answer_bytes_max]u8);
    defer gpa.destroy(answer_buffer);

    var client: Client = .{ .port = port, .answer_buffer = answer_buffer };
    switch (case.*) {
        .load => |load_case| {
            std.debug.assert(load_case.shape.ticket_count >= 1);
            const options: load.Options = .{
                .port = port,
                .shape = load_case.shape,
                .duration_seconds = load_case.duration_seconds,
                .client_count = load_case.client_count,
            };
            try load.run(records, gpa, io, &options);
            search.run(records, io, &client, load_case.shape);
        },
        .one_level => |sub_ticket_count| {
            std.debug.assert(sub_ticket_count >= 2);
            try one_level.run(records, io, &client, sub_ticket_count);
        },
    }
}

/// The size in bytes of the board's file at `path`: a built file is never
/// empty.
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

/// Writes the load's slow sends to `slow_sends_file_name` in `directory`,
/// in place of the last run's, through a small buffer: the file grows with
/// the slow sends, up to `SlowSends.count_max` lines.
fn slow_sends_write(io: std.Io, directory: []const u8, slow_sends: *const SlowSends) !void {
    std.debug.assert(directory.len >= 1);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try files.path_join(&path_buffer, .{
        .directory = directory,
        .name = slow_sends_file_name,
    });
    const file = try std.Io.Dir.cwd().createFile(io, path, .{
        .read = false,
        .truncate = true,
        .exclusive = false,
        .lock = .none,
        .lock_nonblocking = false,
        .permissions = .default_file,
        .resolve_beneath = false,
    });
    defer file.close(io);
    var buffer: [slow_sends_buffer_bytes]u8 = undefined;
    var file_writer = file.writer(io, &buffer);
    // A failed write leaves its cause in `file_writer.err`, when the file
    // gave one.
    slow_sends.write(&file_writer.interface) catch return file_writer.err orelse error.WriteFailed;
    file_writer.interface.flush() catch return file_writer.err orelse error.WriteFailed;
    std.debug.assert(file_writer.interface.buffered().len == 0);
    log.Logger.info("{d} slow sends written to {s}, {d} more not kept", .{
        slow_sends.count,
        path,
        slow_sends.dropped_count,
    }, @src());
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
    const path = try files.path_join(&path_buffer, .{
        .directory = directory,
        .name = report_file_name,
    });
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
    const one_level_case: Case = .{ .one_level = 4_000 };
    try seed.write_one_level(path, one_level_case.one_level);
    const records = try std.testing.allocator.create(load.Records);
    defer std.testing.allocator.destroy(records);
    records.* = .{};
    const io = std.testing.io;
    const served = try serve(std.testing.allocator, io, records, path, &one_level_case);
    try std.testing.expect(served.start_up_microseconds >= 1);
    try std.testing.expect(served.start_up_microseconds < 60 * std.time.us_per_s);
    try std.testing.expect(served.memory_bytes_peak >= 1);
    try std.testing.expect(served.file_bytes >= 1);
    try std.testing.expectEqualStrings("board.db", served.file_name);
}
