//! Each route's store call and answer. A route checks its query, then parses
//! the IDs in its path, so a malformed request fails before `invalid_id`.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const answer = @import("answer.zig");
const column_cursor = @import("column_cursor.zig");
const ColumnRead = @import("column_read.zig").ColumnRead;
const Query = @import("Query.zig");
const Route = @import("route.zig").Route;
const Worker = @import("Worker.zig");
const Site = @import("Site.zig");
const Changes = @import("Changes.zig");
const Streams = @import("Streams.zig");
const operations = @import("operations.zig");
const body = @import("body.zig");
const limits = @import("limits.zig");
const status = @import("status.zig");
const test_http = @import("test_http.zig");
const respond = @import("respond.zig");
const log = @import("log");

const Request = std.http.Server.Request;

/// What a request's checks and its route can fail with.
pub const RouteError = status.Known || store.Connection.Error || error{
    /// The client left while its answer was written.
    WriteFailed,
    /// A web file that is there but cannot be read: the server's fault.
    WebFileUnreadable,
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
    const result = try operations.get_level(reader, &worker.result, parent);
    try respond_json(request, .ok, result, answer.level);
}

/// `GET /api/levels/{top or id}/columns/{column}?after=` or `?first=`: the
/// next page of one column, after the cursor an earlier page gave, or the
/// column's first cards.
pub fn column(
    reader: *store.Connection,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    given: *const Route.Column,
) RouteError!void {
    const column_read = try ColumnRead.read(query);
    const parent = try ticket_number(given.parent);
    const read_column: store.levels.Column = .{ .parent = parent, .stage = given.stage };
    switch (column_read) {
        .after => |*after| {
            const result = try operations.list_column(
                reader,
                &worker.result,
                read_column,
                after,
                board.limits.column_page_card_count,
            );
            try respond_json(request, .ok, result, answer.column_page);
        },
        .first => |card_count| try column_first(reader, worker, request, read_column, card_count),
    }
}

/// The first `card_count` cards of `read_column`, read a page at a time, each
/// page in its own read transaction and written as it is read, so the answer
/// needs one page's memory. The last page is cut to `card_count`, and `next`
/// is the cursor past the last card given. The first page is read before the
/// answer begins, so a refusal is answered as one. A later page can no longer
/// change the status: when its parent was removed meanwhile, the answer ends
/// with the cards given and the cursor past them, as a level read beside it
/// meets the removal; any other failure is logged and the answer is cut off
/// before its JSON closes, so the client takes it as the fault it is.
fn column_first(
    reader: *store.Connection,
    worker: *Worker,
    request: *Request,
    read_column: store.levels.Column,
    card_count: u32,
) RouteError!void {
    const page_card_count = board.limits.column_page_card_count;
    std.debug.assert(card_count >= 1);
    std.debug.assert(card_count <= board.limits.column_first_card_count_max);
    var page = try operations.list_column_first(
        reader,
        &worker.result,
        read_column,
        @min(card_count, page_card_count),
    );
    var body_writer = try respond.json_start(request, .ok);
    var json: answer.Json = .{ .writer = &body_writer.writer, .options = answer.options };
    var column_writer = try answer.ColumnPageWriter.begin(&json);
    try column_writer.add(page.slice());
    const page_count_max = @divExact(board.limits.column_first_card_count_max, page_card_count);
    var page_index: u32 = 1;
    while (page.next) |*cursor| : (page_index += 1) {
        std.debug.assert(column_writer.card_count <= card_count);
        if (column_writer.card_count == card_count) break;
        std.debug.assert(page_index < page_count_max);
        // The next read reuses the result slot, which holds `cursor`.
        const after = cursor.*;
        const card_count_limit = @min(card_count - column_writer.card_count, page_card_count);
        const read = operations.list_column(
            reader,
            &worker.result,
            read_column,
            &after,
            card_count_limit,
        );
        page = read catch |cause| {
            if (cause == error.NotFound) {
                try column_writer.end(&after);
            } else {
                const format = "column page failed: {t} (parent {?d}, stage {t})";
                const format_arguments = .{ cause, read_column.parent, read_column.stage };
                log.Logger.err(format, format_arguments, @src());
            }
            return body_writer.end();
        };
        try column_writer.add(page.slice());
    }
    std.debug.assert(column_writer.card_count <= card_count);
    if (page.next != null) std.debug.assert(column_writer.card_count == card_count);
    try column_writer.end(page.next_cursor());
    try body_writer.end();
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
    const result = try operations.get_ticket(reader, &worker.result, number);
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
/// A new decision's request: its ticket's ID from the path, or null on the
/// board, and its body.
pub const NewDecision = struct { ticket: ?[]const u8, body_text: []const u8 };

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
        .parent = try ticket_number(if (given.parent) |parent| parent.value else null),
        .name = given.name.value,
        .dates = if (given.schedule) |*dates| dates.store_dates() else null,
    };
    const result = try operations.create_ticket(changes, &worker.result, &new);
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
    const result = try operations.rename_ticket(changes, &worker.result, number, given.name.value);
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
    const dates = if (given.schedule) |*schedule| schedule.store_dates() else null;
    const result = try operations.set_schedule(
        changes,
        &worker.result,
        number,
        if (dates) |*both| both else null,
    );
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
    const result = try operations.set_description(
        changes,
        &worker.result,
        number,
        given.description.value,
    );
    try respond_json(request, .ok, result, answer.ticket);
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
        .index = given.index.at(),
    };
    const result = try operations.move_ticket(changes, &worker.result, number, position);
    try respond_json(request, .ok, result, answer.ticket);
}

/// `PUT /api/tickets/{id}/colour`: null clears the colour.
pub fn ticket_colour(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    change: *const Change,
) RouteError!void {
    try query.expect_empty();
    const given = try body.parse(body.Colour, change.body_text, &worker.parse_buffer);
    const number = try board.ticket_id.parse(change.id);
    const colour_name = if (given.colour) |colour| colour.value else null;
    const result = try operations.set_colour(changes, &worker.result, number, colour_name);
    std.debug.assert(result.number == number);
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
    try operations.remove_ticket(changes, number);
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
    const result = try operations.list_comments(reader, &worker.result, &cursor);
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
    const result = try operations.add_comment(changes, &worker.result, number, given.text.value);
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
    try operations.remove_comment(changes, number);
    try respond_empty(request);
}

/// `GET /api/levels/{top or id}/decisions/{open or decided}?after=D-n`: a
/// page of the level's decisions in that state, after the decision `after`
/// names (or from the first), with the level's totals.
pub fn decision_list(
    reader: *store.Connection,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    given: *const Route.DecisionList,
) RouteError!void {
    var after_buffer: [Query.value_bytes_max]u8 = undefined;
    const after_text = try query.value(.after, &after_buffer);
    // `after` is a cursor the server gave: one that is not a decision's ID
    // (`D-0` included) is malformed, not a refused ID.
    const after: ?u32 = if (after_text) |text|
        board.decision_id.parse(text) catch return error.Malformed
    else
        null;
    const cursor: store.decisions.ListCursor = .{
        .ticket = try ticket_number(given.parent),
        .state = given.state,
        .after = after,
    };
    const result = try operations.list_decisions(reader, &worker.result, &cursor);
    try respond_json(request, .ok, result, answer.decision_page);
}

/// `GET /api/decisions/{id}`: one decision.
pub fn decision_get(
    reader: *store.Connection,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    id: []const u8,
) RouteError!void {
    try query.expect_empty();
    const number = try board.decision_id.parse(id);
    const result = try operations.get_decision(reader, &worker.result, number);
    try respond_json(request, .ok, result, answer.decision);
}

/// `PUT /api/decisions/{id}/answer`: the operator decides with `{ answer }`.
/// The same answer again changes nothing, as every `PUT` does.
pub fn decision_decide(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    change: *const Change,
) RouteError!void {
    try query.expect_empty();
    const given = try body.parse(body.Decide, change.body_text, &worker.parse_buffer);
    const number = try board.decision_id.parse(change.id);
    const answer_given = &given.answer.value;
    const result = try operations.decide_decision(changes, &worker.result, number, answer_given);
    try respond_json(request, .ok, result, answer.decision);
}

