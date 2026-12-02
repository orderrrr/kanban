//! The search: the index, `ticket_search`, where each ticket and comment sits
//! in it, the SQL function that folds its text to lower case, and `search`,
//! which reads it by the plan's search rules (`board.search`).

const std = @import("std");
const board = @import("board");
const sqlite = @import("sqlite");
const Store = @import("Store.zig");
const Ticket = @import("Ticket.zig");
const Comment = @import("Comment.zig");
const Connection = @import("Connection.zig");
const levels = @import("levels.zig");
const time = @import("time.zig");
const tickets = @import("tickets.zig");
const comments = @import("comments.zig");
const testing = @import("testing.zig");
const settings = @import("settings.zig");

/// A comment's rowid is its ticket's number times this, plus its own number.
/// Ticket and comment numbers are under it, so every comment's rowid is above
/// every ticket's (a ticket's rowid is its number), and reading rowids highest
/// first gives the newest ticket first and, within a ticket, its newest
/// comment first. Migration 9 writes it as a number.
pub const comment_rowid_base: i64 = 1 << 27;

comptime {
    std.debug.assert(board.limits.generated_number_max < comment_rowid_base);
    // The largest comment rowid fits SQLite's signed 64-bit rowid.
    const rowid_max = board.limits.generated_number_max * comment_rowid_base +
        board.limits.generated_number_max;
    std.debug.assert(rowid_max <= std.math.maxInt(i64));
}

/// A comment's place in the index: its ticket's number and its own. A struct,
/// so the two numbers cannot be swapped at a call.
pub const CommentPlace = struct {
    ticket_number: u32,
    comment_number: u32,

    /// The comment's rowid in the index.
    pub fn rowid(place: CommentPlace) i64 {
        std.debug.assert(place.ticket_number >= 1);
        std.debug.assert(place.ticket_number <= board.limits.generated_number_max);
        std.debug.assert(place.comment_number >= 1);
        std.debug.assert(place.comment_number <= board.limits.generated_number_max);
        const row = @as(i64, place.ticket_number) * comment_rowid_base + place.comment_number;
        std.debug.assert(row > board.limits.generated_number_max);
        return row;
    }

    /// The comment at `row`, a comment's rowid in the index. A rowid out of
    /// range means a damaged file.
    pub fn from_rowid(row: i64) error{Corrupt}!CommentPlace {
        const ticket_number = @divFloor(row, comment_rowid_base);
        const comment_number = @mod(row, comment_rowid_base);
        if (ticket_number < 1) return error.Corrupt;
        if (ticket_number > board.limits.generated_number_max) return error.Corrupt;
        if (comment_number < 1) return error.Corrupt;
        if (comment_number > board.limits.generated_number_max) return error.Corrupt;
        const place: CommentPlace = .{
            .ticket_number = @intCast(ticket_number),
            .comment_number = @intCast(comment_number),
        };
        std.debug.assert(place.rowid() == row);
        return place;
    }
};

/// The SQL function `search_fold(text)`: `board.fold.fold` of the text. The
/// index holds folded text, so it finds what search rule 2 finds; FTS5's own
/// folding is older and differs (it does not fold "İ" to "i").
const SearchFold = struct {
    pub const input_bytes_max = board.fold.text_bytes_max;

    pub fn bytes_max(input_bytes: u32) u32 {
        return board.fold.bytes_max(input_bytes);
    }

    pub fn apply(input: []const u8, output: []u8) []const u8 {
        return board.fold.fold(input, output);
    }
};

/// Runs one step of merge work on the search index in its own transaction on
/// `database`: about `page_count` leaf pages, on a level part-way through a
/// merge, else the level with the most segments once one holds FTS5's
/// `usermerge` (4) or more, else a level with enough deleted rows
/// (`deletemerge`); with none, it writes nothing. FTS5 checks the budget
/// only between terms, so one common term's whole list can pass it: the
/// bench's slow-merge log shows such a step. Migration 11 turned off FTS5's
/// merge inside each commit; `Checkpointer` merges with this instead.
pub fn merge_step(database: *sqlite.Database, page_count: u32) sqlite.Error!void {
    std.debug.assert(page_count >= 1);
    std.debug.assert(!database.in_transaction());
    var merge = try database.prepare(
        "INSERT INTO ticket_search (ticket_search, rank) VALUES ('merge', ?1)",
    );
    defer merge.finalize();

    try merge.bind_all(&.{.{ .integer = page_count }});
    const result = try merge.step();
    std.debug.assert(result == .done);
    std.debug.assert(!database.in_transaction());
}

/// The most segments the index can hold (SQLite's `FTS5_MAX_SEGMENT`).
pub const segment_count_max: u32 = 2_000;
/// The search index's structure record (SQLite's `fts5StructureDecode`): a
/// 4-byte cookie, a 4-byte version 2 mark, then the level count and the
/// segment count, varints of at most `segment_count_max`, 2 bytes each.
/// `segment_count` reads no further.
const structure_cookie_bytes: u32 = 4;
const structure_version_2_mark = [4]u8{ 0xff, 0x00, 0x00, 0x01 };
const structure_count_bytes_max: u32 = 2;
const varint_bytes_max: u32 = 9;
const structure_head_bytes: u32 = structure_cookie_bytes + structure_version_2_mark.len +
    2 * structure_count_bytes_max;
/// The record is at rowid 10 of the index's `_data` table
/// (`FTS5_STRUCTURE_ROWID`); its head is read as hex text, in one row.
const segment_count_sql = std.fmt.comptimePrint(
    "SELECT hex(substr(block, 1, {d})) FROM ticket_search_data WHERE id = 10",
    .{structure_head_bytes},
);

comptime {
    std.debug.assert(structure_head_bytes == 12);
    std.debug.assert(segment_count_max < 1 << (7 * structure_count_bytes_max));
}

