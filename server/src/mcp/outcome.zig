//! What a tool's call gives, and how it is written as the call's result: the
//! value as `structuredContent` and, as the spec asks, the same JSON as the
//! text; a removal as a sentence; a refusal as an error result
//! (`isError: true`) with a plain sentence and its code's JSON, and bad
//! arguments as one with a plain sentence alone, so the agent can correct
//! itself.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const api = @import("api");

const Json = api.answer.Json;

/// What a tool's call gives.
pub const Outcome = union(enum) {
    /// What its operation read or changed: the same value its route answers.
    value: Value,
    /// What it removed.
    removed: Id,
    /// The board refused it, as it refuses the route.
    refused: Refused,
    /// Its arguments are not of its shape: the sentence that says what it
    /// takes.
    bad_arguments: []const u8,

    /// A value a tool gives: what its operation filled in, in the request
    /// thread's result slot.
    pub const Value = union(enum) {
        level: *const store.levels.Level,
        column_page: *const store.levels.ColumnPage,
        ticket_trail: *const api.Worker.TicketTrail,
        ticket: *const store.Ticket,
        comment_page: *const store.levels.CommentPage,
        comment: *const store.Comment,
        decision: *const store.Decision,
        decision_page: *const store.decisions.Page,
        search_page: *const store.search.Page,

        /// Writes the value as its route answers it, through the same writers.
        fn write(value: *const Value, json: *Json) Json.Error!void {
            const indent_level = json.indent_level;
            switch (value.*) {
                .level => |level| try api.answer.level(json, level),
                .column_page => |page| try api.answer.column_page(json, page),
                .ticket_trail => |trail| {
                    try api.answer.ticket_with_trail(json, &trail.ticket, &trail.trail);
                },
                .ticket => |ticket| try api.answer.ticket(json, ticket),
                .comment_page => |page| try api.answer.comment_page(json, page),
                .comment => |comment| try api.answer.comment(json, comment),
                .decision => |decision| try api.answer.decision(json, decision),
                .decision_page => |page| try api.answer.decision_page(json, page),
                .search_page => |page| try api.answer.search_page(json, page),
            }
            std.debug.assert(json.indent_level == indent_level);
        }

        /// Writes the value's JSON as one JSON string: written a second
        /// time, through a writer that escapes it on its way, so no buffer
        /// holds it whole (a page of comments can be 400 KB).
        fn write_text(value: *const Value, json: *Json) Json.Error!void {
            var escape_buffer: [escape_buffer_bytes]u8 = undefined;
            var escaper: Escaper = undefined;
            escaper.init(json.writer, &escape_buffer);
            try json.beginWriteRaw();
            try json.writer.writeByte('"');
            var inner: Json = .{ .writer = &escaper.writer, .options = api.answer.options };
            try value.write(&inner);
            try escaper.writer.flush();
            try json.writer.writeByte('"');
            json.endWriteRaw();
            std.debug.assert(escaper.writer.end == 0);
        }
    };

    /// What a call is about: a ticket or a comment, by its number.
    pub const Id = union(enum) {
        ticket: u32,
        comment: u32,
        decision: u32,

        /// Writes the ID, such as `TL-4`, `C-9` or `D-3`.
        pub fn format(id: *const Id, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            switch (id.*) {
                .ticket => |number| {
                    std.debug.assert(number >= 1);
                    var buffer: [board.ticket_id.id_bytes_max]u8 = undefined;
                    try writer.writeAll(board.ticket_id.format(number, &buffer));
                },
                .comment => |number| {
                    std.debug.assert(number >= 1);
                    var buffer: [board.comment_id.id_bytes_max]u8 = undefined;
                    try writer.writeAll(board.comment_id.format(number, &buffer));
                },
                .decision => |number| {
                    std.debug.assert(number >= 1);
                    var buffer: [board.decision_id.id_bytes_max]u8 = undefined;
                    try writer.writeAll(board.decision_id.format(number, &buffer));
                },
            }
        }
    };

    /// A refusal, and the ID the call was about when there is one: null when
    /// the ID given was not one (`invalid_id`), or at the top level.
    pub const Refused = struct {
        refusal: board.refusal.Refusal,
        id: ?Id,

        /// The longest refusal's code as JSON, `{"code":"..."}`.
        const code_json_bytes_max: u32 = longest: {
            var code_bytes_max: u32 = 0;
            for (board.refusal.order) |refusal| {
                code_bytes_max = @max(code_bytes_max, board.refusal.code(refusal).len);
            }
            break :longest "{\"code\":\"\"}".len + code_bytes_max;
        };

        /// The refusal's code as JSON, `{"code":"..."}`, in `buffer`: the
        /// structured content, and a text block of its own. The codes are
        /// plain `a-z` and `_`, so none needs escaping.
        fn code_json(refused: *const Refused, buffer: *[code_json_bytes_max]u8) []const u8 {
            const code = board.refusal.code(refused.refusal);
            for (code) |character| {
                if (character != '_') std.debug.assert(std.ascii.isLower(character));
            }
            // The buffer holds the longest code.
            const code_format = "{{\"code\":\"{s}\"}}";
            const text = std.fmt.bufPrint(buffer, code_format, .{code}) catch unreachable;
            std.debug.assert(text.len <= code_json_bytes_max);
            return text;
        }

        /// The plain sentence for the refusal, in `buffer`.
        fn sentence(refused: *const Refused, buffer: *[sentence_bytes_max]u8) []const u8 {
            if (refused.refusal == error.InvalidId) std.debug.assert(refused.id == null);
            var writer: std.Io.Writer = .fixed(buffer);
            // Each sentence fits, with the longest ID; see the test.
            writer.print("{f}", .{refused}) catch unreachable;
            const text = writer.buffered();
            std.debug.assert(text.len >= 1);
            std.debug.assert(text[text.len - 1] == '.');
            return text;
        }

        /// Writes the plain sentence for the refusal, naming its ID when it
        /// has one.
        pub fn format(refused: *const Refused, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            const end_before = writer.end;
            const named: Named = .{ .id = &refused.id };
            switch (refused.refusal) {
                error.InvalidId => try writer.writeAll(
                    "That is not an ID: a ticket's is like TL-4, a comment's like C-9, " ++
                        "a decision's like D-3.",
                ),
                error.NotFound => try writer.print("{f} is not on the board.", .{named}),
                error.Blank => try writer.writeAll("The name or text is blank."),
                error.TooLong => try writer.writeAll(too_long_sentence),
                error.BadSchedule => try writer.writeAll(
                    "The dates are not real dates, or the start is after the due date.",
                ),
                error.BadPosition => try writer.writeAll(
                    "The index is below 0 or past the bottom of the column.",
                ),
                error.BadOptions => try writer.print(
                    "A decision offers {d} to {d} options, exactly one of them " ++
                        "recommended, each with its own label.",
                    .{
                        board.limits.decision_option_count_min,
                        board.limits.decision_option_count_max,
                    },
                ),
                error.BadAnswer => try writer.writeAll(
                    "The answer names an option the decision does not have.",
                ),
                error.BadColour => try writer.writeAll(
                    "The colour is not one of " ++ colour_names ++ ".",
                ),
                error.HasSubTickets => try writer.print(
                    "{f} has sub-tickets, so it can't be removed.",
                    .{named},
                ),
                error.AlreadyDecided => try writer.print(
                    "{f} is already decided with another answer; reopen it first.",
                    .{named},
                ),
                error.TicketLimit => try writer.writeAll(
                    "The board holds as many tickets as it can.",
                ),
                error.DepthLimit => try writer.print(
                    "{f} is at the deepest level, so it can't have sub-tickets.",
                    .{named},
                ),
                error.CommentLimit => try writer.print(
                    "The board, or {f}, holds as many comments as it can.",
                    .{named},
                ),
                error.DecisionLimit => try writer.writeAll(
                    "The board holds as many decisions as it can.",
                ),
            }
            std.debug.assert(writer.end > end_before);
        }

        /// The ID a sentence names, or "It" when there is none.
        const Named = struct {
            id: *const ?Id,

            pub fn format(named: *const Named, writer: *std.Io.Writer) std.Io.Writer.Error!void {
                const end_before = writer.end;
                if (named.id.*) |*id| {
                    try id.format(writer);
                } else {
                    try writer.writeAll("It");
                }
                std.debug.assert(writer.end > end_before);
            }
        };
    };

    /// Writes the call's result members: `content` with its text blocks, and
    /// `structuredContent` and `isError` when they apply. A value's text is
    /// its JSON; a refusal has two blocks, its sentence and its code's JSON,
    /// as a client may show the agent the text alone.
    pub fn write(outcome: *const Outcome, json: *Json) Json.Error!void {
        // Inside the result, inside the message.
        std.debug.assert(json.indent_level >= 2);
        const indent_level = json.indent_level;
        try json.objectField("content");
        try json.beginArray();
        switch (outcome.*) {
            .value => |*value| {
                try write_block_begin(json);
                try value.write_text(json);
                try json.endObject();
            },
            .removed => |*removed| {
                var buffer: [sentence_bytes_max]u8 = undefined;
                var sentence: std.Io.Writer = .fixed(&buffer);
                // The longest ID fits the buffer with room to spare.
                sentence.print("Removed {f}.", .{removed}) catch unreachable;
                try write_block(json, sentence.buffered());
            },
            .refused => |*refused| {
                var buffer: [sentence_bytes_max]u8 = undefined;
                try write_block(json, refused.sentence(&buffer));
                var code_buffer: [Refused.code_json_bytes_max]u8 = undefined;
                try write_block(json, refused.code_json(&code_buffer));
            },
            .bad_arguments => |sentence| try write_block(json, sentence),
        }
        try json.endArray();
        switch (outcome.*) {
            .value => |*value| {
                try json.objectField("structuredContent");
                try value.write(json);
            },
            .removed => {},
            .refused => |*refused| {
                var code_buffer: [Refused.code_json_bytes_max]u8 = undefined;
                try json.objectField("structuredContent");
                try json.beginWriteRaw();
                try json.writer.writeAll(refused.code_json(&code_buffer));
                json.endWriteRaw();
                try json.objectField("isError");
                try json.write(true);
            },
            .bad_arguments => {
                try json.objectField("isError");
                try json.write(true);
            },
        }
        std.debug.assert(json.indent_level == indent_level);
    }

    /// Opens a text block, up to its `text` member's value.
    fn write_block_begin(json: *Json) Json.Error!void {
        const indent_level = json.indent_level;
        try json.beginObject();
        try json.objectField("type");
        try json.write("text");
        try json.objectField("text");
        std.debug.assert(json.indent_level == indent_level + 1);
    }

    /// Writes a text block with `text`.
    fn write_block(json: *Json, text: []const u8) Json.Error!void {
        std.debug.assert(text.len >= 1);
        try write_block_begin(json);
        try json.write(text);
        try json.endObject();
    }
};

