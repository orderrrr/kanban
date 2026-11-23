//! The ticket changes. Each runs in one transaction on the writer: its checks
//! in the order of `board.refusal.order`, then its writes, then the commit, or
//! nothing at all.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const Store = @import("Store.zig");
const Ticket = @import("Ticket.zig");
const Diagnostics = @import("Diagnostics.zig");
const Connection = @import("Connection.zig");
const Statements = @import("Statements.zig");
const row = @import("row.zig");

/// A failure any change can give: SQLite's, or a damaged file.
pub const Failure = Connection.Error;

/// A UTC time as `Date.toISOString` writes it: `2026-11-23T10:00:00.000Z`.
/// The caller gives the time of each change, so tests can fix it.
pub const Time = [24]u8;

/// A schedule as the request gives it, both dates as text, not yet checked.
pub const Dates = struct { start: []const u8, due: []const u8 };

/// A ticket to make, as the request gives it.
pub const New = struct {
    /// Null at the top level; never 0, which is no ticket's number.
    parent: ?u32,
    /// Not yet cleaned.
    name: []const u8,
    /// Null for no schedule.
    dates: ?Dates,
};

/// What `create` can refuse, and its failures.
pub const CreateError = error{
    NotFound,
    Blank,
    TooLong,
    BadSchedule,
    TicketLimit,
    DepthLimit,
} || Failure;

/// Makes a ticket at the end of Backlog under `new.parent`, at time `now`, and
/// gives it back in `ticket`. Refused, in order: a parent not on the board
/// (`NotFound`), the name's rules, the schedule's, then the limits: the board
/// is full or out of numbers (`TicketLimit`), or the parent is at the deepest
/// level (`DepthLimit`).
pub fn create(store: *Store, new: *const New, now: *const Time, ticket: *Ticket) CreateError!void {
    assert_time(now);
    if (new.parent) |parent| std.debug.assert(parent >= 1);
    try store.writer.change(create_locked, .{ new, now, ticket });
}

/// The part of `create` inside its transaction, the commit included.
fn create_locked(
    writer: *Connection,
    new: *const New,
    now: *const Time,
    ticket: *Ticket,
) CreateError!void {
    std.debug.assert(writer.database.in_transaction());
    const parent_depth: u8 = if (new.parent) |parent| try depth_of(writer, parent) else 0;
    const name = try board.text.clean_name(new.name);
    const schedule = try schedule_of(if (new.dates) |*dates| dates else null);
    const ticket_count = try writer.count(.totals_tickets, &.{});
    const number_last = try writer.count_or_null(.number_last, &.{}) orelse 0;
    // Every ticket on the board took a number, and none was given twice.
    if (ticket_count > number_last) return error.Corrupt;
    if (ticket_count >= board.limits.ticket_count_max) return error.TicketLimit;
    if (number_last >= board.limits.generated_number_max) return error.TicketLimit;
    if (parent_depth >= board.limits.depth_max) return error.DepthLimit;

    const place_parent: i64 = new.parent orelse Statements.parent_top;
    const stage: board.Stage = .backlog;
    var last_buffer: [board.limits.rank_bytes_max]u8 = undefined;
    const last = try rank_last(writer, place_parent, stage, &last_buffer);
    var rank_buffer: [board.limits.rank_bytes_max]u8 = undefined;
    // A count past the last key gives four characters for millions of creates
    // at one end. After that, or after a long key that the tickets past it left
    // last, there is no key: the column needs a re-key, which only moves do
    // yet, so the board refuses as a damaged file would.
    const rank = board.rank.key_between(.{ .low = last, .high = null }, &rank_buffer) orelse {
        return error.Corrupt;
    };

    const date_values = schedule_values(&schedule);
    const insert = writer.statements.get(.ticket_insert);
    defer insert.reset();
    try insert.bind_all(&.{
        if (new.parent) |parent| .{ .integer = parent } else .null,
        .{ .integer = parent_depth + 1 },
        .{ .integer = stage.number() },
        .{ .text = rank },
        .{ .text = name },
        date_values[0],
        date_values[1],
        .{ .text = now },
    });
    if (try insert.step() != .row) return error.Corrupt;
    try ticket.read(insert);
    if (try insert.step() != .done) return error.Corrupt;
    // The row read back is the one written, at a number never given before.
    std.debug.assert(ticket.number > number_last);
    std.debug.assert(std.meta.eql(ticket.parent, new.parent));
    std.debug.assert(ticket.stage == stage);
    std.debug.assert(std.mem.eql(u8, ticket.name(), name));
    std.debug.assert(std.meta.eql(ticket.schedule, schedule));

    try writer.run(.stage_count_add, &.{
        .{ .integer = place_parent },
        .{ .integer = stage.number() },
        .{ .integer = 1 },
    });
    try writer.run(.totals_tickets_add, &.{.{ .integer = 1 }});
    try writer.database.commit();
}

