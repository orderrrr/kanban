//! The JSON answers, written straight to the answer's writer, so no answer
//! needs a buffer of its own size. The shapes are `types.ts`'s `Ticket` and
//! `TicketComment`, and the level reads' shapes in the server design,
//! section 6.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const column_cursor = @import("column_cursor.zig");

/// The JSON writer every answer goes through.
pub const Json = std.json.Stringify;
const Ticket = store.Ticket;
const TicketCard = store.TicketCard;
const Comment = store.Comment;
const PageComment = store.PageComment;
const Trail = store.Trail;
const levels = store.levels;
const Decision = store.Decision;
const decisions = store.decisions;

/// The options every answer is written with, each set here, as the shapes
/// depend on them: no whitespace, `null` written out, text as strings (never
/// arrays of bytes), and non-ASCII text kept as UTF-8.
pub const options: Json.Options = .{
    .whitespace = .minified,
    .emit_null_optional_fields = true,
    .emit_strings_as_arrays = false,
    .escape_unicode = false,
    .emit_nonportable_numbers_as_strings = false,
};

/// `{ id, name, column, schedule, parent, description, colour }`.
pub fn ticket(json: *Json, given: *const Ticket) Json.Error!void {
    try json.beginObject();
    try ticket_fields(json, given);
    try json.endObject();
}

/// A `Ticket` with `trail`: the tickets above it, top first, as `{ id, name }`.
pub fn ticket_with_trail(json: *Json, given: *const Ticket, trail: *const Trail) Json.Error!void {
    if (trail.last()) |step| {
        std.debug.assert(step.number == given.parent.?);
    } else {
        std.debug.assert(given.parent == null);
    }
    try json.beginObject();
    try ticket_fields(json, given);
    try json.objectField("trail");
    try trail_steps(json, trail);
    try json.endObject();
}

/// `{ id, ticketId, text, at }`.
pub fn comment(json: *Json, given: *const Comment) Json.Error!void {
    try json.beginObject();
    try comment_fields_head(json, given);
    try comment_fields_tail(json, given);
    try json.endObject();
}

/// The fields a comment writes before its ticket's name, if any: `id` and
/// `ticketId`, inside its object. With `comment_fields_tail`, the one place a
/// comment's own fields are written.
fn comment_fields_head(json: *Json, given: *const Comment) Json.Error!void {
    std.debug.assert(given.number >= 1);
    std.debug.assert(given.ticket >= 1);
    try json.objectField("id");
    try comment_id(json, given.number);
    try json.objectField("ticketId");
    try ticket_id(json, given.ticket);
}

/// The fields a comment writes after its ticket's name, if any: `text` and
/// `at`, inside its object.
fn comment_fields_tail(json: *Json, given: *const Comment) Json.Error!void {
    std.debug.assert(given.text().len >= 1);
    try json.objectField("text");
    try text(json, given.text());
    try json.objectField("at");
    try json.write(&given.at);
}

/// `{ backlog, todo, in_progress, done }`: the tickets below a ticket, at any
/// depth, by stage.
fn progress(json: *Json, given: *const store.TicketCard.Progress) Json.Error!void {
    try json.beginObject();
    for (std.enums.values(board.Stage)) |stage| {
        std.debug.assert(given.get(stage) <= board.limits.ticket_count_max);
        try json.objectField(stage.name());
        try json.write(given.get(stage));
    }
    try json.endObject();
}

/// `{ trail, parent, parentCommentCount, parentProgress, decisions, columns }`:
/// `parent`, `parentCommentCount` (the comments on the parent and on every
/// ticket below it) and `parentProgress` (the tickets below it, at any depth,
/// by stage) are null at the top; `decisions` (`{ open, decided }`, the
/// decisions on the parent and every ticket below it, or on the whole board
/// at the top) is never null; and `columns` holds each stage as
/// `{ count, cards, next }`.
pub fn level(json: *Json, given: *const levels.Level) Json.Error!void {
    // The trail runs down to and including the parent, and is empty at the top.
    if (given.parent) |*parent| {
        std.debug.assert(given.trail.last().?.number == parent.ticket.number);
        std.debug.assert(parent.comment_total <= board.limits.comment_count_max);
    } else {
        std.debug.assert(given.trail.step_count == 0);
    }
    try json.beginObject();
    try json.objectField("trail");
    try trail_steps(json, &given.trail);
    if (given.parent) |*parent| {
        try json.objectField("parent");
        try ticket(json, &parent.ticket);
        try json.objectField("parentCommentCount");
        try json.write(parent.comment_total);
        try json.objectField("parentProgress");
        try progress(json, &parent.progress);
    } else {
        try json.objectField("parent");
        try json.write(null);
        try json.objectField("parentCommentCount");
        try json.write(null);
        try json.objectField("parentProgress");
        try json.write(null);
    }
    try json.objectField("decisions");
    try decision_totals(json, &given.decisions);
    try json.objectField("columns");
    try json.beginObject();
    for (std.enums.values(board.Stage)) |stage| {
        const column = given.columns.getPtrConst(stage);
        std.debug.assert(column.page.card_count <= column.count);
        // Every card is in the level's scope.
        for (column.page.slice()) |*each| {
            std.debug.assert(each.decision_open_count <= given.decisions.open);
        }
        try json.objectField(stage.name());
        try json.beginObject();
        try json.objectField("count");
        try json.write(column.count);
        try page_cards(json, column.page.slice(), column.page.next_cursor());
        try json.endObject();
    }
    try json.endObject();
    try json.endObject();
}

