//! Task 3 demonstrations.
//!
//! Part 1: the brief's yield example. Fiber 1 yields, so fiber 2 runs
//!         before fiber 1 finishes.
//! Part 2: yield together with get_data to share data: a producer and a
//!         consumer pass values through a one-slot mailbox.
//! Part 3: spawnWith, which uses comptime to give a fiber typed arguments.
//!
//! Run with `zig build task3` (or `zig build run`).

const std = @import("std");
const fibers = @import("fibers");

// ---------------------------------------------------------------------------
// Part 1: the brief's yield example
// ---------------------------------------------------------------------------

fn func1() void {
    std.debug.print("fiber 1 before\n", .{});
    fibers.yield();
    std.debug.print("fiber 1 after\n", .{});
    fibers.fiber_exit();
}

fn func2() void {
    std.debug.print("fiber 2\n", .{});
    fibers.fiber_exit();
}

fn yieldExample() !void {
    try fibers.spawn(func1, null);
    try fibers.spawn(func2, null);
    fibers.do_it();
}

// ---------------------------------------------------------------------------
// Part 2: producer and consumer sharing a mailbox through get_data
// ---------------------------------------------------------------------------

/// Shared by both fibers. Only one fiber runs at a time and each switch
/// happens at a yield, so no lock is needed.
const Mailbox = struct {
    slot: ?u32 = null,
    producer_done: bool = false,
    total: u32 = 0,
};

fn producer() void {
    const mailbox = fibers.getData(Mailbox).?;
    var value: u32 = 1;
    while (value <= 5) : (value += 1) {
        // Wait until the consumer has emptied the slot.
        while (mailbox.slot != null) fibers.yield();
        mailbox.slot = value * value;
        std.debug.print("producer: put {d}\n", .{value * value});
        fibers.yield();
    }
    mailbox.producer_done = true;
    std.debug.print("producer: done\n", .{});
    fibers.fiber_exit();
}

fn consumer() void {
    const mailbox = fibers.getData(Mailbox).?;
    while (true) {
        if (mailbox.slot) |item| {
            mailbox.slot = null;
            mailbox.total += item;
            std.debug.print("consumer: took {d}, running total {d}\n", .{ item, mailbox.total });
        } else if (mailbox.producer_done) break;
        fibers.yield();
    }
    std.debug.print("consumer: finished, total = {d}\n", .{mailbox.total});
    fibers.fiber_exit();
}

fn producerConsumerExample() !void {
    var mailbox = Mailbox{};
    try fibers.spawn(producer, &mailbox);
    try fibers.spawn(consumer, &mailbox);
    fibers.do_it();
    std.debug.print("main: mailbox total is {d} (1 + 4 + 9 + 16 + 25 = 55)\n", .{mailbox.total});
}

// ---------------------------------------------------------------------------
// Part 3: typed arguments with spawnWith
// ---------------------------------------------------------------------------

fn countdown(name: []const u8, from: u32) void {
    var n = from;
    while (n > 0) : (n -= 1) {
        std.debug.print("{s}: {d}\n", .{ name, n });
        fibers.yield();
    }
    std.debug.print("{s}: lift-off\n", .{name});
}

fn spawnWithExample() !void {
    // The compiler checks these tuples against countdown's parameter types.
    try fibers.spawnWith(countdown, .{ "rocket A", 3 });
    try fibers.spawnWith(countdown, .{ "rocket B", 2 });
    fibers.do_it();
}

pub fn main() !void {
    std.debug.print("== Part 1: yield ==\n", .{});
    try yieldExample();

    std.debug.print("\n== Part 2: yield + get_data (producer/consumer) ==\n", .{});
    try producerConsumerExample();

    std.debug.print("\n== Part 3: spawnWith (typed fiber arguments) ==\n", .{});
    try spawnWithExample();
}
