//! The schema changes, in order. Each is a numbered SQL file embedded in the
//! binary, so the binary carries its own schema.

const std = @import("std");
const sqlite = @import("sqlite");
const snapshot = @import("snapshot");
const log = @import("log");
const Diagnostics = @import("Diagnostics.zig");
const testing = @import("testing.zig");
const board = @import("board");

/// One schema change: its number, which `user_version` records once it has run,
/// and its SQL.
pub const Migration = struct {
    number: u31,
    sql: [:0]const u8,
};

/// Every migration, in the order they run.
pub const all = [_]Migration{
    .{ .number = 1, .sql = @embedFile("migrations/0001_initial.sql") },
    .{ .number = 2, .sql = @embedFile("migrations/0002_rekey_count.sql") },
    .{ .number = 3, .sql = @embedFile("migrations/0003_comment_rollup_comment.sql") },
    .{ .number = 4, .sql = @embedFile("migrations/0004_comment_total.sql") },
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

/// The ways a file's schema can be wrong for this binary, besides SQLite's own
/// failures:
/// - `SchemaNewer`: its `user_version` is above this binary's last migration
///   (for example, a newer binary migrated it), so this binary must not write
///   to it;
/// - `SchemaUnknown`: its `user_version` is not one this code writes
///   (negative), or it changed while a migration waited for the lock;
/// - `CopyExists`: the copy made before a migration is already there, from an
///   earlier attempt, and is kept rather than overwritten.
pub const Error = sqlite.Error || error{ SchemaNewer, SchemaUnknown, CopyExists };

/// What follows the file's path in the name of its copy, before the number of
/// the first migration about to run: `board.db.before-2`.
const copy_suffix = ".before-";

/// The statement that records a migration's number, before the number.
const set_version_prefix = "PRAGMA user_version = ";
/// What goes before a migration's number in the words about its failure.
const context_prefix = "migration ";
/// The digits of the largest `u31`, 2147483647.
const version_digits_max = 10;

/// Brings the file to the last migration in `list`: runs, in order, each one
/// with a number above the file's `user_version`. Each runs in its own
/// transaction with the new `user_version`, so a file is always at one version.
/// A file past the end of `list` is refused and not changed. A file already at
/// a schema version above 0 is first copied beside itself, so a failed migration
/// loses nothing. What the operator needs to know about a failure goes in
/// `diagnostics`.
pub fn migrate(
    writer: *sqlite.Database,
    list: []const Migration,
    diagnostics: *Diagnostics,
) Error!void {
    std.debug.assert(!writer.in_transaction());
    std.debug.assert(list.len > 0);
    const schema_version_before = try schema_version(writer);
    if (schema_version_before > list.len) return error.SchemaNewer;
    if (schema_version_before > 0) {
        if (schema_version_before < list.len) {
            try migrate_copy(writer, schema_version_before + 1, diagnostics);
        } else {
            // Nothing to run, so nothing to copy.
            std.debug.assert(schema_version_before == list.len);
        }
    }
    for (list, 1..) |*migration, number| {
        std.debug.assert(migration.number == number);
        if (migration.number > schema_version_before) {
            try migrate_apply(writer, migration, diagnostics);
        }
    }
    const schema_version_after = try schema_version(writer);
    std.debug.assert(schema_version_after == list.len);
    std.debug.assert(!writer.in_transaction());
}

/// The file's schema version: the number of the last migration run on it, or 0
/// for a new file.
pub fn schema_version(database: *sqlite.Database) (sqlite.Error || error{SchemaUnknown})!u31 {
    var statement = try database.prepare("PRAGMA user_version");
    defer statement.finalize();

    const first = try statement.step();
    std.debug.assert(first == .row);
    // SQLite keeps `user_version` as a signed 32-bit number, so only the sign
    // can put it outside a `u31`. Another program can write any value.
    const number = statement.column_integer(0);
    const second = try statement.step();
    std.debug.assert(second == .done);
    std.debug.assert(number <= std.math.maxInt(u31));
    if (number < 0) return error.SchemaUnknown;
    return @intCast(number);
}

/// Copies the file to `<file>.before-<migration_next>`, where `migration_next`
/// is the first migration about to run. An existing copy is never overwritten:
/// its path goes in `diagnostics` for the operator to move it.
fn migrate_copy(
    writer: *sqlite.Database,
    migration_next: u31,
    diagnostics: *Diagnostics,
) Error!void {
    std.debug.assert(!writer.in_transaction());
    std.debug.assert(migration_next >= 2);
    // Only a file at a schema version above 0 is copied, and a database in
    // memory is never one.
    const path = writer.filename() orelse unreachable;
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_path = std.fmt.bufPrintSentinel(&buffer, "{s}" ++ copy_suffix ++ "{d}", .{
        path,
        migration_next,
    }, 0) catch {
        diagnostics.record("the path is too long for a copy beside it: {s}", .{path});
        return error.CantOpen;
    };

    // `VACUUM INTO` itself refuses a file that is there and not empty. This
    // check is here to name that failure `CopyExists` for the operator, and it
    // also keeps an empty file of that name.
    if (try copy_exists(copy_path, diagnostics)) {
        diagnostics.record("a copy from an earlier migration is in the way: {s}", .{copy_path});
        return error.CopyExists;
    }
    var vacuum = try writer.prepare("VACUUM INTO ?1");
    defer vacuum.finalize();

    try vacuum.bind(1, &.{ .text = copy_path });
    const result = try vacuum.step();
    std.debug.assert(result == .done);
    std.debug.assert(!writer.in_transaction());
}

/// Whether a file is at `copy_path`. SQLite opens a missing file read-only only
/// to fail, so a successful open means one is there. Any other failure is
/// described in `diagnostics`, since it happened on a connection of its own.
fn copy_exists(copy_path: [:0]const u8, diagnostics: *Diagnostics) sqlite.Error!bool {
    std.debug.assert(copy_path.len > 0);
    var earlier = sqlite.Database.open(copy_path, .read_only) catch |open_error| {
        switch (open_error) {
            error.CantOpen => return false,
            else => {
                diagnostics.record("cannot check for an earlier copy at {s}", .{copy_path});
                return open_error;
            },
        }
    };
    earlier.close();
    return true;
}

/// Runs one migration and records its number, together or not at all.
/// SQLite's words about a failure go in `diagnostics` before the rollback, which
/// would replace them.
fn migrate_apply(
    writer: *sqlite.Database,
    migration: *const Migration,
    diagnostics: *Diagnostics,
) Error!void {
    std.debug.assert(!writer.in_transaction());
    std.debug.assert(migration.number >= 1);
    std.debug.assert(migration.sql.len > 0);
    var set_version_buffer: [set_version_prefix.len + version_digits_max + 1]u8 = undefined;
    comptime std.debug.assert(std.math.maxInt(u31) < std.math.pow(u64, 10, version_digits_max));
    const set_version = std.fmt.bufPrintSentinel(
        &set_version_buffer,
        set_version_prefix ++ "{d}",
        .{migration.number},
        0,
    ) catch unreachable; // The buffer holds the prefix, every `u31` and the zero.

    try writer.begin_immediate();
    migrate_apply_locked(writer, migration, set_version) catch |apply_error| {
        var context_buffer: [context_prefix.len + version_digits_max]u8 = undefined;
        const context = std.fmt.bufPrint(&context_buffer, context_prefix ++ "{d}", .{
            migration.number,
        }) catch unreachable; // The buffer holds the prefix and every `u31`.
        // SQLite's words first: the rollback would replace them.
        diagnostics.record_sqlite_failure(writer, apply_error, context);
        // The migration's own failure is the one to report. If the rollback
        // fails as well, the log says so; the caller closes the connection after
        // the error, and closing a connection undoes its open transaction.
        writer.rollback() catch |rollback_error| {
            log.Logger.warn("rollback after migration {d} failed: {t}", .{
                migration.number,
                rollback_error,
            }, @src());
        };
        return apply_error;
    };
    std.debug.assert(!writer.in_transaction());
    const schema_version_after = try schema_version(writer);
    std.debug.assert(schema_version_after == migration.number);
}

/// The part of `migrate_apply` inside its transaction: the check under the
/// lock, the migration, its number and the commit.
fn migrate_apply_locked(
    writer: *sqlite.Database,
    migration: *const Migration,
    set_version: [:0]const u8,
) Error!void {
    std.debug.assert(writer.in_transaction());
    std.debug.assert(migration.number >= 1);
    std.debug.assert(migration.sql.len > 0);
    std.debug.assert(set_version.len > 0);
    // Under the lock, the file must still be one version behind: another
    // process that migrated it first would make this migration run twice.
    const schema_version_locked = try schema_version(writer);
    if (schema_version_locked != migration.number - 1) return error.SchemaUnknown;
    try writer.exec(migration.sql);
    // A migration must not end its own transaction.
    std.debug.assert(writer.in_transaction());
    try writer.exec(set_version);
    try writer.commit();
}

/// The most schema objects a snapshot reads; migration 1 makes 9.
const schema_object_count_max = 64;

// Runs every migration on an empty file, writes out `sqlite_schema` (with
// `sqlite_sequence`, which AUTOINCREMENT makes) and compares it with the file in
// `server/snapshots/`. `zig build test -Dsnapshot=true` rewrites that file.
test "the migrations make the schema in the design" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    for (all) |migration| try database.exec(migration.sql);

    var schema: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer schema.deinit();

    var schema_rows = try database.prepare(
        "SELECT type, name, sql FROM sqlite_schema WHERE sql IS NOT NULL ORDER BY type, name",
    );
    defer schema_rows.finalize();

    for (0..schema_object_count_max) |_| {
        if (try schema_rows.step() == .done) break;
        try schema.writer.print("{s} {s}\n{s}\n\n", .{
            schema_rows.column_text(0),
            schema_rows.column_text(1),
            schema_rows.column_text(2),
        });
    } else unreachable; // More objects than `schema_object_count_max`: raise it.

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
    // The deepest a ticket may be is allowed.
    try database.exec(columns ++ std.fmt.comptimePrint(
        "(NULL, {d}, 0, 'z', 'Deepest', NULL, NULL, 't', 't')",
        .{board.limits.depth_max},
    ));
    const refused = [_][:0]const u8{
        columns ++ "(NULL, 0, 0, 'b', 'Too shallow', NULL, NULL, 't', 't')",
        columns ++ std.fmt.comptimePrint(
            "(NULL, {d}, 0, 'b', 'Too deep', NULL, NULL, 't', 't')",
            .{board.limits.depth_max + 1},
        ),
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

/// Two small migrations for the tests of `migrate`, standing in for real ones.
const test_list = [_]Migration{
    .{ .number = 1, .sql = "CREATE TABLE first (value INTEGER);" },
    .{ .number = 2, .sql = "CREATE TABLE second (value INTEGER);" },
};

test "a new file is migrated to the last version" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, &all, &diagnostics);
    try std.testing.expectEqual(all.len, try schema_version(&database));
}

