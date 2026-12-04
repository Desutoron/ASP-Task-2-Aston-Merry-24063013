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
const out = @import("demo_output.zig");
const Fiber = fibers.Fiber;
const Context = fibers.Context;

// ---------------------------------------------------------------------------
// Part 1: foo as a Fiber
// ---------------------------------------------------------------------------

var main_context: Context = .{};

fn foo() void {
    out.print("you called foo\n", .{});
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
    out.print("main: foo ran on its own stack and control came back\n", .{});
}

// ---------------------------------------------------------------------------
// Part 2: the brief's scheduler example
// ---------------------------------------------------------------------------

fn func1() void {
    out.print("fiber 1\n", .{});
    fibers.fiber_exit();
}

fn func2() void {
    out.print("fiber 2\n", .{});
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
    out.print("fiber 1\n", .{});
    const dp: *i32 = @ptrCast(@alignCast(fibers.get_data().?));
    out.print("fiber 1: {d}\n", .{dp.*});
    dp.* += 1;
    fibers.fiber_exit();
}

fn dataFunc2() void {
    const dp: *i32 = @ptrCast(@alignCast(fibers.get_data().?));
    out.print("fiber 2: {d}\n", .{dp.*});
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

    out.print("== Part 1: the Fiber class ==\n", .{});
    try fiberClassExample(allocator);

    out.print("\n== Part 2: scheduler, spawn and do_it ==\n", .{});
    try schedulerExample(allocator);

    out.print("\n== Part 3: get_data ==\n", .{});
    try getDataExample(allocator);
}

// ---------------------------------------------------------------------------
// Tests: each demonstration must print exactly the brief's expected output.
// std.testing.allocator also checks that every Fiber's stack is freed.
// ---------------------------------------------------------------------------

const testing = std.testing;

test "Fiber class: foo runs on its own stack and control comes back to main" {
    var buffer: [256]u8 = undefined;
    const text = try out.capture(&buffer, fiberClassExample, .{testing.allocator});
    try testing.expectEqualStrings(
        \\you called foo
        \\main: foo ran on its own stack and control came back
        \\
    , text);
}

test "brief scheduler example prints fiber 1 then fiber 2" {
    var buffer: [256]u8 = undefined;
    const text = try out.capture(&buffer, schedulerExample, .{testing.allocator});
    try testing.expectEqualStrings("fiber 1\nfiber 2\n", text);
}

test "brief get_data example prints fiber 1: 10 then fiber 2: 11" {
    var buffer: [256]u8 = undefined;
    const text = try out.capture(&buffer, getDataExample, .{testing.allocator});
    try testing.expectEqualStrings("fiber 1\nfiber 1: 10\nfiber 2: 11\n", text);
}
