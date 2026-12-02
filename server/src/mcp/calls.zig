//! Each tool's call: its arguments parsed, then the same operation as its
//! HTTP route, in the route's error order: a malformed argument first, then
//! the board's refusals, in `board.refusal.order`.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const api = @import("api");
const arguments = @import("arguments.zig");
const Outcome = @import("outcome.zig").Outcome;
const tools = @import("tools.zig");
const test_mcp = @import("test_mcp.zig");

/// What a call fails with that is not the board's refusal: the store's
/// fault, which the call's answer gives as a server fault.
pub const Fault = store.Connection.Error;

/// A tool's call: it reads its arguments from `call`'s body, on
/// `parse_arena` (the envelope's), runs its operation on `call`'s store
/// connections, and gives what came of it.
pub const Call = *const fn (
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome;

/// `get_level`: the level under `parent`, or the top.
pub fn get_level(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.GetLevel;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "get_level");
    const parent = ticket_number(given.parent) catch return invalid_id;
    const level = api.operations.get_level(
        call.reader,
        &call.worker.result,
        parent,
    ) catch |cause| return refused_or_fault(cause, ticket_of(parent));
    return .{ .value = .{ .level = level } };
}

/// `list_column`: a page of one column, after a cursor a page gave. As in
/// the route, the cursor is read before the parent's ID.
pub fn list_column(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.ListColumn;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "list_column");
    const after = api.column_cursor.parse(given.after.value) catch return bad_cursor_after;
    const parent = ticket_number(given.parent) catch return invalid_id;
    const column: store.levels.Column = .{ .parent = parent, .stage = given.column.stage };
    const page = api.operations.list_column(
        call.reader,
        &call.worker.result,
        column,
        &after,
        board.limits.column_page_card_count,
    ) catch |cause| return refused_or_fault(cause, ticket_of(parent));
    return .{ .value = .{ .column_page = page } };
}

/// `get_ticket`: the ticket with its trail.
pub fn get_ticket(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.GetTicket;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "get_ticket");
    const number = ticket_required(given.id) catch return invalid_id;
    const trail = api.operations.get_ticket(
        call.reader,
        &call.worker.result,
        number,
    ) catch |cause| return refused_or_fault(cause, .{ .ticket = number });
    return .{ .value = .{ .ticket_trail = trail } };
}

/// `search_tickets`: the best tickets for the query, best first. As the
/// route's `q`, the query is trimmed, and under 3 characters gives none.
pub fn search_tickets(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.SearchTickets;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "search_tickets");
    const page = api.operations.search(
        call.reader,
        call.site.io,
        &call.worker.result,
        given.query.value,
        call.site.search_limits,
    ) catch |cause| return refused_or_fault(cause, null);
    std.debug.assert(page.result_count <= board.limits.search_result_count_max);
    return .{ .value = .{ .search_page = page } };
}

/// `list_comments`: a page of a ticket's comments, newest first. As in the
/// route, `before` is read before the ticket's ID, and one that is not a
/// comment's ID is malformed, not a refused ID.
pub fn list_comments(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.ListComments;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "list_comments");
    const before: ?u32 = if (given.before) |text|
        board.comment_id.parse(text.value) catch return bad_cursor_before
    else
        null;
    const number = ticket_required(given.ticket_id) catch return invalid_id;
    const cursor: store.levels.CommentCursor = .{ .ticket = number, .before = before };
    const page = api.operations.list_comments(
        call.reader,
        &call.worker.result,
        &cursor,
    ) catch |cause| return refused_or_fault(cause, .{ .ticket = number });
    return .{ .value = .{ .comment_page = page } };
}

/// `create_ticket`: a ticket at the bottom of Backlog. As in the route, the
/// parent's ID is read after the arguments' shape, and the dates are the
/// store's to check.
pub fn create_ticket(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.CreateTicket;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "create_ticket");
    const parent = ticket_number(given.parent) catch return invalid_id;
    const new: store.tickets.New = .{
        .parent = parent,
        .name = given.name.value,
        .dates = given.dates,
    };
    const ticket = api.operations.create_ticket(
        call.changes,
        &call.worker.result,
        &new,
    ) catch |cause| return refused_or_fault(cause, ticket_of(parent));
    std.debug.assert(ticket.number >= 1);
    return .{ .value = .{ .ticket = ticket } };
}

/// `rename_ticket`.
pub fn rename_ticket(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.RenameTicket;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "rename_ticket");
    const number = ticket_required(given.id) catch return invalid_id;
    const ticket = api.operations.rename_ticket(
        call.changes,
        &call.worker.result,
        number,
        given.name.value,
    ) catch |cause| return refused_or_fault(cause, .{ .ticket = number });
    std.debug.assert(ticket.number == number);
    return .{ .value = .{ .ticket = ticket } };
}

/// `set_schedule`: both dates, or both null to clear them.
pub fn set_schedule(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.SetSchedule;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "set_schedule");
    const number = ticket_required(given.id) catch return invalid_id;
    const ticket = api.operations.set_schedule(
        call.changes,
        &call.worker.result,
        number,
        if (given.dates) |*both| both else null,
    ) catch |cause| return refused_or_fault(cause, .{ .ticket = number });
    std.debug.assert(ticket.number == number);
    return .{ .value = .{ .ticket = ticket } };
}

/// `set_description`.
pub fn set_description(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.SetDescription;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "set_description");
    const number = ticket_required(given.id) catch return invalid_id;
    const ticket = api.operations.set_description(
        call.changes,
        &call.worker.result,
        number,
        given.description.value,
    ) catch |cause| return refused_or_fault(cause, .{ .ticket = number });
    std.debug.assert(ticket.number == number);
    return .{ .value = .{ .ticket = ticket } };
}

