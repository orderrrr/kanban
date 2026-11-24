const std = @import("std");

/// The server's modules, made by `build_modules`.
const Modules = struct {
    board: *std.Build.Module,
    sqlite: *std.Build.Module,
    store: *std.Build.Module,
    api: *std.Build.Module,
    mcp: *std.Build.Module,
    server: *std.Build.Module,
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .whitelist = null, .default_target = .{} });
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = null });
    const modules = build_modules(b, target, optimize);
    const executable = b.addExecutable(.{ .name = "server", .root_module = modules.server });
    b.installArtifact(executable);

    // One test step per module, so one module's tests can run alone while it is worked on;
    // `zig build test` runs them all.
    const test_all = b.step("test", "Run every module's tests");
    _ = build_module_tests(b, test_all, "board", modules.board);
    _ = build_module_tests(b, test_all, "sqlite", modules.sqlite);
    _ = build_module_tests(b, test_all, "store", modules.store);
    _ = build_module_tests(b, test_all, "api", modules.api);
    _ = build_module_tests(b, test_all, "mcp", modules.mcp);
    const test_server = build_module_tests(b, test_all, "server", modules.server);

    // The built binary itself, checking a new file in the build cache: it must
    // migrate the file and exit 0. Part of `test-server` and `test`.
    const binary_run = b.addRunArtifact(executable);
    binary_run.addArg("--db");
    _ = binary_run.addOutputFileArg("board.db");
    binary_run.addArg("--check");
    binary_run.expectExitCode(0);
    // The log line it prints shows that it made a new board at schema version 4.
    binary_run.expectStdErrMatch("is ready (made a new board): schema version 4,");
    test_server.dependOn(&binary_run.step);
    test_all.dependOn(&binary_run.step);
}

/// Makes the `board`, `sqlite`, `store`, `api` and `mcp` modules (each exported on its own)
/// and the executable's module, wired to the vendored packages.
fn build_modules(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) Modules {
    const packages = build_modules_packages(b, target, optimize);
    const log = packages.log;
    const settings: Settings = .{ .target = target, .optimize = optimize };

    // The rules need nothing but std, so every other module can use them.
    const board = build_modules_add(b, &settings, "board", &.{});
    // Only `sqlite` calls C (SQLite), so only it links libc.
    const sqlite = b.addModule("sqlite", .{
        .root_source_file = b.path("src/sqlite/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "sqlite3", .module = packages.sqlite3 }},
    });
    const store = build_modules_add(b, &settings, "store", &.{
        .{ .name = "board", .module = board },
        .{ .name = "sqlite", .module = sqlite },
        .{ .name = "log", .module = log },
        .{ .name = "snapshot", .module = packages.snapshot },
    });
    const api = build_modules_add(b, &settings, "api", &.{
        .{ .name = "board", .module = board },
        .{ .name = "store", .module = store },
        .{ .name = "log", .module = log },
    });
    // MCP calls the API's operations, so `mcp` imports `api`; `api` reaches
    // MCP only through the hook in `api.Site`, so there is no cycle.
    const mcp = build_modules_add(b, &settings, "mcp", &.{
        .{ .name = "board", .module = board },
        .{ .name = "store", .module = store },
        .{ .name = "api", .module = api },
        .{ .name = "log", .module = log },
        .{ .name = "snapshot", .module = packages.snapshot },
        .{ .name = "build_options", .module = build_modules_options(b) },
    });
    const server = b.createModule(.{
        .root_source_file = b.path("src/server/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "sqlite", .module = sqlite },
            .{ .name = "store", .module = store },
            .{ .name = "api", .module = api },
            .{ .name = "mcp", .module = mcp },
            .{ .name = "log", .module = log },
        },
    });
    return .{
        .board = board,
        .sqlite = sqlite,
        .store = store,
        .api = api,
        .mcp = mcp,
        .server = server,
    };
}

/// The build's own facts the code reads: the version in `build.zig.zon`,
/// which MCP gives as its server's version.
fn build_modules_options(b: *std.Build) *std.Build.Module {
    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("build.zig.zon").version);
    return options.createModule();
}

/// What every module is built for.
const Settings = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
};

/// Adds the module `name`, exported on its own, rooted at
/// `src/<name>/root.zig`, with `imports`.
fn build_modules_add(
    b: *std.Build,
    settings: *const Settings,
    comptime name: []const u8,
    imports: []const std.Build.Module.Import,
) *std.Build.Module {
    return b.addModule(name, .{
        .root_source_file = b.path("src/" ++ name ++ "/root.zig"),
        .target = settings.target,
        .optimize = settings.optimize,
        .imports = imports,
    });
}

/// The vendored packages' modules the server's modules import.
const Packages = struct {
    log: *std.Build.Module,
    sqlite3: *std.Build.Module,
    snapshot: *std.Build.Module,
};

/// Opens the vendored packages for `target` and `optimize`.
fn build_modules_packages(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) Packages {
    const log_package = b.dependency("log", .{ .target = target, .optimize = optimize });
    const sqlite3_package = b.dependency("sqlite3", .{ .target = target, .optimize = optimize });
    // `zig build test -Dsnapshot=true` rewrites the snapshot files instead of
    // checking against them.
    const snapshot_update = b.option(bool, "snapshot", "Update snapshots") orelse false;
    const snapshot_package = b.dependency("snapshot", .{
        .target = target,
        .optimize = optimize,
        .snapshot = snapshot_update,
        // Relative to the test run's working directory, which is `server/`.
        .@"snapshot-dir" = @as([]const u8, "snapshots"),
    });
    return .{
        .log = log_package.module("log"),
        .sqlite3 = sqlite3_package.module("sqlite3"),
        .snapshot = snapshot_package.module("snapshot"),
    };
}

/// Adds the step `test-<name>` that runs `module`'s tests, makes `test_all`
/// run them too, and gives the step.
fn build_module_tests(
    b: *std.Build,
    test_all: *std.Build.Step,
    name: []const u8,
    module: *std.Build.Module,
) *std.Build.Step {
    const tests = b.addTest(.{ .name = name, .root_module = module });
    const run = b.addRunArtifact(tests);
    // Tests run in `server/` wherever `zig build` starts, so the snapshot
    // folder and the temporary files are always found in the same place.
    run.setCwd(b.path("."));
    const step = b.step(b.fmt("test-{s}", .{name}), b.fmt("Run the {s} module's tests", .{name}));
    step.dependOn(&run.step);
    test_all.dependOn(&run.step);
    return step;
}
