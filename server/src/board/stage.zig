//! A ticket's stage: the column it sits in.

const std = @import("std");

/// The four stages, in board order. The values are the numbers the schema keeps
/// (`ticket.stage`, `stage_count.stage`); the names are the API's.
pub const Stage = enum(u8) {
    backlog = 0,
    todo = 1,
    in_progress = 2,
    done = 3,

    /// The number the schema keeps for this stage.
    pub fn number(stage: Stage) u8 {
        return @backingInt(stage);
    }

    /// The stage the schema keeps as `value`, or null for any other number.
    /// `ticket.stage` has a CHECK for 0 to 3, and the store writes
    /// `stage_count.stage` only from a `Stage`, so null means a damaged file,
    /// which the store reports as `Corrupt`.
    pub fn from_number(value: u8) ?Stage {
        if (value > @backingInt(Stage.done)) return null;
        return @fromBackingInt(value);
    }

    /// The stage's name in the API, as `web/src/lib/types.ts` spells it.
    pub fn name(stage: Stage) []const u8 {
        return @tagName(stage);
    }

    /// The stage the API names `text`, or null for any other text, which the
    /// HTTP layer refuses as a malformed request.
    pub fn from_name(text: []const u8) ?Stage {
        return std.meta.stringToEnum(Stage, text);
    }
};

comptime {
    // The values run 0, 1, 2, 3 with no gaps, as the schema's CHECK expects.
    for (std.enums.values(Stage), 0..) |stage, index| {
        std.debug.assert(stage.number() == index);
    }
}

test "each stage reads back from its number and from its name" {
    const expected = [_]struct { stage: Stage, number: u8, name: []const u8 }{
        .{ .stage = .backlog, .number = 0, .name = "backlog" },
        .{ .stage = .todo, .number = 1, .name = "todo" },
        .{ .stage = .in_progress, .number = 2, .name = "in_progress" },
        .{ .stage = .done, .number = 3, .name = "done" },
    };
    for (expected) |row| {
        try std.testing.expectEqual(row.number, row.stage.number());
        try std.testing.expectEqualStrings(row.name, row.stage.name());
        try std.testing.expectEqual(row.stage, Stage.from_number(row.number).?);
        try std.testing.expectEqual(row.stage, Stage.from_name(row.name).?);
    }
}

test "a name or number that is no stage reads as null" {
    // Each name is one change away from a real one, or is the on-screen title.
    const names = [_][]const u8{ "In progress", "Done", "todo ", "in_progres", "" };
    for (names) |text| {
        try std.testing.expectEqual(null, Stage.from_name(text));
    }
    try std.testing.expectEqual(null, Stage.from_number(4));
    try std.testing.expectEqual(null, Stage.from_number(255));
}