/// What `rename` can refuse, and its failures.
pub const RenameError = error{ NotFound, Blank, TooLong } || Failure;

/// Renames ticket `number` to `name` at time `now`, and gives it back in
/// `ticket`. Refused, in order: a ticket not on the board (`NotFound`), then
/// the name's rules.
pub fn rename(
    store: *Store,
    number: u32,
    name: []const u8,
    now: *const Time,
    ticket: *Ticket,
) RenameError!void {
    std.debug.assert(number >= 1);
    assert_time(now);
    try store.writer.change(rename_locked, .{ number, name, now, ticket });
}

/// The part of `rename` inside its transaction, the commit included.
fn rename_locked(
    writer: *Connection,
    number: u32,
    name: []const u8,
    now: *const Time,
    ticket: *Ticket,
) RenameError!void {
    std.debug.assert(writer.database.in_transaction());
    // Only for `NotFound`, the first refusal in order; a rename keeps the depth.
    _ = try depth_of(writer, number);
    const name_clean = try board.text.clean_name(name);
    try update(writer, .ticket_rename, &.{
        .{ .integer = number },
        .{ .text = name_clean },
        .{ .text = now },
    }, ticket);
    std.debug.assert(ticket.number == number);
    std.debug.assert(std.mem.eql(u8, ticket.name(), name_clean));
    try writer.database.commit();
}

/// What `set_schedule` can refuse, and its failures.
pub const SetScheduleError = error{ NotFound, BadSchedule } || Failure;

/// Schedules ticket `number` from `dates.start` to `dates.due`, or clears its
/// schedule when `dates` is null, at time `now`, and gives it back in
/// `ticket`. Refused, in order: a ticket not on the board (`NotFound`), then
/// dates that are not real or out of order (`BadSchedule`).
pub fn set_schedule(
    store: *Store,
    number: u32,
    dates: ?*const Dates,
    now: *const Time,
    ticket: *Ticket,
) SetScheduleError!void {
    std.debug.assert(number >= 1);
    assert_time(now);
    try store.writer.change(set_schedule_locked, .{ number, dates, now, ticket });
}

/// The part of `set_schedule` inside its transaction, the commit included.
fn set_schedule_locked(
    writer: *Connection,
    number: u32,
    dates: ?*const Dates,
    now: *const Time,
    ticket: *Ticket,
) SetScheduleError!void {
    std.debug.assert(writer.database.in_transaction());
    // Only for `NotFound`, the first refusal in order.
    _ = try depth_of(writer, number);
    const schedule = try schedule_of(dates);
    const date_values = schedule_values(&schedule);
    try update(writer, .ticket_set_schedule, &.{
        .{ .integer = number },
        date_values[0],
        date_values[1],
        .{ .text = now },
    }, ticket);
    std.debug.assert(ticket.number == number);
    std.debug.assert(std.meta.eql(ticket.schedule, schedule));
    try writer.database.commit();
}

/// What `set_description` can refuse, and its failures.
pub const SetDescriptionError = error{ NotFound, TooLong } || Failure;

