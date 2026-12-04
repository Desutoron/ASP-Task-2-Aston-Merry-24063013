//! Task 2 (part 2) and Task 3: a cooperative, first-in first-out fiber scheduler.
//!
//! `Scheduler` is the brief's scheduler class: a double-ended queue of fiber
//! pointers (`fibers_`), the scheduler's own saved context (`context_`), and
//! `spawn`, `do_it` and `fiber_exit`. Task 3 adds `yield`, and `get_data`
//! returns each fiber's data pointer.
//!
//! The free functions at the bottom form the brief's C++-style API
//! (`spawn`, `do_it`, `yield`, `fiber_exit`, `get_data`). Fiber bodies take no
//! arguments, so these functions cannot be handed a scheduler; they reach the
//! global scheduler `s`, or whichever scheduler is running `do_it` right now.

const std = @import("std");
const context = @import("context.zig");
const fiber_mod = @import("fiber.zig");
const Context = context.Context;
pub const Fiber = fiber_mod.Fiber;
pub const Body = fiber_mod.Body;

pub const SpawnError = error{
    OutOfMemory,
    /// The fiber has already been queued or run; a fiber runs only once.
    FiberAlreadySpawned,
};

pub const Scheduler = struct {
    allocator: std.mem.Allocator,
    /// Fibers ready to run, oldest first (the brief's `fibers_`).
    fibers: std.Deque(*Fiber) = .empty,
    /// Where `do_it` is suspended while a fiber runs (the brief's `context_`).
    /// `fiber_exit` and `yield` switch back here.
    context: Context = .{},
    /// The fiber that is running now, or null when no fiber is running.
    current: ?*Fiber = null,
    /// Fibers queued or running but not finished. The queue always has room
    /// for all of them, so `yield` can put the current fiber back without
    /// allocating and therefore can never fail.
    live: usize = 0,

    pub fn init(allocator: std.mem.Allocator) Scheduler {
        return .{ .allocator = allocator };
    }

    /// Free the queue and any scheduler-owned fibers that never finished.
    /// Fibers the caller created stay the caller's to `deinit`.
    pub fn deinit(self: *Scheduler) void {
        std.debug.assert(self.current == null);
        while (self.fibers.popFront()) |fiber| self.retire(fiber);
        self.fibers.deinit(self.allocator);
        self.* = undefined;
    }

    /// Queue a fiber the caller owns (the brief's `spawn(fiber*)`). It must
    /// stay at the same address and outlive `do_it`.
    pub fn spawn(self: *Scheduler, fiber: *Fiber) SpawnError!void {
        if (fiber.state != .created) return error.FiberAlreadySpawned;
        try self.enqueueNew(fiber);
    }

    /// Allocate a fiber for `body` and queue it; the scheduler frees it when it finishes.
    pub fn spawnFn(self: *Scheduler, body: Body, data: ?*anyopaque) error{OutOfMemory}!void {
        const fiber = try self.allocator.create(Fiber);
        errdefer self.allocator.destroy(fiber);
        fiber.* = try Fiber.init(self.allocator, body, data);
        errdefer fiber.deinit(self.allocator);
        fiber.owned_by_scheduler = true;
        try self.enqueueNew(fiber);
    }

    fn enqueueNew(self: *Scheduler, fiber: *Fiber) error{OutOfMemory}!void {
        try self.fibers.ensureTotalCapacity(self.allocator, self.live + 1);
        self.live += 1;
        fiber.state = .ready;
        fiber.return_context = &self.context;
        self.fibers.pushBackAssumeCapacity(fiber);
    }

    /// Run queued fibers in FIFO order until none are left.
    ///
    /// This follows the brief's pseudo-code. There is no `while`: the loop is
    /// formed by `get_context`. Every time a fiber yields, exits or returns, it
    /// switches to `self.context`, so execution continues just after the
    /// `get_context` call as if it had returned again. Nothing changed after
    /// `get_context` is kept in a local variable; everything is read through
    /// `self`, which is in memory, so no `volatile` is needed.
    pub fn do_it(self: *Scheduler) void {
        if (active != null) @panic("do_it cannot be called from inside a fiber");
        active = self;
        defer active = null;

        // "return here to re-enter scheduler / call get_context with context_"
        _ = context.get_context(&self.context);

        // A fiber has just switched back: free it if it has finished.
        if (self.current) |previous| {
            self.current = null;
            if (previous.state == .finished) self.retire(previous);
        }

        // "if fibers_ is not empty: set f by popping from fibers_ ...
        //  set c calling get_context from f; call set_context with c"
        if (self.fibers.popFront()) |fiber| {
            self.current = fiber;
            fiber.state = .running;
            context.set_context(fiber.get_context());
        }
        // The queue is empty, so every fiber has finished.
    }

    /// End the running fiber and switch back to `do_it`. Never returns.
    pub fn fiber_exit(self: *Scheduler) noreturn {
        const fiber = self.current orelse @panic("fiber_exit called outside a fiber");
        fiber.state = .finished;
        // "jump back to the scheduler 'loop' / call set_context with context_"
        context.set_context(&self.context);
    }

    /// Put the running fiber at the back of the queue and let the next one run.
    /// Execution continues after this call when the fiber is next scheduled.
    ///
    /// `swap_context` saves the fiber's position in its own context and loads
    /// the scheduler's in one call. When `do_it` later pops this fiber and calls
    /// `set_context` on its context, the `swap_context` call returns here.
    pub fn yield(self: *Scheduler) void {
        const fiber = self.current orelse @panic("yield called outside a fiber");
        fiber.state = .ready;
        self.fibers.pushBackAssumeCapacity(fiber);
        context.swap_context(&fiber.context, &self.context);
    }

    /// The running fiber's data pointer, or null if it has none or no fiber is running.
    pub fn get_data(self: *const Scheduler) ?*anyopaque {
        const fiber = self.current orelse return null;
        return fiber.data;
    }

    fn retire(self: *Scheduler, fiber: *Fiber) void {
        self.live -= 1;
        if (fiber.owned_by_scheduler) {
            fiber.deinit(self.allocator);
            self.allocator.destroy(fiber);
        }
    }
};