/// `{ cards, next }`: `next` is the cursor text, or null at the column's end.
pub fn column_page(json: *Json, page: *const levels.ColumnPage) Json.Error!void {
    std.debug.assert(page.card_count <= board.limits.column_page_card_count);
    // One writer makes every column answer, whole or a page at a time.
    var column_writer = try ColumnPageWriter.begin(json);
    try column_writer.add(page.slice());
    try column_writer.end(page.next_cursor());
}

/// A `column_page` answer written as its cards are read, one store page at a
/// time, so an answer of many pages needs only one page's memory: `begin`,
/// then `add` for each page in board order, then `end` with the cursor past
/// the last card added.
pub const ColumnPageWriter = struct {
    json: *Json,
    card_count: u32 = 0,
    /// The last card added: the one a cursor at the end must name. Null
    /// exactly while no card is added.
    number_last: ?u32 = null,

    /// Opens the page and its `cards`.
    pub fn begin(json: *Json) Json.Error!ColumnPageWriter {
        try json.beginObject();
        try json.objectField("cards");
        try json.beginArray();
        return .{ .json = json };
    }

    /// Writes `cards`, the next in the column after those added before.
    pub fn add(column_writer: *ColumnPageWriter, cards: []const TicketCard) Json.Error!void {
        std.debug.assert(cards.len <= board.limits.column_page_card_count);
        std.debug.assert(column_writer.card_count + cards.len <=
            board.limits.column_first_card_count_max);
        for (cards) |*given| try card(column_writer.json, given);
        column_writer.card_count += @intCast(cards.len);
        if (cards.len >= 1) column_writer.number_last = cards[cards.len - 1].number;
    }

    /// Closes `cards` and writes `next`: the cursor past the last card
    /// added, or null at the column's end.
    pub fn end(column_writer: *ColumnPageWriter, next: ?*const levels.Cursor) Json.Error!void {
        std.debug.assert(column_writer.card_count <= board.limits.column_first_card_count_max);
        if (column_writer.card_count == 0) std.debug.assert(column_writer.number_last == null);
        if (column_writer.card_count >= 1) std.debug.assert(column_writer.number_last != null);
        if (next) |cursor| {
            std.debug.assert(column_writer.card_count >= 1);
            std.debug.assert(cursor.number == column_writer.number_last.?);
        }
        try column_writer.json.endArray();
        try column_writer.json.objectField("next");
        try cursor_or_null(column_writer.json, next);
        try column_writer.json.endObject();
        // Poisoned, so a use after `end` traps in a safe build.
        column_writer.* = undefined;
    }
};

/// `{ comments, next }`: `next` is the last comment's ID, for `before=`, or
/// null at the end.
pub fn comment_page(json: *Json, page: *const levels.CommentPage) Json.Error!void {
    const comments = page.slice();
    // A page with more after it is full, and `next` is its last comment.
    if (page.next) |next| {
        std.debug.assert(page.comment_count == board.limits.comment_page_comment_count);
        std.debug.assert(next == comments[comments.len - 1].comment.number);
    }
    try json.beginObject();
    try json.objectField("comments");
    try json.beginArray();
    for (comments) |*given| try comment_page_comment(json, given);
    try json.endArray();
    try json.objectField("next");
    if (page.next) |next| try comment_id(json, next) else try json.write(null);
    try json.endObject();
}

/// A comment in a page: `{ id, ticketId, ticketName, text, at }`. The
/// ticket's name lets the web page label a sub-ticket's comment without
/// loading that ticket; a single comment (`comment`) has no need of it.
fn comment_page_comment(json: *Json, given: *const PageComment) Json.Error!void {
    std.debug.assert(given.ticket_name().len >= 1);
    try json.beginObject();
    try comment_fields_head(json, &given.comment);
    try json.objectField("ticketName");
    try text(json, given.ticket_name());
    try comment_fields_tail(json, &given.comment);
    try json.endObject();
}

/// `{ open, decided }`: how many decisions are in each state.
fn decision_totals(json: *Json, given: *const decisions.Totals) Json.Error!void {
    std.debug.assert(given.open <= board.limits.decision_count_max);
    std.debug.assert(given.decided <= board.limits.decision_count_max);
    const decision_count = @as(u64, given.open) + given.decided;
    std.debug.assert(decision_count <= board.limits.decision_count_max);
    try json.beginObject();
    try json.objectField("open");
    try json.write(given.open);
    try json.objectField("decided");
    try json.write(given.decided);
    try json.endObject();
}