test "a second run on a migrated file changes nothing" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, test_list[0..1], &diagnostics);
    // Running migration 1 again would fail: its table already exists.
    try migrate(&database, test_list[0..1], &diagnostics);
    try std.testing.expectEqual(1, try schema_version(&database));
    // With nothing to run there is nothing to copy.
    var copy_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_path = sqlite.testing.temporary_path(&copy_buffer, &directory, "board.db.before-2");
    try std.testing.expectError(error.CantOpen, sqlite.Database.open(copy_path, .read_only));
}

test "a file with a negative version is refused" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try database.exec("PRAGMA user_version = -1");
    try std.testing.expectError(error.SchemaUnknown, migrate(&database, &test_list, &diagnostics));
}

test "a file at version 1 is migrated to version 2" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, test_list[0..1], &diagnostics);
    try migrate(&database, &test_list, &diagnostics);
    try std.testing.expectEqual(2, try schema_version(&database));
    try database.exec("INSERT INTO second VALUES (7)");
}

// A board made before migration 4: TL-1, TL-2 under it, TL-3 under TL-2, and
// TL-4 under TL-1, with a comment on TL-1 and one on TL-3, each rolled up its
// trail. Migration 4 counts, for each ticket, the comments on it and below
// it: 2, 1, 1, and 0 for TL-4, which has none (not null).
test "migration 4 fills each ticket's comment total from the roll-up" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    // A file, not memory: a file with data is copied before it is migrated.
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    const version_before = 3;
    try migrate(&database, all[0..version_before], &diagnostics);
    try database.exec(
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\VALUES (1, NULL, 1, 0, 'V', 'Login', 't', 't'), (2, 1, 2, 0, 'V', 'Form', 't', 't'),
        \\  (3, 2, 3, 0, 'V', 'Field', 't', 't'), (4, 1, 2, 0, 'W', 'Notes', 't', 't');
        \\INSERT INTO comment (number, ticket, text, at)
        \\VALUES (1, 1, 'On top', '2026-11-23T10:00:00.000Z'),
        \\  (2, 3, 'Deep', '2026-11-23T10:00:00.000Z');
        \\INSERT INTO comment_rollup (ancestor, comment) VALUES (1, 1), (3, 2), (2, 2), (1, 2);
    );
    try migrate(&database, &all, &diagnostics);
    try std.testing.expectEqual(all.len, try schema_version(&database));

    var rows = try database.prepare("SELECT number, comment_total FROM ticket ORDER BY number");
    defer rows.finalize();
    const Expected = struct { number: i64, comment_total: i64 };
    const totals = [_]Expected{
        .{ .number = 1, .comment_total = 2 },
        .{ .number = 2, .comment_total = 1 },
        .{ .number = 3, .comment_total = 1 },
        .{ .number = 4, .comment_total = 0 },
    };
    for (totals) |expected| {
        try std.testing.expectEqual(.row, try rows.step());
        try std.testing.expectEqual(expected.number, rows.column_integer(0));
        try std.testing.expectEqual(expected.comment_total, rows.column_integer(1));
    }
    try std.testing.expectEqual(.done, try rows.step());
    // A total below zero is refused.
    const below_zero = "UPDATE ticket SET comment_total = -1 WHERE number = 4";
    try std.testing.expectError(error.Constraint, database.exec(below_zero));
}

