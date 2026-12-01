//! What the MCP tests share: a board on a new file, served through
//! `api.request.handle` with the MCP hook, as a client reaches it, and its
//! answers read back.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const api = @import("api");
const handle = @import("handle.zig").handle;

/// The port the tests' site answers to.
pub const port: u16 = 4180;
/// The Host header of a request to that port.
pub const host = std.fmt.comptimePrint("Host: 127.0.0.1:{d}\r\n", .{port});
/// The version the server speaks, as the tests send it.
pub const version = "2026-07-28";

/// The `_meta` every request carries, at the protocol `version_sent`.
pub fn meta(comptime version_sent: []const u8) []const u8 {
    return comptime "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"" ++ version_sent ++
        "\",\"io.modelcontextprotocol/clientCapabilities\":{}}";
}

/// The MCP headers of a request for `method` that names no tool, at the
/// protocol `version_sent`.
pub fn request_headers(comptime method: []const u8, comptime version_sent: []const u8) []const u8 {
    return comptime "MCP-Protocol-Version: " ++ version_sent ++ "\r\nMcp-Method: " ++ method ++
        "\r\n";
}

/// The body of a request with ID 3 for `method`, with no params but `_meta`,
/// at the protocol `version_sent`.
pub fn request_body(comptime method: []const u8, comptime version_sent: []const u8) []const u8 {
    return comptime "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"" ++ method ++ "\",\"params\":{" ++
        meta(version_sent) ++ "}}";
}

/// The most a card's JSON takes: its fields, and its name, of up to
/// `name_bytes_max` bytes, each escaped to at most six (`\u0001`).
const card_json_bytes_max: u32 = 1024;
/// The largest answer a test reads: a column page of 100 cards, written
/// twice (as the structured content, and as its text, escaped again, at
/// most twice as long once more).
const answer_bytes_max: u32 = 1024 * 1024;
/// The longest request a test sends: a body at the limit, and its head.
const request_bytes_max: u32 = api.limits.body_bytes_max + 1024;

comptime {
    std.debug.assert(card_json_bytes_max >= 256 + 6 * board.limits.name_bytes_max);
    const page_json_bytes_max = board.limits.column_page_card_count * card_json_bytes_max;
    std.debug.assert(answer_bytes_max >= 3 * page_json_bytes_max);
}

/// An answer as a test reads it: its status, and its body as JSON, or null
/// for none.
pub const Answer = struct {
    status: u16,
    body: []const u8,
    json: ?std.json.Parsed(std.json.Value),

    pub fn deinit(answer: *Answer) void {
        if (answer.json) |*parsed| parsed.deinit();
        answer.* = undefined;
    }

    /// The answer's `result`, which must be there.
    pub fn result(answer: *const Answer) !std.json.ObjectMap {
        try std.testing.expectEqual(200, answer.status);
        const message = answer.json.?.value.object;
        const value = message.get("result") orelse return error.TestNoResult;
        return value.object;
    }

    /// A tool call's `structuredContent`, which must be there and not an
    /// error.
    pub fn structured(answer: *const Answer) !std.json.Value {
        const call = try answer.result();
        if (call.get("isError")) |is_error| {
            std.debug.print("error result: {s}\n", .{answer.body});
            try std.testing.expect(!is_error.bool);
        }
        return call.get("structuredContent") orelse error.TestNoStructuredContent;
    }

    /// The call's first text block, which must be there: a refusal has a
    /// second, its code's JSON.
    pub fn first_text(answer: *const Answer) ![]const u8 {
        const call = try answer.result();
        return call.get("content").?.array.items[0].object.get("text").?.string;
    }

    /// The JSON-RPC error's code, which must be there.
    pub fn error_code(answer: *const Answer) !i64 {
        const message = answer.json.?.value.object;
        const value = message.get("error") orelse return error.TestNoError;
        return value.object.get("code").?.integer;
    }

    /// A refused call's code, from its `structuredContent`.
    pub fn refusal_code(answer: *const Answer) ![]const u8 {
        const call = try answer.result();
        try std.testing.expect(call.get("isError").?.bool);
        return call.get("structuredContent").?.object.get("code").?.string;
    }

    /// Whether the call's result is an error with no structured content: bad
    /// arguments.
    pub fn is_bad_arguments(answer: *const Answer) !bool {
        const call = try answer.result();
        const is_error = call.get("isError") orelse return false;
        if (!is_error.bool) return false;
        return call.get("structuredContent") == null;
    }
};

