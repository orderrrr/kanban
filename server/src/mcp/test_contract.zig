//! The contract between each tool and its HTTP route: on two boards made the
//! same way, the route's JSON answer and the tool's `structuredContent` are
//! the same JSON, and a refusal has the same code. This catches a tool that
//! drifts from its route; what both share wrong is for the route tests.

const std = @import("std");
const api = @import("api");
const board = @import("board");
const tools = @import("tools.zig");
const test_mcp = @import("test_mcp.zig");

/// Makes a board as both of a `Pair` are made: TL-1 at the top, TL-2 under
/// it, 60 more cards at the top (so the top's Backlog has a second page), a
/// comment on TL-1, and one on TL-2 (so a page on TL-1 names two tickets),
/// and an open decision, D-1, on TL-2.
fn fill(board_test: *test_mcp.Board) !void {
    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");
    for (0..60) |_| try board_test.add_ticket(null, "Card");
    try board_test.add_comment(1, "First");
    try board_test.add_comment(2, "Second");
    try board_test.add_decision(2);
}

/// Two boards made the same way: one the route changes or reads, the other
/// the tool.
const Pair = struct {
    route: *test_mcp.Board,
    tool: *test_mcp.Board,

    fn create() !Pair {
        const route_board = try test_mcp.Board.create();
        errdefer route_board.destroy();
        const tool_board = try test_mcp.Board.create();
        errdefer tool_board.destroy();

        try fill(route_board);
        try fill(tool_board);
        return .{ .route = route_board, .tool = tool_board };
    }

    fn destroy(pair: *Pair) void {
        pair.route.destroy();
        pair.tool.destroy();
    }
};

/// One case: a route request, and the tool call that does the same.
const Case = struct {
    method: std.http.Method,
    target: []const u8,
    body: ?[]const u8,
    tool: []const u8,
    arguments: []const u8,
};

/// What both sides of a case must give: a success (a value, or a removal),
/// or a refusal.
const Expected = enum { success, refusal };

/// Runs `case` on a new pair of boards and checks the route's answer and the
/// tool's agree as `expected`: the same JSON text for a value (the API's own
/// writers make it, so it is stricter than equal JSON: the same members in
/// the same order), a removal for `204`, the same code for a refusal. Both
/// also count the same for the event streams: one for a change that
/// commits, none for a read or a refusal.
fn expect_contract(case: *const Case, expected: Expected) !void {
    std.debug.assert(case.tool.len >= 1);
    std.debug.assert(std.mem.startsWith(u8, case.target, "/api/"));
    var pair = try Pair.create();
    defer pair.destroy();
    std.debug.assert(pair.route.streams.change_id == 0);
    std.debug.assert(pair.tool.streams.change_id == 0);

    var route = try pair.route.route(case.method, case.target, case.body);
    defer route.deinit();
    var tool = try pair.tool.call(case.tool, case.arguments);
    defer tool.deinit();
    errdefer std.debug.print("case: {t} {s} / {s} {s}\n", .{
        case.method, case.target, case.tool, case.arguments,
    });

    // `fill` writes through the store itself, which counts nothing, so each
    // board's count is the case's own. Every read in the API is a `GET`, and
    // every other method makes one change, so the method gives the count.
    // `change_id` counts changes from 0: after the case, it is the count.
    const change_count: u64 = switch (expected) {
        .refusal => 0,
        .success => switch (case.method) {
            .GET => 0,
            .POST, .PUT, .DELETE => 1,
            // The cases use these four methods only.
            else => unreachable,
        },
    };
    // The contract first: the route and the tool count the same.
    try std.testing.expectEqual(pair.route.streams.change_id, pair.tool.streams.change_id);
    try std.testing.expectEqual(change_count, pair.route.streams.change_id);
    try std.testing.expectEqual(change_count, pair.tool.streams.change_id);

    switch (expected) {
        .refusal => {
            try std.testing.expect(route.status >= 400);
            const json = route.json orelse return error.TestNoBody;
            const code = json.value.object.get("code") orelse return error.TestNoCode;
            try std.testing.expectEqualStrings(code.string, try tool.refusal_code());
        },
        .success => {
            try std.testing.expect(route.status < 300);
            if (route.status == 204) {
                try std.testing.expect(std.mem.startsWith(u8, try tool.first_text(), "Removed "));
                return;
            }
            const structured = try std.json.Stringify.valueAlloc(
                std.testing.allocator,
                try tool.structured(),
                api.answer.options,
            );
            defer std.testing.allocator.free(structured);

            try std.testing.expectEqualStrings(route.body, structured);
        },
    }
}

