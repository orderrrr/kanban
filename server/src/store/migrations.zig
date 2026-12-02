//! The schema changes, in order. Each is a numbered SQL file embedded in the
//! binary, so the binary carries its own schema.

const std = @import("std");
const sqlite = @import("sqlite");
const settings = @import("settings.zig");
const snapshot = @import("snapshot");
const log = @import("log");
const Diagnostics = @import("Diagnostics.zig");
const testing = @import("testing.zig");
const board = @import("board");
const lookup = @import("lookup.zig");
const time = @import("time.zig");
const search = @import("search.zig");

/// One schema change: its number, which `user_version` records once it has run,
/// the file its SQL comes from, its SQL, and whether it runs with foreign keys
/// on, as the store's writer has them, or off.
pub const Migration = struct {
    number: u31,
    file: []const u8,
    sql: [:0]const u8,
    foreign_keys: ForeignKeys = .on,
};

/// Whether a migration runs with foreign keys on or off. Off is for a
/// migration that rebuilds a table other tables reference: with them on,
/// dropping the old table deletes its rows first, and the cascades take the
/// rows that reference them. SQLite's way to rebuild such a table turns them
/// off, rebuilds it, and checks every reference before the commit.
pub const ForeignKeys = enum { on, off };

/// Every migration, in the order they run.
pub const all = [_]Migration{
    embedded(1, "0001_initial.sql"),
    embedded(2, "0002_rekey_count.sql"),
    embedded(3, "0003_comment_rollup_comment.sql"),
    embedded(4, "0004_comment_total.sql"),
    embedded(5, "0005_stage_total.sql"),
    embedded(6, "0006_decisions.sql"),
    embedded(7, "0007_ticket_colour.sql"),
    embedded(8, "0008_integer_types.sql"),
    embedded(9, "0009_ticket_search.sql"),
    embedded(10, "0010_ticket_search_triggers.sql"),
    embedded(11, "0011_ticket_search_automerge.sql"),
    embedded_foreign_keys_off(12, "0012_decision_board.sql"),
};

/// The migration `number` with the SQL of `file` in `migrations/`. The file's
/// name starts with the number, so a file put in the wrong place fails to build.
fn embedded(comptime number: u31, comptime file: []const u8) Migration {
    const prefix = std.fmt.comptimePrint("{d:0>4}_", .{number});
    comptime std.debug.assert(std.mem.startsWith(u8, file, prefix));
    comptime std.debug.assert(std.mem.endsWith(u8, file, ".sql"));
    return .{ .number = number, .file = file, .sql = @embedFile("migrations/" ++ file) };
}

/// `embedded`, for a migration that runs with foreign keys off
/// (`ForeignKeys`).
fn embedded_foreign_keys_off(comptime number: u31, comptime file: []const u8) Migration {
    comptime var migration = embedded(number, file);
    comptime std.debug.assert(migration.foreign_keys == .on);
    migration.foreign_keys = .off;
    comptime std.debug.assert(migration.foreign_keys == .off);
    return migration;
}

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
///   (negative), or it changed while a migration waited for the lock, or its
///   migration history is not one this code writes (an object named
///   `schema_migrations`, in any letter case, that is not this server's table
///   or that has a trigger; a row past the version; a missing row; a checksum
///   that is not one; a wrong row count);
/// - `CopyExists`: the copy made before a migration is already there, from an
///   earlier attempt, and is kept rather than overwritten;
/// - `MigrationChanged`: a migration's SQL is not the SQL that ran on the
///   file, so the schema may not be what this binary expects;
/// - `ForeignKeyBroken`: a migration run with foreign keys off left a row
///   that points at a missing row, so it was undone.
pub const Error = sqlite.Error ||
    error{ SchemaNewer, SchemaUnknown, CopyExists, MigrationChanged, ForeignKeyBroken };

/// The history of the migrations run on a file: each one's number, the
/// SHA-256 of its SQL as lower-case hex, and when it ran. The migrator owns
/// it: it is not a migration, and no migration may change it.
const history_create = "CREATE TABLE IF NOT EXISTS schema_migrations" ++ history_columns;
/// The table as SQLite keeps it in `sqlite_schema`, which leaves out `IF NOT
/// EXISTS`. A table of that name with any other text is not this server's.
const history_table = "CREATE TABLE schema_migrations" ++ history_columns;
const history_columns =
    \\ (
    \\  number     INTEGER PRIMARY KEY CHECK (number >= 1),
    \\  checksum   TEXT NOT NULL CHECK (length(checksum) = 64),
    \\  applied_at TEXT NOT NULL
    \\)
