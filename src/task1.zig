//! Direct context continuation plus two fibers on distinct stacks (Task 1).
const std = @import("std");
const Context = extern struct { rip: ?*anyopaque = null, rsp: ?*anyopaque = null, rbx: ?*anyopaque = null, rbp: ?*anyopaque = null, r12: ?*anyopaque = null, r13: ?*anyopaque = null, r14: ?*anyopaque = null, r15: ?*anyopaque = null };
extern "c" fn get_context(*Context) callconv(.c) c_int;
extern "c" fn set_context(*Context) callconv(.c) void;
var main_context: Context = .{};
var foo_context: Context = .{};
var goo_context: Context = .{};
var foo_stack: [64 * 1024]u8 align(16) = undefined;
var goo_stack: [64 * 1024]u8 align(16) = undefined;
var main_phase: usize = 0;
var foo_phase: usize = 0;
var goo_phase: usize = 0;

fn setup(context: *Context, stack: []align(16) u8, entry: *const fn () callconv(.c) noreturn) void {
    const top = (@intFromPtr(stack.ptr) + stack.len) & ~@as(usize, 15);
    // Reserve the SysV 128-byte red zone; set_context push/ret then enters
    // the C-convention trampoline at RSP % 16 == 8 as required by the ABI.
    context.rip = @ptrCast(@constCast(entry));
    context.rsp = @ptrFromInt(top - 128 - 8);
}
fn foo() callconv(.c) noreturn {
    var Foo: usize = 4;
    const stable: *volatile usize = &Foo;
    std.debug.print("you called foo\nFoo {d}\n", .{stable.*});
    _ = get_context(&foo_context);
    if (foo_phase == 0) {
        foo_phase = 1;
        std.debug.print("foo pauses with Foo {d}\n", .{stable.*});
        set_context(&main_context);
    }
    std.debug.print("foo resumes with Foo {d}\n", .{stable.*});
    set_context(&main_context);
    unreachable;
}
fn goo() callconv(.c) noreturn {
    var Goo: usize = 9;
    const stable: *volatile usize = &Goo;
    std.debug.print("you called goo\nGoo {d}\n", .{stable.*});
    _ = get_context(&goo_context);
    if (goo_phase == 0) {
        goo_phase = 1;
        std.debug.print("goo pauses with Goo {d}\n", .{stable.*});
        set_context(&main_context);
    }
    std.debug.print("goo resumes with Goo {d}\n", .{stable.*});
    set_context(&main_context);
    unreachable;
}
pub fn main() void {
    _ = get_context(&main_context);
    switch (main_phase) {
        0 => {
            main_phase = 1;
            setup(&foo_context, &foo_stack, foo);
            set_context(&foo_context);
        },
        1 => {
            main_phase = 2;
            std.debug.print("main resumed; start goo on its own stack\n", .{});
            setup(&goo_context, &goo_stack, goo);
            set_context(&goo_context);
        },
        2 => {
            main_phase = 3;
            std.debug.print("main resumed; resume foo\n", .{});
            set_context(&foo_context);
        },
        3 => {
            main_phase = 4;
            std.debug.print("foo completed; main resumed; resume goo\n", .{});
            set_context(&goo_context);
        },
        4 => std.debug.print("goo completed; main resumed\n", .{}),
        else => unreachable,
    }
}
test "Task 1 context round trip and separately configured foo/goo stacks" {
    var a: [64 * 1024]u8 align(16) = undefined;
    var b: [64 * 1024]u8 align(16) = undefined;
    var ca: Context = .{};
    var cb: Context = .{};
    setup(&ca, &a, foo);
    setup(&cb, &b, goo);
    try std.testing.expect(ca.rsp.? != cb.rsp.?);
    try std.testing.expectEqual(@as(usize, 8), @intFromPtr(ca.rsp.?) % 16);
    try std.testing.expectEqual(@as(usize, 8), @intFromPtr(cb.rsp.?) % 16);
    var saved: Context = .{};
    var x: usize = 0;
    const volatile_x: *volatile usize = &x;
    _ = get_context(&saved);
    if (volatile_x.* == 0) {
        volatile_x.* = 1;
        set_context(&saved);
    }
    try std.testing.expectEqual(@as(usize, 1), volatile_x.*);
}
