//! The tools an MCP client can call, one row each, in the order `tools/list`
//! gives them. Each does what its HTTP route does, through the same operation.

const std = @import("std");
const api = @import("api");
const board = @import("board");
const snapshot = @import("snapshot");
const protocol = @import("protocol.zig");
const calls = @import("calls.zig");

/// One tool, as `tools/list` gives it.
pub const Tool = struct {
    /// The name a client calls it by: `a-z` and `_` only.
    name: []const u8,
    /// A short title for people.
    title: []const u8,
    /// What it does and gives, for the model that picks a tool.
    description: []const u8,
    /// Its input's JSON Schema (draft 2020-12), as JSON text.
    input_schema: []const u8,
    /// What it does to the board.
    effect: Effect,
    /// A second call with the same arguments changes nothing more.
    idempotent: bool,
    /// What a call does.
    call: calls.Call,

    /// What a tool does to the board, which sets its read-only and
    /// destructive hints: only a read is read-only, only a removal destroys.
    pub const Effect = enum { read, change, removal };

    /// Writes the tool as `tools/list` gives it: its name, title,
    /// description, input schema and all four hints, none left to the spec's
    /// defaults.
    fn write(tool: *const Tool, json: *api.answer.Json) api.answer.Json.Error!void {
        std.debug.assert(tool.name.len >= 1);
        std.debug.assert(tool.input_schema[0] == '{');
        try json.beginObject();
        try json.objectField("name");
        try json.write(tool.name);
        try json.objectField("title");
        try json.write(tool.title);
        try json.objectField("description");
        try json.write(tool.description);
        try json.objectField("inputSchema");
        try json.beginWriteRaw();
        try json.writer.writeAll(tool.input_schema);
        json.endWriteRaw();
        try json.objectField("annotations");
        try json.beginObject();
        try json.objectField("readOnlyHint");
        try json.write(tool.effect == .read);
        try json.objectField("destructiveHint");
        try json.write(tool.effect == .removal);
        try json.objectField("idempotentHint");
        try json.write(tool.idempotent);
        // The tools touch only this board, never the world outside it.
        try json.objectField("openWorldHint");
        try json.write(false);
        try json.endObject();
        try json.endObject();
    }
};

/// A ticket's ID, in a schema.
const ticket_id = "{\"type\":\"string\",\"description\":\"A ticket's ID, such as TL-4.\"}";
/// A comment's ID, in a schema.
const comment_id = "{\"type\":\"string\",\"description\":\"A comment's ID, such as C-9.\"}";
/// A decision's ID, in a schema.
const decision_id = "{\"type\":\"string\",\"description\":\"A decision's ID, such as D-3.\"}";
/// A column of a level, in a schema.
const column = "{\"type\":\"string\",\"enum\":[\"backlog\",\"todo\",\"in_progress\",\"done\"]}";
/// A ticket's colour or null, in a schema: the names built from
/// `board.Colour`, so the schema offers every colour the board takes.
const colour_or_null = names: {
    var text: []const u8 = "{\"type\":[\"string\",\"null\"],\"enum\":[";
    for (std.enums.values(board.Colour)) |colour| text = text ++ "\"" ++ colour.name() ++ "\",";
    break :names text ++ "null]}";
};
/// The colours' names as words, "red, orange, ... or purple", from
/// `board.Colour`.
const colour_words = words: {
    const colours = std.enums.values(board.Colour);
    var text: []const u8 = "";
    for (colours, 0..) |colour, index| {
        if (index == colours.len - 1) {
            text = text ++ " or ";
        } else if (index > 0) {
            text = text ++ ", ";
        }
        text = text ++ colour.name();
    }
    break :words text;
};
/// A date, in a schema.
const date = "{\"type\":\"string\",\"description\":\"A date, YYYY-MM-DD.\"}";
/// A date or null, in a schema.
const date_or_null = "{\"type\":[\"string\",\"null\"],\"description\":\"A date, YYYY-MM-DD.\"}";