/// `move_ticket`: to `index` in `column`, or to its bottom when the index is
/// left out. An index the store cannot hold is past every column, so it is
/// refused as `bad_position` after `not_found`, as in the route.
pub fn move_ticket(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.MoveTicket;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "move_ticket");
    const number = ticket_required(given.id) catch return invalid_id;
    const position: store.tickets.Position = .{
        .stage = given.column.stage,
        .index = if (given.index) |index| index.at() else .bottom,
    };
    const ticket = api.operations.move_ticket(
        call.changes,
        &call.worker.result,
        number,
        position,
    ) catch |cause| return refused_or_fault(cause, .{ .ticket = number });
    std.debug.assert(ticket.number == number);
    return .{ .value = .{ .ticket = ticket } };
}

/// `set_ticket_colour`: a colour's name, or null to clear it. As in the
/// route, a name that is no colour is refused as `bad_colour` after
/// `not_found`.
pub fn set_ticket_colour(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.SetTicketColour;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "set_ticket_colour");
    const number = ticket_required(given.id) catch return invalid_id;
    const ticket = api.operations.set_colour(
        call.changes,
        &call.worker.result,
        number,
        if (given.colour) |colour| colour.value else null,
    ) catch |cause| return refused_or_fault(cause, .{ .ticket = number });
    std.debug.assert(ticket.number == number);
    if (given.colour == null) std.debug.assert(ticket.colour == null);
    return .{ .value = .{ .ticket = ticket } };
}

/// `remove_ticket`: a ticket with no sub-tickets.
pub fn remove_ticket(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.RemoveTicket;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "remove_ticket");
    const number = ticket_required(given.id) catch return invalid_id;
    api.operations.remove_ticket(call.changes, number) catch |cause| {
        return refused_or_fault(cause, .{ .ticket = number });
    };
    std.debug.assert(number >= 1);
    return .{ .removed = .{ .ticket = number } };
}

/// `add_comment`.
pub fn add_comment(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.AddComment;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "add_comment");
    const number = ticket_required(given.ticket_id) catch return invalid_id;
    const comment = api.operations.add_comment(
        call.changes,
        &call.worker.result,
        number,
        given.text.value,
    ) catch |cause| return refused_or_fault(cause, .{ .ticket = number });
    std.debug.assert(comment.ticket == number);
    return .{ .value = .{ .comment = comment } };
}

/// `remove_comment`.
pub fn remove_comment(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.RemoveComment;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "remove_comment");
    const number = board.comment_id.parse(given.id.value) catch return invalid_id;
    api.operations.remove_comment(call.changes, number) catch |cause| {
        return refused_or_fault(cause, .{ .comment = number });
    };
    std.debug.assert(number >= 1);
    std.debug.assert(number <= board.limits.generated_number_max);
    return .{ .removed = .{ .comment = number } };
}

/// `list_decisions`: a page of the open or decided decisions on a ticket
/// and below it, or on the whole board.
pub fn list_decisions(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.ListDecisions;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "list_decisions");
    // As in the route, `after` is read before the parent's ID, so a bad
    // cursor is bad arguments even when the ID is not one.
    const after: ?u32 = if (given.after) |text|
        board.decision_id.parse(text.value) catch return bad_cursor_decision
    else
        null;
    const parent = ticket_number(given.parent) catch return invalid_id;
    const cursor: store.decisions.ListCursor = .{
        .ticket = parent,
        .state = given.state.state,
        .after = after,
    };
    const page = api.operations.list_decisions(
        call.reader,
        &call.worker.result,
        &cursor,
    ) catch |cause| return refused_or_fault(cause, ticket_of(parent));
    std.debug.assert(page.decision_count <= board.limits.decision_page_decision_count);
    // A page runs on past the cursor in its state's order.
    if (page.next) |next| if (after) |cursor_after| switch (cursor.state) {
        .open => std.debug.assert(next > cursor_after),
        .decided => std.debug.assert(next < cursor_after),
    };
    return .{ .value = .{ .decision_page = page } };
}

/// `get_decision`.
pub fn get_decision(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.GetDecision;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "get_decision");
    const number = board.decision_id.parse(given.id.value) catch return invalid_id;
    const decision = api.operations.get_decision(
        call.reader,
        &call.worker.result,
        number,
    ) catch |cause| return refused_or_fault(cause, .{ .decision = number });
    std.debug.assert(decision.number == number);
    return .{ .value = .{ .decision = decision } };
}

/// `ask_decision`.
pub fn ask_decision(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.AskDecision;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "ask_decision");
    const number = ticket_number(given.ticket_id) catch return invalid_id;
    const request: store.decisions.Ask = .{
        .place = .of(number),
        .question = given.question.value,
        .options = given.options.items(),
        .asked_by = given.asked_by.value,
    };
    const decision = api.operations.ask_decision(
        call.changes,
        &call.worker.result,
        &request,
    ) catch |cause| return refused_or_fault(cause, ticket_of(number));
    std.debug.assert(std.meta.eql(decision.place.ticket_number(), number));
    return .{ .value = .{ .decision = decision } };
}

/// `record_decision`.
pub fn record_decision(
    call: *const api.McpCall,
    parse_arena: *std.heap.FixedBufferAllocator,
) Fault!Outcome {
    std.debug.assert(call.body.len <= api.limits.body_bytes_max);
    const Arguments = arguments.RecordDecision;
    const given = arguments.parse(Arguments, call.body, parse_arena) orelse
        return bad_arguments(Arguments, "record_decision");
    const number = ticket_number(given.ticket_id) catch return invalid_id;
    const request: store.decisions.Record = .{
        .ask = .{
            .place = .of(number),
            .question = given.question.value,
            .options = given.options.items(),
            .asked_by = given.agent.value,
        },
        .answer = given.answer.value,
        .note = if (given.note) |note| note.value else "",
    };
    const decision = api.operations.record_decision(
        call.changes,
        &call.worker.result,
        &request,
    ) catch |cause| return refused_or_fault(cause, ticket_of(number));
    std.debug.assert(std.meta.eql(decision.place.ticket_number(), number));
    return .{ .value = .{ .decision = decision } };
}

