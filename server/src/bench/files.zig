//! The bench's boards as files kept in its directory: each is built once,
//! named by what it holds, and reused by later runs while it is whole.

const std = @import("std");
const limits = @import("board").limits;
const Stage = @import("board").Stage;
const sqlite = @import("sqlite");
const store = @import("store");
const Shape = @import("Shape.zig");
const seed = @import("seed.zig");

/// What `ensure` did.
pub const Ensured = union(enum) {
    /// The file held the whole board, so it was reused.
    kept,
    /// The file was built.
    built,
    /// The disk has too little room to build it; nothing was built. The
    /// caller says how much is needed.
    no_room: Room,
};

/// Makes sure the file at `path` holds all of `board`. A kept file is
/// reused. Anything else there is deleted; then, if the disk has room, the
/// board is built and spot-checked.
pub fn ensure(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: [:0]const u8,
    board: *const Board,
) !Ensured {
    std.debug.assert(path.len >= 1);
    if (try kept(path, board)) return .kept;
    // Deleted first, so a seed that stopped part-way frees its room.
    try ensure_file_delete(io, path);
    const room: Room = .{
        .bytes_free = try bytes_free_read(allocator, io, std.fs.path.dirname(path) orelse "."),
        .bytes_needed = board.bytes_needed(),
    };
    if (!room.fits()) return .{ .no_room = room };
    switch (board.*) {
        .shape => |*shape| {
            const tallies = try allocator.alloc(seed.Tally, shape.ticket_count);
            defer allocator.free(tallies);
            try seed.write(path, shape, tallies);
            try spot_check(path, board, tallies[0]);
        },
        .one_level => |sub_ticket_count| {
            try seed.write_one_level(path, sub_ticket_count);
            var tally: seed.Tally = .initFill(0);
            tally.set(.backlog, sub_ticket_count);
            try spot_check(path, board, tally);
        },
    }
    return .built;
}

/// What a kept file holds.
pub const Board = union(enum) {
    /// A `Shape`'s board, as `seed.write` makes it.
    shape: Shape,
    /// TL-1 and this many sub-tickets, as `seed.write_one_level` makes it.
    one_level: u32,

    /// Writes the name of the file that holds `board` into `buffer`: the
    /// schema version and every size the seed takes.
    pub fn name(board: *const Board, buffer: *[name_bytes_max]u8) []const u8 {
        // The longest name fits (comptime below).
        const written = switch (board.*) {
            .shape => |*shape| std.fmt.bufPrint(buffer, shape_name_format, .{
                schema_version,
                shape.ticket_count,
                shape.level_count,
                shape.children_per_parent,
                shape.comments_per_ticket,
            }) catch unreachable,
            .one_level => |sub_ticket_count| std.fmt.bufPrint(buffer, one_level_name_format, .{
                schema_version,
                sub_ticket_count,
            }) catch unreachable,
        };
        std.debug.assert(written.len >= 1);
        return written;
    }

    /// The disk space a build needs: the file, a quarter more for the
    /// write-ahead log and the estimate's error, and the search index twice
    /// more for the seed's FTS5 `optimize`. Optimize writes the whole merged
    /// index in one transaction, so the WAL holds all of it until the
    /// checkpoint. The checkpoint then writes it into the file, which grows by
    /// as much: the old segments become free pages, and the file keeps them.
    fn bytes_needed(board: *const Board) u64 {
        const file_bytes = board.file_bytes_estimated();
        const margin_bytes = std.math.divCeil(u64, file_bytes, 4) catch unreachable; // Not 0.
        const search_bytes = board.search_bytes_estimated();
        std.debug.assert(search_bytes < file_bytes);
        return file_bytes + margin_bytes + 2 * search_bytes;
    }

    /// The file's estimated bytes, the search index's included.
    fn file_bytes_estimated(board: *const Board) u64 {
        const bytes: u64 = switch (board.*) {
            .shape => |*shape| @as(u64, shape.ticket_count) * ticket_bytes +
                @as(u64, shape.comment_count()) * comment_bytes +
                shape.rollup_row_count() * rollup_row_bytes,
            .one_level => |sub_ticket_count| @as(u64, sub_ticket_count + 1) * ticket_bytes,
        };
        std.debug.assert(bytes >= ticket_bytes);
        return bytes;
    }

    /// The search index's estimated bytes: one row for each ticket and comment.
    fn search_bytes_estimated(board: *const Board) u64 {
        const row_count = @as(u64, board.ticket_count()) + board.comment_count();
        std.debug.assert(row_count >= 1);
        return row_count * search_row_bytes;
    }

    /// The tickets on the board.
    fn ticket_count(board: *const Board) u32 {
        const count = switch (board.*) {
            .shape => |*shape| shape.ticket_count,
            .one_level => |sub_ticket_count| sub_ticket_count + 1,
        };
        std.debug.assert(count <= limits.ticket_count_max);
        return count;
    }

    /// The comments on the board.
    fn comment_count(board: *const Board) u32 {
        const count = switch (board.*) {
            .shape => |*shape| shape.comment_count(),
            .one_level => 0,
        };
        std.debug.assert(count <= limits.comment_count_max);
        return count;
    }

    /// The comments on each ticket: the same on every ticket of a board.
    fn comments_per_ticket(board: *const Board) u32 {
        const count: u32 = switch (board.*) {
            .shape => |*shape| shape.comments_per_ticket,
            .one_level => 0,
        };
        std.debug.assert(count <= limits.ticket_comment_count_max);
        return count;
    }

    /// The tickets in the top level's `stage` column. The one-level board's
    /// one top ticket, TL-1, is in its Backlog.
    fn top_column_count(board: *const Board, stage: Stage) u32 {
        const count: u32 = switch (board.*) {
            .shape => |*shape| shape.column_ticket_count(null, stage),
            .one_level => if (stage == .backlog) 1 else 0,
        };
        std.debug.assert(count <= board.ticket_count());
        return count;
    }
};