/// Sets the description of ticket `number` to `description`, trimmed, at time
/// `now`, and gives it back in `ticket`. Text that trims to nothing clears it.
/// Refused, in order: a ticket not on the board (`NotFound`), then a
/// description over the limit (`TooLong`).
pub fn set_description(
    store: *Store,
    number: u32,
    description: []const u8,
    now: *const Time,
    ticket: *Ticket,
) SetDescriptionError!void {
    std.debug.assert(number >= 1);
    assert_time(now);
    try store.writer.change(set_description_locked, .{ number, description, now, ticket });
}

/// The part of `set_description` inside its transaction, the commit included.
fn set_description_locked(
    writer: *Connection,
    number: u32,
    description: []const u8,
    now: *const Time,
    ticket: *Ticket,
) SetDescriptionError!void {
    std.debug.assert(writer.database.in_transaction());
    // Only for `NotFound`, the first refusal in order.
    _ = try depth_of(writer, number);
    const description_clean = try board.text.clean_description(description);
    try update(writer, .ticket_set_description, &.{
        .{ .integer = number },
        .{ .text = description_clean },
        .{ .text = now },
    }, ticket);
    std.debug.assert(ticket.number == number);
    std.debug.assert(std.mem.eql(u8, ticket.description(), description_clean));
    try writer.database.commit();
}

/// The schedule `dates` give: none when null, or real dates in order.
fn schedule_of(dates: ?*const Dates) error{BadSchedule}!board.Schedule {
    const given = dates orelse return .none;
    return board.Schedule.parse_dates(.{ .start = given.start, .due = given.due });
}

/// The start and due values to bind for `schedule`: two nulls for none. The
/// text points into `schedule`, which must outlive the step.
fn schedule_values(schedule: *const board.Schedule) [2]sqlite.Statement.Value {
    return switch (schedule.*) {
        .none => .{ .null, .null },
        .dates => |*dates| .{ .{ .text = &dates.start }, .{ .text = &dates.due } },
    };
}

/// Runs `statement_name`, an `UPDATE` of one ticket that gives it back, with
/// `values` bound, and reads the ticket into `ticket`. The caller found the
/// ticket in the same transaction, so anything but exactly one row means a
/// damaged file: `Corrupt`.
fn update(
    writer: *Connection,
    statement_name: Statements.Name,
    values: []const sqlite.Statement.Value,
    ticket: *Ticket,
) Failure!void {
    std.debug.assert(writer.database.in_transaction());
    const statement = writer.statements.get(statement_name);
    defer statement.reset();
    try statement.bind_all(values);
    if (try statement.step() != .row) return error.Corrupt;
    try ticket.read(statement);
    if (try statement.step() != .done) return error.Corrupt;
}

/// The depth of ticket `number`, or `NotFound`.
fn depth_of(writer: *Connection, number: u32) (error{NotFound} || Failure)!u8 {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(number >= 1);
    const depth = try writer.count_or_null(.ticket_depth, &.{.{ .integer = number }}) orelse {
        return error.NotFound;
    };
    if (depth < 1) return error.Corrupt;
    if (depth > board.limits.depth_max) return error.Corrupt;
    return @intCast(depth);
}

/// The last key in `stage` under `parent` (`parent_top` at the top), copied
/// into `buffer`, or null for an empty column.
fn rank_last(
    writer: *Connection,
    parent: i64,
    stage: board.Stage,
    buffer: *[board.limits.rank_bytes_max]u8,
) Failure!?[]const u8 {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(parent >= 0);
    const statement = writer.statements.get(.rank_last);
    defer statement.reset();
    try statement.bind_all(&.{
        .{ .integer = parent },
        .{ .integer = stage.number() },
        .{ .integer = Statements.ticket_none },
    });
    if (try statement.step() == .done) return null;
    const bytes = try row.rank(statement, 0, buffer);
    if (try statement.step() != .done) return error.Corrupt;
    std.debug.assert(board.rank.is_key(buffer[0..bytes]));
    return buffer[0..bytes];
}