// ---------------------------------------------------------------------------
// The brief's global API
// ---------------------------------------------------------------------------

/// The global scheduler (the brief's `s`). It is global because fiber bodies
/// take no parameters: `yield`, `fiber_exit` and `get_data` must find the
/// scheduler without being passed it. It uses the C allocator because libc is
/// linked and the scheduler lives for the whole program.
pub var s: Scheduler = .init(std.heap.c_allocator);

/// The scheduler whose `do_it` is running, if any. This lets fibers queued
/// on a local `Scheduler` (as in the unit tests) use the same free functions.
var active: ?*Scheduler = null;

fn activeScheduler() *Scheduler {
    return active orelse &s;
}

/// Create a fiber for `function` with optional `data` and queue it. Outside a
/// fiber it is queued on `s` and runs when `do_it()` is called. Inside a fiber
/// it joins the back of the running scheduler's queue.
pub fn spawn(function: Body, data: ?*anyopaque) error{OutOfMemory}!void {
    try activeScheduler().spawnFn(function, data);
}

/// Run every fiber queued on `s`; returns when all have finished.
/// Calling it from inside a fiber panics (the brief leaves this undefined).
pub fn do_it() void {
    s.do_it();
}

/// End the running fiber. Control flow inside a fiber should end with this call.
pub fn fiber_exit() noreturn {
    activeScheduler().fiber_exit();
}

/// Give up the processor; the fiber continues after this call when it is next scheduled.
pub fn yield() void {
    activeScheduler().yield();
}

/// The data pointer given when the running fiber was created, or null.
pub fn get_data() ?*anyopaque {
    return activeScheduler().get_data();
}

// ---------------------------------------------------------------------------
// Typed helpers built with comptime
// ---------------------------------------------------------------------------

/// `get_data` with the cast done for you: `const counter = getData(Counter).?;`
pub fn getData(comptime T: type) ?*T {
    const raw = get_data() orelse return null;
    return @ptrCast(@alignCast(raw));
}

