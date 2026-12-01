//! The search rules, apart from any storage (the plan's "The search rules"):
//! the query and its words, the index queries that find candidates, whether a
//! field's text matches and where, and the snippet. Every offset and length
//! here counts code points, as the API does.

const std = @import("std");
const limits = @import("limits.zig");
const fold = @import("fold.zig");
const text_rules = @import("text.zig");

/// A run of code points in a text, `[start, end)`.
pub const Mark = struct { start: u32, end: u32 };

/// The most words a query holds: words are apart by at least one character,
/// so half the characters, rounded up.
pub const word_count_max: u32 =
    std.math.divCeil(u32, limits.search_query_chars_max, 2) catch unreachable; // 2 is not 0.
/// The shortest word the index can find: one trigram.
pub const word_chars_indexed_min: u32 = 3;
/// The shortest word that also matches with one character more in the text.
pub const word_chars_missing_min: u32 = 5;
/// The shortest word that also matches with one character different.
pub const word_chars_wrong_min: u32 = 6;
/// The characters before the first mark that a snippet keeps.
pub const snippet_lead_chars: u32 = 40;
/// The longest text a field holds, in code points: a description.
pub const field_chars_max: u32 = limits.description_chars_max;
/// The bytes of the longest index query `Query.index_query` writes.
pub const index_query_bytes_max: u32 = 2048;

/// The ASCII characters that end a word.
const separators = " \t\r\n";

comptime {
    // A wrong letter in the middle of a 5-character word leaves no trigram, so
    // the index could not find it (rule 3).
    std.debug.assert(word_chars_wrong_min == word_chars_indexed_min + 3);
    std.debug.assert(word_chars_missing_min == word_chars_indexed_min + 2);
    std.debug.assert(limits.search_query_chars_min == word_chars_indexed_min);
    std.debug.assert(limits.search_snippet_chars_max > snippet_lead_chars);
    // Every field's text fits the folding buffer.
    std.debug.assert(limits.name_chars_max <= field_chars_max);
    std.debug.assert(limits.comment_chars_max <= field_chars_max);
    // The longest index query: the column filter, then for each word its two
    // halves (at most its length and 3 more code points between them, each
    // code point 4 bytes, a quote doubled to 2), their 4 quotes, " OR ", the
    // brackets and " AND ".
    const filter_bytes = "description : ()".len;
    const word_bytes_extra = 4 + " OR ".len + "()".len + " AND ".len;
    const words_bytes = 4 * (limits.search_query_chars_max + 3 * word_count_max) +
        word_bytes_extra * word_count_max;
    std.debug.assert(index_query_bytes_max >= filter_bytes + words_bytes);
}