/// The schema of an object with `properties` (JSON members) and the names in
/// `required` (a JSON list's items), which takes no other member.
fn object(comptime properties: []const u8, comptime required: []const u8) []const u8 {
    // Each part is the inside of its JSON object or list: members or names.
    comptime std.debug.assert(properties[0] == '"');
    if (required.len > 0) comptime std.debug.assert(required[0] == '"');
    return "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\"," ++
        "\"type\":\"object\",\"properties\":{" ++ properties ++ "}," ++
        "\"required\":[" ++ required ++ "],\"additionalProperties\":false}";
}

/// A decision's options, in a schema: each a label, a one-line cost, and
/// whether it is the one recommended.
const decision_options = "{\"type\":\"array\",\"description\":\"2 to 6 options, " ++
    "exactly one recommended.\",\"items\":" ++ object(
    "\"label\":{\"type\":\"string\"},\"cost\":{\"type\":\"string\"," ++
        "\"description\":\"What choosing it costs, in one line.\"}," ++
        "\"recommended\":{\"type\":\"boolean\"}",
    "\"label\",\"cost\",\"recommended\"",
) ++ "}";
/// A decision's answer, in a schema: one option by its index, or an
/// "Other" answer in words.
const decision_answer = "{\"type\":\"object\",\"description\":\"Exactly one of " ++
    "`option` (an option's index, from 0) and `other` (an answer in words).\"," ++
    "\"properties\":{\"option\":{\"type\":\"integer\"},\"other\":{\"type\":\"string\"}}," ++
    "\"minProperties\":1,\"maxProperties\":1,\"additionalProperties\":false}";

/// The text every change's description ends with.
const gives_ticket = " Gives the ticket as it is after the change.";

