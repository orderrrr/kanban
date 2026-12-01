//! The board's HTTP API: each request becomes one call to `store`, and its
//! answer is written as JSON.

pub const answer = @import("answer.zig");
pub const arguments = @import("arguments.zig");
pub const body = @import("body.zig");
pub const Changes = @import("Changes.zig");
pub const checks = @import("checks.zig");
pub const Client = @import("Client.zig");
pub const column_cursor = @import("column_cursor.zig");
pub const ColumnRead = @import("column_read.zig").ColumnRead;
pub const Connections = @import("Connections.zig");
pub const limits = @import("limits.zig");
pub const McpCall = @import("McpCall.zig");
pub const operations = @import("operations.zig");
pub const Query = @import("Query.zig");
pub const request = @import("request.zig");
pub const respond = @import("respond.zig");
pub const Route = @import("route.zig").Route;
pub const routes = @import("routes.zig");
pub const Server = @import("Server.zig");
pub const Site = @import("Site.zig");
pub const socket = @import("socket.zig");
pub const status = @import("status.zig");
pub const Streams = @import("Streams.zig");
pub const web = @import("web.zig");
pub const Worker = @import("Worker.zig");

// Pulls the tests of every declaration in this module into its test step.
test {
    @import("std").testing.refAllDecls(@This());
}
