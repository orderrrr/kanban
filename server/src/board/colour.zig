//! A ticket's colour: one of six tints for its card, so it stands out on the
//! board.

const std = @import("std");

/// The six colours. The values are the numbers the schema keeps
/// (`ticket.colour`); the names are the API's. A ticket with no colour keeps
/// null, not a seventh value.
pub const Colour = enum(u8) {
    red = 0,
    orange = 1,
    yellow = 2,
    green = 3,
    blue = 4,
    purple = 5,

    /// The number the schema keeps for this colour.
    pub fn number(colour: Colour) u8 {
        return @backingInt(colour);
    }

    /// The colour the schema keeps as `value`, or null for any other number.
    /// `ticket.colour` has a CHECK for 0 to 5, so null means a damaged file,
    /// which the store reports as `Corrupt`.
    pub fn from_number(value: u8) ?Colour {
        if (value > @backingInt(Colour.purple)) return null;
        const colour: Colour = @fromBackingInt(value);
        std.debug.assert(colour.number() == value);
        return colour;
    }

    /// The colour's name in the API, as `web/src/lib/types.ts` spells it.
    pub fn name(colour: Colour) []const u8 {
        return @tagName(colour);
    }

    /// The colour the API names `text`, or null for any other text, which the
    /// board refuses as `BadColour`.
    pub fn from_name(text: []const u8) ?Colour {
        const colour = std.meta.stringToEnum(Colour, text) orelse return null;
        std.debug.assert(std.mem.eql(u8, colour.name(), text));
        return colour;
    }
};

comptime {
    // The values run 0 to 5 with no gaps, as the schema's CHECK expects.
    for (std.enums.values(Colour), 0..) |colour, index| {
        std.debug.assert(colour.number() == index);
    }
}

// The names are copied from `web/src/lib/types.ts`'s `ticketColours`, in its
// order.
test "each colour reads back from its number and from its name" {
    const expected = [_]struct { colour: Colour, number: u8, name: []const u8 }{
        .{ .colour = .red, .number = 0, .name = "red" },
        .{ .colour = .orange, .number = 1, .name = "orange" },
        .{ .colour = .yellow, .number = 2, .name = "yellow" },
        .{ .colour = .green, .number = 3, .name = "green" },
        .{ .colour = .blue, .number = 4, .name = "blue" },
        .{ .colour = .purple, .number = 5, .name = "purple" },
    };
    try std.testing.expectEqual(expected.len, std.enums.values(Colour).len);
    for (expected) |row| {
        try std.testing.expectEqual(row.number, row.colour.number());
        try std.testing.expectEqualStrings(row.name, row.colour.name());
        try std.testing.expectEqual(row.colour, Colour.from_number(row.number).?);
        try std.testing.expectEqual(row.colour, Colour.from_name(row.name).?);
    }
}

test "a name or number that is no colour reads as null" {
    // Each name is one change away from a real one, a colour the board does
    // not offer, or no colour at all.
    const names = [_][]const u8{ "Red", "grey", "purple ", "blu", "none", "" };
    for (names) |text| {
        try std.testing.expectEqual(null, Colour.from_name(text));
    }
    try std.testing.expectEqual(null, Colour.from_number(6));
    try std.testing.expectEqual(null, Colour.from_number(255));
}