/// Every tool, in the order `tools/list` gives them.
pub const table = [_]Tool{
    .{
        .name = "get_level",
        .title = "Read a level",
        .description = "Reads one level of the board: the top level, or the sub-tickets of " ++
            "`parent`. Gives the parent with the tickets above it (its trail), the parent's " ++
            "comment count (its comments and those on every ticket below it; null at the " ++
            "top), the parent's progress (the tickets below it at any depth, by column; " ++
            "null at the top), and each column's first page of cards, top first, with the " ++
            "`next` cursor that `list_column` takes for more. A card's progress and " ++
            "comment count include every ticket below it, as the parent's do.",
        .input_schema = object("\"parent\":" ++ ticket_id, ""),
        .effect = .read,
        .idempotent = true,
        .call = calls.get_level,
    },
    .{
        .name = "list_column",
        .title = "Read more of a column",
        .description = "Reads the next page of one column of a level (the top level, or " ++
            "the sub-tickets of `parent`), after the cursor `after`: the `next` that " ++
            "`get_level` or the page before gave. Gives the cards, counted as `get_level` " ++
            "counts them, and the next cursor, or null at the column's end.",
        .input_schema = object(
            "\"parent\":" ++ ticket_id ++ ",\"column\":" ++ column ++
                ",\"after\":{\"type\":\"string\",\"description\":\"A page's next cursor.\"}",
            "\"column\",\"after\"",
        ),
        .effect = .read,
        .idempotent = true,
        .call = calls.list_column,
    },
    .{
        .name = "get_ticket",
        .title = "Read a ticket",
        .description = "Reads one ticket: its name, column, dates, description and " ++
            "parent, with the tickets above it (its trail).",
        .input_schema = object("\"id\":" ++ ticket_id, "\"id\""),
        .effect = .read,
        .idempotent = true,
        .call = calls.get_ticket,
    },
    .{
        .name = "search_tickets",
        .title = "Search the board",
        .description = std.fmt.comptimePrint("Finds tickets by text in their names, IDs, " ++
            "descriptions and comments: part words match, and a word of {d} or more " ++
            "characters with one character missing, or of {d} or more with one wrong, " ++
            "still matches. Gives at most {d} tickets, best first, each with its column " ++
            "and where it matched (name, ID, description or comment, with the matched " ++
            "parts marked by code point). The query is trimmed. Over {d} characters it " ++
            "is refused as too long. Under {d} characters, or with no word of {d} or " ++
            "more, it gives no results. A search reads at most {d} rows of the index, " ++
            "the newest first, for at most {d} ms; `capped` is true when it stopped " ++
            "at either, so older matches may be missing.", .{
            board.search.word_chars_missing_min,
            board.search.word_chars_wrong_min,
            board.limits.search_result_count_max,
            board.limits.search_query_chars_max,
            board.limits.search_query_chars_min,
            board.search.word_chars_indexed_min,
            board.limits.search_row_count_max,
            board.limits.search_ms_max,
        }),
        .input_schema = object("\"query\":{\"type\":\"string\"}", "\"query\""),
        .effect = .read,
        .idempotent = true,
        .call = calls.search_tickets,
    },
    .{
        .name = "create_ticket",
        .title = "Make a ticket",
        .description = "Makes a ticket at the bottom of Backlog: at the top level, or as a " ++
            "sub-ticket of `parent`. `start` and `due` are both given or both left out." ++
            " Gives the new ticket.",
        .input_schema = object(
            "\"name\":{\"type\":\"string\"},\"parent\":" ++ ticket_id ++
                ",\"start\":" ++ date ++ ",\"due\":" ++ date,
            "\"name\"",
        ),
        .effect = .change,
        .idempotent = false,
        .call = calls.create_ticket,
    },
    .{
        .name = "rename_ticket",
        .title = "Rename a ticket",
        .description = "Gives a ticket a new name." ++ gives_ticket,
        .input_schema = object(
            "\"id\":" ++ ticket_id ++ ",\"name\":{\"type\":\"string\"}",
            "\"id\",\"name\"",
        ),
        .effect = .change,
        .idempotent = true,
        .call = calls.rename_ticket,
    },
    .{
        .name = "set_schedule",
        .title = "Set a ticket's dates",
        .description = "Sets a ticket's start and due dates, or clears both when both are " ++
            "null." ++ gives_ticket,
        .input_schema = object(
            "\"id\":" ++ ticket_id ++ ",\"start\":" ++ date_or_null ++
                ",\"due\":" ++ date_or_null,
            "\"id\",\"start\",\"due\"",
        ),
        .effect = .change,
        .idempotent = true,
        .call = calls.set_schedule,
    },
    .{
        .name = "set_description",
        .title = "Set a ticket's description",
        .description = "Replaces a ticket's description; an empty or blank one clears it." ++
            gives_ticket,
        .input_schema = object(
            "\"id\":" ++ ticket_id ++ ",\"description\":{\"type\":\"string\"}",
            "\"id\",\"description\"",
        ),
        .effect = .change,
        .idempotent = true,
        .call = calls.set_description,
    },
    .{
        .name = "move_ticket",
        .title = "Move a ticket",
        .description = "Moves a ticket to `column`, among its siblings: to `index` (0 is " ++
            "the top), or to the bottom when `index` is left out." ++ gives_ticket,
        .input_schema = object(
            "\"id\":" ++ ticket_id ++ ",\"column\":" ++ column ++
                ",\"index\":{\"type\":\"integer\"}",
            "\"id\",\"column\"",
        ),
        .effect = .change,
        .idempotent = true,
        .call = calls.move_ticket,
    },
    .{
        .name = "set_ticket_colour",
        .title = "Set a ticket's colour",
        .description = "Gives a ticket's card a colour (" ++ colour_words ++ "), or " ++
            "clears it when `colour` is null." ++ gives_ticket,
        .input_schema = object(
            "\"id\":" ++ ticket_id ++ ",\"colour\":" ++ colour_or_null,
            "\"id\",\"colour\"",
        ),
        .effect = .change,
        .idempotent = true,
        .call = calls.set_ticket_colour,
    },
    .{
        .name = "remove_ticket",
        .title = "Remove a ticket",
        .description = "Removes a ticket that has no sub-tickets, with its comments.",
        .input_schema = object("\"id\":" ++ ticket_id, "\"id\""),
        .effect = .removal,
        .idempotent = true,
        .call = calls.remove_ticket,
    },
    .{
        .name = "list_comments",
        .title = "Read comments",
        .description = "Reads a page of the comments on a ticket and on every ticket under " ++
            "it, newest first, before the comment `before` (the `next` of the last page " ++
            "read), or from the newest. Each comment gives the name of the ticket it is on.",
        .input_schema = object(
            "\"ticket_id\":" ++ ticket_id ++ ",\"before\":" ++ comment_id,
            "\"ticket_id\"",
        ),
        .effect = .read,
        .idempotent = true,
        .call = calls.list_comments,
    },
    .{
        .name = "add_comment",
        .title = "Add a comment",
        .description = "Adds a comment to a ticket. Gives the new comment.",
        .input_schema = object(
            "\"ticket_id\":" ++ ticket_id ++ ",\"text\":{\"type\":\"string\"}",
            "\"ticket_id\",\"text\"",
        ),
        .effect = .change,
        .idempotent = false,
        .call = calls.add_comment,
    },
    .{
        .name = "remove_comment",
        .title = "Remove a comment",
        .description = "Removes a comment.",
        .input_schema = object("\"id\":" ++ comment_id, "\"id\""),
        .effect = .removal,
        .idempotent = true,
        .call = calls.remove_comment,
    },
    .{
        .name = "ask_decision",
        .title = "Ask the operator to decide",
        .description = "Asks the operator a question on a ticket, or on the board " ++
            "itself when `ticket_id` is left out, when the choice is theirs to make: " ++
            "scope, behaviour they would notice, or a real trade-off. " ++
            "Give 2 to 6 options, each with a one-line cost, exactly one recommended, " ++
            "and your name as `asked_by`. The decision stays open until the operator " ++
            "answers on the board; read it later with `get_decision` or " ++
            "`list_decisions`. Gives the new decision.",
        .input_schema = object(
            "\"ticket_id\":" ++ ticket_id ++ ",\"question\":{\"type\":\"string\"}," ++
                "\"options\":" ++ decision_options ++ ",\"asked_by\":{\"type\":\"string\"," ++
                "\"description\":\"The asking agent's name.\"}",
            "\"question\",\"options\",\"asked_by\"",
        ),
        .effect = .change,
        .idempotent = false,
        .call = calls.ask_decision,
    },
    .{
        .name = "record_decision",
        .title = "Record your own decision",
        .description = "Records a decision you made yourself, already decided by you, " ++
            "when you were sure enough not to ask: the operator sees it on the board " ++
            "and can reopen it. Give the question and options as `ask_decision` takes " ++
            "them, your name as `agent`, the `answer` you chose, and a `note` with why; " ++
            "with no `ticket_id`, it is on the board itself. Gives the decision.",
        .input_schema = object(
            "\"ticket_id\":" ++ ticket_id ++ ",\"question\":{\"type\":\"string\"}," ++
                "\"options\":" ++ decision_options ++ ",\"agent\":{\"type\":\"string\"," ++
                "\"description\":\"Your name.\"},\"answer\":" ++ decision_answer ++
                ",\"note\":{\"type\":\"string\",\"description\":\"Why, in a line or two.\"}",
            "\"question\",\"options\",\"agent\",\"answer\"",
        ),
        .effect = .change,
        .idempotent = false,
        .call = calls.record_decision,
    },
    .{
        .name = "list_decisions",
        .title = "Read decisions",
        .description = "Reads a page of the `open` or `decided` decisions on a ticket " ++
            "(`parent`) and on every ticket below it, or on the whole board when " ++
            "`parent` is left out: open ones oldest first, decided ones newest first, " ++
            "after the decision `after` (the `next` of the last page read). Gives the " ++
            "decisions, the next cursor, and the open and decided counts. A decision on " ++
            "the board itself, with a null `ticketId` and `ticketName`, is listed only " ++
            "when `parent` is left out.",
        .input_schema = object(
            "\"parent\":" ++ ticket_id ++ ",\"state\":{\"type\":\"string\"," ++
                "\"enum\":[\"open\",\"decided\"]},\"after\":" ++ decision_id,
            "\"state\"",
        ),
        .effect = .read,
        .idempotent = true,
        .call = calls.list_decisions,
    },
    .{
        .name = "get_decision",
        .title = "Read a decision",
        .description = "Reads one decision: its question and options, who asked, and, " ++
            "once decided, the answer, who decided, when, and the note; `ticketId` and " ++
            "`ticketName` are null for a decision on the board itself. Use it to see " ++
            "whether the operator has answered a decision you asked.",
        .input_schema = object("\"id\":" ++ decision_id, "\"id\""),
        .effect = .read,
        .idempotent = true,
        .call = calls.get_decision,
    },
};