/// `DELETE /api/decisions/{id}/answer`: opens the decision again, and
/// answers with it. An open one stays as it is.
pub fn decision_reopen(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    id: []const u8,
) RouteError!void {
    try query.expect_empty();
    const number = try board.decision_id.parse(id);
    const result = try operations.reopen_decision(changes, &worker.result, number);
    try respond_json(request, .ok, result, answer.decision);
}

/// `POST /api/tickets/{id}/decisions`: asks `{ question, options, askedBy }`
/// on the ticket; `POST /api/decisions` asks it on the board.
pub fn decision_ask(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    change: *const NewDecision,
) RouteError!void {
    try query.expect_empty();
    const given = try body.parse(body.Ask, change.body_text, &worker.parse_buffer);
    const ask: store.decisions.Ask = .{
        .place = try decision_place(change.ticket),
        .question = given.question.value,
        .options = given.options.items(),
        .asked_by = given.askedBy.value,
    };
    const result = try operations.ask_decision(changes, &worker.result, &ask);
    try respond_json(request, .created, result, answer.decision);
}

/// `POST /api/tickets/{id}/decisions/recorded`: records `{ question, options,
/// agent, answer, note }`, an agent's own decision, on the ticket;
/// `POST /api/decisions/recorded` records it on the board.
pub fn decision_record(
    changes: *Changes,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    change: *const NewDecision,
) RouteError!void {
    try query.expect_empty();
    const given = try body.parse(body.Record, change.body_text, &worker.parse_buffer);
    const record: store.decisions.Record = .{
        .ask = .{
            .place = try decision_place(change.ticket),
            .question = given.question.value,
            .options = given.options.items(),
            .asked_by = given.agent.value,
        },
        .answer = given.answer.value,
        .note = if (given.note) |note| note.value else "",
    };
    const result = try operations.record_decision(changes, &worker.result, &record);
    try respond_json(request, .created, result, answer.decision);
}

/// Where a new decision goes: on the ticket `ticket` names, or on the board
/// when it is null. An ID that is not a ticket's is `InvalidId`.
fn decision_place(ticket: ?[]const u8) error{InvalidId}!store.decisions.AskPlace {
    const id = ticket orelse return .board;
    // A route never gives an empty part of a path.
    std.debug.assert(id.len >= 1);
    return .of(try board.ticket_id.parse(id));
}

/// `GET /api/search?q=`: the best tickets for the text `q`, at most
/// `board.limits.search_result_count_max`, within `site`'s search limits.
/// The text must be UTF-8 once decoded: a client sends no other.
pub fn search(
    reader: *store.Connection,
    worker: *Worker,
    request: *Request,
    query: *const Query,
    site: *const Site,
) RouteError!void {
    var text_buffer: [Query.value_bytes_max]u8 = undefined;
    const text = try query.required(.q, &text_buffer);
    if (!std.unicode.utf8ValidateSlice(text)) return error.Malformed;
    const result = try operations.search(
        reader,
        site.io,
        &worker.result,
        text,
        site.search_limits,
    );
    std.debug.assert(result.result_count <= board.limits.search_result_count_max);
    try respond_json(request, .ok, result, answer.search_page);
}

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
    const head = respond.options(.no_content, .until_close, &respond.headers_empty);
    request.respond("", head) catch |cause| switch (cause) {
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
    // A route's JSON answer is a success; a failure has its own answer.
    std.debug.assert(@backingInt(answer_status) < 300);
    var body_writer = try respond.json_start(request, answer_status);
    var json: answer.Json = .{ .writer = &body_writer.writer, .options = answer.options };
    try write(&json, value);
    try body_writer.end();
}

const test_routes = struct {
    /// A store on a new file, its reader, and an answer buffer big enough for
    /// a level or a column's first 2,000 cards (about 400 KB).
    const Board = struct {
        directory: std.testing.TmpDir,
        store: store.Store,
        streams: Streams,
        changes: Changes,
        answer_buffer: [512 * 1024]u8,
        /// The site's search limits: the board's own, or less to reach one.
        search_limits: store.search.Limits,

        fn create() !*Board {
            const board_test = try std.testing.allocator.create(Board);
            errdefer std.testing.allocator.destroy(board_test);

            board_test.directory = store.testing.temporary_directory();
            errdefer board_test.directory.cleanup();

            try store.testing.store_open(&board_test.store, &board_test.directory);
            // It only counts changes: its thread never runs.
            board_test.streams = .{ .io = std.testing.io };
            test_http.changes_init(&board_test.changes, &board_test.store, &board_test.streams);
            board_test.search_limits = .{};
            return board_test;
        }

        fn destroy(board_test: *Board) void {
            board_test.store.close();
            board_test.directory.cleanup();
            std.testing.allocator.destroy(board_test);
        }

        fn add_ticket(board_test: *Board, parent: ?u32, name: []const u8) !void {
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
            method: std.http.Method,
            target: []const u8,
            json_body: ?[]const u8,
        ) !test_http.Answer {
            const allocator = std.testing.allocator;
            const json_bytes: u32 = if (json_body) |json| @intCast(json.len) else 0;
            const buffer_bytes = test_http.request_head_bytes_max + json_bytes;
            const request_buffer = try allocator.alloc(u8, buffer_bytes);
            defer allocator.free(request_buffer);

            const request_test: test_http.TestRequest = .{
                .port = test_http.port,
                .method = method,
                .target = target,
                .json_body = json_body,
            };
            const text = try request_test.format(request_buffer);
            return board_test.serve(text);
        }

        fn serve(board_test: *Board, request_text: []const u8) !test_http.Answer {
            const reader = &board_test.store.readers[0];
            const answer_buffer = &board_test.answer_buffer;
            const changes = &board_test.changes;
            var site = test_http.site_none;
            site.search_limits = board_test.search_limits;
            return test_http.serve_on(&site, changes, reader, request_text, answer_buffer);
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
};

// A level: the top, and one under a ticket, with its trail and parent.
test "a level is read at the top and under a ticket" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");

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
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");

    const got = try board_test.get("/api/tickets/TL-2");
    try std.testing.expectEqual(200, got.status);
    try std.testing.expect(got.has_header("content-type: application/json"));
    try std.testing.expect(got.has_header("x-content-type-options: nosniff"));
    try std.testing.expect(!got.has_header_named("content-length"));
    try std.testing.expect(!got.has_header_named("transfer-encoding"));
    const expected = "{\"id\":\"TL-2\",\"name\":\"Form\",\"column\":\"backlog\"," ++
        "\"schedule\":null,\"parent\":\"TL-1\",\"description\":\"\",\"colour\":null," ++
        "\"trail\":[{\"id\":\"TL-1\",\"name\":\"Login\"}]}";
    try std.testing.expectEqualStrings(expected, got.body);
}

// A read has no body to continue to: "100-continue" gets no "100 Continue",
// and an expectation the server does not know is malformed.
test "a read that asks to continue is answered without it" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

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
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");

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
        .{ .target = "/api/levels/tl-1/columns/done?first=0", .status = 400, .body = "" },
        .{ .target = "/api/levels/tl-1/columns/done?first=2001", .status = 400, .body = "" },
        .{ .target = "/api/levels/tl-1/columns/done?first=1&after=1", .status = 400, .body = "" },
        .{ .target = "/api/levels/tl-1/columns/todo?first=5", .status = 422, .body = bad_id },
        .{ .target = "/api/levels/TL-9/columns/todo?first=5", .status = 404, .body = missing },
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
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    const ticket_count: u32 = 260;
    try board_test.add_ticket(null, "Parent");
    for (0..ticket_count) |_| try board_test.add_ticket(null, "Card");
    for (0..ticket_count) |_| try board_test.add_ticket(1, "Card");

    try expect_column_paged(board_test, "top", 1, ticket_count + 1);
    try expect_column_paged(board_test, "TL-1", ticket_count + 2, ticket_count);
}