/// Spawn `function` with typed arguments, e.g. `try spawnWith(worker, .{ "A", 3 })`.
///
/// For each function passed in, the compiler generates a `Closure` type
/// holding exactly that function's argument tuple and a no-argument
/// `run` that matches `Body`. The tuple is copied onto the heap, `run` copies
/// it onto the fiber's stack, frees the heap copy, calls `function` and then
/// ends with `fiber_exit()`, as the API requires of every fiber. The compiler
/// checks the arguments against the function's parameter types.
pub fn spawnWith(comptime function: anytype, args: std.meta.ArgsTuple(@TypeOf(function))) error{OutOfMemory}!void {
    const Function = @TypeOf(function);
    if (@typeInfo(Function).@"fn".return_type.? != void) {
        @compileError("spawnWith needs a function returning void, got " ++ @typeName(Function));
    }
    const Args = @TypeOf(args);

    const Closure = struct {
        args: Args,

        fn run() void {
            const scheduler = activeScheduler();
            const closure = getData(@This()).?;
            const arguments = closure.args;
            scheduler.current.?.data = null;
            scheduler.allocator.destroy(closure);
            @call(.auto, function, arguments);
            fiber_exit();
        }
    };

    const scheduler = activeScheduler();
    const closure = try scheduler.allocator.create(Closure);
    errdefer scheduler.allocator.destroy(closure);
    closure.* = .{ .args = args };
    try scheduler.spawnFn(Closure.run, closure);
}

// ---------------------------------------------------------------------------
// Tests. Each test uses its own Scheduler with std.testing.allocator, which
// fails the test if any fiber, stack or queue buffer is leaked.
// ---------------------------------------------------------------------------

const testing = std.testing;

/// Records the order in which fibers do things.
const Trace = struct {
    buffer: [512]u8 = undefined,
    len: usize = 0,

    fn add(self: *Trace, event: u8) void {
        self.buffer[self.len] = event;
        self.len += 1;
    }

    fn slice(self: *const Trace) []const u8 {
        return self.buffer[0..self.len];
    }
};

fn trace() *Trace {
    return getData(Trace).?;
}

fn markA() void {
    trace().add('A');
    fiber_exit();
}
fn markB() void {
    trace().add('B');
    fiber_exit();
}
fn markC() void {
    trace().add('C');
    fiber_exit();
}

test "fibers run to completion in the order they were spawned" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var t = Trace{};
    try sched.spawnFn(markA, &t);
    try sched.spawnFn(markB, &t);
    try sched.spawnFn(markC, &t);
    sched.do_it();
    try testing.expectEqualStrings("ABC", t.slice());
    try testing.expectEqual(@as(usize, 0), sched.live);
}

test "brief Task 2 example: caller-created fibers passed to spawn by address" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var t = Trace{};
    var f2 = try Fiber.init(testing.allocator, markB, &t);
    defer f2.deinit(testing.allocator);
    var f1 = try Fiber.init(testing.allocator, markA, &t);
    defer f1.deinit(testing.allocator);

    try sched.spawn(&f1);
    try sched.spawn(&f2);
    sched.do_it();

    try testing.expectEqualStrings("AB", t.slice());
    try testing.expectEqual(Fiber.State.finished, f1.state);
    try testing.expectEqual(Fiber.State.finished, f2.state);
}

test "spawning the same fiber twice is rejected" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var t = Trace{};
    var f = try Fiber.init(testing.allocator, markA, &t);
    defer f.deinit(testing.allocator);
    try sched.spawn(&f);
    try testing.expectError(error.FiberAlreadySpawned, sched.spawn(&f));
    sched.do_it();
    try testing.expectError(error.FiberAlreadySpawned, sched.spawn(&f));
    try testing.expectEqualStrings("A", t.slice());
}

const Shared = struct { value: i32, seen_by_1: i32 = 0, seen_by_2: i32 = 0 };

fn sharedFirst() void {
    const d = getData(Shared).?;
    d.seen_by_1 = d.value;
    d.value += 1;
    fiber_exit();
}
fn sharedSecond() void {
    const d = getData(Shared).?;
    d.seen_by_2 = d.value;
    fiber_exit();
}

