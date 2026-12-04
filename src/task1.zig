//! Task 1: using get_context/set_context directly.
//!
//! Part 1: the brief's continuation program; "a message" is printed twice.
//! Part 2: foo and goo each start on their own stack through set_context.
//!         foo cannot return, so control passes to goo at the end of foo.
//! Part 3: a variant in which foo and goo pause and main resumes them later,
//!         the idea that yield is built on in Task 3.
//!
//! Run with `zig build task1`.

const std = @import("std");
const fibers = @import("fibers");
const Context = fibers.Context;
const get_context = fibers.context.get_context;
const set_context = fibers.context.set_context;

/// The brief suggests 4096 bytes. std.debug.print needs more than that in a
/// Debug build, so each stack gets 64 KiB.
const stack_size = 64 * 1024;

/// Type of a function started with set_context. It is entered by `ret`, not
/// `call`, so it has no return address and must never return.
const Entry = *const fn () callconv(.c) noreturn;

/// Point `c` at `entry`, running on `stack` (the brief's "set rip of c to foo;
/// set rsp of c to sp", with the alignment and red zone fixes).
fn prepare(c: *Context, stack: []align(16) u8, entry: Entry) void {
    c.* = .{}; // rbp = 0 marks the end of the frame chain for stack traces
    c.rip = @ptrCast(@constCast(entry));
    c.rsp = @ptrFromInt(fibers.context.entryStackPointer(stack));
}

// ---------------------------------------------------------------------------
// Part 1: the brief's continuation program
// ---------------------------------------------------------------------------

/// 1 set x to 0; 2 set c to get_context; 3 output "a message";
/// 4 if x == 0: 5 set x to x PLUS 1; 6 call set_context with c.
///
/// `x` is accessed through a volatile pointer. Without it the optimiser could
/// keep x in a register, and set_context would bring back the register value
/// saved by get_context (x == 0), so the program would loop forever.
/// Returns how many times the message was output.
fn continuation(comptime print: bool) usize {
    var x: usize = 0;
    const volatile_x: *volatile usize = &x;
    var outputs: usize = 0;
    const volatile_outputs: *volatile usize = &outputs;
    var c: Context = .{};

    _ = get_context(&c);
    if (print) std.debug.print("a message\n", .{});
    volatile_outputs.* += 1;
    if (volatile_x.* == 0) {
        volatile_x.* += 1;
        set_context(&c);
    }
    return volatile_outputs.*;
}

// ---------------------------------------------------------------------------
// Part 2: foo and goo on their own stacks
// ---------------------------------------------------------------------------

var main_context: Context = .{};
var foo_context: Context = .{};
var goo_context: Context = .{};
var foo_stack: [stack_size]u8 align(16) = undefined;
var goo_stack: [stack_size]u8 align(16) = undefined;

/// Stack addresses seen by foo and goo, checked by the unit test.
var foo_local_address: usize = 0;
var goo_local_address: usize = 0;
var quiet = false;

fn foo() callconv(.c) noreturn {
    var marker: u8 = 0;
    foo_local_address = @intFromPtr(&marker);
    if (!quiet) std.debug.print("you called foo (running on foo_stack)\n", .{});
    // foo cannot return: main is on a different stack and nothing pushed a
    // return address. foo's last action is therefore to start goo.
    set_context(&goo_context);
}

fn goo() callconv(.c) noreturn {
    var marker: u8 = 0;
    goo_local_address = @intFromPtr(&marker);
    if (!quiet) std.debug.print("you called goo (running on goo_stack)\n", .{});
    // Resume main where it called get_context.
    set_context(&main_context);
}

fn fooThenGoo() void {
    var started: bool = false;
    const volatile_started: *volatile bool = &started;

    _ = get_context(&main_context);
    if (!volatile_started.*) {
        volatile_started.* = true;
        prepare(&foo_context, &foo_stack, foo);
        prepare(&goo_context, &goo_stack, goo);
        set_context(&foo_context);
    }
    if (!quiet) std.debug.print("main: back on the main stack after goo\n", .{});
}