/// The outcome of arguments not of `Arguments`' shape, for the tool
/// `tool_name`, which must be in the tool table.
fn bad_arguments(comptime Arguments: type, comptime tool_name: []const u8) Outcome {
    comptime {
        var found = false;
        for (tools.table) |tool| {
            if (std.mem.eql(u8, tool.name, tool_name)) found = true;
        }
        std.debug.assert(found);
    }
    const sentence = comptime arguments.sentence(Arguments, tool_name);
    return .{ .bad_arguments = sentence };
}

/// The outcomes of a cursor that is not one a page gave: its shape is right,
/// so the sentence says what it must be.
const bad_cursor_after: Outcome = .{
    .bad_arguments = "`after` is not a cursor a page gave: use a page's `next`.",
};
const bad_cursor_before: Outcome = .{
    .bad_arguments = "`before` is not a comment's ID a page gave: use a page's `next`.",
};
const bad_cursor_decision: Outcome = .{
    .bad_arguments = "`after` is not a decision's ID a page gave: use a page's `next`.",
};

/// The outcome of an ID that is not one: it is not given back.
const invalid_id: Outcome = .{ .refused = .{ .refusal = error.InvalidId, .id = null } };

/// The ticket `id` names, or null for none (the top level).
fn ticket_number(id: ?api.body.Text) error{InvalidId}!?u32 {
    return try ticket_required(id orelse return null);
}

/// Whether the error set `Set` has the error `name`.
fn refused_or_fault_in_set(comptime Set: type, comptime name: []const u8) bool {
    for (@typeInfo(Set).error_set.error_names.?) |set_name| {
        if (std.mem.eql(u8, set_name, name)) return true;
    }
    return false;
}

/// The ticket a required `id` names.
fn ticket_required(id: api.body.Text) error{InvalidId}!u32 {
    const number = try board.ticket_id.parse(id.value);
    std.debug.assert(number >= 1);
    std.debug.assert(number <= board.limits.generated_number_max);
    return number;
}

/// The ID of ticket `number`, or null for the top level.
fn ticket_of(number: ?u32) ?Outcome.Id {
    const ticket = number orelse return null;
    std.debug.assert(ticket >= 1);
    return .{ .ticket = ticket };
}

/// The outcome of an operation's failure `cause`: the board's refusal, about
/// `id`, or else the store's fault, which the caller answers as a server
/// fault. Each error an operation can give is one or the other, which is
/// checked when it is built.
fn refused_or_fault(cause: anytype, id: ?Outcome.Id) Fault!Outcome {
    const names = @typeInfo(@TypeOf(cause)).error_set.error_names.?;
    comptime {
        for (names) |name| {
            const in_refusal = refused_or_fault_in_set(board.refusal.Refusal, name);
            if (!in_refusal) std.debug.assert(refused_or_fault_in_set(Fault, name));
        }
    }
    inline for (names) |name| {
        if (cause == @field(anyerror, name)) {
            if (comptime refused_or_fault_in_set(board.refusal.Refusal, name)) {
                const refusal = @field(board.refusal.Refusal, name);
                return .{ .refused = .{ .refusal = refusal, .id = id } };
            }
            return @field(Fault, name);
        }
    }
    unreachable; // `cause` is one of its own set's errors.
}

// The top level and a ticket's level, as `get_level` gives them: the parent
// with its trail, and each column's count and first page.
test "get_level reads the top level and a ticket's level" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");

    var top = try board_test.call("get_level", "{}");
    defer top.deinit();
    const top_level = (try top.structured()).object;
    try std.testing.expectEqual(.null, std.meta.activeTag(top_level.get("parent").?));
    const backlog = top_level.get("columns").?.object.get("backlog").?.object;
    try std.testing.expectEqual(1, backlog.get("count").?.integer);
    const first_card = backlog.get("cards").?.array.items[0].object;
    try std.testing.expectEqualStrings("TL-1", first_card.get("id").?.string);

    var under = try board_test.call("get_level", "{\"parent\":\"TL-1\"}");
    defer under.deinit();
    const level = (try under.structured()).object;
    try std.testing.expectEqualStrings("TL-1", level.get("parent").?.object.get("id").?.string);
    try std.testing.expectEqual(1, level.get("trail").?.array.items.len);

    var missing = try board_test.call("get_level", "{\"parent\":\"TL-9\"}");
    defer missing.deinit();
    try std.testing.expectEqualStrings("not_found", try missing.refusal_code());
    var invalid = try board_test.call("get_level", "{\"parent\":\"tl-1\"}");
    defer invalid.deinit();
    try std.testing.expectEqualStrings("invalid_id", try invalid.refusal_code());
}

