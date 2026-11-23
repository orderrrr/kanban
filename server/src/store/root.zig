//! The board's SQLite file: its settings, its schema and its migrations.

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