/// Room for the longest sentence written: the `TooLong` sentence (asserted
/// below), or one with the longest ID (see the test).
const sentence_bytes_max: u32 = 256;
/// The `TooLong` sentence: every text's limit, as a caller cannot tell from
/// the code which of its texts was too long.
const too_long_sentence = std.fmt.comptimePrint(
    "The text is too long: a name takes {d} characters, a description {d}, " ++
        "a comment {d}, a search {d}, a question {d}, an option's label {d} " ++
        "and its cost {d}, an answer in words {d} and a note {d}.",
    .{
        board.limits.name_chars_max,
        board.limits.description_chars_max,
        board.limits.comment_chars_max,
        board.limits.search_query_chars_max,
        board.limits.question_chars_max,
        board.limits.option_label_chars_max,
        board.limits.option_cost_chars_max,
        board.limits.other_answer_chars_max,
        board.limits.decision_note_chars_max,
    },
);

comptime {
    std.debug.assert(too_long_sentence.len <= sentence_bytes_max);
}

/// The colours' API names, as "red, orange, ..., purple", built from
/// `board.Colour` so the `BadColour` sentence names every one.
const colour_names = names: {
    var text: []const u8 = "";
    for (std.enums.values(board.Colour), 0..) |colour, index| {
        if (index > 0) text = text ++ ", ";
        text = text ++ colour.name();
    }
    break :names text;
};
/// The escaper's own buffer: what it holds before it escapes it on.
const escape_buffer_bytes: u32 = 256;

