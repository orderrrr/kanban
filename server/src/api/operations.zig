//! The board's operations, each one call to the store: what an HTTP route and
//! an MCP tool both do once their input is parsed, so the two cannot disagree.
//! A read runs on the request thread's own reader; a change takes its turn at
//! the store's one writer. A result goes in the worker's result slot, and the
//! operation gives a pointer to it, valid until the next operation on that
//! slot. An operation takes the slot only, not the whole worker, so it cannot
//! touch the request's buffers.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const Worker = @import("Worker.zig");
const Changes = @import("Changes.zig");

/// The level under `parent` (null for the top).
pub fn get_level(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    parent: ?u32,
) store.levels.ReadError!*const store.levels.Level {
    if (parent) |number| std.debug.assert(number >= 1);
    result_slot.* = .{ .level = undefined };
    const result = &result_slot.level;
    try store.levels.get_level(reader, parent, result);
    if (parent) |number| {
        std.debug.assert(result.parent.?.number == number);
    } else {
        std.debug.assert(result.parent == null);
    }
    return result;
}

/// The page of `column` after the cursor `after`, which an earlier page gave.
pub fn list_column(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    column: store.levels.Column,
    after: *const store.levels.Cursor,
) store.levels.ReadError!*const store.levels.ColumnPage {
    if (column.parent) |number| std.debug.assert(number >= 1);
    std.debug.assert(after.number >= 1);
    std.debug.assert(after.number <= board.limits.generated_number_max);
    std.debug.assert(board.rank.is_key(after.rank()));
    result_slot.* = .{ .column_page = undefined };
    const result = &result_slot.column_page;
    try store.levels.list_column(reader, column, after, result);
    std.debug.assert(result.card_count <= board.limits.column_page_card_count);
    if (result.next != null) {
        std.debug.assert(result.card_count == board.limits.column_page_card_count);
    }
    return result;
}

/// Ticket `number` with the tickets above it.
pub fn get_ticket(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    number: u32,
) store.levels.ReadError!*const Worker.TicketTrail {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket_trail = undefined };
    const result = &result_slot.ticket_trail;
    try store.levels.get_ticket(reader, number, &result.ticket, &result.trail);
    std.debug.assert(result.ticket.number == number);
    return result;
}

/// Makes the ticket `new` at the bottom of Backlog.
pub fn create_ticket(
    changes: *Changes,
    result_slot: *Worker.Result,
    new: *const store.tickets.New,
) store.tickets.CreateError!*const store.Ticket {
    if (new.parent) |parent| std.debug.assert(parent >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        defer changes.end();

        try store.tickets.create(changes.store, new, &now, result);
    }
    std.debug.assert(result.number >= 1);
    std.debug.assert(result.parent == new.parent);
    std.debug.assert(result.stage == .backlog);
    return result;
}

/// Renames ticket `number` to `name`.
pub fn rename_ticket(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    name: []const u8,
) store.tickets.RenameError!*const store.Ticket {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        defer changes.end();

        try store.tickets.rename(changes.store, number, name, &now, result);
    }
    std.debug.assert(result.number == number);
    std.debug.assert(result.name().len >= 1);
    return result;
}

/// Schedules ticket `number` on `dates`, or clears its schedule when null.
pub fn set_schedule(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    dates: ?*const store.tickets.Dates,
) store.tickets.SetScheduleError!*const store.Ticket {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        defer changes.end();

        try store.tickets.set_schedule(changes.store, number, dates, &now, result);
    }
    std.debug.assert(result.number == number);
    std.debug.assert((dates == null) == (result.schedule == .none));
    return result;
}

/// Sets ticket `number`'s description to `description`.
pub fn set_description(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    description: []const u8,
) store.tickets.SetDescriptionError!*const store.Ticket {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        defer changes.end();

        try store.tickets.set_description(changes.store, number, description, &now, result);
    }
    std.debug.assert(result.number == number);
    // The store keeps the description trimmed.
    std.debug.assert(result.description().len <= description.len);
    return result;
}

/// Moves ticket `number` to `position`.
pub fn move_ticket(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    position: store.tickets.Position,
) store.tickets.MoveError!*const store.Ticket {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .ticket = undefined };
    const result = &result_slot.ticket;
    {
        const now = changes.begin();
        defer changes.end();

        try store.tickets.move(changes.store, number, position, &now, result);
    }
    std.debug.assert(result.number == number);
    std.debug.assert(result.stage == position.stage);
    return result;
}

/// Removes ticket `number`, which has no sub-tickets.
pub fn remove_ticket(changes: *Changes, number: u32) store.tickets.RemoveError!void {
    std.debug.assert(number >= 1);
    // A removal stamps no time; it only takes its turn at the writer.
    _ = changes.begin();
    defer changes.end();

    try store.tickets.remove(changes.store, number);
}

/// The page of comments `cursor` names, newest first.
pub fn list_comments(
    reader: *store.Connection,
    result_slot: *Worker.Result,
    cursor: *const store.levels.CommentCursor,
) store.levels.ReadError!*const store.levels.CommentPage {
    std.debug.assert(cursor.ticket >= 1);
    if (cursor.before) |before| std.debug.assert(before >= 1);
    result_slot.* = .{ .comment_page = undefined };
    const result = &result_slot.comment_page;
    try store.levels.list_comments(reader, cursor, result);
    std.debug.assert(result.comment_count <= board.limits.comment_page_comment_count);
    // A page with more after it is full, and `next` is its last comment; the
    // page is newest first, all before the cursor.
    if (result.next) |next| {
        std.debug.assert(result.comment_count == board.limits.comment_page_comment_count);
        std.debug.assert(next == result.slice()[result.comment_count - 1].number);
    }
    var newer: ?u32 = cursor.before;
    for (result.slice()) |*comment| {
        if (newer) |number| std.debug.assert(comment.number < number);
        newer = comment.number;
    }
    return result;
}

/// Adds a comment with `text` to ticket `number`.
pub fn add_comment(
    changes: *Changes,
    result_slot: *Worker.Result,
    number: u32,
    text: []const u8,
) store.comments.AddError!*const store.Comment {
    std.debug.assert(number >= 1);
    result_slot.* = .{ .comment = undefined };
    const result = &result_slot.comment;
    {
        const now = changes.begin();
        defer changes.end();

        try store.comments.add(changes.store, number, text, &now, result);
    }
    std.debug.assert(result.number >= 1);
    std.debug.assert(result.ticket == number);
    // The store keeps the text trimmed, and refuses it blank.
    std.debug.assert(result.text().len >= 1);
    std.debug.assert(result.text().len <= text.len);
    return result;
}

/// Removes comment `number`.
pub fn remove_comment(changes: *Changes, number: u32) store.comments.RemoveError!void {
    std.debug.assert(number >= 1);
    // A removal stamps no time; it only takes its turn at the writer.
    _ = changes.begin();
    defer changes.end();

    try store.comments.remove(changes.store, number);
}
