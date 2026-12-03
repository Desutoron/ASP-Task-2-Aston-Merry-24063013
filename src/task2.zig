//! Task 2: an owning Fiber abstraction with a get_context accessor.
const std = @import("std");
const Context = extern struct { rip: ?*anyopaque = null, rsp: ?*anyopaque = null, rbx: ?*anyopaque = null, rbp: ?*anyopaque = null, r12: ?*anyopaque = null, r13: ?*anyopaque = null, r14: ?*anyopaque = null, r15: ?*anyopaque = null };
extern "c" fn get_context(*Context) callconv(.c) c_int;
const save_execution_context = get_context;
extern "c" fn set_context(*Context) callconv(.c) void;
pub const FiberFn = *const fn (?*anyopaque) void;
pub const Fiber = struct {
    const Self = @This();
    context: Context = .{},
    caller: Context = .{},
    stack: []align(16) u8,
    body: FiberFn,
    argument: ?*anyopaque,
    started: bool = false,
    finished: bool = false,
    resume_pending: bool = false,
    pause_pending: bool = false,
    pub fn init(allocator: std.mem.Allocator, body: FiberFn, argument: ?*anyopaque) !Self {
        const stack = try allocator.alignedAlloc(u8, .@"16", 64 * 1024);
        errdefer allocator.free(stack);
        var self = Self{ .stack = stack, .body = body, .argument = argument };
        const top = (@intFromPtr(stack.ptr) + stack.len) & ~@as(usize, 15);
        // Red zone 128 bytes; push/ret enters trampoline at RSP % 16 == 8.
        self.context.rip = @ptrCast(@constCast(&trampoline));
        self.context.rsp = @ptrFromInt(top - 128 - 8);
        return self;
    }
    /// Access the machine context created for this fiber, as in the outline.
    pub fn get_context(self: *Self) *Context {
        return &self.context;
    }
    pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
        allocator.free(self.stack);
        self.* = undefined;
    }
    /// Run until paused or body returns. Subsequent resumes after completion are no-ops.
    pub fn resumeFiber(self: *Self) void {
        if (self.finished) return;
        _ = save_execution_context(&self.caller);
        if (!self.resume_pending) {
            self.resume_pending = true;
            active = self;
            set_context(self.get_context());
        } else {
            self.resume_pending = false;
        }
    }
    /// Pause current fiber; next resume continues immediately after this call.
    pub fn pause() void {
        const self = active orelse @panic("Fiber.pause called outside a fiber");
        _ = save_execution_context(self.get_context());
        if (!self.pause_pending) {
            self.pause_pending = true;
            set_context(&self.caller);
        } else {
            self.pause_pending = false;
        }
    }
};
var active: ?*Fiber = null;
fn trampoline() callconv(.c) noreturn {
    const self = active orelse @panic("fiber entered without active owner");
    if (!self.started) {
        self.started = true;
        self.body(self.argument);
    }
    self.finished = true;
    set_context(&self.caller);
    unreachable;
}
const Demo = struct { label: []const u8, step: usize = 4 };
fn foo(arg: ?*anyopaque) void {
    const d: *Demo = @ptrCast(@alignCast(arg.?));
    std.debug.print("{s}: foo start ({d})\n", .{ d.label, d.step });
    d.step += 1;
    Fiber.pause();
    std.debug.print("{s}: foo resumed ({d})\n", .{ d.label, d.step });
}
fn goo(arg: ?*anyopaque) void {
    const d: *Demo = @ptrCast(@alignCast(arg.?));
    std.debug.print("{s}: goo start ({d})\n", .{ d.label, d.step });
    d.step += 1;
    Fiber.pause();
    std.debug.print("{s}: goo resumed ({d})\n", .{ d.label, d.step });
}
pub fn main() !void {
    const a = std.heap.page_allocator;
    var fd = Demo{ .label = "foo" };
    var gd = Demo{ .label = "goo" };
    var f = try Fiber.init(a, foo, @ptrCast(&fd));
    defer f.deinit(a);
    var g = try Fiber.init(a, goo, @ptrCast(&gd));
    defer g.deinit(a);
    f.resumeFiber();
    g.resumeFiber();
    f.resumeFiber();
    g.resumeFiber();
    f.resumeFiber();
}
test "Fiber context, arguments, separate stacks, pause-resume and completion" {
    const State = struct { address: usize = 0, count: usize = 0 };
    const body = struct {
        fn run(arg: ?*anyopaque) void {
            const s: *State = @ptrCast(@alignCast(arg.?));
            var marker: u8 = 0;
            s.address = @intFromPtr(&marker);
            s.count += 1;
            Fiber.pause();
            s.count += 1;
        }
    }.run;
    var a = State{};
    var b = State{};
    var fa = try Fiber.init(std.testing.allocator, body, @ptrCast(&a));
    defer fa.deinit(std.testing.allocator);
    var fb = try Fiber.init(std.testing.allocator, body, @ptrCast(&b));
    defer fb.deinit(std.testing.allocator);
    try std.testing.expect(fa.get_context() == &fa.context);
    fa.resumeFiber();
    fb.resumeFiber();
    try std.testing.expectEqual(@as(usize, 1), a.count);
    try std.testing.expectEqual(@as(usize, 1), b.count);
    try std.testing.expect(a.address != b.address);
    try std.testing.expect(!fa.finished);
    fa.resumeFiber();
    fb.resumeFiber();
    try std.testing.expectEqual(@as(usize, 2), a.count);
    try std.testing.expectEqual(@as(usize, 2), b.count);
    try std.testing.expect(fa.finished and fb.finished);
    fa.resumeFiber();
    try std.testing.expectEqual(@as(usize, 2), a.count);
}
