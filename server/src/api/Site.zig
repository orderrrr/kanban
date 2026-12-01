//! What every request thread serves: the port it answers to, the web
//! build's files, and how far a search reads.

const std = @import("std");
const store = @import("store");

/// The port the server listens on, which Host and Origin must name.
port: u16,
/// The web build's directory (`--web`), or null to serve no files.
web: ?std.Io.Dir,
/// The io the web files are read through.
io: std.Io,
/// The MCP server's answer to a `POST /mcp`, or null to serve no MCP (`404`).
mcp: ?McpCall.Handle,
/// How far one search goes (`--search-rows` and `--search-milliseconds`): the
/// board's own limits, or less so a test can reach one on a small board.
search_limits: store.search.Limits,

const McpCall = @import("McpCall.zig");
