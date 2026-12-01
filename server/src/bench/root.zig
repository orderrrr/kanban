//! The bench: it builds full-size boards, serves them with the real server,
//! drives the load mix and reports each operation against its target
//! (design section 4).

pub const Arguments = @import("Arguments.zig");
pub const Histogram = @import("Histogram.zig");
pub const Shape = @import("Shape.zig");
pub const SlowSends = @import("SlowSends.zig");
pub const targets = @import("targets.zig");
pub const seed = @import("seed.zig");
pub const files = @import("files.zig");
pub const ServerProcess = @import("ServerProcess.zig");
pub const Client = @import("Client.zig");
pub const Cursor = @import("Cursor.zig");
pub const Pacing = @import("Pacing.zig");
pub const Mix = @import("Mix.zig");
pub const load = @import("load.zig");
pub const delivery = @import("delivery.zig");
pub const Rereader = @import("Rereader.zig");
pub const Report = @import("Report.zig");
pub const scan = @import("scan.zig");
pub const one_level = @import("one_level.zig");
pub const search = @import("search.zig");
pub const write_probe = @import("write_probe.zig");
pub const search_probe = @import("search_probe.zig");
pub const main = @import("main.zig").main;

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