/// A decision: `{ id, ticketId, ticketName, question, options, askedBy,
/// askedAt, state }`, with `ticketId` and `ticketName` null for a decision on
/// the board. Each option is `{ label, cost, recommended }`. `state` is
/// `{ open: true }`, or `{ open: false, answer, decidedBy, decidedAt, note }`
/// with `answer` as `{ option: n }` or `{ other: "text" }` and `decidedBy` as
/// `{ operator: true }` or `{ agent: "name" }`.
pub fn decision(json: *Json, given: *const Decision) Json.Error!void {
    std.debug.assert(given.option_count >= board.limits.decision_option_count_min);
    std.debug.assert(given.option_count <= board.limits.decision_option_count_max);
    std.debug.assert(given.recommended < given.option_count);
    switch (given.state) {
        .open => {},
        .decided => |*decided| switch (decided.answer) {
            .option_index => |index| std.debug.assert(index < given.option_count),
            .other => {},
        },
    }
    try json.beginObject();
    try json.objectField("id");
    try decision_id(json, given.number);
    switch (given.place) {
        .board => {
            try json.objectField("ticketId");
            try json.write(null);
            try json.objectField("ticketName");
            try json.write(null);
        },
        .ticket => |*ticket_place| {
            std.debug.assert(ticket_place.number >= 1);
            try json.objectField("ticketId");
            try ticket_id(json, ticket_place.number);
            try json.objectField("ticketName");
            try text(json, ticket_place.name.slice());
        },
    }
    try json.objectField("question");
    try text(json, given.question.slice());
    try json.objectField("options");
    try json.beginArray();
    for (given.options_slice(), 0..) |*option, index| {
        try json.beginObject();
        try json.objectField("label");
        try text(json, option.label.slice());
        try json.objectField("cost");
        try text(json, option.cost.slice());
        try json.objectField("recommended");
        try json.write(index == given.recommended);
        try json.endObject();
    }
    try json.endArray();
    try json.objectField("askedBy");
    try text(json, given.asked_by.slice());
    try json.objectField("askedAt");
    try text(json, &given.asked_at);
    try json.objectField("state");
    try decision_state(json, &given.state);
    try json.endObject();
}

/// A decision's `state`, as `decision` describes it.
fn decision_state(json: *Json, given: *const Decision.State) Json.Error!void {
    try json.beginObject();
    try json.objectField("open");
    switch (given.*) {
        .open => try json.write(true),
        .decided => |*decided| {
            try json.write(false);
            try json.objectField("answer");
            try json.beginObject();
            switch (decided.answer) {
                .option_index => |index| {
                    try json.objectField("option");
                    try json.write(index);
                },
                .other => |*words| {
                    try json.objectField("other");
                    try text(json, words.slice());
                },
            }
            try json.endObject();
            try json.objectField("decidedBy");
            try json.beginObject();
            switch (decided.by) {
                .operator => {
                    try json.objectField("operator");
                    try json.write(true);
                },
                .agent => |*name| {
                    try json.objectField("agent");
                    try text(json, name.slice());
                },
            }
            try json.endObject();
            try json.objectField("decidedAt");
            try text(json, &decided.at);
            try json.objectField("note");
            try text(json, decided.note.slice());
        },
    }
    try json.endObject();
}

/// `{ decisions, next, counts }`: `next` is the last decision's ID, for
/// `after=`, or null at the end; `counts` is the scope's `{ open, decided }`.
pub fn decision_page(json: *Json, page: *const decisions.Page) Json.Error!void {
    const given = page.slice();
    // A page with more after it is full, and `next` is its last decision.
    if (page.next) |next| {
        std.debug.assert(page.decision_count == board.limits.decision_page_decision_count);
        std.debug.assert(next == given[given.len - 1].number);
    }
    try json.beginObject();
    try json.objectField("decisions");
    try json.beginArray();
    for (given) |*each| try decision(json, each);
    try json.endArray();
    try json.objectField("next");
    if (page.next) |next| try decision_id(json, next) else try json.write(null);
    try json.objectField("counts");
    try decision_totals(json, &page.totals);
    try json.endObject();
}

/// `{ results, capped }`: each result `{ ticketId, ticketName, column, match }`,
/// best first; `capped` when the search stopped at its cap (rule 9).
pub fn search_page(json: *Json, page: *const store.search.Page) Json.Error!void {
    const results = page.slice();
    std.debug.assert(results.len == page.result_count);
    std.debug.assert(results.len <= board.limits.search_result_count_max);
    try json.beginObject();
    try json.objectField("results");
    try json.beginArray();
    for (results) |*result| try search_result(json, result);
    try json.endArray();
    try json.objectField("capped");
    try json.write(page.capped);
    try json.endObject();
}

