//! The text a ticket, its comments and its decisions hold, cleaned as the API
//! stores it.

const std = @import("std");
const limits = @import("limits.zig");

/// The white space the API trims from both ends: ASCII space, tab, carriage
/// return and line feed, and never other Unicode spaces, as the page's fake API
/// does, so the server and the page store the same text.
const trimmed_bytes = " \t\r\n";

/// A ticket's name as stored: `text` trimmed, refused when nothing is left
/// (`Blank`) or when more than `limits.name_chars_max` characters are
/// (`TooLong`). Characters are Unicode code points. `text` is valid UTF-8: the
/// HTTP layer refuses anything else as malformed. The result is a slice of
/// `text`, not a copy.
pub fn clean_name(text: []const u8) error{ Blank, TooLong }![]const u8 {
    const name = try trim_filled(text, limits.name_chars_max);
    std.debug.assert(name.len <= limits.name_bytes_max);
    return name;
}

/// A ticket's description as stored: `text` trimmed, which may leave it empty,
/// refused when more than `limits.description_chars_max` characters are left
/// (`TooLong`). As for `clean_name`: characters are Unicode code points, `text`
/// is valid UTF-8, and the result is a slice of `text`, not a copy.
pub fn clean_description(text: []const u8) error{TooLong}![]const u8 {
    const description = try trim_within(text, limits.description_chars_max);
    std.debug.assert(description.len <= limits.description_bytes_max);
    return description;
}

/// A comment as stored: `text` trimmed, refused when nothing is left
/// (`Blank`) or when more than `limits.comment_chars_max` characters are
/// (`TooLong`). As for `clean_name`: characters are Unicode code points, `text`
/// is valid UTF-8, and the result is a slice of `text`, not a copy.
pub fn clean_comment(text: []const u8) error{ Blank, TooLong }![]const u8 {
    const comment = try trim_filled(text, limits.comment_chars_max);
    std.debug.assert(comment.len <= limits.comment_bytes_max);
    return comment;
}

/// A decision's question as stored: `text` trimmed, refused when nothing is
/// left (`Blank`) or when more than `limits.question_chars_max` characters are
/// (`TooLong`). As for `clean_name`: characters are Unicode code points, `text`
/// is valid UTF-8, and the result is a slice of `text`, not a copy.
pub fn clean_question(text: []const u8) error{ Blank, TooLong }![]const u8 {
    const question = try trim_filled(text, limits.question_chars_max);
    std.debug.assert(question.len <= limits.question_bytes_max);
    return question;
}

/// An option's label as stored, as `clean_question` but within
/// `limits.option_label_chars_max`.
pub fn clean_option_label(text: []const u8) error{ Blank, TooLong }![]const u8 {
    const label = try trim_filled(text, limits.option_label_chars_max);
    std.debug.assert(label.len <= limits.option_label_bytes_max);
    return label;
}

/// An option's one-line cost as stored, as `clean_question` but within
/// `limits.option_cost_chars_max`. Every option says what it costs, so a blank
/// cost is refused too.
pub fn clean_option_cost(text: []const u8) error{ Blank, TooLong }![]const u8 {
    const cost = try trim_filled(text, limits.option_cost_chars_max);
    std.debug.assert(cost.len <= limits.option_cost_bytes_max);
    return cost;
}

/// An "Other" answer to a decision as stored, as `clean_question` but within
/// `limits.other_answer_chars_max`.
pub fn clean_other_answer(text: []const u8) error{ Blank, TooLong }![]const u8 {
    const answer = try trim_filled(text, limits.other_answer_chars_max);
    std.debug.assert(answer.len <= limits.other_answer_bytes_max);
    return answer;
}

/// A decided decision's note as stored: `text` trimmed, which may leave it
/// empty, refused when more than `limits.decision_note_chars_max` characters
/// are left (`TooLong`). As for `clean_description`.
pub fn clean_decision_note(text: []const u8) error{TooLong}![]const u8 {
    const note = try trim_within(text, limits.decision_note_chars_max);
    std.debug.assert(note.len <= limits.decision_note_bytes_max);
    return note;
}

/// Whether `text` has none of the white space the API trims at either end: true
/// for any text a `clean_` function gave back.
pub fn is_trimmed(text: []const u8) bool {
    return std.mem.trim(u8, text, trimmed_bytes).len == text.len;
}

