//! SQLite's result codes as Zig errors.

const std = @import("std");
const c = @import("sqlite3");

/// The failures the server tells apart, each because it is handled its own way:
/// - `Busy`: another connection holds the lock; the caller can wait and retry.
/// - `Constraint`: a change broke a rule in the schema; the request is refused.
/// - `Full`: the disk is full; the operator must free space.
/// - `CantOpen` and `ReadOnly`: a wrong path or wrong permissions, found at start-up.
/// - `Corrupt`: the file is damaged; the operator must stop and restore a copy.
/// - `Interrupt`: a progress handler stopped the statement; a search ends
///   there with what it found.
/// Every other failure is logged and reported as a server fault, so they share
/// `Other`.
pub const Error = error{ Busy, Constraint, Full, CantOpen, ReadOnly, Corrupt, Interrupt, Other };

/// An extended result code keeps its primary code in its low byte.
pub const primary_code_mask = 0xff;

comptime {
    std.debug.assert(c.SQLITE_CONSTRAINT_UNIQUE & primary_code_mask == c.SQLITE_CONSTRAINT);
    std.debug.assert(c.SQLITE_BUSY_SNAPSHOT & primary_code_mask == c.SQLITE_BUSY);
    std.debug.assert(c.SQLITE_CANTOPEN_ISDIR & primary_code_mask == c.SQLITE_CANTOPEN);
}

/// The error for a failed call's result code. Connections are opened with
/// extended result codes on, so the primary code is looked up through the mask.
pub fn error_from_code(code: c_int) Error {
    const primary = code & primary_code_mask;
    // Success and the two step results are not failures, so a caller that passes
    // one here has misread the call.
    std.debug.assert(primary != c.SQLITE_OK);
    std.debug.assert(primary != c.SQLITE_ROW);
    std.debug.assert(primary != c.SQLITE_DONE);
    // SQLite gives MISUSE only when its API is called wrongly, for example on a
    // closed connection. That is a fault in this code, not in the environment.
    std.debug.assert(primary != c.SQLITE_MISUSE);
    return switch (primary) {
        c.SQLITE_BUSY => error.Busy,
        c.SQLITE_CONSTRAINT => error.Constraint,
        c.SQLITE_FULL => error.Full,
        c.SQLITE_CANTOPEN => error.CantOpen,
        c.SQLITE_READONLY => error.ReadOnly,
        c.SQLITE_CORRUPT => error.Corrupt,
        c.SQLITE_INTERRUPT => error.Interrupt,
        else => error.Other,
    };
}

test "each failure code the server tells apart becomes its error" {
    try std.testing.expectEqual(error.Busy, error_from_code(c.SQLITE_BUSY));
    try std.testing.expectEqual(error.Constraint, error_from_code(c.SQLITE_CONSTRAINT));
    try std.testing.expectEqual(error.Full, error_from_code(c.SQLITE_FULL));
    try std.testing.expectEqual(error.CantOpen, error_from_code(c.SQLITE_CANTOPEN));
    try std.testing.expectEqual(error.ReadOnly, error_from_code(c.SQLITE_READONLY));
    try std.testing.expectEqual(error.Corrupt, error_from_code(c.SQLITE_CORRUPT));
    try std.testing.expectEqual(error.Interrupt, error_from_code(c.SQLITE_INTERRUPT));
}

test "an extended code becomes the error of its primary code" {
    try std.testing.expectEqual(error.Constraint, error_from_code(c.SQLITE_CONSTRAINT_UNIQUE));
    try std.testing.expectEqual(error.Busy, error_from_code(c.SQLITE_BUSY_SNAPSHOT));
}

test "an unmapped failure code becomes Other" {
    try std.testing.expectEqual(error.Other, error_from_code(c.SQLITE_IOERR));
    try std.testing.expectEqual(error.Other, error_from_code(c.SQLITE_ERROR));
}
