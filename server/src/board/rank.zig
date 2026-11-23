//! Position keys: the text that orders tickets within one parent and stage.
//! A key sorts by its bytes, so a move only writes the moved ticket's key.

const std = @import("std");
const limits = @import("limits.zig");

/// The characters of a key, in byte order: 0-9, A-Z, a-z.
const digits = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
/// The number of characters, the base keys count in.
const base: u32 = digits.len;
/// The first count past the largest one `limits.rank_even_bytes` characters hold.
const count_end: u32 = std.math.pow(u32, base, limits.rank_even_bytes);

comptime {
    std.debug.assert(base == 62);
    for (digits[1..], digits[0 .. digits.len - 1]) |later, earlier| {
        std.debug.assert(later > earlier);
    }
    std.debug.assert(limits.rank_even_bytes <= limits.rank_bytes_max);
}

/// The two keys a new key goes between: null `low` is the start of the column,
/// null `high` its end.
pub const Bounds = struct {
    low: ?[]const u8,
    high: ?[]const u8,

    /// Whether `key` sorts strictly between the bounds.
    pub fn holds(bounds: *const Bounds, key: []const u8) bool {
        if (bounds.low) |low| {
            if (std.mem.order(u8, low, key) != .lt) return false;
        }
        if (bounds.high) |high| {
            if (std.mem.order(u8, key, high) != .lt) return false;
        }
        return true;
    }
};

/// A key that sorts strictly between `bounds.low` and `bounds.high`, written
/// into `buffer`. It gives null when the key would be longer than
/// `limits.rank_bytes_max`, which tells the store to re-key the column.
///
/// Keys never end in "0", the smallest character, so there is always room
/// between two keys. Between two keys the result is the shortest key there. At
/// either end it counts up or down on `limits.rank_even_bytes` characters
/// instead: a run of shortest keys at an end grows one character for every
/// five or so tickets, which would re-key a large column every few hundred new
/// tickets, while a count stays at four characters for millions.
pub fn key_between(bounds: *const Bounds, buffer: *[limits.rank_bytes_max]u8) ?[]const u8 {
    if (bounds.low) |low| assert_key(low);
    if (bounds.high) |high| assert_key(high);
    const key = if (bounds.low) |low| key: {
        if (bounds.high) |high| {
            std.debug.assert(std.mem.order(u8, low, high) == .lt);
            break :key midpoint(bounds, buffer);
        } else {
            break :key key_between_after(low, buffer);
        }
    } else key: {
        if (bounds.high) |high| {
            break :key key_between_before(high, buffer);
        } else {
            break :key midpoint(bounds, buffer);
        }
    };
    if (key) |result| {
        assert_key(result);
        std.debug.assert(bounds.holds(result));
    }
    return key;
}

/// Which key of an evenly spaced column to give: the key at `index` of a
/// column of `ticket_count` tickets.
pub const EvenKey = struct {
    index: u32,
    ticket_count: u32,
};

/// The counts that evenly spaced keys use: the middle half, leaving a quarter
/// free at each end.
const count_middle: u32 = @divFloor(count_end, 2);

comptime {
    // A full column still spaces its keys at least two counts apart, so the
    // nudge past a count ending in "0" in `key_even` never reaches the next key.
    std.debug.assert(@divFloor(count_middle, limits.ticket_count_max + 1) >= 2);
}

/// The key at `place.index` when a whole column of `place.ticket_count`
/// tickets is re-keyed, written into `buffer`. The keys are four-character
/// counts spaced evenly over the middle half of the counts, so they leave a
/// quarter of the counts free at each end: a re-keyed column goes on counting
/// for millions of appends and prepends before it needs anything longer.
pub fn key_even(place: EvenKey, buffer: *[limits.rank_bytes_max]u8) []const u8 {
    std.debug.assert(place.ticket_count >= 1);
    std.debug.assert(place.ticket_count <= limits.ticket_count_max);
    std.debug.assert(place.index < place.ticket_count);
    const step: u32 = @divFloor(count_middle, place.ticket_count + 1);
    // The comptime check above.
    std.debug.assert(step >= 2);
    const span = step * (place.ticket_count + 1);
    std.debug.assert(span < count_end);
    const start = @divFloor(count_end - span, 2);
    var count = start + (place.index + 1) * step;
    if (count % base == 0) count += 1;
    std.debug.assert(count >= 1);
    std.debug.assert(count < count_end);
    const key = write_count(count, buffer);
    assert_key(key);
    std.debug.assert(key.len == limits.rank_even_bytes);
    return key;
}

