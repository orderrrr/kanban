//! Each route's store call and answer. A route checks its query, then parses
//! the IDs in its path, so a malformed request fails before `invalid_id`.

const std = @import("std");
const board = @import("board");
const log = @import("log");
const store = @import("store");
const answer = @import("answer.zig");
const column_cursor = @import("column_cursor.zig");
const Query = @import("Query.zig");
const Route = @import("route.zig").Route;
const Worker = @import("Worker.zig");
const Changes = @import("Changes.zig");
const body = @import("body.zig");
const status = @import("status.zig");
const test_http = @import("test_http.zig");

const Request = std.http.Server.Request;

/// What a request's checks and its route can fail with.
pub const RouteError = status.Known || store.Connection.Error || error{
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
) RouteError!void {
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
) RouteError!void {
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
) RouteError!void {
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

/// What a change to one ticket sends: the ID in its path and its body. One
/// struct, so the two texts cannot be swapped.
pub const Change = struct { id: []const u8, body_text: []const u8 };

/// `POST /api/tickets`: makes a ticket from `{ name, schedule, parent }`.
pub fn ticket_create(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    body_text: []const u8,
) RouteError!void {
    try query.expect_empty();
    const given = try body.parse(body.Create, body_text, &worker.parse_buffer);
    const new: store.tickets.New = .{
        .parent = try ticket_number(given.parent),
        .name = given.name,
        .dates = given.schedule,
    };
    worker.result = .{ .ticket = undefined };
    const result = &worker.result.ticket;
    {
        const now = changes.begin();
        defer changes.end();

        try store.tickets.create(changes.store, &new, &now, result);
    }
    std.debug.assert(result.number >= 1);
    std.debug.assert(result.parent == new.parent);
    std.debug.assert(result.stage == .backlog);
    try respond_json(request, .created, result, answer.ticket);
}

/// `PUT /api/tickets/{id}/name`.
pub fn ticket_name(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    change: *const Change,
) RouteError!void {
    try query.expect_empty();
    const given = try body.parse(body.Name, change.body_text, &worker.parse_buffer);
    const number = try board.ticket_id.parse(change.id);
    worker.result = .{ .ticket = undefined };
    const result = &worker.result.ticket;
    {
        const now = changes.begin();
        defer changes.end();

        try store.tickets.rename(changes.store, number, given.name, &now, result);
    }
    std.debug.assert(result.number == number);
    std.debug.assert(result.name().len >= 1);
    try respond_json(request, .ok, result, answer.ticket);
}

/// `PUT /api/tickets/{id}/schedule`: null clears the dates.
pub fn ticket_schedule(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    change: *const Change,
) RouteError!void {
    try query.expect_empty();
    const given = try body.parse(body.Schedule, change.body_text, &worker.parse_buffer);
    const number = try board.ticket_id.parse(change.id);
    const dates: ?*const body.Dates = if (given.schedule) |*schedule| schedule else null;
    worker.result = .{ .ticket = undefined };
    const result = &worker.result.ticket;
    {
        const now = changes.begin();
        defer changes.end();

        try store.tickets.set_schedule(changes.store, number, dates, &now, result);
    }
    std.debug.assert(result.number == number);
    std.debug.assert((dates == null) == (result.schedule == .none));
    try respond_json(request, .ok, result, answer.ticket);
}

/// `PUT /api/tickets/{id}/description`.
pub fn ticket_description(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    change: *const Change,
) RouteError!void {
    try query.expect_empty();
    const given = try body.parse(body.Description, change.body_text, &worker.parse_buffer);
    const number = try board.ticket_id.parse(change.id);
    worker.result = .{ .ticket = undefined };
    const result = &worker.result.ticket;
    {
        const now = changes.begin();
        defer changes.end();

        try store.tickets.set_description(
            changes.store,
            number,
            given.description,
            &now,
            result,
        );
    }
    std.debug.assert(result.number == number);
    // The store keeps the description trimmed.
    std.debug.assert(result.description().len <= given.description.len);
    try respond_json(request, .ok, result, answer.ticket);
}

/// The index given for a safe index the store cannot hold (below 0, or past
/// a `u32`): past every column, so the store refuses it as it does any index
/// past the end, after `not_found`.
const index_beyond: u32 = std.math.maxInt(u32);

comptime {
    std.debug.assert(index_beyond > board.limits.ticket_count_max);
}

/// `PUT /api/tickets/{id}/place`: moves the ticket to `{ column, index }`.
pub fn ticket_place(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    change: *const Change,
) RouteError!void {
    try query.expect_empty();
    const given = try body.parse(body.Place, change.body_text, &worker.parse_buffer);
    const number = try board.ticket_id.parse(change.id);
    const position: store.tickets.Position = .{
        .stage = given.column.stage,
        .index = std.math.cast(u32, given.index.value) orelse index_beyond,
    };
    worker.result = .{ .ticket = undefined };
    const result = &worker.result.ticket;
    {
        const now = changes.begin();
        defer changes.end();

        try store.tickets.move(changes.store, number, position, &now, result);
    }
    std.debug.assert(result.number == number);
    std.debug.assert(result.stage == position.stage);
    try respond_json(request, .ok, result, answer.ticket);
}

/// `DELETE /api/tickets/{id}`: answers `204` with no body.
pub fn ticket_remove(
    changes: *Changes,
    request: *Request,
    query: *const Query,
    id: []const u8,
) RouteError!void {
    try query.expect_empty();
    const number = try board.ticket_id.parse(id);
    std.debug.assert(number >= 1);
    {
        // A removal stamps no time; it only takes its turn at the writer.
        _ = changes.begin();
        defer changes.end();

        try store.tickets.remove(changes.store, number);
    }
    try respond_empty(request);
}

/// `GET /api/tickets/{id}/comments?before=C-n`: a page of the comments on the
/// ticket and on every ticket under it, newest first, before the comment
/// `before` names (or from the newest).
pub fn comment_list(
    reader: *store.Connection,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    id: []const u8,
) RouteError!void {
    var before_buffer: [Query.value_bytes_max]u8 = undefined;
    const before_text = try query.value(.before, &before_buffer);
    // `before` is a cursor the server gave: one that is not a comment's ID
    // (`C-0` included) is malformed, not a refused ID.
    const before: ?u32 = if (before_text) |text|
        board.comment_id.parse(text) catch return error.Malformed
    else
        null;
    const cursor: store.levels.CommentCursor = .{
        .ticket = try board.ticket_id.parse(id),
        .before = before,
    };
    worker.result = .{ .comment_page = undefined };
    const result = &worker.result.comment_page;
    try store.levels.list_comments(reader, &cursor, result);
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
    try respond_json(request, .ok, result, answer.comment_page);
}

/// `POST /api/tickets/{id}/comments`: adds `{ text }` to the ticket.
pub fn comment_add(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    change: *const Change,
) RouteError!void {
    try query.expect_empty();
    const given = try body.parse(body.Comment, change.body_text, &worker.parse_buffer);
    const number = try board.ticket_id.parse(change.id);
    worker.result = .{ .comment = undefined };
    const result = &worker.result.comment;
    {
        const now = changes.begin();
        defer changes.end();

        try store.comments.add(changes.store, number, given.text, &now, result);
    }
    std.debug.assert(result.number >= 1);
    std.debug.assert(result.ticket == number);
    // The store keeps the text trimmed, and refuses it blank.
    std.debug.assert(result.text().len >= 1);
    std.debug.assert(result.text().len <= given.text.len);
    try respond_json(request, .created, result, answer.comment);
}

/// `DELETE /api/comments/{id}`: answers `204` with no body.
pub fn comment_remove(
    changes: *Changes,
    request: *Request,
    query: *const Query,
    id: []const u8,
) RouteError!void {
    try query.expect_empty();
    const number = try board.comment_id.parse(id);
    std.debug.assert(number >= 1);
    {
        // A removal stamps no time; it only takes its turn at the writer.
        _ = changes.begin();
        defer changes.end();

        try store.comments.remove(changes.store, number);
    }
    try respond_empty(request);
}

/// `GET /api/board`: every ticket on the board, in board order, as
/// `Ticket[]`. A temporary route, for the page until it reads levels.
pub fn board_tickets(
    reader: *store.Connection,
    request: *Request,
    query: *const Query,
) RouteError!void {
    try query.expect_empty();
    var stream: BoardStream = .{ .request = request };
    store.levels.list_all_tickets(BoardStream, reader, &stream) catch |cause| {
        return stream.fail(cause);
    };
    try stream.finish();
}

/// `GET /api/comments`: every comment on the board, oldest first, as
/// `TicketComment[]`. A temporary route, as `board_tickets` is.
pub fn board_comments(
    reader: *store.Connection,
    request: *Request,
    query: *const Query,
) RouteError!void {
    try query.expect_empty();
    var stream: BoardStream = .{ .request = request };
    store.levels.list_all_comments(BoardStream, reader, &stream) catch |cause| {
        return stream.fail(cause);
    };
    try stream.finish();
}

/// A whole-board answer, written a row at a time from inside the store's
/// read transaction. Its `200` and `[` go out with the first row, or with
/// `[]` when there is none, so a refusal before any row can still be its own
/// answer (`503`).
const BoardStream = struct {
    request: *Request,
    /// The answer, once it has begun; it must not move after.
    begun: ?Begun = null,
    /// The rows written, at most `whole_board_count_max`, as the store reads.
    row_count: u32 = 0,
    /// The last comment written: comments come oldest first.
    comment_number_last: u32 = 0,

    /// What writing a row can fail with: the client left.
    pub const Error = error{WriteFailed};

    /// An answer that has begun: its body and the JSON array it writes.
    const Begun = struct { body_writer: std.http.BodyWriter, json: answer.Json };

    /// Writes `given` as the next element, beginning the answer first.
    pub fn ticket(stream: *BoardStream, given: *const store.Ticket) Error!void {
        std.debug.assert(given.number >= 1);
        const begun = try stream.begin();
        stream.row_count += 1;
        std.debug.assert(stream.row_count <= board.limits.whole_board_count_max);
        try answer.ticket(&begun.json, given);
    }

    /// Writes `given` as the next element, beginning the answer first.
    pub fn comment(stream: *BoardStream, given: *const store.Comment) Error!void {
        std.debug.assert(given.number > stream.comment_number_last);
        const begun = try stream.begin();
        stream.row_count += 1;
        stream.comment_number_last = given.number;
        std.debug.assert(stream.row_count <= board.limits.whole_board_count_max);
        try answer.comment(&begun.json, given);
    }

    /// Ends the array and the answer, beginning it first when no row came.
    fn finish(stream: *BoardStream) Error!void {
        std.debug.assert(stream.row_count <= board.limits.whole_board_count_max);
        const begun = try stream.begin();
        try begun.json.endArray();
        try begun.body_writer.end();
    }

    /// Passes a failure before the answer began on, to be answered on its
    /// own. After it began, it cannot be taken back: the answer stays cut
    /// short (no closing `]`), which the client sees as a fault when the
    /// connection closes, and the failure is logged, unless the client left.
    fn fail(stream: *BoardStream, cause: RouteError) RouteError!void {
        if (stream.begun) |_| {
            // The store refuses a board over its limit before any row.
            std.debug.assert(cause != error.BoardTooLarge);
            if (cause == error.WriteFailed) {
                // The client left: no one to tell, and no fault to log.
            } else {
                log.Logger.err("whole-board answer cut short: {t}", .{cause}, @src());
            }
        } else {
            return cause;
        }
    }

    /// The answer, beginning it with its head and `[` the first time.
    fn begin(stream: *BoardStream) Error!*Begun {
        if (stream.begun) |*begun| return begun;
        const body_writer = try respond_json_start(stream.request, .ok);
        stream.begun = .{ .body_writer = body_writer, .json = undefined };
        const begun = &stream.begun.?;
        begun.json = .{ .writer = &begun.body_writer.writer, .options = answer.options };
        try begun.json.beginArray();
        return begun;
    }
};

/// The ticket `id` names, or null for no ID (the top level).
fn ticket_number(id: ?[]const u8) error{InvalidId}!?u32 {
    const text = id orelse return null;
    const number = try board.ticket_id.parse(text);
    std.debug.assert(number >= 1);
    return number;
}

/// Answers `204` with no body, and so no length either (RFC 9110).
fn respond_empty(request: *Request) RouteError!void {
    std.debug.assert(request.head.expect == null);
    request.respond("", .{
        .version = .@"HTTP/1.1",
        .status = .no_content,
        .reason = null,
        .keep_alive = false,
        .transfer_encoding = .none,
        .extra_headers = &.{},
    }) catch |cause| switch (cause) {
        error.WriteFailed => return error.WriteFailed,
        // The expectation was met or refused before the route ran.
        error.HttpExpectationFailed => unreachable,
    };
}

/// Answers `status` with `value` as JSON, written by `write` straight to the
/// socket. The connection closes after it, so the answer needs neither a
/// length nor chunks.
fn respond_json(
    request: *Request,
    answer_status: std.http.Status,
    value: anytype,
    comptime write: fn (*answer.Json, @TypeOf(value)) answer.Json.Error!void,
) RouteError!void {
    var body_writer = try respond_json_start(request, answer_status);
    var json: answer.Json = .{ .writer = &body_writer.writer, .options = answer.options };
    try write(&json, value);
    try body_writer.end();
}

/// Writes the head of a JSON answer with `answer_status` and gives its body's
/// writer: no length or chunks, as the connection closes after it.
fn respond_json_start(
    request: *Request,
    answer_status: std.http.Status,
) error{WriteFailed}!std.http.BodyWriter {
    std.debug.assert(@backingInt(answer_status) < 300);
    std.debug.assert(request.head.expect == null);
    const json_type: std.http.Header = .{ .name = "content-type", .value = "application/json" };
    return request.respondStreaming(&.{}, .{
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
}

const test_routes = struct {
    /// A store on a new file, its reader, and an answer buffer big enough for
    /// a level.
    const Board = struct {
        directory: std.testing.TmpDir,
        store: store.Store,
        changes: Changes,
        answer_buffer: [256 * 1024]u8,

        fn open(board_test: *Board) !void {
            board_test.directory = store.testing.temporary_directory();
            errdefer board_test.directory.cleanup();
            try store.testing.store_open(&board_test.store, &board_test.directory);
            test_http.changes_init(&board_test.changes, &board_test.store);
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
            return board_test.serve(request_text);
        }

        /// `method target` with the JSON `json_body`, or no body when null.
        fn send(
            board_test: *Board,
            method: []const u8,
            target: []const u8,
            json_body: ?[]const u8,
        ) !test_http.Answer {
            const allocator = std.testing.allocator;
            const request_text = if (json_body) |json| try std.fmt.allocPrint(
                allocator,
                "{s} {s} HTTP/1.1\r\n{s}{s}Content-Length: {d}\r\n\r\n{s}",
                .{ method, target, test_http.host, test_http.json, json.len, json },
            ) else try std.fmt.allocPrint(allocator, "{s} {s} HTTP/1.1\r\n{s}\r\n", .{
                method, target, test_http.host,
            });
            defer allocator.free(request_text);

            return board_test.serve(request_text);
        }

        fn serve(board_test: *Board, request_text: []const u8) !test_http.Answer {
            const reader = &board_test.store.readers[0];
            const answer_buffer = &board_test.answer_buffer;
            return test_http.serve_on(&board_test.changes, reader, request_text, answer_buffer);
        }

        /// `GET target` on this board.
        fn get(board_test: *Board, target: []const u8) !test_http.Answer {
            return board_test.get_with(target, "");
        }
    };

    /// `json` parsed, for its fields to be read.
    fn parse(json: []const u8) !std.json.Parsed(std.json.Value) {
        return std.json.parseFromSlice(std.json.Value, std.testing.allocator, json, .{
            .duplicate_field_behavior = .@"error",
            .ignore_unknown_fields = false,
            .max_value_len = json.len,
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

// Each change answers with the whole ticket: 201 for a create, 200 for each
// `PUT`, and 204 with no body for a removal.
test "each ticket change answers with the ticket" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    const top = "\"schedule\":null,\"parent\":null,\"description\":\"\"}";
    const created = try board_test.send("POST", "/api/tickets",
        \\{"name":" Login ","schedule":null,"parent":null}
    );
    try std.testing.expectEqual(201, created.status);
    try std.testing.expect(created.has_header("content-type: application/json"));
    const created_json = "{\"id\":\"TL-1\",\"name\":\"Login\",\"column\":\"backlog\"," ++ top;
    try std.testing.expectEqualStrings(created_json, created.body);

    const sub = try board_test.send("POST", "/api/tickets",
        \\{"name":"Form","schedule":{"start":"2026-11-23","due":"2026-12-01"},"parent":"TL-1"}
    );
    try std.testing.expectEqual(201, sub.status);
    const sub_json = "{\"id\":\"TL-2\",\"name\":\"Form\",\"column\":\"backlog\"," ++
        "\"schedule\":{\"start\":\"2026-11-23\",\"due\":\"2026-12-01\"}," ++
        "\"parent\":\"TL-1\",\"description\":\"\"}";
    try std.testing.expectEqualStrings(sub_json, sub.body);

    const renamed = try board_test.send("PUT", "/api/tickets/TL-1/name",
        \\{"name":"Sign in"}
    );
    try std.testing.expectEqual(200, renamed.status);
    const renamed_json = "{\"id\":\"TL-1\",\"name\":\"Sign in\",\"column\":\"backlog\"," ++ top;
    try std.testing.expectEqualStrings(renamed_json, renamed.body);

    const cleared = try board_test.send("PUT", "/api/tickets/TL-2/schedule",
        \\{"schedule":null}
    );
    try std.testing.expectEqual(200, cleared.status);
    try std.testing.expect(std.mem.indexOf(u8, cleared.body, "\"schedule\":null") != null);

    const described = try board_test.send("PUT", "/api/tickets/TL-1/description",
        \\{"description":"Line\nnext"}
    );
    try std.testing.expectEqual(200, described.status);
    const description_json = "\"description\":\"Line\\nnext\"";
    try std.testing.expect(std.mem.indexOf(u8, described.body, description_json) != null);

    const moved = try board_test.send("PUT", "/api/tickets/TL-1/place",
        \\{"column":"done","index":0}
    );
    try std.testing.expectEqual(200, moved.status);
    try std.testing.expect(std.mem.indexOf(u8, moved.body, "\"column\":\"done\"") != null);

    const removed = try board_test.send("DELETE", "/api/tickets/TL-2", null);
    try std.testing.expectEqual(204, removed.status);
    try std.testing.expectEqualStrings("", removed.body);
    try std.testing.expect(!removed.has_header_named("content-length"));
    const gone = try board_test.get("/api/tickets/TL-2");
    try std.testing.expectEqual(404, gone.status);
}

// A `PUT` sends the wanted state, so sending it again changes nothing: the
// level reads the same before and after the second move.
test "a repeated PUT changes nothing" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    try board_test.create(null, "Form");
    const place = "{\"column\":\"todo\",\"index\":0}";
    const second_moved = try board_test.send("PUT", "/api/tickets/TL-2/place", place);
    try std.testing.expectEqual(200, second_moved.status);
    const first_moved = try board_test.send("PUT", "/api/tickets/TL-1/place", place);
    try std.testing.expectEqual(200, first_moved.status);

    const before = try board_test.get("/api/levels/top");
    const before_body = try std.testing.allocator.dupe(u8, before.body);
    defer std.testing.allocator.free(before_body);

    const again = try board_test.send("PUT", "/api/tickets/TL-1/place", place);
    try std.testing.expectEqual(200, again.status);
    const after = try board_test.get("/api/levels/top");
    try std.testing.expectEqualStrings(before_body, after.body);
}

/// One refused change: its method, target, body (or none), status and code
/// (empty for a malformed request).
const Refusal = struct { []const u8, []const u8, ?[]const u8, u16, []const u8 };

/// Sends each of `refusals` and checks its status and its `{ "code" }`.
fn expect_refusals(board_test: *test_routes.Board, refusals: []const Refusal) !void {
    for (refusals) |refusal| {
        const method, const target, const json, const status_expected, const code = refusal;
        const got = try board_test.send(method, target, json);
        std.testing.expectEqual(status_expected, got.status) catch |cause| {
            std.debug.print("case: {s} {s} {?s}\n", .{ method, target, json });
            return cause;
        };
        if (code.len == 0) {
            try std.testing.expectEqualStrings("", got.body);
        } else {
            var expected_buffer: [64]u8 = undefined;
            const format = "{{\"code\":\"{s}\"}}";
            const expected = try std.fmt.bufPrint(&expected_buffer, format, .{code});
            try std.testing.expectEqualStrings(expected, got.body);
        }
    }
}

// The order on a rename: a malformed body or query, then a bad ID, then a
// missing ticket, then the name's rules.
test "a rename refuses in the error order" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    const blank = "{\"name\":\" \"}";
    const long_name: [board.limits.name_chars_max + 1]u8 = @splat('a');
    const too_long = "{\"name\":\"" ++ long_name ++ "\"}";
    try expect_refusals(board_test, &.{
        .{ "PUT", "/api/tickets/tl-1/name", "{\"name\":7}", 400, "" },
        .{ "PUT", "/api/tickets/tl-1/name?x=1", "{\"name\":\"A\"}", 400, "" },
        .{ "PUT", "/api/tickets/tl-1/name", blank, 422, "invalid_id" },
        .{ "PUT", "/api/tickets/TL-9/name", blank, 404, "not_found" },
        .{ "PUT", "/api/tickets/TL-1/name", blank, 422, "blank" },
        .{ "PUT", "/api/tickets/TL-1/name", too_long, 422, "too_long" },
    });
}

// A create: a bad parent ID, a missing parent, the schedule, then the limits
// (the depth by a chain of 32, the board's count set by SQL).
test "a create refuses in the error order" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Top");
    for (1..board.limits.depth_max) |parent| try board_test.create(@intCast(parent), "Deeper");
    const bad_dates = "\"schedule\":{\"start\":\"2026-02-30\",\"due\":\"2026-03-01\"}";
    const name_only = "{\"name\":\"A\",\"schedule\":null,\"parent\":";
    // A blank name under a missing parent: the parent is found missing first.
    const blank_under_missing = "{\"name\":\"\",\"schedule\":null,\"parent\":\"TL-99\"}";
    const bad_schedule = "{\"name\":\"A\",\"parent\":null," ++ bad_dates ++ "}";
    try expect_refusals(board_test, &.{
        .{ "POST", "/api/tickets", name_only ++ "\"x\"}", 422, "invalid_id" },
        .{ "POST", "/api/tickets", blank_under_missing, 404, "not_found" },
        .{ "POST", "/api/tickets", bad_schedule, 422, "bad_schedule" },
        .{ "POST", "/api/tickets", name_only ++ "\"TL-32\"}", 422, "depth_limit" },
    });
    // The count and the last number are set together, as with no removals:
    // more tickets than numbers given would be a damaged file.
    try board_test.store.writer.database.exec(
        "UPDATE totals SET tickets = 1000000; " ++
            "UPDATE sqlite_sequence SET seq = 1000000 WHERE name = 'ticket'",
    );
    try expect_refusals(board_test, &.{
        .{ "POST", "/api/tickets", name_only ++ "null}", 422, "ticket_limit" },
    });
}

// A schedule and a description: a missing ticket before their rules.
test "a schedule and a description refuse in the error order" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    const backwards = "{\"schedule\":{\"start\":\"2026-12-02\",\"due\":\"2026-12-01\"}}";
    const long_text: [board.limits.description_chars_max + 1]u8 = @splat('a');
    const too_long = "{\"description\":\"" ++ long_text ++ "\"}";
    try expect_refusals(board_test, &.{
        .{ "PUT", "/api/tickets/TL-9/schedule", backwards, 404, "not_found" },
        .{ "PUT", "/api/tickets/TL-1/schedule", backwards, 422, "bad_schedule" },
        .{ "PUT", "/api/tickets/TL-9/description", too_long, 404, "not_found" },
        .{ "PUT", "/api/tickets/TL-1/description", too_long, 422, "too_long" },
    });
}

// A place: a malformed index, then a bad ID, then a missing ticket, then an
// index past the column (one the store cannot hold too).
test "a move refuses in the error order" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    const done_at = "{\"column\":\"done\",\"index\":";
    try expect_refusals(board_test, &.{
        .{ "PUT", "/api/tickets/tl-1/place", done_at ++ "1.5}", 400, "" },
        .{ "PUT", "/api/tickets/tl-1/place", done_at ++ "-1}", 422, "invalid_id" },
        .{ "PUT", "/api/tickets/TL-9/place", done_at ++ "-1}", 404, "not_found" },
        .{ "PUT", "/api/tickets/TL-1/place", done_at ++ "-1}", 422, "bad_position" },
        .{ "PUT", "/api/tickets/TL-1/place", done_at ++ "9007199254740991}", 422, "bad_position" },
        .{ "PUT", "/api/tickets/TL-1/place", done_at ++ "1}", 422, "bad_position" },
    });
}

// A removal: a query, a bad ID, a missing ticket, then one with sub-tickets.
test "a removal refuses in the error order" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    try board_test.create(1, "Form");
    try expect_refusals(board_test, &.{
        .{ "DELETE", "/api/tickets/tl-1?x=1", null, 400, "" },
        .{ "DELETE", "/api/tickets/C-1", null, 422, "invalid_id" },
        .{ "DELETE", "/api/tickets/TL-9", null, 404, "not_found" },
        .{ "DELETE", "/api/tickets/TL-1", null, 409, "has_sub_tickets" },
    });
}

