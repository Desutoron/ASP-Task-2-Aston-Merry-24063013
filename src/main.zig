const std = @import("std");
const scheduler = @import("scheduler");

pub fn main() void {
    std.debug.print("Task 3: cooperative FIFO scheduler demo\n", .{});
    scheduler.demo();
}