/// One search result. Its `match` is `{ in, marks }` for a name or ID,
/// marked in `ticketName` or `ticketId`; `{ in, text, marks }` for a
/// description, marked in its snippet `text`; and a comment's has its
/// `commentId` and `at` too.
fn search_result(json: *Json, result: *const store.search.Result) Json.Error!void {
    std.debug.assert(result.ticket_number >= 1);
    std.debug.assert(result.mark_count <= board.search.word_count_max);
    try json.beginObject();
    try json.objectField("ticketId");
    try ticket_id(json, result.ticket_number);
    try json.objectField("ticketName");
    try text(json, result.name());
    try json.objectField("column");
    try json.write(result.stage.name());
    try json.objectField("match");
    try json.beginObject();
    try json.objectField("in");
    try json.write(@tagName(result.match));
    switch (result.match) {
        .name, .id => {},
        .description => |*snippet| {
            try json.objectField("text");
            try text(json, snippet.text());
        },
        .comment => |*comment_match| {
            try json.objectField("text");
            try text(json, comment_match.snippet.text());
        },
    }
    try json.objectField("marks");
    try search_marks(json, result.marks_slice());
    switch (result.match) {
        .name, .id, .description => {},
        .comment => |*comment_match| {
            try json.objectField("commentId");
            try comment_id(json, comment_match.number);
            try json.objectField("at");
            try json.write(&comment_match.at);
        },
    }
    try json.endObject();
    try json.endObject();
}

/// Marks as `[[start, end], ...]`, in code points, in order.
fn search_marks(json: *Json, marks: []const board.search.Mark) Json.Error!void {
    std.debug.assert(marks.len >= 1);
    std.debug.assert(marks.len <= board.search.word_count_max);
    try json.beginArray();
    var end_before: u32 = 0;
    for (marks) |mark| {
        std.debug.assert(mark.start >= end_before);
        std.debug.assert(mark.start < mark.end);
        std.debug.assert(mark.end <= board.search.field_chars_max);
        end_before = mark.end;
        try json.beginArray();
        try json.write(mark.start);
        try json.write(mark.end);
        try json.endArray();
    }
    try json.endArray();
}

/// The fields a ticket writes, inside its object.
fn ticket_fields(json: *Json, given: *const Ticket) Json.Error!void {
    std.debug.assert(given.number >= 1);
    try json.objectField("id");
    try ticket_id(json, given.number);
    try json.objectField("name");
    try text(json, given.name());
    try json.objectField("column");
    try json.write(given.stage.name());
    try json.objectField("schedule");
    try schedule(json, &given.schedule);
    try json.objectField("parent");
    try parent_id(json, given.parent);
    try json.objectField("description");
    try text(json, given.description());
    try json.objectField("colour");
    try colour(json, given.colour);
}

/// `{ id, name, column, schedule, parent, progress, commentCount, openDecisions,
/// rank, colour }`. `progress` counts the tickets below the card's ticket, at
/// any depth; `commentCount` and `openDecisions` count those on it and on every
/// ticket below it.
fn card(json: *Json, given: *const TicketCard) Json.Error!void {
    std.debug.assert(given.number >= 1);
    std.debug.assert(board.rank.is_key(given.rank()));
    try json.beginObject();
    try json.objectField("id");
    try ticket_id(json, given.number);
    try json.objectField("name");
    try text(json, given.name());
    try json.objectField("column");
    try json.write(given.stage.name());
    try json.objectField("schedule");
    try schedule(json, &given.schedule);
    try json.objectField("parent");
    try parent_id(json, given.parent);
    try json.objectField("progress");
    try progress(json, &given.progress);
    try json.objectField("commentCount");
    std.debug.assert(given.comment_total <= board.limits.comment_count_max);
    try json.write(given.comment_total);
    try json.objectField("openDecisions");
    std.debug.assert(given.decision_open_count <= board.limits.decision_count_max);
    try json.write(given.decision_open_count);
    try json.objectField("rank");
    try text(json, given.rank());
    try json.objectField("colour");
    try colour(json, given.colour);
    try json.endObject();
}

/// A colour's API name, or null for none.
fn colour(json: *Json, given: ?board.Colour) Json.Error!void {
    if (given) |chosen| try json.write(chosen.name()) else try json.write(null);
}

/// The `cards` and `next` fields of a page of cards, inside its object.
fn page_cards(
    json: *Json,
    cards: []const TicketCard,
    next: ?*const levels.Cursor,
) Json.Error!void {
    if (next) |cursor| {
        std.debug.assert(cards.len >= 1);
        std.debug.assert(cursor.number == cards[cards.len - 1].number);
    }
    try json.objectField("cards");
    try json.beginArray();
    for (cards) |*given| try card(json, given);
    try json.endArray();
    try json.objectField("next");
    try cursor_or_null(json, next);
}

/// A column's cursor as its text, or null at the column's end.
fn cursor_or_null(json: *Json, next: ?*const levels.Cursor) Json.Error!void {
    if (next) |cursor| {
        var buffer: [column_cursor.text_bytes_max]u8 = undefined;
        try json.write(column_cursor.format(cursor, &buffer));
    } else {
        try json.write(null);
    }
}

/// A trail as `[{ id, name }]`, top first.
fn trail_steps(json: *Json, trail: *const Trail) Json.Error!void {
    std.debug.assert(trail.step_count <= Trail.step_count_max);
    try json.beginArray();
    for (trail.steps[0..trail.step_count]) |*step| {
        try json.beginObject();
        try json.objectField("id");
        try ticket_id(json, step.number);
        try json.objectField("name");
        try text(json, step.name());
        try json.endObject();
    }
    try json.endArray();
}

