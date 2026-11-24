//! How every answer to `POST /mcp` is written: a JSON-RPC result or error,
//! straight to the answer's writer, with its HTTP status.

const std = @import("std");
const api = @import("api");
const protocol = @import("protocol.zig");
const Envelope = @import("Envelope.zig");
const headers = @import("headers.zig");

/// The JSON writer every answer goes through, with the API's options.
pub const Json = api.answer.Json;

/// A request refused with a JSON-RPC error: its ID (null when none could be
/// read) and its problem.
pub const Failure = struct {
    id: ?Envelope.Id,
    problem: Problem,

    /// Writes the error message: the `id` (or null), the code and message,
    /// and for an unsupported version, `data` with the versions.
    pub fn write(failure: *const Failure, json: *Json) Json.Error!void {
        const indent_level = json.indent_level;
        const code = failure.problem.code();
        try json.beginObject();
        try json.objectField("jsonrpc");
        try json.write("2.0");
        try json.objectField("id");
        try json.write(failure.id);
        try json.objectField("error");
        try json.beginObject();
        try json.objectField("code");
        try json.write(@backingInt(code));
        try json.objectField("message");
        try json.write(code.message());
        switch (failure.problem) {
            .refused => {},
            .mismatch => |*mismatch| switch (mismatch.*) {
                .header_mismatch => {},
                .unsupported_version => |requested| {
                    try json.objectField("data");
                    try json.beginObject();
                    try json.objectField("supported");
                    try json.write([_][]const u8{protocol.version});
                    try json.objectField("requested");
                    try json.write(requested);
                    try json.endObject();
                },
            },
        }
        try json.endObject();
        try json.endObject();
        std.debug.assert(json.indent_level == indent_level);
    }
};

/// What an error says: a code the request was refused with, or its headers'
/// mismatch, which carries the version requested when that is unsupported.
pub const Problem = union(enum) {
    refused: protocol.ErrorCode,
    mismatch: headers.Mismatch,

    /// The JSON-RPC error the problem is answered with.
    pub fn code(problem: *const Problem) protocol.ErrorCode {
        switch (problem.*) {
            .refused => |refused| {
                // Only a mismatch knows the versions an unsupported one needs.
                std.debug.assert(refused != .unsupported_version);
                std.debug.assert(refused != .header_mismatch);
                return refused;
            },
            .mismatch => |*mismatch| return mismatch.code(),
        }
    }
};

/// An answer being written: its body's writer, and the JSON writer on it.
pub const Answer = struct {
    body_writer: std.http.BodyWriter,
    json: Json,

    /// Starts the answer to `request` with the result of request `id`,
    /// `200`, in place, as the JSON writer points into the body's writer: the
    /// result is left open for the method's own members, which
    /// `finish_result` closes.
    pub fn start_result(
        answer: *Answer,
        request: *std.http.Server.Request,
        id: *const Envelope.Id,
    ) error{WriteFailed}!void {
        try answer.start(request, .ok);
        try result_begin(&answer.json, id);
        // Inside the result, inside the message.
        std.debug.assert(answer.json.indent_level == 2);
    }

    /// Closes the result `start_result` opened, and ends the answer.
    pub fn finish_result(answer: *Answer) error{WriteFailed}!void {
        // The method's members are all closed.
        std.debug.assert(answer.json.indent_level == 2);
        try result_end(&answer.json);
        try answer.finish();
    }

    /// Starts the answer to `request` with `failure`'s status, in place.
    pub fn start_error(
        answer: *Answer,
        request: *std.http.Server.Request,
        failure: *const Failure,
    ) error{WriteFailed}!void {
        const status = failure.problem.code().status();
        std.debug.assert(@backingInt(status) >= 400);
        try answer.start(request, status);
    }

    fn start(
        answer: *Answer,
        request: *std.http.Server.Request,
        status: std.http.Status,
    ) error{WriteFailed}!void {
        answer.body_writer = try api.respond.json_start(request, status);
        answer.json = .{ .writer = &answer.body_writer.writer, .options = api.answer.options };
        std.debug.assert(answer.json.indent_level == 0);
    }

    /// Ends the answer's body; the answer must not have moved since it
    /// started.
    pub fn finish(answer: *Answer) error{WriteFailed}!void {
        std.debug.assert(answer.json.writer == &answer.body_writer.writer);
        try answer.body_writer.end();
    }
};

