//! The schema changes, in order. Each is a numbered SQL file embedded in the
//! binary, so the binary carries its own schema.

const std = @import("std");
const sqlite = @import("sqlite");
const snapshot = @import("snapshot");

/// One schema change: its number, which `user_version` records once it has run,
/// and its SQL.
pub const Migration = struct {
    number: u31,
    sql: [:0]const u8,
};

/// Every migration, in the order they run.
pub const all = [_]Migration{
    .{ .number = 1, .sql = @embedFile("migrations/0001_initial.sql") },
};

comptime {
    // The numbers count up from 1 with no gaps, so `user_version` names one
    // place in this list. A `u31` fits SQLite's `user_version`, a signed 32-bit
    // integer.
    for (all, 1..) |migration, number| {
        std.debug.assert(migration.number == number);
        std.debug.assert(migration.sql.len > 0);
    }
}

/// The most schema objects a snapshot reads; migration 1 makes 9.
const schema_objects_max = 64;

// Runs migration 1 on an empty file, writes out `sqlite_schema` (with
// `sqlite_sequence`, which AUTOINCREMENT makes) and compares it with the file in
// `server/snapshots/`. `zig build test -Dsnapshot=true` rewrites that file.
test "migration 1 makes the schema in the design" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try database.exec(all[0].sql);

    var schema: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer schema.deinit();

    var schema_rows = try database.prepare(
        "SELECT type, name, sql FROM sqlite_schema WHERE sql IS NOT NULL ORDER BY type, name",
    );
    defer schema_rows.finalize();

    for (0..schema_objects_max) |_| {
        if (try schema_rows.step() == .done) break;
        try schema.writer.print("{s} {s}\n{s}\n\n", .{
            schema_rows.column_text(0),
            schema_rows.column_text(1),
            schema_rows.column_text(2),
        });
    } else unreachable; // More objects than `schema_objects_max`: raise it.

    var schema_snapshot = snapshot.Snapshot(std.testing.allocator, @src()).init(std.testing.io);
    defer schema_snapshot.deinit();

    try schema_snapshot.snap(schema.written());
}

test "migration 1 starts the totals at zero" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try database.exec(all[0].sql);
    var totals = try database.prepare("SELECT one, tickets, comments FROM totals");
    defer totals.finalize();

    try std.testing.expectEqual(.row, try totals.step());
    try std.testing.expectEqual(1, totals.column_integer(0));
    try std.testing.expectEqual(0, totals.column_integer(1));
    try std.testing.expectEqual(0, totals.column_integer(2));
    try std.testing.expectEqual(.done, try totals.step());
}

// Each row breaks one rule in the schema, so SQLite must refuse it.
test "migration 1 refuses rows that break its rules" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try database.exec(all[0].sql);
    const columns = "INSERT INTO ticket (parent, depth, stage, rank, name, start_date, " ++
        "due_date, created_at, updated_at) VALUES ";
    try database.exec(columns ++ "(NULL, 1, 0, 'a', 'Login page', NULL, NULL, 't', 't')");
    const refused = [_][:0]const u8{
        columns ++ "(NULL, 0, 0, 'b', 'Too shallow', NULL, NULL, 't', 't')",
        columns ++ "(NULL, 33, 0, 'b', 'Too deep', NULL, NULL, 't', 't')",
        columns ++ "(NULL, 1, 4, 'b', 'No such stage', NULL, NULL, 't', 't')",
        columns ++ "(NULL, 1, 0, 'b', 'Start only', '2026-11-23', NULL, 't', 't')",
        // The same place as the first ticket, at the top level.
        columns ++ "(NULL, 1, 0, 'a', 'Same place', NULL, NULL, 't', 't')",
        "INSERT INTO totals VALUES (2, 0, 0)",
    };
    for (refused) |sql| {
        try std.testing.expectError(error.Constraint, database.exec(sql));
    }
}