/// The top Backlog's `next` cursor on a board `fill` makes, in `buffer`.
fn top_next(buffer: *[api.column_cursor.text_bytes_max]u8) ![]const u8 {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();

    try fill(board_test);
    var level = try board_test.route(.GET, "/api/levels/top", null);
    defer level.deinit();

    const columns = level.json.?.value.object.get("columns").?.object;
    const next = columns.get("backlog").?.object.get("next").?.string;
    try std.testing.expect(next.len <= buffer.len);
    @memcpy(buffer[0..next.len], next);
    return buffer[0..next.len];
}

/// A `list_column` case after the top Backlog's first page, under `parent`
/// (`top` or a ticket's ID): the cursor is read from a board first.
fn column_case(
    comptime parent: []const u8,
    buffers: *ColumnBuffers,
) !Case {
    const next = try top_next(&buffers.next);
    const target_format = "/api/levels/" ++ parent ++ "/columns/backlog?after={s}";
    const top = comptime std.mem.eql(u8, parent, "top");
    const parent_member = if (top) "" else "\"parent\":\"" ++ parent ++ "\",";
    const arguments_format = "{{" ++ parent_member ++ "\"column\":\"backlog\",\"after\":\"{s}\"}}";
    return .{
        .method = .GET,
        .target = try std.fmt.bufPrint(&buffers.target, target_format, .{next}),
        .body = null,
        .tool = "list_column",
        .arguments = try std.fmt.bufPrint(&buffers.arguments, arguments_format, .{next}),
    };
}

/// Where a `list_column` case's texts are written.
const ColumnBuffers = struct {
    next: [api.column_cursor.text_bytes_max]u8,
    target: [256]u8,
    arguments: [256]u8,
};

const dates = "\"start\":\"2026-11-24\",\"due\":\"2026-11-30\"";

/// Two options, the first recommended, in a request or a call.
const decision_options = "[{\"label\":\"A\",\"cost\":\"C\",\"recommended\":true}," ++
    "{\"label\":\"B\",\"cost\":\"C\",\"recommended\":false}]";