test "brief get_data example: fiber 1 sees 10 and increments, fiber 2 sees 11" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var d = Shared{ .value = 10 };
    try sched.spawnFn(sharedFirst, &d);
    try sched.spawnFn(sharedSecond, &d);
    sched.do_it();
    try testing.expectEqual(@as(i32, 10), d.seen_by_1);
    try testing.expectEqual(@as(i32, 11), d.seen_by_2);
}

var null_data_seen: bool = false;
fn checkNoData() void {
    null_data_seen = get_data() == null;
    fiber_exit();
}

test "get_data is null for a fiber spawned without data and outside any fiber" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    null_data_seen = false;
    try sched.spawnFn(checkNoData, null);
    sched.do_it();
    try testing.expect(null_data_seen);
    try testing.expectEqual(@as(?*anyopaque, null), get_data());
    try testing.expectEqual(@as(?*Trace, null), getData(Trace));
}

fn yieldOnceFirst() void {
    trace().add('b'); // "fiber 1 before"
    yield();
    trace().add('a'); // "fiber 1 after"
    fiber_exit();
}
fn yieldOnceSecond() void {
    trace().add('2'); // "fiber 2"
    fiber_exit();
}

test "brief Task 3 example: yield lets fiber 2 run between fiber 1's halves" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var t = Trace{};
    try sched.spawnFn(yieldOnceFirst, &t);
    try sched.spawnFn(yieldOnceSecond, &t);
    sched.do_it();
    try testing.expectEqualStrings("b2a", t.slice());
}

fn RoundRobin(comptime letter: u8) type {
    return struct {
        fn body() void {
            for (0..3) |_| {
                trace().add(letter);
                yield();
            }
            fiber_exit();
        }
    };
}

test "repeated yields rotate fibers round robin" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var t = Trace{};
    try sched.spawnFn(RoundRobin('x').body, &t);
    try sched.spawnFn(RoundRobin('y').body, &t);
    try sched.spawnFn(RoundRobin('z').body, &t);
    sched.do_it();
    try testing.expectEqualStrings("xyzxyzxyz", t.slice());
}

fn spawnerBody() void {
    const t = trace();
    t.add('S');
    spawn(markC, t) catch @panic("out of memory");
    t.add('s');
    fiber_exit();
}

test "a fiber spawned from inside a fiber joins the back of the queue" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var t = Trace{};
    try sched.spawnFn(spawnerBody, &t);
    try sched.spawnFn(markB, &t);
    sched.do_it();
    // The spawner finishes, B was already queued, then the new fiber C runs.
    try testing.expectEqualStrings("SsBC", t.slice());
}

fn yieldThenSpawn() void {
    const t = trace();
    t.add('1');
    yield();
    spawn(markC, t) catch @panic("out of memory");
    t.add('2');
    yield();
    t.add('3');
    fiber_exit();
}

test "yield and dynamic spawn interleave in FIFO order" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var t = Trace{};
    try sched.spawnFn(yieldThenSpawn, &t);
    try sched.spawnFn(markB, &t);
    sched.do_it();
    // After '2' the queue is [C, this fiber]: C was spawned before the second
    // yield put this fiber back, so C runs before '3'.
    try testing.expectEqualStrings("1B2C3", t.slice());
}

fn returnsWithoutExit() void {
    trace().add('R');
}

test "a body that returns without fiber_exit is treated as finished" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var t = Trace{};
    try sched.spawnFn(returnsWithoutExit, &t);
    try sched.spawnFn(markB, &t);
    sched.do_it();
    try testing.expectEqualStrings("RB", t.slice());
    try testing.expectEqual(@as(usize, 0), sched.live);
}

const StackCheck = struct { on_own_stack: [2]bool = .{ false, false }, addresses: [2]usize = .{ 0, 0 } };
fn StackProbe(comptime index: usize) type {
    return struct {
        fn body() void {
            var marker: u8 = 0;
            const check = getData(StackCheck).?;
            const me = activeScheduler().current.?;
            check.addresses[index] = @intFromPtr(&marker);
            check.on_own_stack[index] = me.ownsAddress(@intFromPtr(&marker));
            yield(); // both fibers are alive at the same time
            fiber_exit();
        }
    };
}

