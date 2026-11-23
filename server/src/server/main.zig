//! The kanban server's executable.

pub const Arguments = @import("Arguments.zig");

pub fn main() void {}

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
