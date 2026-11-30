//! Numbers printed in units: a whole count in a larger unit with fixed
//! places (`Decimal`), which the bench's report and slow sends and the
//! server's log of slow checkpoints share, so their numbers read alike and
//! line up.

pub const Decimal = @import("Decimal.zig");

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
