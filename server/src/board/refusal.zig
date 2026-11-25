//! The ways the board refuses a request, as the API names them.

const std = @import("std");

/// A request the board refuses. The page shows it to the user and carries on.
pub const Refusal = error{
    InvalidId,
    NotFound,
    Blank,
    TooLong,
    BadSchedule,
    BadPosition,
    BadOptions,
    BadAnswer,
    HasSubTickets,
    AlreadyDecided,
    TicketLimit,
    DepthLimit,
    CommentLimit,
    DecisionLimit,
};

/// When a request breaks several rules, the first in this order is the one
/// refused, here and in the page's fake API alike. Checks run in this order: the
/// IDs (well formed, then present), then the text, the dates, the position, a
/// decision's options and its answer, then the state of what is changed (a
/// ticket with sub-tickets, a decision decided with another answer), then the
/// limits. The store's error-order tests take their cases from this list.
pub const order = [_]Refusal{
    error.InvalidId,
    error.NotFound,
    error.Blank,
    error.TooLong,
    error.BadSchedule,
    error.BadPosition,
    error.BadOptions,
    error.BadAnswer,
    error.HasSubTickets,
    error.AlreadyDecided,
    error.TicketLimit,
    error.DepthLimit,
    error.CommentLimit,
    error.DecisionLimit,
};

comptime {
    @setEvalBranchQuota(10_000);
    // Each refusal is in the order exactly once.
    const names = @typeInfo(Refusal).error_set.error_names.?;
    std.debug.assert(order.len == names.len);
    for (names) |name| {
        var found: u8 = 0;
        for (order) |refused| {
            if (std.mem.eql(u8, @errorName(refused), name)) found += 1;
        }
        std.debug.assert(found == 1);
    }
    // Each code is there and is its own, so the page can tell every refusal
    // apart.
    for (order, 0..) |first, first_index| {
        std.debug.assert(code(first).len > 0);
        for (order[first_index + 1 ..]) |second| {
            std.debug.assert(!std.mem.eql(u8, code(first), code(second)));
        }
    }
}

/// The refusal's code in the API's answer, `{ "code": ... }`.
pub fn code(refused: Refusal) []const u8 {
    return switch (refused) {
        error.InvalidId => "invalid_id",
        error.NotFound => "not_found",
        error.Blank => "blank",
        error.TooLong => "too_long",
        error.BadSchedule => "bad_schedule",
        error.BadPosition => "bad_position",
        error.BadOptions => "bad_options",
        error.BadAnswer => "bad_answer",
        error.HasSubTickets => "has_sub_tickets",
        error.AlreadyDecided => "already_decided",
        error.TicketLimit => "ticket_limit",
        error.DepthLimit => "depth_limit",
        error.CommentLimit => "comment_limit",
        error.DecisionLimit => "decision_limit",
    };
}

// The expected codes are copied from `web/src/lib/types.ts`'s `ApiErrorCode`, in
// the order `web/src/lib/api.ts` gives, without `sub_ticket_limit` (there is no
// limit per level any more). The page's `ApiErrorCode` does not have the four
// decision codes yet; this list is ahead of it until the page adds them.
test "each refusal has the page's code, in the API's order" {
    const expected = [_][]const u8{
        "invalid_id",
        "not_found",
        "blank",
        "too_long",
        "bad_schedule",
        "bad_position",
        "bad_options",
        "bad_answer",
        "has_sub_tickets",
        "already_decided",
        "ticket_limit",
        "depth_limit",
        "comment_limit",
        "decision_limit",
    };
    try std.testing.expectEqual(expected.len, order.len);
    for (expected, order) |expected_code, refused| {
        try std.testing.expectEqualStrings(expected_code, code(refused));
    }
}
