//! Output helper shared by the task demonstrations.
//!
//! `print` normally behaves like `std.debug.print`. A unit test can call
//! `capture` instead, which runs a demonstration and returns everything it
//! printed. The test can then compare that text with the output given in the
//! brief. Fiber bodies take no parameters, so the destination is a global.

const std = @import("std");

var sink: ?*std.Io.Writer = null;

pub fn print(comptime fmt: []const u8, args: anytype) void {
    if (sink) |writer| {
        writer.print(fmt, args) catch @panic("demo output buffer is full");
    } else {
        std.debug.print(fmt, args);
    }
}

/// Call `function` with `args` and return everything it printed. The text is
/// stored in `buffer`. `function` may return `void` or an error union.
pub fn capture(buffer: []u8, comptime function: anytype, args: anytype) ![]const u8 {
    var writer = std.Io.Writer.fixed(buffer);
    sink = &writer;
    defer sink = null;

    const result = @call(.auto, function, args);
    if (@typeInfo(@TypeOf(result)) == .error_union) _ = try result;
    return writer.buffered();
}
