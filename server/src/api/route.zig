//! Which store call a request maps to, read from its method and path.

const std = @import("std");
const board = @import("board");
const Query = @import("Query.zig");

/// One request's route. The IDs in its path stay text, so the error order can
/// parse each in its turn: a malformed ID is `invalid_id`, not a malformed
/// request.
pub const Route = union(enum) {
    /// `GET /api/levels/{top or id}`.
    level: Level,
    /// `GET /api/levels/{top or id}/columns/{column}`.
    column: Column,
    /// `GET /api/levels/{top or id}/decisions/{open or decided}`.
    decision_list: DecisionList,
    /// `GET /api/decisions/{id}`.
    decision_get: []const u8,
    /// `PUT /api/decisions/{id}/answer`.
    decision_decide: []const u8,
    /// `DELETE /api/decisions/{id}/answer`.
    decision_reopen: []const u8,
    /// `GET /api/tickets/{id}`.
    ticket_get: []const u8,
    /// `POST /api/tickets`.
    ticket_create,
    /// `PUT /api/tickets/{id}/name`.
    ticket_name: []const u8,
    /// `PUT /api/tickets/{id}/schedule`.
    ticket_schedule: []const u8,
    /// `PUT /api/tickets/{id}/description`.
    ticket_description: []const u8,
    /// `PUT /api/tickets/{id}/place`.
    ticket_place: []const u8,
    /// `PUT /api/tickets/{id}/colour`.
    ticket_colour: []const u8,
    /// `DELETE /api/tickets/{id}`.
    ticket_remove: []const u8,
    /// `GET /api/tickets/{id}/comments`.
    comment_list: []const u8,
    /// `POST /api/tickets/{id}/comments`.
    comment_add: []const u8,
    /// `DELETE /api/comments/{id}`.
    comment_remove: []const u8,
    /// `POST /api/tickets/{id}/decisions`, or `POST /api/decisions` on the
    /// board.
    decision_ask: DecisionAt,
    /// `POST /api/tickets/{id}/decisions/recorded`, or
    /// `POST /api/decisions/recorded` on the board.
    decision_record: DecisionAt,
    /// `GET /api/search`.
    search,
    /// `GET /api/events`: the event stream, handed to the stream pool.
    events,
    /// `GET` of any path outside `/api`: a file of the web build.
    web: []const u8,
    /// `POST /mcp`: one JSON-RPC message for the MCP server.
    mcp,

    /// A level: its parent's ID, or null for the top level.
    pub const Level = struct { parent: ?[]const u8 };
    /// One column of a level.
    pub const Column = struct { parent: ?[]const u8, stage: board.Stage };
    /// The open or the decided decisions on a level's ticket and below it.
    pub const DecisionList = struct { parent: ?[]const u8, state: board.decision.State };
    /// Where a new decision goes: its ticket's ID, or null for the board.
    pub const DecisionAt = struct { ticket: ?[]const u8 };
    /// A request's route and its query.
    pub const Parsed = struct { route: Route, query: Query };

    /// The route of `method` on the request target `target` (origin form,
    /// such as `/api/levels/top?x`), and its query. An unknown method or path
    /// under `/api` is `Malformed`, as is anything but a `GET` outside it.
    /// `/mcp` takes `POST` only: another method there is `MethodNotAllowed`.
    pub fn parse(
        method: std.http.Method,
        target: []const u8,
    ) error{ Malformed, MethodNotAllowed }!Parsed {
        const query_mark_index = std.mem.indexOfScalar(u8, target, '?');
        const path = target[0 .. query_mark_index orelse target.len];
        const query: Query = .{
            .text = if (query_mark_index) |index| target[index + 1 ..] else null,
        };
        if (!std.mem.startsWith(u8, path, "/")) return error.Malformed;
        std.debug.assert(std.mem.indexOfScalar(u8, path, '?') == null);
        if (query.text) |text| std.debug.assert(path.len + 1 + text.len == target.len);

        if (std.mem.eql(u8, path, "/mcp")) {
            if (method != .POST) return error.MethodNotAllowed;
            return .{ .route = .mcp, .query = query };
        }
        const api_prefix = "/api/";
        if (std.mem.eql(u8, path, "/api")) return error.Malformed;
        if (std.mem.startsWith(u8, path, api_prefix)) {
            var parts_buffer: [part_count_max]Part = undefined;
            const parts = try split(path[api_prefix.len..], &parts_buffer);
            return .{ .route = try match(method, parts), .query = query };
        }
        if (method != .GET) return error.Malformed;
        return .{ .route = .{ .web = path }, .query = query };
    }
};