;
/// Records a migration that runs now, with the time now, as
/// `Date.toISOString` writes it. A refused row fails the migration with it.
const history_insert =
    \\INSERT INTO schema_migrations (number, checksum, applied_at)
    \\VALUES (?1, ?2, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
;
/// Fills in a migration that ran before the history: a row already there is
/// kept, as it holds when that migration really ran.
const history_fill =
    \\INSERT OR IGNORE INTO schema_migrations (number, checksum, applied_at)
    \\VALUES (?1, ?2, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
;
/// Every object with the history table's name, as SQLite matches names: in
/// any letter case.
const history_definition =
    \\SELECT type, sql FROM sqlite_schema WHERE name = 'schema_migrations' COLLATE NOCASE
;
/// The most objects of the history table's name the check reads: one, and one
/// more to see that there is no second.
const history_objects_max = 2;
/// How many triggers act on the history table. This server makes none.
const history_triggers =
    \\SELECT count(*) FROM sqlite_schema
    \\WHERE type = 'trigger' AND tbl_name = 'schema_migrations' COLLATE NOCASE
;
/// How many migrations the history records.
const history_count = "SELECT count(*) FROM schema_migrations";
/// The checksum the history holds for one migration.
const history_checksum = "SELECT checksum FROM schema_migrations WHERE number = ?1";
/// The largest migration number the history holds.
const history_number_max = "SELECT max(number) FROM schema_migrations";

/// The length of a checksum: SHA-256 as hex.
const checksum_length = std.crypto.hash.sha2.Sha256.digest_length * 2;

comptime {
    // The CHECK in the history table holds this length.
    const check = std.fmt.comptimePrint("CHECK (length(checksum) = {d})", .{checksum_length});
    std.debug.assert(std.mem.indexOf(u8, history_columns, check) != null);
}

/// What follows the file's path in the name of its copy, before the number of
/// the first migration about to run: `board.db.before-2`.
pub const copy_suffix = ".before-";
/// What follows the file's path in the name of its copy before it is rebuilt
/// at `settings.page_bytes`: `board.db.before-pages`.
pub const copy_pages_suffix = ".before-pages";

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
/// a schema version above 0 first has its migration history checked (see
/// `history_check`): a changed migration is refused before anything else.
/// Then it is copied beside itself, so a failed migration loses nothing.
/// What the operator needs to know about a failure goes in
/// `diagnostics`. First it adds the server's SQL functions to `writer`
/// (`search.functions_register`): migration 9 calls them, and the triggers
/// migration 10 makes call them on each write of a ticket or comment.
pub fn migrate(
    writer: *sqlite.Database,
    list: []const Migration,
    diagnostics: *Diagnostics,
) Error!void {
    std.debug.assert(!writer.in_transaction());
    std.debug.assert(list.len > 0);
    try search.functions_register(writer);
    const schema_version_before = try schema_version(writer);
    if (schema_version_before > list.len) return error.SchemaNewer;
    if (schema_version_before > 0) {
        try history_check(writer, list[0..schema_version_before], diagnostics);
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

/// Checks that each migration that ran on the file has the SQL it ran with,
/// before anything else changes, so a changed file stops the server and is
/// named in `diagnostics`. A file migrated before the history gets one first,
/// from `applied`. On a refusal the file is left as it was.
fn history_check(
    writer: *sqlite.Database,
    applied: []const Migration,
    diagnostics: *Diagnostics,
) Error!void {
    std.debug.assert(!writer.in_transaction());
    std.debug.assert(applied.len > 0);

    try writer.begin_immediate();
    // Each failure is recorded first: the rollback would replace SQLite's words.
    // A failed rollback is only logged: the check's error is the one to report,
    // and closing the connection undoes the transaction anyway.
    errdefer if (writer.rollback()) |_| {
        std.debug.assert(!writer.in_transaction());
    } else |rollback_error| {
        log.Logger.warn("rollback after the migration history check failed: {t}", .{
            rollback_error,
        }, @src());
    };

    const rows_filled_late = history_check_locked(
        writer,
        applied,
        diagnostics,
    ) catch |check_error| {
        diagnostics.record_sqlite_failure(writer, check_error, "migration history");
        return check_error;
    };
    std.debug.assert(!writer.in_transaction());
    std.debug.assert(rows_filled_late >= 0);
    // Only a board migrated before the history should need filling: rows that
    // went missing later can no longer show a changed file. Said only once the
    // rows are kept.
    if (rows_filled_late > 0) {
        log.Logger.warn("the migration history lacked {d} rows; they were filled " ++
            "from the current migration files", .{rows_filled_late}, @src());
    }
}

/// The part of `history_check` inside its transaction, up to the commit. A
/// changed migration, or a history that does not match the file's version, is
/// refused with words in `diagnostics`. Gives how many rows it filled into a
/// history that already had rows: 0 for a full one, or for a board migrated
/// before the history.
fn history_check_locked(
    writer: *sqlite.Database,
    applied: []const Migration,
    diagnostics: *Diagnostics,
) Error!i64 {
    std.debug.assert(writer.in_transaction());
    std.debug.assert(applied.len > 0);
    // Under the lock, the file must still be at the version read before it.
    const schema_version_locked = try schema_version(writer);
    if (schema_version_locked == applied.len) {
        // Still at the version read before the lock.
    } else {
        diagnostics.record("the schema version changed from {d} to {d} while the server " ++
            "waited for the lock", .{ applied.len, schema_version_locked });
        return error.SchemaUnknown;
    }
    const existed = try history_check_locked_table(writer, diagnostics);
    try writer.exec(history_create);
    const rows_before = try history_integer(writer, history_count);
    for (applied) |*migration| {
        const checksum_hex = checksum(migration.sql);
        try history_add(writer, history_fill, migration.number, &checksum_hex);

        var stored = try writer.prepare(history_checksum);
        defer stored.finalize();

        try stored.bind(1, &.{ .integer = migration.number });
        // `history_add` keeps a row that is there, or adds one, so a missing
        // row means the file is not as this server left it.
        if (try stored.step() == .done) {
            diagnostics.record("the migration history has no row for migration {d}, " ++
                "and refused one", .{migration.number});
            return error.SchemaUnknown;
        }
        const stored_hex = history_check_locked_stored(&stored) orelse {
            diagnostics.record("the migration history has a checksum that is not " ++
                "SHA-256 hex for migration {d}", .{migration.number});
            return error.SchemaUnknown;
        };
        if (std.mem.eql(u8, stored_hex, &checksum_hex)) {
            // The migration has the SQL it ran with.
        } else {
            diagnostics.record("{s} (migration {d}) has changed since it ran on this file", .{
                migration.file,
                migration.number,
            });
            return error.MigrationChanged;
        }
    }

    std.debug.assert(schema_version_locked == applied.len);
    const rows_after = try history_check_locked_rows(writer, schema_version_locked, diagnostics);
    // With no trigger, the fill only adds rows.
    std.debug.assert(rows_after >= rows_before);
    try writer.commit();
    // A table that was there already, even empty, should have held every row.
    if (existed) return rows_after - rows_before;
    return 0;
}

/// Checks that the history holds one row for each of the `applied_count`
/// migrations that ran, and no other, and gives how many rows it holds.
fn history_check_locked_rows(
    writer: *sqlite.Database,
    applied_count: u31,
    diagnostics: *Diagnostics,
) Error!i64 {
    std.debug.assert(writer.in_transaction());
    std.debug.assert(applied_count > 0);

    const number_max = try history_integer(writer, history_number_max);
    if (number_max <= applied_count) {
        // No row past the version.
    } else {
        diagnostics.record("the migration history has a row for migration {d}, " ++
            "which has not run on this file", .{number_max});
        return error.SchemaUnknown;
    }
    // Rows written with the table's CHECKs off can hold a number below 1.
    const rows = try history_integer(writer, history_count);
    if (rows == applied_count) {
        // One row for each migration that ran.
    } else {
        diagnostics.record("the migration history has {d} rows for {d} migrations " ++
            "run on this file", .{ rows, applied_count });
        return error.SchemaUnknown;
    }
    return rows;
}

/// Whether the history table was there already. One that is there must be
/// this server's, with no trigger: only then do its rules hold for its rows. A
/// table another program made is refused, with words in `diagnostics`.
fn history_check_locked_table(writer: *sqlite.Database, diagnostics: *Diagnostics) Error!bool {
    std.debug.assert(writer.in_transaction());

    var definition = try writer.prepare(history_definition);
    defer definition.finalize();

    var found = false;
    // SQLite allows one object of a name; a second row means a damaged file.
    for (0..history_objects_max) |_| {
        if (try definition.step() == .done) break;
        if (history_check_locked_table_matches(&definition)) {
            found = true;
        } else {
            diagnostics.record("an object named schema_migrations is not " ++
                "the table this server makes", .{});
            return error.SchemaUnknown;
        }
    } else {
        diagnostics.record("more than one object is named schema_migrations", .{});
        return error.SchemaUnknown;
    }
    if (try history_integer(writer, history_triggers) > 0) {
        diagnostics.record("the schema_migrations table has a trigger, " ++
            "which this server does not make", .{});
        return error.SchemaUnknown;
    }
    std.debug.assert(writer.in_transaction());
    return found;
}

/// Whether the row of `definition` is this server's history table: a table
/// with exactly its text.
fn history_check_locked_table_matches(definition: *const sqlite.Statement) bool {
    // SQLite keeps the text without `IF NOT EXISTS`, so ours must not hold it.
    comptime std.debug.assert(std.mem.indexOf(u8, history_table, "IF NOT EXISTS") == null);
    const object_type = history_text(definition, 0) orelse return false;
    const object_sql = history_text(definition, 1) orelse return false;
    if (std.mem.eql(u8, object_type, "table")) {
        const matches = std.mem.eql(u8, object_sql, history_table);
        if (matches) std.debug.assert(object_sql.len == history_table.len);
        return matches;
    }
    return false;
}

/// The checksum in the first column of `stored`, or null when it is not one:
/// the table's rules hold its length, but not its type or its digits.
fn history_check_locked_stored(stored: *const sqlite.Statement) ?[]const u8 {
    const text = history_text(stored, 0) orelse return null;
    if (is_checksum(text)) {
        std.debug.assert(text.len == checksum_length);
        return text;
    }
    return null;
}

/// The text in `column` of `statement`, or null when SQLite holds another type
/// there: the history's columns come from the file, which can hold anything.
fn history_text(statement: *const sqlite.Statement, column: u16) ?[]const u8 {
    std.debug.assert(column < 2);
    return switch (statement.column_type(column)) {
        .text => statement.column_text(column),
        else => null,
    };
}

/// The one integer `sql` gives. Each query is an aggregate, so it gives
/// exactly one row. `history_number_max` is NULL on an empty history, so it is
/// read only after the fill.
fn history_integer(writer: *sqlite.Database, sql: [:0]const u8) sqlite.Error!i64 {
    std.debug.assert(writer.in_transaction());
    std.debug.assert(sql.len > 0);

    var query = try writer.prepare(sql);
    defer query.finalize();

    const row = try query.step();
    std.debug.assert(row == .row);
    return query.column_integer(0);
}

/// Records migration `number` with `checksum_hex` in the history through
/// `sql`: `history_insert` or `history_fill`.
fn history_add(
    writer: *sqlite.Database,
    sql: [:0]const u8,
    number: u31,
    checksum_hex: *const [checksum_length]u8,
) sqlite.Error!void {
    std.debug.assert(writer.in_transaction());
    std.debug.assert(number >= 1);

    var record = try writer.prepare(sql);
    defer record.finalize();

    try record.bind(1, &.{ .integer = number });
    try record.bind(2, &.{ .text = checksum_hex });
    const result = try record.step();
    std.debug.assert(result == .done);
}

/// Whether `text` has a checksum's shape: SHA-256 as lower-case hex. A table
/// another program made can hold anything.
fn is_checksum(text: []const u8) bool {
    comptime std.debug.assert(checksum_length == 64);
    if (text.len == checksum_length) {
        for (text) |character| {
            switch (character) {
                '0'...'9', 'a'...'f' => {},
                else => return false,
            }
        }
        return true;
    }
    return false;
}

/// The SHA-256 of `sql` as lower-case hex.
fn checksum(sql: []const u8) [checksum_length]u8 {
    std.debug.assert(sql.len > 0);
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(sql, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    std.debug.assert(is_checksum(&hex));
    return hex;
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
    var name_buffer: [version_digits_max + copy_suffix.len]u8 = undefined;
    const suffix = std.fmt.bufPrint(&name_buffer, copy_suffix ++ "{d}", .{migration_next}) catch {
        unreachable; // The buffer holds the suffix and the largest number.
    };
    try copy_beside(writer, suffix, "an earlier migration", diagnostics);
}

/// Copies the writer's file beside itself, as its path and `suffix`, with
/// `VACUUM INTO`, before something changes the whole file. A copy already
/// there, from `cause`, is refused as `CopyExists`, and the file is not
/// changed. `VACUUM INTO` writes the copy at the writer's page size.
fn copy_beside(
    writer: *sqlite.Database,
    suffix: []const u8,
    comptime cause: []const u8,
    diagnostics: *Diagnostics,
) Error!void {
    std.debug.assert(!writer.in_transaction());
    std.debug.assert(suffix.len >= 1);
    // Only a board already made is copied, and a database in memory is
    // never one.
    const path = writer.filename() orelse unreachable;
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_path = std.fmt.bufPrintSentinel(&buffer, "{s}{s}", .{ path, suffix }, 0) catch {
        diagnostics.record("the path is too long for a copy beside it: {s}", .{path});
        return error.CantOpen;
    };

    // `VACUUM INTO` itself refuses a file that is there and not empty. This
    // check is here to name that failure `CopyExists` for the operator, and it
    // also keeps an empty file of that name.
    if (try copy_exists(copy_path, diagnostics)) {
        diagnostics.record("a copy from " ++ cause ++ " is in the way: {s}", .{copy_path});
        return error.CopyExists;
    }
    var vacuum = try writer.prepare("VACUUM INTO ?1");
    defer vacuum.finalize();

    try vacuum.bind(1, &.{ .text = copy_path });
    const result = try vacuum.step();
    std.debug.assert(result == .done);
    std.debug.assert(!writer.in_transaction());
}

/// Rebuilds the writer's file once at `settings.page_bytes` when it was made
/// with another page size, and logs it, as on a large file it takes minutes;
/// a file at the size, a new one too, is left as it is. A page size cannot
/// change in WAL mode, so the file leaves it first: another connection to
/// the file keeps it there (`Busy`), before anything is copied. Then the
/// board is copied beside itself (`.before-pages`, at the new page size, as
/// `VACUUM INTO` writes it), rebuilt (`VACUUM`, in a temporary file in
/// SQLite's temp directory, not in memory), and given the writer's settings
/// again, back in WAL mode. Only the writer may have the file open: the store
/// runs this before it sets its WAL hook, which the writer's settings would
/// remove, and before its readers. A failure after the copy leaves the copy,
/// which stops the next open (`CopyExists`) until the operator moves it
/// away; a death during the `VACUUM` rolls the file back to its old pages.
pub fn page_bytes_migrate(
    writer: *sqlite.Database,
    diagnostics: *Diagnostics,
) (Error || settings.Error)!void {
    std.debug.assert(!writer.in_transaction());
    const page_bytes_before = try page_bytes_read(writer);
    if (page_bytes_before == settings.page_bytes) return;
    // A database in memory always has the page size it was set to.
    const path = writer.filename() orelse unreachable;
    log.Logger.info("{s}: rebuilding its {d}-byte pages as {d}-byte pages", .{
        path,
        page_bytes_before,
        settings.page_bytes,
    }, @src());
    try page_bytes_migrate_wal_leave(writer, diagnostics);
    try copy_beside(writer, copy_pages_suffix, "an earlier page-size rebuild", diagnostics);
    // `synchronous = FULL` while out of WAL mode, where `NORMAL` can lose the
    // file on a power loss; the writer's settings put `NORMAL` back.
    try writer.exec(std.fmt.comptimePrint(
        \\PRAGMA synchronous = FULL;
        \\PRAGMA temp_store = FILE;
        \\PRAGMA page_size = {d};
        \\VACUUM;
    , .{settings.page_bytes}));
    try settings.apply_writer(writer);
    const page_bytes_after = try page_bytes_read(writer);
    std.debug.assert(page_bytes_after == settings.page_bytes);
    std.debug.assert(!writer.in_transaction());
    log.Logger.info("{s}: rebuilt as {d}-byte pages", .{ path, page_bytes_after }, @src());
}

/// Takes the writer's file out of WAL mode, as a page size cannot change in
/// it. Another connection to the file keeps it in WAL mode: SQLite fails the
/// change at once (`Busy`, with no wait), or answers with the mode it kept
/// (`Busy` too); either way the operator gets words that say what to do.
fn page_bytes_migrate_wal_leave(writer: *sqlite.Database, diagnostics: *Diagnostics) Error!void {
    std.debug.assert(!writer.in_transaction());
    // A database in memory never needs the rebuild.
    const path = writer.filename() orelse unreachable;
    const pragma = "PRAGMA journal_mode = DELETE";
    const mode_delete = settings.journal_mode_is(writer, pragma, "delete") catch |cause| {
        if (cause == error.Busy) {
            diagnostics.record("another connection has {s} open, so its pages cannot be " ++
                "rebuilt: stop it and start again", .{path});
        }
        return cause;
    };
    // SQLite fails the change when another connection has the file; it may
    // also answer with the mode it kept. Either way the rebuild stops here.
    if (!mode_delete) {
        diagnostics.record("{s} stayed in its journal mode, so its pages cannot be " ++
            "rebuilt: stop any other program that has it open and start again", .{path});
        return error.Busy;
    }
    std.debug.assert(!writer.in_transaction());
}

/// The page size of the file `database` has open.
pub fn page_bytes_read(database: *sqlite.Database) sqlite.Error!u32 {
    var statement = try database.prepare("PRAGMA page_size");
    defer statement.finalize();

    const first = try statement.step();
    std.debug.assert(first == .row);
    const page_bytes = statement.column_integer(0);
    const second = try statement.step();
    std.debug.assert(second == .done);
    // SQLite keeps a power of two in its range.
    std.debug.assert(page_bytes >= settings.page_bytes_min);
    std.debug.assert(page_bytes <= settings.page_bytes_max);
    std.debug.assert(std.math.isPowerOfTwo(page_bytes));
    return @intCast(page_bytes);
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

/// Runs one migration and records its number, together or not at all. One
/// marked to run with foreign keys off turns them off first, as SQLite cannot
/// change them inside a transaction, and puts the connection's setting back
/// after, on a failure too.
fn migrate_apply(
    writer: *sqlite.Database,
    migration: *const Migration,
    diagnostics: *Diagnostics,
) Error!void {
    std.debug.assert(!writer.in_transaction());
    switch (migration.foreign_keys) {
        .on => try migrate_apply_transaction(writer, migration, diagnostics),
        .off => {
            const foreign_keys_before = try migrate_apply_foreign_keys_read(writer);
            try migrate_apply_foreign_keys_write(writer, .off);
            errdefer migrate_apply_foreign_keys_restore(writer, migration, foreign_keys_before);
            try migrate_apply_transaction(writer, migration, diagnostics);
            try migrate_apply_foreign_keys_write(writer, foreign_keys_before);
        },
    }
    std.debug.assert(!writer.in_transaction());
}

/// Whether foreign keys are on or off for `database`.
fn migrate_apply_foreign_keys_read(database: *sqlite.Database) sqlite.Error!ForeignKeys {
    var setting = try database.prepare("PRAGMA foreign_keys");
    defer setting.finalize();

    const first = try setting.step();
    std.debug.assert(first == .row);
    const value = setting.column_integer(0);
    const second = try setting.step();
    std.debug.assert(second == .done);
    std.debug.assert(value == 0 or value == 1);
    return if (value == 1) .on else .off;
}

/// Puts back the setting `foreign_keys` after `migration` failed, or after
/// the write that puts it back on success failed (then it tries once more).
/// A failed rollback leaves the transaction open, and the caller then closes
/// the connection, which drops the setting anyway. The first failure is the
/// one to report: if this fails as well, the log says so, and as the
/// caller closes the connection after the error, no later write runs with
/// foreign keys off.
fn migrate_apply_foreign_keys_restore(
    writer: *sqlite.Database,
    migration: *const Migration,
    foreign_keys: ForeignKeys,
) void {
    std.debug.assert(migration.foreign_keys == .off);
    if (writer.in_transaction()) return;
    migrate_apply_foreign_keys_write(writer, foreign_keys) catch |setting_error| {
        log.Logger.warn("foreign keys not put back after migration {d}: {t}", .{
            migration.number,
            setting_error,
        }, @src());
    };
}

/// Turns foreign keys on or off for `database`, outside a transaction: inside
/// one SQLite ignores the setting without a word.
fn migrate_apply_foreign_keys_write(
    database: *sqlite.Database,
    foreign_keys: ForeignKeys,
) sqlite.Error!void {
    std.debug.assert(!database.in_transaction());
    try database.exec(switch (foreign_keys) {
        .on => "PRAGMA foreign_keys = ON",
        .off => "PRAGMA foreign_keys = OFF",
    });
}

/// The part of `migrate_apply` with the migration's own setting in place:
/// the transaction. SQLite's words about a failure go in `diagnostics` before
/// the rollback, which would replace them.
fn migrate_apply_transaction(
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
    migrate_apply_locked(writer, migration, set_version, diagnostics) catch |apply_error| {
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

/// The part of `migrate_apply_transaction` inside its transaction: the check
/// under the lock, the migration, the reference check for a migration run with
/// foreign keys off, its history row, its number and the commit.
fn migrate_apply_locked(
    writer: *sqlite.Database,
    migration: *const Migration,
    set_version: [:0]const u8,
    diagnostics: *Diagnostics,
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
    switch (migration.foreign_keys) {
        // SQLite checked each reference as the migration wrote it.
        .on => {},
        .off => try migrate_apply_foreign_keys_check(writer, migration.number, diagnostics),
    }
    // A new file skips `history_check`, so its first migration makes the table.
    try writer.exec(history_create);
    const checksum_hex = checksum(migration.sql);
    try history_add(writer, history_insert, migration.number, &checksum_hex);
    try writer.exec(set_version);
    try writer.commit();
}

/// Refuses, as `ForeignKeyBroken`, a file in which a row points at a missing
/// row, naming the first such table in `diagnostics`: the check SQLite's way
/// to rebuild a table runs before its commit.
fn migrate_apply_foreign_keys_check(
    writer: *sqlite.Database,
    migration_number: u31,
    diagnostics: *Diagnostics,
) Error!void {
    std.debug.assert(writer.in_transaction());
    std.debug.assert(migration_number >= 1);
    var broken = try writer.prepare("PRAGMA foreign_key_check");
    defer broken.finalize();

    switch (try broken.step()) {
        .done => return,
        .row => {},
    }
    // Each row: the table, the row's rowid, the table it points at, and the key.
    diagnostics.record("migration {d}: a row of {s} points at a missing row of {s}", .{
        migration_number,
        broken.column_text(0),
        broken.column_text(2),
    });
    return error.ForeignKeyBroken;
}

/// Makes the newest schema in `database` by running every migration's SQL, with
/// no history or version, as the tests that need only the tables do. The
/// server's SQL functions come first, as `migrate` adds them.
pub fn test_schema_make(database: *sqlite.Database) !void {
    try search.functions_register(database);
    for (all) |migration| try database.exec(migration.sql);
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

    try test_schema_make(&database);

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
    .{ .number = 1, .file = "0001_first.sql", .sql = "CREATE TABLE first (value INTEGER);" },
    .{ .number = 2, .file = "0002_second.sql", .sql = "CREATE TABLE second (value INTEGER);" },
};

/// Reads the history row of migration `number`, or null when there is none.
fn test_history_row(database: *sqlite.Database, number: u31) !?[checksum_length]u8 {
    var rows = try database.prepare(
        "SELECT checksum, applied_at FROM schema_migrations WHERE number = ?1",
    );
    defer rows.finalize();

    try rows.bind(1, &.{ .integer = number });
    if (try rows.step() == .done) return null;
    var row_checksum: [checksum_length]u8 = undefined;
    const checksum_text = rows.column_text(0);
    try std.testing.expectEqual(checksum_length, checksum_text.len);
    @memcpy(&row_checksum, checksum_text);
    // Each time it writes has a time's shape.
    try std.testing.expect(time.is_time(rows.column_text(1)));
    try std.testing.expectEqual(.done, try rows.step());
    return row_checksum;
}

/// How many history rows `database` holds, for a test.
fn test_history_count(database: *sqlite.Database) !i64 {
    var rows = try database.prepare(history_count);
    defer rows.finalize();

    try std.testing.expectEqual(.row, try rows.step());
    const count = rows.column_integer(0);
    try std.testing.expectEqual(.done, try rows.step());
    return count;
}

// The SHA-256 of "CREATE TABLE first (value INTEGER);", from `shasum -a 256`.
const test_first_checksum = "c7a50cf53872677e59775738cb58fb9bb97a010d792cd9be88bc216aeb080021";

test "each migration that runs is recorded with its checksum and the time it ran" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, &test_list, &diagnostics);
    try std.testing.expectEqual(2, try test_history_count(&database));
    const first = (try test_history_row(&database, 1)).?;
    try std.testing.expectEqualStrings(test_first_checksum, &first);
    try std.testing.expect((try test_history_row(&database, 2)) != null);
}

test "a migration changed since it ran is refused before anything runs, naming its file" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, test_list[0..1], &diagnostics);
    const changed = [_]Migration{
        .{ .number = 1, .file = "0001_first.sql", .sql = "CREATE TABLE first (value TEXT);" },
        test_list[1],
    };
    try std.testing.expectError(error.MigrationChanged, migrate(&database, &changed, &diagnostics));
    try std.testing.expect(std.mem.indexOf(u8, diagnostics.text().?, "0001_first.sql") != null);
    // Nothing ran and nothing was copied: the file is as it was.
    try std.testing.expectEqual(1, try schema_version(&database));
    try std.testing.expectError(error.Other, database.exec("INSERT INTO second VALUES (7)"));
    var copy_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const copy_path = sqlite.testing.temporary_path(&copy_buffer, &directory, "board.db.before-2");
    try std.testing.expectError(error.CantOpen, sqlite.Database.open(copy_path, .read_only));
    // The same files as before still open the board.
    try migrate(&database, &test_list, &diagnostics);
    try std.testing.expectEqual(2, try schema_version(&database));
}

test "a board migrated before the history gets it from the current files" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    // A board at version 1 from a server before the history.
    try database.exec(test_list[0].sql);
    try database.exec("PRAGMA user_version = 1");
    var diagnostics: Diagnostics = .{};
    try migrate(&database, test_list[0..1], &diagnostics);
    try std.testing.expectEqual(1, try test_history_count(&database));
    const first = (try test_history_row(&database, 1)).?;
    try std.testing.expectEqualStrings(test_first_checksum, &first);
    // From then on, a change to it is refused.
    const changed = [_]Migration{
        .{ .number = 1, .file = "0001_first.sql", .sql = "CREATE TABLE first (value TEXT);" },
    };
    try std.testing.expectError(error.MigrationChanged, migrate(&database, &changed, &diagnostics));
}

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

// A board made before migration 5: TL-1 in Backlog; TL-2 under it in To do;
// TL-3 under TL-2 in Done; TL-4 under TL-1 in Done. Migration 5 counts, for
// each ticket, every ticket below it by stage: TL-1 has 1 To do and 2 Done,
// TL-2 has 1 Done, and TL-3 and TL-4 have none (no rows). A count below zero
// and a stage outside 0 to 3 are refused, and a ticket's rows go with it.
test "migration 5 fills each ticket's stage totals from the tree" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    // A file, not memory: a file with data is copied before it is migrated.
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    const version_before = 4;
    try migrate(&database, all[0..version_before], &diagnostics);
    try database.exec(
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\VALUES (1, NULL, 1, 0, 'V', 'Login', 't', 't'), (2, 1, 2, 1, 'V', 'Form', 't', 't'),
        \\  (3, 2, 3, 3, 'V', 'Field', 't', 't'), (4, 1, 2, 3, 'V', 'Notes', 't', 't');
    );
    try migrate(&database, &all, &diagnostics);
    try std.testing.expectEqual(all.len, try schema_version(&database));

    try testing.expect_stage_totals(&database, &.{
        .{ .ticket = 1, .stage = .todo, .count = 1 },
        .{ .ticket = 1, .stage = .done, .count = 2 },
        .{ .ticket = 2, .stage = .done, .count = 1 },
    });
    // A count below zero, and a stage outside 0 to 3, are refused.
    const below_zero = "UPDATE stage_total SET count = -1 WHERE ticket = 2";
    try std.testing.expectError(error.Constraint, database.exec(below_zero));
    const past_done = "INSERT INTO stage_total (ticket, stage, count) VALUES (1, 4, 1)";
    try std.testing.expectError(error.Constraint, database.exec(past_done));
    // A bare `Database.open` does not apply the store's settings, so the
    // cascade is turned on here. TL-3 goes first: a ticket with a sub-ticket
    // cannot be removed. TL-2's row goes with it, by the cascade.
    try database.exec("PRAGMA foreign_keys = ON");
    try database.exec("DELETE FROM ticket WHERE number = 3");
    try database.exec("DELETE FROM ticket WHERE number = 2");
    var left = try database.prepare("SELECT count(*) FROM stage_total WHERE ticket = 2");
    defer left.finalize();
    try std.testing.expectEqual(.row, try left.step());
    try std.testing.expectEqual(0, left.column_integer(0));
}

/// The start of an insert of a decision row, for the tests: the values follow.
const test_insert_decision = "INSERT INTO decision (number, ticket, question, option_count, " ++
    "recommended, asked_by, asked_at, decided_at, chosen, other, decided_by_agent, " ++
    "note) VALUES ";

/// A board at version 5 with TL-1 and TL-2 under it, migrated to version 6,
/// with foreign keys on and these decisions on TL-2, all of a shape the rules
/// allow: D-1 open, with options at indexes 0 and 1; D-2 decided by an agent
/// with "Other" text; D-3 decided by the operator with its last option, of 6,
/// which has an option at index 5. D-1 and D-2 are rolled up to TL-2, TL-1
/// and the board, with their totals.
fn test_board_at_6(database: *sqlite.Database) !void {
    var diagnostics: Diagnostics = .{};
    const version_before = 5;
    try migrate(database, all[0..version_before], &diagnostics);
    try database.exec(
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\VALUES (1, NULL, 1, 0, 'V', 'Login', 't', 't'), (2, 1, 2, 1, 'V', 'Form', 't', 't');
    );
    try migrate(database, all[0..6], &diagnostics);
    try std.testing.expectEqual(6, try schema_version(database));
    // A bare `Database.open` does not apply the store's settings.
    try database.exec("PRAGMA foreign_keys = ON");
    try database.exec(test_insert_decision ++
        \\(1, 2, 'Where?', 2, 0, 'work-server', 't', NULL, NULL, NULL, NULL, ''),
        \\(2, 2, 'How?', 3, 2, 'work-server', 't', 't', NULL, 'Neither', 'work-kanban', 'Why'),
        \\(3, 2, 'Which?', 6, 0, 'work-server', 't', 't', 5, NULL, NULL, '');
        \\INSERT INTO decision_option (decision, option_index, label, cost) VALUES
        \\  (1, 0, 'Here', 'Cost'), (1, 1, 'There', 'Cost'), (3, 5, 'Last', 'Cost');
        \\INSERT INTO decision_rollup (ancestor, open, decision) VALUES
        \\  (2, 1, 1), (1, 1, 1), (0, 1, 1), (2, 0, 2), (1, 0, 2), (0, 0, 2);
        \\INSERT INTO decision_total (ticket, open, count) VALUES
        \\  (2, 1, 1), (1, 1, 1), (0, 1, 1), (2, 0, 1), (1, 0, 1), (0, 0, 1);
    );
}

// Migration 6 adds the decision tables, empty. Their checks refuse a row the
// store could not have written: an open decision with any part of an answer, a
// decided one with no answer or with both kinds, a recommended or chosen option
// past the last or below the first, an option count outside 2 to 6, and rows
// that point at nothing. The rows `test_board_at_6` writes, at each edge, pass.
test "migration 6 adds the decision tables and keeps their rows to the rules" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    // A file, not memory: a file with data is copied before it is migrated.
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try test_board_at_6(&database);
    const refused = [_][:0]const u8{
        // Open, with an option chosen, "Other" text, an agent or a note.
        test_insert_decision ++ "(4, 2, 'Q', 2, 0, 'a', 't', NULL, 0, NULL, NULL, '')",
        test_insert_decision ++ "(4, 2, 'Q', 2, 0, 'a', 't', NULL, NULL, 'x', NULL, '')",
        test_insert_decision ++ "(4, 2, 'Q', 2, 0, 'a', 't', NULL, NULL, NULL, 'a', '')",
        test_insert_decision ++ "(4, 2, 'Q', 2, 0, 'a', 't', NULL, NULL, NULL, NULL, 'x')",
        // Decided with no answer, and with both kinds of answer.
        test_insert_decision ++ "(4, 2, 'Q', 2, 0, 'a', 't', 't', NULL, NULL, NULL, '')",
        test_insert_decision ++ "(4, 2, 'Q', 2, 0, 'a', 't', 't', 1, 'x', NULL, '')",
        // A recommended or chosen option past the last, and below the first.
        test_insert_decision ++ "(4, 2, 'Q', 2, 2, 'a', 't', NULL, NULL, NULL, NULL, '')",
        test_insert_decision ++ "(4, 2, 'Q', 2, -1, 'a', 't', NULL, NULL, NULL, NULL, '')",
        test_insert_decision ++ "(4, 2, 'Q', 2, 0, 'a', 't', 't', 2, NULL, NULL, '')",
        test_insert_decision ++ "(4, 2, 'Q', 2, 0, 'a', 't', 't', -1, NULL, NULL, '')",
        // 1 and 7 options.
        test_insert_decision ++ "(4, 2, 'Q', 1, 0, 'a', 't', NULL, NULL, NULL, NULL, '')",
        test_insert_decision ++ "(4, 2, 'Q', 7, 0, 'a', 't', NULL, NULL, NULL, NULL, '')",
        // A decision on no ticket.
        test_insert_decision ++ "(4, 9, 'Q', 2, 0, 'a', 't', NULL, NULL, NULL, NULL, '')",
        // An option past the sixth, and one of no decision.
        "INSERT INTO decision_option (decision, option_index, label, cost) VALUES (1, 6, 'L', 'C')",
        "INSERT INTO decision_option (decision, option_index, label, cost) VALUES (9, 0, 'L', 'C')",
        // A state that is neither open nor decided, a roll-up row of no
        // decision, and a total below zero.
        "INSERT INTO decision_rollup (ancestor, open, decision) VALUES (2, 2, 1)",
        "INSERT INTO decision_rollup (ancestor, open, decision) VALUES (2, 1, 9)",
        "UPDATE decision_total SET count = -1 WHERE ticket = 2 AND open = 1",
    };
    for (refused) |statement| {
        std.testing.expectError(error.Constraint, database.exec(statement)) catch |failure| {
            std.debug.print("not refused: {s}\n", .{statement});
            return failure;
        };
    }
}

/// Expects `table` to hold the same rows as its temporary copy
/// `before_<table>`: none in one that is not in the other.
fn test_rows_unchanged(database: *sqlite.Database, comptime table: []const u8) !void {
    var changed = try database.prepare("SELECT (SELECT count(*) FROM (SELECT * FROM " ++
        table ++ " EXCEPT SELECT * FROM before_" ++ table ++ ")) + (SELECT count(*) FROM " ++
        "(SELECT * FROM before_" ++ table ++ " EXCEPT SELECT * FROM " ++ table ++ "))");
    defer changed.finalize();

    try std.testing.expectEqual(.row, try changed.step());
    try std.testing.expectEqual(0, changed.column_integer(0));
    try std.testing.expectEqual(.done, try changed.step());
}

/// The decision tables, whose rows migration 12 keeps.
const test_decision_tables = .{
    "decision",
    "decision_option",
    "decision_rollup",
    "decision_total",
};

// Migration 12 rebuilds `decision` so that its ticket may be NULL, for a
// decision on the board. Every row of the decision tables is the same after
// it, D-4 on TL-3 at depth 3 with its four roll-up rows included; the next
// decision still gets a number never given (numbers up to 9 were given, and
// D-3 and D-5 to D-9 are gone); a ticket's removal still takes its decisions
// with their options and roll-up rows; and migration 8's triggers are back.
test "migration 12 keeps every decision and lets one be on the board" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    // A file, not memory: a file with data is copied before it is migrated.
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try test_board_at_6(&database);
    var diagnostics: Diagnostics = .{};
    try migrate(&database, all[0..11], &diagnostics);
    try database.exec("DELETE FROM decision WHERE number = 3");
    try database.exec(
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\VALUES (3, 2, 3, 0, 'V', 'Field', 't', 't');
    );
    try database.exec(test_insert_decision ++
        \\(4, 3, 'Deep?', 2, 1, 'work-server', 't', NULL, NULL, NULL, NULL, '');
        \\INSERT INTO decision_option (decision, option_index, label, cost) VALUES
        \\  (4, 0, 'Up', 'Cost'), (4, 1, 'Down', 'Cost');
        \\INSERT INTO decision_rollup (ancestor, open, decision) VALUES
        \\  (3, 1, 4), (2, 1, 4), (1, 1, 4), (0, 1, 4);
        \\INSERT INTO decision_total (ticket, open, count) VALUES (3, 1, 1);
        \\UPDATE decision_total SET count = count + 1 WHERE ticket IN (0, 1, 2) AND open = 1;
        \\UPDATE sqlite_sequence SET seq = 9 WHERE name = 'decision';
    );
    inline for (test_decision_tables) |table| {
        try database.exec("CREATE TEMP TABLE before_" ++ table ++ " AS SELECT * FROM " ++ table);
    }
    try migrate(&database, all[0..12], &diagnostics);
    try std.testing.expectEqual(12, try schema_version(&database));
    inline for (test_decision_tables) |table| {
        try test_rows_unchanged(&database, table);
    }
    try std.testing.expectEqual(3, try test_row_count(&database, "decision"));
    try std.testing.expectEqual(.on, try migrate_apply_foreign_keys_read(&database));

    try database.exec(test_insert_decision ++
        "(NULL, NULL, 'On the board?', 2, 0, 'a', 't', NULL, NULL, NULL, NULL, '')");
    var board_decision = try database.prepare("SELECT number FROM decision WHERE ticket IS NULL");
    defer board_decision.finalize();
    try std.testing.expectEqual(.row, try board_decision.step());
    try std.testing.expectEqual(10, board_decision.column_integer(0));
    try std.testing.expectEqual(.done, try board_decision.step());

    // A ticket that is not there is still refused, and so is a fraction.
    try std.testing.expectError(error.Constraint, database.exec(test_insert_decision ++
        "(NULL, 9, 'Q', 2, 0, 'a', 't', NULL, NULL, NULL, NULL, '')"));
    try std.testing.expectError(error.Constraint, database.exec(test_insert_decision ++
        "(NULL, NULL, 'Q', 2.5, 0, 'a', 't', NULL, NULL, NULL, NULL, '')"));
    try std.testing.expectError(
        error.Constraint,
        database.exec("UPDATE decision SET option_count = 2.5 WHERE number = 1"),
    );

    // TL-3's and TL-2's decisions go with them, found through the index made
    // again; the one on the board stays. TL-3 goes first: a ticket with a
    // sub-ticket cannot be removed.
    try database.exec("DELETE FROM ticket WHERE number = 3");
    const remove = "DELETE FROM ticket WHERE number = 2";
    try std.testing.expect(try testing.plan_names(&database, remove, "decision_ticket"));
    try database.exec(remove);
    try std.testing.expectEqual(1, try test_row_count(&database, "decision"));
    try std.testing.expectEqual(0, try test_row_count(&database, "decision_option"));
    try std.testing.expectEqual(0, try test_row_count(&database, "decision_rollup"));
}

