//! The web build's files, served at `/`: the page and its scripts, styles and
//! images, from the `--web` directory.

const std = @import("std");
const log = @import("log");
const routes = @import("routes.zig");
const store = @import("store");
const Site = @import("Site.zig");
const Worker = @import("Worker.zig");
const Changes = @import("Changes.zig");
const Streams = @import("Streams.zig");
const respond = @import("respond.zig");
const test_http = @import("test_http.zig");

const Request = std.http.Server.Request;

/// Answers `GET path` with the file at `path` in the web build: `/` is
/// `index.html`. A path with `..`, `\\`, `%`, a NUL byte or a part starting
/// with `.`, a name too long for the file system, a missing file, or no web
/// build at all is `WebNotFound`. The file is read through the worker's body
/// buffer and written through its parse buffer, a piece at a time, never
/// whole.
pub fn serve(
    site: *const Site,
    worker: *Worker,
    request: *Request,
    path: []const u8,
) routes.RouteError!void {
    std.debug.assert(std.mem.startsWith(u8, path, "/"));
    const directory = site.web orelse return error.WebNotFound;
    const name = try serve_name(path);
    std.debug.assert(name.len >= 1);
    std.debug.assert(name[0] != '/');
    std.debug.assert(name[0] != '.');

    const file = try serve_open(site, directory, name);
    defer file.close(site.io);

    const stat = file.stat(site.io) catch return error.WebFileUnreadable;
    if (stat.kind != .file) return error.WebNotFound;
    std.debug.assert(stat.kind == .file);
    std.debug.assert(request.head.expect == null);
    const headers = [_]std.http.Header{
        .{ .name = "content-type", .value = serve_content_type(name) },
        respond.no_sniff,
        respond.no_frame,
        respond.no_frame_policy,
    };
    // A file streams from the body buffer into the parse buffer, which a
    // `GET` does not use; a file needs a body writer with a buffer of its own.
    var body_writer = try respond.streaming(
        request,
        &worker.parse_buffer,
        .ok,
        &headers,
        stat.size,
    );
    var file_reader = file.reader(site.io, &worker.body_buffer);
    file_reader.interface.streamExact64(&body_writer.writer, stat.size) catch |cause| {
        switch (cause) {
            error.WriteFailed => return error.WriteFailed,
            // The head has gone out, so the answer cannot change: it stays
            // short of its length, which the client sees as a fault.
            error.ReadFailed, error.EndOfStream => {
                log.Logger.err("web file {s} cut short: {t}", .{ name, cause }, @src());
                return;
            },
        }
    };
    try body_writer.end();
}

/// Opens the web build's file `name`: a file that is not there, or a
/// directory, is `WebNotFound`; one that is there but cannot be opened is
/// `WebFileUnreadable`.
fn serve_open(
    site: *const Site,
    directory: std.Io.Dir,
    name: []const u8,
) error{ WebNotFound, WebFileUnreadable }!std.Io.File {
    std.debug.assert(name.len >= 1);
    std.debug.assert(name[0] != '/');
    std.debug.assert(name[0] != '.');
    return directory.openFile(site.io, name, .{
        .mode = .read_only,
        // A directory is no file to serve.
        .allow_directory = false,
        .path_only = false,
        .lock = .none,
        .lock_nonblocking = false,
        .allow_ctty = false,
        // A symlink inside the build is followed, but none may lead out of
        // it: the kernel refuses that on macOS and FreeBSD (Linux ignores
        // the flag, and the path checks are the guard there).
        .follow_symlinks = true,
        .resolve_beneath = true,
    }) catch |cause| switch (cause) {
        error.FileNotFound,
        error.NotDir,
        error.IsDir,
        error.NameTooLong,
        error.BadPathName,
        => return error.WebNotFound,
        else => return error.WebFileUnreadable,
    };
}

/// The name in the web build that `path` asks for: `/` is `index.html`. A
/// path that could reach outside the build or a hidden file (`..` anywhere,
/// `\\`, `%`, a NUL byte, an empty part or a part starting with `.`) is
/// `WebNotFound`.
fn serve_name(path: []const u8) error{WebNotFound}![]const u8 {
    std.debug.assert(std.mem.startsWith(u8, path, "/"));
    if (path.len == 1) return "index.html";
    const name = path[1..];
    if (std.mem.indexOf(u8, name, "..") != null) return error.WebNotFound;
    for ([_]u8{ '\\', '%', 0 }) |refused| {
        if (std.mem.indexOfScalar(u8, name, refused) != null) return error.WebNotFound;
    }
    var parts = std.mem.splitScalar(u8, name, '/');
    while (parts.next()) |part| {
        // An empty part is `//` or a trailing `/`; a dot first is a hidden
        // file.
        if (part.len == 0) return error.WebNotFound;
        if (part[0] == '.') return error.WebNotFound;
    }
    std.debug.assert(std.mem.indexOf(u8, name, "..") == null);
    std.debug.assert(name.len >= 1);
    return name;
}