/// The segments the search index holds now, over all its levels, from the
/// head of its structure record: one row, not a scan of the index.
pub fn segment_count(database: *sqlite.Database) !u32 {
    var statement = try database.prepare(segment_count_sql);
    defer statement.finalize();

    if (try statement.step() != .row) return error.NoSearchStructure;
    var head: [structure_head_bytes]u8 = undefined;
    // substr() caps the blob at `structure_head_bytes` bytes, and hex() gives
    // an even count of hex digits, so its text decodes into `head`.
    const bytes = std.fmt.hexToBytes(&head, statement.column_text(0)) catch unreachable;
    std.debug.assert(bytes.len <= structure_head_bytes);
    const count = try segment_count_parse(bytes);
    std.debug.assert(count <= segment_count_max);
    return count;
}

/// The segment count in `head`, the start of a structure record.
fn segment_count_parse(head: []const u8) error{ Truncated, Corrupt }!u32 {
    std.debug.assert(head.len <= structure_head_bytes);
    if (head.len < structure_cookie_bytes) return error.Truncated;
    var index: u32 = structure_cookie_bytes;
    const mark = &structure_version_2_mark;
    if (head.len >= index + mark.len) {
        if (std.mem.eql(u8, head[index..][0..mark.len], mark)) index += mark.len;
    }
    _ = try varint_read(head, &index);
    const count = try varint_read(head, &index);
    std.debug.assert(index <= head.len);
    if (count > segment_count_max) return error.Corrupt;
    return @intCast(count);
}

/// Reads SQLite's varint at `index.*` in `bytes` and moves `index.*` past
/// it: big-endian, 7 bits a byte while the top bit is set, at most 9 bytes,
/// the ninth with all 8 bits (`sqlite3Fts5GetVarint`).
fn varint_read(bytes: []const u8, index: *u32) error{Truncated}!u64 {
    std.debug.assert(index.* <= bytes.len);
    const start = index.*;
    var value: u64 = 0;
    for (0..varint_bytes_max) |position| {
        if (index.* == bytes.len) return error.Truncated;
        const byte = bytes[index.*];
        index.* += 1;
        if (position == varint_bytes_max - 1) {
            value = (value << 8) | byte;
            break;
        }
        value = (value << 7) | (byte & 0x7f);
        if (byte & 0x80 == 0) break;
    }
    std.debug.assert(index.* - start >= 1);
    std.debug.assert(index.* - start <= varint_bytes_max);
    return value;
}

// Worked by hand: a version 2 head (cookie 5, the mark), 3 levels, then 0x81
// 0x04 segments (1 × 128 + 4 = 132); a version 1 head with 2 levels and 5
// segments; and a head cut inside its segment count.
test "a structure record's head gives its segment count" {
    const version_2 = [_]u8{ 0, 0, 0, 5, 0xff, 0, 0, 1, 3, 0x81, 0x04 };
    try std.testing.expectEqual(132, try segment_count_parse(&version_2));
    const version_1 = [_]u8{ 0, 0, 0, 5, 2, 5 };
    try std.testing.expectEqual(5, try segment_count_parse(&version_1));
    try std.testing.expectError(error.Truncated, segment_count_parse(version_2[0..10]));
    try std.testing.expectError(error.Truncated, segment_count_parse(version_2[0..3]));
    // 0x8f 0x51 is 15 × 128 + 81 = 2,001 segments, one past the most.
    const too_many = [_]u8{ 0, 0, 0, 5, 2, 0x8f, 0x51 };
    try std.testing.expectError(error.Corrupt, segment_count_parse(&too_many));
}

// Worked by hand: nine bytes, eight of 0xff (7 bits each, 56 ones) and a
// ninth of 0xff (8 bits), is 2^64 - 1.
test "a nine-byte varint takes all eight bits of its last byte" {
    const bytes: [9]u8 = @splat(0xff);
    var index: u32 = 0;
    try std.testing.expectEqual(std.math.maxInt(u64), try varint_read(&bytes, &index));
    try std.testing.expectEqual(9, index);
}

/// Adds `search_fold` to `database`. Migration 9 calls it to fill the index,
/// and migration 10's triggers call it on every write of a ticket's name or
/// description or of a comment, so every connection that writes those needs
/// it: without it such a write fails with "no such function".
pub fn functions_register(database: *sqlite.Database) sqlite.Error!void {
    try database.text_function_create("search_fold", SearchFold);
}

test "search_fold folds as the search does" {
    var database = try sqlite.Database.open(":memory:", .read_write_create);
    defer database.close();

    try functions_register(&database);
    const sql = "SELECT search_fold('İstanbul ÉTÉ ᲐᲑᲒ'), search_fold(NULL)";
    var rows = try database.prepare(sql);
    defer rows.finalize();

    try std.testing.expectEqual(.row, try rows.step());
    try std.testing.expectEqualStrings("istanbul été აბგ", rows.column_text(0));
    try std.testing.expect(rows.column_is_null(1));
}

const Mark = board.search.Mark;
const result_count_max = board.limits.search_result_count_max;

/// The fields of a ticket a search reads, in rule 5's order, named as the
/// index's columns and the API's `in`.
pub const Field = enum { name, id, description, comment };

/// A description's or comment's snippet (rule 8): the first `bytes` bytes.
pub const SnippetText = struct {
    buffer: [board.limits.search_snippet_chars_max * 4]u8,
    bytes: u16,

    pub fn text(snippet: *const SnippetText) []const u8 {
        std.debug.assert(snippet.bytes >= 1);
        return snippet.buffer[0..snippet.bytes];
    }
};

comptime {
    // A snippet's bytes fit its count.
    std.debug.assert(board.limits.search_snippet_chars_max * 4 <= std.math.maxInt(u16));
}

/// Where a result matched, and what that field gives: a name or ID match is
/// marked in the ticket's name or ID; a description or comment match in its
/// snippet.
pub const Match = union(Field) {
    name,
    id,
    description: SnippetText,
    comment: struct { snippet: SnippetText, number: u32, at: time.Time },
};

