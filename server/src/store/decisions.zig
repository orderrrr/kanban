//! The decisions: questions agents ask the operator on a ticket. The changes
//! each run in one transaction on the writer: their checks in the order of
//! `board.refusal.order`, then their writes, then the commit, or nothing at
//! all. The reads each run in one read transaction.

const std = @import("std");
const Store = @import("Store.zig");
const Connection = @import("Connection.zig");
const Decision = @import("Decision.zig");
const testing = @import("testing.zig");

/// What `get` can refuse, and its failures.
pub const GetError = error{NotFound} || Connection.Error;

/// Reads decision `number`, with its options and its ticket's name, into
/// `decision`. Refused for a decision not on the board (`NotFound`).
pub fn get(reader: *Connection, number: u32, decision: *Decision) GetError!void {
    std.debug.assert(number >= 1);
    try reader.read(get_snapshot, .{ number, decision });
    std.debug.assert(decision.number == number);
    std.debug.assert(decision.ticket >= 1);
    std.debug.assert(decision.recommended < decision.option_count);
}

/// The part of `get` inside its read transaction.
fn get_snapshot(reader: *Connection, number: u32, decision: *Decision) GetError!void {
    std.debug.assert(reader.database.in_transaction());
    std.debug.assert(number >= 1);
    if (!try read(reader, number, decision)) return error.NotFound;
}

/// Reads decision `number` with its options into `decision`, inside the
/// caller's transaction: on the writer, a change reads back what it wrote
/// this way. Gives false when there is no such decision.
pub fn read(connection: *Connection, number: u32, decision: *Decision) Connection.Error!bool {
    std.debug.assert(connection.database.in_transaction());
    std.debug.assert(number >= 1);
    const statement = connection.statements.get(.decision_get);
    defer statement.reset();
    try statement.bind_all(&.{.{ .integer = number }});
    if (try statement.step() == .done) return false;
    try decision.read(statement);
    if (try statement.step() != .done) return error.Corrupt;
    // The row was found by its number.
    std.debug.assert(decision.number == number);

    const options = connection.statements.get(.decision_options);
    defer options.reset();
    try options.bind_all(&.{.{ .integer = number }});
    try decision.read_options(options);
    return true;
}

/// Writes decisions straight to the file of `store`, for the tests of the
/// reads before the changes that make them: D-1 open on TL-2, with two
/// options, the second recommended; D-2 decided by the operator with its
/// first option. TL-2 is renamed "Form", so a read of the wrong ticket's
/// name shows.
fn test_decisions_write(store: *Store) !void {
    try store.writer.database.exec(
        \\UPDATE ticket SET name = 'Form' WHERE number = 2;
        \\INSERT INTO decision (ticket, question, option_count, recommended, asked_by,
        \\  asked_at, decided_at, chosen, other, decided_by_agent, note) VALUES
        \\  (2, 'Where?', 2, 1, 'work-server', '2026-11-23T10:00:00.000Z',
        \\   NULL, NULL, NULL, NULL, ''),
        \\  (2, 'How?', 2, 0, 'work-server', '2026-11-23T10:00:00.000Z',
        \\   '2026-11-23T10:05:00.000Z', 0, NULL, NULL, '');
        \\INSERT INTO decision_option (decision, option_index, label, cost) VALUES
        \\  (1, 0, 'Here', 'Slow.'), (1, 1, 'There', 'Costs more.'),
        \\  (2, 0, 'This way', 'None.'), (2, 1, 'That way', 'Some.');
    );
}

// D-1 is open on TL-2 and D-2 decided by the operator. Each reads back by its
// number: D-1 with its question, its two options, the recommended one and
// TL-2's own name; D-2 with its answer and who decided.
test "a decision reads back by its number, with its options and its ticket's name" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 2);
    try test_decisions_write(&store);

    var decision: Decision = undefined;
    try get(&store.readers[0], 1, &decision);
    try std.testing.expectEqual(1, decision.number);
    try std.testing.expectEqual(2, decision.ticket);
    try std.testing.expectEqualStrings("Form", decision.ticket_name.slice());
    try std.testing.expectEqualStrings("Where?", decision.question.slice());
    try std.testing.expectEqual(2, decision.options_slice().len);
    try std.testing.expectEqualStrings("There", decision.options[1].label.slice());
    try std.testing.expectEqual(1, decision.recommended);
    try std.testing.expect(decision.state == .open);

    try get(&store.readers[0], 2, &decision);
    try std.testing.expectEqual(0, decision.state.decided.answer.option_index);
    try std.testing.expect(decision.state.decided.by == .operator);
}

// On an empty board D-1 is not found; once D-1 and D-2 are written, D-3 is
// not.
test "a decision not on the board is NotFound" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    var decision: Decision = undefined;
    try std.testing.expectError(error.NotFound, get(&store.readers[0], 1, &decision));
    try testing.chain_make(&store, 2);
    try test_decisions_write(&store);
    try std.testing.expectError(error.NotFound, get(&store.readers[0], 3, &decision));
}

// A decision whose option rows are gone is a damaged file, not a refusal.
test "a decision with a missing option is Corrupt" {
    var directory = testing.temporary_directory();
    defer directory.cleanup();
    var store: Store = undefined;
    try testing.store_open(&store, &directory);
    defer store.close();

    try testing.chain_make(&store, 2);
    try test_decisions_write(&store);
    const option_delete = "DELETE FROM decision_option WHERE decision = 1 AND option_index = 1";
    try store.writer.database.exec(option_delete);
    var decision: Decision = undefined;
    try std.testing.expectError(error.Corrupt, get(&store.readers[0], 1, &decision));
}
