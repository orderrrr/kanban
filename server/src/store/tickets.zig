//! The ticket changes. Each runs in one transaction on the writer: its checks
//! in the order of `board.refusal.order`, then its writes, then the commit, or
//! nothing at all.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const Store = @import("Store.zig");
const Ticket = @import("Ticket.zig");
const Trail = @import("Trail.zig");
const levels = @import("levels.zig");
const Connection = @import("Connection.zig");
const Statements = @import("Statements.zig");
const row = @import("row.zig");
const lookup = @import("lookup.zig");
const decisions = @import("decisions.zig");
const time = @import("time.zig");
const testing = @import("testing.zig");

/// A schedule as the request gives it, both dates as text, not yet checked.
pub const Dates = board.Schedule.DateTexts;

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
} || Connection.Error;

/// Makes a ticket at the end of Backlog under `new.parent`, at time `now`, and
/// gives it back in `ticket`. Refused, in order: a parent not on the board
/// (`NotFound`), the name's rules, the schedule's, then the limits: the board
/// is full or out of numbers (`TicketLimit`), or the parent is at the deepest
/// level (`DepthLimit`).
pub fn create(
    store: *Store,
    new: *const New,
    now: *const time.Time,
    ticket: *Ticket,
) CreateError!void {
    assert_time(now);
    if (new.parent) |parent| std.debug.assert(parent >= 1);
    try store.writer.change(create_locked, .{ new, now, ticket });
}

/// The part of `create` inside its transaction.
fn create_locked(
    writer: *Connection,
    new: *const New,
    now: *const time.Time,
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
    const depth = parent_depth + 1;

    const stage: board.Stage = .backlog;
    const stage_count = try writer.count_or_null(.stage_count, &.{
        .{ .integer = new.parent orelse Statements.parent_top },
        .{ .integer = stage.number() },
    }) orelse 0;
    var key_buffers: KeyBuffers = undefined;
    // At the bottom of Backlog, after every ticket there.
    const rank = try key_at(writer, &.{
        .others = .{
            .parent = new.parent,
            .stage = stage,
            .number_left_out = null,
        },
        .index = stage_count,
        .others_count = stage_count,
    }, .{ .rank = null }, &key_buffers);

    const date_values = schedule_values(&schedule);
    const insert = writer.statements.get(.ticket_insert);
    defer insert.reset();
    try insert.bind_all(&.{
        if (new.parent) |parent| .{ .integer = parent } else .null,
        .{ .integer = depth },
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
        .{ .integer = new.parent orelse Statements.parent_top },
        .{ .integer = stage.number() },
        .{ .integer = 1 },
    });
    try writer.run(.totals_tickets_add, &.{.{ .integer = 1 }});
    // It counts in its stage's total of every ticket above it.
    var ancestor_buffer: [lookup.ancestor_count_max]u32 = undefined;
    const ancestors = try lookup.ancestors_of(writer, new.parent, depth, &ancestor_buffer);
    try stage_totals_add(writer, ancestors, stage);
}

/// What `rename` can refuse, and its failures.
pub const RenameError = error{ NotFound, Blank, TooLong } || Connection.Error;

/// Renames ticket `number` to `name` at time `now`, and gives it back in
/// `ticket`. Refused, in order: a ticket not on the board (`NotFound`), then
/// the name's rules.
pub fn rename(
    store: *Store,
    number: u32,
    name: []const u8,
    now: *const time.Time,
    ticket: *Ticket,
) RenameError!void {
    std.debug.assert(number >= 1);
    assert_time(now);
    try store.writer.change(rename_locked, .{ number, name, now, ticket });
}

/// The part of `rename` inside its transaction.
fn rename_locked(
    writer: *Connection,
    number: u32,
    name: []const u8,
    now: *const time.Time,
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
}

/// What `set_schedule` can refuse, and its failures.
pub const SetScheduleError = error{ NotFound, BadSchedule } || Connection.Error;

/// Schedules ticket `number` from `dates.start` to `dates.due`, or clears its
/// schedule when `dates` is null, at time `now`, and gives it back in
/// `ticket`. Refused, in order: a ticket not on the board (`NotFound`), then
/// dates that are not real or out of order (`BadSchedule`).
pub fn set_schedule(
    store: *Store,
    number: u32,
    dates: ?*const Dates,
    now: *const time.Time,
    ticket: *Ticket,
) SetScheduleError!void {
    std.debug.assert(number >= 1);
    assert_time(now);
    try store.writer.change(set_schedule_locked, .{ number, dates, now, ticket });
}

/// The part of `set_schedule` inside its transaction.
fn set_schedule_locked(
    writer: *Connection,
    number: u32,
    dates: ?*const Dates,
    now: *const time.Time,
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
}

/// What `set_description` can refuse, and its failures.
pub const SetDescriptionError = error{ NotFound, TooLong } || Connection.Error;

/// Sets the description of ticket `number` to `description`, trimmed, at time
/// `now`, and gives it back in `ticket`. Text that trims to nothing clears it.
/// Refused, in order: a ticket not on the board (`NotFound`), then a
/// description over the limit (`TooLong`).
pub fn set_description(
    store: *Store,
    number: u32,
    description: []const u8,
    now: *const time.Time,
    ticket: *Ticket,
) SetDescriptionError!void {
    std.debug.assert(number >= 1);
    assert_time(now);
    try store.writer.change(set_description_locked, .{ number, description, now, ticket });
}

/// The part of `set_description` inside its transaction.
fn set_description_locked(
    writer: *Connection,
    number: u32,
    description: []const u8,
    now: *const time.Time,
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
}

/// What `set_colour` can refuse, and its failures.
pub const SetColourError = error{ NotFound, BadColour } || Connection.Error;

/// Sets the colour of ticket `number` to the one the API names `colour_name`,
/// or clears it when `colour_name` is null, at time `now`, and gives it back in
/// `ticket`. Refused, in order: a ticket not on the board (`NotFound`), then a
/// name that is no colour (`BadColour`).
pub fn set_colour(
    store: *Store,
    number: u32,
    colour_name: ?[]const u8,
    now: *const time.Time,
    ticket: *Ticket,
) SetColourError!void {
    std.debug.assert(number >= 1);
    assert_time(now);
    try store.writer.change(set_colour_locked, .{ number, colour_name, now, ticket });
}

/// The part of `set_colour` inside its transaction.
fn set_colour_locked(
    writer: *Connection,
    number: u32,
    colour_name: ?[]const u8,
    now: *const time.Time,
    ticket: *Ticket,
) SetColourError!void {
    std.debug.assert(writer.database.in_transaction());
    // Only for `NotFound`, the first refusal in order.
    _ = try depth_of(writer, number);
    const colour: ?board.Colour = if (colour_name) |text|
        board.Colour.from_name(text) orelse return error.BadColour
    else
        null;
    const colour_value: sqlite.Statement.Value = if (colour) |chosen|
        .{ .integer = chosen.number() }
    else
        .null;
    try update(writer, .ticket_set_colour, &.{
        .{ .integer = number },
        colour_value,
        .{ .text = now },
    }, ticket);
    std.debug.assert(ticket.number == number);
    std.debug.assert(ticket.colour == colour);
}

/// What `move` can refuse, and its failures.
pub const MoveError = error{ NotFound, BadPosition } || Connection.Error;

/// Where a ticket goes: a stage, and its index among the other tickets with
/// the same parent in that stage.
pub const Position = struct { stage: board.Stage, index: Index };

/// An index among the other tickets of a place: `at` an index (0 is the top,
/// their count the bottom), or the `bottom`. The bottom is counted inside the
/// move's transaction, so no other change can come between the count and the
/// move.
pub const Index = union(enum) { at: u32, bottom };

/// Moves ticket `number` to `position` at time `now`, and gives it back in
/// `ticket`. Refused, in order: a ticket not on the board (`NotFound`), then
/// an index past the other tickets' count (`BadPosition`). A ticket whose key
/// already sits between its new neighbours keeps it.
pub fn move(
    store: *Store,
    number: u32,
    position: Position,
    now: *const time.Time,
    ticket: *Ticket,
) MoveError!void {
    std.debug.assert(number >= 1);
    assert_time(now);
    try store.writer.change(move_locked, .{ number, position, now, ticket });
}

