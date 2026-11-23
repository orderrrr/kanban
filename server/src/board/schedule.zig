//! A ticket's schedule: a start and a due date, or neither.

const std = @import("std");

/// A ticket is scheduled with both dates or not at all, so it can never hold a
/// start without a due date.
pub const Schedule = union(enum) {
    none,
    dates: struct { start: IsoDate, due: IsoDate },

    /// A calendar date written `YYYY-MM-DD`. Dates in this form sort in date
    /// order byte by byte, so they compare without being parsed again.
    pub const IsoDate = [10]u8;

    /// A schedule as text, before it is checked: a start and a due date.
    pub const DateTexts = struct { start: []const u8, due: []const u8 };

    /// The schedule from `dates.start` to `dates.due`, both real dates written
    /// `YYYY-MM-DD`, with the start no later than the due date; anything else
    /// is `BadSchedule`. The caller chooses `none` itself, and one date missing
    /// is a malformed request, which the HTTP layer refuses.
    pub fn parse_dates(dates: *const DateTexts) error{BadSchedule}!Schedule {
        const start = try parse_date(dates.start);
        const due = try parse_date(dates.due);
        if (std.mem.order(u8, &start, &due) == .gt) return error.BadSchedule;
        std.debug.assert(std.mem.order(u8, &start, &due) != .gt);
        return .{ .dates = .{ .start = start, .due = due } };
    }
};

comptime {
    // The positions `parse_date` reads (the dashes at 4 and 7) are those of
    // "YYYY-MM-DD"...
    std.debug.assert(@sizeOf(Schedule.IsoDate) == "YYYY-MM-DD".len);
    // ...and its largest number, a 4-digit year, fits the `u16` it is read into.
    std.debug.assert(9999 <= std.math.maxInt(u16));
}

/// `text` as an `IsoDate`, if it is one: four digits, a dash, two, a dash, two,
/// naming a day that exists (so 2026-02-30 and month 13 are refused).
fn parse_date(text: []const u8) error{BadSchedule}!Schedule.IsoDate {
    if (text.len != @sizeOf(Schedule.IsoDate)) return error.BadSchedule;
    if (text[4] != '-') return error.BadSchedule;
    if (text[7] != '-') return error.BadSchedule;
    const year = try parse_digits(text[0..4]);
    const month = try parse_digits(text[5..7]);
    const day = try parse_digits(text[8..10]);
    if (month < 1) return error.BadSchedule;
    if (month > 12) return error.BadSchedule;
    if (day < 1) return error.BadSchedule;
    if (day > days_in_month(year, @intCast(month))) return error.BadSchedule;
    std.debug.assert(month >= 1);
    std.debug.assert(day >= 1);
    return text[0..@sizeOf(Schedule.IsoDate)].*;
}

/// The number written in `digits`, which must all be ASCII digits.
fn parse_digits(digits: []const u8) error{BadSchedule}!u16 {
    std.debug.assert(digits.len >= 1);
    std.debug.assert(digits.len <= 4);
    var number: u16 = 0;
    for (digits) |digit| {
        if (!std.ascii.isDigit(digit)) return error.BadSchedule;
        number = number * 10 + (digit - '0');
    }
    std.debug.assert(number < std.math.pow(u32, 10, @intCast(digits.len)));
    return number;
}

/// The days in `month` (1 to 12) of `year`, by the Gregorian calendar, as the
/// page's `Date` counts them.
fn days_in_month(year: u16, month: u8) u8 {
    std.debug.assert(month >= 1);
    std.debug.assert(month <= 12);
    const days = [12]u8{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    if (month == 2) {
        if (is_leap_year(year)) return 29;
    }
    return days[month - 1];
}

/// Whether `year` has 29 February: every fourth year, except every hundredth,
/// except every four-hundredth.
fn is_leap_year(year: u16) bool {
    // Four digits give at most 9999.
    std.debug.assert(year <= 9999);
    if (year % 400 == 0) return true;
    if (year % 100 == 0) return false;
    return year % 4 == 0;
}

test "real dates with start no later than due make a schedule" {
    const one_day = try Schedule.parse_dates(&.{ .start = "2026-11-23", .due = "2026-11-23" });
    try std.testing.expectEqualStrings("2026-11-23", &one_day.dates.start);
    try std.testing.expectEqualStrings("2026-11-23", &one_day.dates.due);
    const week = try Schedule.parse_dates(&.{ .start = "2026-11-23", .due = "2026-11-30" });
    try std.testing.expectEqualStrings("2026-11-30", &week.dates.due);
    // Leap days: every 4 years, but not every 100, though every 400.
    _ = try Schedule.parse_dates(&.{ .start = "2024-02-29", .due = "2024-02-29" });
    _ = try Schedule.parse_dates(&.{ .start = "2000-02-29", .due = "2000-02-29" });
}

// Each bad date is tried as the start and as the due date. The cases cover a
// day past the month's end, 29 February outside a leap year, month 0 and 13,
// day 0, the wrong widths, the wrong separator at either dash, a sign, extra
// text, empty text and a letter.
test "a date that is not real, or not written as YYYY-MM-DD, is refused" {
    const wrong = [_][]const u8{
        "2026-02-30", "2026-02-29", "1900-02-29", "2026-13-01",           "2026-00-10",
        "2026-04-31", "2026-01-00", "2026-1-01",  "2026-01-1",            "26-01-01",
        "2026/01/01", "2026-01/01", "2026-01-+1", "2026-01-01T00:00:00Z", "",
        "2026-0a-01",
    };
    for (wrong) |date| {
        const as_start = Schedule.parse_dates(&.{ .start = date, .due = "2026-12-31" });
        try std.testing.expectError(error.BadSchedule, as_start);
        const as_due = Schedule.parse_dates(&.{ .start = "2026-01-01", .due = date });
        try std.testing.expectError(error.BadSchedule, as_due);
    }
}

test "a start after the due date is refused" {
    const late_start = Schedule.parse_dates(&.{ .start = "2026-11-24", .due = "2026-11-23" });
    try std.testing.expectError(error.BadSchedule, late_start);
}