// A comment added, read back on its ticket and on the ticket above it, then
// removed: 201 with the comment, then 204.
test "a comment is added, listed up its trail, and removed" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    try board_test.create(1, "Form");
    const text = "{\"text\":\" Looks good \"}";
    const added = try board_test.send("POST", "/api/tickets/TL-2/comments", text);
    try std.testing.expectEqual(201, added.status);
    try std.testing.expect(added.has_header("content-type: application/json"));
    const comment_json = "{\"id\":\"C-1\",\"ticketId\":\"TL-2\",\"text\":\"Looks good\"," ++
        "\"at\":\"2026-11-23T10:00:00.000Z\"}";
    try std.testing.expectEqualStrings(comment_json, added.body);

    const page_json = "{\"comments\":[" ++ comment_json ++ "],\"next\":null}";
    const on_ticket = try board_test.get("/api/tickets/TL-2/comments");
    try std.testing.expectEqual(200, on_ticket.status);
    try std.testing.expectEqualStrings(page_json, on_ticket.body);
    const above = try board_test.get("/api/tickets/TL-1/comments");
    try std.testing.expectEqualStrings(page_json, above.body);

    const removed = try board_test.send("DELETE", "/api/comments/C-1", null);
    try std.testing.expectEqual(204, removed.status);
    try std.testing.expectEqualStrings("", removed.body);
    const empty = try board_test.get("/api/tickets/TL-1/comments");
    try std.testing.expectEqualStrings("{\"comments\":[],\"next\":null}", empty.body);
}

