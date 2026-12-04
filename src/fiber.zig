//! Task 2 (part 1): the `Fiber` "class".
//!
//! A fiber is a function body plus everything needed to run it on its own
//! stack: a private stack allocation and a saved `Context`. This follows the
//! brief's UML (`context_`, `stack_bottom_`, `stack_top`, a constructor, a
//! destructor and `get_context`), translated to Zig as `init`, `deinit`,
//! `stackBottom`, `stackTop` and `get_context`.

const std = @import("std");
const context = @import("context.zig");
const Context = context.Context;

/// Stack size given to every fiber. 64 KiB leaves headroom for
/// `std.debug.print` and Debug-mode stack frames.
pub const stack_size = 64 * 1024;

/// A fiber's body. As in the brief's API it takes no arguments; a fiber
/// reaches its data through `get_data()`.
pub const Body = *const fn () void;

pub const Fiber = struct {
    /// Saved registers. Before the first run: rip = `entryTrampoline`,
    /// rsp = top of the private stack, and r12 = this fiber (set by `get_context`).
    context: Context,
    /// The whole stack allocation. `stack.ptr` is the bottom (lowest address).
    stack: []align(16) u8,
    body: Body,
    /// Pointer given at creation, returned by `get_data()`; may be null.
    data: ?*anyopaque,
    /// Where control goes if `body` returns normally. The scheduler points this
    /// at its own context; a standalone user sets it before switching in.
    return_context: ?*Context = null,
    state: State = .created,
    /// Set by the fiber itself when it starts; after that r12 belongs to the fiber.
    started: bool = false,
    /// True for fibers the scheduler allocated in `spawn(function, data)` and
    /// must therefore free when they finish.
    owned_by_scheduler: bool = false,

    pub const State = enum {
        /// Initialised, never queued or run.
        created,
        /// Waiting in a scheduler queue (new, or after `yield`).
        ready,
        /// Currently executing.
        running,
        /// Body returned or called `fiber_exit`; must not be resumed.
        finished,
    };

    /// Allocate a private stack and prepare a context that starts `body` on it.
    pub fn init(allocator: std.mem.Allocator, body: Body, data: ?*anyopaque) error{OutOfMemory}!Fiber {
        const stack = try allocator.alignedAlloc(u8, .@"16", stack_size);
        const sp = context.entryStackPointer(stack);
        // The slot at RSP is where a return address would be. Make it 0 so
        // debuggers and stack traces stop here instead of reading garbage.
        @as(*usize, @ptrFromInt(sp)).* = 0;
        return .{
            .context = .{
                .rip = @ptrCast(@constCast(&entryTrampoline)),
                .rsp = @ptrFromInt(sp),
            },
            .stack = stack,
            .body = body,
            .data = data,
        };
    }

    /// Free the stack (the brief's `~fiber`). The fiber must not be running.
    pub fn deinit(self: *Fiber, allocator: std.mem.Allocator) void {
        std.debug.assert(self.state != .running);
        allocator.free(self.stack);
        self.* = undefined;
    }

    /// Return the context to pass to `set_context`/`swap_context` to run this fiber.
    ///
    /// `init` returns the Fiber by value, so its final address is only known
    /// once the caller has stored it. Before the first run this method writes
    /// that address into r12, which the assembly loads and `entryTrampoline`
    /// hands to `fiberMain`. A Fiber must therefore not be moved after it has
    /// been started or queued.
    pub fn get_context(self: *Fiber) *Context {
        if (!self.started) self.context.r12 = @ptrCast(self);
        return &self.context;
    }

    /// Lowest address of the private stack (the brief's `stack_bottom_`).
    pub fn stackBottom(self: *const Fiber) usize {
        return @intFromPtr(self.stack.ptr);
    }

    /// One past the highest address of the private stack (the brief's `stack_top`).
    pub fn stackTop(self: *const Fiber) usize {
        return @intFromPtr(self.stack.ptr) + self.stack.len;
    }

    /// True if `address` lies on this fiber's private stack.
    pub fn ownsAddress(self: *const Fiber, address: usize) bool {
        return address >= self.stackBottom() and address < self.stackTop();
    }
};

