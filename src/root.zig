//! A single-threaded, cooperative fiber scheduler for Linux x86-64.
//!
//! The context layout and register switching are provided by the supplied
//! ct_lib assembly. This module owns each fiber's private stack and schedules
//! ready fibers in FIFO order.
const std = @import("std");

const stack_size = 64 * 1024;

/// Must exactly match the eight pointer-sized fields in ct_lib/context.h.
const Context = extern struct {
    rip: ?*anyopaque = null,
    rsp: ?*anyopaque = null,
    rbx: ?*anyopaque = null,
    rbp: ?*anyopaque = null,
    r12: ?*anyopaque = null,
    r13: ?*anyopaque = null,
    r14: ?*anyopaque = null,
    r15: ?*anyopaque = null,
};

extern "c" fn get_context(context: *Context) callconv(.c) c_int;
extern "c" fn set_context(context: *Context) callconv(.c) void;
extern "c" fn swap_context(out: *Context, in: *Context) callconv(.c) void;

pub const FiberFn = *const fn () void;

const Fiber = struct {
    context: Context = .{},
    stack: []align(16) u8,
    body: FiberFn,
    data: ?*anyopaque,
    finished: bool = false,
};

const Scheduler = struct {
    const Self = @This();

    allocator: std.mem.Allocator = std.heap.page_allocator,
    ready: std.ArrayList(*Fiber) = .empty,
    scheduler_context: Context = .{},
    current: ?*Fiber = null,
    running: bool = false,

    fn enqueue(self: *Self, fiber: *Fiber) void {
        self.ready.append(self.allocator, fiber) catch @panic("fiber queue allocation failed");
    }

    fn create(self: *Self, body: FiberFn, data: ?*anyopaque) *Fiber {
        const fiber = self.allocator.create(Fiber) catch @panic("fiber allocation failed");
        errdefer self.allocator.destroy(fiber);
        const stack = self.allocator.alignedAlloc(u8, .@"16", stack_size) catch @panic("fiber stack allocation failed");
        errdefer self.allocator.free(stack);
        fiber.* = .{ .stack = stack, .body = body, .data = data };

        // The assembly's ret enters the trampoline with RSP unchanged from
        // this saved value. Reserve the 128-byte red zone; SysV requires
        // RSP % 16 == 8 at function entry.
        const top = @intFromPtr(stack.ptr) + stack.len;
        const entry_sp = (top & ~@as(usize, 15)) - 128 - 8;
        fiber.context.rip = @ptrCast(@constCast(&fiberTrampoline));
        fiber.context.rsp = @ptrFromInt(entry_sp);
        return fiber;
    }

    fn destroy(self: *Self, fiber: *Fiber) void {
        self.allocator.free(fiber.stack);
        self.allocator.destroy(fiber);
    }

    fn run(self: *Self) void {
        if (self.running) @panic("scheduler cannot be run recursively from a fiber");
        self.running = true;
        defer self.running = false;

        while (self.ready.items.len != 0) {
            const fiber = self.ready.orderedRemove(0);
            self.current = fiber;
            swap_context(&self.scheduler_context, &fiber.context);
            self.current = null;
            if (fiber.finished) self.destroy(fiber);
        }
    }
};

var scheduler = Scheduler{};

/// Entry point for new fibers. R12 is a callee-saved register populated in the
/// initial context, so it carries the fiber pointer without a shared global.
fn fiberTrampoline() callconv(.c) noreturn {
    // current is set immediately before the scheduler switches to a fiber. It
    // remains stable until this fiber yields/exits back to the scheduler.
    const fiber = scheduler.current orelse @panic("fiber entered without scheduler ownership");
    fiber.body();
    // The documented contract requires explicit fiber_exit. Do not return on a
    // fiber's private stack, which has no caller return address.
    @panic("fiber body returned without calling fiber_exit");
}

/// Queue a fiber for execution. Calling this inside a fiber adds work to the
/// same scheduler; it does not recursively start a second scheduling loop.
pub fn spawn(body: FiberFn, data: ?*anyopaque) void {
    scheduler.enqueue(scheduler.create(body, data));
}

/// Run all queued fibers until the FIFO queue is empty.
pub fn do_it() void {
    scheduler.run();
}

/// Finish the current fiber and transfer control to the scheduler.
pub fn fiber_exit() noreturn {
    const fiber = scheduler.current orelse @panic("fiber_exit called outside a fiber");
    fiber.finished = true;
    swap_context(&fiber.context, &scheduler.scheduler_context);
    unreachable;
}

/// Requeue the current fiber at the tail and resume another ready fiber.
pub fn yield() void {
    const fiber = scheduler.current orelse @panic("yield called outside a fiber");
    scheduler.enqueue(fiber);
    swap_context(&fiber.context, &scheduler.scheduler_context);
}

/// Return the data pointer passed to spawn for the running fiber, or null.
pub fn get_data() ?*anyopaque {
    return if (scheduler.current) |fiber| fiber.data else null;
}