// 120 comments read newest first, 50 at a time (pages of 50, 50 and 20),
// each page before the last one's `next`, give every comment once, in order.
test "a ticket's comments are paged to their end" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    const comment_count: u32 = 120;
    for (0..comment_count) |_| {
        var made: store.Comment = undefined;
        try store.comments.add(&board_test.store, 1, "Note", &store.testing.now, &made);
    }

    var expected_number: u32 = comment_count;
    var target_buffer: [128]u8 = undefined;
    var target: []const u8 = "/api/tickets/TL-1/comments";
    const page_sizes = [_]u32{ board.limits.comment_page_comment_count, 50, 20 };
    var page_count: u32 = 0;
    while (true) {
        try std.testing.expect(page_count < page_sizes.len);
        const page = try board_test.get(target);
        try std.testing.expectEqual(200, page.status);
        const page_json = try test_routes.parse(page.body);
        defer page_json.deinit();

        const comments = page_json.value.object.get("comments").?.array.items;
        try std.testing.expectEqual(page_sizes[page_count], comments.len);
        page_count += 1;
        for (comments) |comment| {
            var id_buffer: [board.comment_id.id_bytes_max]u8 = undefined;
            const expected = board.comment_id.format(expected_number, &id_buffer);
            try std.testing.expectEqualStrings(expected, comment.object.get("id").?.string);
            expected_number -= 1;
        }
        const next = page_json.value.object.get("next").?;
        if (next == .null) break;
        const format = "/api/tickets/TL-1/comments?before={s}";
        target = try std.fmt.bufPrint(&target_buffer, format, .{next.string});
    }
    try std.testing.expectEqual(0, expected_number);
    try std.testing.expectEqual(page_sizes.len, page_count);
}