test "a migration that fails leaves the file at its old version" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    const failing = [_]Migration{
        test_list[0],
        .{ .number = 2, .sql = "CREATE TABLE second (value INTEGER); CREATE TABLE;" },
    };
    try migrate(&database, failing[0..1], &diagnostics);
    try std.testing.expectError(error.Other, migrate(&database, &failing, &diagnostics));
    // SQLite's words reach the operator, though the rollback came after them.
    const recorded = diagnostics.text().?;
    try std.testing.expect(std.mem.startsWith(u8, recorded, "migration 2: "));
    try std.testing.expect(std.mem.indexOf(u8, recorded, "syntax error") != null);
    try std.testing.expectEqual(1, try schema_version(&database));
    // The statement before the failing one was undone with it.
    try std.testing.expectError(error.Other, database.exec("INSERT INTO second VALUES (7)"));
}

test "a file from a newer binary is refused and left as it is" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, &test_list, &diagnostics);
    // An older binary knows only migration 1.
    const refused = migrate(&database, test_list[0..1], &diagnostics);
    try std.testing.expectError(error.SchemaNewer, refused);
    try std.testing.expectEqual(2, try schema_version(&database));
    try database.exec("INSERT INTO second VALUES (7)");
}

test "a file with data is copied before it is migrated" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, test_list[0..1], &diagnostics);
    try migrate(&database, &test_list, &diagnostics);

    try std.testing.expectEqual(2, try schema_version(&database));
    var copy_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_path = sqlite.testing.temporary_path(&copy_buffer, &directory, "board.db.before-2");
    var copy = try sqlite.Database.open(copy_path, .read_only);
    defer copy.close();

    try std.testing.expectEqual(1, try schema_version(&copy));
}

