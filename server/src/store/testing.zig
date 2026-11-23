//! What the store's tests share: a fixed time, a store on a new file, and
//! text at a limit.

const std = @import("std");
const sqlite = @import("sqlite");
const Store = @import("Store.zig");
const Diagnostics = @import("Diagnostics.zig");
const tickets = @import("tickets.zig");
const Ticket = @import("Ticket.zig");

/// The time the tests make every change at.
pub const now: tickets.Time = "2026-11-23T10:00:00.000Z".*;

/// Opens a store with one reader on a new file in `directory`.
pub fn store_open(store: *Store, directory: *std.testing.TmpDir) !void {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, directory, "board.db");
    var diagnostics: Diagnostics = .{};
    try store.open(path, 1, &diagnostics);
}

/// `piece` written `count` times. It fills a fixed array, so even a
/// description's 4,001 characters build quickly.
pub fn repeated(comptime piece: []const u8, comptime count: u32) *const [piece.len * count]u8 {
    @setEvalBranchQuota(10 * piece.len * count);
    var text: [piece.len * count]u8 = undefined;
    for (0..count) |index| @memcpy(text[index * piece.len ..][0..piece.len], piece);
    const result = text;
    return &result;
}

/// The queries the counts check runs, each giving how many counts disagree
/// with the tickets themselves.
const count_checks = [_][:0]const u8{
    // A column of tickets whose count is missing or wrong.
    \\SELECT count(*) FROM (
    \\  SELECT coalesce(parent, 0) AS parent, stage, count(*) AS tickets
    \\  FROM ticket GROUP BY 1, 2) AS real
    \\LEFT JOIN stage_count USING (parent, stage)
    \\WHERE stage_count.count IS NOT real.tickets
    ,
    // A count row whose column holds another number of tickets.
    \\SELECT count(*) FROM stage_count
    \\WHERE count != (SELECT count(*) FROM ticket
    \\  WHERE coalesce(ticket.parent, 0) = stage_count.parent
    \\    AND ticket.stage = stage_count.stage)
    ,
    // A count row under a parent that is not on the board.
    \\SELECT count(*) FROM stage_count
    \\WHERE parent != 0 AND parent NOT IN (SELECT number FROM ticket)
    ,
    // The board's total, missing or wrong.
    \\SELECT (SELECT tickets FROM totals) IS NOT (SELECT count(*) FROM ticket)
    ,
};

/// How many counts disagree with the tickets: the column counts, the count
/// rows of removed parents, and the board's total. `rekey_count` counts no
/// tickets, so no ticket row says what it should be, and it is not checked.
/// It reads on the writer, so it also sees a test's own open changes. It is
/// the one SQL read of the tests' own: no store read gives the real counts.
pub fn mismatch_count(store: *Store) !u32 {
    var mismatches: u32 = 0;
    for (count_checks) |sql| {
        var check = try store.writer.database.prepare(sql);
        defer check.finalize();

        try std.testing.expectEqual(.row, try check.step());
        mismatches += @intCast(check.column_integer(0));
        try std.testing.expectEqual(.done, try check.step());
    }
    return mismatches;
}

/// Checks that every count agrees with the tickets. Each change test ends
/// with it.
pub fn expect_counts(store: *Store) !void {
    try std.testing.expectEqual(0, try mismatch_count(store));
}

// A sound board has no mismatch; each count changed by SQL is found.
test "the counts check finds every count that disagrees with the tickets" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    try tickets.create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &now, &made);
    try tickets.create(&store, &.{ .parent = 1, .name = "Form", .dates = null }, &now, &made);
    try std.testing.expectEqual(0, try mismatch_count(&store));
    // Each case with the number of checks that find it, so each check has a
    // case that it alone finds.
    const Case = struct { sql: [:0]const u8, mismatches: u32 };
    const damaged = [_]Case{
        // A wrong count on a column with tickets: the first two checks.
        .{ .sql = "UPDATE stage_count SET count = 2 WHERE parent = 0", .mismatches = 2 },
        // A missing count for a column with tickets: the first check alone.
        .{ .sql = "DELETE FROM stage_count WHERE parent = 1", .mismatches = 1 },
        // A count on an empty column: the second check alone.
        .{ .sql = "INSERT INTO stage_count VALUES (0, 3, 1, 0)", .mismatches = 1 },
        // A count row under a parent not on the board: the third check alone.
        .{ .sql = "INSERT INTO stage_count VALUES (9, 0, 0, 0)", .mismatches = 1 },
        // A wrong board total, and a missing one: the fourth check alone.
        .{ .sql = "UPDATE totals SET tickets = 3", .mismatches = 1 },
        .{ .sql = "DELETE FROM totals", .mismatches = 1 },
    };
    for (damaged) |case| {
        try store.writer.database.exec("SAVEPOINT damage");
        try store.writer.database.exec(case.sql);
        try std.testing.expectEqual(case.mismatches, try mismatch_count(&store));
        try store.writer.database.exec("ROLLBACK TO damage");
        try store.writer.database.exec("RELEASE damage");
    }
}
