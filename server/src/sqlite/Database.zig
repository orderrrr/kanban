//! One SQLite connection. Also names the vendored SQLite release and checks
//! the linked library against it.

const std = @import("std");
const c = @import("sqlite3");
const errors = @import("errors.zig");
const Statement = @import("Statement.zig");
const testing = @import("testing.zig");

handle: *c.sqlite3,
/// Whether a progress handler is set: one at a time.
progress_handler_active: bool = false,

/// The SQLite release in `vendor/sqlite`.
pub const version = "3.54.1";

/// How a connection may use its file.
pub const Mode = enum {
    /// Reads and writes, and makes the file if it is missing: the writer, and
    /// the checkpointer, which writes only checkpoints.
    read_write_create,
    /// Only reads, and never makes the file: the readers.
    read_only,
};

/// What a commit's WAL hook asks for: nothing, or a checkpoint now.
pub const WalAction = enum { none, checkpoint };

/// What a checkpoint did: the frames (pages) in the WAL, and those it folded
/// into the file.
pub const Checkpoint = struct {
    frames_wal: u32,
    frames_folded: u32,

    /// Whether it folded the whole WAL.
    pub fn complete(checkpoint: Checkpoint) bool {
        std.debug.assert(checkpoint.frames_folded <= checkpoint.frames_wal);
        return checkpoint.frames_folded == checkpoint.frames_wal;
    }
};

const Database = @This();

comptime {
    // The header and the release named here must be the same, so a new
    // `sqlite3.h` without a matching update here fails the build.
    std.debug.assert(std.mem.eql(u8, c.SQLITE_VERSION, version));
}

/// Opens the file at `path`. Each connection is used by one thread at a time,
/// so SQLite's own lock on it is off (`NOMUTEX`), and its errors come back as
/// extended codes (`EXRESCODE`), which `errors.zig` reads.
pub fn open(path: [:0]const u8, mode: Mode) errors.Error!Database {
    std.debug.assert(path.len > 0);
    const access: c_int = switch (mode) {
        .read_write_create => c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_CREATE,
        .read_only => c.SQLITE_OPEN_READONLY,
    };
    const flags = access | c.SQLITE_OPEN_NOMUTEX | c.SQLITE_OPEN_EXRESCODE;
    var handle: ?*c.sqlite3 = null;
    // No VFS name: SQLite then uses the platform's own file system.
    const code = c.sqlite3_open_v2(path.ptr, &handle, flags, null);
    if (code != c.SQLITE_OK) {
        // SQLite gives a connection even when the open fails (unless memory ran
        // out), and that connection must still be closed. It has no statements,
        // so closing it cannot fail.
        if (handle) |failed| {
            const close_code = c.sqlite3_close(failed);
            std.debug.assert(close_code == c.SQLITE_OK);
        }
        return errors.error_from_code(code);
    }
    std.debug.assert(handle != null);
    return .{ .handle = handle.? };
}

/// Closes the connection. Every statement must be finalized first: SQLite
/// refuses to close a connection with one open, and that is a fault in this code.
pub fn close(database: *Database) void {
    std.debug.assert(!database.progress_handler_active);
    const code = c.sqlite3_close(database.handle);
    std.debug.assert(code == c.SQLITE_OK);
    database.* = undefined;
}

/// Runs `sql`: one or more statements, such as a migration or a setting. Any
/// rows they give are not read. The statements before a failing one have
/// already run, so a caller that needs all or nothing wraps them in a
/// transaction. On a failure, read `message` before the next call on the
/// connection.
pub fn exec(database: *Database, sql: [:0]const u8) errors.Error!void {
    std.debug.assert(sql.len > 0);
    // No callback, so rows are not read. No pointer for the error text either:
    // `message` reads it from the connection, so there is nothing to free.
    const code = c.sqlite3_exec(database.handle, sql.ptr, null, null, null);
    if (code != c.SQLITE_OK) {
        // The connection holds the code `exec` returns, so `message` describes it.
        std.debug.assert(c.sqlite3_extended_errcode(database.handle) == code);
        return errors.error_from_code(code);
    }
}