/// The part of `move` inside its transaction.
fn move_locked(
    writer: *Connection,
    number: u32,
    position: Position,
    now: *const time.Time,
    ticket: *Ticket,
) MoveError!void {
    std.debug.assert(writer.database.in_transaction());
    var location_buffer: [board.limits.rank_bytes_max]u8 = undefined;
    const from = try location_of(writer, number, &location_buffer);
    const stage_count = try writer.count_or_null(.stage_count, &.{
        .{ .integer = from.parent orelse Statements.parent_top },
        .{ .integer = position.stage.number() },
    }) orelse 0;
    var others_count = stage_count;
    if (from.stage == position.stage) {
        // The ticket counts in its own stage, so that count is never 0.
        if (stage_count == 0) return error.Corrupt;
        others_count = stage_count - 1;
    }
    const index = switch (position.index) {
        .at => |at| at,
        .bottom => others_count,
    };
    if (index > others_count) return error.BadPosition;

    var key_buffers: KeyBuffers = undefined;
    const rank = try key_at(writer, &.{
        .others = .{
            .parent = from.parent,
            .stage = position.stage,
            .number_left_out = number,
        },
        .index = index,
        .others_count = others_count,
    }, .{ .rank = from.rank }, &key_buffers);

    try update(writer, .ticket_move, &.{
        .{ .integer = number },
        .{ .integer = position.stage.number() },
        .{ .text = rank },
        .{ .text = now },
    }, ticket);
    std.debug.assert(ticket.number == number);
    std.debug.assert(std.meta.eql(ticket.parent, from.parent));
    std.debug.assert(ticket.stage == position.stage);
    // A move within its column changes no count and no total.
    if (from.stage == position.stage) return;
    try writer.run(.stage_count_add, &.{
        .{ .integer = from.parent orelse Statements.parent_top },
        .{ .integer = from.stage.number() },
        .{ .integer = -1 },
    });
    try writer.run(.stage_count_add, &.{
        .{ .integer = from.parent orelse Statements.parent_top },
        .{ .integer = position.stage.number() },
        .{ .integer = 1 },
    });
    const depth = try lookup.depth_of(writer, number) orelse return error.Corrupt;
    var ancestor_buffer: [lookup.ancestor_count_max]u32 = undefined;
    const ancestors = try lookup.ancestors_of(writer, from.parent, depth, &ancestor_buffer);
    try move_totals_above(writer, ancestors, from.stage, position.stage);
}

/// Moves a ticket from stage `from` to stage `to` in the totals of each of
/// its `ancestors`: 1 off the old stage's, 1 onto the new one's. A total that
/// is not there, or is 0, means a damaged file.
fn move_totals_above(
    writer: *Connection,
    ancestors: []const u32,
    from: board.Stage,
    to: board.Stage,
) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(from != to);
    std.debug.assert(ancestors.len <= lookup.ancestor_count_max);
    try stage_totals_take(writer, ancestors, from);
    try stage_totals_add(writer, ancestors, to);
}

/// Adds 1 to the `stage` total of each of `ancestors`: a ticket that enters
/// the stage, by a create or a move.
fn stage_totals_add(
    writer: *Connection,
    ancestors: []const u32,
    stage: board.Stage,
) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(ancestors.len <= lookup.ancestor_count_max);
    for (ancestors) |ancestor| {
        try writer.run(.stage_total_add, &.{
            .{ .integer = ancestor },
            .{ .integer = stage.number() },
        });
    }
}

/// Takes 1 from the `stage` total of each of `ancestors`: a ticket that
/// leaves the stage, by a move or a remove. A total that is not there, or is
/// 0, means a damaged file.
fn stage_totals_take(
    writer: *Connection,
    ancestors: []const u32,
    stage: board.Stage,
) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(ancestors.len <= lookup.ancestor_count_max);
    for (ancestors) |ancestor| {
        const taken = try writer.count_or_null(.stage_total_take, &.{
            .{ .integer = ancestor },
            .{ .integer = stage.number() },
        });
        if (taken != ancestor) return error.Corrupt;
    }
}

/// Where ticket `number` sits, with its key copied into `buffer`, or
/// `NotFound`.
fn location_of(
    writer: *Connection,
    number: u32,
    buffer: *[board.limits.rank_bytes_max]u8,
) (error{NotFound} || Connection.Error)!lookup.Location {
    return try lookup.location_of(writer, number, buffer) orelse error.NotFound;
}

/// The other tickets of one place: those in `stage` under `parent` (null at
/// the top), leaving out `number_left_out` (null for none).
const Others = struct { parent: ?u32, stage: board.Stage, number_left_out: ?u32 };

/// A position among the other tickets of a place: before the ticket at
/// `index`, of `others_count`.
const Gap = struct { others: Others, index: u32, others_count: u32 };

/// The buffers for the keys either side of a gap, and for a new key between
/// them. Named, so the two sides cannot be swapped.
const KeyBuffers = struct {
    low: [board.limits.rank_bytes_max]u8,
    high: [board.limits.rank_bytes_max]u8,
    new: [board.limits.rank_bytes_max]u8,
};

/// The key a ticket already has, to keep when it still fits at its new
/// position: none for a new ticket.
const Kept = struct { rank: ?[]const u8 };

/// The key for a ticket at `gap`: `kept.rank` when it already sits between
/// the keys either side, else a new key between them. When the keys either
/// side are too close for one, the place is re-keyed first, in the same
/// transaction. The key is in `buffers`, or is `kept.rank`.
fn key_at(
    writer: *Connection,
    gap: *const Gap,
    kept: Kept,
    buffers: *KeyBuffers,
) Connection.Error![]const u8 {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(gap.index <= gap.others_count);
    const bounds = try bounds_at(writer, gap, buffers);
    if (kept.rank) |key| {
        if (bounds.holds(key)) return key;
    }
    if (board.rank.key_between(&bounds, &buffers.new)) |key| return key;
    try rekey(writer, gap.others.parent, gap.others.stage);
    const spaced = try bounds_at(writer, gap, buffers);
    // Evenly spaced keys leave room between every two of them, as
    // `board.rank` checks at compile time, so a new key always fits now.
    return board.rank.key_between(&spaced, &buffers.new) orelse unreachable;
}

/// Gives every ticket in `stage` under `parent` (null at the top)
/// new, evenly spaced keys, in the same order. The unique index allows no two
/// equal keys, so it takes two passes: every key moves past the alphabet
/// first, then each parked ticket, first in order first, takes its new key.
fn rekey(writer: *Connection, parent: ?u32, stage: board.Stage) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    const place: [2]sqlite.Statement.Value = .{
        .{ .integer = parent orelse Statements.parent_top },
        .{ .integer = stage.number() },
    };
    // A place that needs a re-key holds tickets, so it has a count.
    const place_count = try writer.count(.stage_count, &place);
    if (place_count < 1) return error.Corrupt;
    if (place_count > board.limits.ticket_count_max) return error.Corrupt;
    try writer.run(.place_park, &place);
    // Cursors from before this re-key know their keys are gone.
    try writer.run(.rekey_count_add, &place);
    var index: u32 = 0;
    while (index < place_count) : (index += 1) {
        const number = try parked_first(writer, &place) orelse return error.Corrupt;
        var key_buffer: [board.limits.rank_bytes_max]u8 = undefined;
        const even: board.rank.EvenKey = .{ .index = index, .ticket_count = place_count };
        const key = board.rank.key_even(even, &key_buffer);
        try writer.run(.ticket_set_rank, &.{ .{ .integer = number }, .{ .text = key } });
    }
    // The count and the tickets agree: none is left parked.
    if (try parked_first(writer, &place) != null) return error.Corrupt;
}

/// The number of the first parked ticket of `place`, or null when none is
/// left.
fn parked_first(
    writer: *Connection,
    place: *const [2]sqlite.Statement.Value,
) Connection.Error!?u32 {
    std.debug.assert(writer.database.in_transaction());
    const statement = writer.statements.get(.place_parked_first);
    defer statement.reset();
    try statement.bind_all(place);
    if (try statement.step() == .done) return null;
    const number = try row.number(statement, 0);
    if (try statement.step() != .done) return error.Corrupt;
    return number;
}

