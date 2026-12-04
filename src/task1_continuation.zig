//! Task 1, first program: get_context and set_context within one function.
//!
//! This is the brief's pseudo-code:
//!
//!     1 set x to 0
//!     2 set c to get_context
//!     3 output "a message"
//!     4 if x == 0:
//!     5   set x to x PLUS 1
//!     6   call set_context with c
//!
//! It prints "a message" twice. The foo/goo program is in task1_stacks.zig,
//! because the brief asks for it "in a new file".
//!
//! Run with `zig build task1-continuation` (or `zig build task1` for both files).

const std = @import("std");
const fibers = @import("fibers");
const out = @import("demo_output.zig");
const Context = fibers.Context;
const get_context = fibers.context.get_context;
const set_context = fibers.context.set_context;

/// Run the brief's program and return how many times the message was output.
///
/// `x` is accessed through a volatile pointer. Without it the optimiser could
/// keep x in a register, and set_context would bring back the register value
/// saved by get_context (x == 0), so the program would loop forever.
fn continuation() usize {
    var x: usize = 0; // 1 set x to 0
    const volatile_x: *volatile usize = &x;
    var outputs: usize = 0;
    const volatile_outputs: *volatile usize = &outputs;
    var c: Context = .{};

    _ = get_context(&c); // 2 set c to get_context
    out.print("a message\n", .{}); // 3 output "a message"
    volatile_outputs.* += 1;
    if (volatile_x.* == 0) { // 4 if x == 0:
        volatile_x.* += 1; // 5 set x to x PLUS 1
        set_context(&c); // 6 call set_context with c
    }
    return volatile_outputs.*;
}

pub fn main() void {
    out.print("== Part 1: get_context / set_context ==\n", .{});
    _ = continuation();
    out.print("\n", .{});
}

test "the continuation program prints exactly the brief's output" {
    var buffer: [64]u8 = undefined;
    const text = try out.capture(&buffer, continuation, .{});
    try std.testing.expectEqualStrings("a message\na message\n", text);
}

test "set_context resumes after get_context exactly once" {
    var buffer: [64]u8 = undefined;
    var outputs: usize = 0;
    _ = try out.capture(&buffer, struct {
        fn run(result: *usize) void {
            result.* = continuation();
        }
    }.run, .{&outputs});
    try std.testing.expectEqual(@as(usize, 2), outputs);
}