/// A search query, trimmed, folded to lower case and split into words.
pub const Query = struct {
    /// The folded query's code points; each word is a run of them.
    code_points: [limits.search_query_chars_max]u21,
    words: [word_count_max]Mark,
    word_count: u32,

    /// Reads `text` as rule 1 says: trimmed as a name is and refused past 100
    /// characters. False when it gives no results: under 3 characters, or with
    /// no word the index can find (3 or more characters). `text` is valid UTF-8.
    pub fn parse(query: *Query, text: []const u8) error{TooLong}!bool {
        std.debug.assert(std.unicode.utf8ValidateSlice(text));
        // A query that gives no results holds no words, not the last query's.
        query.word_count = 0;
        const trimmed = std.mem.trim(u8, text, separators);
        const chars = std.unicode.utf8CountCodepoints(trimmed) catch unreachable; // Valid.
        if (chars > limits.search_query_chars_max) return error.TooLong;
        if (chars < limits.search_query_chars_min) return false;
        const folded = code_points_fold(trimmed, &query.code_points);
        std.debug.assert(folded.len == chars);
        var indexed = false;
        var start: u32 = 0;
        while (start < chars) {
            if (is_separator(query.code_points[start])) {
                start += 1;
                continue;
            }
            var end = start;
            while (end < chars) : (end += 1) {
                if (is_separator(query.code_points[end])) break;
            }
            std.debug.assert(query.word_count < word_count_max);
            query.words[query.word_count] = .{ .start = start, .end = end };
            query.word_count += 1;
            if (word_indexed(query.code_points[start..end])) indexed = true;
            start = end;
        }
        std.debug.assert(query.word_count >= 1);
        return indexed;
    }

    /// The code points of word `index`.
    pub fn word(query: *const Query, index: u32) []const u21 {
        std.debug.assert(index < query.word_count);
        const run = query.words[index];
        std.debug.assert(run.start < run.end);
        return query.code_points[run.start..run.end];
    }

    /// The FTS5 query that finds the rows whose `column` may match: every word
    /// the index can find as a part word, or, for `kind = .fuzzy`, a word of 5
    /// or more by either of its halves (one wrong or missing character leaves
    /// one whole). Each phrase is quoted, so no query is an FTS5 syntax error.
    /// Written into `buffer`.
    pub fn index_query(
        query: *const Query,
        column: []const u8,
        kind: Kind,
        buffer: *[index_query_bytes_max]u8,
    ) [:0]const u8 {
        std.debug.assert(column.len >= 1);
        var writer: std.Io.Writer = .fixed(buffer);
        // The bound holds the longest query; see `index_query_bytes_max`.
        index_query_write(query, column, kind, &writer) catch unreachable;
        writer.writeByte(0) catch unreachable;
        const written = writer.buffered();
        std.debug.assert(written.len > column.len);
        return written[0 .. written.len - 1 :0];
    }

    fn index_query_write(
        query: *const Query,
        column: []const u8,
        kind: Kind,
        writer: *std.Io.Writer,
    ) std.Io.Writer.Error!void {
        try writer.print("{s} : (", .{column});
        var written: u32 = 0;
        for (0..query.word_count) |index| {
            const code_points = query.word(@intCast(index));
            if (!word_indexed(code_points)) continue;
            if (written > 0) try writer.writeAll(" AND ");
            written += 1;
            if (kind == .exact) {
                try phrase_write(code_points, writer);
            } else {
                try fuzzy_phrases_write(code_points, writer);
            }
        }
        std.debug.assert(written >= 1);
        try writer.writeByte(')');
    }

    /// Writes a word for the fuzzy index query: whole when it is too short to
    /// match fuzzily, else either of its halves.
    fn fuzzy_phrases_write(
        code_points: []const u21,
        writer: *std.Io.Writer,
    ) std.Io.Writer.Error!void {
        std.debug.assert(code_points.len >= word_chars_indexed_min);
        if (code_points.len < word_chars_missing_min) {
            try phrase_write(code_points, writer);
            return;
        }
        // A wrong character before the middle leaves the second half whole,
        // and one from the middle on the first; a missing one splits the word
        // in two, and one part holds a whole half. The second half is at least
        // 3 characters.
        const length: u32 = @intCast(code_points.len);
        const half = std.math.divCeil(u32, length, 2) catch unreachable; // 2 is not 0.
        const second_start = @min(half, length - word_chars_indexed_min);
        try writer.writeByte('(');
        try phrase_write(code_points[0..half], writer);
        try writer.writeAll(" OR ");
        try phrase_write(code_points[second_start..], writer);
        try writer.writeByte(')');
    }

    /// Whether `text`, a field's folded code points, matches every word of the
    /// query (rule 4), and its marks, joined where they overlap, in order, in
    /// `marks`. Null when a word does not match.
    pub fn field_match(
        query: *const Query,
        text: []const u21,
        marks: *[word_count_max]Mark,
    ) ?Matched {
        std.debug.assert(text.len <= field_chars_max);
        std.debug.assert(query.word_count >= 1);
        var exact = true;
        for (0..query.word_count) |index| {
            const found = word_match(query.word(@intCast(index)), text) orelse return null;
            marks[index] = found.mark;
            if (!found.exact) exact = false;
        }
        const mark_count = marks_join(marks[0..query.word_count]);
        std.debug.assert(mark_count >= 1);
        return .{ .exact = exact, .mark_count = mark_count };
    }
};

/// Which index query: words found whole, or also with one character wrong or
/// missing.
pub const Kind = enum { exact, fuzzy };

/// How a field matched: every word whole (`exact`), or at least one word with
/// one character wrong or missing.
pub const Matched = struct { exact: bool, mark_count: u32 };

