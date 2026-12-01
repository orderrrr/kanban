//! What the API's tests share: requests as raw HTTP, served in memory on a
//! store on a new file, and their answers read back.

const std = @import("std");
const board = @import("board");
const store = @import("store");
const request = @import("request.zig");
const Worker = @import("Worker.zig");
const Changes = @import("Changes.zig");
const Streams = @import("Streams.zig");
const Site = @import("Site.zig");
const limits = @import("limits.zig");

pub const port: u16 = 4180;
/// A site on the tests' port that serves no web files.
pub const site_none: Site = .{
    .port = port,
    .web = null,
    .io = std.testing.io,
    .mcp = null,
    .search_row_count_max = board.limits.search_row_count_max,
};
pub const host = "Host: 127.0.0.1:4180\r\n";
pub const json = "Content-Type: application/json\r\n";
const continue_line = "HTTP/1.1 100 Continue\r\n\r\n";

/// An answer as a test reads it: whether a "100 Continue" came first, then
/// the final status, head and body.
pub const Answer = struct {
    continued: bool,
    status: u16,
    head: []const u8,
    body: []const u8,

    /// Whether the head has the line `line`, in any case.
    pub fn has_header(answer: *const Answer, line: []const u8) bool {
        var lines = std.mem.splitSequence(u8, answer.head, "\r\n");
        while (lines.next()) |given| {
            if (std.ascii.eqlIgnoreCase(given, line)) return true;
        }
        return false;
    }

    /// Whether the head has a header named `name`.
    pub fn has_header_named(answer: *const Answer, name: []const u8) bool {
        var lines = std.mem.splitSequence(u8, answer.head, "\r\n");
        while (lines.next()) |given| {
            if (given.len <= name.len) continue;
            if (std.ascii.eqlIgnoreCase(given[0..name.len], name)) {
                if (given[name.len] == ':') return true;
            }
        }
        return false;
    }
};

/// The fixed clock tests make changes by.
pub fn clock_fixed(io: std.Io) store.time.Time {
    _ = io;
    return store.testing.now;
}

/// Sets up `changes` on `board_store` and `streams`, by the fixed clock, in
/// place, as its lock must not move.
pub fn changes_init(changes: *Changes, board_store: *store.Store, streams: *Streams) void {
    changes.* = .{
        .store = board_store,
        .streams = streams,
        .io = std.testing.io,
        .clock = clock_fixed,
    };
}

/// A socket that is only a number, for a test that never writes, reads or
/// closes it.
pub fn stream_fake(number: std.posix.fd_t) std.Io.net.Stream {
    std.debug.assert(number >= 0);
    return .{ .socket = .{ .handle = number, .address = undefined } };
}

/// The socket of a request these helpers serve: only a number, as the
/// request is read from and answered into buffers, and only an events
/// request would hand it to a pool, which these helpers never run.
const stream_unused = stream_fake(std.math.maxInt(std.posix.fd_t));

/// How long a test waits for a thread it watches to end: a stop. The stream
/// pool's stop waits a few stream write timeouts at most (3 s with the
/// tests' longest, 1 s); a server stop with no request in flight, as in the
/// tests, adds no more.
pub const thread_wait_ms: u32 = 5_000;

/// A thread a test runs and waits for with a time limit, so a function that
/// hangs fails the test rather than hangs it.
pub const Watched = struct {
    thread: std.Thread,
    /// Set as the function returns. From the page allocator, not the testing
    /// one: a thread left running after a failed test still sets it.
    done: *std.Io.Event,

    /// Runs `function` with `arguments` on a thread of its own. The test ends
    /// it with `join_within`, which frees the flag.
    pub fn start(comptime function: anytype, arguments: anytype) !Watched {
        // `function` is called with `arguments` as its parameters.
        comptime std.debug.assert(@typeInfo(@TypeOf(arguments)).@"struct".is_tuple);
        const Run = struct {
            fn run(run_arguments: @TypeOf(arguments), done: *std.Io.Event) void {
                @call(.auto, function, run_arguments);
                done.set(std.testing.io);
            }
        };
        const done = try std.heap.page_allocator.create(std.Io.Event);
        errdefer std.heap.page_allocator.destroy(done);
        done.* = .unset;
        const config: std.Thread.SpawnConfig = .{
            .stack_size = 256 * 1024,
            .allocator = null,
        };
        const thread = try std.Thread.spawn(config, Run.run, .{ arguments, done });
        return .{ .thread = thread, .done = done };
    }

    /// Waits `thread_wait_ms` at most for the function to return, then joins
    /// the thread. `TestTimedOut` when it does not: the thread is then left
    /// running, with its flag, as the test has failed.
    pub fn join_within(watched: *const Watched) !void {
        const wait: std.Io.Clock.Duration = .{
            .raw = .fromMilliseconds(thread_wait_ms),
            .clock = .awake,
        };
        watched.done.waitTimeout(std.testing.io, .{ .duration = wait }) catch |cause| {
            switch (cause) {
                error.Timeout => {
                    watched.thread.detach();
                    return error.TestTimedOut;
                },
                // The test thread is not an io task.
                error.Canceled => unreachable,
            }
        };
        std.debug.assert(watched.done.isSet());
        watched.thread.join();
        std.heap.page_allocator.destroy(watched.done);
    }
};

