//! Each route's store call and answer. A route checks its query, then parses
//! the IDs in its path, so a malformed request fails before `invalid_id`.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const answer = @import("answer.zig");
const column_cursor = @import("column_cursor.zig");
const Query = @import("Query.zig");
const Route = @import("route.zig").Route;
const Worker = @import("Worker.zig");
const status = @import("status.zig");
const test_http = @import("test_http.zig");

const Request = std.http.Server.Request;

/// What a request's checks and its route can fail with.
pub const Error = status.Known || store.Connection.Error || error{
    /// The client left while its answer was written.
    WriteFailed,
    /// The route is not served yet.
    RouteNotBuilt,
};

/// `GET /api/levels/{top or id}`: the level under `parent_id`, or the top.
pub fn level(
    reader: *store.Connection,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    parent_id: ?[]const u8,
) Error!void {
    try query.expect_empty();
    const parent = try ticket_number(parent_id);
    worker.result = .{ .level = undefined };
    const result = &worker.result.level;
    try store.levels.get_level(reader, parent, result);
    if (parent) |number| {
        std.debug.assert(result.parent.?.number == number);
    } else {
        std.debug.assert(result.parent == null);
    }
    try respond_json(request, .ok, result, answer.level);
}

/// `GET /api/levels/{top or id}/columns/{column}?after=`: the next page of
/// one column, after the cursor an earlier page gave.
pub fn column(
    reader: *store.Connection,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    given: *const Route.Column,
) Error!void {
    var cursor_buffer: [Query.value_bytes_max]u8 = undefined;
    const cursor_text = try query.required(.after, &cursor_buffer);
    const after = try column_cursor.parse(cursor_text);
    const parent = try ticket_number(given.parent);
    worker.result = .{ .column_page = undefined };
    const result = &worker.result.column_page;
    const read_column: store.levels.Column = .{ .parent = parent, .stage = given.stage };
    try store.levels.list_column(reader, read_column, &after, result);
    std.debug.assert(result.card_count <= board.limits.column_page_card_count);
    if (result.next != null) {
        std.debug.assert(result.card_count == board.limits.column_page_card_count);
    }
    try respond_json(request, .ok, result, answer.column_page);
}

/// `GET /api/tickets/{id}`: the ticket with the tickets above it.
pub fn ticket_get(
    reader: *store.Connection,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    id: []const u8,
) Error!void {
    try query.expect_empty();
    const number = try board.ticket_id.parse(id);
    std.debug.assert(number >= 1);
    worker.result = .{ .ticket_trail = undefined };
    const result = &worker.result.ticket_trail;
    try store.levels.get_ticket(reader, number, &result.ticket, &result.trail);
    std.debug.assert(result.ticket.number == number);
    try respond_json(request, .ok, result, ticket_get_write);
}

fn ticket_get_write(json: *answer.Json, given: *const Worker.TicketTrail) answer.Json.Error!void {
    if (given.trail.last()) |above| {
        std.debug.assert(above.number == given.ticket.parent.?);
    } else {
        std.debug.assert(given.ticket.parent == null);
    }
    try answer.ticket_with_trail(json, &given.ticket, &given.trail);
}

/// The ticket `id` names, or null for no ID (the top level).
fn ticket_number(id: ?[]const u8) error{InvalidId}!?u32 {
    const text = id orelse return null;
    const number = try board.ticket_id.parse(text);
    std.debug.assert(number >= 1);
    return number;
}

/// Answers `status` with `value` as JSON, written by `write` straight to the
/// socket. The connection closes after it, so the answer needs neither a
/// length nor chunks.
fn respond_json(
    request: *Request,
    answer_status: std.http.Status,
    value: anytype,
    comptime write: fn (*answer.Json, @TypeOf(value)) answer.Json.Error!void,
) Error!void {
    std.debug.assert(@backingInt(answer_status) < 300);
    std.debug.assert(request.head.expect == null);
    const json_type: std.http.Header = .{ .name = "content-type", .value = "application/json" };
    var body_writer = request.respondStreaming(&.{}, .{
        .content_length = null,
        .respond_options = .{
            .version = .@"HTTP/1.1",
            .status = answer_status,
            .reason = null,
            .keep_alive = false,
            .transfer_encoding = .none,
            .extra_headers = &.{json_type},
        },
    }) catch |cause| switch (cause) {
        error.WriteFailed => return error.WriteFailed,
        // The expectation was met or refused before the route ran.
        error.HttpExpectationFailed => unreachable,
    };
    var json: answer.Json = .{ .writer = &body_writer.writer, .options = answer.options };
    try write(&json, value);
    try body_writer.end();
}

