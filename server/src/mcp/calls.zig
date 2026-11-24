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
    const after = api.column_cursor.parse(given.after.value) catch
        return bad_arguments(Arguments, "list_column");
    const parent = ticket_number(given.parent) catch return invalid_id;
    const column: store.levels.Column = .{ .parent = parent, .stage = given.column.stage };
    const page = api.operations.list_column(
        call.reader,
        &call.worker.result,
        column,
        &after,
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
    const number = ticket_number(given.id) catch return invalid_id;
    const trail = api.operations.get_ticket(
        call.reader,
        &call.worker.result,
        number.?,
    ) catch |cause| return refused_or_fault(cause, ticket_of(number));
    return .{ .value = .{ .ticket_trail = trail } };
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
        board.comment_id.parse(text.value) catch return bad_arguments(Arguments, "list_comments")
    else
        null;
    const number = ticket_number(given.ticket_id) catch return invalid_id;
    const cursor: store.levels.CommentCursor = .{ .ticket = number.?, .before = before };
    const page = api.operations.list_comments(
        call.reader,
        &call.worker.result,
        &cursor,
    ) catch |cause| return refused_or_fault(cause, ticket_of(number));
    return .{ .value = .{ .comment_page = page } };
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

/// The outcome of an ID that is not one: it is not given back.
const invalid_id: Outcome = .{ .refused = .{ .refusal = error.InvalidId, .id = null } };

/// The ticket `id` names, or null for none (the top level).
fn ticket_number(id: ?arguments.Text) error{InvalidId}!?u32 {
    const text = id orelse return null;
    const number = try board.ticket_id.parse(text.value);
    std.debug.assert(number >= 1);
    std.debug.assert(number <= board.limits.generated_number_max);
    return number;
}

/// Whether the error set `Set` has the error `name`.
fn in_set(comptime Set: type, comptime name: []const u8) bool {
    for (@typeInfo(Set).error_set.error_names.?) |set_name| {
        if (std.mem.eql(u8, set_name, name)) return true;
    }
    return false;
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
            if (!in_set(board.refusal.Refusal, name)) std.debug.assert(in_set(Fault, name));
        }
    }
    inline for (names) |name| {
        if (cause == @field(anyerror, name)) {
            if (comptime in_set(board.refusal.Refusal, name)) {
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
    const cursor = "1.0.a";
    const Case = struct { tool: []const u8, arguments: []const u8, code: ?[]const u8 };
    const cases = [_]Case{
        .{
            .tool = "list_column",
            .arguments = "{\"parent\":\"tl-1\",\"column\":\"todo\",\"after\":\"x\"}",
            .code = null,
        },
        .{
            .tool = "list_column",
            .arguments = "{\"parent\":\"tl-1\",\"column\":\"todo\",\"after\":\"" ++ cursor ++ "\"}",
            .code = "invalid_id",
        },
        .{
            .tool = "list_column",
            .arguments = "{\"parent\":\"TL-9\",\"column\":\"todo\",\"after\":\"" ++ cursor ++ "\"}",
            .code = "not_found",
        },
        .{
            .tool = "list_comments",
            .arguments = "{\"ticket_id\":\"tl-1\",\"before\":\"C-0\"}",
            .code = null,
        },
        .{ .tool = "list_comments", .arguments = "{\"ticket_id\":\"tl-1\"}", .code = "invalid_id" },
        .{ .tool = "get_ticket", .arguments = "{\"id\":\"C-1\"}", .code = "invalid_id" },
        .{ .tool = "get_level", .arguments = "{\"parent\":\"C-1\"}", .code = "invalid_id" },
    };
    for (cases) |case| {
        var answer = try board_test.call(case.tool, case.arguments);
        defer answer.deinit();
        if (case.code) |code| {
            try std.testing.expectEqualStrings(code, try answer.refusal_code());
        } else {
            try std.testing.expect(try answer.is_bad_arguments());
        }
    }
}