test "each fiber's locals live on its own private stack" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var check = StackCheck{};
    try sched.spawnFn(StackProbe(0).body, &check);
    try sched.spawnFn(StackProbe(1).body, &check);
    sched.do_it();
    try testing.expect(check.on_own_stack[0] and check.on_own_stack[1]);
    try testing.expect(check.addresses[0] != check.addresses[1]);
}

const Sums = struct { results: [2]u64 = .{ 0, 0 } };
fn Accumulator(comptime index: usize, comptime step: u64) type {
    return struct {
        fn body() void {
            // Locals kept across 100 yields. Another fiber runs in between, so
            // this passes only if the context switch preserves registers and stack.
            var total: u64 = 0;
            var i: u64 = 1;
            while (i <= 100) : (i += 1) {
                total += i * step;
                yield();
            }
            getData(Sums).?.results[index] = total;
            fiber_exit();
        }
    };
}

test "local variables survive many interleaved yields" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var sums = Sums{};
    try sched.spawnFn(Accumulator(0, 1).body, &sums);
    try sched.spawnFn(Accumulator(1, 3).body, &sums);
    sched.do_it();
    try testing.expectEqual(@as(u64, 5050), sums.results[0]);
    try testing.expectEqual(@as(u64, 3 * 5050), sums.results[1]);
}

const Counter = struct { turns: usize = 0, finished: usize = 0 };
fn countingBody() void {
    const c = getData(Counter).?;
    for (0..10) |_| {
        c.turns += 1;
        yield();
    }
    c.finished += 1;
    fiber_exit();
}

test "stress: 500 fibers each yielding 10 times, with no leaks" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var c = Counter{};
    for (0..500) |_| try sched.spawnFn(countingBody, &c);
    sched.do_it();
    try testing.expectEqual(@as(usize, 5000), c.turns);
    try testing.expectEqual(@as(usize, 500), c.finished);
    try testing.expectEqual(@as(usize, 0), sched.live);
}

test "an empty scheduler returns at once and can be reused after draining" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    sched.do_it();
    var t = Trace{};
    try sched.spawnFn(markA, &t);
    sched.do_it();
    try sched.spawnFn(markB, &t);
    sched.do_it();
    try testing.expectEqualStrings("AB", t.slice());
}

test "deinit frees fibers that were queued but never run" {
    var sched = Scheduler.init(testing.allocator);
    var t = Trace{};
    try sched.spawnFn(markA, &t);
    try sched.spawnFn(markB, &t);
    sched.deinit(); // std.testing.allocator reports a leak if anything is left
    try testing.expectEqualStrings("", t.slice());
}

fn labelled(t: *Trace, letter: u8, times: usize) void {
    for (0..times) |_| {
        t.add(letter);
        yield();
    }
}

test "spawnWith passes typed arguments and frees its closure" {
    var sched = Scheduler.init(testing.allocator);
    defer sched.deinit();
    var t = Trace{};
    // spawnWith uses the active scheduler, so queue from inside a starter fiber.
    const starter = struct {
        fn body() void {
            const tr = trace();
            spawnWith(labelled, .{ tr, 'p', 2 }) catch @panic("out of memory");
            spawnWith(labelled, .{ tr, 'q', 3 }) catch @panic("out of memory");
            fiber_exit();
        }
    }.body;
    try sched.spawnFn(starter, &t);
    sched.do_it();
    try testing.expectEqualStrings("pqpqq", t.slice());
}

var global_trace = Trace{};
fn globalMark() void {
    getData(Trace).?.add('G');
    fiber_exit();
}

test "the free-function API runs fibers on the global scheduler s" {
    global_trace = .{};
    try spawn(globalMark, &global_trace);
    try spawnWith(labelled, .{ &global_trace, 'w', 1 });
    do_it();
    try testing.expectEqualStrings("Gw", global_trace.slice());
    try testing.expectEqual(@as(usize, 0), s.live);
}