/// One ticket a search found, and its best match (rule 6).
pub const Result = struct {
    ticket_number: u32,
    stage: board.Stage,
    /// The ticket's name is the first `name_bytes` bytes.
    name_buffer: [board.limits.name_bytes_max]u8,
    name_bytes: u8,
    /// Every word matched whole, not with a character wrong or missing.
    exact: bool,
    /// In the name, the ID or the snippet, by `match`: the first `mark_count`.
    marks: [board.search.word_count_max]Mark,
    mark_count: u32,
    match: Match,

    pub fn name(result: *const Result) []const u8 {
        std.debug.assert(result.name_bytes >= 1);
        return result.name_buffer[0..result.name_bytes];
    }

    pub fn marks_slice(result: *const Result) []const Mark {
        std.debug.assert(result.mark_count >= 1);
        return result.marks[0..result.mark_count];
    }
};

/// A result's match in `field`, whose text is `text` of `chars` code points
/// with `marks`, and the count of marks it keeps: a name or an ID keeps them
/// all; a snippet keeps those inside it, and moves them in place to count
/// from its start.
fn match_make(
    field: Field,
    text: []const u8,
    chars: u32,
    marks: []Mark,
    comment: *const Comment,
) struct { match: Match, mark_count: u32 } {
    std.debug.assert(marks.len >= 1);
    const mark_count: u32 = @intCast(marks.len);
    return switch (field) {
        .name => .{ .match = .name, .mark_count = mark_count },
        .id => .{ .match = .id, .mark_count = mark_count },
        .description => description: {
            const cut = snippet_cut(text, chars, marks);
            break :description .{
                .match = .{ .description = cut.text },
                .mark_count = cut.mark_count,
            };
        },
        .comment => comment: {
            const cut = snippet_cut(text, chars, marks);
            break :comment .{
                .match = .{ .comment = .{
                    .snippet = cut.text,
                    .number = comment.number,
                    .at = comment.at,
                } },
                .mark_count = cut.mark_count,
            };
        },
    };
}

/// The snippet of `text`, of `chars` code points, with `marks` moved to
/// count from its start (rule 8), and the count of marks it keeps.
fn snippet_cut(
    text: []const u8,
    chars: u32,
    marks: []Mark,
) struct { text: SnippetText, mark_count: u32 } {
    std.debug.assert(marks.len >= 1);
    // Each code point is at least a byte.
    std.debug.assert(chars <= text.len);
    const cut = board.search.snippet(chars, marks);
    const bytes = code_points_bytes(text, cut.range);
    var snippet: SnippetText = .{ .buffer = undefined, .bytes = @intCast(bytes.len) };
    @memcpy(snippet.buffer[0..bytes.len], bytes);
    std.debug.assert(snippet.bytes >= 1);
    std.debug.assert(cut.mark_count >= 1);
    std.debug.assert(cut.mark_count <= marks.len);
    return .{ .text = snippet, .mark_count = cut.mark_count };
}

/// A search's results, best first (rule 7), and its working room. Large, so a
/// request keeps one in its fixed memory and passes it by pointer.
pub const Page = struct {
    results: [result_count_max]Result,
    result_count: u32,
    /// The search stopped early, at its row cap (rule 9) with rows left to
    /// read or at its time limit (rule 10), so older matches may be missing.
    capped: bool,
    work: Work,

    pub fn slice(page: *const Page) []const Result {
        std.debug.assert(page.result_count <= result_count_max);
        return page.results[0..page.result_count];
    }

    fn has(page: *const Page, ticket_number: u32) bool {
        std.debug.assert(ticket_number >= 1);
        for (page.slice()) |*result| {
            if (result.ticket_number == ticket_number) return true;
        }
        return false;
    }

    /// Fills the page: every exact match by field and newest ticket first,
    /// then every fuzzy one the same way, until it is full or it has read
    /// `row_count_max` rows of the index (rule 9).
    fn fill(page: *Page, reader: *Connection, row_count_max: u32) Connection.Error!void {
        std.debug.assert(reader.database.in_transaction());
        std.debug.assert(page.result_count == 0);
        std.debug.assert(!page.capped);
        std.debug.assert(page.work.row_count == 0);
        for ([_]board.search.Kind{ .exact, .fuzzy }) |kind| {
            for (std.enums.values(Field)) |field| {
                if (page.result_count == result_count_max) return;
                if (page.capped) return;
                try page.fill_field(reader, kind, field, row_count_max);
            }
        }
    }

    /// Adds the tickets whose `field` matches by `kind`, newest first, that the
    /// page does not hold yet, until it is full. A row the index gives once
    /// `row_count_max` are read is not read: the page is `capped`.
    fn fill_field(
        page: *Page,
        reader: *Connection,
        kind: board.search.Kind,
        field: Field,
        row_count_max: u32,
    ) Connection.Error!void {
        std.debug.assert(page.result_count < result_count_max);
        std.debug.assert(!page.capped);
        const work = &page.work;
        const index_query = work.query.index_query(@tagName(field), kind, &work.index_query);
        const statement = reader.statements.get(.search_match);
        defer statement.reset();
        try statement.bind_all(&.{.{ .text = index_query }});
        for (0..index_row_count_max) |_| {
            if (try statement.step() == .done) return;
            if (work.row_count == row_count_max) {
                page.capped = true;
                return;
            }
            work.row_count += 1;
            const row = try Row.of(statement.column_integer(0), field);
            if (page.has(row.ticket_number())) continue;
            if (try page.result_read(reader, kind, field, row)) {
                page.result_count += 1;
                if (page.result_count == result_count_max) return;
            }
        } else return error.Corrupt; // More rows than the board can hold.
    }

    /// Reads the field the index found and, when it matches by `kind`, fills
    /// the next result. False when it does not: the index finds candidates,
    /// and the rules decide. The exact pass keeps exact matches only: a word
    /// the index does not look up (one holding U+0000) may match there with a
    /// character wrong, which the fuzzy pass gives in its place. The ticket is
    /// read only when it is needed: a comment or ID that does not match costs
    /// no ticket read.
    fn result_read(
        page: *Page,
        reader: *Connection,
        kind: board.search.Kind,
        field: Field,
        row: Row,
    ) Connection.Error!bool {
        std.debug.assert(page.result_count < result_count_max);
        std.debug.assert(row.is_of(field));
        const ticket_number = row.ticket_number();
        const work = &page.work;
        const result = &page.results[page.result_count];
        var id_buffer: [board.ticket_id.id_bytes_max]u8 = undefined;
        const field_text: []const u8 = switch (field) {
            .name => name: {
                try ticket_read(reader, ticket_number, &work.ticket);
                break :name work.ticket.name();
            },
            .description => description: {
                try ticket_read(reader, ticket_number, &work.ticket);
                break :description work.ticket.description();
            },
            .id => board.ticket_id.format(ticket_number, &id_buffer),
            .comment => try comment_read(reader, row.comment, &work.comment),
        };
        // The index found the field by text it holds.
        std.debug.assert(field_text.len >= 1);
        const folded = board.search.code_points_fold(field_text, &work.code_points);
        const matched = work.query.field_match(folded, &result.marks) orelse return false;
        switch (kind) {
            .exact => if (!matched.exact) return false,
            // Every exact match is on the page from the exact pass.
            .fuzzy => std.debug.assert(!matched.exact),
        }
        switch (field) {
            .name, .description => {},
            .id, .comment => try ticket_read(reader, ticket_number, &work.ticket),
        }
        result.ticket_number = ticket_number;
        result.stage = work.ticket.stage;
        @memcpy(result.name_buffer[0..work.ticket.name_bytes], work.ticket.name());
        result.name_bytes = work.ticket.name_bytes;
        result.exact = matched.exact;
        const chars: u32 = @intCast(folded.len);
        const marks = result.marks[0..matched.mark_count];
        const result_match = match_make(field, field_text, chars, marks, &work.comment);
        result.mark_count = result_match.mark_count;
        result.match = result_match.match;
        std.debug.assert(result.mark_count >= 1);
        std.debug.assert(result.mark_count <= matched.mark_count);
        return true;
    }
};