/// `null`, or `{ start, due }` as `YYYY-MM-DD`.
fn schedule(json: *Json, given: *const board.Schedule) Json.Error!void {
    switch (given.*) {
        .none => try json.write(null),
        .dates => |*dates| {
            std.debug.assert(std.mem.order(u8, &dates.start, &dates.due) != .gt);
            try json.beginObject();
            try json.objectField("start");
            try json.write(&dates.start);
            try json.objectField("due");
            try json.write(&dates.due);
            try json.endObject();
        },
    }
}

/// The parent's ID, or `null` at the top level.
fn parent_id(json: *Json, parent: ?u32) Json.Error!void {
    if (parent) |number| std.debug.assert(number >= 1);
    if (parent) |number| try ticket_id(json, number) else try json.write(null);
}

/// `value` as a JSON string. `Stringify` writes text that is not UTF-8 as an
/// array of bytes, so this checks it is UTF-8: the store reads and writes no
/// other text.
fn text(json: *Json, value: []const u8) Json.Error!void {
    std.debug.assert(std.unicode.utf8ValidateSlice(value));
    std.debug.assert(!json.options.emit_strings_as_arrays);
    try json.write(value);
}

fn ticket_id(json: *Json, number: u32) Json.Error!void {
    std.debug.assert(number >= 1);
    std.debug.assert(number <= board.limits.generated_number_max);
    var buffer: [board.ticket_id.id_bytes_max]u8 = undefined;
    try json.write(board.ticket_id.format(number, &buffer));
}

fn decision_id(json: *Json, number: u32) Json.Error!void {
    std.debug.assert(number >= 1);
    std.debug.assert(number <= board.limits.generated_number_max);
    var buffer: [board.decision_id.id_bytes_max]u8 = undefined;
    try json.write(board.decision_id.format(number, &buffer));
}

fn comment_id(json: *Json, number: u32) Json.Error!void {
    std.debug.assert(number >= 1);
    std.debug.assert(number <= board.limits.generated_number_max);
    var buffer: [board.comment_id.id_bytes_max]u8 = undefined;
    try json.write(board.comment_id.format(number, &buffer));
}

const testing = struct {
    /// Text that JSON must escape: quotes, a backslash, a line break, a
    /// control character, and an emoji it keeps as it is.
    const text_raw = "A \"b\"\\\n\x01😀";
    const text_json = "\"A \\\"b\\\"\\\\\\n\\u0001😀\"";

    fn ticket_make(
        made: *Ticket,
        number: u32,
        parent: ?u32,
        name: []const u8,
        description: []const u8,
    ) void {
        made.* = .{
            .number = number,
            .parent = parent,
            .stage = .todo,
            .schedule = .none,
            .name_buffer = undefined,
            .name_bytes = @intCast(name.len),
            .description_buffer = undefined,
            .description_bytes = @intCast(description.len),
            .colour = null,
        };
        @memcpy(made.name_buffer[0..name.len], name);
        @memcpy(made.description_buffer[0..description.len], description);
    }

    fn card_make(made: *TicketCard, number: u32, parent: ?u32, rank: []const u8) void {
        const name = "Card";
        made.* = .{
            .number = number,
            .parent = parent,
            .stage = .backlog,
            .schedule = .{ .dates = .{ .start = "2026-11-23".*, .due = "2026-12-01".* } },
            .name_buffer = undefined,
            .name_bytes = name.len,
            .rank_buffer = undefined,
            .rank_bytes = @intCast(rank.len),
            .comment_total = 2,
            .progress = .init(.{ .backlog = 1, .todo = 0, .in_progress = 3, .done = 0 }),
            .decision_open_count = 1,
            .colour = .red,
        };
        @memcpy(made.name_buffer[0..name.len], name);
        @memcpy(made.rank_buffer[0..rank.len], rank);
    }

    fn comment_make(made: *Comment, number: u32, ticket_number: u32, words: []const u8) void {
        made.* = .{
            .number = number,
            .ticket = ticket_number,
            .text_buffer = undefined,
            .text_bytes = @intCast(words.len),
            .at = "2026-11-23T10:00:00.000Z".*,
        };
        @memcpy(made.text_buffer[0..words.len], words);
    }

    /// A page comment with the text `Hi`, as the tests expect, on ticket
    /// `ticket_number` named `ticket_name`.
    fn page_comment_make(
        made: *PageComment,
        number: u32,
        ticket_number: u32,
        ticket_name: []const u8,
    ) void {
        comment_make(&made.comment, number, ticket_number, "Hi");
        made.ticket_name_buffer = @splat(0);
        made.ticket_name_bytes = @intCast(ticket_name.len);
        @memcpy(made.ticket_name_buffer[0..ticket_name.len], ticket_name);
    }

    fn trail_make(made: *Trail, steps: []const struct { u32, []const u8 }) void {
        made.* = .{ .steps = undefined, .step_count = @intCast(steps.len) };
        for (steps, made.steps[0..steps.len]) |given, *step| {
            step.number = given[0];
            step.name_bytes = @intCast(given[1].len);
            @memcpy(step.name_buffer[0..given[1].len], given[1]);
        }
    }

    /// D-`number`, open on TL-80 "Disk", asking with two options, the
    /// second recommended.
    fn decision_make(made: *Decision, number: u32) void {
        made.number = number;
        made.place = .{ .ticket = .{ .number = 80, .name = undefined } };
        made.place.ticket.name.set("Disk");
        made.question.set(text_raw);
        made.option_count = 2;
        made.recommended = 1;
        made.options[0].label.set("Here");
        made.options[0].cost.set("Needs 15 GB.");
        made.options[1].label.set("There");
        made.options[1].cost.set("Slower.");
        made.asked_by.set("work-server");
        made.asked_at = "2026-11-25T09:12:00.000Z".*;
        made.state = .open;
    }

    /// The JSON of `decision_make`'s decision D-`number` up to its state.
    fn decision_head(comptime number: u32) []const u8 {
        return std.fmt.comptimePrint("{{\"id\":\"D-{d}\",", .{number}) ++
            "\"ticketId\":\"TL-80\",\"ticketName\":\"Disk\"," ++
            "\"question\":" ++ text_json ++ ",\"options\":[" ++
            "{\"label\":\"Here\",\"cost\":\"Needs 15 GB.\",\"recommended\":false}," ++
            "{\"label\":\"There\",\"cost\":\"Slower.\",\"recommended\":true}]," ++
            "\"askedBy\":\"work-server\",\"askedAt\":\"2026-11-25T09:12:00.000Z\",\"state\":";
    }

    /// Writes with `write_answer` into a fixed buffer and checks the text.
    fn expect_json(expected: []const u8, context: anytype, comptime write_answer: anytype) !void {
        var buffer: [16 * 1024]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        var json: Json = .{ .writer = &writer, .options = options };
        try write_answer(&json, context);
        try std.testing.expectEqualStrings(expected, writer.buffered());
    }
};