// ---------------------------------------------------------------------------
// Tests: unit tests assert observable behavior, not merely console output.
// ---------------------------------------------------------------------------

test "context save and restore resumes after get_context" {
    var saved: Context = .{};
    var value: usize = 0;
    const volatile_value: *volatile usize = &value;
    _ = get_context(&saved);
    if (volatile_value.* == 0) {
        volatile_value.* = 1;
        set_context(&saved);
    }
    try std.testing.expectEqual(@as(usize, 1), volatile_value.*);
}

const TestState = struct {
    events: [32]u8 = undefined,
    len: usize = 0,
    shared: usize = 0,
    stack_addresses: [2]usize = .{ 0, 0 },

    fn record(self: *TestState, event: u8) void {
        self.events[self.len] = event;
        self.len += 1;
    }
};

fn state() *TestState {
    return @ptrCast(@alignCast(get_data().?));
}

fn fifoA() void {
    state().record('A');
    fiber_exit();
}
fn fifoB() void {
    state().record('B');
    fiber_exit();
}
fn fifoC() void {
    state().record('C');
    fiber_exit();
}
fn stackA() void {
    var marker: u8 = 0;
    const s = state();
    s.stack_addresses[0] = @intFromPtr(&marker);
    yield();
    fiber_exit();
}
fn stackB() void {
    var marker: u8 = 0;
    const s = state();
    s.stack_addresses[1] = @intFromPtr(&marker);
    yield();
    fiber_exit();
}
fn dynamicallySpawned() void {
    state().record('D');
    fiber_exit();
}
fn dynamicSpawner() void {
    state().record('S');
    spawn(dynamicallySpawned, get_data());
    fiber_exit();
}
fn noData() void {
    if (get_data() != null) @panic("expected null fiber data");
    fiber_exit();
}
fn sharedWriter() void {
    const s = state();
    s.record('W');
    s.shared += 1;
    fiber_exit();
}
fn sharedReader() void {
    const s = state();
    if (s.shared != 1) @panic("shared update missing");
    s.record('R');
    fiber_exit();
}
fn yieldingA() void {
    const s = state();
    s.record('a');
    yield();
    s.record('c');
    fiber_exit();
}
fn yieldingB() void {
    const s = state();
    s.record('b');
    yield();
    s.record('d');
    fiber_exit();
}

test "private stacks, FIFO execution and shared data" {
    var s = TestState{};
    spawn(fifoA, @ptrCast(&s));
    spawn(fifoB, @ptrCast(&s));
    spawn(fifoC, @ptrCast(&s));
    do_it();
    try std.testing.expectEqualSlices(u8, "ABC", s.events[0..s.len]);

    // Each fiber's local variable must reside on its own allocated stack.
    spawn(stackA, @ptrCast(&s));
    spawn(stackB, @ptrCast(&s));
    do_it();
    try std.testing.expect(s.stack_addresses[0] != s.stack_addresses[1]);

    spawn(sharedWriter, @ptrCast(&s));
    spawn(sharedReader, @ptrCast(&s));
    do_it();
    try std.testing.expectEqualSlices(u8, "ABCWR", s.events[0..s.len]);
}

test "a running fiber can spawn work onto the scheduler queue" {
    var s = TestState{};
    spawn(dynamicSpawner, @ptrCast(&s));
    do_it();
    try std.testing.expectEqualSlices(u8, "SD", s.events[0..s.len]);
}

test "yield requeues exactly once and resumes after yield" {
    var s = TestState{};
    spawn(yieldingA, @ptrCast(&s));
    spawn(yieldingB, @ptrCast(&s));
    do_it();
    try std.testing.expectEqualSlices(u8, "abcd", s.events[0..s.len]);
}

test "null task data and scheduler reuse after draining" {
    spawn(noData, null);
    do_it();
    var s = TestState{};
    spawn(fifoA, @ptrCast(&s));
    do_it();
    try std.testing.expectEqualSlices(u8, "A", s.events[0..s.len]);
}

comptime {
    if (@sizeOf(Context) != 8 * @sizeOf(usize)) @compileError("Context ABI layout mismatch");
}

const DemoState = struct { value: usize = 10 };
fn demoFirst() void {
    const shared: *DemoState = @ptrCast(@alignCast(get_data().?));
    std.debug.print("fiber A before: {d}\n", .{shared.value});
    shared.value += 1;
    yield();
    std.debug.print("fiber A after: {d}\n", .{shared.value});
    fiber_exit();
}
fn demoSecond() void {
    const shared: *DemoState = @ptrCast(@alignCast(get_data().?));
    std.debug.print("fiber B sees: {d}\n", .{shared.value});
    shared.value += 1;
    fiber_exit();
}

/// Small runnable example combining shared data and cooperative yielding.
pub fn demo() void {
    var shared = DemoState{};
    spawn(demoFirst, @ptrCast(&shared));
    spawn(demoSecond, @ptrCast(&shared));
    do_it();
}