/// Calls `Context.on_commit(context, pages)` after each commit on this
/// connection in WAL mode, with the pages now in its WAL. It takes the place
/// of SQLite's own auto-checkpoint, which is such a hook too: set
/// `wal_autocheckpoint = 0` first, and setting it again afterwards replaces
/// this hook. When it asks for a checkpoint, a PASSIVE one runs at once,
/// inside the commit, as SQLite's own would. A checkpoint that fails for a
/// reason other than Busy (another checkpoint has the lock), such as an I/O
/// error, a full disk or no memory, is given to
/// `Context.on_checkpoint_failed(context)`: the hook gives SQLite no failure,
/// so the context is the only one that can say so.
pub fn wal_hook_set(database: *Database, comptime Context: type, context: *Context) void {
    std.debug.assert(!database.in_transaction());
    const Hook = struct {
        fn hook(
            context_raw: ?*anyopaque,
            handle: ?*c.sqlite3,
            name: [*c]const u8,
            pages: c_int,
        ) callconv(.c) c_int {
            std.debug.assert(pages >= 1);
            std.debug.assert(handle != null);
            const hook_context: *Context = @ptrCast(@alignCast(context_raw.?));
            const action: WalAction = Context.on_commit(hook_context, @intCast(pages));
            switch (action) {
                .none => return c.SQLITE_OK,
                .checkpoint => {},
            }
            const mode = c.SQLITE_CHECKPOINT_PASSIVE;
            const code = c.sqlite3_wal_checkpoint_v2(handle, name, mode, null, null);
            // The commit has happened, so the hook gives SQLite no failure:
            // the WAL stays as it was, for a later checkpoint. A lock taken
            // by another checkpoint is expected; anything else goes to the
            // context.
            // Misuse is a fault in this code, as in `errors.error_from_code`.
            std.debug.assert(code & errors.primary_code_mask != c.SQLITE_MISUSE);
            switch (code & errors.primary_code_mask) {
                c.SQLITE_OK, c.SQLITE_BUSY => {},
                else => Context.on_checkpoint_failed(hook_context),
            }
            return c.SQLITE_OK;
        }
    };
    const previous = c.sqlite3_wal_hook(database.handle, Hook.hook, context);
    // SQLite gives back the previous hook's argument, not the hook. Its own
    // auto-checkpoint passes its page count, never zero, so null means
    // `wal_autocheckpoint = 0` removed it, and no hook replaces another unseen.
    std.debug.assert(previous == null);
    std.debug.assert(!database.in_transaction());
}

/// Adds `name` to this connection: an SQL function of one argument that gives
/// text. `Function.input_bytes_max` is the longest text it takes (longer is
/// refused as too big), `Function.bytes_max(input_bytes)` gives the bytes its
/// answer may need, which SQLite allocates, and `Function.apply(input,
/// output)` writes the answer into them and gives it. NULL gives NULL; any
/// other value is read as text. It is deterministic and innocuous, so a trigger may call it. Each
/// connection that runs such a trigger needs it: without it the write fails.
pub fn text_function_create(
    database: *Database,
    comptime name: [:0]const u8,
    comptime Function: type,
) errors.Error!void {
    std.debug.assert(!database.in_transaction());
    const Callback = struct {
        fn call(
            context: ?*c.sqlite3_context,
            argument_count: c_int,
            arguments: [*c]?*c.sqlite3_value,
        ) callconv(.c) void {
            std.debug.assert(argument_count == 1);
            const value = arguments[0];
            if (c.sqlite3_value_type(value) == c.SQLITE_NULL) {
                c.sqlite3_result_null(context);
                return;
            }
            // `sqlite3_value_text` before `sqlite3_value_bytes`, as SQLite asks,
            // so the count is of the UTF-8 text.
            const input_start: ?[*]const u8 = c.sqlite3_value_text(value);
            const input_bytes: u32 = @intCast(c.sqlite3_value_bytes(value));
            if (input_bytes > Function.input_bytes_max) {
                c.sqlite3_result_error_toobig(context);
                return;
            }
            // SQLite gives a null pointer when it runs out of memory reading
            // the text, and for empty text.
            const input: []const u8 = if (input_bytes == 0) "" else (input_start orelse {
                c.sqlite3_result_error_nomem(context);
                return;
            })[0..input_bytes];
            // At least one byte: SQLite gives null for an allocation of zero.
            const output_bytes = @max(1, Function.bytes_max(input_bytes));
            const output_start: ?[*]u8 = @ptrCast(c.sqlite3_malloc64(output_bytes));
            const output = (output_start orelse {
                c.sqlite3_result_error_nomem(context);
                return;
            })[0..output_bytes];
            const answer = Function.apply(input, output);
            std.debug.assert(answer.len <= output.len);
            std.debug.assert(answer.ptr == output.ptr);
            // SQLite owns the bytes from here and frees them with `sqlite3_free`.
            c.sqlite3_result_text64(context, answer.ptr, answer.len, c.sqlite3_free, c.SQLITE_UTF8);
        }
    };
    const flags = c.SQLITE_UTF8 | c.SQLITE_DETERMINISTIC | c.SQLITE_INNOCUOUS;
    const code = c.sqlite3_create_function_v2(
        database.handle,
        name,
        1, // nArg: one argument.
        flags,
        null, // pApp: no data of its own.
        Callback.call, // xFunc: a scalar function...
        null, // xStep: ...not an aggregate,
        null, // xFinal: ...so no final step,
        null, // xDestroy: and nothing to free.
    );
    if (code != c.SQLITE_OK) return errors.error_from_code(code);
    std.debug.assert(!database.in_transaction());
}