/// The Content-Type of a file named `name`, from its extension: the web
/// build's kinds of file, and `application/octet-stream` for any other.
fn serve_content_type(name: []const u8) []const u8 {
    std.debug.assert(name.len >= 1);
    const Kind = struct { extension: []const u8, content_type: []const u8 };
    const kinds = [_]Kind{
        .{ .extension = ".html", .content_type = "text/html; charset=utf-8" },
        .{ .extension = ".js", .content_type = "text/javascript; charset=utf-8" },
        .{ .extension = ".css", .content_type = "text/css; charset=utf-8" },
        .{ .extension = ".json", .content_type = "application/json" },
        .{ .extension = ".svg", .content_type = "image/svg+xml" },
        .{ .extension = ".png", .content_type = "image/png" },
        .{ .extension = ".ico", .content_type = "image/x-icon" },
        .{ .extension = ".woff2", .content_type = "font/woff2" },
        .{ .extension = ".txt", .content_type = "text/plain; charset=utf-8" },
    };
    const extension = std.fs.path.extension(name);
    for (kinds) |kind| {
        if (std.mem.eql(u8, extension, kind.extension)) return kind.content_type;
    }
    return "application/octet-stream";
}

const test_web = struct {
    /// A web build in a temporary directory, and a store for the request.
    const Build = struct {
        directory: std.testing.TmpDir,
        store_directory: std.testing.TmpDir,
        store: store.Store,
        streams: Streams,
        changes: Changes,
        answer_buffer: [128 * 1024]u8,

        fn create() !*Build {
            const build = try std.testing.allocator.create(Build);
            errdefer std.testing.allocator.destroy(build);

            build.directory = store.testing.temporary_directory();
            errdefer build.directory.cleanup();

            build.store_directory = store.testing.temporary_directory();
            errdefer build.store_directory.cleanup();

            try store.testing.store_open(&build.store, &build.store_directory);
            // It only counts changes: its thread never runs.
            build.streams = .{ .io = std.testing.io };
            test_http.changes_init(&build.changes, &build.store, &build.streams);
            return build;
        }

        fn destroy(build: *Build) void {
            build.store.close();
            build.store_directory.cleanup();
            build.directory.cleanup();
            std.testing.allocator.destroy(build);
        }

        fn write(build: *Build, path: []const u8, contents: []const u8) !void {
            if (std.fs.path.dirname(path)) |parent| {
                try build.directory.dir.createDirPath(std.testing.io, parent);
            }
            const file: std.Io.Dir.WriteFileOptions = .{
                .sub_path = path,
                .data = contents,
                .flags = .{
                    .read = false,
                    .truncate = true,
                    .exclusive = false,
                    .lock = .none,
                    .lock_nonblocking = false,
                    .permissions = .default_file,
                },
            };
            try build.directory.dir.writeFile(std.testing.io, file);
        }

        /// `GET target` with `web` as the web build's directory.
        fn get(build: *Build, target: []const u8, web: ?std.Io.Dir) !test_http.Answer {
            const site: Site = .{
                .port = test_http.port,
                .web = web,
                .io = std.testing.io,
                .mcp = null,
            };
            var request_buffer: [2048]u8 = undefined;
            const format = "GET {s} HTTP/1.1\r\n{s}\r\n";
            const request_text = try std.fmt.bufPrint(&request_buffer, format, .{
                target, test_http.host,
            });
            const reader = &build.store.readers[0];
            const answer_buffer = &build.answer_buffer;
            return test_http.serve_on(&site, &build.changes, reader, request_text, answer_buffer);
        }

        /// `GET target` from this build.
        fn get_served(build: *Build, target: []const u8) !test_http.Answer {
            return build.get(target, build.directory.dir);
        }
    };
};

// `/` is the page, and each kind of file has its type from its extension;
// the query of a cache-busting link is ignored.
test "the web build's files are served with their types" {
    const build = try test_web.Build.create();
    defer build.destroy();

    const html = "text/html; charset=utf-8";
    const page = "<!doctype html>";
    const Case = struct { []const u8, []const u8, []const u8 };
    const cases = [_]Case{
        .{ "index.html", html, page },
        .{ "_app/start.js", "text/javascript; charset=utf-8", "export {};" },
        .{ "_app/style.css", "text/css; charset=utf-8", "body{}" },
        .{ "manifest.json", "application/json", "{}" },
        .{ "logo.svg", "image/svg+xml", "<svg/>" },
        .{ "favicon.png", "image/png", "PNG" },
        .{ "favicon.ico", "image/x-icon", "ICO" },
        .{ "_app/font.woff2", "font/woff2", "WOFF2" },
        .{ "robots.txt", "text/plain; charset=utf-8", "User-agent: *" },
        .{ "data.bin", "application/octet-stream", "?" },
    };
    for (cases) |case| try build.write(case[0], case[2]);
    for (cases) |case| {
        const name, const type_expected, const body_expected = case;
        var target_buffer: [128]u8 = undefined;
        const target = try std.fmt.bufPrint(&target_buffer, "/{s}?v=1", .{name});
        try expect_file(build, target, type_expected, body_expected);
    }
    try expect_file(build, "/", html, page);
}