// A board at version 6, with tickets, is migrated to 7: each ticket has no
// colour, and the CHECK takes each colour's number and refuses any other,
// a fraction and text included.
test "migration 7 gives each ticket a colour, none at first, kept to the six" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    // A file, not memory: a file with data is copied before it is migrated.
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try test_board_at_6(&database);
    var diagnostics: Diagnostics = .{};
    try migrate(&database, all[0..7], &diagnostics);
    try std.testing.expectEqual(7, try schema_version(&database));

    var colourless = try database.prepare("SELECT count(*) FROM ticket WHERE colour IS NULL");
    defer colourless.finalize();

    try std.testing.expectEqual(.row, try colourless.step());
    try std.testing.expectEqual(2, colourless.column_integer(0));

    try database.exec("UPDATE ticket SET colour = 0 WHERE number = 1");
    try database.exec("UPDATE ticket SET colour = 5 WHERE number = 2");
    const refused = [_][:0]const u8{
        "UPDATE ticket SET colour = 6 WHERE number = 1",
        "UPDATE ticket SET colour = -1 WHERE number = 1",
        "UPDATE ticket SET colour = 2.5 WHERE number = 1",
        "UPDATE ticket SET colour = 'red' WHERE number = 1",
    };
    for (refused) |statement| {
        std.testing.expectError(error.Constraint, database.exec(statement)) catch |failure| {
            std.debug.print("not refused: {s}\n", .{statement});
            return failure;
        };
    }
}

