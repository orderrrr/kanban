//! The board's rules, apart from any storage: ticket IDs, text, dates, stages,
//! limits and the position keys that order tickets.

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