/// The most parts a route's path has after `/api/`:
/// `levels/{id}/columns/{column}`.
const part_count_max: u8 = 4;

/// One part of a path between slashes, never empty.
const Part = []const u8;

/// The parts of `path` between slashes, in `parts_buffer`. An empty part
/// (a trailing slash, two slashes) or too many parts is `Malformed`.
fn split(path: []const u8, parts_buffer: *[part_count_max]Part) error{Malformed}![]const Part {
    var count: u8 = 0;
    var iterator = std.mem.splitScalar(u8, path, '/');
    while (iterator.next()) |part| {
        if (part.len == 0) return error.Malformed;
        if (count == part_count_max) return error.Malformed;
        parts_buffer[count] = part;
        count += 1;
    }
    std.debug.assert(count >= 1);
    std.debug.assert(count <= part_count_max);
    return parts_buffer[0..count];
}

/// The route that `method` on the path `parts` (after `/api/`) names.
fn match(method: std.http.Method, parts: []const Part) error{Malformed}!Route {
    std.debug.assert(parts.len >= 1);
    std.debug.assert(parts.len <= part_count_max);
    const resource = parts[0];
    if (std.mem.eql(u8, resource, "levels")) return match_level(method, parts[1..]);
    if (std.mem.eql(u8, resource, "tickets")) return match_ticket(method, parts[1..]);
    if (std.mem.eql(u8, resource, "comments")) return match_comment(method, parts[1..]);
    if (std.mem.eql(u8, resource, "decisions")) return match_decision(method, parts[1..]);
    if (std.mem.eql(u8, resource, "search")) {
        if (parts.len != 1) return error.Malformed;
        if (method != .GET) return error.Malformed;
        return .search;
    }
    if (std.mem.eql(u8, resource, "events")) {
        if (parts.len != 1) return error.Malformed;
        if (method != .GET) return error.Malformed;
        return .events;
    }
    return error.Malformed;
}

/// The level routes, from the parts after `levels`.
fn match_level(method: std.http.Method, parts: []const Part) error{Malformed}!Route {
    std.debug.assert(parts.len < part_count_max);
    if (method != .GET) return error.Malformed;
    if (parts.len == 0) return error.Malformed;
    std.debug.assert(parts[0].len >= 1);
    const parent: ?[]const u8 = if (std.mem.eql(u8, parts[0], "top")) null else parts[0];
    if (parts.len == 1) return .{ .level = .{ .parent = parent } };
    if (parts.len != 3) return error.Malformed;
    if (std.mem.eql(u8, parts[1], "decisions")) {
        const state = std.meta.stringToEnum(board.decision.State, parts[2]) orelse {
            return error.Malformed;
        };
        return .{ .decision_list = .{ .parent = parent, .state = state } };
    }
    if (!std.mem.eql(u8, parts[1], "columns")) return error.Malformed;
    const stage = board.Stage.from_name(parts[2]) orelse return error.Malformed;
    return .{ .column = .{ .parent = parent, .stage = stage } };
}