// 260 tickets in one column, at the top and under a ticket: `first=n` gives
// the first n in order, for n of 1, inside a page, at a page's end, across
// pages and past the column's end. Its cursor is past the last card given:
// the page after it starts at the next ticket. Past the end, all come and
// `next` is null. At the ends of the level's page and the pages after it,
// the answer is the same text as those reads joined: every card's fields and
// the cursor, with its re-key count.
test "a column's first cards come in one read, with the cursor past them" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    const ticket_count: u32 = 260;
    try board_test.add_ticket(null, "Parent");
    for (0..ticket_count) |_| try board_test.add_ticket(null, "Card");
    for (0..ticket_count) |_| try board_test.add_ticket(1, "Card");

    const counts = [_]u32{ 1, 30, 50, 100, 150, 200, 250, 260, 261, 2000 };
    for (counts) |count| {
        try expect_column_first(board_test, &.{
            .parent = "top",
            .number_first = 1,
            .ticket_count = ticket_count + 1,
            .count = count,
        });
        try expect_column_first(board_test, &.{
            .parent = "TL-1",
            .number_first = ticket_count + 2,
            .ticket_count = ticket_count,
            .count = count,
        });
    }
    for ([_]u32{ 50, 150, 250 }) |count| {
        try expect_column_first_joined(board_test, count);
    }
}

// 2,001 tickets at the top: `first=2000`, the cap, gives the first 2,000 in
// order, with the cursor on the 2,000th, and the page after it starts at the
// 2,001st. So the route's loop reads to the cap and stops there.
test "a column's first cards stop at the cap" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    const cap = board.limits.column_first_card_count_max;
    for (0..cap + 1) |_| try board_test.add_ticket(null, "Card");
    try expect_column_first(board_test, &.{
        .parent = "top",
        .number_first = 1,
        .ticket_count = cap + 1,
        .count = cap,
    });
}

/// A column read of the first `count` cards of the backlog of the level
/// `parent`, which holds `ticket_count` tickets numbered from
/// `number_first`. Named, so the three counts cannot be swapped.
const ColumnFirstCase = struct {
    parent: []const u8,
    number_first: u32,
    ticket_count: u32,
    count: u32,
};

/// Reads the first cards `case` names, and checks them, and the page after
/// their cursor.
fn expect_column_first(board_test: *test_routes.Board, case: *const ColumnFirstCase) !void {
    var target_buffer: [256]u8 = undefined;
    const format = "/api/levels/{s}/columns/backlog?first={d}";
    const target = try std.fmt.bufPrint(&target_buffer, format, .{ case.parent, case.count });
    const got = try board_test.get(target);
    try std.testing.expectEqual(200, got.status);
    const got_json = try test_routes.parse(got.body);
    defer got_json.deinit();

    const cards = got_json.value.object.get("cards").?.array.items;
    try std.testing.expectEqual(@min(case.count, case.ticket_count), cards.len);
    const number_next = try expect_cards(cards, case.number_first);
    var next_buffer: [column_cursor.text_bytes_max]u8 = undefined;
    const next = try next_copy(got_json.value.object.get("next").?, &next_buffer) orelse {
        try std.testing.expect(case.count >= case.ticket_count);
        return;
    };
    try std.testing.expect(case.count < case.ticket_count);
    const after_format = "/api/levels/{s}/columns/backlog?after={s}";
    const after_target = try std.fmt.bufPrint(&target_buffer, after_format, .{
        case.parent,
        next,
    });
    const after = try board_test.get(after_target);
    try std.testing.expectEqual(200, after.status);
    const after_json = try test_routes.parse(after.body);
    defer after_json.deinit();

    const after_cards = after_json.value.object.get("cards").?.array.items;
    try std.testing.expect(after_cards.len >= 1);
    _ = try expect_cards(after_cards[0..1], number_next);
}

/// Checks that `first=count` on the top level's backlog is the same text as
/// the level's first page and the pages after it, read one by one up to
/// `count` cards, joined: `count` is the end of one of those pages.
fn expect_column_first_joined(board_test: *test_routes.Board, count: u32) !void {
    const allocator = std.testing.allocator;
    var joined: std.Io.Writer.Allocating = .init(allocator);
    defer joined.deinit();

    const level_answer = try board_test.get("/api/levels/top");
    const level_json = try test_routes.parse(level_answer.body);
    defer level_json.deinit();

    var page = level_json.value.object.get("columns").?.object.get("backlog").?.object;
    var page_cards = page.get("cards").?.array.items;
    var card_count: u32 = 0;
    var target_buffer: [256]u8 = undefined;
    var page_index: u32 = 0;
    var page_json: ?std.json.Parsed(std.json.Value) = null;
    defer if (page_json) |*parsed| parsed.deinit();
    while (true) : (page_index += 1) {
        try std.testing.expect(page_index < 10);
        for (page_cards) |card| {
            try joined.writer.writeAll(if (card_count == 0) "{\"cards\":[" else ",");
            try std.json.Stringify.value(card, answer.options, &joined.writer);
            card_count += 1;
        }
        if (card_count >= count) break;
        const next = page.get("next").?.string;
        const format = "/api/levels/top/columns/backlog?after={s}";
        const target = try std.fmt.bufPrint(&target_buffer, format, .{next});
        const got = try board_test.get(target);
        if (page_json) |*parsed| parsed.deinit();
        page_json = try test_routes.parse(got.body);
        page = page_json.?.value.object;
        page_cards = page.get("cards").?.array.items;
    }
    try std.testing.expectEqual(count, card_count);
    try joined.writer.writeAll("],\"next\":");
    try std.json.Stringify.value(page.get("next").?, answer.options, &joined.writer);
    try joined.writer.writeAll("}");

    const format = "/api/levels/top/columns/backlog?first={d}";
    const first = try board_test.get(try std.fmt.bufPrint(&target_buffer, format, .{count}));
    try std.testing.expectEqual(200, first.status);
    try std.testing.expectEqualStrings(joined.written(), first.body);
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
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    const top = "\"schedule\":null,\"parent\":null,\"description\":\"\",\"colour\":null}";
    const created = try board_test.send(.POST, "/api/tickets",
        \\{"name":" Login ","schedule":null,"parent":null}
    );
    try std.testing.expectEqual(201, created.status);
    try std.testing.expect(created.has_header("content-type: application/json"));
    const created_json = "{\"id\":\"TL-1\",\"name\":\"Login\",\"column\":\"backlog\"," ++ top;
    try std.testing.expectEqualStrings(created_json, created.body);

    const sub = try board_test.send(.POST, "/api/tickets",
        \\{"name":"Form","schedule":{"start":"2026-11-23","due":"2026-12-01"},"parent":"TL-1"}
    );
    try std.testing.expectEqual(201, sub.status);
    const sub_json = "{\"id\":\"TL-2\",\"name\":\"Form\",\"column\":\"backlog\"," ++
        "\"schedule\":{\"start\":\"2026-11-23\",\"due\":\"2026-12-01\"}," ++
        "\"parent\":\"TL-1\",\"description\":\"\",\"colour\":null}";
    try std.testing.expectEqualStrings(sub_json, sub.body);

    const renamed = try board_test.send(.PUT, "/api/tickets/TL-1/name",
        \\{"name":"Sign in"}
    );
    try std.testing.expectEqual(200, renamed.status);
    const renamed_json = "{\"id\":\"TL-1\",\"name\":\"Sign in\",\"column\":\"backlog\"," ++ top;
    try std.testing.expectEqualStrings(renamed_json, renamed.body);

    const cleared = try board_test.send(.PUT, "/api/tickets/TL-2/schedule",
        \\{"schedule":null}
    );
    try std.testing.expectEqual(200, cleared.status);
    try std.testing.expect(std.mem.indexOf(u8, cleared.body, "\"schedule\":null") != null);

    const described = try board_test.send(.PUT, "/api/tickets/TL-1/description",
        \\{"description":"Line\nnext"}
    );
    try std.testing.expectEqual(200, described.status);
    const description_json = "\"description\":\"Line\\nnext\"";
    try std.testing.expect(std.mem.indexOf(u8, described.body, description_json) != null);

    const moved = try board_test.send(.PUT, "/api/tickets/TL-1/place",
        \\{"column":"done","index":0}
    );
    try std.testing.expectEqual(200, moved.status);
    try std.testing.expect(std.mem.indexOf(u8, moved.body, "\"column\":\"done\"") != null);

    const removed = try board_test.send(.DELETE, "/api/tickets/TL-2", null);
    try std.testing.expectEqual(204, removed.status);
    try std.testing.expectEqualStrings("", removed.body);
    try std.testing.expect(!removed.has_header_named("content-length"));
    try std.testing.expect(removed.has_header("x-content-type-options: nosniff"));
    const gone = try board_test.get("/api/tickets/TL-2");
    try std.testing.expectEqual(404, gone.status);
}