/// The keys either side of `gap`, copied into `buffers`: null past the top or
/// the bottom. The top and the bottom read one key each; any other index
/// reads the pair at it.
fn bounds_at(
    writer: *Connection,
    gap: *const Gap,
    buffers: *KeyBuffers,
) Connection.Error!board.rank.Bounds {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(gap.index <= gap.others_count);
    if (gap.others_count == 0) return .{ .low = null, .high = null };
    if (gap.index == 0) {
        const high = try end_key(writer, .first, &gap.others, &buffers.high);
        // The place has other tickets, so it has a first key.
        return .{ .low = null, .high = high orelse return error.Corrupt };
    }
    if (gap.index == gap.others_count) {
        const low = try end_key(writer, .last, &gap.others, &buffers.low);
        return .{ .low = low orelse return error.Corrupt, .high = null };
    }
    const statement = writer.statements.get(.rank_pair);
    defer statement.reset();
    try statement.bind_all(&.{
        .{ .integer = gap.others.parent orelse Statements.parent_top },
        .{ .integer = gap.others.stage.number() },
        .{ .integer = gap.others.number_left_out orelse Statements.ticket_none },
        .{ .integer = gap.index - 1 },
    });
    if (try statement.step() != .row) return error.Corrupt;
    const low = buffers.low[0..try row.rank(statement, 0, &buffers.low)];
    if (try statement.step() != .row) return error.Corrupt;
    const high = buffers.high[0..try row.rank(statement, 0, &buffers.high)];
    if (try statement.step() != .done) return error.Corrupt;
    // The index keeps the keys in order.
    if (std.mem.order(u8, low, high) != .lt) return error.Corrupt;
    return .{ .low = low, .high = high };
}

/// One end of a place.
const End = enum { first, last };

/// The key at `end` of `others`, copied into `buffer`, or null when there are
/// no other tickets.
fn end_key(
    writer: *Connection,
    end: End,
    others: *const Others,
    buffer: *[board.limits.rank_bytes_max]u8,
) Connection.Error!?[]const u8 {
    std.debug.assert(writer.database.in_transaction());
    const statement = writer.statements.get(switch (end) {
        .first => .rank_first,
        .last => .rank_last,
    });
    defer statement.reset();
    try statement.bind_all(&.{
        .{ .integer = others.parent orelse Statements.parent_top },
        .{ .integer = others.stage.number() },
        .{ .integer = others.number_left_out orelse Statements.ticket_none },
    });
    if (try statement.step() == .done) return null;
    const key = buffer[0..try row.rank(statement, 0, buffer)];
    if (try statement.step() != .done) return error.Corrupt;
    std.debug.assert(board.rank.is_key(key));
    return key;
}

/// What `remove` can refuse, and its failures.
pub const RemoveError = error{ NotFound, HasSubTickets } || Connection.Error;

/// Removes ticket `number` from the board. Refused, in order: a ticket not on
/// the board (`NotFound`), then a ticket with sub-tickets (`HasSubTickets`).
/// Its number is never given again.
pub fn remove(store: *Store, number: u32) RemoveError!void {
    std.debug.assert(number >= 1);
    try store.writer.change(remove_locked, .{number});
}

/// The part of `remove` inside its transaction.
fn remove_locked(writer: *Connection, number: u32) RemoveError!void {
    std.debug.assert(writer.database.in_transaction());
    var rank_buffer: [board.limits.rank_bytes_max]u8 = undefined;
    const location = try location_of(writer, number, &rank_buffer);
    if (try writer.count_or_null(.ticket_has_sub_ticket, &.{.{ .integer = number }}) != null) {
        return error.HasSubTickets;
    }
    const column: [2]sqlite.Statement.Value = .{
        .{ .integer = location.parent orelse Statements.parent_top },
        .{ .integer = location.stage.number() },
    };
    // The ticket counts in its column and on the board, so neither count is
    // 0 in a sound file.
    const column_count = try writer.count_or_null(.stage_count, &column) orelse 0;
    if (column_count == 0) return error.Corrupt;
    if (try writer.count(.totals_tickets, &.{}) == 0) return error.Corrupt;
    // Its comments go with it, so the board counts them no more. The count is
    // read before the delete, which takes the ticket's row and its count with
    // it. The board counts at least the ticket's own.
    const ticket_comment_count = try writer.count(.ticket_comment_count, &.{
        .{ .integer = number },
    });
    if (ticket_comment_count > try writer.count(.totals_comments, &.{})) return error.Corrupt;
    // With no sub-tickets, its total is its own comments; they leave the
    // totals of every ticket above it.
    const ticket_comment_total = try writer.count(.ticket_comment_total, &.{
        .{ .integer = number },
    });
    if (ticket_comment_total != ticket_comment_count) return error.Corrupt;
    if (ticket_comment_count > board.limits.ticket_comment_count_max) return error.Corrupt;
    // The tickets above it, read once for both of its totals there.
    const depth = try lookup.depth_of(writer, number) orelse return error.Corrupt;
    var ancestor_buffer: [lookup.ancestor_count_max]u32 = undefined;
    const ancestors = try lookup.ancestors_of(writer, location.parent, depth, &ancestor_buffer);
    try remove_comment_totals_above(writer, ancestors, ticket_comment_count);
    try stage_totals_take(writer, ancestors, location.stage);
    try decisions.ticket_remove_totals(writer, number, ancestors);
    // With no sub-tickets, its own stage totals are all 0, as are its column
    // counts: their rows go with it.
    if (try writer.count(.stage_total_sum, &.{.{ .integer = number }}) != 0) {
        return error.Corrupt;
    }

    // The ticket was found in this transaction, so the delete takes it alone.
    const deleted = try writer.count_or_null(.ticket_delete, &.{.{ .integer = number }});
    if (deleted != number) return error.Corrupt;
    try writer.run(.stage_count_add, &(column ++ [1]sqlite.Statement.Value{.{ .integer = -1 }}));
    // Its own counts, all 0 now that it has no sub-tickets. Its comments,
    // their roll-up rows and its stage totals (all 0, kept from earlier
    // changes) go by the schema's cascades, as do its decisions, their
    // options and their roll-up rows.
    try writer.run(.stage_counts_delete, &.{.{ .integer = number }});
    try writer.run(.totals_tickets_add, &.{.{ .integer = -1 }});
    try writer.run(.totals_comments_add, &.{.{ .integer = -@as(i64, ticket_comment_count) }});
}

/// Takes a removed ticket's comments, `comment_count`, off the comment
/// total of each of its `ancestors`. A total below the count means a damaged
/// file.
fn remove_comment_totals_above(
    writer: *Connection,
    ancestors: []const u32,
    comment_count: u32,
) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    std.debug.assert(comment_count <= board.limits.ticket_comment_count_max);
    std.debug.assert(ancestors.len <= lookup.ancestor_count_max);
    for (ancestors) |ancestor| {
        const taken = try writer.count_or_null(.ticket_comment_total_add, &.{
            .{ .integer = ancestor },
            .{ .integer = -@as(i64, comment_count) },
        });
        if (taken != ancestor) return error.Corrupt;
    }
}

/// The schedule `dates` give: none when null, or real dates in order.
fn schedule_of(dates: ?*const Dates) error{BadSchedule}!board.Schedule {
    const given = dates orelse return .none;
    return board.Schedule.parse_dates(given);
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
) Connection.Error!void {
    std.debug.assert(writer.database.in_transaction());
    const statement = writer.statements.get(statement_name);
    defer statement.reset();
    try statement.bind_all(values);
    if (try statement.step() != .row) return error.Corrupt;
    try ticket.read(statement);
    if (try statement.step() != .done) return error.Corrupt;
}

/// The depth of ticket `number`, or `NotFound`.
fn depth_of(writer: *Connection, number: u32) (error{NotFound} || Connection.Error)!u8 {
    return try lookup.depth_of(writer, number) orelse error.NotFound;
}