/// Whether the index can find `word`: 3 or more characters, none of them
/// U+0000, which ends an FTS5 query's text.
fn word_indexed(word: []const u21) bool {
    if (word.len < word_chars_indexed_min) return false;
    return std.mem.indexOfScalar(u21, word, 0) == null;
}

/// Where `word` matches in `text` (rule 3): its first whole match; else, for a
/// long enough word, the earliest match with one character wrong or missing,
/// a wrong one first at the same start.
fn word_match(word: []const u21, text: []const u21) ?struct { mark: Mark, exact: bool } {
    std.debug.assert(word.len >= 1);
    std.debug.assert(text.len <= field_chars_max);
    if (std.mem.indexOf(u21, text, word)) |start| {
        const mark: Mark = .{ .start = @intCast(start), .end = @intCast(start + word.len) };
        return .{ .mark = mark, .exact = true };
    }
    if (word.len < word_chars_missing_min) return null;
    const text_length: u32 = @intCast(text.len);
    const word_length: u32 = @intCast(word.len);
    var start: u32 = 0;
    while (start + word_length <= text_length) : (start += 1) {
        const rest = text[start..];
        const length = fuzzy_length(word, rest) orelse continue;
        return .{ .mark = .{ .start = start, .end = start + length }, .exact = false };
    }
    return null;
}

/// The length of a fuzzy match of `word` at the start of `rest`: one
/// character wrong (the word's length) before one character more (one
/// longer), or null.
fn fuzzy_length(word: []const u21, rest: []const u21) ?u32 {
    std.debug.assert(word.len >= word_chars_missing_min);
    std.debug.assert(rest.len >= word.len);
    if (wrong_found(word, rest)) return @intCast(word.len);
    if (more_found(word, rest)) return @intCast(word.len + 1);
    return null;
}

/// Whether `rest` starts with `word` with one character wrong, for a word
/// long enough to match that way.
fn wrong_found(word: []const u21, rest: []const u21) bool {
    std.debug.assert(rest.len >= word.len);
    if (word.len < word_chars_wrong_min) return false;
    return one_wrong(word, rest[0..word.len]);
}

/// Whether `rest` starts with `word` with one character more inside it.
fn more_found(word: []const u21, rest: []const u21) bool {
    std.debug.assert(word.len >= word_chars_missing_min);
    std.debug.assert(rest.len >= word.len);
    if (rest.len == word.len) return false;
    return one_more(word, rest[0 .. word.len + 1]);
}

/// Whether `window` is `word` with exactly one character different.
fn one_wrong(word: []const u21, window: []const u21) bool {
    std.debug.assert(word.len == window.len);
    var wrong: u32 = 0;
    for (word, window) |expected, found| {
        if (expected != found) wrong += 1;
        if (wrong > 1) return false;
    }
    return wrong == 1;
}

/// Whether `window` is `word` with one character more inside it: it starts
/// with the word's first part and ends with the rest.
fn one_more(word: []const u21, window: []const u21) bool {
    std.debug.assert(window.len == word.len + 1);
    const length: u32 = @intCast(word.len);
    var prefix: u32 = 0;
    while (prefix < length) : (prefix += 1) {
        if (word[prefix] != window[prefix]) break;
    }
    var suffix: u32 = 0;
    while (suffix < length) : (suffix += 1) {
        if (word[length - 1 - suffix] != window[length - suffix]) break;
    }
    // The extra character sits after `prefix` characters of the word at most,
    // and the rest of the word follows it.
    return prefix + suffix >= length;
}

/// Sorts `marks` by start and joins those that overlap (touching ones stay
/// apart), in place. Gives how many are left.
fn marks_join(marks: []Mark) u32 {
    std.debug.assert(marks.len >= 1);
    std.mem.sort(Mark, marks, {}, struct {
        fn before(_: void, first: Mark, second: Mark) bool {
            return first.start < second.start;
        }
    }.before);
    var kept: u32 = 1;
    for (marks[1..]) |mark| {
        const last = &marks[kept - 1];
        if (mark.start < last.end) {
            last.end = @max(last.end, mark.end);
        } else {
            marks[kept] = mark;
            kept += 1;
        }
    }
    std.debug.assert(kept <= marks.len);
    return kept;
}

