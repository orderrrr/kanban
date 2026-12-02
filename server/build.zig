const std = @import("std");

/// The server's modules, made by `build_modules`: the libraries, and the
/// executables' modules built on them.
const Modules = struct { libraries: Libraries, executables: Executables };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .whitelist = null, .default_target = .{} });
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = null });
    // `zig build test -Dsnapshot=true` rewrites the snapshot files instead of
    // checking against them.
    const snapshot_update = b.option(bool, "snapshot", "Update snapshots") orelse false;
    const modules = build_modules(b, &.{
        .target = target,
        .optimize = optimize,
        .exported = true,
        .snapshot_update = snapshot_update,
    });
    const libraries = &modules.libraries;
    const executables = &modules.executables;
    const executable = b.addExecutable(.{ .name = "server", .root_module = executables.server });
    b.installArtifact(executable);
    // The bench's tests start this build's server binary.
    executables.bench.addImport("bench_options", build_bench_options(b, executable));

    // One test step per module, so one module's tests can run alone while it is worked on;
    // `zig build test` runs them all.
    const test_all = b.step("test", "Run every module's tests");
    _ = build_module_tests(b, test_all, "board", libraries.board);
    _ = build_module_tests(b, test_all, "units", libraries.units);
    _ = build_module_tests(b, test_all, "sqlite", libraries.sqlite);
    _ = build_module_tests(b, test_all, "store", libraries.store);
    _ = build_module_tests(b, test_all, "api", libraries.api);
    _ = build_module_tests(b, test_all, "mcp", libraries.mcp);
    const test_server = build_module_tests(b, test_all, "server", executables.server);
    _ = build_module_tests(b, test_all, "bench", executables.bench);

    // The built binary itself, checking a new file in the build cache: it must
    // migrate the file and exit 0. Part of `test-server` and `test`.
    const binary_run = b.addRunArtifact(executable);
    binary_run.addArg("--db");
    _ = binary_run.addOutputFileArg("board.db");
    binary_run.addArg("--check");
    binary_run.expectExitCode(0);
    // Its log line shows that it made a new board at schema version 12.
    binary_run.expectStdErrMatch("is ready (made a new board): schema version 12,");
    test_server.dependOn(&binary_run.step);
    test_all.dependOn(&binary_run.step);

    build_bench(b, target);
}

/// Adds the step `bench`: the bench, built for speed with its own private
/// copy of the modules (the exported ones keep the build's own mode), run in
/// `server/` with the arguments after `--`, and the server it measures, built
/// from a second private copy in ReleaseSafe. It runs no snapshot tests.
fn build_bench(b: *std.Build, target: std.Build.ResolvedTarget) void {
    const fast = build_modules(b, &.{
        .target = target,
        .optimize = .ReleaseFast,
        .exported = false,
        .snapshot_update = false,
    });
    // The server the bench measures is built as the operator's is, with its
    // safety checks (ReleaseSafe).
    const safe = build_modules(b, &.{
        .target = target,
        .optimize = .ReleaseSafe,
        .exported = false,
        .snapshot_update = false,
    });
    const server = b.addExecutable(.{ .name = "server", .root_module = safe.executables.server });
    fast.executables.bench.addImport("bench_options", build_bench_options(b, server));
    const executable = b.addExecutable(.{
        .name = "bench",
        .root_module = fast.executables.bench,
    });
    const run = b.addRunArtifact(executable);
    run.addPassthruArgs();
    // A relative `--dir` is then the same folder wherever `zig build` starts,
    // so a later run finds the files an earlier one kept.
    run.setCwd(b.path("."));
    const step = b.step("bench", "Run the bench: zig build bench -- --dir <dir in server/>");
    step.dependOn(&run.step);
}

/// The bench's build facts: the path of the server binary it starts.
fn build_bench_options(b: *std.Build, server: *std.Build.Step.Compile) *std.Build.Module {
    const options = b.addOptions();
    options.addOptionPath("server_path", server.getEmittedBin());
    return options.createModule();
}