/// A time is written as `Date.toISOString` writes it.
fn assert_time(moment: *const time.Time) void {
    std.debug.assert(time.is_time(moment));
}

test "a ticket is made at the top level and under a parent" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var top: Ticket = undefined;
    const new: New = .{ .parent = null, .name = "  Login page\n", .dates = null };
    try create(&store, &new, &testing.now, &top);
    try std.testing.expectEqual(1, top.number);
    try std.testing.expectEqual(null, top.parent);
    try std.testing.expectEqual(board.Stage.backlog, top.stage);
    try std.testing.expectEqualStrings("Login page", top.name());
    try std.testing.expectEqual(board.Schedule.none, top.schedule);
    try std.testing.expectEqualStrings("", top.description());

    var sub: Ticket = undefined;
    const dates: Dates = .{ .start = "2026-11-24", .due = "2026-11-30" };
    try create(&store, &.{ .parent = 1, .name = "Form", .dates = dates }, &testing.now, &sub);
    try std.testing.expectEqual(2, sub.number);
    try std.testing.expectEqual(1, sub.parent.?);
    try std.testing.expectEqualStrings("2026-11-24", &sub.schedule.dates.start);
    try std.testing.expectEqualStrings("2026-11-30", &sub.schedule.dates.due);
    try testing.expect_counts(&store);
}

// A chain 32 deep: each new ticket starts in Backlog, so it adds 1 to the
// Backlog total of every ticket above it; TL-1 then has 31 below it, the
// deepest none, and a ticket at the top adds nothing.
test "a ticket made counts in the Backlog total of every ticket above it" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    const depth = board.limits.depth_max;
    try testing.chain_make(&store, depth);
    var expected: [depth - 1]testing.StageTotal = undefined;
    for (&expected, 1..) |*total, number| {
        const below: u32 = depth - @as(u32, @intCast(number));
        total.* = .{ .ticket = @intCast(number), .stage = .backlog, .count = below };
    }
    try testing.expect_stage_totals(&store.writer.database, &expected);
    var made: Ticket = undefined;
    const top: New = .{ .parent = null, .name = "Other", .dates = null };
    try create(&store, &top, &testing.now, &made);
    try testing.expect_stage_totals(&store.writer.database, &expected);
    // A create refused under the deepest ticket changes no total.
    const too_deep: New = .{ .parent = depth, .name = "Deeper", .dates = null };
    try std.testing.expectError(error.DepthLimit, create(&store, &too_deep, &testing.now, &made));
    try testing.expect_stage_totals(&store.writer.database, &expected);
    try testing.expect_counts(&store);
}

// A depth that does not match the chain above it, set by SQL on TL-3 of a
// chain 3 deep: a create under it is `Corrupt`, twice, and writes nothing.
test "a create under a damaged chain is Corrupt and changes no total" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 3);
    const expected = [_]testing.StageTotal{
        .{ .ticket = 1, .stage = .backlog, .count = 2 },
        .{ .ticket = 2, .stage = .backlog, .count = 1 },
    };
    const damaged = [_][:0]const u8{
        "UPDATE ticket SET depth = 2 WHERE number = 3",
        "UPDATE ticket SET depth = 4 WHERE number = 3",
    };
    var made: Ticket = undefined;
    const under: New = .{ .parent = 3, .name = "Under", .dates = null };
    for (damaged) |sql| {
        try store.writer.database.exec(sql);
        try std.testing.expectError(error.Corrupt, create(&store, &under, &testing.now, &made));
        try std.testing.expectError(error.Corrupt, create(&store, &under, &testing.now, &made));
        try store.writer.database.exec("UPDATE ticket SET depth = 3 WHERE number = 3");
        try testing.expect_stage_totals(&store.writer.database, &expected);
    }
    try create(&store, &under, &testing.now, &made);
    try testing.expect_counts(&store);
}

// A chain 3 deep, all in Backlog. TL-3 moved to Done takes 1 from the Backlog
// total of TL-1 and TL-2 and adds 1 to their Done totals; the rows taken to 0
// stay. A move within a column, and a refused move, change no total; TL-2
// moved to To do then does the same on TL-1.
test "a move to another stage takes 1 from the old total and adds 1 to the new" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 3);
    var made: Ticket = undefined;
    try move(&store, 3, .{ .stage = .done, .index = .{ .at = 0 } }, &testing.now, &made);
    const after_done = [_]testing.StageTotal{
        .{ .ticket = 1, .stage = .backlog, .count = 1 },
        .{ .ticket = 1, .stage = .done, .count = 1 },
        .{ .ticket = 2, .stage = .backlog, .count = 0 },
        .{ .ticket = 2, .stage = .done, .count = 1 },
    };
    try testing.expect_stage_totals(&store.writer.database, &after_done);
    try move(&store, 3, .{ .stage = .done, .index = .bottom }, &testing.now, &made);
    try std.testing.expectError(
        error.BadPosition,
        move(&store, 3, .{ .stage = .todo, .index = .{ .at = 5 } }, &testing.now, &made),
    );
    try testing.expect_stage_totals(&store.writer.database, &after_done);
    try move(&store, 2, .{ .stage = .todo, .index = .{ .at = 0 } }, &testing.now, &made);
    try testing.expect_stage_totals(&store.writer.database, &.{
        .{ .ticket = 1, .stage = .backlog, .count = 0 },
        .{ .ticket = 1, .stage = .todo, .count = 1 },
        .{ .ticket = 1, .stage = .done, .count = 1 },
        .{ .ticket = 2, .stage = .backlog, .count = 0 },
        .{ .ticket = 2, .stage = .done, .count = 1 },
    });
    try testing.expect_counts(&store);
}

// A chain 3 deep, TL-3 moved to Done: removing TL-3 takes 1 from the Done
// total of TL-1 and TL-2; then removing TL-2 takes 1 from TL-1's Backlog
// total, and TL-2's own rows go with it. A refused remove of TL-2 (it has a
// sub-ticket) changes no total.
test "a removed ticket leaves its stage's total of every ticket above it" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 3);
    var made: Ticket = undefined;
    try move(&store, 3, .{ .stage = .done, .index = .{ .at = 0 } }, &testing.now, &made);
    // TL-2 has TL-3 under it, and TL-1 above it: its refused remove takes
    // nothing from TL-1.
    try std.testing.expectError(error.HasSubTickets, remove(&store, 2));
    try testing.expect_stage_totals(&store.writer.database, &.{
        .{ .ticket = 1, .stage = .backlog, .count = 1 },
        .{ .ticket = 1, .stage = .done, .count = 1 },
        .{ .ticket = 2, .stage = .backlog, .count = 0 },
        .{ .ticket = 2, .stage = .done, .count = 1 },
    });
    try remove(&store, 3);
    // TL-2 keeps its rows at 0 (one from the move, one from the remove) until
    // it is removed itself, when its rows go by the cascade.
    try testing.expect_stage_totals(&store.writer.database, &.{
        .{ .ticket = 1, .stage = .backlog, .count = 1 },
        .{ .ticket = 1, .stage = .done, .count = 0 },
        .{ .ticket = 2, .stage = .backlog, .count = 0 },
        .{ .ticket = 2, .stage = .done, .count = 0 },
    });
    try remove(&store, 2);
    try testing.expect_stage_totals(&store.writer.database, &.{
        .{ .ticket = 1, .stage = .backlog, .count = 0 },
        .{ .ticket = 1, .stage = .done, .count = 0 },
    });
    try testing.expect_counts(&store);
}

