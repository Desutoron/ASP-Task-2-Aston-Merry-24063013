const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The fiber library. The supplied assembly is part of this module, so
    // anything that imports "fibers" gets get_context/set_context/swap_context.
    const fibers = b.addModule("fibers", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    fibers.addAssemblyFile(b.path("ct_lib/context.s"));

    const lib = b.addLibrary(.{ .name = "fibers", .linkage = .static, .root_module = fibers });
    b.installArtifact(lib);

    // One executable per task.
    const tasks = [_]struct { name: []const u8, path: []const u8, description: []const u8 }{
        .{ .name = "task1", .path = "src/task1.zig", .description = "Run Task 1: get_context/set_context and foo/goo stacks" },
        .{ .name = "task2", .path = "src/task2.zig", .description = "Run Task 2: Fiber class, scheduler and get_data" },
        .{ .name = "task3", .path = "src/task3.zig", .description = "Run Task 3: yield, producer/consumer and spawnWith" },
    };

    const test_step = b.step("test", "Run all unit tests");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = fibers })).step);

    for (tasks) |task| {
        const module = b.createModule(.{
            .root_source_file = b.path(task.path),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "fibers", .module = fibers }},
        });
        const exe = b.addExecutable(.{ .name = task.name, .root_module = module });
        b.installArtifact(exe);

        const run = b.addRunArtifact(exe);
        b.step(task.name, task.description).dependOn(&run.step);
        if (std.mem.eql(u8, task.name, "task3")) {
            b.step("run", "Run Task 3 (same as `zig build task3`)").dependOn(&run.step);
        }

        // Task files can contain their own tests (Task 1 does).
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
    }

    const docs = b.addInstallDirectory(.{
        .source_dir = lib.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs",
    });
    b.step("docs", "Generate API documentation in zig-out/docs").dependOn(&docs.step);
}