/// Folds what it can of the WAL into the file, without waiting for readers or
/// for a lock (PASSIVE): it stops at the oldest snapshot a reader still holds,
/// and gives `Busy` at once when another checkpoint has the lock.
pub fn checkpoint_passive(database: *Database) errors.Error!Checkpoint {
    std.debug.assert(!database.in_transaction());
    var frames_wal: c_int = 0;
    var frames_folded: c_int = 0;
    const code = c.sqlite3_wal_checkpoint_v2(
        database.handle,
        null,
        c.SQLITE_CHECKPOINT_PASSIVE,
        &frames_wal,
        &frames_folded,
    );
    if (code != c.SQLITE_OK) {
        std.debug.assert(c.sqlite3_extended_errcode(database.handle) == code);
        return errors.error_from_code(code);
    }
    // Not in WAL mode, both are -1; a connection in WAL mode has read the file.
    std.debug.assert(frames_wal >= 0);
    std.debug.assert(frames_folded >= 0);
    std.debug.assert(frames_folded <= frames_wal);
    return .{
        .frames_wal = @intCast(frames_wal),
        .frames_folded = @intCast(frames_folded),
    };
}

/// Prepares `sql`, exactly one statement. SQL in this code is fixed text, so
/// text after the statement (anything but white space, not even a comment) is
/// a fault in the code, not a failure.
pub fn prepare(database: *Database, sql: [:0]const u8) errors.Error!Statement {
    return database.prepare_flags(sql, 0);
}

/// Prepares `sql` as `prepare` does, for a statement kept until the
/// connection closes: SQLite then keeps its memory out of the small pool it
/// uses for short-lived statements.
pub fn prepare_kept(database: *Database, sql: [:0]const u8) errors.Error!Statement {
    return database.prepare_flags(sql, c.SQLITE_PREPARE_PERSISTENT);
}

fn prepare_flags(database: *Database, sql: [:0]const u8, flags: c_uint) errors.Error!Statement {
    std.debug.assert(sql.len > 0);
    var handle: ?*c.sqlite3_stmt = null;
    var tail: [*c]const u8 = null;
    // The length counts the closing zero, which lets SQLite skip copying the text.
    const length: c_int = @intCast(sql.len + 1);
    const code = c.sqlite3_prepare_v3(database.handle, sql.ptr, length, flags, &handle, &tail);
    if (code != c.SQLITE_OK) {
        // A failed prepare gives no statement, so nothing is left to finalize.
        std.debug.assert(handle == null);
        // The connection holds the code `prepare` returns, so `message` describes it.
        std.debug.assert(c.sqlite3_extended_errcode(database.handle) == code);
        return errors.error_from_code(code);
    }
    // Text with no statement in it (white space or a comment) gives no handle.
    std.debug.assert(handle != null);
    const rest = std.mem.span(@as([*:0]const u8, @ptrCast(tail)));
    std.debug.assert(std.mem.trim(u8, rest, &std.ascii.whitespace).len == 0);
    return .{ .handle = handle.? };
}