// A `PUT` sends the wanted state, so sending it again changes nothing: the
// level reads the same before and after the second move.
test "a repeated PUT changes nothing" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(null, "Form");
    const place = "{\"column\":\"todo\",\"index\":0}";
    const second_moved = try board_test.send(.PUT, "/api/tickets/TL-2/place", place);
    try std.testing.expectEqual(200, second_moved.status);
    const first_moved = try board_test.send(.PUT, "/api/tickets/TL-1/place", place);
    try std.testing.expectEqual(200, first_moved.status);

    const before = try board_test.get("/api/levels/top");
    const before_body = try std.testing.allocator.dupe(u8, before.body);
    defer std.testing.allocator.free(before_body);

    const again = try board_test.send(.PUT, "/api/tickets/TL-1/place", place);
    try std.testing.expectEqual(200, again.status);
    const after = try board_test.get("/api/levels/top");
    try std.testing.expectEqualStrings(before_body, after.body);
}

/// One refused change: its method, target, body (or none), status and code
/// (empty for a malformed request).
const Refusal = struct { std.http.Method, []const u8, ?[]const u8, u16, []const u8 };

/// Sends each of `refusals` and checks its status and its `{ "code" }`.
fn expect_refusals(board_test: *test_routes.Board, refusals: []const Refusal) !void {
    for (refusals) |refusal| {
        const method, const target, const json, const status_expected, const code = refusal;
        const got = try board_test.send(method, target, json);
        std.testing.expectEqual(status_expected, got.status) catch |cause| {
            std.debug.print("case: {t} {s} {?s}\n", .{ method, target, json });
            return cause;
        };
        try std.testing.expect(got.has_header("x-content-type-options: nosniff"));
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
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const blank = "{\"name\":\" \"}";
    const long_name: [board.limits.name_chars_max + 1]u8 = @splat('a');
    const too_long = "{\"name\":\"" ++ long_name ++ "\"}";
    try expect_refusals(board_test, &.{
        .{ .PUT, "/api/tickets/tl-1/name", "{\"name\":7}", 400, "" },
        .{ .PUT, "/api/tickets/tl-1/name?x=1", "{\"name\":\"A\"}", 400, "" },
        .{ .PUT, "/api/tickets/tl-1/name", blank, 422, "invalid_id" },
        .{ .PUT, "/api/tickets/TL-9/name", blank, 404, "not_found" },
        .{ .PUT, "/api/tickets/TL-1/name", blank, 422, "blank" },
        .{ .PUT, "/api/tickets/TL-1/name", too_long, 422, "too_long" },
    });
}

// A create: a bad parent ID, a missing parent, the schedule, then the limits
// (the depth by a chain of 32, the board's count set by SQL).
test "a create refuses in the error order" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Top");
    for (1..board.limits.depth_max) |parent| try board_test.add_ticket(@intCast(parent), "Deeper");
    const bad_dates = "\"schedule\":{\"start\":\"2026-02-30\",\"due\":\"2026-03-01\"}";
    const name_only = "{\"name\":\"A\",\"schedule\":null,\"parent\":";
    // A blank name under a missing parent: the parent is found missing first.
    const blank_under_missing = "{\"name\":\"\",\"schedule\":null,\"parent\":\"TL-99\"}";
    const bad_schedule = "{\"name\":\"A\",\"parent\":null," ++ bad_dates ++ "}";
    try expect_refusals(board_test, &.{
        .{ .POST, "/api/tickets", name_only ++ "\"x\"}", 422, "invalid_id" },
        .{ .POST, "/api/tickets", blank_under_missing, 404, "not_found" },
        .{ .POST, "/api/tickets", bad_schedule, 422, "bad_schedule" },
        .{ .POST, "/api/tickets", name_only ++ "\"TL-32\"}", 422, "depth_limit" },
    });
    // The count and the last number are set together, as with no removals:
    // more tickets than numbers given would be a damaged file.
    try board_test.store.writer.database.exec(
        "UPDATE totals SET tickets = 1000000; " ++
            "UPDATE sqlite_sequence SET seq = 1000000 WHERE name = 'ticket'",
    );
    try expect_refusals(board_test, &.{
        .{ .POST, "/api/tickets", name_only ++ "null}", 422, "ticket_limit" },
    });
}

// A schedule and a description: a missing ticket before their rules.
test "a schedule and a description refuse in the error order" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const backwards = "{\"schedule\":{\"start\":\"2026-12-02\",\"due\":\"2026-12-01\"}}";
    const long_text: [board.limits.description_chars_max + 1]u8 = @splat('a');
    const too_long = "{\"description\":\"" ++ long_text ++ "\"}";
    try expect_refusals(board_test, &.{
        .{ .PUT, "/api/tickets/TL-9/schedule", backwards, 404, "not_found" },
        .{ .PUT, "/api/tickets/TL-1/schedule", backwards, 422, "bad_schedule" },
        .{ .PUT, "/api/tickets/TL-9/description", too_long, 404, "not_found" },
        .{ .PUT, "/api/tickets/TL-1/description", too_long, 422, "too_long" },
    });
}

// A colour is set, changed and cleared; the ticket and its card give it.
test "a colour is set, changed and cleared, and the reads give it" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const red = try board_test.send(.PUT, "/api/tickets/TL-1/colour", "{\"colour\":\"red\"}");
    try std.testing.expectEqual(200, red.status);
    const red_json = "{\"id\":\"TL-1\",\"name\":\"Login\",\"column\":\"backlog\"," ++
        "\"schedule\":null,\"parent\":null,\"description\":\"\",\"colour\":\"red\"}";
    try std.testing.expectEqualStrings(red_json, red.body);
    const blue = try board_test.send(.PUT, "/api/tickets/TL-1/colour", "{\"colour\":\"blue\"}");
    try std.testing.expectEqual(200, blue.status);
    const read = try board_test.get("/api/tickets/TL-1");
    try std.testing.expect(std.mem.indexOf(u8, read.body, "\"colour\":\"blue\"") != null);
    const level_read = try board_test.get("/api/levels/top");
    try std.testing.expect(std.mem.indexOf(u8, level_read.body, "\"colour\":\"blue\"") != null);
    const cleared = try board_test.send(.PUT, "/api/tickets/TL-1/colour", "{\"colour\":null}");
    try std.testing.expectEqual(200, cleared.status);
    try std.testing.expect(std.mem.indexOf(u8, cleared.body, "\"colour\":null") != null);
}

// A colour: a malformed body or query, then a bad ID, then a missing ticket,
// then a name that is no colour.
test "a colour refuses in the error order" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const grey = "{\"colour\":\"grey\"}";
    try expect_refusals(board_test, &.{
        .{ .PUT, "/api/tickets/tl-1/colour", "{\"colour\":3}", 400, "" },
        .{ .PUT, "/api/tickets/tl-1/colour", "{}", 400, "" },
        .{ .PUT, "/api/tickets/tl-1/colour?x=1", grey, 400, "" },
        .{ .PUT, "/api/tickets/tl-1/colour", grey, 422, "invalid_id" },
        .{ .PUT, "/api/tickets/TL-9/colour", grey, 404, "not_found" },
        .{ .PUT, "/api/tickets/TL-1/colour", grey, 422, "bad_colour" },
        .{ .PUT, "/api/tickets/TL-1/colour", "{\"colour\":\"Red\"}", 422, "bad_colour" },
    });
}