// A chain 3 deep; TL-1's total where TL-3 counts, damaged by SQL: at 0, then
// gone. Each remove of TL-3 is `Corrupt`, twice, after its take on TL-2 has
// run: the second try proves the first removed nothing (else `NotFound`).
// With the total sound again, the remove succeeds and every count agrees, so
// TL-2's take was rolled back too. A removed ticket's own totals not at 0 is
// `Corrupt` as well.
test "a remove under a damaged stage total is Corrupt and removes nothing" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 3);
    const damaged = [_][:0]const u8{
        "UPDATE stage_total SET count = 0 WHERE ticket = 1",
        "DELETE FROM stage_total WHERE ticket = 1",
    };
    for (damaged) |sql| {
        try store.writer.database.exec(sql);
        try std.testing.expectError(error.Corrupt, remove(&store, 3));
        try std.testing.expectError(error.Corrupt, remove(&store, 3));
    }
    try store.writer.database.exec(
        "INSERT INTO stage_total (ticket, stage, count) VALUES (1, 0, 2)",
    );
    try remove(&store, 3);
    try testing.expect_stage_totals(&store.writer.database, &.{
        .{ .ticket = 1, .stage = .backlog, .count = 1 },
        .{ .ticket = 2, .stage = .backlog, .count = 0 },
    });
    // TL-2 now has no ticket below it, so a total of 1 on it is damage.
    try store.writer.database.exec("UPDATE stage_total SET count = 1 WHERE ticket = 2");
    try std.testing.expectError(error.Corrupt, remove(&store, 2));
    try store.writer.database.exec("UPDATE stage_total SET count = 0 WHERE ticket = 2");
    try remove(&store, 2);
    try testing.expect_counts(&store);
}

// A chain 3 deep; TL-1's total where TL-3 counts, damaged by SQL: at 0, then
// gone. Each move of TL-3 out of that stage is `Corrupt`, twice, after its
// take and add on TL-2 have run: the second try proves the first wrote
// nothing, as a kept move would make it one within Done, which succeeds. With
// the total sound again, the move succeeds and every count agrees, so TL-2's
// totals, the ticket's stage and its column counts were rolled back.
test "a move out of a stage whose total is damaged is Corrupt and changes nothing" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 3);
    const damaged = [_][:0]const u8{
        "UPDATE stage_total SET count = 0 WHERE ticket = 1",
        "DELETE FROM stage_total WHERE ticket = 1",
    };
    var made: Ticket = undefined;
    const to_done: Position = .{ .stage = .done, .index = .{ .at = 0 } };
    for (damaged) |sql| {
        try store.writer.database.exec(sql);
        try std.testing.expectError(error.Corrupt, move(&store, 3, to_done, &testing.now, &made));
        try std.testing.expectError(error.Corrupt, move(&store, 3, to_done, &testing.now, &made));
    }
    try store.writer.database.exec(
        "INSERT INTO stage_total (ticket, stage, count) VALUES (1, 0, 2)",
    );
    try move(&store, 3, to_done, &testing.now, &made);
    try testing.expect_stage_totals(&store.writer.database, &.{
        .{ .ticket = 1, .stage = .backlog, .count = 1 },
        .{ .ticket = 1, .stage = .done, .count = 1 },
        .{ .ticket = 2, .stage = .backlog, .count = 0 },
        .{ .ticket = 2, .stage = .done, .count = 1 },
    });
    try testing.expect_counts(&store);
}

// One case for each refusal `create` can give before the limits, which have
// their own tests, and one for each pair of neighbours in the error order:
// the refusal expected is the first in `board.refusal.order` of those broken.
test "a ticket is refused for a missing parent, its name or its schedule, in order" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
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
        const refusal = testing.first_in_order(case.broken);
        try std.testing.expectError(refusal, create(&store, &case.new, &testing.now, &ticket));
    }
    // Nothing refused was made, and no number was used.
    try create(&store, &.{ .parent = null, .name = "Form", .dates = null }, &testing.now, &ticket);
    try std.testing.expectEqual(1, ticket.number);
    try testing.expect_counts(&store);
}

// A failure after the insert (here a trigger on the counts) undoes the insert
// too: the next ticket gets the first number.
test "a create that fails after its insert leaves nothing behind" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try store.writer.database.exec("CREATE TRIGGER fail BEFORE INSERT ON stage_count " ++
        "BEGIN SELECT RAISE(ABORT, 'refused by the test'); END");
    var ticket: Ticket = undefined;
    const new: New = .{ .parent = null, .name = "Form", .dates = null };
    try std.testing.expectError(error.Constraint, create(&store, &new, &testing.now, &ticket));
    try store.writer.database.exec("DROP TRIGGER fail");
    try create(&store, &new, &testing.now, &ticket);
    try std.testing.expectEqual(1, ticket.number);
    try testing.expect_counts(&store);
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
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    const new: New = .{ .parent = null, .name = "Form", .dates = null };
    try create(&store, &new, &testing.now, &ticket);
    const below = board.limits.ticket_count_max - 1;
    try store.writer.database.exec(comptime test_set_ticket_count(below));
    try store.writer.database.exec(comptime test_set_number_last(below));
    try create(&store, &new, &testing.now, &ticket);
    try std.testing.expectEqual(board.limits.ticket_count_max, ticket.number);
    try std.testing.expectError(error.TicketLimit, create(&store, &new, &testing.now, &ticket));
}

// The last number is set by SQL, one below the largest, so the test needs no
// hundred million creates.
test "number 99,999,999 is given and the next is refused" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    const new: New = .{ .parent = null, .name = "Form", .dates = null };
    try create(&store, &new, &testing.now, &ticket);
    const below = board.limits.generated_number_max - 1;
    try store.writer.database.exec(comptime test_set_number_last(below));
    try create(&store, &new, &testing.now, &ticket);
    try std.testing.expectEqual(board.limits.generated_number_max, ticket.number);
    try std.testing.expectError(error.TicketLimit, create(&store, &new, &testing.now, &ticket));
    try testing.expect_counts(&store);
}

// Makes a chain of tickets 32 deep, then one more. It also checks the order
// among the last refusals at depth 33: a bad schedule, then a full board or
// one out of numbers, then the depth.
test "a ticket is made at depth 32 and refused at depth 33, after the other limits" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    var parent: ?u32 = null;
    for (0..board.limits.depth_max) |_| {
        const level: New = .{ .parent = parent, .name = "Level", .dates = null };
        try create(&store, &level, &testing.now, &ticket);
        parent = ticket.number;
    }
    try std.testing.expectEqual(board.limits.depth_max, ticket.number);
    try testing.expect_counts(&store);
    const deeper: New = .{ .parent = parent, .name = "Level", .dates = null };
    try std.testing.expectError(error.DepthLimit, create(&store, &deeper, &testing.now, &ticket));
    const bad_dates: Dates = .{ .start = "2026-02-30", .due = "2026-03-01" };
    const both: New = .{ .parent = parent, .name = "Level", .dates = bad_dates };
    const schedule_first = testing.first_in_order(&.{ error.DepthLimit, error.BadSchedule });
    try std.testing.expectError(schedule_first, create(&store, &both, &testing.now, &ticket));

    // A full board: the last number is set too, as more tickets than numbers
    // given is `Corrupt`.
    const full = board.limits.ticket_count_max;
    try store.writer.database.exec(comptime test_set_ticket_count(full));
    try store.writer.database.exec(comptime test_set_number_last(full));
    const limit_first = testing.first_in_order(&.{ error.DepthLimit, error.TicketLimit });
    try std.testing.expectError(limit_first, create(&store, &deeper, &testing.now, &ticket));
    const all_three = testing.first_in_order(&.{
        error.DepthLimit,
        error.TicketLimit,
        error.BadSchedule,
    });
    try std.testing.expectError(all_three, create(&store, &both, &testing.now, &ticket));

    // A board out of numbers, but not full.
    try store.writer.database.exec(comptime test_set_ticket_count(board.limits.depth_max));
    const numbers_used = board.limits.generated_number_max;
    try store.writer.database.exec(comptime test_set_number_last(numbers_used));
    try std.testing.expectError(limit_first, create(&store, &deeper, &testing.now, &ticket));
    try std.testing.expectError(all_three, create(&store, &both, &testing.now, &ticket));
}

// Renames a top-level ticket (the name is trimmed) and a sub-ticket (to 32
// characters of two bytes, the longest name).
test "a ticket at any level is renamed, up to 32 characters" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);
    try create(&store, &.{ .parent = 1, .name = "Form", .dates = null }, &testing.now, &ticket);

    try rename(&store, 1, " Login page\t", &testing.now, &ticket);
    try std.testing.expectEqual(1, ticket.number);
    try std.testing.expectEqualStrings("Login page", ticket.name());
    // 32 characters of two bytes each.
    const longest = comptime testing.repeated("é", board.limits.name_chars_max);
    try rename(&store, 2, longest, &testing.now, &ticket);
    try std.testing.expectEqual(2, ticket.number);
    try std.testing.expectEqual(1, ticket.parent.?);
    try std.testing.expectEqualStrings(longest, ticket.name());
    try testing.expect_counts(&store);
}