/// A time is written as `Date.toISOString` writes it.
fn assert_time(time: *const Time) void {
    std.debug.assert(time[10] == 'T');
    std.debug.assert(time[23] == 'Z');
}

/// The time the tests make every change at.
const test_now: Time = "2026-11-23T10:00:00.000Z".*;

/// A store on a new file in `directory`, for a test.
fn test_store_open(store: *Store, directory: *std.testing.TmpDir) !void {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, directory, "board.db");
    var diagnostics: Diagnostics = .{};
    try store.open(path, 1, &diagnostics);
}

test "a ticket is made at the top level and under a parent" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    var top: Ticket = undefined;
    const new: New = .{ .parent = null, .name = "  Login page\n", .dates = null };
    try create(&store, &new, &test_now, &top);
    try std.testing.expectEqual(1, top.number);
    try std.testing.expectEqual(null, top.parent);
    try std.testing.expectEqual(board.Stage.backlog, top.stage);
    try std.testing.expectEqualStrings("Login page", top.name());
    try std.testing.expectEqual(board.Schedule.none, top.schedule);
    try std.testing.expectEqualStrings("", top.description());

    var sub: Ticket = undefined;
    const dates: Dates = .{ .start = "2026-11-24", .due = "2026-11-30" };
    try create(&store, &.{ .parent = 1, .name = "Form", .dates = dates }, &test_now, &sub);
    try std.testing.expectEqual(2, sub.number);
    try std.testing.expectEqual(1, sub.parent.?);
    try std.testing.expectEqualStrings("2026-11-24", &sub.schedule.dates.start);
    try std.testing.expectEqualStrings("2026-11-30", &sub.schedule.dates.due);
}

/// Of the refusals a request breaks, the one the board gives: the first in
/// `board.refusal.order`.
fn first_in_order(refusals: []const board.refusal.Refusal) board.refusal.Refusal {
    std.debug.assert(refusals.len >= 1);
    for (board.refusal.order) |refusal| {
        if (std.mem.indexOfScalar(board.refusal.Refusal, refusals, refusal) != null) return refusal;
    }
    unreachable; // Every refusal is in the order.
}

// One case for each refusal `create` can give before the limits, which have
// their own tests, and one for each pair of neighbours in the error order:
// the refusal expected is the first in `board.refusal.order` of those broken.
test "a ticket is refused for a missing parent, its name or its schedule, in order" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    const bad_dates: Dates = .{ .start = "2026-02-30", .due = "2026-03-01" };
    const late_start: Dates = .{ .start = "2026-11-25", .due = "2026-11-24" };
    const too_long_bytes: [board.limits.name_chars_max + 1]u8 = @splat('x');
    const too_long: []const u8 = &too_long_bytes;
    const Case = struct { new: New, broken: []const board.refusal.Refusal };
    const top = null;
    const cases = [_]Case{
        .{ .new = .{ .parent = 99, .name = "Form", .dates = null }, .broken = &.{
            error.NotFound,
        } },
        .{ .new = .{ .parent = top, .name = " \t\r\n", .dates = null }, .broken = &.{
            error.Blank,
        } },
        .{ .new = .{ .parent = top, .name = too_long, .dates = null }, .broken = &.{
            error.TooLong,
        } },
        .{ .new = .{ .parent = top, .name = "Form", .dates = bad_dates }, .broken = &.{
            error.BadSchedule,
        } },
        .{ .new = .{ .parent = top, .name = "Form", .dates = late_start }, .broken = &.{
            error.BadSchedule,
        } },
        .{ .new = .{ .parent = 99, .name = "", .dates = null }, .broken = &.{
            error.Blank, error.NotFound,
        } },
        .{ .new = .{ .parent = top, .name = "", .dates = bad_dates }, .broken = &.{
            error.BadSchedule, error.Blank,
        } },
        .{ .new = .{ .parent = top, .name = too_long, .dates = bad_dates }, .broken = &.{
            error.BadSchedule, error.TooLong,
        } },
    };
    var ticket: Ticket = undefined;
    for (&cases) |*case| {
        const refusal = first_in_order(case.broken);
        try std.testing.expectError(refusal, create(&store, &case.new, &test_now, &ticket));
    }
    // Nothing refused was made, and no number was used.
    try create(&store, &.{ .parent = null, .name = "Form", .dates = null }, &test_now, &ticket);
    try std.testing.expectEqual(1, ticket.number);
}