// A search answers with each result's ticket, stage and match, as types.ts's
// SearchPage: a name match marked in the name, a description or comment match
// in its snippet, a comment's with its ID and time.
test "a search answers with its results, best first" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(null, "Form");
    var ticket: store.Ticket = undefined;
    const now = &store.testing.now;
    try store.tickets.set_description(&board_test.store, 2, "The login form.", now, &ticket);
    try board_test.add_ticket(null, "Page");
    var comment: store.Comment = undefined;
    try store.comments.add(&board_test.store, 3, "Login fails.", now, &comment);

    const found = try board_test.get("/api/search?q=login");
    try std.testing.expectEqual(200, found.status);
    const expected = "{\"results\":[" ++
        "{\"ticketId\":\"TL-1\",\"ticketName\":\"Login\",\"column\":\"backlog\"," ++
        "\"match\":{\"in\":\"name\",\"marks\":[[0,5]]}}," ++
        "{\"ticketId\":\"TL-2\",\"ticketName\":\"Form\",\"column\":\"backlog\"," ++
        "\"match\":{\"in\":\"description\",\"text\":\"The login form.\"," ++
        "\"marks\":[[4,9]]}}," ++
        "{\"ticketId\":\"TL-3\",\"ticketName\":\"Page\",\"column\":\"backlog\"," ++
        "\"match\":{\"in\":\"comment\",\"text\":\"Login fails.\",\"marks\":[[0,5]]," ++
        "\"commentId\":\"C-1\",\"at\":\"2026-11-23T10:00:00.000Z\"}}]," ++
        "\"capped\":false}";
    try std.testing.expectEqualStrings(expected, found.body);
    const by_id = try board_test.get("/api/search?q=TL-2");
    const id_match = "\"match\":{\"in\":\"id\",\"marks\":[[0,4]]}";
    try std.testing.expect(std.mem.indexOf(u8, by_id.body, id_match) != null);
}

// Rule 9: the two tickets' rows are read once in each pass, 4 rows in all,
// so a cap of 4 reads them all and a cap of 3 stops the search, with the same
// results.
test "a search says when it stopped at its cap" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(null, "Login");
    const login = "\"ticketName\":\"Login\",\"column\":\"backlog\"," ++
        "\"match\":{\"in\":\"name\",\"marks\":[[0,5]]}}";
    const results = "{\"results\":[{\"ticketId\":\"TL-2\"," ++ login ++
        ",{\"ticketId\":\"TL-1\"," ++ login ++ "]";
    board_test.search_limits.row_count_max = 4;
    const whole = try board_test.get("/api/search?q=login");
    try std.testing.expectEqual(200, whole.status);
    try std.testing.expectEqualStrings(results ++ ",\"capped\":false}", whole.body);
    board_test.search_limits.row_count_max = 3;
    const capped = try board_test.get("/api/search?q=login");
    try std.testing.expectEqual(200, capped.status);
    try std.testing.expectEqualStrings(results ++ ",\"capped\":true}", capped.body);
}

// Rule 10: with a time limit of 0 ms the search stops at its progress
// handler's first look, which the 1,000 comment rows "comment q" reads make
// sure of. The answer says it stopped.
test "a search says when it stopped at its time limit" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Report");
    var comment: store.Comment = undefined;
    const now = &store.testing.now;
    for (0..1000) |_| try store.comments.add(&board_test.store, 1, "A comment", now, &comment);
    board_test.search_limits.ms_max = 0;
    const stopped = try board_test.get("/api/search?q=comment%20q");
    try std.testing.expectEqual(200, stopped.status);
    try std.testing.expectEqualStrings("{\"results\":[],\"capped\":true}", stopped.body);
}

// A search's query: an empty one or 2 characters give no results, spaces
// around it are trimmed, 100 are read (as 4-byte characters,
// percent-encoded, the longest search's target), 101 are too long; a missing query,
// another name, text that is not UTF-8, or bad percent-encoding (before the
// length) is malformed.
test "a search reads its query to the limits and refuses past them" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const short = try board_test.get("/api/search?q=lo");
    try std.testing.expectEqual(200, short.status);
    try std.testing.expectEqualStrings("{\"results\":[],\"capped\":false}", short.body);
    const empty = try board_test.get("/api/search?q=");
    try std.testing.expectEqual(200, empty.status);
    try std.testing.expectEqualStrings("{\"results\":[],\"capped\":false}", empty.body);
    const padded = try board_test.get("/api/search?q=%20%20login%09");
    try std.testing.expectEqual(200, padded.status);
    try std.testing.expect(std.mem.indexOf(u8, padded.body, "\"ticketId\":\"TL-1\"") != null);
    const emoji = "%F0%9F%99%82";
    const longest = "/api/search?q=" ++ comptime store.testing.repeated(emoji, 100);
    const read = try board_test.send(.GET, longest, null);
    try std.testing.expectEqual(200, read.status);
    try std.testing.expectEqualStrings("{\"results\":[],\"capped\":false}", read.body);
    const too_long = "/api/search?q=" ++ comptime store.testing.repeated("a", 101);
    try expect_refusals(board_test, &.{
        .{ .GET, too_long, null, 422, "too_long" },
        .{ .GET, "/api/search", null, 400, "" },
        .{ .GET, "/api/search?x=login", null, 400, "" },
        .{ .GET, "/api/search?q=%FF%FE%FD", null, 400, "" },
        .{ .GET, too_long ++ "%G", null, 400, "" },
    });
}

// A place: a malformed index, then a bad ID, then a missing ticket, then an
// index past the column (one the store cannot hold too).
test "a move refuses in the error order" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const done_at = "{\"column\":\"done\",\"index\":";
    try expect_refusals(board_test, &.{
        .{ .PUT, "/api/tickets/tl-1/place", done_at ++ "1.5}", 400, "" },
        .{ .PUT, "/api/tickets/tl-1/place", done_at ++ "-1}", 422, "invalid_id" },
        .{ .PUT, "/api/tickets/TL-9/place", done_at ++ "-1}", 404, "not_found" },
        .{ .PUT, "/api/tickets/TL-1/place", done_at ++ "-1}", 422, "bad_position" },
        .{ .PUT, "/api/tickets/TL-1/place", done_at ++ "9007199254740991}", 422, "bad_position" },
        .{ .PUT, "/api/tickets/TL-1/place", done_at ++ "1}", 422, "bad_position" },
    });
}

// A removal: a query, a bad ID, a missing ticket, then one with sub-tickets.
test "a removal refuses in the error order" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");
    try expect_refusals(board_test, &.{
        .{ .DELETE, "/api/tickets/tl-1?x=1", null, 400, "" },
        .{ .DELETE, "/api/tickets/C-1", null, 422, "invalid_id" },
        .{ .DELETE, "/api/tickets/TL-9", null, 404, "not_found" },
        .{ .DELETE, "/api/tickets/TL-1", null, 409, "has_sub_tickets" },
    });
}

// `std.json` alone reads an array of numbers as a string's bytes, so
// `{"name":[65]}` would rename a ticket to "A".
test "a text field sent as an array of numbers is malformed and changes nothing" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    const created = try board_test.send(.POST, "/api/tickets",
        \\{"name":"Login","schedule":null,"parent":null}
    );
    try std.testing.expectEqual(201, created.status);
    const ticket_before = try board_test.get("/api/tickets/TL-1");
    try std.testing.expectEqual(200, ticket_before.status);
    var ticket_json: [256]u8 = undefined;
    try std.testing.expect(ticket_before.body.len <= ticket_json.len);
    const ticket_json_before = ticket_json[0..ticket_before.body.len];
    @memcpy(ticket_json_before, ticket_before.body);

    const top = "/api/tickets";
    const dates = "{\"start\":[50],\"due\":\"2026-12-01\"}";
    try expect_refusals(board_test, &.{
        .{ .POST, top, "{\"name\":[65],\"schedule\":null,\"parent\":null}", 400, "" },
        .{ .POST, top, "{\"name\":\"Form\",\"schedule\":null,\"parent\":[84,76,45,49]}", 400, "" },
        .{ .POST, top, "{\"name\":\"A\",\"schedule\":" ++ dates ++ ",\"parent\":null}", 400, "" },
        .{ .PUT, "/api/tickets/TL-1/name", "{\"name\":[65]}", 400, "" },
        .{
            .PUT,
            "/api/tickets/TL-1/schedule",
            "{\"schedule\":{\"start\":\"2026-11-23\",\"due\":[50]}}",
            400,
            "",
        },
        .{ .PUT, "/api/tickets/TL-1/description", "{\"description\":[65]}", 400, "" },
        .{ .POST, "/api/tickets/TL-1/comments", "{\"text\":[65]}", 400, "" },
    });

    const ticket_after = try board_test.get("/api/tickets/TL-1");
    try std.testing.expectEqual(200, ticket_after.status);
    try std.testing.expectEqualStrings(ticket_json_before, ticket_after.body);
    const top_level = try board_test.get("/api/levels/top");
    const backlog_one = "\"backlog\":{\"count\":1,";
    try std.testing.expect(std.mem.indexOf(u8, top_level.body, backlog_one) != null);
    const comments = try board_test.get("/api/tickets/TL-1/comments");
    try std.testing.expectEqualStrings("{\"comments\":[],\"next\":null}", comments.body);
}