/// One success per tool but `list_column`, whose cursor is read first.
const success_cases = [_]Case{
    .{
        .method = .GET,
        .target = "/api/levels/top/decisions/open",
        .body = null,
        .tool = "list_decisions",
        .arguments = "{\"state\":\"open\"}",
    },
    .{
        .method = .GET,
        .target = "/api/decisions/D-1",
        .body = null,
        .tool = "get_decision",
        .arguments = "{\"id\":\"D-1\"}",
    },
    .{
        .method = .POST,
        .target = "/api/tickets/TL-2/decisions/recorded",
        .body = "{\"question\":\"Q\",\"options\":" ++ decision_options ++
            ",\"agent\":\"a\",\"answer\":{\"option\":1}}",
        .tool = "record_decision",
        .arguments = "{\"ticket_id\":\"TL-2\",\"question\":\"Q\",\"options\":" ++
            decision_options ++ ",\"agent\":\"a\",\"answer\":{\"option\":1}}",
    },
    .{
        .method = .POST,
        .target = "/api/tickets/TL-2/decisions",
        .body = "{\"question\":\"Q\",\"options\":" ++ decision_options ++ ",\"askedBy\":\"a\"}",
        .tool = "ask_decision",
        .arguments = "{\"ticket_id\":\"TL-2\",\"question\":\"Q\",\"options\":" ++
            decision_options ++ ",\"asked_by\":\"a\"}",
    },
    .{
        .method = .POST,
        .target = "/api/tickets/TL-2/decisions/recorded",
        .body = "{\"question\":\"Q\",\"options\":" ++ decision_options ++
            ",\"agent\":\"a\",\"answer\":{\"other\":\"Wait\"},\"note\":\"Why\"}",
        .tool = "record_decision",
        .arguments = "{\"ticket_id\":\"TL-2\",\"question\":\"Q\",\"options\":" ++
            decision_options ++ ",\"agent\":\"a\",\"answer\":{\"other\":\"Wait\"}," ++
            "\"note\":\"Why\"}",
    },
    .{
        .method = .POST,
        .target = "/api/decisions",
        .body = "{\"question\":\"Q\",\"options\":" ++ decision_options ++ ",\"askedBy\":\"a\"}",
        .tool = "ask_decision",
        .arguments = "{\"question\":\"Q\",\"options\":" ++ decision_options ++
            ",\"asked_by\":\"a\"}",
    },
    .{
        .method = .POST,
        .target = "/api/decisions/recorded",
        .body = "{\"question\":\"Q\",\"options\":" ++ decision_options ++
            ",\"agent\":\"a\",\"answer\":{\"option\":0},\"note\":\"Why\"}",
        .tool = "record_decision",
        .arguments = "{\"question\":\"Q\",\"options\":" ++ decision_options ++
            ",\"agent\":\"a\",\"answer\":{\"option\":0},\"note\":\"Why\"}",
    },
    .{
        .method = .GET,
        .target = "/api/levels/top",
        .body = null,
        .tool = "get_level",
        .arguments = "{}",
    },
    .{
        .method = .GET,
        .target = "/api/levels/TL-1",
        .body = null,
        .tool = "get_level",
        .arguments = "{\"parent\":\"TL-1\"}",
    },
    .{
        .method = .GET,
        .target = "/api/tickets/TL-2",
        .body = null,
        .tool = "get_ticket",
        .arguments = "{\"id\":\"TL-2\"}",
    },
    .{
        .method = .POST,
        .target = "/api/tickets",
        .body = "{\"name\":\"Search\",\"schedule\":{" ++ dates ++ "},\"parent\":\"TL-1\"}",
        .tool = "create_ticket",
        .arguments = "{\"name\":\"Search\",\"parent\":\"TL-1\"," ++ dates ++ "}",
    },
    .{
        .method = .PUT,
        .target = "/api/tickets/TL-2/name",
        .body = "{\"name\":\"Sign-in\"}",
        .tool = "rename_ticket",
        .arguments = "{\"id\":\"TL-2\",\"name\":\"Sign-in\"}",
    },
    .{
        .method = .PUT,
        .target = "/api/tickets/TL-2/schedule",
        .body = "{\"schedule\":{" ++ dates ++ "}}",
        .tool = "set_schedule",
        .arguments = "{\"id\":\"TL-2\"," ++ dates ++ "}",
    },
    .{
        .method = .PUT,
        .target = "/api/tickets/TL-2/description",
        .body = "{\"description\":\"Two fields\"}",
        .tool = "set_description",
        .arguments = "{\"id\":\"TL-2\",\"description\":\"Two fields\"}",
    },
    .{
        .method = .PUT,
        .target = "/api/tickets/TL-1/place",
        .body = "{\"column\":\"done\",\"index\":0}",
        .tool = "move_ticket",
        .arguments = "{\"id\":\"TL-1\",\"column\":\"done\",\"index\":0}",
    },
    .{
        .method = .PUT,
        .target = "/api/tickets/TL-2/colour",
        .body = "{\"colour\":\"blue\"}",
        .tool = "set_ticket_colour",
        .arguments = "{\"id\":\"TL-2\",\"colour\":\"blue\"}",
    },
    .{
        .method = .GET,
        .target = "/api/search?q=login",
        .body = null,
        .tool = "search_tickets",
        .arguments = "{\"query\":\"login\"}",
    },
    // A comment match, with its text, comment ID and time.
    .{
        .method = .GET,
        .target = "/api/search?q=first",
        .body = null,
        .tool = "search_tickets",
        .arguments = "{\"query\":\"first\"}",
    },
    .{
        .method = .DELETE,
        .target = "/api/tickets/TL-2",
        .body = null,
        .tool = "remove_ticket",
        .arguments = "{\"id\":\"TL-2\"}",
    },
    .{
        .method = .GET,
        .target = "/api/tickets/TL-1/comments",
        .body = null,
        .tool = "list_comments",
        .arguments = "{\"ticket_id\":\"TL-1\"}",
    },
    .{
        .method = .POST,
        .target = "/api/tickets/TL-2/comments",
        .body = "{\"text\":\"Looks good\"}",
        .tool = "add_comment",
        .arguments = "{\"ticket_id\":\"TL-2\",\"text\":\"Looks good\"}",
    },
    .{
        .method = .DELETE,
        .target = "/api/comments/C-1",
        .body = null,
        .tool = "remove_comment",
        .arguments = "{\"id\":\"C-1\"}",
    },
};

