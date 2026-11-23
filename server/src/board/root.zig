//! The board's rules, apart from any storage: ticket IDs, text, dates, stages,
//! limits and the position keys that order tickets.

pub const limits = @import("limits.zig");
pub const rank = @import("rank.zig");
pub const refusal = @import("refusal.zig");
pub const Schedule = @import("schedule.zig").Schedule;
pub const Stage = @import("stage.zig").Stage;
pub const text = @import("text.zig");
pub const ticket_id = @import("ticket_id.zig");

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
