//! The board's SQLite file: the open store, its settings, its schema and its
//! migrations.

pub const migrations = @import("migrations.zig");
pub const settings = @import("settings.zig");
pub const Diagnostics = @import("Diagnostics.zig");
pub const Comment = @import("Comment.zig");
pub const Decision = @import("Decision.zig");
pub const PageComment = @import("PageComment.zig");
pub const Connection = @import("Connection.zig");
pub const Statements = @import("Statements.zig");
/// What tests that need a store share: a fixed time, a store on a new file.
pub const testing = @import("testing.zig");
pub const Store = @import("Store.zig");
pub const Checkpointer = @import("Checkpointer.zig");
pub const Wal = @import("Wal.zig");
pub const Ticket = @import("Ticket.zig");
pub const TicketCard = @import("TicketCard.zig");
pub const tickets = @import("tickets.zig");
pub const comments = @import("comments.zig");
pub const decisions = @import("decisions.zig");
pub const levels = @import("levels.zig");
pub const search = @import("search.zig");
pub const Trail = @import("Trail.zig");
pub const time = @import("time.zig");

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