/// Starts a transaction that takes the write lock at once, so the reads and the
/// writes inside it see data that no other connection can change until it ends.
pub fn begin_immediate(database: *Database) errors.Error!void {
    std.debug.assert(!database.in_transaction());
    // A BEGIN that fails never opens a transaction.
    errdefer std.debug.assert(!database.in_transaction());
    try database.exec("BEGIN IMMEDIATE");
    std.debug.assert(database.in_transaction());
}

/// Starts a transaction that only reads. In WAL mode its first read fixes the
/// view of the file, so every read inside it sees the same committed state,
/// while the writer goes on.
pub fn begin_read(database: *Database) errors.Error!void {
    std.debug.assert(!database.in_transaction());
    errdefer std.debug.assert(!database.in_transaction());
    try database.exec("BEGIN DEFERRED");
    std.debug.assert(database.in_transaction());
}

/// Makes the open transaction's changes last. On a failure the transaction may
/// still be open; call `rollback`, which is safe either way.
pub fn commit(database: *Database) errors.Error!void {
    std.debug.assert(database.in_transaction());
    try database.exec("COMMIT");
    std.debug.assert(!database.in_transaction());
}

/// Undoes the open transaction's changes, if SQLite has not already undone them.
pub fn rollback(database: *Database) errors.Error!void {
    // After some failures (a full disk, an I/O error, a busy file) SQLite rolls
    // the whole transaction back itself, so it may already be closed.
    if (database.in_transaction()) {
        try database.exec("ROLLBACK");
        std.debug.assert(!database.in_transaction());
    } else {
        // SQLite has already rolled the transaction back; nothing is left to undo.
    }
}

/// The full path of the connection's file, as SQLite resolved it when it opened,
/// or null for a database in memory. SQLite owns the text; it stays valid until
/// the connection is closed.
pub fn filename(database: *const Database) ?[:0]const u8 {
    const name = c.sqlite3_db_filename(database.handle, "main");
    // "main" is always a database of an open connection.
    std.debug.assert(name != null);
    const path = std.mem.span(name);
    // SQLite gives an empty name for a database in memory.
    if (path.len == 0) return null;
    return path;
}

/// Whether a transaction is open. SQLite reports the opposite, "autocommit".
pub fn in_transaction(database: *const Database) bool {
    return c.sqlite3_get_autocommit(database.handle) == 0;
}

/// The pages this connection has read since it opened that its own cache did
/// not hold (`SQLITE_DBSTATUS_CACHE_MISS`): each came from the database file
/// or its WAL, through the system's file cache or from the disk.
pub fn cache_miss_count(database: *const Database) u64 {
    var current: i64 = 0;
    var highwater: i64 = 0;
    const option = c.SQLITE_DBSTATUS_CACHE_MISS;
    // Read only: a caller takes the difference of two readings.
    const reset = 0;
    const result = c.sqlite3_db_status64(database.handle, option, &current, &highwater, reset);
    // The option is one SQLite knows, on an open connection.
    std.debug.assert(result == c.SQLITE_OK);
    std.debug.assert(current >= 0);
    // SQLite keeps no highwater for this count.
    std.debug.assert(highwater == 0);
    return @intCast(current);
}

/// One finished statement, as SQLite's profile hook gives it: its SQL as it
/// was prepared, valid only during the call, and how long it ran, from its
/// first step to its last, the caller's time between steps included.
/// SQLite measures it on the wall clock, to the millisecond.
pub const StatementTime = struct { sql: []const u8, duration_nanoseconds: u64 };