/// The next count after `low`'s first characters (missing ones read as "0"),
/// skipping a count that ends in "0". Past the largest count it falls back to
/// the shortest key after `low`.
fn key_between_after(low: []const u8, buffer: *[limits.rank_bytes_max]u8) ?[]const u8 {
    var count = count_of(low) + 1;
    if (count % base == 0) count += 1;
    if (count < count_end) {
        const key = write_count(count, buffer);
        std.debug.assert(std.mem.order(u8, low, key) == .lt);
        return key;
    }
    return midpoint(&.{ .low = low, .high = null }, buffer);
}

/// The count before `high`'s first characters, skipping a count that ends in
/// "0". Below the smallest count it falls back to the shortest key before
/// `high`.
fn key_between_before(high: []const u8, buffer: *[limits.rank_bytes_max]u8) ?[]const u8 {
    var count = count_of(high);
    if (count >= 2) {
        count -= 1;
        // A count ending in "0" is at least 62 here, so one more step leaves
        // at least 61.
        if (count % base == 0) count -= 1;
        std.debug.assert(count >= 1);
        const key = write_count(count, buffer);
        std.debug.assert(std.mem.order(u8, key, high) == .lt);
        return key;
    }
    return midpoint(&.{ .low = null, .high = high }, buffer);
}

/// The number written by `key`'s first `limits.rank_even_bytes` characters,
/// missing ones reading as "0".
fn count_of(key: []const u8) u32 {
    std.debug.assert(key.len >= 1);
    var count: u32 = 0;
    var index: u8 = 0;
    while (index < limits.rank_even_bytes) : (index += 1) {
        const character = if (index < key.len) key[index] else digits[0];
        count = count * base + digit_value(character);
    }
    std.debug.assert(count < count_end);
    return count;
}

/// `count` written as `limits.rank_even_bytes` characters.
fn write_count(count: u32, buffer: *[limits.rank_bytes_max]u8) []const u8 {
    std.debug.assert(count < count_end);
    std.debug.assert(count % base != 0);
    var rest = count;
    var index: u8 = limits.rank_even_bytes;
    while (index > 0) {
        index -= 1;
        buffer[index] = digits[rest % base];
        rest = @divFloor(rest, base);
    }
    std.debug.assert(rest == 0);
    return buffer[0..limits.rank_even_bytes];
}

