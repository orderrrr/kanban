//! The level reads: one ticket with its trail, a level's first pages, and a
//! column's next page. Each runs on a reader, in one read transaction, so it
//! sees the board as one change left it.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const Store = @import("Store.zig");
const Ticket = @import("Ticket.zig");
const Trail = @import("Trail.zig");
const tickets = @import("tickets.zig");
const Connection = @import("Connection.zig");
const testing = @import("testing.zig");

/// What `get_ticket` can refuse, and its failures.
pub const GetTicketError = error{NotFound} || Connection.Error;

/// Reads ticket `number` into `ticket`, and the tickets above it into
/// `trail`, on `reader`. A ticket not on the board is `NotFound`.
pub fn get_ticket(
    reader: *Connection,
    number: u32,
    ticket: *Ticket,
    trail: *Trail,
) GetTicketError!void {
    std.debug.assert(number >= 1);
    try reader.read(get_ticket_snapshot, .{ number, ticket, trail });
    if (trail.last()) |step| {
        std.debug.assert(step.number == ticket.parent.?);
    } else {
        std.debug.assert(ticket.parent == null);
    }
}

/// The part of `get_ticket` inside its read transaction.
fn get_ticket_snapshot(
    reader: *Connection,
    number: u32,
    ticket: *Ticket,
    trail: *Trail,
) GetTicketError!void {
    std.debug.assert(reader.database.in_transaction());
    const statement = reader.statements.get(.ticket_get);
    defer statement.reset();
    try statement.bind_all(&.{.{ .integer = number }});
    if (try statement.step() == .done) return error.NotFound;
    try ticket.read(statement);
    if (try statement.step() != .done) return error.Corrupt;
    std.debug.assert(ticket.number == number);
    try trail.read(reader, ticket.parent);
}

// Makes a chain three deep and reads the deepest: its trail is the two above
// it, top first.
test "a ticket at depth 3 reads back with a trail of 2" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const names = [_][]const u8{ "Login", "Form", "Password field" };
    var parent: ?u32 = null;
    for (names) |name| {
        const new: tickets.New = .{ .parent = parent, .name = name, .dates = null };
        try tickets.create(&store, &new, &testing.now, &made);
        parent = made.number;
    }
    try tickets.set_description(&store, 3, "Hide the text.", &testing.now, &made);

    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try get_ticket(&store.readers[0], 3, &ticket, &trail);
    try std.testing.expectEqualStrings("Password field", ticket.name());
    try std.testing.expectEqualStrings("Hide the text.", ticket.description());
    try std.testing.expectEqual(2, trail.step_count);
    try std.testing.expectEqual(1, trail.steps[0].number);
    try std.testing.expectEqualStrings("Login", trail.steps[0].name());
    try std.testing.expectEqual(2, trail.steps[1].number);
    try std.testing.expectEqualStrings("Form", trail.steps[1].name());
}

// A top-level ticket has an empty trail; a number not on the board, or one
// removed, is `NotFound`.
test "a top-level ticket has no trail, and a missing one is NotFound" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &new, &testing.now, &made);
    try tickets.create(&store, &new, &testing.now, &made);
    try tickets.remove(&store, 2);

    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try get_ticket(&store.readers[0], 1, &ticket, &trail);
    try std.testing.expectEqual(0, trail.step_count);
    try std.testing.expectError(error.NotFound, get_ticket(&store.readers[0], 2, &ticket, &trail));
    try std.testing.expectError(error.NotFound, get_ticket(&store.readers[0], 3, &ticket, &trail));
}

// Every change refused for its own rule leaves the ticket as it was: name,
// schedule, description and stage, read back with `get_ticket`.
test "a refused change leaves the ticket as it was" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    const week: tickets.Dates = .{ .start = "2026-11-23", .due = "2026-11-30" };
    const new: tickets.New = .{ .parent = null, .name = "Login", .dates = week };
    try tickets.create(&store, &new, &testing.now, &made);
    try tickets.set_description(&store, 1, "Users sign in.", &testing.now, &made);

    try std.testing.expectError(error.Blank, tickets.rename(&store, 1, " ", &testing.now, &made));
    const bad_dates: tickets.Dates = .{ .start = "2026-02-30", .due = "2026-03-01" };
    const scheduled = tickets.set_schedule(&store, 1, &bad_dates, &testing.now, &made);
    try std.testing.expectError(error.BadSchedule, scheduled);
    const too_long = comptime testing.repeated("x", board.limits.description_chars_max + 1);
    const described = tickets.set_description(&store, 1, too_long, &testing.now, &made);
    try std.testing.expectError(error.TooLong, described);
    const moved = tickets.move(&store, 1, .{ .stage = .done, .index = 1 }, &testing.now, &made);
    try std.testing.expectError(error.BadPosition, moved);

    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try get_ticket(&store.readers[0], 1, &ticket, &trail);
    try std.testing.expectEqualStrings("Login", ticket.name());
    try std.testing.expectEqualStrings("2026-11-30", &ticket.schedule.dates.due);
    try std.testing.expectEqualStrings("Users sign in.", ticket.description());
    try std.testing.expectEqual(board.Stage.backlog, ticket.stage);
}

// A chain 32 deep: the deepest ticket's trail holds every level above it.
test "a ticket at the deepest level has a full trail" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var made: Ticket = undefined;
    var parent: ?u32 = null;
    for (0..board.limits.depth_max) |_| {
        const new: tickets.New = .{ .parent = parent, .name = "Level", .dates = null };
        try tickets.create(&store, &new, &testing.now, &made);
        parent = made.number;
    }
    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try get_ticket(&store.readers[0], board.limits.depth_max, &ticket, &trail);
    try std.testing.expectEqual(Trail.step_count_max, trail.step_count);
    try std.testing.expectEqual(1, trail.steps[0].number);
}

// Damaged files written by SQL with the checks off: a trail whose parent row
// is gone, and a chain deeper than the deepest nesting. Each read is
// `Corrupt`, and the reader is ready for the next read after it.
test "a trail with a missing parent or past the deepest level is Corrupt" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    const writer = &store.writer.database;
    try writer.exec("PRAGMA foreign_keys = OFF");
    try writer.exec("PRAGMA ignore_check_constraints = ON");
    // Tickets 1 to 34, each under the one before: ticket 34 has 33 above it.
    try writer.exec(
        \\WITH RECURSIVE chain(number) AS (
        \\  SELECT 1 UNION ALL SELECT number + 1 FROM chain WHERE number < 34)
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\SELECT number, nullif(number - 1, 0), min(number, 32), 0, 'V', 'Level', 't', 't'
        \\FROM chain;
    );
    // Ticket 100's parent, 99, is not on the board.
    try writer.exec(
        \\INSERT INTO ticket (number, parent, depth, stage, rank, name, created_at, updated_at)
        \\VALUES (100, 99, 2, 0, 'V', 'Orphan', 't', 't');
    );
    const reader = &store.readers[0];
    var ticket: Ticket = undefined;
    var trail: Trail = undefined;
    try std.testing.expectError(error.Corrupt, get_ticket(reader, 34, &ticket, &trail));
    try std.testing.expectError(error.Corrupt, get_ticket(reader, 100, &ticket, &trail));
    try get_ticket(reader, 32, &ticket, &trail);
    try std.testing.expectEqual(Trail.step_count_max, trail.step_count);
}