/// The part of a text a snippet keeps, `[start, end)` in code points, and how
/// many of its marks it keeps (rule 8).
pub const Snippet = struct { range: Mark, mark_count: u32 };

/// The snippet of a text of `chars` code points with `marks` (at least one,
/// in order): the whole text when it fits, else the snippet's length from 40
/// before the first mark, kept inside the text. Keeps the marks that start
/// inside it, each cut at its end, and moves them to count from its start, in
/// place.
pub fn snippet(chars: u32, marks: []Mark) Snippet {
    std.debug.assert(marks.len >= 1);
    std.debug.assert(marks[marks.len - 1].end <= chars);
    const length = limits.search_snippet_chars_max;
    if (chars <= length) {
        return .{ .range = .{ .start = 0, .end = chars }, .mark_count = @intCast(marks.len) };
    }
    const lead_start = marks[0].start -| snippet_lead_chars;
    const start = @min(lead_start, chars - length);
    const end = start + length;
    var kept: u32 = 0;
    for (marks) |mark| {
        if (mark.start < start) continue;
        if (mark.start >= end) continue;
        marks[kept] = .{ .start = mark.start - start, .end = @min(mark.end, end) - start };
        kept += 1;
    }
    // The first mark is inside: the snippet starts at most 40 before it.
    std.debug.assert(kept >= 1);
    return .{ .range = .{ .start = start, .end = end }, .mark_count = kept };
}

/// `text` folded to lower case as code points, written into `buffer`. `text`
/// is valid UTF-8 of at most `buffer.len` code points.
pub fn code_points_fold(text: []const u8, buffer: []u21) []const u21 {
    std.debug.assert(std.unicode.utf8ValidateSlice(text));
    var view = std.unicode.Utf8View.initUnchecked(text).iterator();
    var count: u32 = 0;
    while (view.nextCodepoint()) |code_point| : (count += 1) {
        std.debug.assert(count < buffer.len);
        buffer[count] = fold.lower(code_point);
    }
    return buffer[0..count];
}

fn is_separator(code_point: u21) bool {
    if (code_point >= 128) return false;
    return std.mem.indexOfScalar(u8, separators, @intCast(code_point)) != null;
}

/// Writes `code_points` as an FTS5 string: in double quotes, a quote inside
/// doubled.
fn phrase_write(code_points: []const u21, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    std.debug.assert(code_points.len >= word_chars_indexed_min);
    try writer.writeByte('"');
    for (code_points) |code_point| {
        std.debug.assert(code_point != 0);
        if (code_point == '"') try writer.writeByte('"');
        var bytes: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(code_point, &bytes) catch unreachable; // Decoded.
        try writer.writeAll(bytes[0..length]);
    }
    try writer.writeByte('"');
}

// ---- Tests ----

/// What `field_match` found in a test: whether exact, and the marks.
const TestMatched = struct { exact: bool, marks: []const Mark };

fn test_match(query_text: []const u8, text: []const u8) !?TestMatched {
    const State = struct {
        var query: Query = undefined;
        var code_points: [field_chars_max]u21 = undefined;
        var marks: [word_count_max]Mark = undefined;
    };
    try std.testing.expect(try State.query.parse(query_text));
    const folded = code_points_fold(text, &State.code_points);
    const matched = State.query.field_match(folded, &State.marks) orelse return null;
    return .{ .exact = matched.exact, .marks = State.marks[0..matched.mark_count] };
}

test "a query is trimmed, counted in characters, folded and split into words" {
    var query: Query = undefined;
    try std.testing.expect(try query.parse("  Login\tPAGE\r\n é  "));
    try std.testing.expectEqual(3, query.word_count);
    try std.testing.expectEqualSlices(u21, &.{ 'l', 'o', 'g', 'i', 'n' }, query.word(0));
    try std.testing.expectEqualSlices(u21, &.{ 'p', 'a', 'g', 'e' }, query.word(1));
    try std.testing.expectEqualSlices(u21, &.{'é'}, query.word(2));
}

