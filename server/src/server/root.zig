//! The kanban server's executable: its arguments and its entry point.

pub const Arguments = @import("Arguments.zig");
pub const main = @import("main.zig").main;

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
    _ = @import("main.zig");
}