/// The ticket routes, from the parts after `tickets`.
fn match_ticket(method: std.http.Method, parts: []const Part) error{Malformed}!Route {
    std.debug.assert(parts.len < part_count_max);
    if (parts.len == 0) {
        if (method != .POST) return error.Malformed;
        return .ticket_create;
    }
    const id = parts[0];
    std.debug.assert(id.len >= 1);
    if (parts.len == 1) return switch (method) {
        .GET => .{ .ticket_get = id },
        .DELETE => .{ .ticket_remove = id },
        else => error.Malformed,
    };
    const field = parts[1];
    if (std.mem.eql(u8, field, "decisions")) {
        if (method != .POST) return error.Malformed;
        if (parts.len == 2) return .{ .decision_ask = .{ .ticket = id } };
        if (parts.len != 3) return error.Malformed;
        if (!std.mem.eql(u8, parts[2], "recorded")) return error.Malformed;
        return .{ .decision_record = .{ .ticket = id } };
    }
    if (parts.len != 2) return error.Malformed;
    if (std.mem.eql(u8, field, "comments")) return switch (method) {
        .GET => .{ .comment_list = id },
        .POST => .{ .comment_add = id },
        else => error.Malformed,
    };
    if (method != .PUT) return error.Malformed;
    if (std.mem.eql(u8, field, "name")) return .{ .ticket_name = id };
    if (std.mem.eql(u8, field, "schedule")) return .{ .ticket_schedule = id };
    if (std.mem.eql(u8, field, "description")) return .{ .ticket_description = id };
    if (std.mem.eql(u8, field, "place")) return .{ .ticket_place = id };
    if (std.mem.eql(u8, field, "colour")) return .{ .ticket_colour = id };
    return error.Malformed;
}

/// The comment routes, from the parts after `comments`.
fn match_comment(method: std.http.Method, parts: []const Part) error{Malformed}!Route {
    std.debug.assert(parts.len < part_count_max);
    if (parts.len != 1) return error.Malformed;
    if (method != .DELETE) return error.Malformed;
    std.debug.assert(parts[0].len >= 1);
    return .{ .comment_remove = parts[0] };
}

/// The decision routes, from the parts after `decisions`.
fn match_decision(method: std.http.Method, parts: []const Part) error{Malformed}!Route {
    std.debug.assert(parts.len < part_count_max);
    // A new decision on the board: `POST /api/decisions` and
    // `POST /api/decisions/recorded`.
    if (method == .POST) {
        if (parts.len == 0) return .{ .decision_ask = .{ .ticket = null } };
        if (parts.len != 1) return error.Malformed;
        if (!std.mem.eql(u8, parts[0], "recorded")) return error.Malformed;
        return .{ .decision_record = .{ .ticket = null } };
    }
    if (parts.len == 0) return error.Malformed;
    const id = parts[0];
    std.debug.assert(id.len >= 1);
    if (parts.len == 1) {
        if (method != .GET) return error.Malformed;
        return .{ .decision_get = id };
    }
    if (parts.len != 2) return error.Malformed;
    if (!std.mem.eql(u8, parts[1], "answer")) return error.Malformed;
    return switch (method) {
        .PUT => .{ .decision_decide = id },
        .DELETE => .{ .decision_reopen = id },
        else => error.Malformed,
    };
}

fn expect_route(method: std.http.Method, target: []const u8, expected: Route) !void {
    const parsed = try Route.parse(method, target);
    try std.testing.expectEqualDeep(expected, parsed.route);
}

