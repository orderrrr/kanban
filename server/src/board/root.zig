//! The board's rules, apart from any storage: ticket, comment and decision
//! IDs, text, dates, stages, colours, limits and the position keys that order
//! tickets; and `Decimal`, a whole number printed in a larger unit.

pub const Colour = @import("colour.zig").Colour;
/// A comment's ID as the API writes it: "C-" and its number.
pub const comment_id = @import("Id.zig").Id("C-");
pub const Decimal = @import("Decimal.zig");
pub const decision = @import("decision.zig");
pub const fold = @import("fold.zig");
/// A decision's ID as the API writes it: "D-" and its number.
pub const decision_id = @import("Id.zig").Id("D-");
pub const limits = @import("limits.zig");
pub const rank = @import("rank.zig");
pub const refusal = @import("refusal.zig");
pub const Schedule = @import("schedule.zig").Schedule;
pub const search = @import("search.zig");
pub const Stage = @import("stage.zig").Stage;
pub const text = @import("text.zig");
/// A ticket's ID as the API writes it: "TL-" and its number.
pub const ticket_id = @import("Id.zig").Id("TL-");

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
