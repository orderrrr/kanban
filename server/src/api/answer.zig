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

/// `{ id, name, column, schedule, parent, description }`.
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

/// `{ trail, parent, parentCommentCount, parentProgress, columns }`:
/// `parent`, `parentCommentCount` (the comments on the parent and on every
/// ticket below it) and `parentProgress` (the tickets below it, at any depth,
/// by stage) are null at the top, and `columns` holds each stage as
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
    try json.objectField("columns");
    try json.beginObject();
    for (std.enums.values(board.Stage)) |stage| {
        const column = given.columns.getPtrConst(stage);
        std.debug.assert(column.page.card_count <= column.count);
        try json.objectField(stage.name());
        try json.beginObject();
        try json.objectField("count");
        try json.write(column.count);
        try page_cards(json, column.page.slice(), column.page.next);
        try json.endObject();
    }
    try json.endObject();
    try json.endObject();
}

/// `{ cards, next }`: `next` is the cursor text, or null at the column's end.
pub fn column_page(json: *Json, page: *const levels.ColumnPage) Json.Error!void {
    std.debug.assert(page.card_count <= board.limits.column_page_card_count);
    try json.beginObject();
    try page_cards(json, page.slice(), page.next);
    try json.endObject();
}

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
}

/// `{ id, name, column, schedule, parent, progress, commentCount, rank }`.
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
    try json.write(given.comment_count);
    try json.objectField("rank");
    try text(json, given.rank());
    try json.endObject();
}

/// The `cards` and `next` fields of a page of cards, inside its object.
fn page_cards(json: *Json, cards: []const TicketCard, next: ?levels.Cursor) Json.Error!void {
    if (next) |*cursor| {
        std.debug.assert(cards.len >= 1);
        std.debug.assert(cursor.number == cards[cards.len - 1].number);
    }
    try json.objectField("cards");
    try json.beginArray();
    for (cards) |*given| try card(json, given);
    try json.endArray();
    try json.objectField("next");
    if (next) |*cursor| {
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
            .comment_count = 2,
            .progress = .init(.{ .backlog = 1, .todo = 0, .in_progress = 3, .done = 0 }),
            .decision_open_count = 0,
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
        "\"description\":\"Line\\nnext\"}";
    try testing.expect_json(top_json, &top, ticket);
    var sub: Ticket = undefined;
    testing.ticket_make(&sub, 12, 4, "Form", "");
    sub.stage = .in_progress;
    sub.schedule = .{ .dates = .{ .start = "2026-11-23".*, .due = "2026-12-01".* } };
    const sub_json = "{\"id\":\"TL-12\",\"name\":\"Form\",\"column\":\"in_progress\"," ++
        "\"schedule\":{\"start\":\"2026-11-23\",\"due\":\"2026-12-01\"}," ++
        "\"parent\":\"TL-4\",\"description\":\"\"}";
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
        "\"schedule\":null,\"parent\":\"TL-4\",\"description\":\"\",\"trail\":[" ++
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
        "\"commentCount\":2,\"rank\":\"V0V\"}";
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
        "\"parentProgress\":null,\"columns\":{\"backlog\":" ++ empty ++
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
    const parent_json = "{\"id\":\"TL-4\",\"name\":\"Page\",\"column\":\"todo\"," ++
        "\"schedule\":null,\"parent\":null,\"description\":\"\"}";
    const sub_json = "{\"trail\":[{\"id\":\"TL-4\",\"name\":\"Page\"}],\"parent\":" ++
        parent_json ++ ",\"parentCommentCount\":7,\"parentProgress\":{\"backlog\":1," ++
        "\"todo\":0,\"in_progress\":2,\"done\":3},\"columns\":{\"backlog\":" ++ empty ++
        ",\"todo\":" ++ empty ++
        ",\"in_progress\":" ++ empty ++ ",\"done\":{\"count\":120,\"cards\":[],\"next\":null}}}";
    try testing.expect_json(sub_json, &given, level);
}
