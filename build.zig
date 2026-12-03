const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const root = b.createModule(.{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize });
    root.addAssemblyFile(b.path("ct_lib/context.s"));
    root.link_libc = true;

    const main_module = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize });
    main_module.addImport("scheduler", root);
    const exe = b.addExecutable(.{ .name = "task3-scheduler", .root_module = main_module });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    b.step("run", "Run the Task 3 scheduler demonstration").dependOn(&run.step);

    addTask(b, target, optimize, "task1", "src/task1.zig");
    addTask(b, target, optimize, "task2", "src/task2.zig");

    const root_tests = b.addTest(.{ .root_module = root });
    const task1_tests = b.addTest(.{ .root_module = taskModule(b, target, optimize, "src/task1.zig") });
    const task2_tests = b.addTest(.{ .root_module = taskModule(b, target, optimize, "src/task2.zig") });
    const run_tests = b.addRunArtifact(root_tests);
    run_tests.step.dependOn(&b.addRunArtifact(task1_tests).step);
    run_tests.step.dependOn(&b.addRunArtifact(task2_tests).step);
    b.step("test", "Run Task 1, Task 2 and Task 3 unit tests").dependOn(&run_tests.step);

    const task1_run = b.addRunArtifact(b.addExecutable(.{ .name = "task1", .root_module = taskModule(b, target, optimize, "src/task1.zig") }));
    b.step("task1", "Run standalone Task 1 context demonstration").dependOn(&task1_run.step);
    const task2_run = b.addRunArtifact(b.addExecutable(.{ .name = "task2", .root_module = taskModule(b, target, optimize, "src/task2.zig") }));
    b.step("task2", "Run standalone Task 2 fiber demonstration").dependOn(&task2_run.step);
}

fn taskModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, path: []const u8) *std.Build.Module {
    const module = b.createModule(.{ .root_source_file = b.path(path), .target = target, .optimize = optimize });
    module.addAssemblyFile(b.path("ct_lib/context.s"));
    module.link_libc = true;
    return module;
}
fn addTask(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, name: []const u8, path: []const u8) void {
    const exe = b.addExecutable(.{ .name = name, .root_module = taskModule(b, target, optimize, path) });
    b.installArtifact(exe);
}