/// `text` trimmed, refused as `Blank` when nothing is left and as `TooLong`
/// when more than `chars_max` code points are.
fn trim_filled(text: []const u8, chars_max: u32) error{ Blank, TooLong }![]const u8 {
    const trimmed = try trim_within(text, chars_max);
    if (trimmed.len == 0) return error.Blank;
    std.debug.assert(trimmed.len >= 1);
    std.debug.assert(trimmed.len <= chars_max * 4);
    return trimmed;
}

/// `text` trimmed, refused as `TooLong` when more than `chars_max` code points
/// are left.
fn trim_within(text: []const u8, chars_max: u32) error{TooLong}![]const u8 {
    std.debug.assert(std.unicode.utf8ValidateSlice(text));
    std.debug.assert(chars_max >= 1);
    const trimmed = std.mem.trim(u8, text, trimmed_bytes);
    // A code point takes at most 4 bytes, so more bytes than that many code
    // points allow means too many code points; checking first bounds the count.
    const bytes_max: u32 = chars_max * 4;
    if (trimmed.len > bytes_max) return error.TooLong;
    // `text` is valid UTF-8 (asserted above), and trimming ASCII bytes from the
    // ends never splits a sequence, so the count cannot fail.
    const chars: u32 = @intCast(std.unicode.utf8CountCodepoints(trimmed) catch unreachable);
    if (chars > chars_max) return error.TooLong;
    if (trimmed.len > 0) {
        std.debug.assert(std.mem.indexOfScalar(u8, trimmed_bytes, trimmed[0]) == null);
        const last = trimmed[trimmed.len - 1];
        std.debug.assert(std.mem.indexOfScalar(u8, trimmed_bytes, last) == null);
    } else {
        // Nothing was left after the trim.
    }
    return trimmed;
}

test "cleaned text is trimmed, and text with white space at an end is not" {
    try std.testing.expect(is_trimmed(try clean_option_label(" Keep it\n")));
    try std.testing.expect(is_trimmed(""));
    try std.testing.expect(!is_trimmed("Keep it "));
    try std.testing.expect(!is_trimmed("\tKeep it"));
}

test "a name is trimmed of ASCII white space only" {
    try std.testing.expectEqualStrings("Login page", try clean_name(" \t\r\nLogin page\n "));
    // A no-break space (U+00A0) is not trimmed, as in the page's fake API.
    try std.testing.expectEqualStrings("\u{a0}Login\u{a0}", try clean_name("\u{a0}Login\u{a0}"));
}

test "a blank name is refused" {
    for ([_][]const u8{ "", " ", " \t\r\n " }) |text| {
        try std.testing.expectError(error.Blank, clean_name(text));
    }
}

// Checks three things at the limit: the count is of code points (a byte count
// would refuse 32 "é", at 2 bytes each), the trim comes before the count, and
// 32 characters of 4 bytes each (the most bytes a kept name can have) pass.
test "a name of 32 characters is kept and 33 is too long" {
    const thirty_two = comptime repeated("é", 32);
    try std.testing.expectEqualStrings(thirty_two, try clean_name(thirty_two));
    try std.testing.expectError(error.TooLong, clean_name(comptime repeated("é", 33)));
    try std.testing.expectEqualStrings(thirty_two, try clean_name(" " ++ thirty_two ++ "\n"));
    const widest = comptime repeated("😀", 32);
    try std.testing.expectEqualStrings(widest, try clean_name(widest));
    try std.testing.expectError(error.TooLong, clean_name(comptime repeated("😀", 33)));
}

test "a description keeps its line breaks and loses only its ends" {
    const text = "\n  Users sign in with their email.\n\nNeeds a reset email.  \t";
    const kept = "Users sign in with their email.\n\nNeeds a reset email.";
    try std.testing.expectEqualStrings(kept, try clean_description(text));
}

test "a description of only white space is empty" {
    try std.testing.expectEqualStrings("", try clean_description(" \r\n\t "));
    try std.testing.expectEqualStrings("", try clean_description(""));
}

// The same three checks as for names, at 4,000 characters.
test "a description of 4,000 characters is kept and 4,001 is too long" {
    const full = comptime repeated("é", 4_000);
    try std.testing.expectEqualStrings(full, try clean_description(full));
    try std.testing.expectError(error.TooLong, clean_description(comptime repeated("é", 4_001)));
    try std.testing.expectEqualStrings(full, try clean_description(" " ++ full ++ "\n"));
    const widest = comptime repeated("😀", 4_000);
    try std.testing.expectEqualStrings(widest, try clean_description(widest));
    try std.testing.expectError(error.TooLong, clean_description(comptime repeated("😀", 4_001)));
}