/// A writer that escapes what it is given as a JSON string's characters and
/// passes it on to `target`. Non-ASCII text is passed as it is (the answers'
/// `escape_unicode` is false), so a character split between two writes is
/// still whole when both are through.
const Escaper = struct {
    target: *std.Io.Writer,
    writer: std.Io.Writer,

    /// Sets the escaper up in place, as its writer is found from itself.
    fn init(escaper: *Escaper, target: *std.Io.Writer, buffer: []u8) void {
        std.debug.assert(buffer.len >= 1);
        escaper.* = .{
            .target = target,
            .writer = .{
                .vtable = &.{
                    .drain = drain,
                    .sendFile = std.Io.Writer.unimplementedSendFile,
                    .flush = std.Io.Writer.defaultFlush,
                    .rebase = std.Io.Writer.defaultRebase,
                },
                .buffer = buffer,
            },
        };
        std.debug.assert(escaper.writer.end == 0);
    }

    fn drain(
        writer: *std.Io.Writer,
        data: []const []const u8,
        splat: usize,
    ) std.Io.Writer.Error!usize {
        std.debug.assert(data.len >= 1);
        const escaper: *Escaper = @alignCast(@fieldParentPtr("writer", writer));
        try drain_escape(escaper.target, writer.buffered());
        writer.end = 0;
        var consumed_bytes: usize = 0;
        for (data[0 .. data.len - 1]) |bytes| {
            try drain_escape(escaper.target, bytes);
            consumed_bytes += bytes.len;
        }
        const last = data[data.len - 1];
        for (0..splat) |_| try drain_escape(escaper.target, last);
        consumed_bytes += last.len * splat;
        std.debug.assert(writer.end == 0);
        return consumed_bytes;
    }

    fn drain_escape(target: *std.Io.Writer, bytes: []const u8) std.Io.Writer.Error!void {
        std.debug.assert(!api.answer.options.escape_unicode);
        try std.json.Stringify.encodeJsonStringChars(bytes, api.answer.options, target);
    }
};

