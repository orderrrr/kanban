//! One ticket as a change returns it and `get_ticket` reads it: everything but
//! its place among its siblings.

const std = @import("std");
const sqlite = @import("sqlite");
const board = @import("board");
const migrations = @import("migrations.zig");
const row = @import("row.zig");

number: u32,
/// Null at the top level.
parent: ?u32,
stage: board.Stage,
schedule: board.Schedule,
/// The name is the first `name_bytes` bytes, and the rest is zero. A fixed
/// buffer, sized from the limit, so reading a ticket allocates nothing.
name_buffer: [board.limits.name_bytes_max]u8,
name_bytes: u8,
/// The description is the first `description_bytes` bytes, and the rest is
/// zero.
description_buffer: [board.limits.description_bytes_max]u8,
description_bytes: u16,
/// Null for none.
colour: ?board.Colour,

/// The columns `read` takes, in its order, for a `SELECT` on `ticket`.
pub const columns = "number, parent, stage, name, start_date, due_date, description, colour";

const Ticket = @This();

/// Fills `ticket` from the current row of `statement`, a `SELECT` of `columns`.
/// A row the store could not have written is `Corrupt`.
pub fn read(ticket: *Ticket, statement: *const sqlite.Statement) error{Corrupt}!void {
    ticket.number = try row.number(statement, 0);
    ticket.parent = try row.parent(statement, 1, ticket.number);
    ticket.stage = try row.stage(statement, 2);
    ticket.name_bytes = try row.name(statement, 3, &ticket.name_buffer);
    ticket.schedule = try row.schedule(statement, 4);
    ticket.description_bytes = try row.description(statement, 6, &ticket.description_buffer);
    ticket.colour = try row.colour(statement, 7);
    std.debug.assert(ticket.name_bytes >= 1);
    if (ticket.parent) |parent| std.debug.assert(parent < ticket.number);
}

/// The ticket's name.
pub fn name(ticket: *const Ticket) []const u8 {
    std.debug.assert(ticket.name_bytes >= 1);
    return ticket.name_buffer[0..ticket.name_bytes];
}

/// The ticket's description, which may be empty.
pub fn description(ticket: *const Ticket) []const u8 {
    std.debug.assert(ticket.description_bytes <= board.limits.description_bytes_max);
    return ticket.description_buffer[0..ticket.description_bytes];
}

/// The `ticket` columns a test row fills, in the order of its `VALUES`.
const test_insert = "INSERT INTO ticket (number, parent, depth, stage, rank, name, " ++
    "start_date, due_date, description, created_at, updated_at, colour) VALUES ";

test "a ticket row reads back into a Ticket" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try database.exec(migrations.all[0].sql);
    // Migration 7 (index 6) adds the colour column.
    try database.exec(migrations.all[6].sql);
    try database.exec(test_insert ++
        \\(1, NULL, 1, 2, 'V', 'Login page', '2026-11-20', '2026-11-30',
        \\  'Users sign in.', 't', 't', 1),
        \\(2, 1, 2, 0, 'V', 'Write the design note', NULL, NULL, '', 't', 't', NULL),
        \\(3, 1, 2, 0, 'W', replace(hex(zeroblob(32)), '00', '😀'), NULL, NULL, '', 't', 't',
        \\  5);
    );
    var rows = try database.prepare("SELECT " ++ columns ++ " FROM ticket ORDER BY number");
    defer rows.finalize();

    var ticket: Ticket = undefined;
    try std.testing.expectEqual(.row, try rows.step());
    try ticket.read(&rows);
    try std.testing.expectEqual(1, ticket.number);
    try std.testing.expectEqual(null, ticket.parent);
    try std.testing.expectEqual(board.Stage.in_progress, ticket.stage);
    try std.testing.expectEqualStrings("Login page", ticket.name());
    try std.testing.expectEqualStrings("2026-11-30", &ticket.schedule.dates.due);
    try std.testing.expectEqualStrings("Users sign in.", ticket.description());
    try std.testing.expectEqual(board.Colour.orange, ticket.colour.?);

    try std.testing.expectEqual(.row, try rows.step());
    try ticket.read(&rows);
    try std.testing.expectEqual(1, ticket.parent.?);
    try std.testing.expectEqual(board.Stage.backlog, ticket.stage);
    try std.testing.expectEqual(board.Schedule.none, ticket.schedule);
    try std.testing.expectEqualStrings("", ticket.description());
    try std.testing.expectEqual(null, ticket.colour);
    // The buffer used again holds nothing of the earlier, longer text.
    try std.testing.expect(std.mem.allEqual(u8, ticket.description_buffer[0..32], 0));

    // The longest name the store keeps: 32 characters of 4 bytes.
    try std.testing.expectEqual(.row, try rows.step());
    try ticket.read(&rows);
    try std.testing.expectEqual(board.limits.name_bytes_max, ticket.name().len);
    try std.testing.expectEqual(board.Colour.purple, ticket.colour.?);
}