/// Writes a result's start: the message with its `id`, then the result's
/// `resultType` and `_meta` with the server's info, leaving the result open
/// for the method's own members. `result_end` closes it.
fn result_begin(json: *Json, id: *const Envelope.Id) Json.Error!void {
    std.debug.assert(protocol.server_name.len >= 1);
    std.debug.assert(protocol.server_version.len >= 1);
    try json.beginObject();
    try json.objectField("jsonrpc");
    try json.write("2.0");
    try json.objectField("id");
    try json.write(id.*);
    try json.objectField("result");
    try json.beginObject();
    try json.objectField("resultType");
    try json.write("complete");
    try json.objectField("_meta");
    try json.beginObject();
    try json.objectField("io.modelcontextprotocol/serverInfo");
    try json.beginObject();
    try json.objectField("name");
    try json.write(protocol.server_name);
    try json.objectField("version");
    try json.write(protocol.server_version);
    try json.endObject();
    try json.endObject();
}

/// Closes the result and the message `result_begin` opened.
fn result_end(json: *Json) Json.Error!void {
    // The message and the result are open, at least.
    std.debug.assert(json.indent_level >= 2);
    try json.endObject();
    try json.endObject();
}

/// Writes `write`'s JSON into a buffer and checks it against `expected`.
fn expect_json(expected: []const u8, arguments: anytype, write: anytype) !void {
    var buffer: [1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var json: Json = .{ .writer = &writer, .options = api.answer.options };
    try @call(.auto, write, .{&json} ++ arguments);
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

fn write_empty_result(json: *Json, id: *const Envelope.Id) Json.Error!void {
    try result_begin(json, id);
    try result_end(json);
}

fn write_failure(json: *Json, failure: *const Failure) Json.Error!void {
    try failure.write(json);
}

test "a result has the result type and the server's info, with its ID" {
    const meta = "\"_meta\":{\"io.modelcontextprotocol/serverInfo\":" ++
        "{\"name\":\"kanban\",\"version\":\"0.0.0\"}}";
    try expect_json(
        "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\"," ++ meta ++ "}}",
        .{&Envelope.Id{ .integer = 7 }},
        write_empty_result,
    );
    try expect_json(
        "{\"jsonrpc\":\"2.0\",\"id\":\"a\\\"1\",\"result\":{\"resultType\":\"complete\"," ++
            meta ++ "}}",
        .{&Envelope.Id{ .string = "a\"1" }},
        write_empty_result,
    );
}

test "an error has its code and message, its ID or null, and data for a version" {
    try expect_json(
        "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}",
        .{&Failure{ .id = null, .problem = .{ .refused = .parse_error } }},
        write_failure,
    );
    try expect_json(
        "{\"jsonrpc\":\"2.0\",\"id\":\"x\",\"error\":" ++
            "{\"code\":-32601,\"message\":\"Method not found\"}}",
        .{&Failure{ .id = .{ .string = "x" }, .problem = .{ .refused = .method_not_found } }},
        write_failure,
    );
    try expect_json(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":" ++
            "{\"code\":-32020,\"message\":\"Header mismatch\"}}",
        .{&Failure{ .id = .{ .integer = 1 }, .problem = .{ .mismatch = .header_mismatch } }},
        write_failure,
    );
    try expect_json(
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32022," ++
            "\"message\":\"Unsupported protocol version\"," ++
            "\"data\":{\"supported\":[\"2026-07-28\"],\"requested\":\"2025-11-25\"}}}",
        .{&Failure{
            .id = .{ .integer = 3 },
            .problem = .{ .mismatch = .{ .unsupported_version = "2025-11-25" } },
        }},
        write_failure,
    );
}