/// Calls `on_statement` with `context` as each statement on this connection
/// finishes (`SQLITE_TRACE_PROFILE`), until `profile_clear`. A trigger's
/// work counts in the statement that fired it. A virtual table's own
/// statements (FTS5's) are reported too, and also count in the statement
/// that ran them; COMMIT includes FTS5's flush of its pending rows. The WAL
/// hook, and any checkpoint it runs, comes after and counts in none.
pub fn profile_set(
    database: *Database,
    comptime Context: type,
    context: *Context,
    comptime on_statement: fn (*Context, *const StatementTime) void,
) void {
    const hook = struct {
        fn call(
            mask: c_uint,
            raw: ?*anyopaque,
            statement: ?*anyopaque,
            elapsed: ?*anyopaque,
        ) callconv(.c) c_int {
            std.debug.assert(mask == c.SQLITE_TRACE_PROFILE);
            const nanoseconds: *const i64 = @ptrCast(@alignCast(elapsed.?));
            // The wall clock can step back during a statement.
            const duration_nanoseconds: u64 = @intCast(@max(0, nanoseconds.*));
            const sql = c.sqlite3_sql(@ptrCast(statement.?));
            std.debug.assert(sql != null);
            const time: StatementTime = .{
                .sql = std.mem.span(sql),
                .duration_nanoseconds = duration_nanoseconds,
            };
            on_statement(@ptrCast(@alignCast(raw.?)), &time);
            // The hook's answer is unused for a profile.
            return 0;
        }
    };
    const mask: c_uint = c.SQLITE_TRACE_PROFILE;
    const result = c.sqlite3_trace_v2(database.handle, mask, &hook.call, context);
    // The mask and the handle are good, so SQLite has no reason to refuse.
    std.debug.assert(result == c.SQLITE_OK);
}

/// Stops the calls `profile_set` started.
pub fn profile_clear(database: *Database) void {
    const result = c.sqlite3_trace_v2(database.handle, 0, null, null);
    // No mask and no hook: SQLite has no reason to refuse.
    std.debug.assert(result == c.SQLITE_OK);
}

/// Calls `Context.on_progress(context)` about every `instruction_count`
/// steps of SQLite's virtual machine on this connection, until
/// `progress_handler_clear`. The steps of the statements a virtual table runs
/// for its own reads count too, so FTS5's work inside one step of a MATCH
/// is seen. When it gives true, the statement running fails with
/// `error.Interrupt`; the connection stays usable. One handler at a time.
pub fn progress_handler_set(
    database: *Database,
    comptime Context: type,
    context: *Context,
    instruction_count: u31,
) void {
    std.debug.assert(instruction_count >= 1);
    std.debug.assert(!database.progress_handler_active);
    const Handler = struct {
        fn call(raw: ?*anyopaque) callconv(.c) c_int {
            const handler_context: *Context = @ptrCast(@alignCast(raw.?));
            return @intFromBool(Context.on_progress(handler_context));
        }
    };
    c.sqlite3_progress_handler(database.handle, instruction_count, Handler.call, context);
    database.progress_handler_active = true;
}

/// Stops the calls `progress_handler_set` started.
pub fn progress_handler_clear(database: *Database) void {
    std.debug.assert(database.progress_handler_active);
    c.sqlite3_progress_handler(database.handle, 0, null, null);
    database.progress_handler_active = false;
}

/// SQLite's message about the most recent call on this connection, for the
/// log, or null when that call worked. Read it straight after the failed call:
/// the next call on the connection replaces it.
pub fn message(database: *const Database) ?[]const u8 {
    if (c.sqlite3_errcode(database.handle) == c.SQLITE_OK) return null;
    const text = std.mem.span(c.sqlite3_errmsg(database.handle));
    std.debug.assert(text.len > 0);
    return text;
}

/// The version of the SQLite library linked into this binary.
pub fn linked_version() []const u8 {
    const linked = std.mem.span(c.sqlite3_libversion());
    std.debug.assert(linked.len > 0);
    // Pairs with the comptime check on the header: the library linked in is
    // the release the header describes.
    std.debug.assert(std.mem.eql(u8, linked, version));
    return linked;
}

test "a new file opens and closes" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");

    var database = try Database.open(path, .read_write_create);
    database.close();
    try directory.dir.access(std.testing.io, "board.db", .{
        .follow_symlinks = true,
        .read = false,
        .write = false,
        .execute = false,
    });
}