// A board at version 6 is migrated to 8. Each column whose CHECK is a range
// refuses a fraction, which that CHECK lets through, on an insert and on an
// update; a whole number in range still passes.
test "migration 8 refuses a fraction where a range CHECK would pass it" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    // A file, not memory: a file with data is copied before it is migrated.
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try test_board_at_6(&database);
    var diagnostics: Diagnostics = .{};
    try migrate(&database, all[0..8], &diagnostics);
    try std.testing.expectEqual(8, try schema_version(&database));

    const insert_ticket = "INSERT INTO ticket (parent, depth, stage, rank, name, " ++
        "created_at, updated_at) VALUES ";
    const insert_option = "INSERT INTO decision_option (decision, option_index, label, cost) " ++
        "VALUES ";
    const passed = [_][:0]const u8{
        insert_ticket ++ "(NULL, 1, 2, 'a', 'Whole', 't', 't')",
        "UPDATE ticket SET depth = 2, stage = 3 WHERE number = 2",
        "INSERT INTO stage_total (ticket, stage, count) VALUES (2, 0, 0)",
        "UPDATE stage_total SET stage = 2 WHERE ticket = 2 AND stage = 0",
        test_insert_decision ++ "(4, 2, 'Q', 2, 0, 'a', 't', NULL, NULL, NULL, NULL, '')",
        "UPDATE decision SET option_count = 3 WHERE number = 1",
        insert_option ++ "(1, 2, 'L', 'C')",
        "UPDATE decision_option SET option_index = 3 WHERE decision = 1 AND option_index = 2",
    };
    for (passed) |statement| {
        database.exec(statement) catch |failure| {
            std.debug.print("refused: {s}\n", .{statement});
            return failure;
        };
    }
    const refused = [_][:0]const u8{
        insert_ticket ++ "(NULL, 1.5, 0, 'b', 'Half deep', 't', 't')",
        insert_ticket ++ "(NULL, 1, 2.5, 'b', 'Half stage', 't', 't')",
        "UPDATE ticket SET depth = 1.5 WHERE number = 1",
        "UPDATE ticket SET stage = 2.5 WHERE number = 1",
        "INSERT INTO stage_total (ticket, stage, count) VALUES (2, 2.5, 0)",
        "UPDATE stage_total SET stage = 2.5 WHERE ticket = 2",
        test_insert_decision ++ "(5, 2, 'Q', 2.5, 0, 'a', 't', NULL, NULL, NULL, NULL, '')",
        "UPDATE decision SET option_count = 2.5 WHERE number = 1",
        insert_option ++ "(1, 0.5, 'L', 'C')",
        "UPDATE decision_option SET option_index = 0.5 WHERE decision = 1 AND option_index = 0",
    };
    for (refused) |statement| {
        std.testing.expectError(error.Constraint, database.exec(statement)) catch |failure| {
            std.debug.print("not refused: {s}\n", .{statement});
            return failure;
        };
    }
}