const test_routes = struct {
    /// A store on a new file, its reader, and an answer buffer big enough for
    /// a level.
    const Board = struct {
        directory: std.testing.TmpDir,
        store: store.Store,
        answer_buffer: [256 * 1024]u8,

        fn open(board_test: *Board) !void {
            board_test.directory = store.testing.temporary_directory();
            errdefer board_test.directory.cleanup();
            try store.testing.store_open(&board_test.store, &board_test.directory);
        }

        fn close(board_test: *Board) void {
            board_test.store.close();
            board_test.directory.cleanup();
        }

        fn create(board_test: *Board, parent: ?u32, name: []const u8) !void {
            var made: store.Ticket = undefined;
            const new: store.tickets.New = .{ .parent = parent, .name = name, .dates = null };
            try store.tickets.create(&board_test.store, &new, &store.testing.now, &made);
        }

        /// `GET target` on this board, with `headers` after the Host.
        fn get_with(board_test: *Board, target: []const u8, headers: []const u8) !test_http.Answer {
            var request_buffer: [2048]u8 = undefined;
            const format = "GET {s} HTTP/1.1\r\n{s}{s}\r\n";
            const request_text = try std.fmt.bufPrint(&request_buffer, format, .{
                target, test_http.host, headers,
            });
            const reader = &board_test.store.readers[0];
            return test_http.serve_on(reader, request_text, &board_test.answer_buffer);
        }

        /// `GET target` on this board.
        fn get(board_test: *Board, target: []const u8) !test_http.Answer {
            return board_test.get_with(target, "");
        }
    };

    /// `body` parsed as JSON, for its fields to be read.
    fn parse(body: []const u8) !std.json.Parsed(std.json.Value) {
        return std.json.parseFromSlice(std.json.Value, std.testing.allocator, body, .{
            .duplicate_field_behavior = .@"error",
            .ignore_unknown_fields = false,
            .max_value_len = body.len,
            .allocate = .alloc_always,
        });
    }

    fn board_create() !*Board {
        const board_test = try std.testing.allocator.create(Board);
        errdefer std.testing.allocator.destroy(board_test);
        try board_test.open();
        return board_test;
    }

    fn board_destroy(board_test: *Board) void {
        board_test.close();
        std.testing.allocator.destroy(board_test);
    }
};

// A level: the top, and one under a ticket, with its trail and parent.
test "a level is read at the top and under a ticket" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    try board_test.create(1, "Form");

    const top = try board_test.get("/api/levels/top");
    try std.testing.expectEqual(200, top.status);
    const top_json = try test_routes.parse(top.body);
    defer top_json.deinit();

    const backlog = top_json.value.object.get("columns").?.object.get("backlog").?.object;
    try std.testing.expectEqual(1, backlog.get("count").?.integer);
    const first_card = backlog.get("cards").?.array.items[0].object;
    try std.testing.expectEqualStrings("TL-1", first_card.get("id").?.string);

    const under = try board_test.get("/api/levels/TL-1");
    try std.testing.expectEqual(200, under.status);
    const under_json = try test_routes.parse(under.body);
    defer under_json.deinit();

    const parent = under_json.value.object.get("parent").?.object;
    try std.testing.expectEqualStrings("TL-1", parent.get("id").?.string);
    try std.testing.expectEqual(1, under_json.value.object.get("trail").?.array.items.len);
}

// A ticket with its trail, from the top down to its parent, as JSON with no
// length or chunks, as the connection closes after it.
test "a ticket is read with the tickets above it" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    try board_test.create(1, "Form");

    const got = try board_test.get("/api/tickets/TL-2");
    try std.testing.expectEqual(200, got.status);
    try std.testing.expect(got.has_header("content-type: application/json"));
    try std.testing.expect(!got.has_header_named("content-length"));
    try std.testing.expect(!got.has_header_named("transfer-encoding"));
    const expected = "{\"id\":\"TL-2\",\"name\":\"Form\",\"column\":\"backlog\"," ++
        "\"schedule\":null,\"parent\":\"TL-1\",\"description\":\"\"," ++
        "\"trail\":[{\"id\":\"TL-1\",\"name\":\"Login\"}]}";
    try std.testing.expectEqualStrings(expected, got.body);
}

// A read has no body to continue to: "100-continue" gets no "100 Continue",
// and an expectation the server does not know is malformed.
test "a read that asks to continue is answered without it" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    const continued = try board_test.get_with("/api/levels/top", "Expect: 100-continue\r\n");
    try std.testing.expectEqual(200, continued.status);
    try std.testing.expect(!continued.continued);
    const unknown = try board_test.get_with("/api/levels/top", "Expect: later\r\n");
    try std.testing.expectEqual(400, unknown.status);
    try std.testing.expectEqualStrings("", unknown.body);
}

