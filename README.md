# A Fiber Scheduler in Zig

A small Zig library for **cooperative fibers** (user-space threads) on Linux x86-64. All fibers run on one OS thread; no POSIX or other runtime threads are used. Each fiber has its own stack, and fibers hand control to one another with `yield`. A first-in, first-out (FIFO) scheduler runs them in turn.

The project follows the three tasks of the *Advanced Systems Programming (UFCFWR-15-3)* fiber assignment:

| Task | What it adds | Code | Demo |
|---|---|---|---|
| **Task 1** | `get_context`/`set_context`, functions on their own stacks, System V stack alignment | [`src/task1.zig`](src/task1.zig), [`src/context.zig`](src/context.zig) | `zig build task1` |
| **Task 2** | `Fiber` class, `Scheduler` class with `spawn`/`do_it`/`fiber_exit`, global `s`, `get_data` | [`src/fiber.zig`](src/fiber.zig), [`src/scheduler.zig`](src/scheduler.zig), [`src/task2.zig`](src/task2.zig) | `zig build task2` |
| **Task 3** | `yield`, sharing data between fibers that yield | [`src/scheduler.zig`](src/scheduler.zig), [`src/task3.zig`](src/task3.zig) | `zig build task3` |

**Author:** Aston Merry (student ID 24063013). Individual submission (a group of one), with no partner.

**Use of AI:** In line with the assessment brief's guidance on AI, Claude (Anthropic, 2026) was used to review this project against the brief and to help restructure the code, extend the unit tests and revise this README.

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
git clone <this repository>
cd ASP-Task2

zig build test                          # all unit tests (Debug)
zig build test -Doptimize=ReleaseFast   # the same tests, fully optimised

zig build task1                         # Task 1 demonstration
zig build task2                         # Task 2 demonstration
zig build task3                         # Task 3 demonstration (also: zig build run)

zig build                               # install libfibers.a and task1/2/3 into zig-out/
zig build docs                          # HTML API documentation in zig-out/docs/
```

The build assembles the supplied `ct_lib/context.s` directly into the library, so no prebuilt `libcontext.a` is needed.

## Repository layout

```text
ASP-Task2/
├── build.zig            build script: library, three task executables, tests, docs
├── build.zig.zon        package manifest
├── ct_lib/
│   ├── context.h        supplied C interface (B. R. Gaster)
│   └── context.s        supplied x86-64 assembly: get_context, set_context, swap_context
├── src/
│   ├── root.zig         library entry point ("fibers" module); re-exports the API
│   ├── context.zig      Zig bindings for context.s, stack-pointer setup (Task 1)
│   ├── fiber.zig        the Fiber class (Task 2)
│   ├── scheduler.zig    the Scheduler class, global API, yield, typed helpers (Tasks 2 and 3)
│   ├── task1.zig        Task 1 demonstration and tests
│   ├── task2.zig        Task 2 demonstration
│   └── task3.zig        Task 3 demonstration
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

### Part 1: `get_context` / `set_context`

`get_context(&c)` saves the instruction pointer, stack pointer and the six callee-saved registers (rbx, rbp, r12 to r15). `set_context(&c)` restores them, so execution continues as if `get_context` had **returned a second time**. [`continuation`](src/task1.zig) is the brief's program:

```zig
var x: usize = 0;
const volatile_x: *volatile usize = &x;
var c: Context = .{};

_ = get_context(&c);
std.debug.print("a message\n", .{});
if (volatile_x.* == 0) {
    volatile_x.* += 1;
    set_context(&c);
}
```

**Why `volatile`?** `set_context` restores registers to the values they had when `get_context` ran. If the optimiser kept `x` in a callee-saved register, the second pass would see the restored value `0` and loop forever. Reading `x` through a `*volatile` pointer forces every access to go to memory, which `set_context` does not roll back. A unit test checks that the message is output exactly twice in every build mode.

### Part 2: foo and goo on their own stacks

A function started with `set_context` runs on a stack we provide. The stack pointer has to be set up as the System V ABI requires ([`entryStackPointer`](src/context.zig)):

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
- **`swap_context`**: saves the current context and loads another in one call. The scheduler uses it.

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

`std.Deque` is the Zig standard library's ring-buffer double-ended queue, the equivalent of `std::deque`. `do_it` is the brief's scheduler loop:

```zig
pub fn do_it(self: *Scheduler) void {
    while (self.fibers.popFront()) |fiber| {          // "if fibers_ is not empty: pop"
        self.current = fiber;
        fiber.state = .running;
        context.swap_context(&self.context, fiber.get_context());  // save loop, run fiber
        self.current = null;                           // fiber yielded, exited or returned
        if (fiber.state == .finished) self.retire(fiber);
    }
}

pub fn fiber_exit(self: *Scheduler) noreturn {
    const fiber = self.current orelse @panic("fiber_exit called outside a fiber");
    fiber.state = .finished;
    context.set_context(&self.context);                // "jump back to the scheduler loop"
}
```

The brief's pseudo-code saves the loop position with `get_context(context_)` and enters the fiber with `set_context`. `swap_context(&self.context, …)` does both in one call. When a fiber calls `fiber_exit`, `set_context(&self.context)` makes that `swap_context` return, and the `while` loop moves on. The behaviour is identical, but `do_it` becomes an ordinary loop with no "returned twice" flag or `volatile` variables.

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

`yield` saves the running fiber's context and puts the fiber at the back of the queue. When `do_it` later pops it, `swap_context` loads that saved context, and the fiber continues on the line after `yield()` with its stack and callee-saved registers intact:

```text
do_it                          fiber 1                         fiber 2
pop fiber 1, swap_context ───► "fiber 1 before"
                               yield(): push fiber 1 to back
◄────────────────────────────  swap_context(&f1.context, &s.context)
pop fiber 2, swap_context ────────────────────────────────────► "fiber 2"
◄──────────────────────────────────────────────────────────── fiber_exit(): set_context(&s.context)
fiber 2 finished: free it
pop fiber 1, swap_context ───► "fiber 1 after"
◄────────────────────────────  fiber_exit()
queue empty: return
```

**`yield` can never fail.** `spawn` reserves queue capacity for every live fiber. While a fiber runs it is not in the queue, so pushing it back always fits, and `yield` never allocates.

[`src/task3.zig`](src/task3.zig) contains three demonstrations:

1. **The brief's yield example**: fiber 1 yields, fiber 2 runs, then fiber 1 finishes.
2. **`yield` with `get_data` to share data**: a producer and a consumer share a `Mailbox` through their data pointer. The producer puts a value in the one-item slot and yields; the consumer takes it and yields. Only one fiber runs at a time and switches happen only at `yield`, so no lock is needed.
3. **`spawnWith`**, which uses compile-time code generation. For each function passed in, the compiler creates a closure type that holds that function's exact argument tuple (`std.meta.ArgsTuple`) and a no-argument `run` that fits the `Body` signature. `spawnWith(countdown, .{ "rocket A", 3 })` is type-checked against `countdown(name: []const u8, from: u32)`, and the closure frees itself when the fiber starts.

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
| `do_it` and `yield` use `swap_context` | It saves and switches in one call, so the scheduler loop is a plain `while` with no "returned twice" logic (see Task 2). |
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

The tests use Zig's built-in unit test framework (`test` blocks, `std.testing`). Every scheduler test creates its own `Scheduler` with **`std.testing.allocator`**, which fails the test if any fiber, stack or queue buffer is leaked. Ordering is checked exactly: fibers append characters to a trace buffer, and the test compares the whole string. The brief's expected outputs are therefore checked by the machine, not just by eye; for example, `"b2a"` means *fiber 1 before*, *fiber 2*, *fiber 1 after*.

### The tests