test "a query of 2 characters, or of only short words, gives no results" {
    var query: Query = undefined;
    try std.testing.expect(!try query.parse("ab"));
    try std.testing.expect(!try query.parse("  ab  "));
    try std.testing.expect(!try query.parse(""));
    try std.testing.expect(!try query.parse("a b c"));
    try std.testing.expect(try query.parse("abc"));
    try std.testing.expect(try query.parse("a bcd"));
    // U+0000 ends an FTS5 query's text, so a word that holds it is not looked
    // up, as a short word is not; it is still checked.
    try std.testing.expect(!try query.parse("ab\x00cde"));
    try std.testing.expect(try query.parse("ab\x00cde fgh"));
    // A query that gives no results keeps none of the last query's words.
    try std.testing.expect(!try query.parse("ab"));
    try std.testing.expectEqual(0, query.word_count);
}

test "a query of 100 characters is read and one of 101 is too long" {
    var query: Query = undefined;
    const longest = comptime text_rules.repeated("é", limits.search_query_chars_max);
    try std.testing.expect(try query.parse(longest));
    try std.testing.expectError(error.TooLong, query.parse(longest ++ "x"));
    try std.testing.expectEqual(0, query.word_count);
    // The trim comes before the count.
    try std.testing.expect(try query.parse(" " ++ longest ++ " "));
}

test "the index query quotes each word, so quotes and operators are plain text" {
    var query: Query = undefined;
    var buffer: [index_query_bytes_max]u8 = undefined;
    try std.testing.expect(try query.parse("say \"hi\" NOT NEAR(x) a*b ^col"));
    try std.testing.expectEqualStrings(
        "name : (\"say\" AND \"\"\"hi\"\"\" AND \"not\" AND \"near(x)\" AND \"a*b\" AND \"^col\")",
        query.index_query("name", .exact, &buffer),
    );
    // A fuzzy word is looked up by either half; a word of 3 or 4 whole.
    try std.testing.expect(try query.parse("Login ab form submitted"));
    try std.testing.expectEqualStrings(
        "comment : ((\"log\" OR \"gin\") AND \"form\" AND (\"submi\" OR \"tted\"))",
        query.index_query("comment", .fuzzy, &buffer),
    );
    try std.testing.expectEqualStrings(
        "comment : (\"login\" AND \"form\" AND \"submitted\")",
        query.index_query("comment", .exact, &buffer),
    );
}

test "the longest query's index query fits its buffer" {
    var query: Query = undefined;
    var buffer: [index_query_bytes_max]u8 = undefined;
    const quotes = comptime text_rules.repeated("\"", limits.search_query_chars_max);
    try std.testing.expect(try query.parse(quotes));
    const written = query.index_query("description", .fuzzy, &buffer);
    try std.testing.expect(written.len <= index_query_bytes_max);
}

test "a part word matches exactly, in any case, and is marked" {
    const matched = (try test_match("LOG", "The login page")).?;
    try std.testing.expect(matched.exact);
    try std.testing.expectEqualSlices(Mark, &.{.{ .start = 4, .end = 7 }}, matched.marks);
    try std.testing.expectEqual(null, try test_match("logout", "The login page"));
}

test "one wrong letter matches a word of 6 characters, not one of 5" {
    const six = (try test_match("signin", "the signon page")).?;
    try std.testing.expect(!six.exact);
    try std.testing.expectEqualSlices(Mark, &.{.{ .start = 4, .end = 10 }}, six.marks);
    try std.testing.expectEqual(null, try test_match("lagin", "the login page"));
}

test "one missing letter matches a word of 5 characters, not one of 4" {
    const four = (try test_match("logn", "the login page"));
    try std.testing.expectEqual(null, four);
    const matched = (try test_match("logon", "the logoon page")).?;
    try std.testing.expect(!matched.exact);
    try std.testing.expectEqualSlices(Mark, &.{.{ .start = 4, .end = 10 }}, matched.marks);
    const missing = (try test_match("lgin", "the login page"));
    try std.testing.expectEqual(null, missing);
    const longer = (try test_match("lgins", "the logins page")).?;
    try std.testing.expectEqualSlices(Mark, &.{.{ .start = 4, .end = 10 }}, longer.marks);
}

