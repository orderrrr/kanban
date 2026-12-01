//! What every request thread serves: the port it answers to, the web
//! build's files, and how far a search reads.

const std = @import("std");
const board = @import("board");

/// The port the server listens on, which Host and Origin must name.
port: u16,
/// The web build's directory (`--web`), or null to serve no files.
web: ?std.Io.Dir,
/// The io the web files are read through.
io: std.Io,
/// The MCP server's answer to a `POST /mcp`, or null to serve no MCP (`404`).
mcp: ?McpCall.Handle,
/// The most index rows one search reads (`--search-rows`): the cap, or fewer
/// so a test can reach it on a small board.
search_row_count_max: u32 = board.limits.search_row_count_max,

const McpCall = @import("McpCall.zig");