// A comment added, read back on its ticket and on the ticket above it, then
// removed: 201 with the comment, then 204.
test "a comment is added, listed up its trail, and removed" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");
    const text = "{\"text\":\" Looks good \"}";
    const added = try board_test.send(.POST, "/api/tickets/TL-2/comments", text);
    try std.testing.expectEqual(201, added.status);
    try std.testing.expect(added.has_header("content-type: application/json"));
    const comment_json = "{\"id\":\"C-1\",\"ticketId\":\"TL-2\",\"text\":\"Looks good\"," ++
        "\"at\":\"2026-11-23T10:00:00.000Z\"}";
    try std.testing.expectEqualStrings(comment_json, added.body);

    // A page names the comment's own ticket, here the sub-ticket, also when
    // it is read on the ticket above it.
    const page_comment_json = "{\"id\":\"C-1\",\"ticketId\":\"TL-2\",\"ticketName\":\"Form\"," ++
        "\"text\":\"Looks good\",\"at\":\"2026-11-23T10:00:00.000Z\"}";
    const page_json = "{\"comments\":[" ++ page_comment_json ++ "],\"next\":null}";
    const on_ticket = try board_test.get("/api/tickets/TL-2/comments");
    try std.testing.expectEqual(200, on_ticket.status);
    try std.testing.expectEqualStrings(page_json, on_ticket.body);
    const above = try board_test.get("/api/tickets/TL-1/comments");
    try std.testing.expectEqualStrings(page_json, above.body);

    const removed = try board_test.send(.DELETE, "/api/comments/C-1", null);
    try std.testing.expectEqual(204, removed.status);
    try std.testing.expectEqualStrings("", removed.body);
    const empty = try board_test.get("/api/tickets/TL-1/comments");
    try std.testing.expectEqualStrings("{\"comments\":[],\"next\":null}", empty.body);
}

// 120 comments read newest first, 50 at a time (pages of 50, 50 and 20),
// each page before the last one's `next`, give every comment once, in order.
test "a ticket's comments are paged to their end" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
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
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const blank = "{\"text\":\" \"}";
    const long_text: [board.limits.comment_chars_max + 1]u8 = @splat('a');
    const too_long = "{\"text\":\"" ++ long_text ++ "\"}";
    try expect_refusals(board_test, &.{
        .{ .GET, "/api/tickets/tl-1/comments?before=C-0", null, 400, "" },
        .{ .GET, "/api/tickets/tl-1/comments?before=TL-1", null, 400, "" },
        .{ .GET, "/api/tickets/tl-1/comments?after=C-1", null, 400, "" },
        .{ .GET, "/api/tickets/tl-1/comments", null, 422, "invalid_id" },
        .{ .GET, "/api/tickets/TL-9/comments?before=C-1", null, 404, "not_found" },
        .{ .POST, "/api/tickets/tl-1/comments?before=C-1", blank, 400, "" },
        .{ .POST, "/api/tickets/tl-1/comments", "{\"text\":1}", 400, "" },
        .{ .POST, "/api/tickets/tl-1/comments", blank, 422, "invalid_id" },
        .{ .POST, "/api/tickets/TL-9/comments", blank, 404, "not_found" },
        .{ .POST, "/api/tickets/TL-1/comments", blank, 422, "blank" },
        .{ .POST, "/api/tickets/TL-1/comments", too_long, 422, "too_long" },
        .{ .DELETE, "/api/comments/c-1?x=1", null, 400, "" },
        .{ .DELETE, "/api/comments/TL-1", null, 422, "invalid_id" },
        .{ .DELETE, "/api/comments/C-9", null, 404, "not_found" },
    });
    // The board full of comments, set by SQL with the last number to match,
    // after one comment so the comment sequence has its row.
    const added = try board_test.send(.POST, "/api/tickets/TL-1/comments", "{\"text\":\"A\"}");
    try std.testing.expectEqual(201, added.status);
    try board_test.store.writer.database.exec(
        "UPDATE totals SET comments = 10000000; " ++
            "UPDATE sqlite_sequence SET seq = 10000000 WHERE name = 'comment'",
    );
    try expect_refusals(board_test, &.{
        .{ .POST, "/api/tickets/TL-1/comments", "{\"text\":\"A\"}", 422, "comment_limit" },
    });
}

// A decision asked on TL-2 and one an agent records there each answer `201`
// with the decision, as the store keeps it: trimmed, numbered, and its
// ticket's name.
test "a decision is asked and one recorded, each answering with the decision" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");
    const options = "[{\"label\":\" Here\",\"cost\":\"Slow.\",\"recommended\":false}," ++
        "{\"label\":\"There\",\"cost\":\"Costs more.\",\"recommended\":true}]";
    const option_json = "\"options\":[" ++
        "{\"label\":\"Here\",\"cost\":\"Slow.\",\"recommended\":false}," ++
        "{\"label\":\"There\",\"cost\":\"Costs more.\",\"recommended\":true}]";
    const ask = "{\"question\":\"Where? \",\"options\":" ++ options ++
        ",\"askedBy\":\"work-server\"}";
    const asked = try board_test.send(.POST, "/api/tickets/TL-2/decisions", ask);
    try std.testing.expectEqual(201, asked.status);
    try std.testing.expect(asked.has_header("content-type: application/json"));
    const asked_json = "{\"id\":\"D-1\",\"ticketId\":\"TL-2\",\"ticketName\":\"Form\"," ++
        "\"question\":\"Where?\"," ++ option_json ++ ",\"askedBy\":\"work-server\"," ++
        "\"askedAt\":\"2026-11-23T10:00:00.000Z\",\"state\":{\"open\":true}}";
    try std.testing.expectEqualStrings(asked_json, asked.body);

    const record = "{\"question\":\"How?\",\"options\":" ++ options ++
        ",\"agent\":\"work-kanban\",\"answer\":{\"other\":\" Wait \"},\"note\":\"Why\"}";
    const recorded = try board_test.send(.POST, "/api/tickets/TL-2/decisions/recorded", record);
    try std.testing.expectEqual(201, recorded.status);
    const recorded_json = "{\"id\":\"D-2\",\"ticketId\":\"TL-2\",\"ticketName\":\"Form\"," ++
        "\"question\":\"How?\"," ++ option_json ++ ",\"askedBy\":\"work-kanban\"," ++
        "\"askedAt\":\"2026-11-23T10:00:00.000Z\",\"state\":{\"open\":false," ++
        "\"answer\":{\"other\":\"Wait\"},\"decidedBy\":{\"agent\":\"work-kanban\"}," ++
        "\"decidedAt\":\"2026-11-23T10:00:00.000Z\",\"note\":\"Why\"}}";
    try std.testing.expectEqualStrings(recorded_json, recorded.body);
}