test "a ticket is written as types.ts's Ticket, its text escaped" {
    var top: Ticket = undefined;
    testing.ticket_make(&top, 4, null, testing.text_raw, "Line\nnext");
    const top_json = "{\"id\":\"TL-4\",\"name\":" ++ testing.text_json ++
        ",\"column\":\"todo\",\"schedule\":null,\"parent\":null," ++
        "\"description\":\"Line\\nnext\",\"colour\":null}";
    try testing.expect_json(top_json, &top, ticket);
    var sub: Ticket = undefined;
    testing.ticket_make(&sub, 12, 4, "Form", "");
    sub.stage = .in_progress;
    sub.schedule = .{ .dates = .{ .start = "2026-11-23".*, .due = "2026-12-01".* } };
    sub.colour = .green;
    const sub_json = "{\"id\":\"TL-12\",\"name\":\"Form\",\"column\":\"in_progress\"," ++
        "\"schedule\":{\"start\":\"2026-11-23\",\"due\":\"2026-12-01\"}," ++
        "\"parent\":\"TL-4\",\"description\":\"\",\"colour\":\"green\"}";
    try testing.expect_json(sub_json, &sub, ticket);
}

test "a ticket with its trail lists the tickets above it, top first" {
    var sub: Ticket = undefined;
    testing.ticket_make(&sub, 12, 4, "Form", "");
    var trail: Trail = undefined;
    testing.trail_make(&trail, &.{ .{ 1, "Login" }, .{ 4, "Page" } });
    const Context = struct { ticket: *const Ticket, trail: *const Trail };
    const write = struct {
        fn write(json: *Json, context: Context) Json.Error!void {
            try ticket_with_trail(json, context.ticket, context.trail);
        }
    }.write;
    const expected = "{\"id\":\"TL-12\",\"name\":\"Form\",\"column\":\"todo\"," ++
        "\"schedule\":null,\"parent\":\"TL-4\",\"description\":\"\",\"colour\":null," ++
        "\"trail\":[" ++
        "{\"id\":\"TL-1\",\"name\":\"Login\"},{\"id\":\"TL-4\",\"name\":\"Page\"}]}";
    try testing.expect_json(expected, Context{ .ticket = &sub, .trail = &trail }, write);
}

test "a comment is written as types.ts's TicketComment" {
    var given: Comment = undefined;
    testing.comment_make(&given, 9, 4, testing.text_raw);
    const expected = "{\"id\":\"C-9\",\"ticketId\":\"TL-4\",\"text\":" ++
        testing.text_json ++ ",\"at\":\"2026-11-23T10:00:00.000Z\"}";
    try testing.expect_json(expected, &given, comment);
}