/// Serves `request_text` for `site` with `changes` and `reader`, and reads
/// back the answer, which must close the connection.
pub fn serve_on(
    site: *const Site,
    changes: *Changes,
    reader: *store.Connection,
    request_text: []const u8,
    answer_buffer: []u8,
) !Answer {
    const worker = try std.testing.allocator.create(Worker);
    defer std.testing.allocator.destroy(worker);

    var in: std.Io.Reader = .fixed(request_text);
    var out: std.Io.Writer = .fixed(answer_buffer);
    const served: request.Served = .{
        .site = site,
        .changes = changes,
        .reader = reader,
        .worker = worker,
        .stream = stream_unused,
    };
    const ending = request.handle(&served, &in, &out);
    try std.testing.expectEqual(request.Ending.answered, ending);
    var written = out.buffered();
    const continued = std.mem.startsWith(u8, written, continue_line);
    if (continued) written = written[continue_line.len..];
    // "HTTP/1.1 200 OK\r\n..." then a blank line, then the body.
    const code = try status_of(written);
    const head_end = std.mem.indexOf(u8, written, "\r\n\r\n") orelse return error.NoAnswer;
    const answer: Answer = .{
        .continued = continued,
        .status = code,
        .head = written[0..head_end],
        .body = written[head_end + 4 ..],
    };
    try std.testing.expect(answer.has_header("connection: close"));
    return answer;
}

/// Serves `request_text` on a store with no tickets.
pub fn serve(request_text: []const u8, answer_buffer: []u8) !Answer {
    var directory = store.testing.temporary_directory();
    defer directory.cleanup();

    var board_store: store.Store = undefined;
    try store.testing.store_open(&board_store, &directory);
    defer board_store.close();

    // It only counts changes: its thread never runs.
    var streams: Streams = .{ .io = std.testing.io };
    var changes: Changes = undefined;
    changes_init(&changes, &board_store, &streams);
    return serve_on(&site_none, &changes, &board_store.readers[0], request_text, answer_buffer);
}

/// Checks that `request_text` gets `expected`, with no body and no
/// "100 Continue" first, as a fault in the request has neither.
pub fn expect_status(expected: u16, request_text: []const u8) !void {
    var answer_buffer: [4096]u8 = undefined;
    const answer = serve(request_text, &answer_buffer) catch |cause| {
        std.debug.print("request: {s}\n", .{request_text});
        return cause;
    };
    std.testing.expectEqual(expected, answer.status) catch |cause| {
        std.debug.print("request: {s}\n", .{request_text});
        return cause;
    };
    try std.testing.expectEqualStrings("", answer.body);
    try std.testing.expect(!answer.continued);
}

/// What `expect_passes` gives: the answer's status, and whether a
/// "100 Continue" came first (no slices into its own buffer).
pub const Passed = struct { status: u16, continued: bool };

/// Checks that `request_text` passes every check: no 400, 403 or 413.
pub fn expect_passes(request_text: []const u8) !Passed {
    var answer_buffer: [4096]u8 = undefined;
    const answer = try serve(request_text, &answer_buffer);
    for ([_]u16{ 400, 403, 413 }) |refused| {
        std.testing.expect(answer.status != refused) catch |cause| {
            std.debug.print("request: {s}\n", .{request_text});
            return cause;
        };
    }
    return .{ .status = answer.status, .continued = answer.continued };
}

/// The status of an answer's first line, which must be an HTTP/1.1 one.
pub fn status_of(answer: []const u8) !u16 {
    if (!std.mem.startsWith(u8, answer, "HTTP/1.1 ")) return error.NoAnswer;
    if (answer.len < "HTTP/1.1 200".len) return error.NoAnswer;
    const code = try std.fmt.parseInt(u16, answer["HTTP/1.1 ".len.."HTTP/1.1 200".len], 10);
    // The code comes from the answer: one out of range is no answer.
    if (code < 100) return error.NoAnswer;
    if (code > 599) return error.NoAnswer;
    return code;
}

/// The longest head `TestRequest.format` writes: the longest target, and 256
/// bytes for the method, the Host, the Content-Type and the Content-Length.
pub const request_head_bytes_max: u32 = limits.target_bytes_max + 256;

comptime {
    // The JSON head, with the longest method, port and length and no target,
    // fits the 256 bytes.
    var method_longest: []const u8 = "";
    for (std.meta.fieldNames(std.http.Method)) |name| {
        if (name.len > method_longest.len) method_longest = name;
    }
    const arguments = .{ method_longest, "", std.math.maxInt(u16), std.math.maxInt(u64), "" };
    const head_bytes = std.fmt.count(TestRequest.text_format_json, arguments);
    std.debug.assert(head_bytes <= request_head_bytes_max - limits.target_bytes_max);
}

/// A test's request: `method target` for a server on `port`, with the JSON
/// `json_body`, or no body when null.
pub const TestRequest = struct {
    port: u16,
    method: std.http.Method,
    target: []const u8,
    json_body: ?[]const u8,

    /// A request with a JSON body: method, target, port, length, body.
    const text_format_json = "{s} {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\n" ++
        "Content-Type: application/json\r\nContent-Length: {d}\r\n\r\n{s}";

    /// Writes the request as raw HTTP in `buffer`.
    pub fn format(request_test: *const TestRequest, buffer: []u8) ![]const u8 {
        std.debug.assert(std.mem.startsWith(u8, request_test.target, "/"));
        std.debug.assert(request_test.target.len <= limits.target_bytes_max);
        const method = @tagName(request_test.method);
        if (request_test.json_body) |body| {
            const arguments = .{ method, request_test.target, request_test.port, body.len, body };
            const text = try std.fmt.bufPrint(buffer, text_format_json, arguments);
            std.debug.assert(std.mem.endsWith(u8, text, body));
            return text;
        }
        const text_format = "{s} {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\n\r\n";
        const arguments = .{ method, request_test.target, request_test.port };
        const text = try std.fmt.bufPrint(buffer, text_format, arguments);
        std.debug.assert(std.mem.endsWith(u8, text, "\r\n\r\n"));
        return text;
    }
};