/// The shortest key strictly between `bounds.low` and `bounds.high`, or null
/// when it would not fit `buffer`. Past the end of `low` (or with no `low`) its
/// characters read as "0".
fn midpoint(bounds: *const Bounds, buffer: *[limits.rank_bytes_max]u8) ?[]const u8 {
    if (bounds.low) |low| {
        if (bounds.high) |high| std.debug.assert(std.mem.order(u8, low, high) == .lt);
    }
    var length: u8 = 0;
    var rest_low: []const u8 = bounds.low orelse &.{};
    if (bounds.high) |high| {
        // Copy the prefix the two keys share. `low` sorts before `high`, so
        // they differ before `high` ends, and the copy fits the buffer.
        var shared: u8 = 0;
        while (shared < high.len) : (shared += 1) {
            const lower = if (shared < rest_low.len) rest_low[shared] else digits[0];
            if (lower != high[shared]) break;
        }
        std.debug.assert(shared < high.len);
        @memcpy(buffer[0..shared], high[0..shared]);
        length = shared;
        rest_low = rest_low[@min(shared, rest_low.len)..];
        const digit_low: u32 = if (rest_low.len > 0) digit_value(rest_low[0]) else 0;
        const digit_high = digit_value(high[shared]);
        std.debug.assert(digit_low < digit_high);
        if (digit_high - digit_low > 1) {
            // Rounds up, so the first key of an empty column is "V".
            buffer[length] = digits[@divFloor(digit_low + digit_high + 1, 2)];
            return buffer[0 .. length + 1];
        }
        // The first characters that differ are next to each other.
        if (high.len - shared > 1) {
            buffer[length] = high[shared];
            return buffer[0 .. length + 1];
        }
        buffer[length] = digits[digit_low];
        length += 1;
        if (rest_low.len > 0) rest_low = rest_low[1..];
    }
    // No upper key is left: a key after the rest of `low` will do. Each pass
    // writes one character, so the buffer bounds the passes.
    while (length < buffer.len) {
        const digit_low: u32 = if (rest_low.len > 0) digit_value(rest_low[0]) else 0;
        if (base - digit_low > 1) {
            buffer[length] = digits[@divFloor(digit_low + base + 1, 2)];
            return buffer[0 .. length + 1];
        }
        // Only "z", the largest character, has no room after it.
        buffer[length] = digits[digit_low];
        length += 1;
        if (rest_low.len > 0) rest_low = rest_low[1..];
    }
    return null;
}

/// The value of `character` in the alphabet.
fn digit_value(character: u8) u32 {
    const value = std.mem.indexOfScalar(u8, digits, character).?;
    std.debug.assert(value < base);
    return @intCast(value);
}

/// Whether `text` is a key this module could give: non-empty, within the
/// limit, written in the alphabet, and not ending in the smallest character.
/// The store checks each key it reads back with it.
pub fn is_key(text: []const u8) bool {
    if (text.len == 0) return false;
    if (text.len > limits.rank_bytes_max) return false;
    for (text) |character| {
        if (std.mem.indexOfScalar(u8, digits, character) == null) return false;
    }
    return text[text.len - 1] != digits[0];
}

/// A key passed in or given back is one this module could give. One check on
/// purpose: `is_key` is the single statement of the rule.
fn assert_key(key: []const u8) void {
    std.debug.assert(is_key(key));
}

test "bounds hold only keys strictly between them" {
    const both: Bounds = .{ .low = "A", .high = "C" };
    try std.testing.expect(both.holds("B"));
    try std.testing.expect(!both.holds("A"));
    try std.testing.expect(!both.holds("C"));
    const open: Bounds = .{ .low = null, .high = null };
    try std.testing.expect(open.holds("V"));
    const above: Bounds = .{ .low = "V", .high = null };
    try std.testing.expect(above.holds("W"));
    try std.testing.expect(!above.holds("U"));
}

test "only text this module could give is a key" {
    try std.testing.expect(is_key("V"));
    try std.testing.expect(is_key("V001"));
    const longest = comptime repeated('V', limits.rank_bytes_max);
    try std.testing.expect(is_key(longest));
    const too_long = longest ++ "V";
    for ([_][]const u8{ "", "V0", "V-1", "V 1", "V\xff", too_long }) |text| {
        try std.testing.expect(!is_key(text));
    }
}

test "the first key of an empty column sits in the middle" {
    var buffer: [limits.rank_bytes_max]u8 = undefined;
    const open: Bounds = .{ .low = null, .high = null };
    try std.testing.expectEqualStrings("V", key_between(&open, &buffer).?);
}