/// A search one character too long, plain ASCII, so the route's target needs
/// no encoding.
const query_long = board.text.repeated("q", board.limits.search_query_chars_max + 1);

/// One refusal per tool but `list_column`.
const refusal_cases = [_]Case{
    .{
        .method = .GET,
        .target = "/api/levels/TL-99/decisions/decided",
        .body = null,
        .tool = "list_decisions",
        .arguments = "{\"parent\":\"TL-99\",\"state\":\"decided\"}",
    },
    .{
        .method = .GET,
        .target = "/api/decisions/D-9",
        .body = null,
        .tool = "get_decision",
        .arguments = "{\"id\":\"D-9\"}",
    },
    .{
        .method = .POST,
        .target = "/api/tickets/TL-99/decisions",
        .body = "{\"question\":\"Q\",\"options\":" ++ decision_options ++ ",\"askedBy\":\"a\"}",
        .tool = "ask_decision",
        .arguments = "{\"ticket_id\":\"TL-99\",\"question\":\"Q\",\"options\":" ++
            decision_options ++ ",\"asked_by\":\"a\"}",
    },
    .{
        .method = .POST,
        .target = "/api/tickets/TL-2/decisions/recorded",
        .body = "{\"question\":\"Q\",\"options\":" ++ decision_options ++
            ",\"agent\":\"a\",\"answer\":{\"option\":5},\"note\":\"\"}",
        .tool = "record_decision",
        .arguments = "{\"ticket_id\":\"TL-2\",\"question\":\"Q\",\"options\":" ++
            decision_options ++ ",\"agent\":\"a\",\"answer\":{\"option\":5}}",
    },
    .{
        .method = .GET,
        .target = "/api/levels/TL-99",
        .body = null,
        .tool = "get_level",
        .arguments = "{\"parent\":\"TL-99\"}",
    },
    .{
        .method = .GET,
        .target = "/api/tickets/tl-2",
        .body = null,
        .tool = "get_ticket",
        .arguments = "{\"id\":\"tl-2\"}",
    },
    .{
        .method = .POST,
        .target = "/api/tickets",
        .body = "{\"name\":\" \",\"schedule\":null,\"parent\":null}",
        .tool = "create_ticket",
        .arguments = "{\"name\":\" \"}",
    },
    .{
        .method = .PUT,
        .target = "/api/tickets/TL-99/name",
        .body = "{\"name\":\"B\"}",
        .tool = "rename_ticket",
        .arguments = "{\"id\":\"TL-99\",\"name\":\"B\"}",
    },
    .{
        .method = .PUT,
        .target = "/api/tickets/TL-2/schedule",
        .body = "{\"schedule\":{\"start\":\"2026-12-01\",\"due\":\"2026-11-01\"}}",
        .tool = "set_schedule",
        .arguments = "{\"id\":\"TL-2\",\"start\":\"2026-12-01\",\"due\":\"2026-11-01\"}",
    },
    .{
        .method = .PUT,
        .target = "/api/tickets/C-2/description",
        .body = "{\"description\":\"x\"}",
        .tool = "set_description",
        .arguments = "{\"id\":\"C-2\",\"description\":\"x\"}",
    },
    .{
        .method = .PUT,
        .target = "/api/tickets/TL-1/place",
        .body = "{\"column\":\"done\",\"index\":5}",
        .tool = "move_ticket",
        .arguments = "{\"id\":\"TL-1\",\"column\":\"done\",\"index\":5}",
    },
    .{
        .method = .PUT,
        .target = "/api/tickets/TL-2/colour",
        .body = "{\"colour\":\"grey\"}",
        .tool = "set_ticket_colour",
        .arguments = "{\"id\":\"TL-2\",\"colour\":\"grey\"}",
    },
    .{
        .method = .GET,
        .target = "/api/search?q=" ++ query_long,
        .body = null,
        .tool = "search_tickets",
        .arguments = "{\"query\":\"" ++ query_long ++ "\"}",
    },
    .{
        .method = .DELETE,
        .target = "/api/tickets/TL-1",
        .body = null,
        .tool = "remove_ticket",
        .arguments = "{\"id\":\"TL-1\"}",
    },
    .{
        .method = .GET,
        .target = "/api/tickets/TL-99/comments",
        .body = null,
        .tool = "list_comments",
        .arguments = "{\"ticket_id\":\"TL-99\"}",
    },
    .{
        .method = .POST,
        .target = "/api/tickets/TL-1/comments",
        .body = "{\"text\":\"\"}",
        .tool = "add_comment",
        .arguments = "{\"ticket_id\":\"TL-1\",\"text\":\"\"}",
    },
    .{
        .method = .DELETE,
        .target = "/api/comments/C-9",
        .body = null,
        .tool = "remove_comment",
        .arguments = "{\"id\":\"C-9\"}",
    },
};