/// The buffer the tests write a result into.
const test_answer_bytes: u32 = 8 * 1024;

/// Writes `outcome` as a result's members into `buffer`, and gives the text.
fn test_write(outcome: *const Outcome, buffer: *[test_answer_bytes]u8) ![]const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    var json: Json = .{ .writer = &writer, .options = api.answer.options };
    try json.beginObject();
    try json.objectField("result");
    try json.beginObject();
    try outcome.write(&json);
    try json.endObject();
    try json.endObject();
    return writer.buffered();
}

/// Writes `outcome` as a result's members and checks them.
fn expect_outcome(comptime expected: []const u8, outcome: *const Outcome) !void {
    var buffer: [test_answer_bytes]u8 = undefined;
    const written = try test_write(outcome, &buffer);
    try std.testing.expectEqualStrings("{\"result\":" ++ expected ++ "}", written);
}

/// A text block with `text` (JSON string contents).
fn test_content(comptime text: []const u8) []const u8 {
    return "{\"content\":[{\"type\":\"text\",\"text\":\"" ++ text ++ "\"}]";
}

fn test_comment(comment: *store.Comment, words: []const u8) void {
    comment.* = .{
        .number = 9,
        .ticket = 4,
        .text_buffer = undefined,
        .text_bytes = @intCast(words.len),
        .at = "2026-11-23T10:00:00.000Z".*,
    };
    @memcpy(comment.text_buffer[0..words.len], words);
}

