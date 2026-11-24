//! The board's MCP server: each JSON-RPC request to `POST /mcp` becomes one
//! call to the same operation as its HTTP route, answered with one JSON-RPC
//! message (a notification gets `202` and no body). It never streams and
//! keeps no session.

pub const arguments = @import("arguments.zig");
pub const calls = @import("calls.zig");
pub const Envelope = @import("Envelope.zig");
pub const handle = @import("handle.zig").handle;
pub const headers = @import("headers.zig");
pub const Outcome = @import("outcome.zig").Outcome;
pub const protocol = @import("protocol.zig");
pub const reply = @import("reply.zig");
pub const tools = @import("tools.zig");

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