// A column of 260 cards, paged from `get_level`'s first page with
// `list_column` to its end: every card once, in order. A cursor that is not
// one a page gave is a bad argument, as it is malformed for the route.
test "list_column pages a column to its end" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    const card_count = 260;
    for (0..card_count) |_| try board_test.add_ticket(null, "Card");

    var level = try board_test.call("get_level", "{}");
    defer level.deinit();
    const backlog = (try level.structured()).object.get("columns").?.object.get("backlog").?.object;
    var seen: u32 = @intCast(backlog.get("cards").?.array.items.len);
    try std.testing.expectEqual(50, seen);
    var next_buffer: [api.column_cursor.text_bytes_max]u8 = undefined;
    var next: ?[]const u8 = try next_copy(backlog.getPtr("next").?, &next_buffer);
    var page_count: u32 = 0;
    while (next) |cursor| : (page_count += 1) {
        try std.testing.expect(page_count < card_count);
        var arguments_buffer: [128]u8 = undefined;
        const format = "{{\"column\":\"backlog\",\"after\":\"{s}\"}}";
        const call_arguments = try std.fmt.bufPrint(&arguments_buffer, format, .{cursor});
        var page = try board_test.call("list_column", call_arguments);
        defer page.deinit();
        const cards = (try page.structured()).object.get("cards").?.array.items;
        for (cards, seen + 1..) |card, number| {
            var id_buffer: [16]u8 = undefined;
            const id = try std.fmt.bufPrint(&id_buffer, "TL-{d}", .{number});
            try std.testing.expectEqualStrings(id, card.object.get("id").?.string);
        }
        seen += @intCast(cards.len);
        next = try next_copy((try page.structured()).object.getPtr("next").?, &next_buffer);
    }
    try std.testing.expectEqual(card_count, seen);
    try std.testing.expectEqual(3, page_count);

    var bad = try board_test.call("list_column", "{\"column\":\"backlog\",\"after\":\"x\"}");
    defer bad.deinit();
    try std.testing.expect(try bad.is_bad_arguments());
    try std.testing.expectEqualStrings(bad_cursor_after.bad_arguments, try bad.first_text());
}

/// `next` copied out of an answer that is about to be freed, or null.
fn next_copy(next: *const std.json.Value, buffer: []u8) !?[]const u8 {
    const text = switch (next.*) {
        .null => return null,
        .string => |string| string,
        else => return error.TestUnexpectedResult,
    };
    try std.testing.expect(text.len <= buffer.len);
    @memcpy(buffer[0..text.len], text);
    return buffer[0..text.len];
}

test "get_ticket reads a ticket with its trail" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");

    var form = try board_test.call("get_ticket", "{\"id\":\"TL-2\"}");
    defer form.deinit();
    const ticket = (try form.structured()).object;
    try std.testing.expectEqualStrings("Form", ticket.get("name").?.string);
    const trail = ticket.get("trail").?.array.items;
    try std.testing.expectEqualStrings("TL-1", trail[0].object.get("id").?.string);

    var missing = try board_test.call("get_ticket", "{\"id\":\"TL-3\"}");
    defer missing.deinit();
    try std.testing.expectEqualStrings("not_found", try missing.refusal_code());
}

// 120 comments on a ticket, paged newest first to their end: every comment
// once. A `before` that is not a comment's ID is a bad argument, as it is
// malformed for the route.
test "list_comments pages a ticket's comments to their end" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const comment_count = 120;
    for (0..comment_count) |_| try board_test.add_comment(1, "Note");

    var seen: u32 = 0;
    var before_buffer: [board.comment_id.id_bytes_max]u8 = undefined;
    var before: ?[]const u8 = null;
    const before_format = "{{\"ticket_id\":\"TL-1\",\"before\":\"{s}\"}}";
    var page_count: u32 = 0;
    for (0..comment_count) |_| {
        var arguments_buffer: [128]u8 = undefined;
        const call_arguments = if (before) |cursor|
            try std.fmt.bufPrint(&arguments_buffer, before_format, .{cursor})
        else
            "{\"ticket_id\":\"TL-1\"}";
        var page = try board_test.call("list_comments", call_arguments);
        defer page.deinit();
        const structured = (try page.structured()).object;
        const comments = structured.get("comments").?.array.items;
        for (comments, 0..) |comment, index| {
            var id_buffer: [16]u8 = undefined;
            const id = try std.fmt.bufPrint(&id_buffer, "C-{d}", .{comment_count - seen - index});
            try std.testing.expectEqualStrings(id, comment.object.get("id").?.string);
        }
        seen += @intCast(comments.len);
        page_count += 1;
        before = try next_copy(structured.getPtr("next").?, &before_buffer);
        if (before == null) break;
    }
    try std.testing.expectEqual(comment_count, seen);
    try std.testing.expectEqual(3, page_count);

    var bad = try board_test.call("list_comments", "{\"ticket_id\":\"TL-1\",\"before\":\"C-0\"}");
    defer bad.deinit();
    try std.testing.expect(try bad.is_bad_arguments());
    try std.testing.expectEqualStrings(bad_cursor_before.bad_arguments, try bad.first_text());
    var missing = try board_test.call("list_comments", "{\"ticket_id\":\"TL-2\"}");
    defer missing.deinit();
    try std.testing.expectEqualStrings("not_found", try missing.refusal_code());
}

// The route's error order: a malformed argument (a bad cursor or `before`)
// before an ID that is not one, and that before the board's refusals. An ID
// of the wrong kind is not one.
test "the read tools refuse in the route's error order" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const todo = "\"column\":\"todo\",\"after\":\"1.0.a\"";
    const cases = [_]RefusalCase{
        .{
            .tool = "list_column",
            .arguments = "{\"parent\":\"tl-1\",\"column\":\"todo\",\"after\":\"x\"}",
            .code = null,
        },
        .{
            .tool = "list_column",
            .arguments = "{\"parent\":\"tl-1\"," ++ todo ++ "}",
            .code = "invalid_id",
        },
        .{
            .tool = "list_column",
            .arguments = "{\"parent\":\"TL-9\"," ++ todo ++ "}",
            .code = "not_found",
        },
        .{
            .tool = "list_comments",
            .arguments = "{\"ticket_id\":\"tl-1\",\"before\":\"C-0\"}",
            .code = null,
        },
        .{
            .tool = "list_comments",
            .arguments = "{\"ticket_id\":\"tl-1\"}",
            .code = "invalid_id",
        },
        .{
            .tool = "get_ticket",
            .arguments = "{\"id\":\"C-1\"}",
            .code = "invalid_id",
        },
        .{
            .tool = "get_level",
            .arguments = "{\"parent\":\"C-1\"}",
            .code = "invalid_id",
        },
    };
    try expect_refusal_cases(board_test, &cases);
}