test "keys at the ends of a column stay short" {
    var buffer: [limits.rank_bytes_max]u8 = undefined;
    // Appending counts up and prepending counts down on four characters, so a
    // million tickets added at either end still have four-character keys.
    try expect_key("V001", &.{ .low = "V", .high = null }, &buffer);
    try expect_key("V002", &.{ .low = "V001", .high = null }, &buffer);
    try expect_key("Uzzz", &.{ .low = null, .high = "V" }, &buffer);
    try expect_key("Uzzy", &.{ .low = null, .high = "Uzzz" }, &buffer);
    // A count never ends in "0", the smallest character.
    try expect_key("V011", &.{ .low = "V00z", .high = null }, &buffer);
    try expect_key("V00z", &.{ .low = null, .high = "V011" }, &buffer);
}

test "past the counts at either end, keys grow until they no longer fit" {
    var buffer: [limits.rank_bytes_max]u8 = undefined;
    try expect_key("zzzzV", &.{ .low = "zzzz", .high = null }, &buffer);
    try expect_key("0000V", &.{ .low = null, .high = "0001" }, &buffer);
    const last = comptime repeated('z', limits.rank_bytes_max);
    try std.testing.expectEqual(null, key_between(&.{ .low = last, .high = null }, &buffer));
    const first = comptime repeated('0', limits.rank_bytes_max - 1) ++ "1";
    try std.testing.expectEqual(null, key_between(&.{ .low = null, .high = first }, &buffer));
}

test "a key between two keys is the shortest one there" {
    var buffer: [limits.rank_bytes_max]u8 = undefined;
    try expect_key("V", &.{ .low = "1", .high = "z" }, &buffer);
    // Adjacent characters have no room, so the key grows by one.
    try expect_key("AV", &.{ .low = "A", .high = "B" }, &buffer);
    // Room past the shorter key's end, which reads as "0".
    try expect_key("V0G", &.{ .low = "V", .high = "V0V" }, &buffer);
    try expect_key("V001V", &.{ .low = "V001", .high = "V002" }, &buffer);
    // The first characters differing are next to each other, but the high key
    // goes on, so its first character alone fits. This happens when the key
    // between a prepend and an append moves away.
    try expect_key("V", &.{ .low = "Uzzz", .high = "V001" }, &buffer);
}

test "inserts at one spot grow the key until it no longer fits" {
    var buffer: [limits.rank_bytes_max]u8 = undefined;
    var low: [limits.rank_bytes_max]u8 = undefined;
    var low_length: u8 = 1;
    low[0] = 'A';
    const high = "B";
    var inserts: u32 = 0;
    while (key_between(&.{ .low = low[0..low_length], .high = high }, &buffer)) |key| {
        try std.testing.expect(std.mem.order(u8, low[0..low_length], key) == .lt);
        try std.testing.expect(std.mem.order(u8, key, high) == .lt);
        @memcpy(low[0..key.len], key);
        low_length = @intCast(key.len);
        inserts += 1;
        if (inserts > 10_000) return error.TestUnexpectedResult;
    }
    // Each new character gives room for about five more inserts toward the
    // high key, so a column takes over 300 inserts at one spot (315 here)
    // before it is re-keyed.
    try std.testing.expectEqual(limits.rank_bytes_max, low_length);
    try std.testing.expect(inserts > 300);
}

// Inserts keys at random places in one ordered column, with a fixed seed so a
// failure repeats. After each insert the test checks that the new key sits
// strictly between its neighbours, and at the end that the whole column is in
// byte order. The column is a list of slices into a pool of keys, so an
// insert moves slices, not whole keys.
test "random inserts keep the column in order" {
    const insert_count: u16 = 10_000;
    const pool = try std.testing.allocator.alloc([limits.rank_bytes_max]u8, insert_count);
    defer std.testing.allocator.free(pool);

    const column = try std.testing.allocator.alloc([]const u8, insert_count);
    defer std.testing.allocator.free(column);

    var random_state = std.Random.DefaultPrng.init(1);
    const random = random_state.random();
    var count: u16 = 0;
    while (count < insert_count) : (count += 1) {
        const place = random.uintAtMost(u16, count);
        const low: ?[]const u8 = if (place > 0) column[place - 1] else null;
        const high: ?[]const u8 = if (place < count) column[place] else null;
        const key = key_between(&.{ .low = low, .high = high }, &pool[count]) orelse {
            return error.TestUnexpectedResult;
        };
        if (low) |earlier| try std.testing.expect(std.mem.order(u8, earlier, key) == .lt);
        if (high) |later| try std.testing.expect(std.mem.order(u8, key, later) == .lt);
        std.mem.copyBackwards([]const u8, column[place + 1 .. count + 1], column[place..count]);
        column[place] = key;
    }
    for (column[0 .. insert_count - 1], column[1..insert_count]) |earlier, later| {
        try std.testing.expect(std.mem.order(u8, earlier, later) == .lt);
    }
}