// Each route in the design's table, section 6, from its method and path.
test "each API route is read from its method and path" {
    try expect_route(.GET, "/api/levels/top", .{ .level = .{ .parent = null } });
    try expect_route(.GET, "/api/levels/TL-4", .{ .level = .{ .parent = "TL-4" } });
    try expect_route(.GET, "/api/levels/top/columns/backlog", .{
        .column = .{ .parent = null, .stage = .backlog },
    });
    try expect_route(.GET, "/api/levels/TL-4/columns/in_progress", .{
        .column = .{ .parent = "TL-4", .stage = .in_progress },
    });
    try expect_route(.GET, "/api/tickets/TL-4", .{ .ticket_get = "TL-4" });
    try expect_route(.POST, "/api/tickets", .ticket_create);
    try expect_route(.PUT, "/api/tickets/TL-4/name", .{ .ticket_name = "TL-4" });
    try expect_route(.PUT, "/api/tickets/TL-4/schedule", .{ .ticket_schedule = "TL-4" });
    try expect_route(.PUT, "/api/tickets/TL-4/description", .{ .ticket_description = "TL-4" });
    try expect_route(.PUT, "/api/tickets/TL-4/place", .{ .ticket_place = "TL-4" });
    try expect_route(.PUT, "/api/tickets/TL-4/colour", .{ .ticket_colour = "TL-4" });
    try expect_route(.GET, "/api/search", .search);
    try expect_route(.DELETE, "/api/tickets/TL-4", .{ .ticket_remove = "TL-4" });
    try expect_route(.GET, "/api/tickets/TL-4/comments", .{ .comment_list = "TL-4" });
    try expect_route(.POST, "/api/tickets/TL-4/comments", .{ .comment_add = "TL-4" });
    try expect_route(.DELETE, "/api/comments/C-9", .{ .comment_remove = "C-9" });
    const top_open: Route.DecisionList = .{ .parent = null, .state = .open };
    try expect_route(.GET, "/api/levels/top/decisions/open", .{ .decision_list = top_open });
    const decided: Route.DecisionList = .{ .parent = "TL-4", .state = .decided };
    try expect_route(.GET, "/api/levels/TL-4/decisions/decided", .{ .decision_list = decided });
    try expect_route(.GET, "/api/decisions/D-3", .{ .decision_get = "D-3" });
    try expect_route(.PUT, "/api/decisions/D-3/answer", .{ .decision_decide = "D-3" });
    try expect_route(.DELETE, "/api/decisions/D-3/answer", .{ .decision_reopen = "D-3" });
    const on_ticket: Route.DecisionAt = .{ .ticket = "TL-4" };
    const on_board: Route.DecisionAt = .{ .ticket = null };
    try expect_route(.POST, "/api/tickets/TL-4/decisions", .{ .decision_ask = on_ticket });
    try expect_route(.POST, "/api/decisions", .{ .decision_ask = on_board });
    try expect_route(.POST, "/api/tickets/TL-4/decisions/recorded", .{
        .decision_record = on_ticket,
    });
    try expect_route(.POST, "/api/decisions/recorded", .{ .decision_record = on_board });
    try expect_route(.GET, "/api/events", .events);
}

// Every column name the page uses, as `Stage.name` writes it.
test "each column name is read in a column route" {
    for (std.enums.values(board.Stage)) |stage| {
        var buffer: [64]u8 = undefined;
        const target = try std.fmt.bufPrint(&buffer, "/api/levels/top/columns/{s}", .{
            stage.name(),
        });
        try expect_route(.GET, target, .{ .column = .{ .parent = null, .stage = stage } });
    }
}

// An ID stays text, however wrong, so it is refused as `invalid_id` later.
test "an ID in the path stays text for the error order" {
    try expect_route(.GET, "/api/tickets/tl-04", .{ .ticket_get = "tl-04" });
    try expect_route(.DELETE, "/api/comments/C-0", .{ .comment_remove = "C-0" });
}

// The text after the first `?` is the query, empty or missing.
test "the query is split from the path" {
    const with_query = try Route.parse(.GET, "/api/tickets/TL-4/comments?before=C-9");
    try std.testing.expectEqualDeep(Route{ .comment_list = "TL-4" }, with_query.route);
    try std.testing.expectEqualStrings("before=C-9", with_query.query.text.?);
    const empty_query = try Route.parse(.GET, "/api/levels/top?");
    try std.testing.expectEqualStrings("", empty_query.query.text.?);
    const no_query = try Route.parse(.GET, "/api/levels/top");
    try std.testing.expectEqual(null, no_query.query.text);
    const web_query = try Route.parse(.GET, "/index.html?v=1");
    try std.testing.expectEqualDeep(Route{ .web = "/index.html" }, web_query.route);
    try std.testing.expectEqualStrings("v=1", web_query.query.text.?);
}

// Any path outside `/api` is a web file's, for `GET`; another method is
// malformed.
test "a path outside /api is a web file, for GET only" {
    try expect_route(.GET, "/", .{ .web = "/" });
    try expect_route(.GET, "/_app/start.js", .{ .web = "/_app/start.js" });
    try expect_route(.GET, "/apis", .{ .web = "/apis" });
    try std.testing.expectError(error.Malformed, Route.parse(.POST, "/"));
    try std.testing.expectError(error.Malformed, Route.parse(.HEAD, "/"));
}

