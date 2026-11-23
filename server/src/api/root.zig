//! The board's HTTP API: each request becomes one call to `store`, and its
//! answer is written as JSON.

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