/// The disk's free space against what a build needs.
pub const Room = struct {
    bytes_free: u64,
    bytes_needed: u64,

    fn fits(room: *const Room) bool {
        std.debug.assert(room.bytes_needed >= 1);
        return room.bytes_free >= room.bytes_needed;
    }
};

/// The longest file name `Board.name` writes.
pub const name_bytes_max: u32 = 64;

/// A file's name in a directory, named, so the two cannot be swapped.
pub const PathParts = struct { directory: []const u8, name: []const u8 };

/// The parts joined as a path, with its end zero for SQLite.
pub fn path_join(buffer: *[std.Io.Dir.max_path_bytes]u8, parts: PathParts) ![:0]const u8 {
    std.debug.assert(parts.directory.len >= 1);
    std.debug.assert(parts.name.len >= 1);
    const text = try std.fmt.bufPrint(buffer, "{s}/{s}\x00", .{ parts.directory, parts.name });
    std.debug.assert(text[text.len - 1] == 0);
    return text[0 .. text.len - 1 :0];
}

/// The schema version a file is built at: the store's newest migration. A
/// new migration gives new names, so no run reuses a file built before it.
const schema_version: u32 = store.migrations.all.len;

const shape_name_format = "board-v{d}-t{d}-l{d}-p{d}-c{d}.db";
const one_level_name_format = "one-level-v{d}-t{d}.db";

comptime {
    // The longest name: every size at its type's largest.
    const u32_max = std.math.maxInt(u32);
    const longest = std.fmt.comptimePrint(shape_name_format, .{
        schema_version, u32_max, std.math.maxInt(u8), u32_max, u32_max,
    });
    std.debug.assert(longest.len <= name_bytes_max);
    std.debug.assert(std.fmt.comptimePrint(one_level_name_format, .{
        schema_version,
        u32_max,
    }).len <= name_bytes_max);
}

