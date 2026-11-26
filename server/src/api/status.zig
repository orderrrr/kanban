//! The answer to a request that fails: its HTTP status, and its code when
//! the board refused it (design section 6).

const std = @import("std");
const board = @import("board");

/// A failed request's answer: the status, and the body's
/// `{ "code": ... }`, or no body when null.
pub const Failure = struct { status: std.http.Status, code: ?[]const u8 };

/// The faults in a request that are not the board's refusals.
pub const Fault = error{
    /// Bad JSON, a missing field, an unknown route or query, a bad cursor.
    Malformed,
    /// A Host or Origin that is not the server's own.
    Forbidden,
    /// A body over `limits.body_bytes_max`.
    BodyTooLarge,
    /// A web file not in the build, or a path the server serves no file at.
    WebNotFound,
    /// A method other than `POST` on `/mcp`.
    MethodNotAllowed,
    /// `POST /mcp` on a server that serves no MCP.
    McpNotServed,
    /// `GET /api/events` when the stream pool is full or stopping.
    StreamsFull,
};

/// The failures with an answer of their own; any other error is the server's
/// fault.
pub const Known = board.refusal.Refusal || Fault;

comptime {
    // Zig merges equal error names, so a fault named like a refusal would be
    // answered as that refusal. Each name is in one set only.
    const refusal_names = @typeInfo(board.refusal.Refusal).error_set.error_names.?;
    const fault_names = @typeInfo(Fault).error_set.error_names.?;
    for (fault_names) |fault_name| {
        for (refusal_names) |refusal_name| {
            std.debug.assert(!std.mem.eql(u8, fault_name, refusal_name));
        }
    }
    const known_names = @typeInfo(Known).error_set.error_names.?;
    std.debug.assert(known_names.len == refusal_names.len + fault_names.len);
}

/// The answer to `cause`. A refusal gets its code: `404` for `not_found`,
/// `409` for `has_sub_tickets` and `already_decided` (the state of what is
/// changed, not the request, is in the way), `422` for every other. Any error not in
/// `Known` is `500` with no body; the caller logs it.
pub fn of(cause: anyerror) Failure {
    inline for (@typeInfo(Known).error_set.error_names.?) |name| {
        if (cause == @field(anyerror, name)) return of_known(@field(Known, name));
    }
    const failure: Failure = .{ .status = .internal_server_error, .code = null };
    return failure;
}

/// The answer to a failure in `Known`: every member has its own arm, so a new
/// one cannot go without a status.
fn of_known(cause: Known) Failure {
    const failure: Failure = switch (cause) {
        error.NotFound => .{ .status = .not_found, .code = board.refusal.code(error.NotFound) },
        error.HasSubTickets => .{
            .status = .conflict,
            .code = board.refusal.code(error.HasSubTickets),
        },
        error.AlreadyDecided => .{
            .status = .conflict,
            .code = board.refusal.code(error.AlreadyDecided),
        },
        error.Malformed => .{ .status = .bad_request, .code = null },
        error.Forbidden => .{ .status = .forbidden, .code = null },
        error.BodyTooLarge => .{ .status = .payload_too_large, .code = null },
        error.WebNotFound => .{ .status = .not_found, .code = null },
        error.MethodNotAllowed => .{ .status = .method_not_allowed, .code = null },
        error.McpNotServed => .{ .status = .not_found, .code = null },
        error.StreamsFull => .{ .status = .service_unavailable, .code = null },
        inline else => |refusal| .{
            .status = .unprocessable_entity,
            .code = board.refusal.code(refusal),
        },
    };
    // A code goes with a refusal's status only, and with every one of them:
    // a `404` is a refusal for a ticket or comment not found, not for a
    // missing web file.
    const refused = switch (failure.status) {
        .not_found => cause == error.NotFound,
        .conflict, .unprocessable_entity => true,
        else => false,
    };
    if (failure.code) |code| std.debug.assert(code.len >= 1);
    std.debug.assert(refused == (failure.code != null));
    return failure;
}

// Each refusal's status and code, written out from the design and
// `types.ts`, in `board.refusal.order`: a new refusal fails this test until
// its row is added.
test "each refusal has its status and its code" {
    const Case = struct { cause: board.refusal.Refusal, status: std.http.Status, code: []const u8 };
    const cases = [_]Case{
        .{ .cause = error.InvalidId, .status = .unprocessable_entity, .code = "invalid_id" },
        .{ .cause = error.NotFound, .status = .not_found, .code = "not_found" },
        .{ .cause = error.Blank, .status = .unprocessable_entity, .code = "blank" },
        .{ .cause = error.TooLong, .status = .unprocessable_entity, .code = "too_long" },
        .{ .cause = error.BadSchedule, .status = .unprocessable_entity, .code = "bad_schedule" },
        .{ .cause = error.BadPosition, .status = .unprocessable_entity, .code = "bad_position" },
        .{ .cause = error.BadOptions, .status = .unprocessable_entity, .code = "bad_options" },
        .{ .cause = error.BadAnswer, .status = .unprocessable_entity, .code = "bad_answer" },
        .{ .cause = error.BadColour, .status = .unprocessable_entity, .code = "bad_colour" },
        .{ .cause = error.HasSubTickets, .status = .conflict, .code = "has_sub_tickets" },
        .{ .cause = error.AlreadyDecided, .status = .conflict, .code = "already_decided" },
        .{ .cause = error.TicketLimit, .status = .unprocessable_entity, .code = "ticket_limit" },
        .{ .cause = error.DepthLimit, .status = .unprocessable_entity, .code = "depth_limit" },
        .{ .cause = error.CommentLimit, .status = .unprocessable_entity, .code = "comment_limit" },
        .{
            .cause = error.DecisionLimit,
            .status = .unprocessable_entity,
            .code = "decision_limit",
        },
    };
    try std.testing.expectEqual(board.refusal.order.len, cases.len);
    for (cases, board.refusal.order) |case, refusal| {
        try std.testing.expectEqual(refusal, case.cause);
        const failure = of(case.cause);
        try std.testing.expectEqual(case.status, failure.status);
        try std.testing.expectEqualStrings(case.code, failure.code.?);
    }
}

test "each fault in the request has its status and no body" {
    const Case = struct { cause: Fault, status: std.http.Status };
    const cases = [_]Case{
        .{ .cause = error.Malformed, .status = .bad_request },
        .{ .cause = error.Forbidden, .status = .forbidden },
        .{ .cause = error.BodyTooLarge, .status = .payload_too_large },
        .{ .cause = error.WebNotFound, .status = .not_found },
        .{ .cause = error.MethodNotAllowed, .status = .method_not_allowed },
        .{ .cause = error.McpNotServed, .status = .not_found },
        .{ .cause = error.StreamsFull, .status = .service_unavailable },
    };
    for (cases) |case| {
        const failure = of(case.cause);
        try std.testing.expectEqual(case.status, failure.status);
        try std.testing.expectEqual(null, failure.code);
    }
}

// A damaged file, or anything else the server did not expect.
test "any other error is a server fault with no body" {
    for ([_]anyerror{ error.Corrupt, error.OutOfMemory, error.Unexpected }) |cause| {
        const failure = of(cause);
        try std.testing.expectEqual(.internal_server_error, failure.status);
        try std.testing.expectEqual(null, failure.code);
    }
}
