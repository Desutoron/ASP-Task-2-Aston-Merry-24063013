//! Task 2 demonstrations.
//!
//! Part 1: the foo example reworked to use the Fiber class
//!         (create a fiber, get its context, set_context to it).
//! Part 2: the scheduler example: fibers created by the caller, passed to
//!         s.spawn by address, run in order by s.do_it.
//! Part 3: get_data: two fibers share an integer through their data pointer.
//!
//! Run with `zig build task2`.

const std = @import("std");
const fibers = @import("fibers");
const Fiber = fibers.Fiber;
const Context = fibers.Context;

// ---------------------------------------------------------------------------
// Part 1: foo as a Fiber
// ---------------------------------------------------------------------------

var main_context: Context = .{};

fn foo() void {
    std.debug.print("you called foo\n", .{});
    // Return to main, which saved its position with get_context.
    fibers.context.set_context(&main_context);
}

fn fiberClassExample(allocator: std.mem.Allocator) !void {
    var f = try Fiber.init(allocator, foo, null);
    defer f.deinit(allocator);

    var started: bool = false;
    const volatile_started: *volatile bool = &started;

    _ = fibers.context.get_context(&main_context);
    if (!volatile_started.*) {
        volatile_started.* = true;
        const c = f.get_context(); // "set c calling method get_context from f"
        fibers.context.set_context(c); // "call set_context with c"
    }
    std.debug.print("main: foo ran on its own stack and control came back\n", .{});
}

// ---------------------------------------------------------------------------
// Part 2: the brief's scheduler example
// ---------------------------------------------------------------------------

fn func1() void {
    std.debug.print("fiber 1\n", .{});
    fibers.fiber_exit();
}

fn func2() void {
    std.debug.print("fiber 2\n", .{});
    fibers.fiber_exit();
}

fn schedulerExample(allocator: std.mem.Allocator) !void {
    var f2 = try Fiber.init(allocator, func2, null);
    defer f2.deinit(allocator);
    var f1 = try Fiber.init(allocator, func1, null);
    defer f1.deinit(allocator);

    try fibers.s.spawn(&f1);
    try fibers.s.spawn(&f2);
    fibers.s.do_it();
}

// ---------------------------------------------------------------------------
// Part 3: the brief's get_data example
// ---------------------------------------------------------------------------

fn dataFunc1() void {
    std.debug.print("fiber 1\n", .{});
    const dp: *i32 = @ptrCast(@alignCast(fibers.get_data().?));
    std.debug.print("fiber 1: {d}\n", .{dp.*});
    dp.* += 1;
    fibers.fiber_exit();
}

fn dataFunc2() void {
    const dp: *i32 = @ptrCast(@alignCast(fibers.get_data().?));
    std.debug.print("fiber 2: {d}\n", .{dp.*});
    fibers.fiber_exit();
}

fn getDataExample(allocator: std.mem.Allocator) !void {
    var d: i32 = 10;
    const dp = &d;
    var f2 = try Fiber.init(allocator, dataFunc2, dp);
    defer f2.deinit(allocator);
    var f1 = try Fiber.init(allocator, dataFunc1, dp);
    defer f1.deinit(allocator);

    try fibers.s.spawn(&f1);
    try fibers.s.spawn(&f2);
    fibers.s.do_it();
}

pub fn main() !void {
    const allocator = std.heap.c_allocator;

    std.debug.print("== Part 1: the Fiber class ==\n", .{});
    try fiberClassExample(allocator);

    std.debug.print("\n== Part 2: scheduler, spawn and do_it ==\n", .{});
    try schedulerExample(allocator);

    std.debug.print("\n== Part 3: get_data ==\n", .{});
    try getDataExample(allocator);
}