test "a file that exists opens read-only" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");

    var writer = try Database.open(path, .read_write_create);
    writer.close();
    var reader = try Database.open(path, .read_only);
    reader.close();
}

// A new connection's cache is empty, so its first read of a table, the
// schema's page included, is a miss.
test "a connection counts the pages its cache did not hold" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    {
        var writer = try Database.open(path, .read_write_create);
        defer writer.close();
        try writer.exec("CREATE TABLE note (text TEXT); INSERT INTO note VALUES ('a');");
    }

    var reader = try Database.open(path, .read_only);
    defer reader.close();
    const miss_count_before = reader.cache_miss_count();
    var notes = try reader.prepare("SELECT text FROM note");
    defer notes.finalize();
    try std.testing.expectEqual(.row, try notes.step());
    const miss_count_cold = reader.cache_miss_count();
    try std.testing.expect(miss_count_cold > miss_count_before);
    // The same page again comes from the cache: no new miss.
    notes.reset();
    try std.testing.expectEqual(.row, try notes.step());
    try std.testing.expectEqual(miss_count_cold, reader.cache_miss_count());
}

// Each statement that finishes is reported once, with its SQL; after the
// hook is taken away, none is.
test "a connection reports each finished statement" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    const Seen = struct {
        count: u32 = 0,
        last_create: bool = false,
        fn on_statement(seen: *@This(), time: *const StatementTime) void {
            seen.count += 1;
            seen.last_create = std.mem.startsWith(u8, time.sql, "CREATE TABLE note");
        }
    };
    var seen: Seen = .{};
    database.profile_set(Seen, &seen, Seen.on_statement);
    try database.exec("CREATE TABLE note (text TEXT)");
    try std.testing.expectEqual(1, seen.count);
    try std.testing.expect(seen.last_create);
    database.profile_clear();
    try database.exec("INSERT INTO note VALUES ('a')");
    try std.testing.expectEqual(1, seen.count);
}

test "a missing file cannot be opened read-only" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "missing.db");

    try std.testing.expectError(error.CantOpen, Database.open(path, .read_only));
}

test "a file in a missing directory cannot be made" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "missing/board.db");

    try std.testing.expectError(error.CantOpen, Database.open(path, .read_write_create));
}

test "exec runs several statements in one call" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.exec("CREATE TABLE first (value INTEGER); CREATE TABLE second (value INTEGER);");
    // Each insert succeeds only if its table was made.
    try database.exec("INSERT INTO first VALUES (1); INSERT INTO second VALUES (2);");
}

test "exec refuses bad SQL and keeps SQLite's message" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try std.testing.expectError(error.Other, database.exec("CREATE TABLE;"));
    try std.testing.expect(std.mem.indexOf(u8, database.message().?, "syntax error") != null);
}

test "a rolled-back transaction leaves nothing behind" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.exec("CREATE TABLE row (number INTEGER)");
    try database.begin_immediate();
    try database.exec("INSERT INTO row VALUES (1)");
    try database.rollback();

    try std.testing.expectEqual(0, try count_rows(&database));
}

test "a committed transaction stays after the file is opened again" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    {
        var database = try Database.open(path, .read_write_create);
        defer database.close();

        try database.exec("CREATE TABLE row (number INTEGER)");
        try database.begin_immediate();
        try database.exec("INSERT INTO row VALUES (1)");
        try database.commit();
    }

    var database = try Database.open(path, .read_only);
    defer database.close();

    try std.testing.expectEqual(1, try count_rows(&database));
}

test "a rollback after a full disk leaves nothing behind" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    // A file of at most a few pages stands in for a full disk.
    try database.exec("CREATE TABLE row (number INTEGER, padding TEXT)");
    try database.exec("PRAGMA max_page_count = 4");
    try database.begin_immediate();
    const full = for (0..1_000) |_| {
        database.exec("INSERT INTO row VALUES (1, printf('%.1000c', 'x'))") catch |err| {
            break err;
        };
    } else unreachable; // A thousand rows of 1000 bytes never fit in 4 pages.
    try std.testing.expectEqual(error.Full, full);
    try database.rollback();

    try std.testing.expectEqual(0, try count_rows(&database));
}