// A malformed query before a bad ID, a bad ID before a missing ticket. Each
// malformed case has a bad ID too, so a wrong order would show.
test "the level reads refuse in the error order" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");

    const bad_id = "{\"code\":\"invalid_id\"}";
    const missing = "{\"code\":\"not_found\"}";
    const Case = struct { target: []const u8, status: u16, body: []const u8 };
    const cases = [_]Case{
        .{ .target = "/api/levels/tl-1?x=1", .status = 400, .body = "" },
        .{ .target = "/api/levels/tl-1", .status = 422, .body = bad_id },
        .{ .target = "/api/levels/TL-9", .status = 404, .body = missing },
        .{ .target = "/api/tickets/tl-1?x=1", .status = 400, .body = "" },
        .{ .target = "/api/tickets/C-1", .status = 422, .body = bad_id },
        .{ .target = "/api/tickets/TL-9", .status = 404, .body = missing },
        .{ .target = "/api/levels/tl-1/columns/done", .status = 400, .body = "" },
        .{ .target = "/api/levels/tl-1/columns/done?after=1.0.V0", .status = 400, .body = "" },
        .{ .target = "/api/levels/tl-1/columns/done?after=x", .status = 400, .body = "" },
        .{ .target = "/api/levels/tl-1/columns/todo?after=1.0.V", .status = 422, .body = bad_id },
        .{ .target = "/api/levels/TL-9/columns/todo?after=1.0.V", .status = 404, .body = missing },
    };
    for (cases) |case| {
        const got = try board_test.get(case.target);
        std.testing.expectEqual(case.status, got.status) catch |cause| {
            std.debug.print("target: {s}\n", .{case.target});
            return cause;
        };
        try std.testing.expectEqualStrings(case.body, got.body);
    }
}

// 260 tickets in one column, at the top and under a ticket: the level's first
// 50, then pages of 100 after each cursor, give every ticket once, in order.
test "a column is paged to its end with its cursors" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    const ticket_count: u32 = 260;
    try board_test.create(null, "Parent");
    for (0..ticket_count) |_| try board_test.create(null, "Card");
    for (0..ticket_count) |_| try board_test.create(1, "Card");

    try expect_column_paged(board_test, "top", 1, ticket_count + 1);
    try expect_column_paged(board_test, "TL-1", ticket_count + 2, ticket_count);
}

/// Pages the backlog of the level `parent`, and checks it holds
/// `ticket_count` tickets numbered from `number_first`, in order, in 3 pages
/// after the level's first.
fn expect_column_paged(
    board_test: *test_routes.Board,
    parent: []const u8,
    number_first: u32,
    ticket_count: u32,
) !void {
    var target_buffer: [256]u8 = undefined;
    const level_target = try std.fmt.bufPrint(&target_buffer, "/api/levels/{s}", .{parent});
    const first = try board_test.get(level_target);
    try std.testing.expectEqual(200, first.status);
    const first_json = try test_routes.parse(first.body);
    defer first_json.deinit();

    const backlog = first_json.value.object.get("columns").?.object.get("backlog").?.object;
    try std.testing.expectEqual(ticket_count, backlog.get("count").?.integer);
    var next_number = try expect_cards(backlog.get("cards").?.array.items, number_first);
    var next_buffer: [column_cursor.text_bytes_max]u8 = undefined;
    var next: ?[]const u8 = try next_copy(backlog.get("next").?, &next_buffer);

    var page_count: u32 = 0;
    while (next) |cursor| : (page_count += 1) {
        try std.testing.expect(page_count < ticket_count);
        const format = "/api/levels/{s}/columns/backlog?after={s}";
        const target = try std.fmt.bufPrint(&target_buffer, format, .{ parent, cursor });
        const page = try board_test.get(target);
        try std.testing.expectEqual(200, page.status);
        const page_json = try test_routes.parse(page.body);
        defer page_json.deinit();

        const cards = page_json.value.object.get("cards").?.array.items;
        next_number = try expect_cards(cards, next_number);
        next = try next_copy(page_json.value.object.get("next").?, &next_buffer);
    }
    try std.testing.expectEqual(number_first + ticket_count, next_number);
    try std.testing.expectEqual(3, page_count);
}

/// Checks that `cards` are the tickets numbered from `number_first`, in
/// order, and gives the number after the last.
fn expect_cards(cards: []const std.json.Value, number_first: u32) !u32 {
    var number = number_first;
    for (cards) |card| {
        var id_buffer: [board.ticket_id.id_bytes_max]u8 = undefined;
        const expected = board.ticket_id.format(number, &id_buffer);
        try std.testing.expectEqualStrings(expected, card.object.get("id").?.string);
        number += 1;
    }
    return number;
}

/// The cursor in `next`, copied into `buffer`, or null at the column's end.
fn next_copy(next: std.json.Value, buffer: *[column_cursor.text_bytes_max]u8) !?[]const u8 {
    switch (next) {
        .null => return null,
        .string => |text| {
            try std.testing.expect(text.len <= buffer.len);
            @memcpy(buffer[0..text.len], text);
            return buffer[0..text.len];
        },
        else => return error.TestUnexpectedResult,
    }
}