test "a column page gives its cards and the cursor past them" {
    var page: levels.ColumnPage = .{ .cards = undefined, .card_count = 1, .next = null };
    testing.card_make(&page.cards[0], 7, 4, "V0V");
    const card_json = "{\"id\":\"TL-7\",\"name\":\"Card\",\"column\":\"backlog\"," ++
        "\"schedule\":{\"start\":\"2026-11-23\",\"due\":\"2026-12-01\"},\"parent\":\"TL-4\"," ++
        "\"progress\":{\"backlog\":1,\"todo\":0,\"in_progress\":3,\"done\":0}," ++
        "\"commentCount\":2,\"openDecisions\":1,\"rank\":\"V0V\",\"colour\":\"red\"}";
    try testing.expect_json("{\"cards\":[" ++ card_json ++ "],\"next\":null}", &page, column_page);
    page.next = .{
        .number = 7,
        .rekey_count = 2,
        .rank_buffer = page.cards[0].rank_buffer,
        .rank_bytes = 3,
    };
    const expected = "{\"cards\":[" ++ card_json ++ "],\"next\":\"7.2.V0V\"}";
    try testing.expect_json(expected, &page, column_page);
}

// Three cards written in two adds with an empty add between them, with a
// cursor on the last, and an empty column's one empty add: each is the same
// JSON as one `column_page` of those cards, which writes them in one add.
test "a column page written a page at a time is the same as one written whole" {
    var page: levels.ColumnPage = .{ .cards = undefined, .card_count = 3, .next = null };
    for (page.cards[0..3], 7..) |*made, number| {
        testing.card_make(made, @intCast(number), 4, "V0V");
    }
    page.next = .{
        .number = 9,
        .rekey_count = 2,
        .rank_buffer = page.cards[2].rank_buffer,
        .rank_bytes = 3,
    };
    const Pieces = struct {
        fn write(json: *Json, given: *const levels.ColumnPage) Json.Error!void {
            var column_writer = try ColumnPageWriter.begin(json);
            try column_writer.add(given.slice()[0..2]);
            try column_writer.add(given.slice()[0..0]);
            try column_writer.add(given.slice()[2..]);
            try column_writer.end(&given.next.?);
        }
        fn write_empty(json: *Json, given: *const levels.ColumnPage) Json.Error!void {
            var column_writer = try ColumnPageWriter.begin(json);
            try column_writer.add(given.slice());
            try column_writer.end(null);
        }
    };
    var whole_buffer: [16 * 1024]u8 = undefined;
    var whole_writer: std.Io.Writer = .fixed(&whole_buffer);
    var whole_json: Json = .{ .writer = &whole_writer, .options = options };
    try column_page(&whole_json, &page);
    try testing.expect_json(whole_writer.buffered(), &page, Pieces.write);

    const empty: levels.ColumnPage = .{ .cards = undefined, .card_count = 0, .next = null };
    try testing.expect_json("{\"cards\":[],\"next\":null}", &empty, Pieces.write_empty);
}

