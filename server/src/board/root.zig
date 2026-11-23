//! The board's rules, apart from any storage: ticket IDs, text, dates, stages,
//! limits and the position keys that order tickets.

pub const limits = @import("limits.zig");
pub const refusal = @import("refusal.zig");

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