// One case for each refusal and for each pair of neighbours in the error
// order; the refusal expected is the first in `board.refusal.order` of those
// broken.
test "a rename is refused for a missing ticket, then for the name" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);
    const too_long = comptime testing.repeated("é", board.limits.name_chars_max + 1);
    const Case = struct { number: u32, name: []const u8, broken: []const board.refusal.Refusal };
    const cases = [_]Case{
        .{ .number = 2, .name = "Form", .broken = &.{error.NotFound} },
        .{ .number = 1, .name = " \n ", .broken = &.{error.Blank} },
        .{ .number = 1, .name = too_long, .broken = &.{error.TooLong} },
        .{ .number = 2, .name = "", .broken = &.{ error.Blank, error.NotFound } },
        .{ .number = 2, .name = too_long, .broken = &.{ error.TooLong, error.NotFound } },
    };
    for (&cases) |*case| {
        const refusal = testing.first_in_order(case.broken);
        const renamed = rename(&store, case.number, case.name, &testing.now, &ticket);
        try std.testing.expectError(refusal, renamed);
    }
    try testing.expect_counts(&store);
}

// Sets a schedule, changes it, then clears it, on one ticket.
test "a schedule is set, changed and cleared" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);

    const week: Dates = .{ .start = "2026-11-23", .due = "2026-11-30" };
    try set_schedule(&store, 1, &week, &testing.now, &ticket);
    try std.testing.expectEqualStrings("2026-11-23", &ticket.schedule.dates.start);
    try std.testing.expectEqualStrings("2026-11-30", &ticket.schedule.dates.due);
    const one_day: Dates = .{ .start = "2026-12-01", .due = "2026-12-01" };
    try set_schedule(&store, 1, &one_day, &testing.now, &ticket);
    try std.testing.expectEqualStrings("2026-12-01", &ticket.schedule.dates.start);
    try std.testing.expectEqualStrings("2026-12-01", &ticket.schedule.dates.due);
    const dates_none: ?*const Dates = null;
    try set_schedule(&store, 1, dates_none, &testing.now, &ticket);
    try std.testing.expectEqual(board.Schedule.none, ticket.schedule);
    try std.testing.expectEqualStrings("Login", ticket.name());
    try testing.expect_counts(&store);
}

// One case for each refusal and for the pair of neighbours in the error order.
test "a schedule is refused for a missing ticket, then for its dates" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);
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
        const refusal = testing.first_in_order(case.broken);
        const scheduled = set_schedule(&store, case.number, case.dates, &testing.now, &ticket);
        try std.testing.expectError(refusal, scheduled);
    }
    try testing.expect_counts(&store);
}

// Sets a description with line breaks (trimmed only at its ends), then the
// longest one, then clears it with text that trims to nothing.
test "a description keeps its line breaks, holds 4,000 characters and clears" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);

    const text = "\n  Users sign in.\r\n\nThen they see the board.\t\n";
    try set_description(&store, 1, text, &testing.now, &ticket);
    const kept = "Users sign in.\r\n\nThen they see the board.";
    try std.testing.expectEqualStrings(kept, ticket.description());
    // 4,000 characters of four bytes: the whole description buffer.
    const longest = comptime testing.repeated("😀", board.limits.description_chars_max);
    try set_description(&store, 1, longest, &testing.now, &ticket);
    try std.testing.expectEqualStrings(longest, ticket.description());
    try set_description(&store, 1, " \n\t", &testing.now, &ticket);
    try std.testing.expectEqualStrings("", ticket.description());
    try std.testing.expectEqualStrings("Login", ticket.name());
    try testing.expect_counts(&store);
}

// One case for each refusal and for the pair of neighbours in the error
// order; the refusal expected is the first in `board.refusal.order` of those
// broken.
test "a description is refused for a missing ticket, then past 4,000 characters" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);
    const too_long = comptime testing.repeated("é", board.limits.description_chars_max + 1);
    const Case = struct { number: u32, text: []const u8, broken: []const board.refusal.Refusal };
    const cases = [_]Case{
        .{ .number = 2, .text = "Users sign in.", .broken = &.{error.NotFound} },
        .{ .number = 1, .text = too_long, .broken = &.{error.TooLong} },
        .{ .number = 2, .text = too_long, .broken = &.{ error.TooLong, error.NotFound } },
    };
    for (&cases) |*case| {
        const refusal = testing.first_in_order(case.broken);
        const described = set_description(&store, case.number, case.text, &testing.now, &ticket);
        try std.testing.expectError(refusal, described);
    }
    try testing.expect_counts(&store);
}

test "a colour is set, changed and cleared, and the reads give it" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);
    try std.testing.expectEqual(null, ticket.colour);

    try set_colour(&store, 1, "red", &testing.now, &ticket);
    try std.testing.expectEqual(board.Colour.red, ticket.colour.?);
    try set_colour(&store, 1, "purple", &testing.now, &ticket);
    try std.testing.expectEqual(board.Colour.purple, ticket.colour.?);

    var read: Ticket = undefined;
    var trail: Trail = undefined;
    try levels.get_ticket(&store.readers[0], 1, &read, &trail);
    try std.testing.expectEqual(board.Colour.purple, read.colour.?);
    try std.testing.expectEqual(board.Colour.purple, try test_card_colour(&store, 1));

    try set_colour(&store, 1, null, &testing.now, &ticket);
    try std.testing.expectEqual(null, ticket.colour);
    try std.testing.expectEqual(null, try test_card_colour(&store, 1));
    try std.testing.expectEqualStrings("Login", ticket.name());
    try testing.expect_counts(&store);
}

// One case for each refusal and for the pair of neighbours in the error
// order; the refusal expected is the first in `board.refusal.order` of those
// broken. Each name is one change away from a colour, or is none in words.
test "a colour is refused for a missing ticket, then for a name that is no colour" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);
    try set_colour(&store, 1, "blue", &testing.now, &ticket);
    const Case = struct { number: u32, colour: ?[]const u8, broken: []const board.refusal.Refusal };
    const cases = [_]Case{
        .{ .number = 2, .colour = "red", .broken = &.{error.NotFound} },
        .{ .number = 2, .colour = null, .broken = &.{error.NotFound} },
        .{ .number = 1, .colour = "Red", .broken = &.{error.BadColour} },
        .{ .number = 1, .colour = "grey", .broken = &.{error.BadColour} },
        .{ .number = 1, .colour = "none", .broken = &.{error.BadColour} },
        .{ .number = 1, .colour = "", .broken = &.{error.BadColour} },
        .{ .number = 2, .colour = "grey", .broken = &.{ error.BadColour, error.NotFound } },
    };
    for (&cases) |*case| {
        const refusal = testing.first_in_order(case.broken);
        const coloured = set_colour(&store, case.number, case.colour, &testing.now, &ticket);
        try std.testing.expectError(refusal, coloured);
    }
    // A refused change leaves the colour as it was.
    var read: Ticket = undefined;
    var trail: Trail = undefined;
    try levels.get_ticket(&store.readers[0], 1, &read, &trail);
    try std.testing.expectEqual(board.Colour.blue, read.colour.?);
    try testing.expect_counts(&store);
}

/// The colour of top-level ticket `number`'s card in Backlog, as its level
/// gives it.
fn test_card_colour(store: *Store, number: u32) !?board.Colour {
    var level: levels.Level = undefined;
    try levels.get_level(&store.readers[0], null, &level);
    for (level.columns.getPtr(.backlog).page.slice()) |*card| {
        if (card.number == number) return card.colour;
    }
    return error.TestUnexpectedResult;
}