test "an exact match anywhere wins, then the earliest fuzzy one, a wrong letter first" {
    const exact = (try test_match("submit", "submot then submit")).?;
    try std.testing.expect(exact.exact);
    try std.testing.expectEqualSlices(Mark, &.{.{ .start = 12, .end = 18 }}, exact.marks);
    // "abcdef" in "abcdeXf": a wrong letter at [0, 6) before a missing one at [0, 7).
    const wrong_first = (try test_match("abcdef", "abcdeXf")).?;
    try std.testing.expectEqualSlices(Mark, &.{.{ .start = 0, .end = 6 }}, wrong_first.marks);
}

test "every word must match, and the marks are in order, overlaps joined, touching kept" {
    try std.testing.expectEqual(null, try test_match("login zebra", "the login page"));
    const matched = (try test_match("page login log", "the login page")).?;
    try std.testing.expect(matched.exact);
    try std.testing.expectEqualSlices(Mark, &.{
        .{ .start = 4, .end = 9 },
        .{ .start = 10, .end = 14 },
    }, matched.marks);
    const touching = (try test_match("abc def", "abcdef")).?;
    try std.testing.expectEqualSlices(Mark, &.{
        .{ .start = 0, .end = 3 },
        .{ .start = 3, .end = 6 },
    }, touching.marks);
    // A short word is checked beside a long one, exactly.
    try std.testing.expect(try test_match("in login", "the login page") != null);
    try std.testing.expectEqual(null, try test_match("zq login", "the login page"));
}

test "marks count code points, after é and 🙂, and İ matches i" {
    const matched = (try test_match("login", "é🙂 Login")).?;
    try std.testing.expectEqualSlices(Mark, &.{.{ .start = 3, .end = 8 }}, matched.marks);
    const dotted = (try test_match("istanbul", "From İstanbul")).?;
    try std.testing.expect(dotted.exact);
    try std.testing.expectEqualSlices(Mark, &.{.{ .start = 5, .end = 13 }}, dotted.marks);
}

test "a snippet is the whole text when it fits, else 160 characters from 40 before the first mark" {
    var marks = [_]Mark{.{ .start = 10, .end = 15 }};
    const whole: Snippet = .{ .range = .{ .start = 0, .end = 160 }, .mark_count = 1 };
    try std.testing.expectEqual(whole, snippet(160, &marks));

    var middle = [_]Mark{
        .{ .start = 100, .end = 105 },
        .{ .start = 250, .end = 300 },
        .{ .start = 400, .end = 405 },
    };
    const cut = snippet(1000, &middle);
    const expected_cut: Snippet = .{ .range = .{ .start = 60, .end = 220 }, .mark_count = 1 };
    try std.testing.expectEqual(expected_cut, cut);
    const kept = middle[0..cut.mark_count];
    try std.testing.expectEqualSlices(Mark, &.{.{ .start = 40, .end = 45 }}, kept);

    // A mark that starts inside is cut at the end.
    var long = [_]Mark{ .{ .start = 50, .end = 55 }, .{ .start = 150, .end = 200 } };
    const ends = snippet(1000, &long);
    const expected_ends: Snippet = .{ .range = .{ .start = 10, .end = 170 }, .mark_count = 2 };
    try std.testing.expectEqual(expected_ends, ends);
    try std.testing.expectEqualSlices(Mark, &.{
        .{ .start = 40, .end = 45 },
        .{ .start = 140, .end = 160 },
    }, long[0..ends.mark_count]);
}

test "a snippet near either end of the text stays inside it" {
    var start = [_]Mark{.{ .start = 5, .end = 9 }};
    const from_start: Snippet = .{ .range = .{ .start = 0, .end = 160 }, .mark_count = 1 };
    try std.testing.expectEqual(from_start, snippet(500, &start));
    var end = [_]Mark{.{ .start = 490, .end = 495 }};
    const near_end = snippet(500, &end);
    const expected_near_end: Snippet = .{ .range = .{ .start = 340, .end = 500 }, .mark_count = 1 };
    try std.testing.expectEqual(expected_near_end, near_end);
    try std.testing.expectEqualSlices(Mark, &.{.{ .start = 150, .end = 155 }}, end[0..1]);
}