// A failure after the insert (here a trigger on the counts) undoes the insert
// too: the next ticket gets the first number.
test "a create that fails after its insert leaves nothing behind" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    try store.writer.database.exec("CREATE TRIGGER fail BEFORE INSERT ON stage_count " ++
        "BEGIN SELECT RAISE(ABORT, 'refused by the test'); END");
    var ticket: Ticket = undefined;
    const new: New = .{ .parent = null, .name = "Form", .dates = null };
    try std.testing.expectError(error.Constraint, create(&store, &new, &test_now, &ticket));
    try store.writer.database.exec("DROP TRIGGER fail");
    try create(&store, &new, &test_now, &ticket);
    try std.testing.expectEqual(1, ticket.number);
}

/// `piece` written `count` times, for test text at a limit. It fills a fixed
/// array, so even a description's 4,001 characters build quickly.
fn test_repeated(comptime piece: []const u8, comptime count: u32) *const [piece.len * count]u8 {
    @setEvalBranchQuota(10 * piece.len * count);
    var text: [piece.len * count]u8 = undefined;
    for (0..count) |index| @memcpy(text[index * piece.len ..][0..piece.len], piece);
    const result = text;
    return &result;
}

/// SQL that sets the board's ticket count to `count`, for the limit tests.
fn test_set_ticket_count(comptime count: u32) [:0]const u8 {
    return std.fmt.comptimePrint("UPDATE totals SET tickets = {d}", .{count});
}

/// SQL that sets the last number given to `number`, for the limit tests.
fn test_set_number_last(comptime number: u32) [:0]const u8 {
    return std.fmt.comptimePrint(
        "UPDATE sqlite_sequence SET seq = {d} WHERE name = 'ticket'",
        .{number},
    );
}

// The count and the last number are set by SQL, so the test needs no million
// creates. They are set together, as with no removals: more tickets than
// numbers given would be `Corrupt`.
test "the millionth ticket is made and the next is refused" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    const new: New = .{ .parent = null, .name = "Form", .dates = null };
    try create(&store, &new, &test_now, &ticket);
    const below = board.limits.ticket_count_max - 1;
    try store.writer.database.exec(comptime test_set_ticket_count(below));
    try store.writer.database.exec(comptime test_set_number_last(below));
    try create(&store, &new, &test_now, &ticket);
    try std.testing.expectEqual(board.limits.ticket_count_max, ticket.number);
    try std.testing.expectError(error.TicketLimit, create(&store, &new, &test_now, &ticket));
}

// The last number is set by SQL, one below the largest, so the test needs no
// hundred million creates.
test "number 99,999,999 is given and the next is refused" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    const new: New = .{ .parent = null, .name = "Form", .dates = null };
    try create(&store, &new, &test_now, &ticket);
    const below = board.limits.generated_number_max - 1;
    try store.writer.database.exec(comptime test_set_number_last(below));
    try create(&store, &new, &test_now, &ticket);
    try std.testing.expectEqual(board.limits.generated_number_max, ticket.number);
    try std.testing.expectError(error.TicketLimit, create(&store, &new, &test_now, &ticket));
}