// A board at version 8, with tickets and comments, is migrated to 9: the
// search index holds each ticket's name, ID and description and each comment's
// text, at the rowids `search.zig` gives, and finds part words in any case.
test "migration 9 indexes each ticket and comment of a board made before it" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    // A file, not memory: a file with data is copied before it is migrated.
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try test_board_at_6(&database);
    var diagnostics: Diagnostics = .{};
    try migrate(&database, all[0..8], &diagnostics);
    try database.exec(
        \\UPDATE ticket SET name = 'İstanbul' WHERE number = 2;
        \\UPDATE ticket SET description = 'Users sign in with Éclair.' WHERE number = 1;
        \\INSERT INTO comment (number, ticket, text, at) VALUES
        \\  (3, 2, 'The form fails on submit.', 't'), (4, 1, 'Looks right.', 't');
    );
    try migrate(&database, all[0..9], &diagnostics);
    try std.testing.expectEqual(9, try schema_version(&database));

    const on_form = search.CommentPlace.rowid(.{ .ticket_number = 2, .comment_number = 3 });
    const on_login = search.CommentPlace.rowid(.{ .ticket_number = 1, .comment_number = 4 });
    const Case = struct { query: [:0]const u8, rowids: []const i64 };
    const cases = [_]Case{
        // The index holds folded text, so a query is folded too.
        .{ .query = "name : \"logi\"", .rowids = &.{1} },
        .{ .query = "name : \"ista\"", .rowids = &.{2} },
        .{ .query = "name : \"İsta\"", .rowids = &.{} },
        .{ .query = "id : \"tl-2\"", .rowids = &.{2} },
        .{ .query = "description : \"éclair\"", .rowids = &.{1} },
        .{ .query = "comment : \"submit\"", .rowids = &.{on_form} },
        .{ .query = "\"right\"", .rowids = &.{on_login} },
        // The comment column of a ticket's row and the other columns of a
        // comment's row are empty.
        .{ .query = "comment : \"login\"", .rowids = &.{} },
        .{ .query = "name : \"form fails\"", .rowids = &.{} },
    };
    var rows = try database.prepare(
        "SELECT rowid FROM ticket_search WHERE ticket_search MATCH ?1 ORDER BY rowid",
    );
    defer rows.finalize();

    for (&cases) |*case| {
        try rows.bind_all(&.{.{ .text = case.query }});
        defer rows.reset();
        for (case.rowids) |rowid| {
            try std.testing.expectEqual(.row, try rows.step());
            try std.testing.expectEqual(rowid, rows.column_integer(0));
        }
        std.testing.expectEqual(.done, try rows.step()) catch |failure| {
            std.debug.print("more rows for: {s}\n", .{case.query});
            return failure;
        };
    }
}