/// The numbers of the tickets in `stage` under `parent` (null at the top), in
/// board order, written into `numbers`: the column's first page, from its
/// level, enough for every column these tests make.
fn test_column(
    store: *Store,
    parent: ?u32,
    stage: board.Stage,
    numbers: []u32,
) ![]const u32 {
    var level: levels.Level = undefined;
    try levels.get_level(&store.readers[0], parent, &level);
    const page = &level.columns.getPtr(stage).page;
    try std.testing.expectEqual(null, page.next);
    std.debug.assert(page.card_count <= numbers.len);
    for (page.slice(), 0..) |*card, index| numbers[index] = card.number;
    return numbers[0..page.card_count];
}

/// The key of ticket `number` in the top level's Backlog, as its level gives
/// it, copied into `buffer`.
fn test_rank(store: *Store, number: u32, buffer: *[board.limits.rank_bytes_max]u8) ![]const u8 {
    return test_rank_in(store, null, number, buffer);
}

/// The key of ticket `number` in Backlog under `parent` (null at the top), as
/// its level gives it, copied into `buffer`.
fn test_rank_in(
    store: *Store,
    parent: ?u32,
    number: u32,
    buffer: *[board.limits.rank_bytes_max]u8,
) ![]const u8 {
    var level: levels.Level = undefined;
    try levels.get_level(&store.readers[0], parent, &level);
    for (level.columns.getPtr(.backlog).page.slice()) |*card| {
        if (card.number == number) {
            @memcpy(buffer[0..card.rank_bytes], card.rank());
            return buffer[0..card.rank_bytes];
        }
    }
    return error.TestUnexpectedResult;
}

/// Checks that `stage` under `parent` (null at the top) holds exactly
/// `expected`, in board order.
fn expect_column(store: *Store, parent: ?u32, stage: board.Stage, expected: []const u32) !void {
    var numbers: [16]u32 = undefined;
    const actual = try test_column(store, parent, stage, &numbers);
    try std.testing.expectEqualSlices(u32, expected, actual);
}

// Makes four tickets in Backlog, then moves them to the top, to the bottom,
// within the column and to another column, checking the order after each.
test "a ticket moves to the top, the bottom, within a column and to another" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    for (0..4) |_| {
        const card: New = .{ .parent = null, .name = "Card", .dates = null };
        try create(&store, &card, &testing.now, &ticket);
    }
    try expect_column(&store, null, .backlog, &.{ 1, 2, 3, 4 });

    try move(&store, 3, .{ .stage = .backlog, .index = .{ .at = 0 } }, &testing.now, &ticket);
    try expect_column(&store, null, .backlog, &.{ 3, 1, 2, 4 });
    try move(&store, 3, .{ .stage = .backlog, .index = .{ .at = 3 } }, &testing.now, &ticket);
    try expect_column(&store, null, .backlog, &.{ 1, 2, 4, 3 });
    try move(&store, 1, .{ .stage = .backlog, .index = .{ .at = 2 } }, &testing.now, &ticket);
    try expect_column(&store, null, .backlog, &.{ 2, 4, 1, 3 });

    try move(&store, 4, .{ .stage = .done, .index = .{ .at = 0 } }, &testing.now, &ticket);
    try std.testing.expectEqual(board.Stage.done, ticket.stage);
    try expect_column(&store, null, .backlog, &.{ 2, 1, 3 });
    try expect_column(&store, null, .done, &.{4});
    // The counts moved with ticket 4: Backlog has 2 others for ticket 2, and
    // Done has 1.
    const past_bottom = move(
        &store,
        2,
        .{ .stage = .backlog, .index = .{ .at = 3 } },
        &testing.now,
        &ticket,
    );
    try std.testing.expectError(error.BadPosition, past_bottom);
    try move(&store, 2, .{ .stage = .done, .index = .{ .at = 1 } }, &testing.now, &ticket);
    try expect_column(&store, null, .done, &.{ 4, 2 });
    try testing.expect_counts(&store);
}

// Moves to the bottom, counted inside the move: to an empty column, to the
// bottom of another column, to the bottom of the ticket's own column, and a
// sub-ticket to the bottom among its siblings only. The column order and the
// counts are checked after each.
test "a ticket moves to the bottom of a column" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    for (0..4) |_| {
        const card: New = .{ .parent = null, .name = "Card", .dates = null };
        try create(&store, &card, &testing.now, &ticket);
    }

    try move(&store, 2, .{ .stage = .done, .index = .bottom }, &testing.now, &ticket);
    try expect_column(&store, null, .done, &.{2});
    try expect_column(&store, null, .backlog, &.{ 1, 3, 4 });
    try testing.expect_counts(&store);

    try move(&store, 4, .{ .stage = .done, .index = .bottom }, &testing.now, &ticket);
    try expect_column(&store, null, .done, &.{ 2, 4 });
    try expect_column(&store, null, .backlog, &.{ 1, 3 });
    try testing.expect_counts(&store);

    try move(&store, 2, .{ .stage = .done, .index = .bottom }, &testing.now, &ticket);
    try std.testing.expectEqual(board.Stage.done, ticket.stage);
    try expect_column(&store, null, .done, &.{ 4, 2 });
    try testing.expect_counts(&store);

    // Ticket 5 is a sub-ticket of ticket 1; the top-level tickets in Done do
    // not count among its siblings.
    try create(&store, &.{ .parent = 1, .name = "Step", .dates = null }, &testing.now, &ticket);
    try move(&store, 5, .{ .stage = .done, .index = .bottom }, &testing.now, &ticket);
    try expect_column(&store, 1, .done, &.{5});
    try expect_column(&store, null, .done, &.{ 4, 2 });
    try testing.expect_counts(&store);
}

// A sub-ticket moves among its siblings only: a top-level ticket in the same
// stage is not counted in its index. A move to where a ticket already is
// keeps the order, done twice.
test "a sub-ticket moves among its siblings, and a repeated move changes nothing" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);
    for (0..3) |_| {
        try create(&store, &.{ .parent = 1, .name = "Step", .dates = null }, &testing.now, &ticket);
    }
    const card: New = .{ .parent = null, .name = "Search", .dates = null };
    try create(&store, &card, &testing.now, &ticket);

    // Index 2 is the bottom among the 2 other siblings; the top-level
    // tickets do not count.
    try move(&store, 2, .{ .stage = .backlog, .index = .{ .at = 2 } }, &testing.now, &ticket);
    try expect_column(&store, 1, .backlog, &.{ 3, 4, 2 });
    try expect_column(&store, null, .backlog, &.{ 1, 5 });

    var before_buffer: [board.limits.rank_bytes_max]u8 = undefined;
    const before = try test_rank_in(&store, 1, 4, &before_buffer);
    for (0..2) |_| {
        try move(&store, 4, .{ .stage = .backlog, .index = .{ .at = 1 } }, &testing.now, &ticket);
        var after_buffer: [board.limits.rank_bytes_max]u8 = undefined;
        try std.testing.expectEqualStrings(before, try test_rank_in(&store, 1, 4, &after_buffer));
        try expect_column(&store, 1, .backlog, &.{ 3, 4, 2 });
    }
    try testing.expect_counts(&store);
}

// One case for each refusal and for the pair of neighbours in the error
// order. An index equal to the others' count is the bottom and passes; one
// past it is refused, in the same stage and in another.
test "a move is refused for a missing ticket, then for an index past the bottom" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    for (0..2) |_| {
        const card: New = .{ .parent = null, .name = "Card", .dates = null };
        try create(&store, &card, &testing.now, &ticket);
    }
    const Case = struct { number: u32, position: Position, broken: []const board.refusal.Refusal };
    const missing = error.NotFound;
    const past = error.BadPosition;
    const cases = [_]Case{
        .{
            .number = 3,
            .position = .{ .stage = .backlog, .index = .{ .at = 0 } },
            .broken = &.{missing},
        },
        .{
            .number = 1,
            .position = .{ .stage = .backlog, .index = .{ .at = 2 } },
            .broken = &.{past},
        },
        .{
            .number = 1,
            .position = .{ .stage = .todo, .index = .{ .at = 1 } },
            .broken = &.{past},
        },
        .{ .number = 3, .position = .{ .stage = .todo, .index = .{ .at = 9 } }, .broken = &.{
            past, missing,
        } },
    };
    for (&cases) |*case| {
        const refusal = testing.first_in_order(case.broken);
        const moved = move(&store, case.number, case.position, &testing.now, &ticket);
        try std.testing.expectError(refusal, moved);
    }
    try move(&store, 1, .{ .stage = .backlog, .index = .{ .at = 1 } }, &testing.now, &ticket);
    try move(&store, 1, .{ .stage = .todo, .index = .{ .at = 0 } }, &testing.now, &ticket);
    try testing.expect_counts(&store);
}