test "a second rollback returns cleanly" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    try database.begin_immediate();
    try database.rollback();
    try database.rollback();
}

test "a second connection cannot start writing while the first holds the lock" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var first = try Database.open(path, .read_write_create);
    defer first.close();
    var second = try Database.open(path, .read_write_create);
    defer second.close();

    // Neither connection waits for a lock yet, so the second fails at once.
    try first.begin_immediate();
    try std.testing.expectError(error.Busy, second.begin_immediate());
    try first.rollback();
    try second.begin_immediate();
    try second.rollback();
}

/// The number of rows in the test table `row`.
fn count_rows(database: *Database) errors.Error!i64 {
    var count = try database.prepare("SELECT count(*) FROM row");
    defer count.finalize();

    const result = try count.step();
    std.debug.assert(result == .row);
    return count.column_integer(0);
}

test "a file's name is its full path, and a database in memory has none" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    const name = database.filename() orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.fs.path.isAbsolute(name));
    try std.testing.expect(std.mem.endsWith(u8, name, path));

    var memory = try Database.open(":memory:", .read_write_create);
    defer memory.close();

    try std.testing.expectEqual(null, memory.filename());
}

test "the linked library is the vendored release" {
    try std.testing.expectEqualStrings(version, linked_version());
}

/// A text function for the tests: ASCII in upper case, other bytes as they are.
const TestUpper = struct {
    pub const input_bytes_max: u32 = 64;

    pub fn bytes_max(input_bytes: u32) u32 {
        return input_bytes;
    }

    pub fn apply(input: []const u8, output: []u8) []const u8 {
        return std.ascii.upperString(output[0..input.len], input);
    }
};

test "a text function answers in queries and triggers, and NULL gives NULL" {
    var database = try Database.open(":memory:", .read_write_create);
    defer database.close();

    try database.text_function_create("test_upper", TestUpper);
    try database.exec(
        \\CREATE TABLE note (text TEXT);
        \\CREATE TABLE shout (text TEXT);
        \\CREATE TRIGGER note_shout AFTER INSERT ON note BEGIN
        \\  INSERT INTO shout VALUES (test_upper(NEW.text));
        \\END;
        \\INSERT INTO note VALUES ('Hello é'), (''), (NULL), (42);
    );
    var rows = try database.prepare("SELECT quote(text) FROM shout ORDER BY rowid");
    defer rows.finalize();

    for ([_][]const u8{ "'HELLO é'", "''", "NULL", "'42'" }) |expected| {
        try std.testing.expectEqual(.row, try rows.step());
        try std.testing.expectEqualStrings(expected, rows.column_text(0));
    }
    try std.testing.expectEqual(.done, try rows.step());
}

test "a trigger that calls a function the connection lacks fails the write" {
    var database = try Database.open(":memory:", .read_write_create);
    defer database.close();

    try database.exec(
        \\CREATE TABLE note (text TEXT);
        \\CREATE TRIGGER note_check AFTER INSERT ON note BEGIN
        \\  SELECT test_upper(NEW.text);
        \\END;
    );
    try std.testing.expectError(error.Other, database.exec("INSERT INTO note VALUES ('a')"));
    const said = database.message() orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.indexOf(u8, said, "no such function: test_upper") != null);
}

test "the linked library has FTS5, which the search index needs" {
    var database = try Database.open(":memory:", .read_write_create);
    defer database.close();

    var statement = try database.prepare("SELECT sqlite_compileoption_used('ENABLE_FTS5')");
    defer statement.finalize();

    try std.testing.expectEqual(.row, try statement.step());
    try std.testing.expectEqual(1, statement.column_integer(0));
}

/// A progress handler for the tests: it counts its calls, and says stop from
/// call `call_count_stop` on.
const TestProgress = struct {
    call_count: u32 = 0,
    call_count_stop: u32,

    pub fn on_progress(progress: *TestProgress) bool {
        progress.call_count += 1;
        return progress.call_count >= progress.call_count_stop;
    }
};

