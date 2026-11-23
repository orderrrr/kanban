//! The vendored SQLite library itself, apart from any one connection.

const std = @import("std");
const c = @import("sqlite3");

/// The SQLite release in `vendor/sqlite`.
pub const version = "3.54.1";

comptime {
    // The header and the release named here must be the same, so a new
    // `sqlite3.h` without a matching update here fails the build.
    std.debug.assert(std.mem.eql(u8, c.SQLITE_VERSION, version));
}

/// The version of the SQLite library linked into this binary.
pub fn linked_version() []const u8 {
    const linked = std.mem.span(c.sqlite3_libversion());
    std.debug.assert(linked.len > 0);
    // Pairs with the comptime check on the header: the library linked in is
    // the release the header describes.
    std.debug.assert(std.mem.eql(u8, linked, version));
    return linked;
}

test "the linked library is the vendored release" {
    try std.testing.expectEqualStrings(version, linked_version());
}