// Moves the bottom ticket of ten to index 1, 500 times, and makes the same
// moves in a plain list. Each new key sits between the top key and the last
// one placed there, so the keys grow until the column must be re-keyed. The
// top ticket keeps its key until then, so a changed key shows a re-key.
test "500 moves into one spot re-key the column and keep the order" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    const count = 10;
    var ticket: Ticket = undefined;
    var expected: [count]u32 = undefined;
    for (&expected) |*number| {
        const card: New = .{ .parent = null, .name = "Card", .dates = null };
        try create(&store, &card, &testing.now, &ticket);
        number.* = ticket.number;
    }
    var rekeyed = false;
    for (0..500) |_| {
        const bottom = expected[count - 1];
        // The top ticket never moves, so its key changes only in a re-key.
        var before_buffer: [board.limits.rank_bytes_max]u8 = undefined;
        const before = try test_rank(&store, expected[0], &before_buffer);
        try move(
            &store,
            bottom,
            .{ .stage = .backlog, .index = .{ .at = 1 } },
            &testing.now,
            &ticket,
        );
        std.mem.copyBackwards(u32, expected[2..], expected[1 .. count - 1]);
        expected[1] = bottom;
        var after_buffer: [board.limits.rank_bytes_max]u8 = undefined;
        const after = try test_rank(&store, expected[0], &after_buffer);
        if (!std.mem.eql(u8, before, after)) rekeyed = true;
        try expect_column(&store, null, .backlog, &expected);
    }
    try std.testing.expect(rekeyed);
    try testing.expect_counts(&store);
}

// The last key is set by SQL to the longest key at the end of the alphabet,
// so no key fits after it: the create re-keys the column, then appends.
test "a create after the last key that fits re-keys the column" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    for (0..2) |_| {
        const card: New = .{ .parent = null, .name = "Card", .dates = null };
        try create(&store, &card, &testing.now, &ticket);
    }
    const longest_last = "UPDATE ticket SET rank = printf('%.64c', 'z') WHERE number = 2";
    try store.writer.database.exec(longest_last);
    try create(&store, &.{ .parent = null, .name = "Card", .dates = null }, &testing.now, &ticket);
    try expect_column(&store, null, .backlog, &.{ 1, 2, 3 });
    var buffer: [board.limits.rank_bytes_max]u8 = undefined;
    const rekeyed = try test_rank(&store, 2, &buffer);
    try std.testing.expectEqual(board.limits.rank_even_bytes, rekeyed.len);
    try testing.expect_counts(&store);
}

// Two neighbours in Backlog are given the longest keys with nothing between
// them, by SQL. A ticket moved in from Todo between them re-keys Backlog,
// which it is not in yet.
test "a move into another stage re-keys that stage when no key fits" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    for (0..3) |_| {
        const card: New = .{ .parent = null, .name = "Card", .dates = null };
        try create(&store, &card, &testing.now, &ticket);
    }
    try move(&store, 3, .{ .stage = .todo, .index = .{ .at = 0 } }, &testing.now, &ticket);
    try store.writer.database.exec("UPDATE ticket SET rank = printf('%.63c', 'V') || '1' " ++
        "WHERE number = 1");
    try store.writer.database.exec("UPDATE ticket SET rank = printf('%.63c', 'V') || '2' " ++
        "WHERE number = 2");
    try move(&store, 3, .{ .stage = .backlog, .index = .{ .at = 1 } }, &testing.now, &ticket);
    try expect_column(&store, null, .backlog, &.{ 1, 3, 2 });
    try expect_column(&store, null, .todo, &.{});
    var buffer: [board.limits.rank_bytes_max]u8 = undefined;
    const rekeyed = try test_rank(&store, 1, &buffer);
    try std.testing.expectEqual(board.limits.rank_even_bytes, rekeyed.len);
    try testing.expect_counts(&store);
}

// A count past the board's limit, set by SQL, in a column that must re-key:
// the store refuses it as a damaged file, not with a crash.
test "a re-key of a column whose count is past the limit is Corrupt" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    for (0..2) |_| {
        const card: New = .{ .parent = null, .name = "Card", .dates = null };
        try create(&store, &card, &testing.now, &ticket);
    }
    const longest_last = "UPDATE ticket SET rank = printf('%.64c', 'z') WHERE number = 2";
    try store.writer.database.exec(longest_last);
    try store.writer.database.exec(comptime std.fmt.comptimePrint(
        "UPDATE stage_count SET count = {d}",
        .{board.limits.ticket_count_max + 1},
    ));
    const new: New = .{ .parent = null, .name = "Card", .dates = null };
    try std.testing.expectError(error.Corrupt, create(&store, &new, &testing.now, &ticket));
}

// Removes a leaf, then a parent once its sub-ticket is gone. The column
// closes up, and a new ticket gets a number never given before.
test "a leaf is removed, a parent once its sub-tickets go, and no number is reused" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);
    try create(&store, &.{ .parent = 1, .name = "Form", .dates = null }, &testing.now, &ticket);
    const card: New = .{ .parent = null, .name = "Search", .dates = null };
    try create(&store, &card, &testing.now, &ticket);

    try remove(&store, 2);
    try expect_column(&store, 1, .backlog, &.{});
    try std.testing.expectError(error.NotFound, remove(&store, 2));
    try remove(&store, 1);
    try expect_column(&store, null, .backlog, &.{3});
    // The count went down with it: ticket 3 has no others to move past.
    const past = move(
        &store,
        3,
        .{ .stage = .backlog, .index = .{ .at = 1 } },
        &testing.now,
        &ticket,
    );
    try std.testing.expectError(error.BadPosition, past);
    try create(&store, &.{ .parent = null, .name = "Board", .dates = null }, &testing.now, &ticket);
    try std.testing.expectEqual(4, ticket.number);
    try expect_column(&store, null, .backlog, &.{ 3, 4 });
    try testing.expect_counts(&store);
}

// One case for each refusal. A missing ticket has no sub-tickets, so no
// remove breaks both rules at once.
test "a remove is refused for a missing ticket, then for one with sub-tickets" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Login", .dates = null }, &testing.now, &ticket);
    try create(&store, &.{ .parent = 1, .name = "Form", .dates = null }, &testing.now, &ticket);
    try std.testing.expectError(error.NotFound, remove(&store, 3));
    try std.testing.expectError(error.HasSubTickets, remove(&store, 1));
    // The refused parent is still there, with its sub-ticket.
    try expect_column(&store, null, .backlog, &.{1});
    try expect_column(&store, 1, .backlog, &.{2});
    try testing.expect_counts(&store);
}

// A full board, set by SQL as the limit tests do, refuses a new ticket until
// one is removed: the remove takes 1 from the board's count.
test "a remove frees a place on a full board" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    const new: New = .{ .parent = null, .name = "Card", .dates = null };
    try create(&store, &new, &testing.now, &ticket);
    const full = board.limits.ticket_count_max;
    try store.writer.database.exec(comptime test_set_ticket_count(full));
    try store.writer.database.exec(comptime test_set_number_last(full));
    try std.testing.expectError(error.TicketLimit, create(&store, &new, &testing.now, &ticket));
    try remove(&store, 1);
    try create(&store, &new, &testing.now, &ticket);
}

// A column count of 0, set by SQL, for a ticket that sits in that column:
// the store refuses the remove as a damaged file rather than store -1.
test "a remove from a column whose count is 0 is Corrupt" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    try create(&store, &.{ .parent = null, .name = "Card", .dates = null }, &testing.now, &ticket);
    try store.writer.database.exec("UPDATE stage_count SET count = 0");
    try std.testing.expectError(error.Corrupt, remove(&store, 1));
}
