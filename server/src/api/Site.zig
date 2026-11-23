//! What every request thread serves: the port it answers to, and the web
//! build's files.

const std = @import("std");

/// The port the server listens on, which Host and Origin must name.
port: u16,
/// The web build's directory (`--web`), or null to serve no files.
web: ?std.Io.Dir,
/// The io the web files are read through.
io: std.Io,