// A comment page over a ticket names each comment's own ticket, newest first:
// the sub-ticket's comment on TL-2 (C-2) says "Form", then the ticket's own
// (C-1) says "Login". This guards the board `fill` makes: the `list_comments`
// contract case, which holds the route and the tool to the same text, only
// checks `ticketName` if its page names two tickets.
test "fill gives list_comments on TL-1 two ticket names" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();
    try fill(board_test);

    var page = try board_test.call("list_comments", "{\"ticket_id\":\"TL-1\"}");
    defer page.deinit();
    const structured = try page.structured();
    const comments = structured.object.get("comments") orelse return error.TestNoComments;
    const names = [_][]const u8{ "Form", "Login" };
    try std.testing.expectEqual(names.len, comments.array.items.len);
    for (comments.array.items, names) |given, name| {
        const ticket_name = given.object.get("ticketName") orelse return error.TestNoTicketName;
        try std.testing.expectEqualStrings(name, ticket_name.string);
    }
}

// get_level gives the parent's comment total, null at the top: TL-1 counts
// its own comment and the one on TL-2 below it, and TL-2 its own.
test "fill gives get_level the parent's comment count" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();
    try fill(board_test);

    const LevelCase = struct { arguments: []const u8, count: ?i64 };
    const cases = [_]LevelCase{
        .{ .arguments = "{}", .count = null },
        .{ .arguments = "{\"parent\":\"TL-1\"}", .count = 2 },
        .{ .arguments = "{\"parent\":\"TL-2\"}", .count = 1 },
    };
    for (cases) |case| {
        var level = try board_test.call("get_level", case.arguments);
        defer level.deinit();
        const structured = try level.structured();
        const given = structured.object.get("parentCommentCount") orelse {
            return error.TestNoParentCommentCount;
        };
        if (case.count) |count| {
            try std.testing.expect(given == .integer);
            try std.testing.expectEqual(count, given.integer);
        } else {
            try std.testing.expect(given == .null);
        }
    }
}