/// Makes the `board`, `units`, `sqlite`, `store`, `api` and `mcp` modules (each
/// exported on its own when `settings.exported`) and the executables'
/// modules, wired to the vendored packages.
fn build_modules(b: *std.Build, settings: *const Settings) Modules {
    const packages = build_modules_packages(b, settings);
    const log = packages.log;

    // The rules need nothing but std, so every other module can use them.
    const board = build_modules_add(b, settings, "board", .{ .link_libc = false }, &.{});
    // Printing numbers in units needs nothing but std either.
    const units = build_modules_add(b, settings, "units", .{ .link_libc = false }, &.{});
    // Only `sqlite` calls C (SQLite), so only it links libc.
    const sqlite = build_modules_add(b, settings, "sqlite", .{ .link_libc = true }, &.{
        .{ .name = "sqlite3", .module = packages.sqlite3 },
    });
    const store = build_modules_add(b, settings, "store", .{ .link_libc = false }, &.{
        .{ .name = "board", .module = board },
        .{ .name = "units", .module = units },
        .{ .name = "sqlite", .module = sqlite },
        .{ .name = "log", .module = log },
        .{ .name = "snapshot", .module = packages.snapshot },
    });
    const api = build_modules_add(b, settings, "api", .{ .link_libc = false }, &.{
        .{ .name = "board", .module = board },
        .{ .name = "store", .module = store },
        .{ .name = "log", .module = log },
    });
    // MCP calls the API's operations, so `mcp` imports `api`; `api` reaches
    // MCP only through the hook in `api.Site`, so there is no cycle.
    const mcp = build_modules_add(b, settings, "mcp", .{ .link_libc = false }, &.{
        .{ .name = "board", .module = board },
        .{ .name = "store", .module = store },
        .{ .name = "api", .module = api },
        .{ .name = "log", .module = log },
        .{ .name = "snapshot", .module = packages.snapshot },
        .{ .name = "build_options", .module = build_modules_options(b) },
    });
    const libraries: Libraries = .{
        .board = board,
        .units = units,
        .sqlite = sqlite,
        .store = store,
        .api = api,
        .mcp = mcp,
        .log = log,
    };
    return .{
        .libraries = libraries,
        .executables = build_modules_executables(b, settings, &libraries),
    };
}

/// The library modules: the server's own, and the vendored `log` they and
/// the executables import.
const Libraries = struct {
    board: *std.Build.Module,
    units: *std.Build.Module,
    sqlite: *std.Build.Module,
    store: *std.Build.Module,
    api: *std.Build.Module,
    mcp: *std.Build.Module,
    log: *std.Build.Module,
};

/// The two executables' modules: the server and the bench, never exported.
const Executables = struct { server: *std.Build.Module, bench: *std.Build.Module };

/// Makes the server's and the bench's modules on `libraries`.
fn build_modules_executables(
    b: *std.Build,
    settings: *const Settings,
    libraries: *const Libraries,
) Executables {
    const server = b.createModule(.{
        .root_source_file = b.path("src/server/root.zig"),
        .target = settings.target,
        .optimize = settings.optimize,
        .imports = &.{
            .{ .name = "board", .module = libraries.board },
            .{ .name = "sqlite", .module = libraries.sqlite },
            .{ .name = "store", .module = libraries.store },
            .{ .name = "api", .module = libraries.api },
            .{ .name = "mcp", .module = libraries.mcp },
            .{ .name = "log", .module = libraries.log },
        },
    });
    // The bench imports a module when an item first uses it.
    const bench = b.createModule(.{
        .root_source_file = b.path("src/bench/root.zig"),
        .target = settings.target,
        .optimize = settings.optimize,
        .imports = &.{
            .{ .name = "board", .module = libraries.board },
            .{ .name = "units", .module = libraries.units },
            .{ .name = "sqlite", .module = libraries.sqlite },
            .{ .name = "store", .module = libraries.store },
            .{ .name = "api", .module = libraries.api },
            .{ .name = "log", .module = libraries.log },
        },
    });
    return .{ .server = server, .bench = bench };
}

/// The build's own facts the code reads: the version in `build.zig.zon`,
/// which MCP gives as its server's version.
fn build_modules_options(b: *std.Build) *std.Build.Module {
    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("build.zig.zon").version);
    return options.createModule();
}

/// How one set of the modules is built: the target, the mode, whether the
/// library modules are exported (the build's own set) or private (the bench's
/// fast set), and the vendored snapshot package's option.
const Settings = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    exported: bool,
    /// Whether the snapshot tests rewrite their files (`-Dsnapshot=true`).
    snapshot_update: bool,
};

/// Whether a module links libc: only `sqlite` does, as only it calls C.
const Linking = struct { link_libc: bool };

/// Adds the module `name` (exported on its own when `settings.exported`),
/// rooted at `src/<name>/root.zig`, with `imports`.
fn build_modules_add(
    b: *std.Build,
    settings: *const Settings,
    comptime name: []const u8,
    linking: Linking,
    imports: []const std.Build.Module.Import,
) *std.Build.Module {
    const options: std.Build.Module.CreateOptions = .{
        .root_source_file = b.path("src/" ++ name ++ "/root.zig"),
        .target = settings.target,
        .optimize = settings.optimize,
        .link_libc = linking.link_libc,
        .imports = imports,
    };
    if (settings.exported) return b.addModule(name, options);
    return b.createModule(options);
}

/// The vendored packages' modules the server's modules import.
const Packages = struct {
    log: *std.Build.Module,
    sqlite3: *std.Build.Module,
    snapshot: *std.Build.Module,
};

/// Opens the vendored packages for the settings' target and mode.
fn build_modules_packages(b: *std.Build, settings: *const Settings) Packages {
    const log_package = b.dependency("log", .{
        .target = settings.target,
        .optimize = settings.optimize,
    });
    const sqlite3_package = b.dependency("sqlite3", .{
        .target = settings.target,
        .optimize = settings.optimize,
    });
    const snapshot_package = b.dependency("snapshot", .{
        .target = settings.target,
        .optimize = settings.optimize,
        .snapshot = settings.snapshot_update,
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
