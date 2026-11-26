//! What the server's and the bench's command lines share. It is in `api` as
//! both executables import `api`, and the server's own module is not the
//! bench's to import.

const std = @import("std");

/// A number the operator writes on the command line: written only in the
/// digits 0 to 9, that fits `Number`. Leading zeros are allowed ("08").
/// `std.fmt.parseInt` alone also takes a sign and underscores, which an
/// operator never means here.
pub fn number_parse(comptime Number: type, value: []const u8) error{Usage}!Number {
    comptime std.debug.assert(@typeInfo(Number).int.signedness == .unsigned);
    if (value.len == 0) return error.Usage;
    for (value) |byte| {
        if (!std.ascii.isDigit(byte)) return error.Usage;
    }
    std.debug.assert(std.ascii.isDigit(value[0]));
    return std.fmt.parseInt(Number, value, 10) catch return error.Usage;
}