// A chain 3 deep, TL-3 moved to Done: get_level gives TL-1's progress over
// every ticket below it (TL-2 in Backlog, TL-3 in Done; null at the top), and
// TL-1's card at the top counts the same.
test "get_level gives the parent's progress and each card's over every ticket below" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();
    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");
    try board_test.add_ticket(2, "Field");
    var moved = try board_test.call(
        "move_ticket",
        "{\"id\":\"TL-3\",\"column\":\"done\",\"index\":0}",
    );
    defer moved.deinit();
    _ = try moved.structured();

    var top = try board_test.call("get_level", "{}");
    defer top.deinit();
    const top_level = try top.structured();
    try std.testing.expect(top_level.object.get("parentProgress").? == .null);
    const backlog = top_level.object.get("columns").?.object.get("backlog").?;
    const cards = backlog.object.get("cards").?.array.items;
    try std.testing.expectEqual(1, cards.len);
    const expected = "{\"backlog\":1,\"todo\":0,\"in_progress\":0,\"done\":1}";
    try expect_json(expected, cards[0].object.get("progress").?);

    var under = try board_test.call("get_level", "{\"parent\":\"TL-1\"}");
    defer under.deinit();
    const under_level = try under.structured();
    try expect_json(expected, under_level.object.get("parentProgress").?);
}

// A chain 3 deep with one comment on TL-3, and TL-4 beside TL-1 with none:
// get_level gives TL-1's card at the top and TL-2's card under TL-1 a comment
// count of 1, as each counts the comments on every ticket below it, and TL-4's
// card 0, so a card does not count the comments under the tickets beside it.
test "get_level gives each card's comment count over every ticket below" {
    const board_test = try test_mcp.Board.create();
    defer board_test.destroy();
    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");
    try board_test.add_ticket(2, "Field");
    try board_test.add_ticket(null, "Logout");
    try board_test.add_comment(3, "On the field");

    const CardCase = struct {
        arguments: []const u8,
        card_count: u32,
        index: u32,
        id: []const u8,
        comment_count: i64,
    };
    const cases = [_]CardCase{
        .{ .arguments = "{}", .card_count = 2, .index = 0, .id = "TL-1", .comment_count = 1 },
        .{ .arguments = "{}", .card_count = 2, .index = 1, .id = "TL-4", .comment_count = 0 },
        .{
            .arguments = "{\"parent\":\"TL-1\"}",
            .card_count = 1,
            .index = 0,
            .id = "TL-2",
            .comment_count = 1,
        },
    };
    for (cases) |case| {
        var level = try board_test.call("get_level", case.arguments);
        defer level.deinit();
        const structured = try level.structured();
        const backlog = structured.object.get("columns").?.object.get("backlog").?;
        const cards = backlog.object.get("cards").?.array.items;
        try std.testing.expectEqual(case.card_count, cards.len);
        const card = cards[case.index].object;
        try std.testing.expectEqualStrings(case.id, card.get("id").?.string);
        const count = card.get("commentCount").?;
        try std.testing.expect(count == .integer);
        try std.testing.expectEqual(case.comment_count, count.integer);
    }
}

/// Checks that `value` writes as the JSON text `expected`.
fn expect_json(expected: []const u8, value: std.json.Value) !void {
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try std.json.Stringify.value(value, api.answer.options, &writer);
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

// One success per tool: the route's JSON answer and the tool's structured
// content are the same, and both count one change for a write, none for a
// read.
test "each tool gives what its route answers" {
    var buffers: ColumnBuffers = undefined;
    const column = try column_case("top", &buffers);
    try expect_tools_covered(&success_cases, &column);
    for (&success_cases) |*case| try expect_contract(case, .success);
    try expect_contract(&column, .success);
}

// One refusal per tool that has one: the route's code and the tool's agree,
// and neither counts a change.
test "each tool refuses with its route's code" {
    var buffers: ColumnBuffers = undefined;
    const column = try column_case("TL-99", &buffers);
    try expect_tools_covered(&refusal_cases, &column);
    for (&refusal_cases) |*case| try expect_contract(case, .refusal);
    try expect_contract(&column, .refusal);
}

/// Checks every tool in the table has a case in `cases` or is `extra`'s.
fn expect_tools_covered(cases: []const Case, extra: *const Case) !void {
    std.debug.assert(cases.len >= 1);
    for (&tools.table) |*tool| {
        var found = std.mem.eql(u8, extra.tool, tool.name);
        for (cases) |*case| {
            if (std.mem.eql(u8, case.tool, tool.name)) found = true;
        }
        std.testing.expect(found) catch |failure| {
            std.debug.print("no case for {s}\n", .{tool.name});
            return failure;
        };
    }
}