// Each comment route in the error order. A list: a `before` that is not a
// comment ID (`C-0` too) or another query is malformed, then a bad ticket ID,
// then a missing ticket. An add: a query or a malformed body, then a bad ID,
// a missing ticket, the text's rules, and last the limit, on a board full of
// comments set by SQL. A removal: a query, then a bad ID, then a missing
// comment.
test "the comment routes refuse in the error order" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    const blank = "{\"text\":\" \"}";
    const long_text: [board.limits.comment_chars_max + 1]u8 = @splat('a');
    const too_long = "{\"text\":\"" ++ long_text ++ "\"}";
    try expect_refusals(board_test, &.{
        .{ "GET", "/api/tickets/tl-1/comments?before=C-0", null, 400, "" },
        .{ "GET", "/api/tickets/tl-1/comments?before=TL-1", null, 400, "" },
        .{ "GET", "/api/tickets/tl-1/comments?after=C-1", null, 400, "" },
        .{ "GET", "/api/tickets/tl-1/comments", null, 422, "invalid_id" },
        .{ "GET", "/api/tickets/TL-9/comments?before=C-1", null, 404, "not_found" },
        .{ "POST", "/api/tickets/tl-1/comments?before=C-1", blank, 400, "" },
        .{ "POST", "/api/tickets/tl-1/comments", "{\"text\":1}", 400, "" },
        .{ "POST", "/api/tickets/tl-1/comments", blank, 422, "invalid_id" },
        .{ "POST", "/api/tickets/TL-9/comments", blank, 404, "not_found" },
        .{ "POST", "/api/tickets/TL-1/comments", blank, 422, "blank" },
        .{ "POST", "/api/tickets/TL-1/comments", too_long, 422, "too_long" },
        .{ "DELETE", "/api/comments/c-1?x=1", null, 400, "" },
        .{ "DELETE", "/api/comments/TL-1", null, 422, "invalid_id" },
        .{ "DELETE", "/api/comments/C-9", null, 404, "not_found" },
    });
    // The board full of comments, set by SQL with the last number to match,
    // after one comment so the comment sequence has its row.
    const added = try board_test.send("POST", "/api/tickets/TL-1/comments", "{\"text\":\"A\"}");
    try std.testing.expectEqual(201, added.status);
    try board_test.store.writer.database.exec(
        "UPDATE totals SET comments = 10000000; " ++
            "UPDATE sqlite_sequence SET seq = 10000000 WHERE name = 'comment'",
    );
    try expect_refusals(board_test, &.{
        .{ "POST", "/api/tickets/TL-1/comments", "{\"text\":\"A\"}", 422, "comment_limit" },
    });
}