/// The room a search works in: the query, the index query, the rows of the
/// index read so far, one field's folded text, and the ticket and comment
/// read last.
const Work = struct {
    query: board.search.Query,
    row_count: u32,
    index_query: [board.search.index_query_bytes_max]u8,
    code_points: [board.search.field_chars_max]u21,
    ticket: Ticket,
    comment: Comment,
};

/// The most rows the index holds: one for each ticket and each comment.
const index_row_count_max = board.limits.ticket_count_max + board.limits.comment_count_max;

/// What `search` can refuse, and its failures.
pub const SearchError = error{TooLong} || Connection.Error;

/// How far one search may go: at most `row_count_max` rows of the index
/// (rule 9) and at most `ms_max` of time (rule 10). Each defaults to the
/// board's own limit; the server takes less only for a test, to reach a
/// limit on a small board.
pub const Limits = struct {
    row_count_max: u32 = board.limits.search_row_count_max,
    ms_max: u32 = board.limits.search_ms_max,

    /// Whether each is within the board's own: a row cap of at least 1, and
    /// a time limit of 0 or more (0 stops at the first look at the clock).
    pub fn valid(limits: Limits) bool {
        if (limits.row_count_max < 1) return false;
        if (limits.row_count_max > board.limits.search_row_count_max) return false;
        return limits.ms_max <= board.limits.search_ms_max;
    }
};

/// The steps of SQLite's virtual machine between two looks at the clock. On
/// the full board FTS5's work in a slow search came to about 250 looks a
/// second (measured with the time limit added), so a search stops a few ms
/// after its limit on average, and reads the clock rarely. SQLite counts
/// the steps of each statement over all its runs, so a look can come in any
/// statement of the search, a ticket's read too; an interrupt anywhere in
/// `fill` is handled.
const progress_instruction_count: u31 = 1000;

/// The time a search must end by, as its progress handler sees it.
const Deadline = struct {
    io: std.Io,
    at: std.Io.Timestamp,

    pub fn on_progress(deadline: *Deadline) bool {
        return std.Io.Clock.awake.now(deadline.io).compare(.gte, deadline.at);
    }
};

/// Searches the board for `text` (valid UTF-8) on `reader`, and gives the
/// best tickets in `page`, at most 50, one result for each ticket, within
/// `limits` (rules 9 and 10): a search that reaches one stops there with the
/// results it has, `capped`. Its time is read through `io`. A query over 100
/// characters is `TooLong`; one that rule 1 gives no results gives an empty
/// page.
pub fn search(
    reader: *Connection,
    io: std.Io,
    text: []const u8,
    limits: Limits,
    page: *Page,
) SearchError!void {
    std.debug.assert(limits.valid());
    page.result_count = 0;
    page.capped = false;
    page.work.row_count = 0;
    if (!try page.work.query.parse(text)) return;
    const started_at = std.Io.Clock.awake.now(io);
    const duration_max = std.Io.Duration.fromMilliseconds(limits.ms_max);
    var deadline: Deadline = .{ .io = io, .at = started_at.addDuration(duration_max) };
    try reader.read(search_snapshot, .{ page, limits.row_count_max, &deadline });
    std.debug.assert(page.result_count <= result_count_max);
    std.debug.assert(page.work.row_count <= limits.row_count_max);
}

/// The part of `search` inside its read transaction. The progress handler
/// stops a statement once `deadline` has passed, FTS5's work inside a step
/// too; it is cleared before the read ends, as it would stop the commit.
fn search_snapshot(
    reader: *Connection,
    page: *Page,
    row_count_max: u32,
    deadline: *Deadline,
) Connection.Error!void {
    std.debug.assert(page.result_count == 0);
    const database = &reader.database;

    database.progress_handler_set(Deadline, deadline, progress_instruction_count);
    defer database.progress_handler_clear();

    page.fill(reader, row_count_max) catch |fill_error| switch (fill_error) {
        // Rule 10: the time ran out inside a statement. The page keeps the
        // results it had; one that was being read is not counted. A search
        // at its row cap returns at once, so it was not capped before.
        error.Interrupt => {
            std.debug.assert(!page.capped);
            page.capped = true;
            return;
        },
        else => |failure| return failure,
    };
    // Rule 9: a search capped by rows read every row it could first.
    if (page.capped) std.debug.assert(page.work.row_count == row_count_max);
}