// A comment is trimmed as a name is and keeps its line breaks inside; text
// that trims to nothing is `Blank`.
test "a comment is trimmed, keeps its line breaks, and may not be blank" {
    const text = "  Looks good\nShip it \n";
    try std.testing.expectEqualStrings("Looks good\nShip it", try clean_comment(text));
    for ([_][]const u8{ "", "   ", " \n ", "\t\r\n" }) |blank| {
        try std.testing.expectError(error.Blank, clean_comment(blank));
    }
}

// The limit counts code points, so the widest characters (four bytes) reach
// it as the narrow ones do.
test "a comment of 2,000 characters is kept and 2,001 is too long" {
    const full = comptime repeated("😀", 2_000);
    try std.testing.expectEqualStrings(full, try clean_comment(full));
    try std.testing.expectEqualStrings(full, try clean_comment(" " ++ full ++ "\n"));
    try std.testing.expectError(error.TooLong, clean_comment(comptime repeated("😀", 2_001)));
    try std.testing.expectError(error.TooLong, clean_comment(comptime repeated("x", 2_001)));
}

// Each text of a decision: trimmed, kept at its limit, `TooLong` one past it
// (counted in code points), and, but for the note, `Blank` when only white
// space is given. Line breaks inside are kept.
test "each text of a decision is trimmed and kept within its limit" {
    const Clean = *const fn ([]const u8) error{ Blank, TooLong }![]const u8;
    const Case = struct { clean: Clean, chars_max: u32 };
    const cases = [_]Case{
        .{ .clean = clean_question, .chars_max = limits.question_chars_max },
        .{ .clean = clean_option_label, .chars_max = limits.option_label_chars_max },
        .{ .clean = clean_option_cost, .chars_max = limits.option_cost_chars_max },
        .{ .clean = clean_other_answer, .chars_max = limits.other_answer_chars_max },
    };
    // Long enough for one past the largest of the four limits.
    const chars_max: u32 = comptime @max(
        limits.question_chars_max,
        limits.option_label_chars_max,
        limits.option_cost_chars_max,
        limits.other_answer_chars_max,
    );
    const widest = comptime repeated("😀", chars_max + 1);
    // The full text with a space before it and a line feed after it, to show
    // the trim comes before the count.
    var padded_buffer: [chars_max * 4 + 2]u8 = undefined;
    for (cases) |case| {
        const full = widest[0 .. case.chars_max * 4];
        try std.testing.expectEqualStrings(full, try case.clean(full));
        padded_buffer[0] = ' ';
        @memcpy(padded_buffer[1..][0..full.len], full);
        padded_buffer[full.len + 1] = '\n';
        try std.testing.expectEqualStrings(full, try case.clean(padded_buffer[0 .. full.len + 2]));
        try std.testing.expectEqualStrings("Pick A\nor B", try case.clean(" Pick A\nor B\t"));
        const over = widest[0 .. (case.chars_max + 1) * 4];
        try std.testing.expectError(error.TooLong, case.clean(over));
        for ([_][]const u8{ "", " ", " \t\r\n " }) |blank| {
            try std.testing.expectError(error.Blank, case.clean(blank));
        }
    }
}

test "a decision's note may be empty, and 2,000 characters is its limit" {
    try std.testing.expectEqualStrings("", try clean_decision_note(" \r\n\t "));
    try std.testing.expectEqualStrings("Chosen for speed.\nSee TL-3.", try clean_decision_note(
        "  Chosen for speed.\nSee TL-3.\n",
    ));
    const full = comptime repeated("😀", limits.decision_note_chars_max);
    try std.testing.expectEqualStrings(full, try clean_decision_note(full));
    const over = comptime repeated("😀", limits.decision_note_chars_max + 1);
    try std.testing.expectError(error.TooLong, clean_decision_note(over));
}

/// `piece` written `count` times, for tests of long text. Call it at comptime.
pub fn repeated(comptime piece: []const u8, comptime count: u32) *const [piece.len * count]u8 {
    @setEvalBranchQuota(count * 10 + 1_000);
    comptime var whole: [piece.len * count]u8 = undefined;
    comptime var index: u32 = 0;
    inline while (index < count) : (index += 1) {
        @memcpy(whole[index * piece.len ..][0..piece.len], piece);
    }
    const result = whole;
    return &result;
}