// A decision asked on the board and one an agent records there each answer
// `201` with the decision, with a null ticket and ticket name; each reads back
// by its ID and at the top level. Another method or path under
// `/api/decisions` is malformed, and the texts and options are refused as on
// a ticket.
test "a decision is asked and one recorded on the board, each with no ticket" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const options = "[{\"label\":\"Here\",\"cost\":\"Slow.\",\"recommended\":true}," ++
        "{\"label\":\"There\",\"cost\":\"Costs more.\",\"recommended\":false}]";
    const ask = "{\"question\":\"Where?\",\"options\":" ++ options ++ ",\"askedBy\":\"a\"}";
    const asked = try board_test.send(.POST, "/api/decisions", ask);
    try std.testing.expectEqual(201, asked.status);
    const head = "{\"id\":\"D-1\",\"ticketId\":null,\"ticketName\":null,\"question\":\"Where?\",";
    try std.testing.expect(std.mem.startsWith(u8, asked.body, head));
    const read = try board_test.send(.GET, "/api/decisions/D-1", null);
    try std.testing.expectEqual(200, read.status);
    try std.testing.expect(std.mem.startsWith(u8, read.body, head));
    const top_open = try board_test.send(.GET, "/api/levels/top/decisions/open", null);
    try std.testing.expectEqual(200, top_open.status);
    try std.testing.expect(std.mem.startsWith(u8, top_open.body, "{\"decisions\":[" ++ head));

    const record = "{\"question\":\"How?\",\"options\":" ++ options ++
        ",\"agent\":\"b\",\"answer\":{\"option\":0},\"note\":\"\"}";
    const recorded = try board_test.send(.POST, "/api/decisions/recorded", record);
    try std.testing.expectEqual(201, recorded.status);
    const recorded_head = "{\"id\":\"D-2\",\"ticketId\":null,\"ticketName\":null,";
    try std.testing.expect(std.mem.startsWith(u8, recorded.body, recorded_head));
    const top = try board_test.send(.GET, "/api/levels/top/decisions/decided", null);
    try std.testing.expectEqual(200, top.status);
    try std.testing.expect(std.mem.startsWith(u8, top.body, "{\"decisions\":[" ++ recorded_head));
    // Neither is on TL-1, the board's one ticket, in either state.
    for ([_][]const u8{ "open", "decided" }) |state| {
        var target_buffer: [64]u8 = undefined;
        const target = try std.fmt.bufPrint(&target_buffer, "/api/levels/TL-1/decisions/{s}", .{
            state,
        });
        const under = try board_test.send(.GET, target, null);
        try std.testing.expectEqual(200, under.status);
        try std.testing.expect(std.mem.startsWith(u8, under.body, "{\"decisions\":[],"));
    }

    const one = "[{\"label\":\"A\",\"cost\":\"C\",\"recommended\":true}]";
    try expect_refusals(board_test, &.{
        .{ .POST, "/api/decisions?x=1", ask, 400, "" },
        .{ .GET, "/api/decisions", null, 400, "" },
        .{ .PUT, "/api/decisions", ask, 400, "" },
        .{ .POST, "/api/decisions/D-1", ask, 400, "" },
        .{ .POST, "/api/decisions/recorded/more", record, 400, "" },
        .{ .POST, "/api/decisions", "{\"question\":\" \",\"options\":" ++ options ++
            ",\"askedBy\":\"a\"}", 422, "blank" },
        .{ .POST, "/api/decisions", "{\"question\":\"Q\",\"options\":" ++ one ++
            ",\"askedBy\":\"a\"}", 422, "bad_options" },
        .{ .POST, "/api/decisions/recorded", "{\"question\":\"Q\",\"options\":" ++ options ++
            ",\"agent\":\"b\",\"answer\":{\"option\":2},\"note\":\"\"}", 422, "bad_answer" },
    });
}

// The order on an ask and a record: a malformed body or query, then a bad
// ID, then a missing ticket, then the texts, the options and the answer, then
// the limit.
test "the ask and record routes refuse in the error order" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const two = "[{\"label\":\"A\",\"cost\":\"C\",\"recommended\":true}," ++
        "{\"label\":\"B\",\"cost\":\"C\",\"recommended\":false}]";
    const one = "[{\"label\":\"A\",\"cost\":\"C\",\"recommended\":true}]";
    const blank = "{\"question\":\" \",\"options\":" ++ one ++ ",\"askedBy\":\"a\"}";
    const ask = "{\"question\":\"Q\",\"options\":" ++ two ++ ",\"askedBy\":\"a\"}";
    const record_head = "{\"question\":\"Q\",\"options\":" ++ two ++ ",\"agent\":\"a\",\"answer\":";
    // A label sent as an array of numbers, and an answer with both fields:
    // each malformed.
    const label_numbers = "{\"question\":\"Q\",\"options\":[{\"label\":[65]," ++
        "\"cost\":\"C\",\"recommended\":true}],\"askedBy\":\"a\"}";
    const two_answers = record_head ++ "{\"option\":1,\"other\":\"x\"},\"note\":\"\"}";
    try expect_refusals(board_test, &.{
        .{ .POST, "/api/tickets/TL-1/decisions?x=1", ask, 400, "" },
        .{ .POST, "/api/tickets/TL-1/decisions", "{\"question\":\"Q\"}", 400, "" },
        .{ .POST, "/api/tickets/TL-1/decisions", label_numbers, 400, "" },
        .{ .GET, "/api/tickets/TL-1/decisions/recorded", null, 400, "" },
        .{ .POST, "/api/tickets/TL-1/decisions/other", ask, 400, "" },
        .{ .POST, "/api/tickets/tl-1/decisions", blank, 422, "invalid_id" },
        .{ .POST, "/api/tickets/TL-9/decisions", blank, 404, "not_found" },
        .{ .POST, "/api/tickets/TL-1/decisions", blank, 422, "blank" },
        .{ .POST, "/api/tickets/TL-1/decisions", "{\"question\":\"Q\",\"options\":" ++ one ++
            ",\"askedBy\":\"a\"}", 422, "bad_options" },
        .{ .POST, "/api/tickets/TL-1/decisions/recorded", two_answers, 400, "" },
        .{ .POST, "/api/tickets/TL-1/decisions/recorded", record_head ++ "{\"option\":2}," ++
            "\"note\":\"\"}", 422, "bad_answer" },
        .{ .POST, "/api/tickets/TL-1/decisions/recorded", record_head ++ "{\"option\":-1}," ++
            "\"note\":\"\"}", 422, "bad_answer" },
        .{ .POST, "/api/tickets/TL-1/decisions/recorded", record_head ++ "{\"other\":\" \"}," ++
            "\"note\":\"\"}", 422, "blank" },
    });
    // The board full of decisions, set by SQL with the last number to match,
    // after one decision so the decision sequence has its row.
    const asked = try board_test.send(.POST, "/api/tickets/TL-1/decisions", ask);
    try std.testing.expectEqual(201, asked.status);
    try board_test.store.writer.database.exec(
        "UPDATE decision_total SET count = 1000000 WHERE ticket = 0 AND open = 1; " ++
            "UPDATE sqlite_sequence SET seq = 1000000 WHERE name = 'decision'",
    );
    try expect_refusals(board_test, &.{
        .{ .POST, "/api/tickets/TL-1/decisions", ask, 422, "decision_limit" },
    });
}

// Options with escapes, as many as fit a full body, once crashed the parse
// buffer. More than `body.Options.count_max` is malformed; that many, each
// with its texts kept, is the store's `bad_options`.
test "a body of many escaped options is malformed past the most, and bad_options within it" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const option = "{\"label\":\"\\n\",\"cost\":\"\",\"recommended\":true}";
    const options_full = comptime many: {
        @setEvalBranchQuota(100_000);
        var json: []const u8 = "";
        const count = (limits.body_bytes_max - 64) / (option.len + 1);
        for (0..count) |index| {
            if (index >= 1) json = json ++ ",";
            json = json ++ option;
        }
        break :many json;
    };
    const full = "{\"question\":\"Q\",\"options\":[" ++ options_full ++ "],\"askedBy\":\"a\"}";
    comptime std.debug.assert(full.len <= limits.body_bytes_max);
    const most_options = comptime most: {
        var json: []const u8 = "";
        for (0..body.Options.count_max) |index| {
            if (index >= 1) json = json ++ ",";
            const recommended = if (index == 0) "true" else "false";
            json = json ++ "{\"label\":\"\\nL" ++ std.fmt.comptimePrint("{d}", .{index}) ++
                "\",\"cost\":\"C\",\"recommended\":" ++ recommended ++ "}";
        }
        break :most json;
    };
    const most = "{\"question\":\"Q\",\"options\":[" ++ most_options ++ "],\"askedBy\":\"a\"}";
    try expect_refusals(board_test, &.{
        .{ .POST, "/api/tickets/TL-1/decisions", full, 400, "" },
        .{ .POST, "/api/tickets/TL-1/decisions", most, 422, "bad_options" },
    });
}