/// A row of the index: a ticket's own, by its number, or a comment's.
const Row = union(enum) {
    ticket: u32,
    comment: CommentPlace,

    /// The row at `rowid` among `field`'s rows: a comment's for the comment
    /// field, else a ticket's. A rowid out of its range means a damaged file.
    fn of(rowid: i64, field: Field) error{Corrupt}!Row {
        const row: Row = switch (field) {
            .comment => .{ .comment = try CommentPlace.from_rowid(rowid) },
            .name, .id, .description => ticket: {
                if (rowid < 1) return error.Corrupt;
                if (rowid > board.limits.generated_number_max) return error.Corrupt;
                break :ticket .{ .ticket = @intCast(rowid) };
            },
        };
        std.debug.assert(row.is_of(field));
        std.debug.assert(row.ticket_number() >= 1);
        return row;
    }

    /// Whether the row is the kind `field`'s rows are: a comment's for the
    /// comment field, a ticket's for the others.
    fn is_of(row: Row, field: Field) bool {
        return switch (field) {
            .comment => row == .comment,
            .name, .id, .description => row == .ticket,
        };
    }

    /// The ticket the row is about.
    fn ticket_number(row: Row) u32 {
        const number = switch (row) {
            .ticket => |number| number,
            .comment => |place| place.ticket_number,
        };
        std.debug.assert(number >= 1);
        return number;
    }
};

/// Reads ticket `number`: the index holds a row only for a ticket on the board.
fn ticket_read(reader: *Connection, number: u32, ticket: *Ticket) Connection.Error!void {
    std.debug.assert(number >= 1);
    levels.ticket_read(reader, number, ticket) catch |read_error| switch (read_error) {
        error.NotFound => return error.Corrupt,
        else => |failure| return failure,
    };
}

/// Reads the comment at `place` into `comment`, and gives its text.
fn comment_read(
    reader: *Connection,
    place: CommentPlace,
    comment: *Comment,
) Connection.Error![]const u8 {
    std.debug.assert(reader.database.in_transaction());
    std.debug.assert(place.comment_number >= 1);
    const statement = reader.statements.get(.comment_get);
    defer statement.reset();
    try statement.bind_all(&.{.{ .integer = place.comment_number }});
    // The index holds a row for every comment and only for them, on its ticket.
    if (try statement.step() == .done) return error.Corrupt;
    try comment.read(statement);
    if (try statement.step() != .done) return error.Corrupt;
    if (comment.ticket != place.ticket_number) return error.Corrupt;
    return comment.text_buffer[0..comment.text_bytes];
}

/// The bytes of the code points in `range` of `text`, valid UTF-8.
fn code_points_bytes(text: []const u8, range: Mark) []const u8 {
    std.debug.assert(range.start < range.end);
    var view = std.unicode.Utf8View.initUnchecked(text).iterator();
    for (0..range.start) |_| _ = view.nextCodepoint() orelse unreachable; // Inside the text.
    const start_byte: u32 = @intCast(view.i);
    for (range.start..range.end) |_| _ = view.nextCodepoint() orelse unreachable;
    const end_byte: u32 = @intCast(view.i);
    std.debug.assert(start_byte < end_byte);
    return text[start_byte..end_byte];
}

test "a comment's rowid sorts by its ticket, then by itself, above every ticket" {
    const number_max = board.limits.generated_number_max;
    const first = CommentPlace.rowid(.{ .ticket_number = 1, .comment_number = 1 });
    try std.testing.expect(first > number_max);
    const next_ticket = CommentPlace.rowid(.{ .ticket_number = 2, .comment_number = 1 });
    const last_on_first = CommentPlace.rowid(.{
        .ticket_number = 1,
        .comment_number = number_max,
    });
    try std.testing.expect(next_ticket > last_on_first);
    const newer = CommentPlace.rowid(.{ .ticket_number = 1, .comment_number = 5 });
    const older = CommentPlace.rowid(.{ .ticket_number = 1, .comment_number = 4 });
    try std.testing.expect(newer > older);
    const last = CommentPlace.rowid(.{ .ticket_number = number_max, .comment_number = number_max });
    try std.testing.expectEqual(number_max * comment_rowid_base + number_max, last);
}

/// The rowids in the index that `query`, an FTS5 query, finds, highest first,
/// written into `rowids`.
fn test_found(store: *Store, query: [:0]const u8, rowids: []i64) ![]const i64 {
    std.debug.assert(query.len >= 1);
    std.debug.assert(rowids.len >= 1);
    var rows = try store.readers[0].database.prepare(
        "SELECT rowid FROM ticket_search WHERE ticket_search MATCH ?1 ORDER BY rowid DESC",
    );
    defer rows.finalize();

    try rows.bind_all(&.{.{ .text = query }});
    for (rowids, 0..) |*rowid, index| {
        if (try rows.step() == .done) return rowids[0..index];
        rowid.* = rows.column_integer(0);
    }
    try std.testing.expectEqual(.done, try rows.step());
    return rowids;
}

/// Checks that `query` finds exactly `expected` in the index, highest first.
fn test_expect_found(store: *Store, query: [:0]const u8, expected: []const i64) !void {
    var rowids: [8]i64 = undefined;
    std.debug.assert(expected.len <= rowids.len);
    const found = try test_found(store, query, &rowids);
    std.testing.expectEqualSlices(i64, expected, found) catch |failure| {
        std.debug.print("query: {s}\n", .{query});
        return failure;
    };
}

