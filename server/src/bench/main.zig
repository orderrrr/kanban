//! The bench's entry point: reads the arguments, then runs.

const std = @import("std");
const log = @import("log");
const Arguments = @import("Arguments.zig");

/// The argument buffer holds one more than `parse` reads, so that too many
/// arguments still reach it and are refused there with the usage text.
const argument_buffer_count = Arguments.argument_count_max + 1;

comptime {
    std.debug.assert(argument_buffer_count <= std.math.maxInt(u8));
}

/// Reads the arguments after the program's name, then runs the bench.
pub fn main(init: std.process.Init) u8 {
    var iterator = init.minimal.args.iterate();
    defer iterator.deinit();

    // A parent process may start this one with no program name at all; then
    // there is nothing to skip, and `parse` sees no arguments.
    _ = iterator.skip();
    var buffer: [argument_buffer_count][:0]const u8 = undefined;
    var count: u8 = 0;
    while (iterator.next()) |argument| {
        if (count == buffer.len) break;
        buffer[count] = argument;
        count += 1;
    }
    std.debug.assert(count <= buffer.len);
    const given = Arguments.parse(buffer[0..count]) catch {
        log.Logger.err("wrong arguments\n{s}", .{Arguments.usage}, @src());
        return 1;
    };
    std.debug.assert(given.directory.len > 0);
    log.Logger.info("bench in {s}: {d} s, {d} clients", .{
        given.directory, given.duration_seconds, given.client_count,
    }, @src());
    return 0;
}
