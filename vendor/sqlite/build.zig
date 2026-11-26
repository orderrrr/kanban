const std = @import("std");

// Builds SQLite as a static library and translates its header for Zig as the module `sqlite3`.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .whitelist = null, .default_target = .{} });
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = null });

    const library_module = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    library_module.addCSourceFile(.{
        .file = b.path("sqlite3.c"),
        .language = .c,
        .flags = &.{
            // Each connection is used by one thread at a time, so SQLite needs no
            // mutex of its own on a connection.
            "-DSQLITE_THREADSAFE=2",
            // A double-quoted word is always a name, never a string, so a typo in a
            // column name is an error, not a silent string.
            "-DSQLITE_DQS=0",
            // Memory statistics cost a lock on every allocation, and nothing reads them.
            "-DSQLITE_DEFAULT_MEMSTATUS=0",
            // Nothing loads extensions, so the code that could is left out.
            "-DSQLITE_OMIT_LOAD_EXTENSION",
            // Nothing calls the deprecated API, so it is left out and cannot be used by mistake.
            "-DSQLITE_OMIT_DEPRECATED",
            // The search index is an FTS5 table, and the amalgamation leaves FTS5 out
            // unless asked.
            "-DSQLITE_ENABLE_FTS5",
            // The write probe maps each page of the file to its table or index
            // through the `dbstat` table, which the amalgamation leaves out
            // unless asked. The server and the tests share this one library,
            // so the server has it too: a read-only table, and the server runs
            // no SQL a client sends.
            "-DSQLITE_ENABLE_DBSTAT_VTAB",
        },
    });
    const library = b.addLibrary(.{
        .name = "sqlite3",
        .linkage = .static,
        .root_module = library_module,
    });

    const header = b.addTranslateC(.{
        .root_source_file = b.path("sqlite3.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const module = b.addModule("sqlite3", .{
        .root_source_file = header.getOutput(),
        .target = target,
        .optimize = optimize,
        // The header's types come from libc, as the library's do.
        .link_libc = true,
    });
    module.linkLibrary(library);
}