// The last page has no `next`; a full page with more after it names its last
// comment, the oldest on the page. Each comment names its ticket, escaped as
// its text is.
test "a comment page gives its comments and the ID to read before" {
    var page: levels.CommentPage = .{ .comments = undefined, .comment_count = 0, .next = null };
    try testing.expect_json("{\"comments\":[],\"next\":null}", &page, comment_page);
    testing.page_comment_make(&page.comments[0], 9, 4, "Form \"A\"");
    page.comment_count = 1;
    const last_json = "{\"comments\":[{\"id\":\"C-9\",\"ticketId\":\"TL-4\"," ++
        "\"ticketName\":\"Form \\\"A\\\"\",\"text\":\"Hi\"," ++
        "\"at\":\"2026-11-23T10:00:00.000Z\"}],\"next\":null}";
    try testing.expect_json(last_json, &page, comment_page);

    const full_count = board.limits.comment_page_comment_count;
    for (page.comments[0..full_count], 0..) |*given, index| {
        const number = full_count + 10 - @as(u32, @intCast(index));
        testing.page_comment_make(given, number, 4, "Form");
    }
    page.comment_count = full_count;
    page.next = 11;
    var buffer: [16 * 1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var json: Json = .{ .writer = &writer, .options = options };
    try comment_page(&json, &page);
    const written = writer.buffered();
    try std.testing.expect(std.mem.startsWith(u8, written, "{\"comments\":[{\"id\":\"C-60\""));
    try std.testing.expect(std.mem.endsWith(u8, written, "}],\"next\":\"C-11\"}"));
}

test "a level gives its trail, its parent and each column in stage order" {
    var given: levels.Level = .{
        .parent = null,
        .trail = undefined,
        .columns = undefined,
        .decisions = .{ .open = 0, .decided = 0 },
    };
    testing.trail_make(&given.trail, &.{});
    for (std.enums.values(board.Stage)) |stage| {
        const page: levels.LevelColumn = .{
            .count = 0,
            .page = .{ .cards = undefined, .card_count = 0, .next = null },
        };
        given.columns.set(stage, page);
    }
    const empty = "{\"count\":0,\"cards\":[],\"next\":null}";
    const top_json = "{\"trail\":[],\"parent\":null,\"parentCommentCount\":null," ++
        "\"parentProgress\":null,\"decisions\":{\"open\":0,\"decided\":0}," ++
        "\"columns\":{\"backlog\":" ++ empty ++
        ",\"todo\":" ++ empty ++ ",\"in_progress\":" ++ empty ++ ",\"done\":" ++ empty ++ "}}";
    try testing.expect_json(top_json, &given, level);

    // A non-null parent, filled in place.
    given.parent = .{
        .ticket = undefined,
        .comment_total = 7,
        .progress = .init(.{ .backlog = 1, .todo = 0, .in_progress = 2, .done = 3 }),
    };
    testing.ticket_make(&given.parent.?.ticket, 4, null, "Page", "");
    testing.trail_make(&given.trail, &.{.{ 4, "Page" }});
    given.columns.getPtr(.done).count = 120;
    given.decisions = .{ .open = 2, .decided = 5 };
    const parent_json = "{\"id\":\"TL-4\",\"name\":\"Page\",\"column\":\"todo\"," ++
        "\"schedule\":null,\"parent\":null,\"description\":\"\",\"colour\":null}";
    const sub_json = "{\"trail\":[{\"id\":\"TL-4\",\"name\":\"Page\"}],\"parent\":" ++
        parent_json ++ ",\"parentCommentCount\":7,\"parentProgress\":{\"backlog\":1," ++
        "\"todo\":0,\"in_progress\":2,\"done\":3},\"decisions\":{\"open\":2,\"decided\":5}," ++
        "\"columns\":{\"backlog\":" ++ empty ++
        ",\"todo\":" ++ empty ++
        ",\"in_progress\":" ++ empty ++ ",\"done\":{\"count\":120,\"cards\":[],\"next\":null}}}";
    try testing.expect_json(sub_json, &given, level);
}

test "a decision is written in each state and each kind of answer, its text escaped" {
    var given: Decision = undefined;
    testing.decision_make(&given, 3);
    const head = comptime testing.decision_head(3);
    try testing.expect_json(head ++ "{\"open\":true}}", &given, decision);

    given.state = .{ .decided = undefined };
    given.state.decided.answer = .{ .option_index = 1 };
    given.state.decided.by = .operator;
    given.state.decided.at = "2026-11-25T09:41:00.000Z".*;
    given.state.decided.note.set("");
    try testing.expect_json(head ++ "{\"open\":false,\"answer\":{\"option\":1}," ++
        "\"decidedBy\":{\"operator\":true},\"decidedAt\":\"2026-11-25T09:41:00.000Z\"," ++
        "\"note\":\"\"}}", &given, decision);

    given.state.decided.answer = .{ .other = undefined };
    given.state.decided.answer.other.set(testing.text_raw);
    given.state.decided.by = .{ .agent = undefined };
    given.state.decided.by.agent.set("work-kanban");
    given.state.decided.note.set("Why\nso");
    try testing.expect_json(head ++ "{\"open\":false,\"answer\":{\"other\":" ++
        testing.text_json ++ "},\"decidedBy\":{\"agent\":\"work-kanban\"}," ++
        "\"decidedAt\":\"2026-11-25T09:41:00.000Z\",\"note\":\"Why\\nso\"}}", &given, decision);
}

// A decision on the board has no ticket: both of its ticket fields are null,
// and the rest is written as for one on a ticket.
test "a decision on the board is written with a null ticket and ticket name" {
    var given: Decision = undefined;
    testing.decision_make(&given, 3);
    given.place = .board;
    const on_ticket = "\"ticketId\":\"TL-80\",\"ticketName\":\"Disk\",";
    const on_board = "\"ticketId\":null,\"ticketName\":null,";
    const head = comptime testing.decision_head(3);
    const start = comptime std.mem.indexOf(u8, head, on_ticket).?;
    const head_board = head[0..start] ++ on_board ++ head[start + on_ticket.len ..];
    try testing.expect_json(head_board ++ "{\"open\":true}}", &given, decision);
}

test "a decision page gives its decisions, the cursor past them and the scope's counts" {
    var page: decisions.Page = undefined;
    page.decision_count = 0;
    page.next = null;
    page.totals = .{ .open = 0, .decided = 4 };
    try testing.expect_json("{\"decisions\":[],\"next\":null,\"counts\":{\"open\":0," ++
        "\"decided\":4}}", &page, decision_page);

    // A full page, with more after it: every decision in order, and `next`
    // is the last one.
    const count = board.limits.decision_page_decision_count;
    page.decision_count = count;
    for (page.decisions[0..count], 1..) |*made, number| {
        testing.decision_make(made, @intCast(number));
    }
    page.next = count;
    page.totals = .{ .open = 30, .decided = 0 };
    const expected = comptime full: {
        var json: []const u8 = "{\"decisions\":[";
        for (1..count + 1) |number| {
            if (number >= 2) json = json ++ ",";
            json = json ++ testing.decision_head(number) ++ "{\"open\":true}}";
        }
        break :full json ++ std.fmt.comptimePrint(
            "],\"next\":\"D-{d}\",\"counts\":{{\"open\":30,\"decided\":0}}}}",
            .{count},
        );
    };
    try testing.expect_json(expected, &page, decision_page);
}
