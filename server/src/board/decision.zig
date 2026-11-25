//! A decision's rules, apart from any storage: the options an agent offers
//! and the answer that decides it.

const std = @import("std");
const limits = @import("limits.zig");
const text = @import("text.zig");

/// A decision's state: open while it waits on an answer, then decided. A
/// path, a tool's argument and the store name it with this one type.
pub const State = enum { open, decided };

/// One option of a decision, its texts already cleaned (`text.clean_option_label`
/// and `text.clean_option_cost`).
pub const Option = struct {
    label: []const u8,
    cost: []const u8,
    recommended: bool,
};

/// Refuses `options` as `BadOptions` unless there are from
/// `limits.decision_option_count_min` to `limits.decision_option_count_max` of
/// them, exactly one is recommended, and no two labels are the same. Labels are
/// compared byte for byte, after the trim, so "Keep it" and "keep it" are two
/// labels.
pub fn check_options(options: []const Option) error{BadOptions}!void {
    if (options.len < limits.decision_option_count_min) return error.BadOptions;
    if (options.len > limits.decision_option_count_max) return error.BadOptions;
    var recommended_count: u8 = 0;
    for (options, 0..) |option, index| {
        // Cleaned labels, so "A" and "A " cannot pass as two.
        std.debug.assert(text.is_trimmed(option.label));
        std.debug.assert(option.label.len >= 1);
        std.debug.assert(option.label.len <= limits.option_label_bytes_max);
        std.debug.assert(text.is_trimmed(option.cost));
        std.debug.assert(option.cost.len >= 1);
        std.debug.assert(option.cost.len <= limits.option_cost_bytes_max);
        if (option.recommended) recommended_count += 1;
        for (options[index + 1 ..]) |later| {
            if (std.mem.eql(u8, option.label, later.label)) return error.BadOptions;
        }
    }
    if (recommended_count != 1) return error.BadOptions;
}

/// What decides a decision: one of its options, by its place from 0, or an
/// "Other" answer in the decider's own words, already cleaned
/// (`text.clean_other_answer`).
pub const Answer = union(enum) {
    option_index: u8,
    other: []const u8,

    /// Refuses the answer as `BadAnswer` when it names an option past the last
    /// of the decision's `option_count` options. An "Other" answer always fits.
    pub fn check(answer: Answer, option_count: u8) error{BadAnswer}!void {
        std.debug.assert(option_count >= limits.decision_option_count_min);
        std.debug.assert(option_count <= limits.decision_option_count_max);
        switch (answer) {
            .option_index => |option_index| {
                if (option_index >= option_count) return error.BadAnswer;
            },
            .other => |words| {
                std.debug.assert(text.is_trimmed(words));
                std.debug.assert(words.len >= 1);
                std.debug.assert(words.len <= limits.other_answer_bytes_max);
            },
        }
    }
};

/// Options for the tests: `count` of them, with distinct labels, the first
/// recommended.
fn test_options(comptime count: u8) [count]Option {
    const labels = [_][]const u8{ "A", "B", "C", "D", "E", "F", "G" };
    comptime std.debug.assert(count <= labels.len);
    var options: [count]Option = undefined;
    for (&options, labels[0..count], 0..) |*option, label, index| {
        option.* = .{ .label = label, .cost = "Some cost.", .recommended = index == 0 };
    }
    return options;
}

test "a decision offers from 2 to 6 options" {
    try std.testing.expectError(error.BadOptions, check_options(&test_options(0)));
    try std.testing.expectError(error.BadOptions, check_options(&test_options(1)));
    try check_options(&test_options(2));
    try check_options(&test_options(6));
    try std.testing.expectError(error.BadOptions, check_options(&test_options(7)));
}

test "exactly one option is recommended" {
    var none = test_options(3);
    none[0].recommended = false;
    try std.testing.expectError(error.BadOptions, check_options(&none));
    var two = test_options(3);
    two[2].recommended = true;
    try std.testing.expectError(error.BadOptions, check_options(&two));
    var last = test_options(3);
    last[0].recommended = false;
    last[2].recommended = true;
    try check_options(&last);
}

test "no two options have the same label" {
    var repeated = test_options(4);
    repeated[3].label = "B";
    try std.testing.expectError(error.BadOptions, check_options(&repeated));
    // Labels differ by their bytes alone, so case makes two labels.
    var cased = test_options(2);
    cased[0].label = "Keep it";
    cased[1].label = "keep it";
    try check_options(&cased);
}

test "an answer is one of the options or an Other answer" {
    // The edges at the fewest and at the most options.
    const Case = struct { option_index: u8, option_count: u8, fits: bool };
    const cases = [_]Case{
        .{ .option_index = 0, .option_count = 2, .fits = true },
        .{ .option_index = 1, .option_count = 2, .fits = true },
        .{ .option_index = 2, .option_count = 2, .fits = false },
        .{ .option_index = 5, .option_count = 6, .fits = true },
        .{ .option_index = 6, .option_count = 6, .fits = false },
        .{ .option_index = 255, .option_count = 6, .fits = false },
    };
    for (cases) |case| {
        const answer: Answer = .{ .option_index = case.option_index };
        if (case.fits) {
            try answer.check(case.option_count);
        } else {
            try std.testing.expectError(error.BadAnswer, answer.check(case.option_count));
        }
    }
    const other: Answer = .{ .other = "Neither: wait a week." };
    try other.check(2);
}
