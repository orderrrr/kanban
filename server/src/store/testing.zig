//! What the store's tests share: a fixed time, a store on a new file, and
//! text at a limit.

const std = @import("std");
const sqlite = @import("sqlite");
const Store = @import("Store.zig");
const Diagnostics = @import("Diagnostics.zig");
const tickets = @import("tickets.zig");

/// The time the tests make every change at.
pub const now: tickets.Time = "2026-11-23T10:00:00.000Z".*;

/// Opens a store with one reader on a new file in `directory`.
pub fn store_open(store: *Store, directory: *std.testing.TmpDir) !void {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = sqlite.testing.temporary_path(&buffer, directory, "board.db");
    var diagnostics: Diagnostics = .{};
    try store.open(path, 1, &diagnostics);
}

/// `piece` written `count` times. It fills a fixed array, so even a
/// description's 4,001 characters build quickly.
pub fn repeated(comptime piece: []const u8, comptime count: u32) *const [piece.len * count]u8 {
    @setEvalBranchQuota(10 * piece.len * count);
    var text: [piece.len * count]u8 = undefined;
    for (0..count) |index| @memcpy(text[index * piece.len ..][0..piece.len], piece);
    const result = text;
    return &result;
}
