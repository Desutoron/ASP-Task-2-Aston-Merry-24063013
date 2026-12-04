//! fibers: a cooperative, single-threaded fiber library for Linux x86-64.
//!
//! - `context`   Zig bindings for the supplied context-switch assembly (Task 1).
//! - `Fiber`     a function with its own stack and saved context (Task 2).
//! - `Scheduler` FIFO scheduling with spawn/do_it/fiber_exit (Task 2) and yield (Task 3).
//!
//! The brief's global API is re-exported here:
//!
//! ```zig
//! const std = @import("std");
//! const fibers = @import("fibers");
//!
//! fn hello() void {
//!     std.debug.print("hello from a fiber\n", .{});
//!     fibers.fiber_exit();
//! }
//!
//! pub fn main() !void {
//!     try fibers.spawn(hello, null);
//!     fibers.do_it();
//! }
//! ```

pub const context = @import("context.zig");
pub const Context = context.Context;

const fiber = @import("fiber.zig");
pub const Fiber = fiber.Fiber;
pub const Body = fiber.Body;

const scheduler = @import("scheduler.zig");
pub const Scheduler = scheduler.Scheduler;
pub const SpawnError = scheduler.SpawnError;

/// The global scheduler instance (the brief's `s`).
pub const s = &scheduler.s;

pub const spawn = scheduler.spawn;
pub const do_it = scheduler.do_it;
pub const yield = scheduler.yield;
pub const fiber_exit = scheduler.fiber_exit;
pub const get_data = scheduler.get_data;
pub const getData = scheduler.getData;
pub const spawnWith = scheduler.spawnWith;

test {
    // Run the unit tests in every file of the library.
    _ = context;
    _ = fiber;
    _ = scheduler;
}
