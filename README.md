# Cooperative Fibers in Zig

A three-task implementation of the supplied context and fiber assignment. It targets Linux x86-64 with the System V AMD64 ABI and runs cooperatively on one OS thread; it does not use POSIX threads.

## Build, test, and run

Use Zig **0.18.0-dev.738+ae9a8acc7**. From the project root:

```sh
zig version
zig fmt --check build.zig src/*.zig
zig build
zig build test
zig build -Doptimize=ReleaseFast test
zig build task1
zig build task2
zig build run
```

`zig build` builds/installs the Task 3 executable. The three named targets run the Task 1, Task 2, and Task 3 demonstrations. The build assembles the included `ct_lib/context.s` directly and links libc; no prebuilt library is required.

## Requirements and implementation

| Assessment requirement | Implementation |
|---|---|
| Task 1: save/restore a context, resume after `get_context`, and run foo/goo on separate stacks | `src/task1.zig` provides a volatile continuation round-trip and separate 64 KiB foo/goo stacks and contexts. The demonstration pauses and resumes both contexts. |
| Task 2: Fiber abstraction with context access, arguments, private stacks, pause/resume, and completion | `src/task2.zig` provides `Fiber.init`, `Fiber.get_context`, `resumeFiber`, and `pause`. Each Fiber owns an aligned stack, passes an opaque argument to its body, and completes automatically when the body returns. |
| Task 3: FIFO scheduling, spawn, run, yield, exit, per-fiber data, and dynamic spawn | `src/root.zig` implements `spawn`, `do_it`, `yield`, `fiber_exit`, and `get_data`. Newly spawned work joins the ready queue; yielding requeues the running fiber at the tail. |

### Task 3 API example

This example uses the public scheduler API; a task must call `fiber_exit()` rather than return normally.

```zig
const scheduler = @import("scheduler");

fn increment() void {
    const value: *usize = @ptrCast(@alignCast(scheduler.get_data().?));
    value.* += 1;
    scheduler.yield();
    scheduler.fiber_exit();
}

fn runExample() void {
    var value: usize = 10;
    scheduler.spawn(increment, @ptrCast(&value));
    scheduler.do_it();
}
```

## Tests, cloud verification, and what the results show

The aggregate `zig build test` target runs three test roots: `src/task1.zig` contains 1 test, `src/task2.zig` 1, and `src/root.zig` 5 (7 total). The test cases cover continuation restoration and stack setup; Fiber context access, argument delivery, private stacks, pause/resume and completion; and scheduler FIFO order, shared data, dynamic spawn, yield/resumption, null data and reuse. The CSCT cloud server successfully ran `zig build -Doptimize=ReleaseFast test` with Zig **0.18.0-dev.738+ae9a8acc7**.

The Task 3 demonstration shows FIFO/shared-state behavior: fiber A starts with 10 and yields after incrementing; fiber B observes 11; A resumes and observes 12. Its expected output is:

```text
Task 3: cooperative FIFO scheduler demo
fiber A before: 10
fiber B sees: 11
fiber A after: 12
```

Task 1's volatile continuation test and the Task 2/3 yield tests exercise preservation of execution state across context switches. The context setup reserves the 128-byte System V red zone and starts a fresh context with the expected function-entry stack alignment; the tests check the configured stack alignment, not every aspect of the ABI under exhaustive conditions.

## Demonstrations

**Task 1 — direct contexts and separate foo/goo stacks** (`zig build task1`)

![Task 1 cloud terminal run](screenshots/Capture.PNG)

*Task 1 terminal demonstration.*

**Task 2 — Fiber pause and resume** (`zig build task2`)

![Task 2 cloud terminal run](screenshots/Capture1.PNG)

*Task 2 terminal demonstration.*

**Task 3 — FIFO scheduler** (`zig build run`)

![Task 3 cloud terminal run](screenshots/Capture2.PNG)

*Task 3 terminal demonstration.*

## ABI, constraints, and attribution

The `Context` layout matches the eight pointer-sized fields in `ct_lib/context.h` (RIP, RSP, RBX, RBP, R12–R15). The supplied assembly saves/restores the continuation and System V callee-saved registers. Task 2's standalone Fiber handoff is single-active-fiber and must not be used for reentrant/nested resumes; Task 3 uses its separate explicit scheduler context and FIFO queue.

This is cooperative, single-threaded demonstration code: a fiber that never yields or exits prevents other fibers from running. It targets only the supplied x86-64 Linux/System V assembly, uses fixed 64 KiB stacks without guard pages or overflow detection, and panics on allocation failure because the assignment API has no error return. The Task 3 scheduler is global and non-reentrant. No performance benchmark or cross-platform behavior is claimed.

## Project files and declaration

- `src/task1.zig`, `src/task2.zig`, `src/root.zig`, `src/main.zig` — task implementations, tests, and demonstrations.
- `ct_lib/context.h`, `ct_lib/context.s` — supplied context-switch interface and assembly.
- `build.zig`, `build.zig.zon` — build and package configuration.
- `assignment.pdf`, `ASP-UFCWR-15-3-TaskB-2026-27.pdf` — supplied assessment PDFs.
- `screenshots/` — the three cloud-terminal demonstration images linked above.

**Personal declaration**

- **All work on this assignment done by Aston Merry, student ID: 24063013**