// Each row breaks one thing the store keeps to, one row at a time, so each
// refusal is its own. CHECKs are off, as another program might have them.
test "a row the store could not have written is Corrupt" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try database.exec(migrations.all[0].sql);
    // Migration 7 (index 6) adds the colour column.
    try database.exec(migrations.all[6].sql);
    try database.exec("PRAGMA ignore_check_constraints = ON");
    const damaged = [_][:0]const u8{
        "(1, NULL, 1, 0, 'V', printf('%.33c', 'x'), NULL, NULL, '', 't', 't', NULL)",
        "(1, NULL, 1, 0, 'V', ' Padded', NULL, NULL, '', 't', 't', NULL)",
        "(1, NULL, 1, 0, 'V', '', NULL, NULL, '', 't', 't', NULL)",
        "(1, NULL, 1, 0, 'V', x'41', NULL, NULL, '', 't', 't', NULL)",
        "(1, NULL, 1, 0, 'V', CAST(x'FF' AS TEXT), NULL, NULL, '', 't', 't', NULL)",
        "(1, NULL, 1, 0, 'V', 'Name', NULL, NULL, printf('%.4001c', 'x'), 't', 't', NULL)",
        "(1, NULL, 1, 0, 'V', 'Name', NULL, NULL, 'Padded ', 't', 't', NULL)",
        "(1, NULL, 1, 2.5, 'V', 'Name', NULL, NULL, '', 't', 't', NULL)",
        "(1, NULL, 1, 4, 'V', 'Name', NULL, NULL, '', 't', 't', NULL)",
        "(1, NULL, 1, 0, 'V', 'Name', '2026-11-20', NULL, '', 't', 't', NULL)",
        "(1, NULL, 1, 0, 'V', 'Name', '2026-02-30', '2026-03-01', '', 't', 't', NULL)",
        "(1, NULL, 1, 0, 'V', 'Name', '2026-11-21', '2026-11-20', '', 't', 't', NULL)",
        "(0, NULL, 1, 0, 'V', 'Name', NULL, NULL, '', 't', 't', NULL)",
        "(100000000, NULL, 1, 0, 'V', 'Name', NULL, NULL, '', 't', 't', NULL)",
        "(2, 2, 2, 0, 'V', 'Its own parent', NULL, NULL, '', 't', 't', NULL)",
        "(2, 3, 2, 0, 'V', 'A later parent', NULL, NULL, '', 't', 't', NULL)",
        "(2, 'x', 2, 0, 'V', 'Name', NULL, NULL, '', 't', 't', NULL)",
        "(1, NULL, 1, 0, 'V', 'Name', NULL, NULL, '', 't', 't', 6)",
        "(1, NULL, 1, 0, 'V', 'Name', NULL, NULL, '', 't', 't', -1)",
        "(1, NULL, 1, 0, 'V', 'Name', NULL, NULL, '', 't', 't', 256)",
        "(1, NULL, 1, 0, 'V', 'Name', NULL, NULL, '', 't', 't', 2.5)",
        "(1, NULL, 1, 0, 'V', 'Name', NULL, NULL, '', 't', 't', 'red')",
    };
    for (damaged) |values| {
        try database.exec("DELETE FROM ticket");
        var insert_buffer: [512]u8 = undefined;
        const insert = try std.fmt.bufPrintSentinel(&insert_buffer, "{s}{s}", .{
            test_insert,
            values,
        }, 0);
        try database.exec(insert);
        var rows = try database.prepare("SELECT " ++ columns ++ " FROM ticket");
        defer rows.finalize();

        var ticket: Ticket = undefined;
        try std.testing.expectEqual(.row, try rows.step());
        std.testing.expectError(error.Corrupt, ticket.read(&rows)) catch |failure| {
            std.debug.print("not refused: {s}\n", .{values});
            return failure;
        };
    }
}