// Each kind of target no route takes: not a path, an unknown path under
// `/api`, an empty part, or a known path with another method.
test "an unknown route is malformed" {
    const Case = struct { method: std.http.Method, target: []const u8 };
    const cases = [_]Case{
        // Not a path at all.
        .{ .method = .GET, .target = "" },
        .{ .method = .GET, .target = "api/levels/top" },
        .{ .method = .GET, .target = "http://127.0.0.1:4180/api/levels/top" },
        // Unknown paths under `/api`.
        .{ .method = .GET, .target = "/api" },
        .{ .method = .GET, .target = "/api/" },
        .{ .method = .GET, .target = "/api/tickets" },
        .{ .method = .GET, .target = "/api/levels" },
        .{ .method = .GET, .target = "/api/levels/top/columns" },
        .{ .method = .GET, .target = "/api/levels/top/columns/later" },
        .{ .method = .GET, .target = "/api/levels/top/columns/Backlog" },
        .{ .method = .GET, .target = "/api/levels/top/rows/backlog" },
        .{ .method = .GET, .target = "/api/tickets/TL-4/owner" },
        .{ .method = .GET, .target = "/api/tickets/TL-4/comments/C-1" },
        .{ .method = .GET, .target = "/api/levels/top/columns/backlog/more" },
        .{ .method = .GET, .target = "/api/unknown" },
        .{ .method = .GET, .target = "/api/levels/top/x" },
        // The two whole-board reads, removed: unknown like any other path.
        .{ .method = .GET, .target = "/api/board" },
        .{ .method = .GET, .target = "/api/comments" },
        .{ .method = .DELETE, .target = "/api/comments/C-9/x" },
        .{ .method = .GET, .target = "/api/events/x" },
        // A trailing slash, or an empty part.
        .{ .method = .GET, .target = "/api/levels/top/" },
        .{ .method = .GET, .target = "/api/tickets/TL-4/" },
        .{ .method = .GET, .target = "/api/tickets//name" },
        .{ .method = .GET, .target = "/api//levels" },
        // A known path with another method.
        .{ .method = .POST, .target = "/api/levels/top" },
        .{ .method = .PUT, .target = "/api/tickets/TL-4" },
        .{ .method = .GET, .target = "/api/tickets/TL-4/name" },
        .{ .method = .DELETE, .target = "/api/tickets/TL-4/comments" },
        .{ .method = .GET, .target = "/api/comments/C-9" },
        .{ .method = .HEAD, .target = "/api/levels/top" },
        .{ .method = .PUT, .target = "/api/levels/top" },
        .{ .method = .DELETE, .target = "/api/comments" },
        .{ .method = .OPTIONS, .target = "/api/tickets" },
        .{ .method = .POST, .target = "/api/events" },
        .{ .method = .HEAD, .target = "/api/events" },
        .{ .method = .POST, .target = "/api/search" },
        .{ .method = .GET, .target = "/api/search/x" },
        .{ .method = .GET, .target = "/api/tickets/TL-4/colour" },
    };
    for (cases) |case| {
        const parsed = Route.parse(case.method, case.target);
        std.testing.expectError(error.Malformed, parsed) catch |failure| {
            std.debug.print("case: {t} {s}\n", .{ case.method, case.target });
            return failure;
        };
    }
}

// `/mcp` is the MCP endpoint: `POST` only, and any other method is refused
// as not allowed there (`405`), not as malformed. A longer path is not the
// endpoint: a web file for `GET`, malformed for another method.
test "/mcp is the MCP route for POST, and not allowed for another method" {
    try expect_route(.POST, "/mcp", .mcp);
    for ([_]std.http.Method{ .GET, .DELETE, .PUT, .HEAD }) |method| {
        try std.testing.expectError(error.MethodNotAllowed, Route.parse(method, "/mcp"));
    }
    try expect_route(.GET, "/mcp/x", .{ .web = "/mcp/x" });
    try std.testing.expectError(error.Malformed, Route.parse(.POST, "/mcp/x"));
    try std.testing.expectError(error.Malformed, Route.parse(.POST, "/mcp/"));
}
