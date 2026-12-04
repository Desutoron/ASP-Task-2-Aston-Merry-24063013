# A Fiber Scheduler in Zig

A small Zig library for **cooperative fibers** (user-space threads) on Linux x86-64. All fibers run on one OS thread; no POSIX or other runtime threads are used. Each fiber has its own stack, and fibers hand control to one another with `yield`. A first-in, first-out (FIFO) scheduler runs them in turn.

| Task | What it adds | Code | Demo |
|---|---|---|---|
| **Task 1** | `get_context`/`set_context`, functions on their own stacks, System V stack alignment | [`src/task1_continuation.zig`](src/task1_continuation.zig), [`src/task1_stacks.zig`](src/task1_stacks.zig), [`src/context.zig`](src/context.zig) | `zig build task1` |
| **Task 2** | `Fiber` class, `Scheduler` class with `spawn`/`do_it`/`fiber_exit`, global `s`, `get_data` | [`src/fiber.zig`](src/fiber.zig), [`src/scheduler.zig`](src/scheduler.zig), [`src/task2.zig`](src/task2.zig) | `zig build task2` |
| **Task 3** | `yield`, sharing data between fibers that yield | [`src/scheduler.zig`](src/scheduler.zig), [`src/task3.zig`](src/task3.zig) | `zig build task3` |

**Author:** Aston Merry (student ID 24063013). Individual submission (a group of one), with no partner.

**Use of AI:** In line with the assessment brief's guidance on AI, Claude (Anthropic, 2026) was used to review this project against the brief and to help with code.

---

## Contents

