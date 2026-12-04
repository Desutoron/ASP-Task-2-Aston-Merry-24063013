const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The fiber library. By default it assembles ct_lib/context.s, a
    // byte-identical copy of the supplied /opt/asp/context.s, so the project
    // builds anywhere. -Dcontext-lib=/opt/asp/libcontext.a links the supplied
    // prebuilt library instead.
    const context_lib = b.option([]const u8, "context-lib", "Link this prebuilt context library (e.g. /opt/asp/libcontext.a) instead of assembling ct_lib/context.s");
    const fibers = b.addModule("fibers", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    if (context_lib) |path| {
        fibers.addObjectFile(.{ .cwd_relative = path });
    } else {
        fibers.addAssemblyFile(b.path("ct_lib/context.s"));
    }

    const lib = b.addLibrary(.{ .name = "fibers", .linkage = .static, .root_module = fibers });
    b.installArtifact(lib);

    const test_step = b.step("test", "Run all unit tests");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = fibers })).step);

    // One executable per demonstration file. Each file's tests also run under `zig build test`.
    const demos = [_]struct { name: []const u8, path: []const u8, description: []const u8 }{
        .{ .name = "task1-continuation", .path = "src/task1_continuation.zig", .description = "Run Task 1's get_context/set_context program" },
        .{ .name = "task1-stacks", .path = "src/task1_stacks.zig", .description = "Run Task 1's foo/goo program on separate stacks" },
        .{ .name = "task2", .path = "src/task2.zig", .description = "Run Task 2: Fiber class, scheduler and get_data" },
        .{ .name = "task3", .path = "src/task3.zig", .description = "Run Task 3: yield, producer/consumer and spawnWith" },
    };
    var runs: [demos.len]*std.Build.Step.Run = undefined;

    for (demos, 0..) |demo, index| {
        const module = b.createModule(.{
            .root_source_file = b.path(demo.path),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "fibers", .module = fibers }},
        });
        const exe = b.addExecutable(.{ .name = demo.name, .root_module = module });
        b.installArtifact(exe);

        runs[index] = b.addRunArtifact(exe);
        b.step(demo.name, demo.description).dependOn(&runs[index].step);

        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);
    }

    // `zig build task1` runs both Task 1 programs, one after the other.
    const continuation_run = b.addRunArtifact(runs[0].producer.?);
    const stacks_run = b.addRunArtifact(runs[1].producer.?);
    stacks_run.step.dependOn(&continuation_run.step);
    b.step("task1", "Run both Task 1 programs").dependOn(&stacks_run.step);

    b.step("run", "Run Task 3 (same as `zig build task3`)").dependOn(&runs[3].step);

    const docs = b.addInstallDirectory(.{
        .source_dir = lib.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs",
    });
    b.step("docs", "Generate API documentation in zig-out/docs").dependOn(&docs.step);
}