// Every ticket in board order, and every comment oldest first, as JSON
// arrays; an empty board gives two empty arrays.
test "the whole board is read as two arrays" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    const empty_tickets = try board_test.get("/api/board");
    try std.testing.expectEqual(200, empty_tickets.status);
    try std.testing.expectEqualStrings("[]", empty_tickets.body);
    const empty_comments = try board_test.get("/api/comments");
    try std.testing.expectEqual(200, empty_comments.status);
    try std.testing.expectEqualStrings("[]", empty_comments.body);

    try board_test.create(null, "Login");
    try board_test.create(1, "Form");
    var made: store.Comment = undefined;
    try store.comments.add(&board_test.store, 2, "First", &store.testing.now, &made);
    try store.comments.add(&board_test.store, 1, "Second", &store.testing.now, &made);

    const tickets = try board_test.get("/api/board");
    try std.testing.expectEqual(200, tickets.status);
    try std.testing.expect(tickets.has_header("content-type: application/json"));
    const top = "{\"id\":\"TL-1\",\"name\":\"Login\",\"column\":\"backlog\",\"schedule\":null," ++
        "\"parent\":null,\"description\":\"\"}";
    const sub = "{\"id\":\"TL-2\",\"name\":\"Form\",\"column\":\"backlog\",\"schedule\":null," ++
        "\"parent\":\"TL-1\",\"description\":\"\"}";
    try std.testing.expectEqualStrings("[" ++ top ++ "," ++ sub ++ "]", tickets.body);

    const comments = try board_test.get("/api/comments");
    try std.testing.expectEqual(200, comments.status);
    const at = ",\"at\":\"2026-11-23T10:00:00.000Z\"}";
    const first = "{\"id\":\"C-1\",\"ticketId\":\"TL-2\",\"text\":\"First\"" ++ at;
    const second = "{\"id\":\"C-2\",\"ticketId\":\"TL-1\",\"text\":\"Second\"" ++ at;
    try std.testing.expectEqualStrings("[" ++ first ++ "," ++ second ++ "]", comments.body);
}