/// Calls `tool` with `tool_arguments` and checks its ticket's `field` is
/// `expected`.
fn expect_ticket_field(
    board_test: *test_mcp.Board,
    tool: []const u8,
    tool_arguments: []const u8,
    field: []const u8,
    expected: []const u8,
) !void {
    var answer = try board_test.call(tool, tool_arguments);
    defer answer.deinit();
    const ticket = (try answer.structured()).object;
    try std.testing.expectEqualStrings(expected, ticket.get(field).?.string);
}

// Each change, as its route makes it, and what it gives: the ticket after the
// change, or a sentence for a removal.
test "the ticket change tools make each change" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try expect_ticket_field(board_test, "create_ticket", "{\"name\":\"Login\"}", "id", "TL-1");
    var sub = try board_test.call("create_ticket", "{\"name\":\"Form\",\"parent\":\"TL-1\"," ++
        "\"start\":\"2026-11-24\",\"due\":\"2026-11-30\"}");
    defer sub.deinit();
    const form = (try sub.structured()).object;
    try std.testing.expectEqualStrings("TL-1", form.get("parent").?.string);
    const schedule = form.get("schedule").?.object;
    try std.testing.expectEqualStrings("2026-11-30", schedule.get("due").?.string);

    const renamed = "{\"id\":\"TL-2\",\"name\":\"Sign-in\"}";
    try expect_ticket_field(board_test, "rename_ticket", renamed, "name", "Sign-in");
    const no_dates = "{\"id\":\"TL-2\",\"start\":null,\"due\":null}";
    var cleared = try board_test.call("set_schedule", no_dates);
    defer cleared.deinit();
    const cleared_schedule = (try cleared.structured()).object.get("schedule").?;
    try std.testing.expectEqual(.null, std.meta.activeTag(cleared_schedule));
    const described = "{\"id\":\"TL-2\",\"description\":\"Two fields\"}";
    try expect_ticket_field(board_test, "set_description", described, "description", "Two fields");
    // With no index, the ticket goes below the one already there.
    try expect_ticket_field(board_test, "create_ticket", "{\"name\":\"Search\"}", "id", "TL-3");
    const first = "{\"id\":\"TL-3\",\"column\":\"in_progress\"}";
    try expect_ticket_field(board_test, "move_ticket", first, "column", "in_progress");
    const to_bottom = "{\"id\":\"TL-1\",\"column\":\"in_progress\"}";
    try expect_ticket_field(board_test, "move_ticket", to_bottom, "column", "in_progress");
    var level = try board_test.call("get_level", "{}");
    defer level.deinit();
    const columns = (try level.structured()).object.get("columns").?.object;
    const in_progress = columns.get("in_progress").?.object.get("cards").?.array.items;
    try std.testing.expectEqual(2, in_progress.len);
    try std.testing.expectEqualStrings("TL-1", in_progress[1].object.get("id").?.string);
    const to_top = "{\"id\":\"TL-1\",\"column\":\"done\",\"index\":0}";
    try expect_ticket_field(board_test, "move_ticket", to_top, "column", "done");

    var removed = try board_test.call("remove_ticket", "{\"id\":\"TL-2\"}");
    defer removed.deinit();
    try std.testing.expectEqualStrings("Removed TL-2.", try removed.first_text());
    var gone = try board_test.call("get_ticket", "{\"id\":\"TL-2\"}");
    defer gone.deinit();
    try std.testing.expectEqualStrings("not_found", try gone.refusal_code());
}

/// A call and what it should give: a refusal's code, or null for bad
/// arguments.
const RefusalCase = struct { tool: []const u8, arguments: []const u8, code: ?[]const u8 };

fn expect_refusal_cases(board_test: *test_mcp.Board, cases: []const RefusalCase) !void {
    for (cases) |case| {
        var answer = try board_test.call(case.tool, case.arguments);
        defer answer.deinit();
        errdefer std.debug.print("case: {s} {s}\n", .{ case.tool, case.arguments });
        if (case.code) |code| {
            try std.testing.expectEqualStrings(code, try answer.refusal_code());
        } else {
            try std.testing.expect(try answer.is_bad_arguments());
        }
    }
}

/// The ticket changes' refusals and the route's error order, as the next
/// test calls them.
const change_name_long = "{\"id\":\"TL-1\",\"name\":\"" ++
    store.testing.repeated("n", 33).* ++ "\"}";
const change_description_long = "{\"id\":\"TL-1\",\"description\":\"" ++
    store.testing.repeated("d", 4001).* ++ "\"}";
