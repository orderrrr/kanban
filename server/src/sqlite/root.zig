//! A thin wrapper over SQLite's C API: one connection, its statements and its
//! errors.

pub const Error = @import("errors.zig").Error;
pub const library = @import("library.zig");

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
