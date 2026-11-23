//! The board's SQLite file: its settings, its schema and its migrations.

pub const migrations = @import("migrations.zig");
pub const settings = @import("settings.zig");

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