/// First code a new fiber runs. `set_context` cannot pass arguments, so the
/// fiber pointer travels in r12, a callee-saved register that the assembly
/// restores from the context. This naked function (no prologue, so nothing
/// can overwrite r12 first) moves it into rdi, the first argument register,
/// and jumps to `fiberMain`. Using `jmp` rather than `call` leaves RSP
/// unchanged, so `fiberMain` still sees the correct entry alignment.
fn entryTrampoline() callconv(.naked) noreturn {
    asm volatile (
        \\ movq %%r12, %%rdi
        \\ jmp %[fiberMain:P]
        :
        : [fiberMain] "X" (&fiberMain),
    );
}

fn fiberMain(self: *Fiber) callconv(.c) noreturn {
    self.started = true;
    self.body();
    // The body returned instead of calling fiber_exit(). A plain `ret` would
    // crash because this stack has no return address, so the brief calls this
    // undefined. Here it is defined: mark the fiber finished and switch away.
    self.state = .finished;
    const target = self.return_context orelse @panic("fiber body returned with no return_context");
    context.set_context(target);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "init prepares an aligned entry stack inside the fiber's own allocation" {
    const noop = struct {
        fn body() void {}
    }.body;
    var fiber = try Fiber.init(std.testing.allocator, noop, null);
    defer fiber.deinit(std.testing.allocator);

    const sp = @intFromPtr(fiber.context.rsp.?);
    try std.testing.expectEqual(@as(usize, 8), sp % 16);
    try std.testing.expect(fiber.ownsAddress(sp));
    try std.testing.expect(fiber.stackTop() - sp >= context.red_zone_size + 8);
    try std.testing.expectEqual(@intFromPtr(&entryTrampoline), @intFromPtr(fiber.context.rip.?));
    try std.testing.expectEqual(Fiber.State.created, fiber.state);
    try std.testing.expectEqual(stack_size, fiber.stackTop() - fiber.stackBottom());
}

test "get_context returns the fiber's own context and records its address in r12" {
    const noop = struct {
        fn body() void {}
    }.body;
    var fiber = try Fiber.init(std.testing.allocator, noop, null);
    defer fiber.deinit(std.testing.allocator);

    const c = fiber.get_context();
    try std.testing.expect(c == &fiber.context);
    try std.testing.expectEqual(@intFromPtr(&fiber), @intFromPtr(c.r12.?));
}

const Probe = struct {
    var fiber: *Fiber = undefined;
    var local_address: usize = 0;
    var seen_data: ?*anyopaque = null;

    fn body() void {
        var marker: u8 = 0;
        local_address = @intFromPtr(&marker);
        seen_data = fiber.data;
        // Returning normally: fiberMain must switch to return_context.
    }
};

test "a standalone fiber runs on its own stack and a normal return is caught" {
    var value: u32 = 7;
    var fiber = try Fiber.init(std.testing.allocator, Probe.body, @ptrCast(&value));
    defer fiber.deinit(std.testing.allocator);
    Probe.fiber = &fiber;

    var caller: Context = .{};
    fiber.return_context = &caller;
    context.swap_context(&caller, fiber.get_context());

    try std.testing.expect(fiber.started);
    try std.testing.expectEqual(Fiber.State.finished, fiber.state);
    try std.testing.expect(fiber.ownsAddress(Probe.local_address));
    try std.testing.expectEqual(@as(?*anyopaque, @ptrCast(&value)), Probe.seen_data);
}

test "two fibers get separate, non-overlapping stacks" {
    const noop = struct {
        fn body() void {}
    }.body;
    var a = try Fiber.init(std.testing.allocator, noop, null);
    defer a.deinit(std.testing.allocator);
    var b = try Fiber.init(std.testing.allocator, noop, null);
    defer b.deinit(std.testing.allocator);
    try std.testing.expect(a.stackTop() <= b.stackBottom() or b.stackTop() <= a.stackBottom());
}