// Removing a ticket takes its decisions, their options and their roll-up rows
// by the cascades, which find them through indexes, not scans.
test "migration 6's cascades take a removed ticket's decisions through indexes" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try test_board_at_6(&database);
    const remove = "DELETE FROM ticket WHERE number = 2";
    try std.testing.expect(try testing.plan_names(&database, remove, "decision_ticket"));
    // A plan shows only a cascade's first step, so the second step, the delete
    // of the ticket's decisions, is planned on its own.
    const remove_decision = "DELETE FROM decision WHERE ticket = 2";
    try std.testing.expectEqual(0, try testing.plan_scan_count(&database, remove_decision));
    const rollup_index = "decision_rollup_decision";
    try std.testing.expect(try testing.plan_names(&database, remove_decision, rollup_index));
    try database.exec(remove);
    inline for (.{ "decision", "decision_option", "decision_rollup" }) |table| {
        var rows = try database.prepare("SELECT count(*) FROM " ++ table);
        defer rows.finalize();
        try std.testing.expectEqual(.row, try rows.step());
        try std.testing.expectEqual(0, rows.column_integer(0));
    }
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
        .{
            .number = 2,
            .file = "0002_second.sql",
            .sql = "CREATE TABLE second (value INTEGER); CREATE TABLE;",
        },
    };
    try migrate(&database, failing[0..1], &diagnostics);
    try std.testing.expectError(error.Other, migrate(&database, &failing, &diagnostics));
    // SQLite's words reach the operator, though the rollback came after them.
    const recorded = diagnostics.text().?;
    try std.testing.expect(std.mem.startsWith(u8, recorded, "migration 2: "));
    try std.testing.expect(std.mem.indexOf(u8, recorded, "syntax error") != null);
    try std.testing.expectEqual(1, try schema_version(&database));
    // The statement before the failing one was undone with it, and so was its
    // history row.
    try std.testing.expectError(error.Other, database.exec("INSERT INTO second VALUES (7)"));
    try std.testing.expectEqual(1, try test_history_count(&database));
}

