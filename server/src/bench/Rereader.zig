//! The page's re-read after a change (design section 5, from M20), timed as
//! one operation during the load run, for the choice of M22's scope: after
//! each event, it reads the top level, three next pages of its Backlog one
//! after another (one column scrolled three pages; a page reads its columns
//! side by side) and TL-1's comment page. No real page holds both: the top
//! level has no sidebar, and TL-1's own level has no next pages on the full
//! board. So it joins the costliest level re-read and the costliest sidebar
//! re-read (TL-1's covers the whole board below it), and its time is an
//! upper bound on a page's. One re-read runs at a time; events that come
//! during one are taken by the next, as the page queues one re-read at most.
//! It adds one page's load to the run, as an open page would.

const std = @import("std");
const api = @import("api");
const board = @import("board");
const Client = @import("Client.zig");
const Cursor = @import("Cursor.zig");
const delivery = @import("delivery.zig");
const load = @import("load.zig");
const scan = @import("scan.zig");

records: *load.Records,
io: std.Io,
client: Client,
stop: *const std.atomic.Value(bool),
/// The stream whose events it follows.
listener: *delivery.Listener,
/// The changes the newest event it re-read for covers; null before the
/// first.
event_id_done: ?u32 = null,

/// The next pages a page re-reads: the pages it had loaded past the first.
const page_count: u32 = 3;
/// The pause between two looks for a new event.
const look_pause_milliseconds: u32 = 1;
/// The column the page had scrolled.
const stage: board.Stage = .backlog;
/// TL-1, whose comment page a page with the sidebar open re-reads: its page
/// reads the comments of the whole board below it.
const comment_ticket_number: u32 = 1;

comptime {
    std.debug.assert(page_count >= 1);
    std.debug.assert(look_pause_milliseconds >= 1);
    std.debug.assert(comment_ticket_number >= 1);
    const target_comments_count = std.fmt.count(load.target_ticket_part_format, .{
        comment_ticket_number,
        "comments",
    });
    std.debug.assert(target_comments_count <= api.limits.target_bytes_max);
}

const Rereader = @This();

/// Re-reads after each new event until `stop` is set. Not bounded by a
/// count: the run sets `stop` when its clients and the wait have ended.
pub fn run(rereader: *Rereader) void {
    std.debug.assert(rereader.event_id_done == null);
    while (!rereader.stop.load(.acquire)) {
        if (!rereader.event_new()) {
            // The bench never cancels.
            rereader.io.sleep(.fromMilliseconds(look_pause_milliseconds), .awake) catch unreachable;
            continue;
        }
        std.debug.assert(rereader.event_id_done != null);
        const duration_microseconds = rereader.reread() catch {
            rereader.records.failures_add(rereader.io, .re_read, 1);
            continue;
        };
        rereader.records.record(rereader.io, .re_read, duration_microseconds);
    }
}

/// Whether an event has come since the last re-read; if so, it is taken as
/// done.
fn event_new(rereader: *Rereader) bool {
    const event_id = rereader.listener.event_id_newest_read() orelse return false;
    if (rereader.event_id_done) |done| {
        if (event_id <= done) return false;
    }
    rereader.event_id_done = event_id;
    std.debug.assert(event_id >= 1);
    return true;
}

/// One re-read, timed from its first request to its last answer. Any answer
/// that is not 2xx fails it, and so does a column too short for its pages.
fn reread(rereader: *Rereader) !u32 {
    const io = rereader.io;
    const started_at = std.Io.Clock.awake.now(io);
    const level_request: Client.Request = .{ .method = .GET, .target = "/api/levels/top" };
    const level = try rereader.client.send_now(io, &level_request);
    var cursor: Cursor = undefined;
    cursor.set(try scan.column_next(level.body, stage) orelse return error.ColumnShort);
    var target_buffer: [api.limits.target_bytes_max]u8 = undefined;
    for (0..page_count) |page_index| {
        std.debug.assert(cursor.length >= 1);
        const target_page = std.fmt.bufPrint(&target_buffer, load.target_page_format, .{
            stage.name(),
            cursor.text(),
        }) catch unreachable; // The longest cursor fits (asserted at comptime in `load`).
        const page = try rereader.client.send_now(io, &.{ .method = .GET, .target = target_page });
        // The last page's cursor is not needed; the others' must be there.
        if (page_index == page_count - 1) break;
        cursor.set(try scan.next(page.body) orelse return error.ColumnShort);
    }
    const target_comments = std.fmt.bufPrint(&target_buffer, load.target_ticket_part_format, .{
        comment_ticket_number,
        "comments",
    }) catch unreachable; // It fits (asserted at comptime).
    _ = try rereader.client.send_now(io, &.{ .method = .GET, .target = target_comments });
    const duration_microseconds_signed = started_at.durationTo(std.Io.Clock.awake.now(io))
        .toMicroseconds();
    std.debug.assert(duration_microseconds_signed >= 0);
    return @intCast(@min(duration_microseconds_signed, std.math.maxInt(u32)));
}