/// The bytes a ticket and a comment each take in the search index, rounded up
/// from the full board's 11 million rows, migrated: 3.3 GB (decimal units here
/// and below).
const search_row_bytes: u64 = 300;
/// The bytes a ticket, a comment and a roll-up row take in the file, with
/// their indexes, the search index's included, rounded up from a seeded file
/// of 8,192 tickets (8.9 MB before the search index, 15.6 MB with it; the test
/// below checks the estimate against it). The full board comes to about
/// 10.9 GB with the margin, and 17.5 GB with the room for `optimize`.
const ticket_bytes: u64 = 200 + search_row_bytes;
const comment_bytes: u64 = 130 + search_row_bytes;
const rollup_row_bytes: u64 = 24;

/// The bytes free for a new file in `directory`, as `df -Pk` gives them: the
/// POSIX form, the same on macOS and Linux, in KiB. The standard library has
/// no binding for the disk's free space.
pub fn bytes_free_read(
    allocator: std.mem.Allocator,
    io: std.Io,
    directory: []const u8,
) !u64 {
    std.debug.assert(directory.len >= 1);
    const result = try std.process.run(allocator, io, .{
        .argv = &.{ "df", "-Pk", directory },
        .stdout_limit = .limited(4096),
        .stderr_limit = .limited(4096),
        .cwd = .inherit,
        .environ_map = null,
        .expand_arg0 = .no_expand,
        .timeout = .none,
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    if (!result.term.success()) return error.DiskFreeUnknown;
    return bytes_free_read_parse(result.stdout) orelse error.DiskFreeUnknown;
}

/// The free bytes in `df -Pk`'s output: the fourth field of its second line,
/// in KiB. The fields are read from the left, so a mount point with spaces
/// is no matter. Null for any other output.
fn bytes_free_read_parse(output: []const u8) ?u64 {
    var lines = std.mem.tokenizeScalar(u8, output, '\n');
    _ = lines.next() orelse return null; // The header.
    const line = lines.next() orelse return null;
    var fields = std.mem.tokenizeScalar(u8, line, ' ');
    for (0..3) |_| _ = fields.next() orelse return null;
    const kib_free = std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch {
        return null;
    };
    const bytes_free = std.math.mul(u64, kib_free, 1024) catch return null;
    std.debug.assert(bytes_free % 1024 == 0);
    return bytes_free;
}

/// Whether the file at `path` holds all of `board`: only a finished seed
/// writes the totals, so totals that match mean the seed ended. A file at
/// another page size than the store's is not kept: the server would rebuild
/// it when it starts, which on a full board takes longer than the bench
/// waits for a start.
fn kept(path: [:0]const u8, board: *const Board) !bool {
    std.debug.assert(path.len >= 1);
    var database = sqlite.Database.open(path, .read_only) catch |open_error| switch (open_error) {
        error.CantOpen => return false, // No file.
        else => return open_error,
    };
    defer database.close();

    if (try store.migrations.page_bytes_read(&database) != store.settings.page_bytes) return false;
    // A file with no totals table (not a board) fails to prepare as `Other`;
    // any other failure, such as a busy file, is no reason to delete it.
    var statement = database.prepare("SELECT tickets, comments FROM totals") catch |prepare_error| {
        switch (prepare_error) {
            error.Other => return false,
            else => return prepare_error,
        }
    };
    defer statement.finalize();
    if (try statement.step() != .row) return false;
    if (statement.column_integer(0) != board.ticket_count()) return false;
    if (statement.column_integer(1) != board.comment_count()) return false;
    // A finished seed writes one row. The file comes from outside the code
    // (`--dir`), so more rows are not a bug here: the file is not one the
    // seed made, and is not kept.
    if (try statement.step() != .done) return false;
    return true;
}

/// After a build, checks a few of the kept counts against what `board` says,
/// as the full counts check would read every roll-up row: TL-1's stage
/// totals (`top_tally`) and comment total, the last ticket's comment count,
/// and the top level's column counts. `SpotCheck` names a seed that wrote a
/// wrong count.
fn spot_check(path: [:0]const u8, board: *const Board, top_tally: seed.Tally) !void {
    std.debug.assert(path.len >= 1);
    var database = try sqlite.Database.open(path, .read_only);
    defer database.close();
    const comments_per_ticket = board.comments_per_ticket();
    var below: u64 = 0;
    for (std.enums.values(Stage)) |stage| {
        const count = top_tally.get(stage);
        below += count;
        try spot_check_count(&database, "SELECT coalesce((SELECT count FROM stage_total " ++
            "WHERE ticket = 1 AND stage = ?1), 0)", &.{.{ .integer = stage.number() }}, count);
        const top_count = board.top_column_count(stage);
        try spot_check_count(&database, "SELECT coalesce((SELECT count FROM stage_count " ++
            "WHERE parent = 0 AND stage = ?1), 0)", &.{.{ .integer = stage.number() }}, top_count);
    }
    const total_sql = "SELECT comment_total FROM ticket WHERE number = 1";
    try spot_check_count(&database, total_sql, &.{}, comments_per_ticket * (below + 1));
    const count_sql = "SELECT comment_count FROM ticket WHERE number = ?1";
    const last: sqlite.Statement.Value = .{ .integer = board.ticket_count() };
    try spot_check_count(&database, count_sql, &.{last}, comments_per_ticket);
}

/// `SpotCheck` unless `sql`, with `values`, gives one row whose first column
/// is `expected`.
fn spot_check_count(
    database: *sqlite.Database,
    sql: [:0]const u8,
    values: []const sqlite.Statement.Value,
    expected: u64,
) !void {
    std.debug.assert(sql.len >= 1);
    var statement = try database.prepare(sql);
    defer statement.finalize();
    try statement.bind_all(values);
    if (try statement.step() != .row) return error.SpotCheck;
    if (statement.column_integer(0) != expected) return error.SpotCheck;
}

/// Deletes the file at `path` and its write-ahead log files, those that are
/// there.
fn ensure_file_delete(io: std.Io, path: []const u8) !void {
    std.debug.assert(path.len >= 1);
    const suffixes = [_][]const u8{ "", "-wal", "-shm" };
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    for (suffixes) |suffix| {
        const file_path = try std.fmt.bufPrint(&buffer, "{s}{s}", .{ path, suffix });
        std.Io.Dir.cwd().deleteFile(io, file_path) catch |delete_error| switch (delete_error) {
            error.FileNotFound => {},
            else => return delete_error,
        };
    }
}

// The names, written out: the full board's and the one-level board's.
test "a file's name gives the schema version and the seed's sizes" {
    var buffer: [name_bytes_max]u8 = undefined;
    // The version follows the migrations; the sizes are written out.
    const version = std.fmt.comptimePrint("v{d}", .{schema_version});
    const full: Board = .{ .shape = Shape.full };
    try std.testing.expectEqualStrings(
        "board-" ++ version ++ "-t999680-l32-p50-c10.db",
        full.name(&buffer),
    );
    const one_level: Board = .{ .one_level = seed.one_level_sub_ticket_count_full };
    try std.testing.expectEqualStrings(
        "one-level-" ++ version ++ "-t999999.db",
        one_level.name(&buffer),
    );
}

// A disk one byte short is refused, and one with exactly the room is not.
test "the room check at its edge" {
    const needed = (Board{ .shape = Shape.full }).bytes_needed();
    const short: Room = .{ .bytes_free = needed - 1, .bytes_needed = needed };
    try std.testing.expect(!short.fits());
    const exact: Room = .{ .bytes_free = needed, .bytes_needed = needed };
    try std.testing.expect(exact.fits());
}

// Worked by hand: a one-level board of 3 sub-tickets is 2,000 bytes of file,
// a quarter more (500), and twice its 1,200 bytes of search index, 4,900; the
// full board is 8,757,196,800 bytes, 2,189,299,200 more, and twice
// 3,298,944,000: 17,544,384,000 (about 17.5 GB).
test "the room covers the search index twice for optimize" {
    const one_level: Board = .{ .one_level = 3 };
    try std.testing.expectEqual(4_900, one_level.bytes_needed());
    const full: Board = .{ .shape = Shape.full };
    try std.testing.expectEqual(17_544_384_000, full.bytes_needed());
}

// `df -Pk`'s output on macOS, and what is not it: no second line, a fourth
// field that is not a number, and one too large to give in bytes.
test "the free bytes are read from df's fourth field" {
    const output =
        \\Filesystem     1024-blocks      Used Available Capacity  Mounted on
        \\/dev/disk3s5     971350180 920001234  37748736    97%    /System/Volumes/Data
        \\
    ;
    try std.testing.expectEqual(37_748_736 * 1024, bytes_free_read_parse(output));
    try std.testing.expectEqual(null, bytes_free_read_parse("Filesystem only\n"));
    try std.testing.expectEqual(null, bytes_free_read_parse(""));
    try std.testing.expectEqual(null, bytes_free_read_parse("h\n/dev/d 1 2 lots 9% /\n"));
    try std.testing.expectEqual(
        null,
        bytes_free_read_parse("h\n/dev/d 1 2 18446744073709551615 9% /\n"),
    );
}

// The real disk has some room.
test "the free bytes of a real directory are read" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "x");
    const bytes_free = try bytes_free_read(
        std.testing.allocator,
        std.testing.io,
        std.fs.path.dirname(path).?,
    );
    try std.testing.expect(bytes_free >= 1);
}