/// A first migration that makes a table `parent` and a table `child` whose
/// rows go with their parent's, with one of each, for the tests of a
/// migration run with foreign keys off.
const test_parent_child: Migration = .{
    .number = 1,
    .file = "0001_parent_child.sql",
    .sql = "CREATE TABLE parent (number INTEGER PRIMARY KEY);" ++
        "CREATE TABLE child (parent INTEGER NOT NULL " ++
        "REFERENCES parent(number) ON DELETE CASCADE);" ++
        "INSERT INTO parent VALUES (1); INSERT INTO child VALUES (1);",
};

/// How many rows `table` holds.
fn test_row_count(database: *sqlite.Database, comptime table: []const u8) !i64 {
    var rows = try database.prepare("SELECT count(*) FROM " ++ table);
    defer rows.finalize();

    try std.testing.expectEqual(.row, try rows.step());
    const count = rows.column_integer(0);
    try std.testing.expectEqual(.done, try rows.step());
    return count;
}

// A table that other tables reference can only be rebuilt with foreign keys
// off: with them on, dropping the old table deletes its rows first, and the
// cascade takes the rows that reference them. A migration marked to run with
// them off keeps those rows, and the connection's setting is back after it.
test "a migration run with foreign keys off rebuilds a referenced table and keeps its children" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    // As the store's writer has it.
    try database.exec("PRAGMA foreign_keys = ON");
    const list = [_]Migration{ test_parent_child, .{
        .number = 2,
        .file = "0002_parent_rebuilt.sql",
        .sql = "CREATE TABLE parent_rebuilt (number INTEGER PRIMARY KEY, name TEXT);" ++
            "INSERT INTO parent_rebuilt (number) SELECT number FROM parent;" ++
            "DROP TABLE parent; ALTER TABLE parent_rebuilt RENAME TO parent;",
        .foreign_keys = .off,
    } };
    var diagnostics: Diagnostics = .{};
    try migrate(&database, &list, &diagnostics);
    try std.testing.expectEqual(2, try schema_version(&database));
    try std.testing.expectEqual(1, try test_row_count(&database, "child"));
    try std.testing.expectEqual(.on, try migrate_apply_foreign_keys_read(&database));
    // The child's reference names the rebuilt table, and still holds.
    try database.exec("DELETE FROM parent");
    try std.testing.expectEqual(0, try test_row_count(&database, "child"));
}

// The check before the commit refuses a migration that leaves a row pointing
// at nothing, which foreign keys turned off would let through: the file stays
// at its old version with its rows, and the setting is back.
test "a migration run with foreign keys off that breaks a reference is refused and undone" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try database.exec("PRAGMA foreign_keys = ON");
    const list = [_]Migration{ test_parent_child, .{
        .number = 2,
        .file = "0002_parent_emptied.sql",
        .sql = "DELETE FROM parent;",
        .foreign_keys = .off,
    } };
    var diagnostics: Diagnostics = .{};
    try std.testing.expectError(error.ForeignKeyBroken, migrate(&database, &list, &diagnostics));
    const expected = "migration 2: a row of child points at a missing row of parent";
    try std.testing.expectEqualStrings(expected, diagnostics.text().?);
    try std.testing.expectEqual(1, try schema_version(&database));
    try std.testing.expectEqual(1, try test_row_count(&database, "parent"));
    try std.testing.expectEqual(1, try test_row_count(&database, "child"));
    try std.testing.expectEqual(1, try test_history_count(&database));
    try std.testing.expectEqual(.on, try migrate_apply_foreign_keys_read(&database));
}

// The migrator puts back the setting the connection had, off included, as a
// bare `Database.open` in the tests has it.
test "a migration run with foreign keys off leaves a connection without them as it was" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    const list = [_]Migration{ test_parent_child, .{
        .number = 2,
        .file = "0002_nothing.sql",
        .sql = "SELECT 1;",
        .foreign_keys = .off,
    } };
    var diagnostics: Diagnostics = .{};
    try migrate(&database, &list, &diagnostics);
    try std.testing.expectEqual(.off, try migrate_apply_foreign_keys_read(&database));
}

test "a first migration that fails leaves a new file empty, so it is still a new board" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    const failing = [_]Migration{
        .{
            .number = 1,
            .file = "0001_first.sql",
            .sql = "CREATE TABLE first (value INTEGER); CREATE TABLE;",
        },
    };
    try std.testing.expectError(error.Other, migrate(&database, &failing, &diagnostics));
    try std.testing.expectEqual(0, try schema_version(&database));

    var objects = try database.prepare("SELECT count(*) FROM sqlite_schema");
    defer objects.finalize();

    try std.testing.expectEqual(.row, try objects.step());
    try std.testing.expectEqual(0, objects.column_integer(0));
}

test "an emptied history is filled again from the current files" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, &test_list, &diagnostics);
    try database.exec("DELETE FROM schema_migrations");
    // It logs a warning, as the table was there and lacked its rows.
    try migrate(&database, &test_list, &diagnostics);
    try std.testing.expectEqual(2, try test_history_count(&database));
}

test "a history row for a migration that has not run is refused, with words, and kept" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, &test_list, &diagnostics);
    // Someone sets the version back by hand.
    try database.exec("PRAGMA user_version = 1");
    const refused = migrate(&database, test_list[0..1], &diagnostics);
    try std.testing.expectError(error.SchemaUnknown, refused);
    const recorded = diagnostics.text().?;
    try std.testing.expect(std.mem.indexOf(u8, recorded, "migration 2") != null);
    try std.testing.expect(std.mem.indexOf(u8, recorded, "has not run") != null);
    try std.testing.expectEqual(1, try schema_version(&database));
    try std.testing.expectEqual(2, try test_history_count(&database));
}

