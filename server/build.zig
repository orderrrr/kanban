const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .whitelist = null, .default_target = .{} });
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = null });
    const log = b.dependency("log", .{ .target = target, .optimize = optimize }).module("log");
    const sqlite3_package = b.dependency("sqlite3", .{ .target = target, .optimize = optimize });
    const sqlite3 = sqlite3_package.module("sqlite3");
    // `zig build test -Dsnapshot=true` rewrites the snapshot files instead of
    // checking against them.
    const snapshot_update = b.option(bool, "snapshot", "Update snapshots") orelse false;
    const snapshot_package = b.dependency("snapshot", .{
        .target = target,
        .optimize = optimize,
        .snapshot = snapshot_update,
        // Relative to the test run's working directory, which is `server/` (below).
        .@"snapshot-dir" = @as([]const u8, "snapshots"),
    });
    const snapshot = snapshot_package.module("snapshot");

    const sqlite = b.addModule("sqlite", .{
        .root_source_file = b.path("src/sqlite/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "sqlite3", .module = sqlite3 }},
    });
    const store = b.addModule("store", .{
        .root_source_file = b.path("src/store/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "sqlite", .module = sqlite },
            .{ .name = "log", .module = log },
            .{ .name = "snapshot", .module = snapshot },
        },
    });
    const server = b.createModule(.{
        .root_source_file = b.path("src/server/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "sqlite", .module = sqlite },
            .{ .name = "store", .module = store },
            .{ .name = "log", .module = log },
        },
    });
    const executable = b.addExecutable(.{ .name = "server", .root_module = server });
    b.installArtifact(executable);

    // One test step per module, so one module's tests can run alone while it is worked on;
    // `zig build test` runs them all.
    const test_all = b.step("test", "Run every module's tests");
    var test_server: ?*std.Build.Step = null;
    const modules = [_]struct { name: []const u8, module: *std.Build.Module }{
        .{ .name = "sqlite", .module = sqlite },
        .{ .name = "store", .module = store },
        .{ .name = "server", .module = server },
    };
    for (modules) |entry| {
        const tests = b.addTest(.{ .name = entry.name, .root_module = entry.module });
        const run = b.addRunArtifact(tests);
        // Tests run in `server/` wherever `zig build` starts, so the snapshot
        // folder and the temporary files are always found in the same place.
        run.setCwd(b.path("."));
        const step_name = b.fmt("test-{s}", .{entry.name});
        const step = b.step(step_name, b.fmt("Run the {s} module's tests", .{entry.name}));
        step.dependOn(&run.step);
        test_all.dependOn(&run.step);
        if (entry.module == server) test_server = step;
    }

    // The built binary itself, run on a new file in the build cache: it must
    // migrate the file and exit 0. Part of `test-server` and `test`.
    const binary_run = b.addRunArtifact(executable);
    binary_run.addArg("--db");
    _ = binary_run.addOutputFileArg("board.db");
    binary_run.expectExitCode(0);
    // The log line it prints shows that it made a new board at schema version 1.
    binary_run.expectStdErrMatch("is ready (made a new board): schema version 1,");
    test_server.?.dependOn(&binary_run.step);
    test_all.dependOn(&binary_run.step);
}