// The text is the structured content's JSON, escaped as a JSON string: a
// quote, a line break and a backslash in the comment are escaped twice.
test "a value is the structured content and the same JSON as text" {
    var comment: store.Comment = undefined;
    test_comment(&comment, "A \"b\"\n\\");
    const structured =
        \\{"id":"C-9","ticketId":"TL-4","text":"A \"b\"\n\\","at":"2026-11-23T10:00:00.000Z"}
    ;
    const text =
        \\{\"id\":\"C-9\",\"ticketId\":\"TL-4\",\"text\":\"A \\\"b\\\"\\n\\\\\",
    ++
        \\\"at\":\"2026-11-23T10:00:00.000Z\"}
    ;
    try expect_outcome(
        test_content(text) ++ ",\"structuredContent\":" ++ structured ++ "}",
        &.{ .value = .{ .comment = &comment } },
    );
}

// A comment longer than the escaper's buffer, with quotes, line breaks and
// two-byte characters on each side of its edges, goes through the escaper's
// drain, not only its flush: the text, read back, is the structured content.
test "a value longer than the escaper's buffer is escaped whole" {
    const piece = "\"é\n\\x";
    var words: [6 * escape_buffer_bytes / piece.len * piece.len]u8 = undefined;
    for (0..words.len / piece.len) |index| {
        @memcpy(words[index * piece.len ..][0..piece.len], piece);
    }
    var comment: store.Comment = undefined;
    test_comment(&comment, &words);
    var buffer: [test_answer_bytes]u8 = undefined;
    const written = try test_write(&.{ .value = .{ .comment = &comment } }, &buffer);

    const allocator = std.testing.allocator;
    const Result = struct {
        result: struct {
            content: []const struct { type: []const u8, text: []const u8 },
            structuredContent: std.json.Value,
        },
    };
    const parsed = try std.json.parseFromSlice(Result, allocator, written, .{
        .duplicate_field_behavior = .@"error",
        .ignore_unknown_fields = false,
        .allocate = .alloc_always,
    });
    defer parsed.deinit();

    const text = parsed.value.result.content[0].text;
    const structured = try std.json.Stringify.valueAlloc(
        allocator,
        parsed.value.result.structuredContent,
        api.answer.options,
    );
    defer allocator.free(structured);

    try std.testing.expectEqualStrings(structured, text);
    try std.testing.expect(text.len > escape_buffer_bytes);
}

test "a removal is a sentence with no structured content" {
    try expect_outcome(test_content("Removed TL-3.") ++ "}", &.{ .removed = .{ .ticket = 3 } });
    try expect_outcome(test_content("Removed C-12.") ++ "}", &.{ .removed = .{ .comment = 12 } });
}

// A refusal's text is its sentence, then its code's JSON, so an agent that
// sees only the text still has the code.
test "a refusal is an error result with its code and a sentence" {
    const error_tail = ",\"isError\":true}";
    try expect_outcome(
        test_refusal_content("TL-7 has sub-tickets, so it can't be removed.", "has_sub_tickets") ++
            ",\"structuredContent\":{\"code\":\"has_sub_tickets\"}" ++ error_tail,
        &.{ .refused = .{ .refusal = error.HasSubTickets, .id = .{ .ticket = 7 } } },
    );
    try expect_outcome(
        test_refusal_content("C-5 is not on the board.", "not_found") ++
            ",\"structuredContent\":{\"code\":\"not_found\"}" ++ error_tail,
        &.{ .refused = .{ .refusal = error.NotFound, .id = .{ .comment = 5 } } },
    );
}

/// A refusal's two text blocks: `sentence`, and `code` as JSON (escaped).
fn test_refusal_content(comptime sentence: []const u8, comptime code: []const u8) []const u8 {
    return "{\"content\":[{\"type\":\"text\",\"text\":\"" ++ sentence ++ "\"}," ++
        "{\"type\":\"text\",\"text\":\"{\\\"code\\\":\\\"" ++ code ++ "\\\"}\"}]";
}

test "bad arguments are an error result with the sentence only" {
    const sentence = "The arguments do not fit get_ticket: it takes id.";
    try expect_outcome(
        test_content(sentence) ++ ",\"isError\":true}",
        &.{ .bad_arguments = sentence },
    );
}

// Every refusal the board has gets a sentence, with the longest ID of each
// kind and with none; one about a ticket, a comment or a decision names its
// ID.
test "each refusal has a plain sentence that names its ID" {
    const longest = board.limits.generated_number_max;
    const ids = [_]?Outcome.Id{
        .{ .ticket = longest },
        .{ .comment = longest },
        .{ .decision = longest },
        null,
    };
    const named = [_]board.refusal.Refusal{
        error.NotFound,
        error.HasSubTickets,
        error.AlreadyDecided,
        error.DepthLimit,
        error.CommentLimit,
    };
    for (board.refusal.order) |refusal| {
        for (ids) |id| {
            // An ID that is not one is not given back.
            if (refusal == error.InvalidId) {
                if (id != null) continue;
            }
            var buffer: [sentence_bytes_max]u8 = undefined;
            const refused: Outcome.Refused = .{ .refusal = refusal, .id = id };
            const sentence = refused.sentence(&buffer);
            try std.testing.expect(std.ascii.isUpper(sentence[0]));
            if (id == null) continue;
            if (std.mem.indexOfScalar(board.refusal.Refusal, &named, refusal) == null) continue;
            try std.testing.expect(std.mem.indexOf(u8, sentence, "99999999") != null);
        }
    }
}

// Each text's limit is in the sentence, worded as the sentence words it. A
// limit added to `board.limits` without a phrase here is not caught.
test "the too_long sentence names every text's limit" {
    var buffer: [sentence_bytes_max]u8 = undefined;
    const refused: Outcome.Refused = .{ .refusal = error.TooLong, .id = null };
    const sentence = refused.sentence(&buffer);
    const phrases = [_][]const u8{
        std.fmt.comptimePrint("a name takes {d} characters", .{board.limits.name_chars_max}),
        std.fmt.comptimePrint("a description {d}", .{board.limits.description_chars_max}),
        std.fmt.comptimePrint("a comment {d}", .{board.limits.comment_chars_max}),
        std.fmt.comptimePrint("a search {d}", .{board.limits.search_query_chars_max}),
        std.fmt.comptimePrint("a question {d}", .{board.limits.question_chars_max}),
        std.fmt.comptimePrint("an option's label {d}", .{board.limits.option_label_chars_max}),
        std.fmt.comptimePrint("its cost {d}", .{board.limits.option_cost_chars_max}),
        std.fmt.comptimePrint("an answer in words {d}", .{board.limits.other_answer_chars_max}),
        std.fmt.comptimePrint("a note {d}", .{board.limits.decision_note_chars_max}),
    };
    for (phrases) |phrase| {
        try std.testing.expect(std.mem.indexOf(u8, sentence, phrase) != null);
    }
}