// A web file may not be framed by another site (clickjacking), and no
// answer's type is guessed.
test "a web file carries the headers that stop framing and sniffing" {
    const build = try test_web.Build.create();
    defer build.destroy();

    try build.write("index.html", "<!doctype html>");
    const got = try build.get_served("/");
    try std.testing.expectEqual(200, got.status);
    try std.testing.expect(got.has_header("x-frame-options: DENY"));
    try std.testing.expect(got.has_header("content-security-policy: frame-ancestors 'none'"));
    try std.testing.expect(got.has_header("x-content-type-options: nosniff"));
    const missing = try build.get_served("/missing.js");
    try std.testing.expect(missing.has_header("x-content-type-options: nosniff"));
}

/// Checks that `target` gives `body_expected` with `type_expected`.
fn expect_file(
    build: *test_web.Build,
    target: []const u8,
    type_expected: []const u8,
    body_expected: []const u8,
) !void {
    const got = try build.get_served(target);
    std.testing.expectEqual(200, got.status) catch |cause| {
        std.debug.print("target: {s}\n", .{target});
        return cause;
    };
    var header_buffer: [128]u8 = undefined;
    const header = try std.fmt.bufPrint(&header_buffer, "content-type: {s}", .{type_expected});
    try std.testing.expect(got.has_header(header));
    try std.testing.expectEqualStrings(body_expected, got.body);
}

// A file larger than the worker's buffers goes out whole, a piece at a time,
// with its length.
test "a web file larger than the buffers is served whole" {
    const build = try test_web.Build.create();
    defer build.destroy();

    const large = try std.testing.allocator.alloc(u8, 100 * 1024);
    defer std.testing.allocator.free(large);

    for (large, 0..) |*byte, index| byte.* = @intCast(index % 251);
    try build.write("large.js", large);

    const got = try build.get_served("/large.js");
    try std.testing.expectEqual(200, got.status);
    try std.testing.expect(got.has_header("content-length: 102400"));
    try std.testing.expectEqualSlices(u8, large, got.body);
}

// Each path the server serves no file at: outside the build (`..` in any
// part), hidden, a directory, missing, a name too long for the file system,
// or any file with no build at all. Each is `404` with no body.
test "a path the server serves no file at is 404" {
    const build = try test_web.Build.create();
    defer build.destroy();

    try build.write("index.html", "<!doctype html>");
    try build.write(".hidden", "secret");
    try build.write("_app/start.js", "export {};");

    const long_name: [300]u8 = @splat('a');
    const targets = [_][]const u8{
        "/../index.html",
        "/_app/../index.html",
        "/a..b.js",
        "/_app/x..y",
        "/_app%2fstart.js",
        "/%2e%2e/index.html",
        "/_app\\start.js",
        "/.hidden",
        "/_app/.start.js",
        "/_app",
        "/_app/",
        "//index.html",
        "/missing.js",
        "/" ++ long_name,
    };
    for (targets) |target| {
        const got = try build.get_served(target);
        std.testing.expectEqual(404, got.status) catch |cause| {
            std.debug.print("target: {s}\n", .{target});
            return cause;
        };
        try std.testing.expectEqualStrings("", got.body);
    }
    const unserved = try build.get("/index.html", null);
    try std.testing.expectEqual(404, unserved.status);
}

// A NUL byte cannot reach a file name: the name check refuses it, whether or
// not the HTTP parser lets it through.
test "a name with a NUL byte is refused" {
    try std.testing.expectError(error.WebNotFound, serve_name("/a\x00b.js"));
}

// A file in the build that cannot be read is the server's fault: `500`.
test "a web file that cannot be read is a server fault" {
    const build = try test_web.Build.create();
    defer build.destroy();

    try build.write("locked.js", "export {};");
    const no_access: std.Io.File.Permissions = @fromBackingInt(@intCast(0));
    try build.directory.dir.setFilePermissions(std.testing.io, "locked.js", no_access, .{
        .follow_symlinks = false,
    });
    const got = try build.get_served("/locked.js");
    try std.testing.expectEqual(500, got.status);
    try std.testing.expectEqualStrings("", got.body);
}

// A symlink inside the build is served; one that leads out of it is not, on
// the systems whose kernel can refuse it (macOS, FreeBSD). The outside file
// is the test's own store, beside the build.
test "a symlink out of the web build is not followed" {
    const build = try test_web.Build.create();
    defer build.destroy();

    try build.write("_app/start.js", "export {};");
    const link: std.Io.Dir.SymLinkFlags = .{ .is_directory = false };
    try build.directory.dir.symLink(std.testing.io, "_app/start.js", "inside.js", link);
    var target_buffer: [128]u8 = undefined;
    const outside = try std.fmt.bufPrint(&target_buffer, "../{s}/board.db", .{
        &build.store_directory.sub_path,
    });
    try build.directory.dir.symLink(std.testing.io, outside, "outside.js", link);

    const inside = try build.get_served("/inside.js");
    try std.testing.expectEqual(200, inside.status);
    try std.testing.expectEqualStrings("export {};", inside.body);
    const escaped = try build.get_served("/outside.js");
    switch (@import("builtin").os.tag) {
        .macos, .freebsd => try std.testing.expect(escaped.status != 200),
        else => {},
    }
}
