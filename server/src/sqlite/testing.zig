//! Helpers for tests that need an SQLite file, here and in the modules that use
//! this one.

const std = @import("std");

/// The longest file name a test gives `temporary_path`.
const name_bytes_max = 64;

/// A temporary directory for one test, with every option spelled out.
pub fn temporary_directory() std.testing.TmpDir {
    return std.testing.tmpDir(.{
        .access_sub_paths = true,
        .iterate = false,
        .follow_symlinks = true,
    });
}

/// The path of a file named `name` in `directory`. SQLite takes a path, not a
/// directory handle, and `std.testing.tmpDir` makes its directories under
/// `TmpDir.parent_dir_path` in the working directory.
pub fn temporary_path(
    buffer: *[std.Io.Dir.max_path_bytes]u8,
    directory: *const std.testing.TmpDir,
    name: []const u8,
) [:0]const u8 {
    std.debug.assert(name.len > 0);
    std.debug.assert(name.len <= name_bytes_max);
    const separator = std.fs.path.sep_str;
    const format = std.testing.TmpDir.parent_dir_path ++ separator ++ "{s}" ++ separator ++ "{s}";
    // The comptime check below the function shows that the longest path fits.
    const path = std.fmt.bufPrintSentinel(buffer, format, .{
        directory.sub_path,
        name,
    }, 0) catch unreachable;
    std.debug.assert(std.mem.startsWith(u8, path, std.testing.TmpDir.parent_dir_path));
    return path;
}

comptime {
    // The longest path `temporary_path` makes, with its two separators and the
    // closing zero, fits the buffer, so its `catch unreachable` holds.
    const directory_name_bytes = @sizeOf(@FieldType(std.testing.TmpDir, "sub_path"));
    const path_bytes_max = std.testing.TmpDir.parent_dir_path.len + 1 + directory_name_bytes +
        1 + name_bytes_max + 1;
    std.debug.assert(path_bytes_max <= std.Io.Dir.max_path_bytes);
}