// Makes a chain of tickets 32 deep, then one more. It also checks the order
// among the last refusals at depth 33: a bad schedule, then a full board or
// one out of numbers, then the depth.
test "a ticket is made at depth 32 and refused at depth 33, after the other limits" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    var parent: ?u32 = null;
    for (0..board.limits.depth_max) |_| {
        const level: New = .{ .parent = parent, .name = "Level", .dates = null };
        try create(&store, &level, &test_now, &ticket);
        parent = ticket.number;
    }
    try std.testing.expectEqual(board.limits.depth_max, ticket.number);
    const deeper: New = .{ .parent = parent, .name = "Level", .dates = null };
    try std.testing.expectError(error.DepthLimit, create(&store, &deeper, &test_now, &ticket));
    const bad_dates: Dates = .{ .start = "2026-02-30", .due = "2026-03-01" };
    const both: New = .{ .parent = parent, .name = "Level", .dates = bad_dates };
    const schedule_first = first_in_order(&.{ error.DepthLimit, error.BadSchedule });
    try std.testing.expectError(schedule_first, create(&store, &both, &test_now, &ticket));

    // A full board: the last number is set too, as more tickets than numbers
    // given is `Corrupt`.
    const full = board.limits.ticket_count_max;
    try store.writer.database.exec(comptime test_set_ticket_count(full));
    try store.writer.database.exec(comptime test_set_number_last(full));
    const limit_first = first_in_order(&.{ error.DepthLimit, error.TicketLimit });
    try std.testing.expectError(limit_first, create(&store, &deeper, &test_now, &ticket));
    const all_three = first_in_order(&.{ error.DepthLimit, error.TicketLimit, error.BadSchedule });
    try std.testing.expectError(all_three, create(&store, &both, &test_now, &ticket));

    // A board out of numbers, but not full.
    try store.writer.database.exec(comptime test_set_ticket_count(board.limits.depth_max));
    const numbers_used = board.limits.generated_number_max;
    try store.writer.database.exec(comptime test_set_number_last(numbers_used));
    try std.testing.expectError(limit_first, create(&store, &deeper, &test_now, &ticket));
    try std.testing.expectError(all_three, create(&store, &both, &test_now, &ticket));
}

// Renames a top-level ticket (the name is trimmed) and a sub-ticket (to 32
// characters of two bytes, the longest name).
test "a ticket at any level is renamed, up to 32 characters" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &test_now, &ticket);
    try create(&store, &.{ .parent = 1, .name = "Form", .dates = null }, &test_now, &ticket);

    try rename(&store, 1, " Login page\t", &test_now, &ticket);
    try std.testing.expectEqual(1, ticket.number);
    try std.testing.expectEqualStrings("Login page", ticket.name());
    // 32 characters of two bytes each.
    const longest = comptime test_repeated("é", board.limits.name_chars_max);
    try rename(&store, 2, longest, &test_now, &ticket);
    try std.testing.expectEqual(2, ticket.number);
    try std.testing.expectEqual(1, ticket.parent.?);
    try std.testing.expectEqualStrings(longest, ticket.name());
}

// One case for each refusal and for each pair of neighbours in the error
// order; the refusal expected is the first in `board.refusal.order` of those
// broken.
test "a rename is refused for a missing ticket, then for the name" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &test_now, &ticket);
    const too_long = comptime test_repeated("é", board.limits.name_chars_max + 1);
    const Case = struct { number: u32, name: []const u8, broken: []const board.refusal.Refusal };
    const cases = [_]Case{
        .{ .number = 2, .name = "Form", .broken = &.{error.NotFound} },
        .{ .number = 1, .name = " \n ", .broken = &.{error.Blank} },
        .{ .number = 1, .name = too_long, .broken = &.{error.TooLong} },
        .{ .number = 2, .name = "", .broken = &.{ error.Blank, error.NotFound } },
        .{ .number = 2, .name = too_long, .broken = &.{ error.TooLong, error.NotFound } },
    };
    for (&cases) |*case| {
        const refusal = first_in_order(case.broken);
        const renamed = rename(&store, case.number, case.name, &test_now, &ticket);
        try std.testing.expectError(refusal, renamed);
    }
}