| File | Test | What it shows |
|---|---|---|
| `context.zig` | entryStackPointer obeys the System V entry alignment for any stack end | `rsp % 16 == 8`, red zone kept, inside the buffer, for all 16 possible end alignments |
| `context.zig` | swap_context saves the caller so it can be resumed later | `swap_context` both saves and switches |
| `task1.zig` | the continuation program outputs its message exactly twice | the brief's Task 1 program; `volatile` works under optimisation |
| `task1.zig` | prepare gives foo and goo separate, correctly aligned stacks | context setup for both functions |
| `task1.zig` | foo and goo really execute on their own stacks, then main resumes | locals' addresses are inside `foo_stack`/`goo_stack`; control returns to main |
| `fiber.zig` | init prepares an aligned entry stack inside the fiber's own allocation | Fiber constructor: rip, rsp, alignment, state |
| `fiber.zig` | get_context returns the fiber's own context and records its address in r12 | `get_context` accessor and the r12 hand-off |
| `fiber.zig` | a standalone fiber runs on its own stack and a normal return is caught | Fiber works without the scheduler; a body that returns is handled |
| `fiber.zig` | two fibers get separate, non-overlapping stacks | stack isolation |
| `scheduler.zig` | fibers run to completion in the order they were spawned | FIFO order |
| `scheduler.zig` | brief Task 2 example: caller-created fibers passed to spawn by address | the brief's `s.spawn(&f1)` program |
| `scheduler.zig` | spawning the same fiber twice is rejected | `error.FiberAlreadySpawned`, before and after running |
| `scheduler.zig` | brief get_data example: fiber 1 sees 10 and increments, fiber 2 sees 11 | the brief's `get_data` program |
| `scheduler.zig` | get_data is null for a fiber spawned without data and outside any fiber | the null cases |
| `scheduler.zig` | brief Task 3 example: yield lets fiber 2 run between fiber 1's halves | the brief's yield program |
| `scheduler.zig` | repeated yields rotate fibers round robin | `"xyzxyzxyz"` for three fibers yielding three times |
| `scheduler.zig` | a fiber spawned from inside a fiber joins the back of the queue | dynamic spawn obeys FIFO |
| `scheduler.zig` | yield and dynamic spawn interleave in FIFO order | the two features together |
| `scheduler.zig` | a body that returns without fiber_exit is treated as finished | no crash, next fiber runs, nothing leaked |
| `scheduler.zig` | each fiber's locals live on its own private stack | addresses checked while both fibers are alive |
| `scheduler.zig` | local variables survive many interleaved yields | 200 context switches; sums are exact |
| `scheduler.zig` | stress: 500 fibers each yielding 10 times, with no leaks | 5,000 switches, 31 MiB of stacks, all freed |
| `scheduler.zig` | an empty scheduler returns at once and can be reused after draining | edge cases |
| `scheduler.zig` | deinit frees fibers that were queued but never run | cleanup when nothing ran |
| `scheduler.zig` | spawnWith passes typed arguments and frees its closure | comptime closures; no leak |
| `scheduler.zig` | the free-function API runs fibers on the global scheduler s | `spawn`/`do_it` with the global `s` |

That is 26 tests. `root.zig` also has a `test` block that imports the other files, so `zig build test` reports 27.

### Results

All 27 pass in all four optimisation modes on csctcloud, and the three demos print the same output in every mode:

| Mode | Unit tests | task1 / task2 / task3 output |
|---|---|---|
| Debug | 27 / 27 passed | as shown above |
| ReleaseSafe | 27 / 27 passed | identical |
| ReleaseFast | 27 / 27 passed | identical |
| ReleaseSmall | 27 / 27 passed | identical |

![zig build test on csctcloud](screenshots/tests.png)

### Reflection

- **Why test in all four modes?** Context switching sits underneath the compiler's assumptions. A missing `volatile`, a wrongly aligned stack or a register that is not saved often works in Debug, where values live in memory and frames are simple, then fails in ReleaseFast, where values stay in registers and the compiler uses aligned SSE moves. Passing in every mode is much stronger evidence than passing in Debug alone. The *local variables survive* and *continuation* tests target exactly this.
- **Memory safety, not just behaviour.** Every scheduler test runs under `std.testing.allocator`, so passing also proves that every stack, `Fiber` and queue buffer is freed. That includes fibers that finish by returning, fibers that never ran (`deinit`), and the heap closures behind `spawnWith`. The stress test multiplies any leak by 500.
- **Exact ordering instead of eyeballed output.** Recording events into a trace and comparing whole strings proves the FIFO and round-robin order, rather than just that nothing crashed. The *yield and dynamic spawn* test pins down a subtle case: a fiber spawned *before* a yield runs ahead of the yielding fiber.
- **What the tests do not show:**
  - **Panic paths.** `fiber_exit` outside a fiber, `do_it` inside one, and so on are not tested, because a Zig test cannot catch a panic. Testing them would need a separate process per case.
  - **Stack overflow.** Stacks have no guard page, so a fiber that overflows its 64 KiB silently corrupts memory instead of failing a test.
  - **Printed output.** The demos' output is checked by the screenshots and the outputs above, not by tests. The same scenarios are, however, unit tested through traces.
  - **Other platforms.** Results apply only to x86-64 Linux, which is all the supplied assembly supports.
  - **Global `s` leaks.** The global `s` uses the C allocator and is never deinitialised, so the one test that uses it cannot detect leaks.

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