test "a new file gets no copy" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, &test_list, &diagnostics);

    var copy_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_path = sqlite.testing.temporary_path(&copy_buffer, &directory, "board.db.before-1");
    try std.testing.expectError(error.CantOpen, sqlite.Database.open(copy_path, .read_only));
}

test "an existing copy stops the migration" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, test_list[0..1], &diagnostics);
    var copy_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_path = sqlite.testing.temporary_path(&copy_buffer, &directory, "board.db.before-2");
    {
        var earlier = try sqlite.Database.open(copy_path, .read_write_create);
        defer earlier.close();

        try earlier.exec("CREATE TABLE kept (value INTEGER)");
    }

    try std.testing.expectError(error.CopyExists, migrate(&database, &test_list, &diagnostics));
    // The operator is told which file to move.
    try std.testing.expect(std.mem.endsWith(u8, diagnostics.text().?, "board.db.before-2"));
    try std.testing.expectEqual(1, try schema_version(&database));
    // The earlier copy is kept as it was.
    var earlier = try sqlite.Database.open(copy_path, .read_only);
    defer earlier.close();

    try earlier.exec("SELECT * FROM kept");
}

// Looks for the exact CHECK text built from `board.limits.depth_max`, so a
// change to either the limit or the CHECK's wording fails here.
test "migration 1's nesting check is the board's depth limit" {
    const check = std.fmt.comptimePrint(
        "CHECK (depth BETWEEN 1 AND {d})",
        .{board.limits.depth_max},
    );
    try std.testing.expect(std.mem.indexOf(u8, all[0].sql, check) != null);
}

