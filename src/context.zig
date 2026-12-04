//! Zig bindings for the supplied context-switching library (`ct_lib/context.s`).
//!
//! A context is the smallest amount of machine state needed to resume
//! execution later under the System V AMD64 ABI: the instruction pointer, the
//! stack pointer and the six callee-saved general-purpose registers. Every
//! other register is caller-saved, so the compiler already assumes that a
//! call to one of these functions can overwrite it.
//!
//! This file is shared by all three tasks so the layout is defined only once.

const std = @import("std");

/// Saved execution state.
///
/// The field order must match `struct Context` in `ct_lib/context.h`, because
/// the assembly reads and writes each field at a fixed offset
/// (`8*0(%rdi)` is rip, `8*1(%rdi)` is rsp, and so on). `extern struct`
/// guarantees C layout, and the `comptime` block below checks every offset.
pub const Context = extern struct {
    rip: ?*anyopaque = null,
    rsp: ?*anyopaque = null,
    rbx: ?*anyopaque = null,
    rbp: ?*anyopaque = null,
    r12: ?*anyopaque = null,
    r13: ?*anyopaque = null,
    r14: ?*anyopaque = null,
    r15: ?*anyopaque = null,
};

comptime {
    const fields = .{ "rip", "rsp", "rbx", "rbp", "r12", "r13", "r14", "r15" };
    if (@sizeOf(Context) != fields.len * 8) @compileError("Context must be eight 64-bit words");
    for (fields, 0..) |name, index| {
        if (@offsetOf(Context, name) != index * 8) {
            @compileError("Context." ++ name ++ " is not at the offset used by context.s");
        }
    }
}

/// Save the caller's state in `c` and return 0.
///
/// A later `set_context(c)` makes this call "return again". Like C's
/// `setjmp`, that second return only restores the callee-saved registers and
/// the stack pointer. A local variable that changes after `get_context` and is
/// read after the second return must therefore be accessed through a
/// `*volatile` pointer so the compiler keeps it in memory, not in a register.
pub extern fn get_context(c: *Context) c_int;

/// Load `c` and continue from where it was saved. Never returns to its caller.
pub extern fn set_context(c: *Context) noreturn;

/// Save the current state in `out`, then load `in`. The call returns only when
/// something later switches back to `out`.
pub extern fn swap_context(out: *Context, in: *Context) void;

/// Size of the System V red zone: the 128 bytes below RSP that a function may
/// use as scratch space without moving RSP.
pub const red_zone_size = 128;

/// Return the initial RSP for a function that will start on `stack` when
/// `set_context` or `swap_context` jumps to it.
///
/// 1. Stacks grow downwards, so start at the highest address of the buffer.
/// 2. Round down to a 16-byte boundary (the brief's `sp AND -16`).
/// 3. Leave the 128-byte red zone free (the brief's `sp MINUS 128`).
/// 4. Subtract 8 more. The assembly enters the function with `ret`, so no
///    return address is pushed. A normal `call` would have pushed one, and the
///    ABI says that RSP + 8 is 16-byte aligned on entry to a function. Taking
///    away those 8 bytes gives `RSP % 16 == 8`, exactly what the function
///    expects, so aligned SSE instructions in its prologue do not fault.
pub fn entryStackPointer(stack: []u8) usize {
    const top = @intFromPtr(stack.ptr) + stack.len;
    const aligned = top & ~@as(usize, 15);
    return aligned - red_zone_size - 8;
}

test "entryStackPointer obeys the System V entry alignment for any stack end" {
    var buffer: [4096 + 16]u8 align(16) = undefined;
    // Shorten the slice by 0..15 bytes so the top address is not always aligned.
    for (0..16) |trim| {
        const stack = buffer[0 .. buffer.len - trim];
        const top = @intFromPtr(stack.ptr) + stack.len;
        const sp = entryStackPointer(stack);
        try std.testing.expectEqual(@as(usize, 8), sp % 16);
        try std.testing.expect(sp >= @intFromPtr(stack.ptr));
        // The red zone and the missing return-address slot stay inside the buffer.
        try std.testing.expect(top - sp >= red_zone_size + 8);
        try std.testing.expect(top - sp < red_zone_size + 8 + 16);
    }
}

test "swap_context saves the caller so it can be resumed later" {
    var first: Context = .{};
    var second: Context = .{};
    var passes: usize = 0;
    const volatile_passes: *volatile usize = &passes;

    // Save a resume point in `second`, then switch back into it from `first`.
    _ = get_context(&second);
    volatile_passes.* += 1;
    if (volatile_passes.* == 1) swap_context(&first, &second);
    try std.testing.expectEqual(@as(usize, 2), volatile_passes.*);
    // swap_context must have saved a usable resume point in `first`.
    try std.testing.expect(first.rip != null and first.rsp != null);
}