comptime {
    // Eighteen tools, as in the design; each name unique and of `a-z` and `_`
    // only, as clients match them.
    std.debug.assert(table.len == 18);
    @setEvalBranchQuota(10_000);
    for (table, 0..) |tool, index| {
        std.debug.assert(tool.name.len >= 1);
        for (tool.name) |character| {
            if (character != '_') std.debug.assert(std.ascii.isLower(character));
        }
        for (table[index + 1 ..]) |other| std.debug.assert(!std.mem.eql(u8, tool.name, other.name));
    }
}

/// The tool named `name`, or null for none: a call to an unknown tool is
/// answered `-32602`, as its params name no tool the server has.
pub fn find(name: []const u8) ?*const Tool {
    std.debug.assert(name.len <= api.limits.body_bytes_max);
    for (&table) |*tool| {
        if (std.mem.eql(u8, tool.name, name)) {
            std.debug.assert(tool.name.len == name.len);
            return tool;
        }
    }
    return null;
}

/// Writes `tools/list`'s members inside the open result: every tool, then how
/// long a client may keep the list.
pub fn list_write(json: *api.answer.Json) api.answer.Json.Error!void {
    // Inside the result, inside the message.
    std.debug.assert(json.indent_level >= 2);
    const indent_level = json.indent_level;
    try json.objectField("tools");
    try json.beginArray();
    for (&table) |*tool| try tool.write(json);
    try json.endArray();
    try protocol.cache_write(json);
    std.debug.assert(json.indent_level == indent_level);
}