// ---------------------------------------------------------------------------
// Part 3: a variant in which foo and goo pause and are resumed
// ---------------------------------------------------------------------------

/// Generate a worker with its own stack, context and pause flag. Calling this
/// at compile time with a different name makes a separate type with its own
/// static variables, so the two workers share no state.
fn PausingWorker(comptime name: []const u8, comptime initial: usize) type {
    return struct {
        var context: Context = .{};
        var stack: [stack_size]u8 align(16) = undefined;
        var resumed: bool = false;

        fn start() void {
            prepare(&context, &stack, entry);
            set_context(&context);
        }

        fn entry() callconv(.c) noreturn {
            // A local on this worker's private stack. It must keep its value
            // while the worker is paused.
            var counter: usize = initial;
            const volatile_counter: *volatile usize = &counter;
            std.debug.print("{s}: started, counter = {d}\n", .{ name, volatile_counter.* });

            _ = get_context(&context); // remember where to resume
            if (!resumed) {
                volatile_counter.* += 1;
                std.debug.print("{s}: pausing with counter = {d}\n", .{ name, volatile_counter.* });
                set_context(&main_context);
            }
            std.debug.print("{s}: resumed, counter still = {d}\n", .{ name, volatile_counter.* });
            set_context(&main_context);
        }

        fn resumeWorker() void {
            resumed = true;
            set_context(&context);
        }
    };
}

const PausingFoo = PausingWorker("foo", 4);
const PausingGoo = PausingWorker("goo", 9);

fn pauseAndResume() void {
    var step: usize = 0;
    const volatile_step: *volatile usize = &step;

    // Every worker switches back to this point. `step` says what happens next.
    _ = get_context(&main_context);
    volatile_step.* += 1;
    switch (volatile_step.*) {
        1 => PausingFoo.start(),
        2 => PausingGoo.start(),
        3 => {
            std.debug.print("main: both paused; resuming foo\n", .{});
            PausingFoo.resumeWorker();
        },
        4 => {
            std.debug.print("main: resuming goo\n", .{});
            PausingGoo.resumeWorker();
        },
        else => std.debug.print("main: both finished\n", .{}),
    }
}

pub fn main() void {
    std.debug.print("== Part 1: get_context / set_context ==\n", .{});
    _ = continuation(true);

    std.debug.print("\n== Part 2: foo and goo on their own stacks ==\n", .{});
    fooThenGoo();

    std.debug.print("\n== Part 3: variant: pausing and resuming ==\n", .{});
    pauseAndResume();
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "the continuation program outputs its message exactly twice" {
    try std.testing.expectEqual(@as(usize, 2), continuation(false));
}

test "prepare gives foo and goo separate, correctly aligned stacks" {
    var a: Context = .{};
    var b: Context = .{};
    prepare(&a, &foo_stack, foo);
    prepare(&b, &goo_stack, goo);
    for ([_]Context{ a, b }) |c| {
        try std.testing.expectEqual(@as(usize, 8), @intFromPtr(c.rsp.?) % 16);
    }
    const foo_sp = @intFromPtr(a.rsp.?);
    try std.testing.expect(foo_sp > @intFromPtr(&foo_stack) and foo_sp < @intFromPtr(&foo_stack) + stack_size);
    try std.testing.expectEqual(@intFromPtr(&foo), @intFromPtr(a.rip.?));
}

test "foo and goo really execute on their own stacks, then main resumes" {
    quiet = true;
    defer quiet = false;
    foo_local_address = 0;
    goo_local_address = 0;
    fooThenGoo();
    const foo_base = @intFromPtr(&foo_stack);
    const goo_base = @intFromPtr(&goo_stack);
    try std.testing.expect(foo_local_address >= foo_base and foo_local_address < foo_base + stack_size);
    try std.testing.expect(goo_local_address >= goo_base and goo_local_address < goo_base + stack_size);
}