const change_dates_reversed = "\"start\":\"2026-12-01\",\"due\":\"2026-11-01\"";
const change_dates_unreal = "\"start\":\"2026-02-30\",\"due\":\"2026-03-01\"";
const change_refusal_cases = [_]RefusalCase{
    .{
        .tool = "create_ticket",
        .arguments = "{\"name\":\"A\",\"parent\":\"TL-9\"}",
        .code = "not_found",
    },
    .{
        .tool = "create_ticket",
        .arguments = "{\"name\":\"A\",\"parent\":\"x\"}",
        .code = "invalid_id",
    },
    .{
        .tool = "create_ticket",
        .arguments = "{\"name\":\"  \"}",
        .code = "blank",
    },
    .{
        .tool = "create_ticket",
        .arguments = "{\"name\":\"A\"," ++ change_dates_reversed ++ "}",
        .code = "bad_schedule",
    },
    .{
        .tool = "create_ticket",
        .arguments = "{\"name\":\"A\",\"due\":\"2026-12-01\"}",
        .code = null,
    },
    .{
        .tool = "create_ticket",
        .arguments = "{\"name\":\"A\",\"start\":\"2026-12-01\"}",
        .code = null,
    },
    .{
        .tool = "set_schedule",
        .arguments = "{\"id\":\"TL-1\",\"start\":\"2026-12-01\",\"due\":null}",
        .code = null,
    },
    .{
        .tool = "move_ticket",
        .arguments = "{\"id\":\"TL-1\",\"column\":\"todo\",\"index\":9007199254740991}",
        .code = "bad_position",
    },
    .{
        .tool = "rename_ticket",
        .arguments = change_name_long,
        .code = "too_long",
    },
    .{
        .tool = "rename_ticket",
        .arguments = "{\"id\":\"tl-1\"}",
        .code = null,
    },
    // `std.json` alone would read `[65]` as the text "A" and `[50]` as "2".
    .{
        .tool = "rename_ticket",
        .arguments = "{\"id\":\"TL-1\",\"name\":[65]}",
        .code = null,
    },
    .{
        .tool = "set_schedule",
        .arguments = "{\"id\":\"TL-1\",\"start\":[50],\"due\":\"2026-12-01\"}",
        .code = null,
    },
    .{
        .tool = "rename_ticket",
        .arguments = "{\"id\":\"tl-1\",\"name\":\"\"}",
        .code = "invalid_id",
    },
    .{
        .tool = "rename_ticket",
        .arguments = "{\"id\":\"TL-9\",\"name\":\"\"}",
        .code = "not_found",
    },
    .{
        .tool = "rename_ticket",
        .arguments = "{\"id\":\"TL-1\",\"name\":\"\"}",
        .code = "blank",
    },
    .{
        .tool = "set_schedule",
        .arguments = "{\"id\":\"TL-1\"," ++ change_dates_unreal ++ "}",
        .code = "bad_schedule",
    },
    .{
        .tool = "set_schedule",
        .arguments = "{\"id\":\"TL-9\"," ++ change_dates_unreal ++ "}",
        .code = "not_found",
    },
    .{
        .tool = "set_description",
        .arguments = change_description_long,
        .code = "too_long",
    },
    .{
        .tool = "move_ticket",
        .arguments = "{\"id\":\"TL-1\",\"column\":\"todo\",\"index\":1}",
        .code = "bad_position",
    },
    .{
        .tool = "move_ticket",
        .arguments = "{\"id\":\"TL-1\",\"column\":\"todo\",\"index\":-1}",
        .code = "bad_position",
    },
    .{
        .tool = "move_ticket",
        .arguments = "{\"id\":\"TL-9\",\"column\":\"todo\",\"index\":-1}",
        .code = "not_found",
    },
    .{
        .tool = "remove_ticket",
        .arguments = "{\"id\":\"TL-1\"}",
        .code = "has_sub_tickets",
    },
    .{
        .tool = "remove_ticket",
        .arguments = "{\"id\":\"TL-9\"}",
        .code = "not_found",
    },
    .{
        .tool = "remove_ticket",
        .arguments = "{\"id\":\"C-1\"}",
        .code = "invalid_id",
    },
};

// Each refusal the ticket changes can meet, with its code, as the route
// refuses it; and the route's error order: a malformed argument, then an ID
// that is not one, then a ticket not on the board, then the text's rules.
test "the ticket change tools refuse as their routes do" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");
    try expect_refusal_cases(board_test, &change_refusal_cases);
}

// A ticket at the deepest level takes no sub-ticket.
test "create_ticket refuses a sub-ticket below the deepest level" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Level 1");
    for (1..board.limits.depth_max) |number| try board_test.add_ticket(@intCast(number), "Deeper");
    var arguments_buffer: [64]u8 = undefined;
    const format = "{{\"name\":\"A\",\"parent\":\"TL-{d}\"}}";
    const deepest = try std.fmt.bufPrint(&arguments_buffer, format, .{board.limits.depth_max});
    const cases = [_]RefusalCase{.{
        .tool = "create_ticket",
        .arguments = deepest,
        .code = "depth_limit",
    }};
    try expect_refusal_cases(board_test, &cases);
}

// A comment added and removed, as their routes do it.
test "the comment tools add and remove a comment" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const looks_good = "{\"ticket_id\":\"TL-1\",\"text\":\"Looks good\"}";
    var added = try board_test.call("add_comment", looks_good);
    defer added.deinit();
    const comment = (try added.structured()).object;
    try std.testing.expectEqualStrings("C-1", comment.get("id").?.string);
    try std.testing.expectEqualStrings("TL-1", comment.get("ticketId").?.string);
    try std.testing.expectEqualStrings("Looks good", comment.get("text").?.string);

    var removed = try board_test.call("remove_comment", "{\"id\":\"C-1\"}");
    defer removed.deinit();
    try std.testing.expectEqualStrings("Removed C-1.", try removed.first_text());
    // A comment of the longest text is taken.
    const text_longest = "{\"ticket_id\":\"TL-1\",\"text\":\"" ++
        store.testing.repeated("t", board.limits.comment_chars_max).* ++ "\"}";
    var longest = try board_test.call("add_comment", text_longest);
    defer longest.deinit();
    try std.testing.expectEqualStrings("C-2", (try longest.structured()).object.get("id").?.string);
    var removed_longest = try board_test.call("remove_comment", "{\"id\":\"C-2\"}");
    defer removed_longest.deinit();

    // A refusal names the comment.
    var missing = try board_test.call("remove_comment", "{\"id\":\"C-9\"}");
    defer missing.deinit();
    try std.testing.expectEqualStrings("C-9 is not on the board.", try missing.first_text());

    var listed = try board_test.call("list_comments", "{\"ticket_id\":\"TL-1\"}");
    defer listed.deinit();
    const comments = (try listed.structured()).object.get("comments").?.array.items;
    try std.testing.expectEqual(0, comments.len);
}