// A board at the whole-board limit is read; one more is `503` with no body,
// as the refusal comes before any row. The counts are set by SQL.
test "a whole-board read over its limit is refused before any row" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    var made: store.Comment = undefined;
    try store.comments.add(&board_test.store, 1, "Note", &store.testing.now, &made);
    const database = &board_test.store.writer.database;

    const limit = board.limits.whole_board_count_max;
    const format = "UPDATE totals SET tickets = {d}, comments = {d}";
    try database.exec(std.fmt.comptimePrint(format, .{ limit, limit }));
    try std.testing.expectEqual(200, (try board_test.get("/api/board")).status);
    try std.testing.expectEqual(200, (try board_test.get("/api/comments")).status);

    try database.exec(std.fmt.comptimePrint(format, .{ limit + 1, limit + 1 }));
    for ([_][]const u8{ "/api/board", "/api/comments" }) |target| {
        const refused = try board_test.get(target);
        try std.testing.expectEqual(503, refused.status);
        try std.testing.expectEqualStrings("", refused.body);
    }
}

// A damaged file found after the first row: the answer has begun, so it is
// cut short (no closing `]`) and the connection closes, rather than a second
// answer after the first. The count is set below the rows by SQL.
test "a whole-board read that fails after its first row is cut short" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try board_test.create(null, "Login");
    try board_test.create(null, "Form");
    var made: store.Comment = undefined;
    try store.comments.add(&board_test.store, 1, "First", &store.testing.now, &made);
    try store.comments.add(&board_test.store, 1, "Second", &store.testing.now, &made);
    try board_test.store.writer.database.exec("UPDATE totals SET tickets = 1, comments = 1");

    for ([_][]const u8{ "/api/board", "/api/comments" }) |target| {
        const cut = try board_test.get(target);
        try std.testing.expectEqual(200, cut.status);
        try std.testing.expect(std.mem.startsWith(u8, cut.body, "[{"));
        try std.testing.expect(!std.mem.endsWith(u8, cut.body, "]"));
        // No second answer (a `500`) follows the first.
        try std.testing.expectEqual(0, std.mem.count(u8, cut.body, "HTTP/1.1"));
    }
}

test "the whole-board routes take no query" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    try expect_refusals(board_test, &.{
        .{ "GET", "/api/board?x=1", null, 400, "" },
        .{ "GET", "/api/comments?x=1", null, 400, "" },
    });
}

// A client that stops reading partway: the answer's buffer fills after a few
// rows and the write fails. The answer stays cut short, with no second
// answer after it.
test "a whole-board answer to a client that leaves is cut short" {
    const board_test = try test_routes.board_create();
    defer test_routes.board_destroy(board_test);

    for (0..20) |_| try board_test.create(null, "Card");
    const request_text = "GET /api/board HTTP/1.1\r\n" ++ test_http.host ++ "\r\n";
    var answer_buffer: [512]u8 = undefined;
    const reader = &board_test.store.readers[0];
    const cut = try test_http.serve_on(&board_test.changes, reader, request_text, &answer_buffer);
    try std.testing.expectEqual(200, cut.status);
    try std.testing.expect(std.mem.startsWith(u8, cut.body, "[{"));
    try std.testing.expectEqual(0, std.mem.count(u8, cut.body, "HTTP/1.1"));
}