// Checks every key for small columns and a sample of a full one: each key is
// short, never ends in "0" and sorts after the one before. The first and last
// leave at least a million counts free at the ends, so appends and prepends
// after a re-key are still four-character counts.
test "evenly spaced keys increase and leave room at both ends" {
    const ticket_counts = [_]u32{ 1, 2, 3, 1_000, limits.ticket_count_max };
    const room_count_min: u32 = 1_000_000;
    for (ticket_counts) |ticket_count| {
        var previous: ?[limits.rank_even_bytes]u8 = null;
        // A full column is sampled every 997th key, plus its last two keys.
        const sample_step: u32 = if (ticket_count > 1_000) 997 else 1;
        var index: u32 = 0;
        while (index < ticket_count) : (index += sample_step) {
            try expect_even_key(.{ .index = index, .ticket_count = ticket_count }, &previous);
        }
        if (ticket_count > 1_000) {
            previous = null;
            const last_two = [_]u32{ ticket_count - 2, ticket_count - 1 };
            for (last_two) |last_index| {
                const place: EvenKey = .{ .index = last_index, .ticket_count = ticket_count };
                try expect_even_key(place, &previous);
            }
        }
        var first_buffer: [limits.rank_bytes_max]u8 = undefined;
        var last_buffer: [limits.rank_bytes_max]u8 = undefined;
        var next_buffer: [limits.rank_bytes_max]u8 = undefined;
        const first = key_even(.{ .index = 0, .ticket_count = ticket_count }, &first_buffer);
        const last_place: EvenKey = .{ .index = ticket_count - 1, .ticket_count = ticket_count };
        const last = key_even(last_place, &last_buffer);
        try std.testing.expect(count_of(first) >= room_count_min);
        try std.testing.expect(count_end - count_of(last) >= room_count_min);
        const prepend = key_between(&.{ .low = null, .high = first }, &next_buffer).?;
        try std.testing.expectEqual(limits.rank_even_bytes, prepend.len);
        const append = key_between(&.{ .low = last, .high = null }, &next_buffer).?;
        try std.testing.expectEqual(limits.rank_even_bytes, append.len);
    }
}

/// Checks the key at `place`: four characters, not ending in "0", after
/// `previous` when there is one, which it then replaces.
fn expect_even_key(place: EvenKey, previous: *?[limits.rank_even_bytes]u8) !void {
    var buffer: [limits.rank_bytes_max]u8 = undefined;
    const key = key_even(place, &buffer);
    try std.testing.expectEqual(limits.rank_even_bytes, key.len);
    try std.testing.expect(key[key.len - 1] != digits[0]);
    if (previous.*) |earlier| try std.testing.expect(std.mem.order(u8, &earlier, key) == .lt);
    previous.* = key[0..limits.rank_even_bytes].*;
}

/// Checks that the key between `bounds` is `expected`.
fn expect_key(
    expected: []const u8,
    bounds: *const Bounds,
    buffer: *[limits.rank_bytes_max]u8,
) !void {
    try std.testing.expectEqualStrings(expected, key_between(bounds, buffer).?);
}

/// `character` written `count` times, for tests of long keys. Call it at
/// comptime.
fn repeated(comptime character: u8, comptime count: u8) *const [count]u8 {
    const whole: [count]u8 = @splat(character);
    return &whole;
}