// Each refusal the comment tools can meet, in the routes' error order: a
// malformed argument, then an ID that is not one, then one not on the
// board, then the text's rules.
test "the comment tools refuse as their routes do" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const text_long = "{\"ticket_id\":\"TL-1\",\"text\":\"" ++
        store.testing.repeated("t", board.limits.comment_chars_max + 1).* ++ "\"}";
    const cases = [_]RefusalCase{
        .{
            .tool = "add_comment",
            .arguments = "{\"ticket_id\":\"x\"}",
            .code = null,
        },
        .{
            .tool = "add_comment",
            .arguments = "{\"ticket_id\":\"x\",\"text\":\" \"}",
            .code = "invalid_id",
        },
        .{
            .tool = "add_comment",
            .arguments = "{\"ticket_id\":\"TL-9\",\"text\":\" \"}",
            .code = "not_found",
        },
        .{
            .tool = "add_comment",
            .arguments = "{\"ticket_id\":\"TL-1\",\"text\":\" \"}",
            .code = "blank",
        },
        .{
            .tool = "add_comment",
            .arguments = text_long,
            .code = "too_long",
        },
        .{
            .tool = "remove_comment",
            .arguments = "{\"id\":1}",
            .code = null,
        },
        .{
            .tool = "remove_comment",
            .arguments = "{\"id\":\"TL-1\"}",
            .code = "invalid_id",
        },
        .{
            .tool = "remove_comment",
            .arguments = "{\"id\":\"C-9\"}",
            .code = "not_found",
        },
    };
    try expect_refusal_cases(board_test, &cases);
}

// The decision change tools refuse as their routes do, and a few arguments
// only a tool takes are bad arguments: more options than a body may send,
// and an answer with both kinds.
test "the decision change tools refuse as their routes do" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const two = "[{\"label\":\"A\",\"cost\":\"C\",\"recommended\":true}," ++
        "{\"label\":\"B\",\"cost\":\"C\",\"recommended\":false}]";
    const too_many = comptime many: {
        var json: []const u8 = "[";
        for (0..api.body.Options.count_max + 1) |index| {
            if (index >= 1) json = json ++ ",";
            json = json ++ "{\"label\":\"A\",\"cost\":\"C\",\"recommended\":true}";
        }
        break :many json ++ "]";
    };
    const cases = [_]RefusalCase{
        .{
            .tool = "ask_decision",
            .arguments = "{\"ticket_id\":\"x\",\"question\":\" \",\"options\":" ++ two ++
                ",\"asked_by\":\"a\"}",
            .code = "invalid_id",
        },
        .{
            .tool = "ask_decision",
            .arguments = "{\"ticket_id\":\"TL-9\",\"question\":\" \",\"options\":" ++ two ++
                ",\"asked_by\":\"a\"}",
            .code = "not_found",
        },
        .{
            .tool = "ask_decision",
            .arguments = "{\"ticket_id\":\"TL-1\",\"question\":\" \",\"options\":" ++ two ++
                ",\"asked_by\":\"a\"}",
            .code = "blank",
        },
        .{
            .tool = "ask_decision",
            .arguments = "{\"ticket_id\":\"TL-1\",\"question\":\"Q\",\"options\":" ++
                too_many ++ ",\"asked_by\":\"a\"}",
            .code = null,
        },
        .{
            .tool = "record_decision",
            .arguments = "{\"ticket_id\":\"TL-1\",\"question\":\"Q\",\"options\":" ++ two ++
                ",\"agent\":\"a\",\"answer\":{\"option\":2}}",
            .code = "bad_answer",
        },
        .{
            .tool = "record_decision",
            .arguments = "{\"ticket_id\":\"TL-1\",\"question\":\"Q\",\"options\":" ++ two ++
                ",\"agent\":\"a\",\"answer\":{\"option\":0,\"other\":\"x\"}}",
            .code = null,
        },
    };
    try expect_refusal_cases(board_test, &cases);
}

// The decision read tools refuse as their routes do: a cursor that is not a
// decision's ID is bad arguments, an ID that is not one is `invalid_id`, and
// one not on the board is `not_found`.
test "the decision read tools refuse as their routes do" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const cases = [_]RefusalCase{
        .{
            .tool = "list_decisions",
            .arguments = "{\"parent\":\"x\",\"state\":\"open\",\"after\":\"D-0\"}",
            .code = null,
        },
        .{
            .tool = "list_decisions",
            .arguments = "{\"parent\":\"x\",\"state\":\"open\"}",
            .code = "invalid_id",
        },
        .{
            .tool = "list_decisions",
            .arguments = "{\"parent\":\"TL-9\",\"state\":\"open\"}",
            .code = "not_found",
        },
        .{
            .tool = "get_decision",
            .arguments = "{\"id\":\"TL-1\"}",
            .code = "invalid_id",
        },
        .{
            .tool = "get_decision",
            .arguments = "{\"id\":\"D-1\"}",
            .code = "not_found",
        },
    };
    try expect_refusal_cases(board_test, &cases);
}

// A colour set, then cleared with null, as the route does; the ticket after
// the change gives it.
test "set_ticket_colour sets and clears a ticket's colour" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const red = "{\"id\":\"TL-1\",\"colour\":\"red\"}";
    try expect_ticket_field(board_test, "set_ticket_colour", red, "colour", "red");
    var cleared = try board_test.call("set_ticket_colour", "{\"id\":\"TL-1\",\"colour\":null}");
    defer cleared.deinit();
    const colour = (try cleared.structured()).object.get("colour").?;
    try std.testing.expectEqual(.null, std.meta.activeTag(colour));
}