// Each change that adds, changes or removes text changes the index in the same
// transaction, so a search after it finds the new text and not the old.
test "each change keeps the search index to the board's text" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var ticket: Ticket = undefined;
    const login: tickets.New = .{ .parent = null, .name = "Login", .dates = null };
    try tickets.create(&store, &login, &testing.now, &ticket);
    const form: tickets.New = .{ .parent = 1, .name = "Form", .dates = null };
    try tickets.create(&store, &form, &testing.now, &ticket);
    try test_expect_found(&store, "name : \"login\"", &.{1});
    try test_expect_found(&store, "id : \"tl-2\"", &.{2});

    try tickets.rename(&store, 1, "Sign İn", &testing.now, &ticket);
    try test_expect_found(&store, "name : \"login\"", &.{});
    // The index holds the name folded by `search_fold`, as migration 9 does.
    try test_expect_found(&store, "name : \"sign in\"", &.{1});

    try tickets.set_description(&store, 2, "Fields for the address.", &testing.now, &ticket);
    try test_expect_found(&store, "description : \"address\"", &.{2});
    try tickets.set_description(&store, 2, "", &testing.now, &ticket);
    try test_expect_found(&store, "description : \"address\"", &.{});
    // A change that keeps the text, such as a move, leaves the row as it is.
    try tickets.move(&store, 2, .{ .stage = .done, .index = .bottom }, &testing.now, &ticket);
    try test_expect_found(&store, "name : \"form\"", &.{2});

    var comment: Comment = undefined;
    try comments.add(&store, 2, "The submit button is grey.", &testing.now, &comment);
    try comments.add(&store, 1, "Submit works now.", &testing.now, &comment);
    const on_form = CommentPlace.rowid(.{ .ticket_number = 2, .comment_number = 1 });
    const on_sign_in = CommentPlace.rowid(.{ .ticket_number = 1, .comment_number = 2 });
    try test_expect_found(&store, "comment : \"submit\"", &.{ on_form, on_sign_in });
    try comments.remove(&store, 2);
    try test_expect_found(&store, "comment : \"submit\"", &.{on_form});

    // A removed ticket takes its own row and its comments' rows with it.
    try tickets.remove(&store, 2);
    try test_expect_found(&store, "\"form\" OR \"submit\" OR \"tl-2\"", &.{});
    try test_expect_found(&store, "name : \"sign in\"", &.{1});
}

/// Makes a top-level ticket named `name` with `description`, and gives its
/// number.
fn test_ticket(store: *Store, name: []const u8, description: []const u8) !u32 {
    var ticket: Ticket = undefined;
    const new: tickets.New = .{ .parent = null, .name = name, .dates = null };
    try tickets.create(store, &new, &testing.now, &ticket);
    if (description.len > 0) {
        try tickets.set_description(store, ticket.number, description, &testing.now, &ticket);
    }
    return ticket.number;
}

/// Adds a comment with `text` to ticket `number`, and gives its number.
fn test_comment(store: *Store, number: u32, text: []const u8) !u32 {
    var comment: Comment = undefined;
    try comments.add(store, number, text, &testing.now, &comment);
    return comment.number;
}

/// What a test expects of one result: the ticket, the field, whether exact,
/// and the marks.
const TestExpected = struct { ticket: u32, field: Field, exact: bool, marks: []const Mark };

/// Searches `store` for `text` and checks the results are `expected`, in order.
fn test_expect_search(
    store: *Store,
    page: *Page,
    text: []const u8,
    expected: []const TestExpected,
) !void {
    try search(&store.readers[0], std.testing.io, text, .{}, page);
    errdefer std.debug.print("query: {s}\n", .{text});
    try std.testing.expectEqual(expected.len, page.result_count);
    for (expected, page.slice()) |want, *got| {
        try std.testing.expectEqual(want.ticket, got.ticket_number);
        try std.testing.expectEqual(want.field, std.meta.activeTag(got.match));
        try std.testing.expectEqual(want.exact, got.exact);
        try std.testing.expectEqualSlices(Mark, want.marks, got.marks_slice());
    }
}

test "a part word finds a ticket by its name, in any case, and marks it" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    _ = try test_ticket(&store, "The LOGIN page", "");
    _ = try test_ticket(&store, "Search", "");
    try test_expect_search(&store, &page, "login", &.{
        .{ .ticket = 1, .field = .name, .exact = true, .marks = &.{.{ .start = 4, .end = 9 }} },
    });
    const result = &page.results[0];
    try std.testing.expectEqualStrings("The LOGIN page", result.name());
    try std.testing.expectEqual(board.Stage.backlog, result.stage);
    try std.testing.expectEqual(Field.name, std.meta.activeTag(result.match));
    try test_expect_search(&store, &page, "logout", &.{});
}

test "one wrong letter finds a word of 6, not one of 5, and one missing letter a word of 5" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    _ = try test_ticket(&store, "Submit form", "");
    try test_expect_search(&store, &page, "submot", &.{
        .{ .ticket = 1, .field = .name, .exact = false, .marks = &.{.{ .start = 0, .end = 6 }} },
    });
    try test_expect_search(&store, &page, "furm", &.{});
    try test_expect_search(&store, &page, "sbmit", &.{
        .{ .ticket = 1, .field = .name, .exact = false, .marks = &.{.{ .start = 0, .end = 6 }} },
    });
    // A 5-character word with a wrong letter: none of its trigrams are left.
    _ = try test_ticket(&store, "Login", "");
    try test_expect_search(&store, &page, "lagin", &.{});
}

test "a query is read from 3 to 100 characters, has a word of 3, and past 100 is too long" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    _ = try test_ticket(&store, "ab c abc", "");
    try test_expect_search(&store, &page, "ab", &.{});
    try test_expect_search(&store, &page, "ab c", &.{});
    try test_expect_search(&store, &page, "abc", &.{
        .{ .ticket = 1, .field = .name, .exact = true, .marks = &.{.{ .start = 5, .end = 8 }} },
    });
    const longest = comptime testing.repeated("abc ", 25);
    try test_expect_search(&store, &page, longest, &.{
        .{ .ticket = 1, .field = .name, .exact = true, .marks = &.{.{ .start = 5, .end = 8 }} },
    });
    const too_long = search(&store.readers[0], std.testing.io, longest ++ "x", .{}, &page);
    try std.testing.expectError(error.TooLong, too_long);
}

test "marks count code points, after é and 🙂, and an ID is found" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    _ = try test_ticket(&store, "é🙂 Login", "");
    try test_expect_search(&store, &page, "login", &.{
        .{ .ticket = 1, .field = .name, .exact = true, .marks = &.{.{ .start = 3, .end = 8 }} },
    });
    try test_expect_search(&store, &page, "TL-1", &.{
        .{ .ticket = 1, .field = .id, .exact = true, .marks = &.{.{ .start = 0, .end = 4 }} },
    });
}