/// `tools/list`'s members, inside a result inside a message, as written.
fn test_list_json(json: *api.answer.Json) api.answer.Json.Error!void {
    try json.beginObject();
    try json.objectField("result");
    try json.beginObject();
    try list_write(json);
    try json.endObject();
    try json.endObject();
}

// The whole list as a client gets it, checked against a snapshot that a
// person reads when it changes (`zig build test -Dsnapshot=true` rewrites it).
test "the tool list gives every tool in the table's order" {
    var buffer: [32 * 1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    var json: api.answer.Json = .{ .writer = &writer, .options = api.answer.options };
    try test_list_json(&json);

    var list_snapshot = snapshot.Snapshot(std.testing.allocator, @src()).init(std.testing.io);
    defer list_snapshot.deinit();

    try list_snapshot.snap(writer.buffered());
}

// Eighteen tools, as in the design; each name unique and of `a-z` and `_`
// only, as clients match them.
test "each tool has a unique plain name" {
    try std.testing.expectEqual(18, table.len);
    for (&table, 0..) |*tool, index| {
        try std.testing.expect(tool.name.len >= 1);
        for (tool.name) |character| {
            if (character != '_') try std.testing.expect(std.ascii.isLower(character));
        }
        for (table[index + 1 ..]) |*other| {
            try std.testing.expect(!std.mem.eql(u8, tool.name, other.name));
        }
    }
}

// Each schema is JSON, an object that takes no other member, of the 2020-12
// draft; each tool sets all four hints, and only a removal is destructive.
test "each tool's input schema is a closed JSON object" {
    for (&table) |*tool| {
        const parsed = try std.json.parseFromSlice(
            std.json.Value,
            std.testing.allocator,
            tool.input_schema,
            .{
                .duplicate_field_behavior = .@"error",
                .ignore_unknown_fields = false,
                .allocate = .alloc_always,
            },
        );
        defer parsed.deinit();

        const schema = parsed.value.object;
        try std.testing.expectEqualStrings("object", schema.get("type").?.string);
        try std.testing.expectEqual(false, schema.get("additionalProperties").?.bool);
        try std.testing.expectEqualStrings(
            "https://json-schema.org/draft/2020-12/schema",
            schema.get("$schema").?.string,
        );
        const removal = std.mem.startsWith(u8, tool.name, "remove_");
        try std.testing.expectEqual(removal, tool.effect == .removal);
    }
}

// Names are matched exactly: another case of letters is another name.
test "a tool is found by its name, and an unknown name finds none" {
    try std.testing.expectEqualStrings("move_ticket", find("move_ticket").?.name);
    try std.testing.expectEqual(null, find("delete_board"));
    try std.testing.expectEqual(null, find("Move_Ticket"));
    try std.testing.expectEqual(null, find(""));
}