// Looks for the stage CHECK built from `board.Stage`'s numbers, as the depth
// test does for the depth limit.
test "migration 1's stage check covers exactly the board's stages" {
    const stages = comptime std.enums.values(board.Stage);
    const check = comptime std.fmt.comptimePrint("CHECK (stage BETWEEN {d} AND {d})", .{
        stages[0].number(),
        stages[stages.len - 1].number(),
    });
    try std.testing.expect(std.mem.indexOf(u8, all[0].sql, check) != null);
}

// A board at version 2 with a comment rolled up to two tickets is migrated.
// The rows last, and deleting the comment then finds its roll-up rows through
// the new index, not a scan, while the cascade still removes them.
test "the comment index lets a removed comment's roll-up rows go without a scan" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    // A file, not memory: a board at a version above 0 is copied before it is
    // migrated.
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    const version_before = 2;
    try migrate(&database, all[0..version_before], &diagnostics);
    try database.exec("PRAGMA foreign_keys = ON");
    try database.exec(
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\VALUES (1, NULL, 1, 0, 'V', 'Login', 't', 't'), (2, 1, 2, 0, 'V', 'Form', 't', 't');
        \\INSERT INTO comment (number, ticket, text, at) VALUES (1, 2, 'Looks good', 't');
        \\INSERT INTO comment_rollup (ancestor, comment) VALUES (1, 1), (2, 1);
    );

    try migrate(&database, &all, &diagnostics);
    try std.testing.expectEqual(all.len, try schema_version(&database));
    try std.testing.expectEqual(2, try test_rollup_row_count(&database));

    const delete = "DELETE FROM comment WHERE number = 1";
    try std.testing.expectEqual(0, try testing.plan_scan_count(&database, delete));
    try std.testing.expect(try testing.plan_names(&database, delete, "comment_rollup_comment"));
    try database.exec(delete);
    try std.testing.expectEqual(0, try test_rollup_row_count(&database));
}

/// How many roll-up rows `database` holds, for a test.
fn test_rollup_row_count(database: *sqlite.Database) !i64 {
    var rows = try database.prepare("SELECT count(*) FROM comment_rollup");
    defer rows.finalize();

    try std.testing.expectEqual(.row, try rows.step());
    const count = rows.column_integer(0);
    try std.testing.expectEqual(.done, try rows.step());
    return count;
}