// 25 decisions on TL-2 under TL-1, the last decided. Each list reads its
// state a page at a time, with the scope's counts; a decision reads by its ID.
test "decisions are listed a page at a time on a level and the top, and read by ID" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try board_test.add_ticket(1, "Form");
    const ask = "{\"question\":\"Q\",\"options\":[{\"label\":\"A\",\"cost\":\"C\"," ++
        "\"recommended\":true},{\"label\":\"B\",\"cost\":\"C\",\"recommended\":false}]," ++
        "\"askedBy\":\"a\"}";
    for (0..25) |_| {
        const asked = try board_test.send(.POST, "/api/tickets/TL-2/decisions", ask);
        try std.testing.expectEqual(201, asked.status);
    }
    var decision: store.Decision = undefined;
    const first_option: board.decision.Answer = .{ .option_index = 0 };
    const now = &store.testing.now;
    try store.decisions.decide(&board_test.store, 25, &first_option, now, &decision);

    const first = try board_test.get("/api/levels/TL-1/decisions/open");
    try std.testing.expectEqual(200, first.status);
    const page_decision_count = board.limits.decision_page_decision_count;
    const next_text = std.fmt.comptimePrint("\"next\":\"D-{d}\"", .{page_decision_count});
    try std.testing.expect(std.mem.indexOf(u8, first.body, next_text) != null);
    const counts = ",\"counts\":{\"open\":24,\"decided\":1}}";
    try std.testing.expect(std.mem.endsWith(u8, first.body, counts));
    const rest_format = "/api/levels/TL-1/decisions/open?after=D-{d}";
    const rest_target = std.fmt.comptimePrint(rest_format, .{page_decision_count});
    const rest = try board_test.get(rest_target);
    try std.testing.expect(std.mem.indexOf(u8, rest.body, "\"next\":null") != null);
    try std.testing.expect(std.mem.indexOf(u8, rest.body, "\"id\":\"D-24\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, rest.body, "\"id\":\"D-25\"") == null);
    const decided = try board_test.get("/api/levels/top/decisions/decided");
    const decided_start = "{\"decisions\":[{\"id\":\"D-25\",";
    try std.testing.expect(std.mem.startsWith(u8, decided.body, decided_start));

    const one = try board_test.get("/api/decisions/D-1");
    try std.testing.expectEqual(200, one.status);
    const one_start = "{\"id\":\"D-1\",\"ticketId\":\"TL-2\",";
    try std.testing.expect(std.mem.startsWith(u8, one.body, one_start));
}

test "the decision reads refuse in the error order" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    try expect_refusals(board_test, &.{
        .{ .GET, "/api/levels/tl-1/decisions/open?after=D-0", null, 400, "" },
        .{ .GET, "/api/levels/tl-1/decisions/open?after=TL-1", null, 400, "" },
        .{ .GET, "/api/levels/tl-1/decisions/open?before=D-1", null, 400, "" },
        .{ .GET, "/api/levels/tl-1/decisions/other", null, 400, "" },
        .{ .POST, "/api/levels/tl-1/decisions/open", null, 400, "" },
        .{ .GET, "/api/levels/tl-1/decisions/open", null, 422, "invalid_id" },
        .{ .GET, "/api/levels/TL-9/decisions/decided?after=D-1", null, 404, "not_found" },
        .{ .GET, "/api/decisions/d-1?x=1", null, 400, "" },
        .{ .GET, "/api/decisions/d-1/answer", null, 400, "" },
        .{ .GET, "/api/decisions/d-1", null, 422, "invalid_id" },
        .{ .GET, "/api/decisions/D-1", null, 404, "not_found" },
    });
}

/// A question with two options, the second recommended, for the decide and
/// reopen route tests.
const test_ask_body = "{\"question\":\"Q\",\"options\":[{\"label\":\"A\",\"cost\":\"C\"," ++
    "\"recommended\":false},{\"label\":\"B\",\"cost\":\"C\",\"recommended\":true}]," ++
    "\"askedBy\":\"a\"}";

// D-1 is asked, decided by an option, decided again with the same answer
// (`200`, no change), refused another (`409 already_decided`), reopened, then
// reopened again with no change, and decided by an "Other" answer.
test "a decision is decided, reopened and decided again over its answer route" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    const asked = try board_test.send(.POST, "/api/tickets/TL-1/decisions", test_ask_body);
    try std.testing.expectEqual(201, asked.status);

    const by_option = "{\"answer\":{\"option\":1}}";
    const decided = try board_test.send(.PUT, "/api/decisions/D-1/answer", by_option);
    try std.testing.expectEqual(200, decided.status);
    const decided_state = "\"state\":{\"open\":false,\"answer\":{\"option\":1}," ++
        "\"decidedBy\":{\"operator\":true},\"decidedAt\":\"2026-11-23T10:00:00.000Z\"," ++
        "\"note\":\"\"}}";
    try std.testing.expect(std.mem.endsWith(u8, decided.body, decided_state));
    const again = try board_test.send(.PUT, "/api/decisions/D-1/answer", by_option);
    try std.testing.expectEqual(200, again.status);
    try std.testing.expectEqualStrings(decided.body, again.body);
    const other_option = "{\"answer\":{\"option\":0}}";
    try expect_refusals(board_test, &.{
        .{ .PUT, "/api/decisions/D-1/answer", other_option, 409, "already_decided" },
    });

    const reopened = try board_test.send(.DELETE, "/api/decisions/D-1/answer", null);
    try std.testing.expectEqual(200, reopened.status);
    try std.testing.expect(std.mem.endsWith(u8, reopened.body, "\"state\":{\"open\":true}}"));
    const reopened_again = try board_test.send(.DELETE, "/api/decisions/D-1/answer", null);
    try std.testing.expectEqual(200, reopened_again.status);
    try std.testing.expectEqualStrings(reopened.body, reopened_again.body);

    const by_other = "{\"answer\":{\"other\":\" Wait \"}}";
    const other = try board_test.send(.PUT, "/api/decisions/D-1/answer", by_other);
    try std.testing.expectEqual(200, other.status);
    const other_answer = "\"answer\":{\"other\":\"Wait\"}";
    try std.testing.expect(std.mem.indexOf(u8, other.body, other_answer) != null);
}

// The order on a decide: a malformed body or query, then a bad ID, then a
// missing decision, then the "Other" text, the answer, then its state.
test "the decide and reopen routes refuse in the error order" {
    const board_test = try test_routes.Board.create();
    defer board_test.destroy();

    try board_test.add_ticket(null, "Login");
    for (0..2) |_| {
        const asked = try board_test.send(.POST, "/api/tickets/TL-1/decisions", test_ask_body);
        try std.testing.expectEqual(201, asked.status);
    }
    const first = "{\"answer\":{\"option\":0}}";
    const decided = try board_test.send(.PUT, "/api/decisions/D-2/answer", first);
    try std.testing.expectEqual(200, decided.status);
    const blank = "{\"answer\":{\"other\":\" \"}}";
    const past = "{\"answer\":{\"option\":2}}";
    const second = "{\"answer\":{\"option\":1}}";
    const long_text: [board.limits.other_answer_chars_max + 1]u8 = @splat('a');
    const too_long = "{\"answer\":{\"other\":\"" ++ long_text ++ "\"}}";
    try expect_refusals(board_test, &.{
        .{ .PUT, "/api/decisions/d-1/answer?x=1", blank, 400, "" },
        .{ .PUT, "/api/decisions/d-1/answer", "{\"answer\":{}}", 400, "" },
        .{ .PUT, "/api/decisions/d-1/answer", "{\"answer\":{\"option\":\"0\"}}", 400, "" },
        .{ .POST, "/api/decisions/d-1/answer", blank, 400, "" },
        .{ .PUT, "/api/decisions/d-1/other", blank, 400, "" },
        .{ .PUT, "/api/decisions/d-1/answer", blank, 422, "invalid_id" },
        .{ .PUT, "/api/decisions/D-9/answer", blank, 404, "not_found" },
        .{ .PUT, "/api/decisions/D-1/answer", blank, 422, "blank" },
        .{ .PUT, "/api/decisions/D-9/answer", too_long, 404, "not_found" },
        .{ .PUT, "/api/decisions/D-1/answer", too_long, 422, "too_long" },
        .{ .PUT, "/api/decisions/D-1/answer", past, 422, "bad_answer" },
        .{ .PUT, "/api/decisions/D-2/answer", past, 422, "bad_answer" },
        .{ .PUT, "/api/decisions/D-2/answer", second, 409, "already_decided" },
        .{ .DELETE, "/api/decisions/d-1/answer?x=1", null, 400, "" },
        .{ .DELETE, "/api/decisions/d-1/answer", null, 422, "invalid_id" },
        .{ .DELETE, "/api/decisions/D-9/answer", null, 404, "not_found" },
    });
}