1. [Quick start](#quick-start)
2. [Repository layout](#repository-layout)
3. [Using the library](#using-the-library)
4. [Task 1: contexts and stacks](#task-1-contexts-and-stacks)
5. [Task 2: the Fiber and Scheduler classes](#task-2-the-fiber-and-scheduler-classes)
6. [Task 3: yield](#task-3-yield)
7. [Design decisions and differences from the brief](#design-decisions-and-differences-from-the-brief)
8. [Testing and reflection on the results](#testing-and-reflection-on-the-results)
9. [Limitations and future work](#limitations-and-future-work)
10. [References](#references)

---

## Quick start

Developed and tested on **csctcloud.uwe.ac.uk** with the Zig installed there, **0.18.0-dev.738+ae9a8acc7**.

```sh
git clone https://github.com/Desutoron/ASP-Task-2-Aston-Merry-24063013.git
cd ASP-Task-2-Aston-Merry-24063013

zig build test                          # all unit tests (Debug)
zig build test -Doptimize=ReleaseFast   # the same tests, fully optimised

zig build task1                         # both Task 1 programs, in order
zig build task1-continuation            #   Task 1, first program only
zig build task1-stacks                  #   Task 1, second program only
zig build task2                         # Task 2 demonstration
zig build task3                         # Task 3 demonstration (also: zig build run)

zig build                               # install libfibers.a and the demo programs into zig-out/
zig build docs                          # HTML API documentation in zig-out/docs/
```

**The supplied context library.** `ct_lib/context.s` and `ct_lib/context.h` are byte-identical copies of the supplied files. By default the build assembles `context.s` into the library, so the project builds on any x86-64 Linux machine without an absolute path. The brief gives the prebuilt library as `/opt/asp/lib/libcontext.a`; on csctcloud it is actually at `/opt/asp/libcontext.a`. To link that prebuilt archive instead, run:

```sh
zig build test -Dcontext-lib=/opt/asp/libcontext.a
```

## Repository layout

```text
ASP-Task-2-Aston-Merry-24063013/
├── build.zig            build script: library, demo executables, tests, docs
├── build.zig.zon        package manifest
├── ct_lib/
│   ├── context.h        supplied C interface (B. R. Gaster)
│   └── context.s        supplied x86-64 assembly: get_context, set_context, swap_context
├── src/
│   ├── root.zig         library entry point ("fibers" module); re-exports the API
│   ├── context.zig      Zig bindings for context.s, stack-pointer setup (Task 1)
│   ├── fiber.zig        the Fiber class (Task 2)
│   ├── scheduler.zig    the Scheduler class, global API, yield, typed helpers (Tasks 2 and 3)
│   ├── task1_continuation.zig  Task 1, first program ("a message" twice) and tests
│   ├── task1_stacks.zig        Task 1, second program (foo/goo stacks) and tests
│   ├── task2.zig        Task 2 demonstrations and tests
│   ├── task3.zig        Task 3 demonstrations and tests
│   └── demo_output.zig  lets tests capture a demonstration's printed output
└── screenshots/         terminal screenshots of each demonstration and the tests
```

## Using the library

The brief gives its API in C++. In Zig it becomes:

| Brief (C++) | This library (Zig) |
|---|---|
| `void spawn(void (*function)(), void *data = nullptr)` | `fn spawn(function: Body, data: ?*anyopaque) !void` |
| `void do_it()` | `fn do_it() void` |
| `void yield()` | `fn yield() void` |
| `void fiber_exit()` | `fn fiber_exit() noreturn` |
| `void *get_data()` | `fn get_data() ?*anyopaque` |
| `fiber f{func}` / `s.spawn(&f)` | `var f = try Fiber.init(allocator, func, data);` / `try fibers.s.spawn(&f);` |
| (extra) | `fn getData(comptime T: type) ?*T`: typed `get_data` |
| (extra) | `fn spawnWith(comptime function, args) !void`: spawn with typed arguments |

Zig has no default arguments, so a fiber without data is spawned with `spawn(f, null)`. `spawn` can fail to allocate, so it returns an error union and is called with `try`.

```zig
const std = @import("std");
const fibers = @import("fibers");

const Counter = struct { value: u32 = 0 };

fn worker() void {
    const counter = fibers.getData(Counter).?;   // typed get_data
    counter.value += 1;
    fibers.yield();                               // let the other fibers run
    counter.value += 1;
    fibers.fiber_exit();
}

pub fn main() !void {
    var counter = Counter{};
    try fibers.spawn(worker, &counter);
    try fibers.spawn(worker, &counter);
    fibers.do_it();                               // returns when both have finished
    std.debug.print("{d}\n", .{counter.value});   // 4
}
```

---

## Task 1: contexts and stacks

As the brief asks, Task 1 is two programs in two files. `zig build task1` runs both, one after the other.

### Part 1: `get_context` / `set_context` ([`src/task1_continuation.zig`](src/task1_continuation.zig))

`get_context(&c)` saves the instruction pointer, stack pointer and the six callee-saved registers (rbx, rbp, r12 to r15). `set_context(&c)` restores them, so execution continues as if `get_context` had **returned a second time**. `continuation` is the brief's program, line for line:

```zig
var x: usize = 0;                       // 1 set x to 0
const volatile_x: *volatile usize = &x;
var c: Context = .{};

_ = get_context(&c);                    // 2 set c to get_context
out.print("a message\n", .{});          // 3 output "a message"
if (volatile_x.* == 0) {                // 4 if x == 0:
    volatile_x.* += 1;                  // 5   set x to x PLUS 1
    set_context(&c);                    // 6   call set_context with c
}
```

**Why `volatile`?** `set_context` restores registers to the values they had when `get_context` ran. If the optimiser kept `x` in a callee-saved register, the second pass would see the restored value `0` and loop forever. Reading `x` through a `*volatile` pointer forces every access to go to memory, which `set_context` does not roll back. A unit test captures the program's output and checks that it is exactly `a message` twice, in every build mode.

### Part 2: foo and goo on their own stacks ([`src/task1_stacks.zig`](src/task1_stacks.zig))

The brief asks for this program "in a new file". A function started with `set_context` runs on a stack we provide. The stack pointer has to be set up as the System V ABI requires ([`entryStackPointer`](src/context.zig)):

```zig
pub fn entryStackPointer(stack: []u8) usize {
    const top = @intFromPtr(stack.ptr) + stack.len;   // stacks grow downwards
    const aligned = top & ~@as(usize, 15);            // sp AND -16
    return aligned - red_zone_size - 8;               // sp MINUS 128, then 8 more
}
```

```text
 high addresses
 stack top ─────────────► ┌───────────────────────────────┐
                          │ 0–15 bytes so the next line is │  round down: sp AND -16
                          │ 16-byte aligned                │
                          ├───────────────────────────────┤  (16-byte aligned)
                          │ 128-byte red zone              │  sp MINUS 128
                          ├───────────────────────────────┤
                          │ 8-byte "return address" slot   │  set to 0 by Fiber.init
 context.rsp ───────────► ├───────────────────────────────┤  rsp % 16 == 8
                          │ the function's frames grow ↓   │
                          │              ...               │
 stack bottom ──────────► └───────────────────────────────┘
 low addresses
```

**Why the extra 8 bytes?** A normal `call` pushes an 8-byte return address, so on entry to any function the ABI guarantees `(rsp + 8) % 16 == 0`. The assembly enters the function with `push rip; ret`, which leaves rsp exactly where the context put it, with nothing pushed. Subtracting another 8 gives the function the alignment it expects. Without it, compiler-generated aligned SSE instructions (`movaps`) in the function can fault. Tests check `rsp % 16 == 8` for every possible stack end address.

`foo` and `goo` each get a 64 KiB stack (the brief suggests 4096 bytes, but `std.debug.print` in a Debug build needs more).

**Where does control pass to `goo`?** `foo` cannot `return`: it is on a different stack from `main`, and no return address was pushed, so `ret` would jump to garbage. Control can only leave `foo` through another `set_context`. In Part 2, the last statement of `foo` is `set_context(&goo_context)`, so **control passes to `goo` at the end of `foo`**. `goo` then uses `set_context(&main_context)` to go back to where `main` called `get_context`. A unit test checks that `foo`'s and `goo`'s locals really lie inside `foo_stack` and `goo_stack`.

### Part 3: a variant in which foo and goo pause and are resumed

**Can you think of some interesting variants of `get_context`/`set_context`?** Part 3 implements one. Each worker calls `get_context` on *its own* context, then jumps back to `main`. Later `main` calls `set_context` on the worker's saved context, and the worker continues with its local variables intact. This is a coroutine, and it is exactly the mechanism behind `yield` in Task 3. The workers are generated at compile time by `PausingWorker(comptime name, comptime initial)`, so each has its own stack and static state. Other variants:

- **Loops without loop syntax**: Part 1 is a loop built from a saved context.
- **Non-local exit**: like C's `setjmp`/`longjmp`, a deeply nested function can jump straight back to a saved recovery point, much as an exception does.
- **Generators**: a function produces one value, saves its context and switches to the consumer, then resumes for the next value (see the producer/consumer in Task 3).
- **`swap_context`**: saves the current context and loads another in one call. `yield` uses it.

### Output: `zig build task1`

```text
== Part 1: get_context / set_context ==
a message
a message

== Part 2: foo and goo on their own stacks ==
you called foo (running on foo_stack)
you called goo (running on goo_stack)
main: back on the main stack after goo

== Part 3: variant: pausing and resuming ==
foo: started, counter = 4
foo: pausing with counter = 5
goo: started, counter = 9
goo: pausing with counter = 10
main: both paused; resuming foo
foo: resumed, counter still = 5
main: resuming goo
goo: resumed, counter still = 10
main: both finished
```

![zig build task1 on csctcloud](screenshots/task1.png)

---

## Task 2: the Fiber and Scheduler classes

### The `Fiber` class ([`src/fiber.zig`](src/fiber.zig))

| Brief UML | Zig |
|---|---|
| `- context_: Context` | `context: Context` |
| `- stack_bottom_: char *` | `stack: []align(16) u8` (its `ptr`), `stackBottom()` |
| `- stack_top: char *` | `stackTop()` |
| `+ fiber(function: void (*))` | `init(allocator, body, data) !Fiber` |
| `+ ~fiber()` | `deinit(allocator)` |
| `+ get_context(): Context` | `get_context() *Context` |

`Fiber` also stores the `data` pointer for `get_data`, a `state` (`created → ready → running → finished`), and the context to switch to if the body returns.

**How a new fiber starts.** `set_context` cannot pass arguments, yet the fiber's first code needs to know which `Fiber` it belongs to. `get_context()` stores the fiber's address in **r12**, a callee-saved register that the assembly loads from the context. The fiber's `rip` points at a tiny naked function:

```zig
fn entryTrampoline() callconv(.naked) noreturn {
    asm volatile (
        \\ movq %%r12, %%rdi
        \\ jmp %[fiberMain:P]
        :
        : [fiberMain] "X" (&fiberMain),
    );
}
```

A naked function has no compiler-generated prologue, so nothing can overwrite r12 before it is moved into rdi, the first argument register. `jmp` rather than `call` keeps rsp's entry alignment intact for `fiberMain(self: *Fiber)`. `fiberMain` runs the body. If the body *returns* instead of calling `fiber_exit` (undefined in the brief), it marks the fiber finished and switches back to the scheduler instead of crashing.

The brief's rework of the foo example is Part 1 of [`src/task2.zig`](src/task2.zig):

```zig
var f = try Fiber.init(allocator, foo, null);   // set f by creating fiber with foo
const c = f.get_context();                       // set c calling get_context from f
fibers.context.set_context(c);                   // call set_context with c
```

### The `Scheduler` class ([`src/scheduler.zig`](src/scheduler.zig))

| Brief UML | Zig |
|---|---|
| `- fibers_: std::deque<fiber*>` | `fibers: std.Deque(*Fiber)` |
| `- context: Context` | `context: Context` |
| `+ scheduler()` / `+ ~scheduler()` | `init(allocator)` / `deinit()` |
| `+ spawn(f: fiber *)` | `spawn(fiber: *Fiber) SpawnError!void` |
| `+ do_it()` | `do_it()` |
| `+ fiber_exit()` | `fiber_exit() noreturn` |
| Task 3 | `yield()`, `get_data()`; plus `spawnFn(body, data)` for scheduler-owned fibers |

`std.Deque` is the Zig standard library's ring-buffer double-ended queue, the equivalent of `std::deque`. `do_it` and `fiber_exit` follow the brief's pseudo-code line for line:

```zig
pub fn do_it(self: *Scheduler) void {
    _ = context.get_context(&self.context);           // line 10: "call get_context with context_"

    if (self.current) |previous| {                    // a fiber has just switched back:
        self.current = null;                          // free it if it has finished
        if (previous.state == .finished) self.retire(previous);
    }

    if (self.fibers.popFront()) |fiber| {             // lines 12-13: "if fibers_ is not empty: pop"
        self.current = fiber;
        fiber.state = .running;
        context.set_context(fiber.get_context());     // lines 16-17: "get_context from f; set_context"
    }
}                                                     // queue empty: every fiber has finished

pub fn fiber_exit(self: *Scheduler) noreturn {
    const fiber = self.current orelse @panic("fiber_exit called outside a fiber");
    fiber.state = .finished;
    context.set_context(&self.context);               // line 20: "call set_context with context_"
}
```

There is no `while`: **the loop is made by `get_context`**. Line 10 saves the scheduler's position. Every time a fiber exits, yields or returns, it calls `set_context(&self.context)`, and execution continues just after line 10 as if `get_context` had returned again. The scheduler tidies up the fiber that just stopped and starts the next one. When the queue is empty it falls through and `do_it` returns. Unlike Task 1's `x`, no `volatile` is needed: nothing is kept in a local variable across the second return, and everything is read through `self`, which lives in memory.

**Why is `s` global?** Fiber bodies have the signature `fn () void` and so receive no parameters. `fiber_exit`, `yield` and `get_data` are called from inside those bodies, so they need a well-known place to find the scheduler: its queue, the running fiber, and the context to jump back to. A global also has a fixed address that lives for the whole program, which matters because every fiber stores a pointer to `s.context` and switches back to it. Everything runs on one thread, so there is no race on the global. The cost is one scheduler per program and hidden shared state. To keep the brief's global API but still test with fresh, leak-checked schedulers, the free functions use whichever `Scheduler` is running `do_it` and fall back to `s`.

### `get_data`

Each fiber stores the `data` pointer it was created with. `get_data()` returns the running fiber's pointer, or null if none was given or no fiber is running. `getData(T)` adds the cast. Part 3 of [`src/task2.zig`](src/task2.zig) is the brief's example: two fibers share one integer through the pointer.

### Output: `zig build task2`

```text
== Part 1: the Fiber class ==
you called foo
main: foo ran on its own stack and control came back

== Part 2: scheduler, spawn and do_it ==
fiber 1
fiber 2

== Part 3: get_data ==
fiber 1
fiber 1: 10
fiber 2: 11
```

(The brief's `get_data` pseudo-code also outputs `"fiber 1"` on its own line before `fiber 1: 10`, so the demo does too.)

![zig build task2 on csctcloud](screenshots/task2.png)

---

## Task 3: yield

```zig
pub fn yield(self: *Scheduler) void {
    const fiber = self.current orelse @panic("yield called outside a fiber");
    fiber.state = .ready;
    self.fibers.pushBackAssumeCapacity(fiber);           // back of the FIFO queue
    context.swap_context(&fiber.context, &self.context); // save fiber, resume do_it
}
```

No pseudo-code is given for `yield`. It saves the running fiber's context and puts the fiber at the back of the queue, then switches to the scheduler, all in one `swap_context` call. When `do_it` later pops the fiber and calls `set_context` on its saved context, that `swap_context` call returns. The fiber continues on the line after `yield()` with its stack and callee-saved registers intact:

```text
do_it (after get_context)      fiber 1                         fiber 2
pop fiber 1, set_context ────► "fiber 1 before"
                               yield(): push fiber 1 to back
◄────────────────────────────  swap_context(&f1.context, &s.context)
pop fiber 2, set_context ─────────────────────────────────────► "fiber 2"
◄──────────────────────────────────────────────────────────── fiber_exit(): set_context(&s.context)
fiber 2 finished: free it
pop fiber 1, set_context ────► "fiber 1 after"   (yield returns)
◄────────────────────────────  fiber_exit()
fiber 1 finished: free it; queue empty: return
```

Each arrow back to `do_it` lands just after its `get_context` call.

**`yield` can never fail.** `spawn` reserves queue capacity for every live fiber. While a fiber runs it is not in the queue, so pushing it back always fits, and `yield` never allocates.

[`src/task3.zig`](src/task3.zig) contains three demonstrations:

1. **The brief's yield example**: fiber 1 yields, fiber 2 runs, then fiber 1 finishes.
2. **`yield` with `get_data` to share data**: a producer and a consumer share a `Mailbox` through their data pointer. The producer puts a value in the one-item slot and yields; the consumer takes it and yields. Only one fiber runs at a time and switches happen only at `yield`, so no lock is needed.
3. **`spawnWith`**, which uses compile-time code generation. For each function passed in, the compiler creates a closure type that holds that function's exact argument tuple (`std.meta.ArgsTuple`) and a no-argument `run` that fits the `Body` signature. `spawnWith(countdown, .{ "rocket A", 3 })` is type-checked against `countdown(name: []const u8, from: u32)`. The closure frees itself when the fiber starts and calls `fiber_exit()` after `countdown` returns, as the API requires of every fiber.

### Output: `zig build task3`

```text
== Part 1: yield ==
fiber 1 before
fiber 2
fiber 1 after

== Part 2: yield + get_data (producer/consumer) ==
producer: put 1
consumer: took 1, running total 1
producer: put 4
consumer: took 4, running total 5
producer: put 9
consumer: took 9, running total 14
producer: put 16
consumer: took 16, running total 30
producer: put 25
consumer: took 25, running total 55
producer: done
consumer: finished, total = 55
main: mailbox total is 55 (1 + 4 + 9 + 16 + 25 = 55)

== Part 3: spawnWith (typed fiber arguments) ==
rocket A: 3
rocket B: 2
rocket A: 2
rocket B: 1
rocket A: 1
rocket B: lift-off
rocket A: lift-off
```

![zig build task3 on csctcloud](screenshots/task3.png)

---

## Design decisions and differences from the brief

| Decision | Why |
|---|---|
| `do_it` and `fiber_exit` follow the brief's pseudo-code exactly; `yield` uses `swap_context` | The brief gives no pseudo-code for `yield`. Written with `get_context` + `set_context`, it would need a `volatile` "already resumed" flag (as in Task 1, Part 3); `swap_context` saves and switches in one call instead. |
| Task 1 is two files | The brief asks for the foo program "in a new file". `zig build task1` runs both. |
| The supplied assembly is assembled from source | `ct_lib/context.s` is byte-identical to the supplied file, so the build works anywhere; `-Dcontext-lib=/opt/asp/libcontext.a` links the prebuilt library instead (all tests pass both ways). |
 | `spawn` returns an error union | Creating a fiber allocates a stack, which can fail. Zig reports that with errors instead of exceptions or a silent crash. |
| A body that returns is treated as `fiber_exit` | The brief leaves this undefined. Catching it in `fiberMain` costs nothing and turns a crash into defined behaviour. |
| Misuse panics with a clear message | `do_it` called inside a fiber, or `yield`/`fiber_exit` called outside one, are undefined in the brief. Here they panic and say why. |
| Two ways to create fibers | `s.spawn(&f)` with a `Fiber` the caller owns (the brief's Task 2 pseudo-code), and `spawn(function, data)` (the brief's API), where the scheduler owns the fiber and frees it when it finishes. |
| The fiber pointer is passed in r12 | A new fiber learns its own `Fiber` without a global, so a `Fiber` also works without the scheduler (Task 2, Part 1). |
| One shared `context.zig` | The `Context` layout and `extern` declarations exist once. A `comptime` block checks every field offset against `context.s`. |
| 64 KiB stacks | Enough for `std.debug.print` in Debug builds. |

**Advanced techniques used:** compile-time generics and code generation (`spawnWith`, `getData(T)`, `PausingWorker`, and generated test fibers such as `RoundRobin(letter)`), `comptime` checks of the ABI layout, a naked function with inline assembly, and `extern struct` for C ABI compatibility.

---

## Testing and reflection on the results

### How to run

```sh
zig build test --summary all
for mode in Debug ReleaseSafe ReleaseFast ReleaseSmall; do zig build test -Doptimize=$mode; done
```

The tests use Zig's built-in unit test framework (`test` blocks, `std.testing`). Three techniques make them strict:

- **Exact expected output.** Each demonstration prints through a small helper ([`src/demo_output.zig`](src/demo_output.zig)). A test can capture that text and compare it, character for character, with the output given in the brief, e.g. `"fiber 1\nfiber 2\n"`.
- **Exact ordering.** Library tests have fibers append characters to a trace and compare the whole string. For example, `"b2a"` means *fiber 1 before*, *fiber 2*, *fiber 1 after*.
- **Leak detection.** Every scheduler and Fiber test allocates with **`std.testing.allocator`**, which fails the test if any fiber, stack or queue buffer is not freed.

### The tests, by task

**Task 1** (8 tests)

| File | Test | What it shows |
|---|---|---|
| `task1_continuation.zig` | the continuation program prints exactly the brief's output | `a message` exactly twice |
| `task1_continuation.zig` | set_context resumes after get_context exactly once | `volatile` works under optimisation; no endless loop |
| `task1_stacks.zig` | prepare gives foo and goo separate, correctly aligned stacks | rip and rsp set up for both functions |
| `task1_stacks.zig` | foo runs, hands control to goo, and goo returns control to main | the foo → goo → main control flow, by exact output |
| `task1_stacks.zig` | foo's and goo's locals really live on foo_stack and goo_stack | each function runs on its own stack |
| `task1_stacks.zig` | paused workers resume with their locals intact, in the order main chooses | the pause/resume variant, by exact output |
| `context.zig` | entryStackPointer obeys the System V entry alignment for any stack end | `rsp % 16 == 8`, red zone kept, inside the buffer, for all 16 possible end alignments |
| `context.zig` | swap_context saves the caller so it can be resumed later | `swap_context` both saves and switches |

**Task 2** (17 tests)

| File | Test | What it shows |
|---|---|---|
| `task2.zig` | Fiber class: foo runs on its own stack and control comes back to main | the brief's reworked foo example, by exact output |
| `task2.zig` | brief scheduler example prints fiber 1 then fiber 2 | the brief's `s.spawn(&f1)` program, by exact output |
| `task2.zig` | brief get_data example prints fiber 1: 10 then fiber 2: 11 | the brief's `get_data` program, by exact output |
| `fiber.zig` | init prepares an aligned entry stack inside the fiber's own allocation | Fiber constructor: rip, rsp, alignment, state |
| `fiber.zig` | get_context returns the fiber's own context and records its address in r12 | `get_context` accessor and the r12 hand-off |
| `fiber.zig` | a standalone fiber runs on its own stack and a normal return is caught | Fiber works without the scheduler; a body that returns is handled |
| `fiber.zig` | two fibers get separate, non-overlapping stacks | stack isolation |
| `scheduler.zig` | fibers run to completion in the order they were spawned | FIFO order |
| `scheduler.zig` | brief Task 2 example: caller-created fibers passed to spawn by address | the same program as a library test, with leak detection |
| `scheduler.zig` | spawning the same fiber twice is rejected | `error.FiberAlreadySpawned`, before and after running |
| `scheduler.zig` | brief get_data example: fiber 1 sees 10 and increments, fiber 2 sees 11 | shared data through `get_data` |
| `scheduler.zig` | get_data is null for a fiber spawned without data and outside any fiber | the null cases |
| `scheduler.zig` | a fiber spawned from inside a fiber joins the back of the queue | `spawn` inside a fiber, as the API describes |
| `scheduler.zig` | a body that returns without fiber_exit is treated as finished | no crash, next fiber runs, nothing leaked |
| `scheduler.zig` | an empty scheduler returns at once and can be reused after draining | edge cases |
| `scheduler.zig` | deinit frees fibers that were queued but never run | cleanup when nothing ran |
| `scheduler.zig` | the free-function API runs fibers on the global scheduler s | `spawn`/`do_it` with the global `s` |

**Task 3** (10 tests)

| File | Test | What it shows |
|---|---|---|
| `task3.zig` | brief yield example: fiber 2 runs between fiber 1's before and after | the brief's yield program, by exact output |
| `task3.zig` | yield with get_data: producer and consumer share every value in order | the required yield + `get_data` example, by exact output |
| `task3.zig` | spawnWith: two typed countdowns interleave at each yield | comptime closures with yield, by exact output |
| `scheduler.zig` | brief Task 3 example: yield lets fiber 2 run between fiber 1's halves | the same ordering as a library test |
| `scheduler.zig` | repeated yields rotate fibers round robin | `"xyzxyzxyz"` for three fibers yielding three times |
| `scheduler.zig` | yield and dynamic spawn interleave in FIFO order | the two features together |
| `scheduler.zig` | each fiber's locals live on its own private stack | addresses checked while both fibers are alive |
| `scheduler.zig` | local variables survive many interleaved yields | 200 context switches; sums are exact |
| `scheduler.zig` | stress: 500 fibers each yielding 10 times, with no leaks | 5,000 switches, 31 MiB of stacks, all freed |
| `scheduler.zig` | spawnWith passes typed arguments and frees its closure | no leak from the heap closures |

That is 35 tests. `root.zig` also has a `test` block that imports the library files, so `zig build test` reports 36.

### Results

All 36 pass in all four optimisation modes on csctcloud, and with the prebuilt `/opt/asp/libcontext.a`. The demonstrations print identical output in every mode:

| Mode | Unit tests | task1 / task2 / task3 output |
|---|---|---|
| Debug | 36 / 36 passed | as shown above |
| ReleaseSafe | 36 / 36 passed | identical |
| ReleaseFast | 36 / 36 passed | identical |
| ReleaseSmall | 36 / 36 passed | identical |
| Debug with `-Dcontext-lib=/opt/asp/libcontext.a` | 36 / 36 passed | identical |

![zig build test on csctcloud](screenshots/tests.png)

### Reflection

- **Why test in all four modes?** Context switching sits underneath the compiler's assumptions. A missing `volatile`, a wrongly aligned stack or a register that is not saved often works in Debug, where values live in memory and frames are simple, then fails in ReleaseFast, where values stay in registers and the compiler uses aligned SSE moves. Passing in every mode is much stronger evidence than passing in Debug alone. The *local variables survive* and *continuation* tests target exactly this.
- **Memory safety, not just behaviour.** Every scheduler test runs under `std.testing.allocator`, so passing also proves that every stack, `Fiber` and queue buffer is freed. That includes fibers that finish by returning, fibers that never ran (`deinit`), and the heap closures behind `spawnWith`. The stress test multiplies any leak by 500.
- **Exact output instead of eyeballed output.** Every example in the brief is checked by a test that compares the printed text with the brief's expected output. Library tests compare whole trace strings, which proves the FIFO and round-robin order rather than just that nothing crashed. The *yield and dynamic spawn* test pins down a subtle case: a fiber spawned *before* a yield runs ahead of the yielding fiber.
- **Every example in the brief is tested twice.** It is checked once as a demonstration, by its exact output, and once as a library test with leak detection. A failure in only one of the two would point either at the demonstration code or at the library.
- **What the tests do not show:**
  - **Panic paths.** `fiber_exit` outside a fiber, `do_it` inside one, and so on are not tested, because a Zig test cannot catch a panic. Testing them would need a separate process per case.
  - **Stack overflow.** Stacks have no guard page, so a fiber that overflows its 64 KiB silently corrupts memory instead of failing a test.
  - **Other platforms.** Results apply only to x86-64 Linux, which is all the supplied assembly supports.
  - **Leaks in the global `s`.** It uses the C allocator and is never deinitialised, so tests that use it (the library's free-function test and the Task 3 demonstrations) cannot detect leaks. The same scenarios are also tested on local, leak-checked schedulers.

## Limitations and future work

- **Cooperative only.** A fiber that never yields or exits blocks every other fiber.
- **Fixed 64 KiB stacks with no overflow detection.** Allocating stacks with `mmap` plus an `mprotect` guard page would turn an overflow into a clean segmentation fault.
- **Single thread and a single global scheduler.** Production fiber systems, such as Naughty Dog's engine (Gyrling, 2015), run one scheduler per CPU core with work stealing.
- **No waiting on I/O or on other fibers.** The next steps towards async/await would be:
  - a `join` handle, or a future/promise holding a fiber's result;
  - letting `yield` wait on I/O readiness (`epoll`).
- **x86-64 System V only**, because that is what the supplied assembly implements.

## References

Anthropic (2026) *Claude* [Large language model]. Available at: https://claude.ai (Accessed: 3 December 2026).

Gaster, B.R. (2026) *A Fiber Scheduler (Zig): Assignment*. UFCFWR-15-3 Advanced Systems Programming. University of the West of England. Unpublished module material.

graphitemaster (n.d.) *Fibers, oh my!* Available at: https://graphitemaster.github.io/fibers/ (Accessed: 3 December 2026).

Gyrling, C. (2015) 'Parallelizing the Naughty Dog engine using fibers', *Game Developers Conference 2015*. San Francisco, 2–6 March.

Matz, M., Hubička, J., Jaeger, A. and Mitchell, M. (eds.) (n.d.) *System V Application Binary Interface: AMD64 Architecture Processor Supplement*. Available at: https://gitlab.com/x86-psABIs/x86-64-ABI (Accessed: 3 December 2026).

Zig Software Foundation (n.d.) *Zig language reference*. Available at: https://ziglang.org/documentation/master/ (Accessed: 3 December 2026).