// Sets a schedule, changes it, then clears it, on one ticket.
test "a schedule is set, changed and cleared" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &test_now, &ticket);

    const week: Dates = .{ .start = "2026-11-23", .due = "2026-11-30" };
    try set_schedule(&store, 1, &week, &test_now, &ticket);
    try std.testing.expectEqualStrings("2026-11-23", &ticket.schedule.dates.start);
    try std.testing.expectEqualStrings("2026-11-30", &ticket.schedule.dates.due);
    const one_day: Dates = .{ .start = "2026-12-01", .due = "2026-12-01" };
    try set_schedule(&store, 1, &one_day, &test_now, &ticket);
    try std.testing.expectEqualStrings("2026-12-01", &ticket.schedule.dates.start);
    try std.testing.expectEqualStrings("2026-12-01", &ticket.schedule.dates.due);
    const dates_none: ?*const Dates = null;
    try set_schedule(&store, 1, dates_none, &test_now, &ticket);
    try std.testing.expectEqual(board.Schedule.none, ticket.schedule);
    try std.testing.expectEqualStrings("Login", ticket.name());
}

// One case for each refusal and for the pair of neighbours in the error order.
test "a schedule is refused for a missing ticket, then for its dates" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &test_now, &ticket);
    const week: Dates = .{ .start = "2026-11-23", .due = "2026-11-30" };
    const bad_dates: Dates = .{ .start = "2026-13-01", .due = "2026-12-01" };
    const late_start: Dates = .{ .start = "2026-12-02", .due = "2026-12-01" };
    const Case = struct {
        number: u32,
        dates: ?*const Dates,
        broken: []const board.refusal.Refusal,
    };
    const cases = [_]Case{
        .{ .number = 2, .dates = &week, .broken = &.{error.NotFound} },
        .{ .number = 2, .dates = null, .broken = &.{error.NotFound} },
        .{ .number = 1, .dates = &bad_dates, .broken = &.{error.BadSchedule} },
        .{ .number = 1, .dates = &late_start, .broken = &.{error.BadSchedule} },
        .{ .number = 2, .dates = &bad_dates, .broken = &.{ error.BadSchedule, error.NotFound } },
    };
    for (&cases) |*case| {
        const refusal = first_in_order(case.broken);
        const scheduled = set_schedule(&store, case.number, case.dates, &test_now, &ticket);
        try std.testing.expectError(refusal, scheduled);
    }
}

// Sets a description with line breaks (trimmed only at its ends), then the
// longest one, then clears it with text that trims to nothing.
test "a description keeps its line breaks, holds 4,000 characters and clears" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &test_now, &ticket);

    const text = "\n  Users sign in.\r\n\nThen they see the board.\t\n";
    try set_description(&store, 1, text, &test_now, &ticket);
    const kept = "Users sign in.\r\n\nThen they see the board.";
    try std.testing.expectEqualStrings(kept, ticket.description());
    // 4,000 characters of four bytes: the whole description buffer.
    const longest = comptime test_repeated("😀", board.limits.description_chars_max);
    try set_description(&store, 1, longest, &test_now, &ticket);
    try std.testing.expectEqualStrings(longest, ticket.description());
    try set_description(&store, 1, " \n\t", &test_now, &ticket);
    try std.testing.expectEqualStrings("", ticket.description());
    try std.testing.expectEqualStrings("Login", ticket.name());
}

// One case for each refusal and for the pair of neighbours in the error
// order; the refusal expected is the first in `board.refusal.order` of those
// broken.
test "a description is refused for a missing ticket, then past 4,000 characters" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try test_store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &test_now, &ticket);
    const too_long = comptime test_repeated("é", board.limits.description_chars_max + 1);
    const Case = struct { number: u32, text: []const u8, broken: []const board.refusal.Refusal };
    const cases = [_]Case{
        .{ .number = 2, .text = "Users sign in.", .broken = &.{error.NotFound} },
        .{ .number = 1, .text = too_long, .broken = &.{error.TooLong} },
        .{ .number = 2, .text = too_long, .broken = &.{ error.TooLong, error.NotFound } },
    };
    for (&cases) |*case| {
        const refusal = first_in_order(case.broken);
        const described = set_description(&store, case.number, case.text, &test_now, &ticket);
        try std.testing.expectError(refusal, described);
    }
}