// Ticket 1 matches by its name, 2 by its description and 3 by a comment, all
// exactly; 4 by its name with a wrong letter. Ticket 5 matches by its name and
// a comment, and gives one result, its name. Rule 7: exact first, then by
// field, then newest first.
test "results come exact first, then by field, then newest first, one for each ticket" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    _ = try test_ticket(&store, "Submit", "");
    _ = try test_ticket(&store, "Form", "The submit button.");
    const third = try test_ticket(&store, "Page", "");
    const comment_number = try test_comment(&store, third, "Submit fails.");
    _ = try test_ticket(&store, "Submot", "");
    const fifth = try test_ticket(&store, "Submit again", "");
    _ = try test_comment(&store, fifth, "Submit twice.");
    try test_expect_search(&store, &page, "submit", &.{
        .{ .ticket = 5, .field = .name, .exact = true, .marks = &.{.{ .start = 0, .end = 6 }} },
        .{ .ticket = 1, .field = .name, .exact = true, .marks = &.{.{ .start = 0, .end = 6 }} },
        .{
            .ticket = 2,
            .field = .description,
            .exact = true,
            .marks = &.{.{ .start = 4, .end = 10 }},
        },
        .{ .ticket = 3, .field = .comment, .exact = true, .marks = &.{.{ .start = 0, .end = 6 }} },
        .{ .ticket = 4, .field = .name, .exact = false, .marks = &.{.{ .start = 0, .end = 6 }} },
    });
    const description = &page.results[2].match.description;
    try std.testing.expectEqualStrings("The submit button.", description.text());
    const comment = &page.results[3].match.comment;
    try std.testing.expectEqualStrings("Submit fails.", comment.snippet.text());
    try std.testing.expectEqual(comment_number, comment.number);
    try std.testing.expectEqualStrings(&testing.now, &comment.at);
}

test "quotes and FTS5 operators in a query are plain text" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    _ = try test_ticket(&store, "Say \"hi\" NOT now", "");
    try test_expect_search(&store, &page, "\"hi\" NOT", &.{
        .{ .ticket = 1, .field = .name, .exact = true, .marks = &.{
            .{ .start = 4, .end = 8 },
            .{ .start = 9, .end = 12 },
        } },
    });
    const queries = [_][]const u8{ "NEAR(a b)", "x OR y*", "^col:", "\"\"\"", "AND AND", "{name}" };
    for (queries) |query| try search(&store.readers[0], std.testing.io, query, .{}, &page);
}

test "a removed ticket's text and a removed comment's are not found" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    const first = try test_ticket(&store, "Login", "");
    const second = try test_ticket(&store, "Logout", "");
    const comment_number = try test_comment(&store, first, "Login fails.");
    try tickets.remove(&store, second);
    try comments.remove(&store, comment_number);
    try test_expect_search(&store, &page, "logout", &.{});
    try test_expect_search(&store, &page, "fails", &.{});
}

test "a long text's snippet is 160 characters from 40 before the match" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    const before = comptime testing.repeated("é", 100);
    const after = comptime testing.repeated("x", 200);
    _ = try test_ticket(&store, "Form", before ++ "submit" ++ after);
    try test_expect_search(&store, &page, "submit", &.{
        .{
            .ticket = 1,
            .field = .description,
            .exact = true,
            .marks = &.{.{ .start = 40, .end = 46 }},
        },
    });
    const expected = comptime testing.repeated("é", 40) ++ "submit" ++ testing.repeated("x", 114);
    try std.testing.expectEqualStrings(expected, page.results[0].match.description.text());
}

test "a search gives the 50 newest of more matching tickets" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    for (0..board.limits.search_result_count_max + 1) |_| _ = try test_ticket(&store, "Login", "");
    try search(&store.readers[0], std.testing.io, "login", .{}, &page);
    try std.testing.expectEqual(board.limits.search_result_count_max, page.result_count);
    const newest = board.limits.search_result_count_max + 1;
    try std.testing.expectEqual(newest, page.results[0].ticket_number);
    try std.testing.expectEqual(2, page.results[page.result_count - 1].ticket_number);
}

// Rule 9: each pass reads both "Backup" rows, so the search reads 4 rows: a
// cap of 4 is not reached, and a cap of 3 stops the fuzzy pass at its last
// row, with the same results, as both tickets came in the exact pass.
test "the cap counts the rows read over both passes" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    _ = try test_ticket(&store, "Backup", "");
    _ = try test_ticket(&store, "Backup", "");
    for ([_]u32{ 4, 3 }) |cap| {
        try search(&store.readers[0], std.testing.io, "backup", .{ .row_count_max = cap }, &page);
        try std.testing.expectEqual(cap == 3, page.capped);
        try std.testing.expectEqual(2, page.result_count);
        try std.testing.expectEqual(2, page.results[0].ticket_number);
        try std.testing.expectEqual(1, page.results[1].ticket_number);
    }
}

// Five names give five exact rows, newest first; a cap of 4 stops before the
// oldest, so ticket 1 is missing.
test "a capped search gives the newest matches it read" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    for (0..5) |_| _ = try test_ticket(&store, "Backup", "");
    try search(&store.readers[0], std.testing.io, "backup", .{ .row_count_max = 4 }, &page);
    try std.testing.expect(page.capped);
    try std.testing.expectEqual(4, page.result_count);
    for (page.slice(), [_]u32{ 5, 4, 3, 2 }) |*result, number| {
        try std.testing.expectEqual(number, result.ticket_number);
    }
}

// The page fills with 50 results after 50 rows, so a cap of 50 is not
// reached: the search stops as it is full, not at the cap.
test "a page that fills at the cap is not capped" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    const count = board.limits.search_result_count_max;
    for (0..count + 1) |_| _ = try test_ticket(&store, "Login", "");
    try search(&store.readers[0], std.testing.io, "login", .{ .row_count_max = count }, &page);
    try std.testing.expectEqual(count, page.result_count);
    try std.testing.expect(!page.capped);
}

