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
const out = @import("demo_output.zig");

// ---------------------------------------------------------------------------
// Part 1: the brief's yield example
// ---------------------------------------------------------------------------

fn func1() void {
    out.print("fiber 1 before\n", .{});
    fibers.yield();
    out.print("fiber 1 after\n", .{});
    fibers.fiber_exit();
}

fn func2() void {
    out.print("fiber 2\n", .{});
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
        out.print("producer: put {d}\n", .{value * value});
        fibers.yield();
    }
    mailbox.producer_done = true;
    out.print("producer: done\n", .{});
    fibers.fiber_exit();
}

fn consumer() void {
    const mailbox = fibers.getData(Mailbox).?;
    while (true) {
        if (mailbox.slot) |item| {
            mailbox.slot = null;
            mailbox.total += item;
            out.print("consumer: took {d}, running total {d}\n", .{ item, mailbox.total });
        } else if (mailbox.producer_done) break;
        fibers.yield();
    }
    out.print("consumer: finished, total = {d}\n", .{mailbox.total});
    fibers.fiber_exit();
}

fn producerConsumerExample() !void {
    var mailbox = Mailbox{};
    try fibers.spawn(producer, &mailbox);
    try fibers.spawn(consumer, &mailbox);
    fibers.do_it();
    out.print("main: mailbox total is {d} (1 + 4 + 9 + 16 + 25 = 55)\n", .{mailbox.total});
}

// ---------------------------------------------------------------------------
// Part 3: typed arguments with spawnWith
// ---------------------------------------------------------------------------

fn countdown(name: []const u8, from: u32) void {
    var n = from;
    while (n > 0) : (n -= 1) {
        out.print("{s}: {d}\n", .{ name, n });
        fibers.yield();
    }
    out.print("{s}: lift-off\n", .{name});
}

fn spawnWithExample() !void {
    // The compiler checks these tuples against countdown's parameter types.
    try fibers.spawnWith(countdown, .{ "rocket A", 3 });
    try fibers.spawnWith(countdown, .{ "rocket B", 2 });
    fibers.do_it();
}

pub fn main() !void {
    out.print("== Part 1: yield ==\n", .{});
    try yieldExample();

    out.print("\n== Part 2: yield + get_data (producer/consumer) ==\n", .{});
    try producerConsumerExample();

    out.print("\n== Part 3: spawnWith (typed fiber arguments) ==\n", .{});
    try spawnWithExample();
}

// ---------------------------------------------------------------------------
// Tests: each demonstration must print exactly the expected output.
// ---------------------------------------------------------------------------

const testing = std.testing;

test "brief yield example: fiber 2 runs between fiber 1's before and after" {
    var buffer: [256]u8 = undefined;
    const text = try out.capture(&buffer, yieldExample, .{});
    try testing.expectEqualStrings("fiber 1 before\nfiber 2\nfiber 1 after\n", text);
}

test "yield with get_data: producer and consumer share every value in order" {
    var buffer: [1024]u8 = undefined;
    const text = try out.capture(&buffer, producerConsumerExample, .{});
    try testing.expectEqualStrings(
        \\producer: put 1
        \\consumer: took 1, running total 1
        \\producer: put 4
        \\consumer: took 4, running total 5
        \\producer: put 9
        \\consumer: took 9, running total 14
        \\producer: put 16
        \\consumer: took 16, running total 30
        \\producer: put 25
        \\consumer: took 25, running total 55
        \\producer: done
        \\consumer: finished, total = 55
        \\main: mailbox total is 55 (1 + 4 + 9 + 16 + 25 = 55)
        \\
    , text);
}

test "spawnWith: two typed countdowns interleave at each yield" {
    var buffer: [256]u8 = undefined;
    const text = try out.capture(&buffer, spawnWithExample, .{});
    try testing.expectEqualStrings(
        \\rocket A: 3
        \\rocket B: 2
        \\rocket A: 2
        \\rocket B: 1
        \\rocket A: 1
        \\rocket B: lift-off
        \\rocket A: lift-off
        \\
    , text);
}