test "a history table another program made is refused, with words, and left as it is" {
    const foreign_tables = [_][:0]const u8{
        \\CREATE TABLE schema_migrations (number, checksum, applied_at);
        \\INSERT INTO schema_migrations VALUES (0, NULL, 'x');
        ,
        \\CREATE TABLE schema_migrations (number REAL PRIMARY KEY, checksum TEXT,
        \\  applied_at TEXT);
        ,
        \\CREATE TABLE schema_migrations (number INTEGER PRIMARY KEY,
        \\  checksum TEXT NOT NULL CHECK (length(checksum) = 32), applied_at TEXT NOT NULL);
        ,
        // SQLite matches names in any letter case.
        \\CREATE TABLE Schema_Migrations (number INTEGER, checksum TEXT, applied_at TEXT);
        ,
        \\CREATE TABLE schema_migrations_rows (number, checksum, applied_at);
        \\CREATE VIEW schema_migrations AS SELECT * FROM schema_migrations_rows;
        \\CREATE TRIGGER drop_rows INSTEAD OF INSERT ON schema_migrations BEGIN SELECT 1; END;
        ,
    };
    for (foreign_tables) |foreign_table| {
        var directory = sqlite.testing.temporary_directory();
        defer directory.cleanup();

        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
        var database = try sqlite.Database.open(path, .read_write_create);
        defer database.close();

        try database.exec(test_list[0].sql);
        try database.exec("PRAGMA user_version = 1");
        try database.exec(foreign_table);
        const rows_before = try test_history_count(&database);
        var diagnostics: Diagnostics = .{};
        const refused = migrate(&database, test_list[0..1], &diagnostics);
        try std.testing.expectError(error.SchemaUnknown, refused);
        const recorded = diagnostics.text().?;
        try std.testing.expect(std.mem.indexOf(u8, recorded, "schema_migrations") != null);
        try std.testing.expectEqual(1, try schema_version(&database));
        try std.testing.expectEqual(rows_before, try test_history_count(&database));
    }
}

test "a history table with a trigger is refused, as the trigger could change its rows" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, test_list[0..1], &diagnostics);
    // Named in other letters, as SQLite allows.
    try database.exec(
        \\CREATE TRIGGER tidy AFTER INSERT ON SCHEMA_MIGRATIONS
        \\BEGIN DELETE FROM schema_migrations WHERE number < NEW.number; END;
    );
    const refused = migrate(&database, &test_list, &diagnostics);
    try std.testing.expectError(error.SchemaUnknown, refused);
    try std.testing.expect(std.mem.indexOf(u8, diagnostics.text().?, "trigger") != null);
    try std.testing.expectEqual(1, try schema_version(&database));
}

test "a history row written with the table's checks off is refused" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    var diagnostics: Diagnostics = .{};
    try migrate(&database, test_list[0..1], &diagnostics);
    try database.exec("PRAGMA ignore_check_constraints = ON");
    try database.exec("INSERT INTO schema_migrations SELECT -5, checksum, applied_at " ++
        "FROM schema_migrations WHERE number = 1");
    try database.exec("PRAGMA ignore_check_constraints = OFF");
    const refused = migrate(&database, test_list[0..1], &diagnostics);
    try std.testing.expectError(error.SchemaUnknown, refused);
    try std.testing.expect(std.mem.indexOf(u8, diagnostics.text().?, "2 rows") != null);
}

test "a stored checksum that is not SHA-256 hex is refused, not taken for a changed file" {
    const bad_checksums = [_][:0]const u8{
        "UPDATE schema_migrations SET checksum = " ++
            "'zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz'",
        "UPDATE schema_migrations SET checksum = zeroblob(64)",
    };
    for (bad_checksums) |bad_checksum| {
        var directory = sqlite.testing.temporary_directory();
        defer directory.cleanup();

        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
        var database = try sqlite.Database.open(path, .read_write_create);
        defer database.close();

        var diagnostics: Diagnostics = .{};
        try migrate(&database, test_list[0..1], &diagnostics);
        try database.exec(bad_checksum);
        const refused = migrate(&database, test_list[0..1], &diagnostics);
        try std.testing.expectError(error.SchemaUnknown, refused);
        try std.testing.expect(std.mem.indexOf(u8, diagnostics.text().?, "not SHA-256") != null);
    }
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

// Looks for migration 6's option CHECKs built from the board's limits, as the
// depth test does for the depth limit.
test "migration 6's option checks are the board's option limits" {
    const count_check = std.fmt.comptimePrint(
        "CHECK (option_count BETWEEN {d} AND {d})",
        .{ board.limits.decision_option_count_min, board.limits.decision_option_count_max },
    );
    const place_check = std.fmt.comptimePrint(
        "CHECK (option_index BETWEEN 0 AND {d})",
        .{board.limits.decision_option_count_max - 1},
    );
    try std.testing.expect(std.mem.indexOf(u8, all[5].sql, count_check) != null);
    try std.testing.expect(std.mem.indexOf(u8, all[5].sql, place_check) != null);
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

// Looks for migration 7's colour CHECK built from `board.Colour`'s numbers, as
// migration 1's stage test does.
test "migration 7's colour check covers exactly the board's colours" {
    const check = comptime check: {
        var text: []const u8 = "CHECK (colour IN (";
        for (std.enums.values(board.Colour), 0..) |colour, index| {
            if (index > 0) text = text ++ ", ";
            text = text ++ std.fmt.comptimePrint("{d}", .{colour.number()});
        }
        break :check text ++ "))";
    };
    try std.testing.expect(std.mem.indexOf(u8, all[6].sql, check) != null);
}

// Looks for migration 9's ticket ID built from `board.ticket_id`'s prefix, so
// the index holds the IDs the API writes.
test "migration 9's ticket IDs are the API's, and so are migration 10's" {
    const prefix = board.ticket_id.id_prefix;
    const id = std.fmt.comptimePrint("search_fold('{s}' || number)", .{prefix});
    try std.testing.expect(std.mem.indexOf(u8, all[8].sql, id) != null);
    const new_id = std.fmt.comptimePrint("search_fold('{s}' || NEW.number)", .{prefix});
    try std.testing.expectEqual(2, std.mem.count(u8, all[9].sql, new_id));
}

// Looks for migration 9's comment rowid built from `search.comment_rowid_base`,
// so the index and the search agree on where a comment sits.
test "migration 9's comment rowids are the search's, and so are migration 10's" {
    const base = search.comment_rowid_base;
    const rowid = std.fmt.comptimePrint("ticket * {d} + number", .{base});
    try std.testing.expect(std.mem.indexOf(u8, all[8].sql, rowid) != null);
    const new_rowid = std.fmt.comptimePrint("NEW.ticket * {d} + NEW.number", .{base});
    try std.testing.expect(std.mem.indexOf(u8, all[9].sql, new_rowid) != null);
    const old_rowid = std.fmt.comptimePrint("OLD.ticket * {d} + OLD.number", .{base});
    try std.testing.expect(std.mem.indexOf(u8, all[9].sql, old_rowid) != null);
}

/// FTS5's `automerge` setting on `database`, or null while the index has
/// none of its own (SQLite's default, 4).
fn test_automerge(database: *sqlite.Database) !?i64 {
    var setting = try database.prepare(
        "SELECT v FROM ticket_search_config WHERE k = 'automerge'",
    );
    defer setting.finalize();

    if (try setting.step() == .done) return null;
    const value = setting.column_integer(0);
    // One row for each setting.
    try std.testing.expectEqual(.done, try setting.step());
    return value;
}

// A board at migration 10 with indexed rows, then migration 11: the setting
// comes only with it, every connection reads it, and search still finds the
// board's rows.
test "migration 11 turns the search index's automatic merge off" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();

    // A file, not memory: a file with data is copied before it is migrated,
    // and a second connection opens it.
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, &directory, "board.db");
    var database = try sqlite.Database.open(path, .read_write_create);
    defer database.close();

    try test_board_at_6(&database);
    var diagnostics: Diagnostics = .{};
    try migrate(&database, all[0..10], &diagnostics);
    try std.testing.expectEqual(null, try test_automerge(&database));
    try migrate(&database, all[0..11], &diagnostics);
    try std.testing.expectEqual(11, try schema_version(&database));
    try std.testing.expectEqual(0, try test_automerge(&database));

    var other = try sqlite.Database.open(path, .read_only);
    defer other.close();

    try std.testing.expectEqual(0, try test_automerge(&other));
    var found = try database.prepare(
        "SELECT rowid FROM ticket_search WHERE ticket_search MATCH 'name : \"logi\"'",
    );
    defer found.finalize();

    try std.testing.expectEqual(.row, try found.step());
    try std.testing.expectEqual(1, found.column_integer(0));
}

// Looks for migration 5's walk cap built from `lookup.ancestor_count_max`, so
// a change to the depth limit fails here, not in a migrated board's totals.
test "migration 5's walk stops at the most tickets above any ticket" {
    const cap = std.fmt.comptimePrint("trail.hops < {d})", .{lookup.ancestor_count_max});
    try std.testing.expect(std.mem.indexOf(u8, all[4].sql, cap) != null);
}

// Looks for migration 5's stage CHECK built from `board.Stage`'s numbers, as
// migration 1's test does.
test "migration 5's stage check covers exactly the board's stages" {
    const stages = comptime std.enums.values(board.Stage);
    const check = comptime std.fmt.comptimePrint("CHECK (stage BETWEEN {d} AND {d})", .{
        stages[0].number(),
        stages[stages.len - 1].number(),
    });
    try std.testing.expect(std.mem.indexOf(u8, all[4].sql, check) != null);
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