/// The socket of a request `Board.serve` serves: only a number, as `api`'s
/// test helper `stream_fake` makes (this module cannot reach it). The request
/// is read from and answered into buffers, and an MCP request never hands its
/// socket over.
const stream_unused: std.Io.net.Stream = .{
    .socket = .{ .handle = std.math.maxInt(std.posix.fd_t), .address = undefined },
};

/// A store on a new file, its writer's turns and a request thread's memory,
/// served with MCP.
pub const Board = struct {
    directory: std.testing.TmpDir,
    store: store.Store,
    streams: api.Streams,
    changes: api.Changes,
    worker: api.Worker,
    answer_buffer: [answer_bytes_max]u8,
    body_buffer: [api.limits.body_bytes_max]u8,
    request_buffer: [request_bytes_max]u8,
    /// The next request's ID.
    id_next: u32,
    /// The site's search cap: the cap, or fewer to reach it.
    search_row_count_max: u32,

    pub fn create() !*Board {
        const board_test = try std.testing.allocator.create(Board);
        errdefer std.testing.allocator.destroy(board_test);

        board_test.directory = store.testing.temporary_directory();
        errdefer board_test.directory.cleanup();

        try store.testing.store_open(&board_test.store, &board_test.directory);
        // It only counts changes, which the contract tests read: its thread
        // never runs.
        board_test.streams = .{ .io = std.testing.io };
        board_test.changes = .{
            .store = &board_test.store,
            .streams = &board_test.streams,
            .io = std.testing.io,
            .clock = clock_fixed,
        };
        board_test.id_next = 1;
        board_test.search_row_count_max = board.limits.search_row_count_max;
        return board_test;
    }

    pub fn destroy(board_test: *Board) void {
        board_test.store.close();
        board_test.directory.cleanup();
        std.testing.allocator.destroy(board_test);
    }

    /// Serves `request_text` and reads back its answer.
    pub fn serve(board_test: *Board, request_text: []const u8) !Answer {
        const site: api.Site = .{
            .port = port,
            .web = null,
            .io = std.testing.io,
            .mcp = handle,
            .search_row_count_max = board_test.search_row_count_max,
        };
        var in: std.Io.Reader = .fixed(request_text);
        var out: std.Io.Writer = .fixed(&board_test.answer_buffer);
        const served: api.request.Served = .{
            .site = &site,
            .changes = &board_test.changes,
            .reader = &board_test.store.readers[0],
            .worker = &board_test.worker,
            .stream = stream_unused,
        };
        const ending = api.request.handle(&served, &in, &out);
        try std.testing.expectEqual(api.request.Ending.answered, ending);
        const written = out.buffered();
        const head_end = std.mem.indexOf(u8, written, "\r\n\r\n") orelse return error.TestNoAnswer;
        const status_text = written["HTTP/1.1 ".len.."HTTP/1.1 200".len];
        const body = written[head_end + 4 ..];
        var answer: Answer = .{
            .status = try std.fmt.parseInt(u16, status_text, 10),
            .body = body,
            .json = null,
        };
        if (body.len >= 1) {
            answer.json = std.json.parseFromSlice(std.json.Value, std.testing.allocator, body, .{
                .duplicate_field_behavior = .@"error",
                .ignore_unknown_fields = false,
                .allocate = .alloc_always,
            }) catch |cause| {
                std.debug.print("answer not JSON: {s}\n", .{body});
                return cause;
            };
        }
        return answer;
    }

    /// Calls the tool `name` with `arguments` (a JSON object's text), with
    /// the headers a client sends.
    pub fn call(board_test: *Board, name: []const u8, arguments: []const u8) !Answer {
        const id = board_test.id_next;
        board_test.id_next += 1;
        const body_format = "{{\"jsonrpc\":\"2.0\",\"id\":{d}," ++
            "\"method\":\"tools/call\",\"params\":{{\"name\":\"{s}\",\"arguments\":{s},{s}}}}}";
        const body_arguments = .{ id, name, arguments, meta(version) };
        const body_buffer = &board_test.body_buffer;
        const call_body = try std.fmt.bufPrint(body_buffer, body_format, body_arguments);
        var headers_buffer: [256]u8 = undefined;
        const headers_format = comptime request_headers("tools/call", version) ++
            "Mcp-Name: {s}\r\n";
        const call_headers = try std.fmt.bufPrint(&headers_buffer, headers_format, .{name});
        return board_test.post(call_headers, call_body);
    }

    /// Posts `body` to `/mcp` with the head's `headers` (each line ending in
    /// a line break) after the Host and Content-Type.
    pub fn post(board_test: *Board, mcp_headers: []const u8, post_body: []const u8) !Answer {
        if (mcp_headers.len > 0) std.debug.assert(std.mem.endsWith(u8, mcp_headers, "\r\n"));
        const request_format = "POST /mcp HTTP/1.1\r\n" ++ host ++
            "Content-Type: application/json\r\n{s}Content-Length: {d}\r\n\r\n{s}";
        const request_arguments = .{ mcp_headers, post_body.len, post_body };
        const request_buffer = &board_test.request_buffer;
        const request_text =
            try std.fmt.bufPrint(request_buffer, request_format, request_arguments);
        return board_test.serve(request_text);
    }

    /// Sends `method target` to the HTTP API, with the JSON `json_body`, or
    /// none when null.
    pub fn route(
        board_test: *Board,
        method: std.http.Method,
        target: []const u8,
        json_body: ?[]const u8,
    ) !Answer {
        std.debug.assert(std.mem.startsWith(u8, target, "/api/"));
        const request_buffer = &board_test.request_buffer;
        const request_text = if (json_body) |route_body|
            try std.fmt.bufPrint(request_buffer, "{t} {s} HTTP/1.1\r\n" ++ host ++
                "Content-Type: application/json\r\nContent-Length: {d}\r\n\r\n{s}", .{
                method, target, route_body.len, route_body,
            })
        else
            try std.fmt.bufPrint(request_buffer, "{t} {s} HTTP/1.1\r\n" ++ host ++ "\r\n", .{
                method, target,
            });
        std.debug.assert(request_text.len >= target.len);
        return board_test.serve(request_text);
    }

    /// Sends a request for `method` with ID 3, with no params but `_meta`.
    pub fn send(board_test: *Board, comptime method: []const u8) !Answer {
        return board_test.post(request_headers(method, version), request_body(method, version));
    }

    /// Makes a ticket under `parent` (null at the top) in the store itself.
    pub fn add_ticket(board_test: *Board, parent: ?u32, name: []const u8) !void {
        var made: store.Ticket = undefined;
        const new: store.tickets.New = .{ .parent = parent, .name = name, .dates = null };
        try store.tickets.create(&board_test.store, &new, &store.testing.now, &made);
    }

    /// Adds a comment to `ticket` in the store itself.
    pub fn add_comment(board_test: *Board, ticket: u32, text: []const u8) !void {
        var made: store.Comment = undefined;
        try store.comments.add(&board_test.store, ticket, text, &store.testing.now, &made);
    }

    /// Asks a decision "Q" on `ticket`, with two options, through the store.
    pub fn add_decision(board_test: *Board, ticket: u32) !void {
        const options = [_]board.decision.Option{
            .{ .label = "A", .cost = "C", .recommended = true },
            .{ .label = "B", .cost = "C", .recommended = false },
        };
        const request: store.decisions.Ask = .{
            .ticket = ticket,
            .question = "Q",
            .options = &options,
            .asked_by = "a",
        };
        var decision: store.Decision = undefined;
        try store.decisions.ask(&board_test.store, &request, &store.testing.now, &decision);
    }
};

/// The fixed clock tests make changes by.
fn clock_fixed(io: std.Io) store.time.Time {
    _ = io;
    return store.testing.now;
}