/// A board for the time limit's tests: 10 old tickets with 100 comments each,
/// "A comment", which "comment q" reads but does not match, then 3 new ones
/// with "comment q", which it matches. Reading the 1,000 old comments' rows
/// takes one statement well past `progress_instruction_count` steps.
fn test_time_board(store: *Store) !void {
    for (0..10) |_| {
        const number = try test_ticket(store, "Report", "");
        for (0..100) |_| _ = try test_comment(store, number, "A comment");
    }
    for (0..3) |_| _ = try test_comment(store, try test_ticket(store, "Notes", ""), "comment q");
}

// Rule 10: a limit of 0 ms has passed at the progress handler's first look,
// and the 1,000 old rows make sure there is one, so the search stops whatever
// the load. Where it stops depends on how many segments the index holds
// (the checkpointer merges them on its own thread), so the test checks only
// that the matches it kept are the newest, in order.
test "a search past its time limit stops with the matches it found" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    try test_time_board(&store);
    const limits: Limits = .{ .ms_max = 0 };
    try search(&store.readers[0], std.testing.io, "comment q", limits, &page);
    try std.testing.expect(page.capped);
    try std.testing.expect(page.result_count <= 3);
    const newest = [_]u32{ 13, 12, 11 };
    for (page.slice(), newest[0..page.result_count]) |*result, number| {
        try std.testing.expectEqual(number, result.ticket_number);
    }
    // Within its limits the same search reads every row, and is not capped.
    try search(&store.readers[0], std.testing.io, "comment q", .{}, &page);
    try std.testing.expect(!page.capped);
    try std.testing.expectEqual(3, page.result_count);
}

// After any search, one its time stopped too, the reader's progress handler
// is gone; after the stopped one a statement of many more steps than
// `progress_instruction_count` runs to its end on the reader.
test "a search clears its time limit from the reader, a stopped search too" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    try test_time_board(&store);
    // One search that ends within its limits, and one stopped by its time.
    const reader = &store.readers[0];
    try search(reader, std.testing.io, "comment q", .{}, &page);
    try std.testing.expect(!page.capped);
    try std.testing.expect(!reader.database.progress_handler_active);
    const limits: Limits = .{ .ms_max = 0 };
    try search(reader, std.testing.io, "comment q", limits, &page);
    try std.testing.expect(page.capped);
    try test_steps_run(reader);
}

/// Runs a statement of 100,000 steps and more on `reader` to its end: after
/// a stopped search, the connection still answers, and no handler with a
/// past deadline is left to stop it.
fn test_steps_run(reader: *Connection) !void {
    try std.testing.expect(!reader.database.in_transaction());
    try std.testing.expect(!reader.database.progress_handler_active);

    var count = try reader.database.prepare("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL " ++
        "SELECT i + 1 FROM n WHERE i < 100000) SELECT count(*) FROM n");
    defer count.finalize();

    try std.testing.expectEqual(.row, try count.step());
    try std.testing.expectEqual(100_000, count.column_integer(0));
}

// Rule 5: a ticket's newest comment comes first among its comments.
test "the newest of a ticket's matching comments is its match" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    const number = try test_ticket(&store, "Form", "");
    _ = try test_comment(&store, number, "Submit is grey.");
    const newer = try test_comment(&store, number, "Now submit works.");
    try test_expect_search(&store, &page, "submit", &.{
        .{
            .ticket = 1,
            .field = .comment,
            .exact = true,
            .marks = &.{.{ .start = 4, .end = 10 }},
        },
    });
    try std.testing.expectEqual(newer, page.results[0].match.comment.number);
}

// Rule 6: an exact match in a later field beats a fuzzy one in an earlier
// field, and the ticket is not given again by the fuzzy pass.
test "a ticket's exact match in its description beats a fuzzy one in its name" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    _ = try test_ticket(&store, "Submot", "Submit the form.");
    try test_expect_search(&store, &page, "submit", &.{
        .{
            .ticket = 1,
            .field = .description,
            .exact = true,
            .marks = &.{.{ .start = 0, .end = 6 }},
        },
    });
}

// U+0000 ends an FTS5 query's text, so a word that holds it is not looked up;
// it is still checked, beside a word that is.
test "a query word that holds U+0000 is checked but not looked up" {
    var directory = sqlite.testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();
    var page: Page = undefined;

    _ = try test_ticket(&store, "ab\x00cde form", "");
    try test_expect_search(&store, &page, "ab\x00cde", &.{});
    try test_expect_search(&store, &page, "ab\x00cde form", &.{
        .{ .ticket = 1, .field = .name, .exact = true, .marks = &.{
            .{ .start = 0, .end = 6 },
            .{ .start = 7, .end = 11 },
        } },
    });
    // Found by "form" in the exact pass, the word with U+0000 matches with a
    // character wrong: a fuzzy match, given by the fuzzy pass.
    _ = try test_ticket(&store, "abxcde form", "");
    try test_expect_search(&store, &page, "form ab\x00cde", &.{
        .{ .ticket = 1, .field = .name, .exact = true, .marks = &.{
            .{ .start = 0, .end = 6 },
            .{ .start = 7, .end = 11 },
        } },
        .{ .ticket = 2, .field = .name, .exact = false, .marks = &.{
            .{ .start = 0, .end = 6 },
            .{ .start = 7, .end = 11 },
        } },
    });
}

// Each ticket made is its own commit and adds a segment to the index (FTS5's
// own merge is off, migration 11); one merge step folds level 0's segments,
// and search still finds every ticket.
test "a merge step merges the search index's segments" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();

    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    const database = &store.writer.database;
    const ticket_count: u32 = 12;
    // Under FTS5's crisis merge, which would merge inside a commit.
    comptime std.debug.assert(ticket_count < settings.search_segment_count_crisis);
    try testing.tickets_make(&store, ticket_count);
    const segment_count_before = try segment_count(database);
    try std.testing.expect(segment_count_before >= ticket_count);
    try merge_step(database, settings.search_merge_page_count);
    // The step merges all of level 0, where every segment is, into one.
    try std.testing.expectEqual(1, try segment_count(database));

    var found = try database.prepare(
        "SELECT count(*) FROM ticket_search WHERE ticket_search MATCH 'name : \"ticket\"'",
    );
    defer found.finalize();

    try std.testing.expectEqual(.row, try found.step());
    try std.testing.expectEqual(ticket_count, found.column_integer(0));
}