// A search index of 2,000 rows, each "comment" and its number; a match on a
// common trigram reads them all. (That FTS5's own reads reach the handler as
// well was measured on the full board, not proved here.)
test "a progress handler that says stop interrupts a statement" {
    var database = try Database.open(":memory:", .read_write_create);
    defer database.close();

    try database.exec("CREATE VIRTUAL TABLE note USING fts5(text, tokenize = 'trigram');" ++
        "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000) " ++
        "INSERT INTO note SELECT 'comment ' || i FROM n");

    var count = try database.prepare("SELECT count(*) FROM note WHERE note MATCH '\"omm\"'");
    defer count.finalize();

    var progress: TestProgress = .{ .call_count_stop = 1 };
    {
        database.progress_handler_set(TestProgress, &progress, 1);
        defer database.progress_handler_clear();

        try std.testing.expectError(error.Interrupt, count.step());
        try std.testing.expectEqual(1, progress.call_count);
        count.reset();
        // Stopped later, at the handler's 50th call, it is interrupted as well.
        progress = .{ .call_count_stop = 50 };
        try std.testing.expectError(error.Interrupt, count.step());
        try std.testing.expectEqual(50, progress.call_count);
        count.reset();
    }

    // Cleared, the handler is not called, and the connection answers.
    const call_count_cleared = progress.call_count;
    try std.testing.expectEqual(.row, try count.step());
    try std.testing.expectEqual(2000, count.column_integer(0));
    try std.testing.expectEqual(call_count_cleared, progress.call_count);
}

/// What the tests' WAL hook saw: each commit's pages, the largest, the
/// checkpoints that failed, and whether it asks for a checkpoint at every
/// commit.
const TestWal = struct {
    commit_count: u32 = 0,
    pages_max: u32 = 0,
    checkpoint_count_failed: u32 = 0,
    checkpoint_always: bool,

    pub fn on_commit(wal: *TestWal, pages: u32) WalAction {
        wal.commit_count += 1;
        wal.pages_max = @max(wal.pages_max, pages);
        if (wal.checkpoint_always) return .checkpoint;
        return .none;
    }

    pub fn on_checkpoint_failed(wal: *TestWal) void {
        wal.checkpoint_count_failed += 1;
    }
};

/// The inserts `test_wal_run` makes, each its own commit.
const test_insert_count: u32 = 20;

/// A WAL file with its own auto-checkpoint off, a table, and `wal` as its
/// hook; `test_insert_count` inserts, each its own commit.
fn test_wal_run(database: *Database, wal: *TestWal) !void {
    try database.exec("PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0");
    try database.exec("CREATE TABLE row (number INTEGER)");
    database.wal_hook_set(TestWal, wal);
    for (0..test_insert_count) |_| try database.exec("INSERT INTO row VALUES (1)");
}

// With no checkpoint, the WAL grows with every commit, and the hook sees each
// one; a passive checkpoint then folds every frame into the file.
test "the WAL hook sees each commit, and a passive checkpoint folds the WAL" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    var wal: TestWal = .{ .checkpoint_always = false };
    try test_wal_run(&database, &wal);
    try std.testing.expectEqual(test_insert_count, wal.commit_count);
    try std.testing.expect(wal.pages_max >= test_insert_count);
    const checkpoint = try database.checkpoint_passive();
    try std.testing.expect(checkpoint.frames_wal >= test_insert_count);
    try std.testing.expect(checkpoint.complete());
}

// A hook that asks for a checkpoint at each commit folds the WAL inside the
// commit, so the next commit starts the WAL again and it never grows.
test "a hook that asks for a checkpoint keeps the WAL small" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = testing.temporary_path(&buffer, &directory, "board.db");
    var database = try Database.open(path, .read_write_create);
    defer database.close();

    var wal: TestWal = .{ .checkpoint_always = true };
    try test_wal_run(&database, &wal);
    try std.testing.expectEqual(test_insert_count, wal.commit_count);
    // The first insert's WAL also holds the table's creation (the schema page
    // and the table's root, which is its one leaf): 3 pages. Each later
    // insert, after a fold, writes 1. So 4 leaves a page of room; without the
    // folds the WAL passes `test_insert_count` (the test above).
    try std.testing.expect(wal.pages_max <= 4);
    try std.testing.expectEqual(0, wal.checkpoint_count_failed);
}