// A decision asked with no `ticket_id` is on the board: `get_decision` reads
// it back with a null ticket and ticket name, and `list_decisions` lists it
// at the top level only. A record with no `ticket_id` is on the board too.
test "ask_decision and record_decision with no ticket_id are on the board" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const options = "[{\"label\":\"A\",\"cost\":\"C\",\"recommended\":true}," ++
        "{\"label\":\"B\",\"cost\":\"C\",\"recommended\":false}]";
    var asked = try board_test.call("ask_decision", "{\"question\":\"Q\",\"options\":" ++
        options ++ ",\"asked_by\":\"a\"}");
    defer asked.deinit();
    try std.testing.expectEqualStrings("D-1", (try asked.structured()).object.get("id").?.string);

    var read = try board_test.call("get_decision", "{\"id\":\"D-1\"}");
    defer read.deinit();
    const decision = (try read.structured()).object;
    try std.testing.expectEqual(.null, std.meta.activeTag(decision.get("ticketId").?));
    try std.testing.expectEqual(.null, std.meta.activeTag(decision.get("ticketName").?));

    var top = try board_test.call("list_decisions", "{\"state\":\"open\"}");
    defer top.deinit();
    const top_decisions = (try top.structured()).object.get("decisions").?.array.items;
    try std.testing.expectEqual(1, top_decisions.len);
    var under = try board_test.call("list_decisions", "{\"parent\":\"TL-1\",\"state\":\"open\"}");
    defer under.deinit();
    const under_decisions = (try under.structured()).object.get("decisions").?.array.items;
    try std.testing.expectEqual(0, under_decisions.len);

    var recorded = try board_test.call("record_decision", "{\"question\":\"Q\",\"options\":" ++
        options ++ ",\"agent\":\"a\",\"answer\":{\"option\":0}}");
    defer recorded.deinit();
    const record = (try recorded.structured()).object;
    try std.testing.expectEqual(.null, std.meta.activeTag(record.get("ticketId").?));
}

// A colour in the route's error order: a malformed argument (a number, or no
// colour at all), then an ID that is not one, then a ticket not on the
// board, then a name that is no colour.
test "set_ticket_colour refuses as its route does" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const cases = [_]RefusalCase{
        .{
            .tool = "set_ticket_colour",
            .arguments = "{\"id\":\"tl-1\",\"colour\":3}",
            .code = null,
        },
        .{
            .tool = "set_ticket_colour",
            .arguments = "{\"id\":\"tl-1\"}",
            .code = null,
        },
        .{
            .tool = "set_ticket_colour",
            .arguments = "{\"id\":\"tl-1\",\"colour\":\"grey\"}",
            .code = "invalid_id",
        },
        .{
            .tool = "set_ticket_colour",
            .arguments = "{\"id\":\"TL-9\",\"colour\":\"grey\"}",
            .code = "not_found",
        },
        .{
            .tool = "set_ticket_colour",
            .arguments = "{\"id\":\"TL-1\",\"colour\":\"grey\"}",
            .code = "bad_colour",
        },
        .{
            .tool = "set_ticket_colour",
            .arguments = "{\"id\":\"TL-1\",\"colour\":\"Red\"}",
            .code = "bad_colour",
        },
    };
    try expect_refusal_cases(board_test, &cases);
}

// Rule 9: the search reads the one matching name in each pass, 2 rows, so a
// cap of 1 stops it after its one result and says so.
test "search_tickets says when it stopped at its cap" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    board_test.search_limits.row_count_max = 1;
    var capped = try board_test.call("search_tickets", "{\"query\":\"login\"}");
    defer capped.deinit();
    const page = (try capped.structured()).object;
    try std.testing.expectEqual(1, page.get("results").?.array.items.len);
    try std.testing.expect(page.get("capped").?.bool);
}

// Rule 10: with a time limit of 0 ms the search stops at its progress
// handler's first look, which the 1,000 comment rows "comment q" reads make
// sure of; the answer says it stopped.
test "search_tickets says when it stopped at its time limit" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Report");
    for (0..1000) |_| try board_test.add_comment(1, "A comment");
    board_test.search_limits.ms_max = 0;
    var stopped = try board_test.call("search_tickets", "{\"query\":\"comment q\"}");
    defer stopped.deinit();
    const page = (try stopped.structured()).object;
    try std.testing.expectEqual(0, page.get("results").?.array.items.len);
    try std.testing.expect(page.get("capped").?.bool);
}

// A search gives its results, best first, as the route does; under 3
// characters it gives none; a query that is not a string is bad arguments,
// and one over 100 characters is too long, with a sentence that names the
// search's limit.
test "search_tickets finds tickets and refuses as its route does" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(null, "Form");
    try board_test.add_comment(2, "The login fails.");
    var found = try board_test.call("search_tickets", "{\"query\":\"login\"}");
    defer found.deinit();
    const results = (try found.structured()).object.get("results").?.array.items;
    try std.testing.expectEqual(2, results.len);
    try std.testing.expectEqualStrings("TL-1", results[0].object.get("ticketId").?.string);
    const comment_match = results[1].object.get("match").?.object;
    try std.testing.expectEqualStrings("comment", comment_match.get("in").?.string);
    try std.testing.expectEqualStrings("C-1", comment_match.get("commentId").?.string);
    try std.testing.expect(!(try found.structured()).object.get("capped").?.bool);
    var short = try board_test.call("search_tickets", "{\"query\":\"lo\"}");
    defer short.deinit();
    const none = (try short.structured()).object.get("results").?.array.items;
    try std.testing.expectEqual(0, none.len);

    const query_long = "{\"query\":\"" ++
        store.testing.repeated("q", board.limits.search_query_chars_max + 1).* ++ "\"}";
    const cases = [_]RefusalCase{
        .{ .tool = "search_tickets", .arguments = "{}", .code = null },
        .{ .tool = "search_tickets", .arguments = "{\"query\":5}", .code = null },
        .{ .tool = "search_tickets", .arguments = query_long, .code = "too_long" },
    };
    try expect_refusal_cases(board_test, &cases);
    var long = try board_test.call("search_tickets", query_long);
    defer long.deinit();
    const sentence = try long.first_text();
    const search_limit = std.fmt.comptimePrint("a search {d}", .{
        board.limits.search_query_chars_max,
    });
    try std.testing.expect(std.mem.indexOf(u8, sentence, search_limit) != null);
}