// The seam board of the seed's test: built once, then kept, and its file is
// within the room a build needs and more than half the file's estimate. With
// its totals damaged, as a seed that stopped part-way leaves them, it is built
// again. A wrong count is found by the spot check.
test "a board is built, kept, rebuilt when not whole, and spot-checked" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    const board: Board = .{ .shape = .{
        .ticket_count = 8_192,
        .level_count = 32,
        .children_per_parent = 50,
        .comments_per_ticket = 2,
    } };
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    try std.testing.expectEqual(.built, try ensure(allocator, io, path, &board));
    try std.testing.expectEqual(.kept, try ensure(allocator, io, path, &board));
    const stat = try std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = true });
    try std.testing.expect(stat.size <= board.bytes_needed());
    try std.testing.expect(stat.size * 2 > board.file_bytes_estimated());
    {
        var database = try sqlite.Database.open(path, .read_write_create);
        defer database.close();
        try database.exec("UPDATE totals SET tickets = 0");
    }
    try std.testing.expectEqual(.built, try ensure(allocator, io, path, &board));
    {
        var database = try sqlite.Database.open(path, .read_write_create);
        defer database.close();
        try database.exec("UPDATE ticket SET comment_total = 1 WHERE number = 1");
    }
    var top_tally: seed.Tally = .initFill(0);
    top_tally.set(.backlog, 1);
    try std.testing.expectError(error.SpotCheck, spot_check(path, &board, top_tally));
}

// The one-level board is built and spot-checked, and a second run keeps it.
// A file whose totals have a second row, even with the right counts, was not
// made by the seed, so it is not kept; nor is one at another page size than
// the store's, which the server would rebuild as it starts.
test "a one-level board is built, then kept" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&path_buffer, &directory, "board.db");
    const board: Board = .{ .one_level = 3 };
    const allocator = std.testing.allocator;
    try std.testing.expectEqual(.built, try ensure(allocator, std.testing.io, path, &board));
    try std.testing.expectEqual(.kept, try ensure(allocator, std.testing.io, path, &board));
    try store.testing.page_bytes_sqlite_set(path);
    try std.testing.expect(!try kept(path, &board));
    try std.testing.expectEqual(.built, try ensure(allocator, std.testing.io, path, &board));
    {
        var database = try sqlite.Database.open(path, .read_write_create);
        defer database.close();
        try database.exec(
            \\CREATE TABLE totals_copy AS SELECT tickets, comments FROM totals;
            \\DROP TABLE totals;
            \\CREATE TABLE totals AS
            \\  SELECT tickets, comments FROM totals_copy
            \\  UNION ALL SELECT tickets, comments FROM totals_copy;
        );
    }
    try std.testing.expect(!try kept(path, &board));
}
