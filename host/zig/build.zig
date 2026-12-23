const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.option(std.builtin.OptimizeMode, "optimize", "Optimization mode") orelse .safe;
    const sanitize_thread = b.option(bool, "sanitize-thread", "Instrument the runtime with Thread Sanitizer") orelse false;

    const zio = b.dependency("zio", .{ .target = target, .optimize = optimize }).module("zio");
    zio.sanitize_thread = sanitize_thread;
    // Neither this nor zio says whether it is stripped, so both follow the program
    // that they are in. Zig 0.17.1 crashes when the two differ
    // (https://codeberg.org/ziglang/zig/issues/31897).
    const coro = b.createModule(.{
        .root_source_file = b.path("src/coro.zig"),
        .target = target,
        .optimize = optimize,
        .sanitize_thread = sanitize_thread,
        .imports = &.{.{ .name = "zio", .module = zio }},
    });
    const header = b.addTranslateC(.{
        .root_source_file = b.path("include/zl.h"),
        .target = target,
        .optimize = optimize,
    });

    const library = b.addLibrary(.{
        .name = "zl",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/zl.zig"),
            .target = target,
            .optimize = optimize,
            .strip = true,
            .link_libc = true,
            .sanitize_thread = sanitize_thread,
            .imports = &.{
                .{ .name = "coro", .module = coro },
                .{ .name = "zl_header", .module = header.createModule() },
            },
        }),
    });
    library.bundle_compiler_rt = false;
    b.installArtifact(library);

    const tests = b.addExecutable(.{
        .name = "zl-test",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .sanitize_thread = sanitize_thread,
        }),
    });
    // The stops look for a symbol of the run mode in the executable.
    tests.rdynamic = true;
    tests.root_module.addIncludePath(b.path("include"));
    tests.root_module.addCSourceFile(.{ .file = b.path("src/test.c"), .flags = &.{ "-Wall", "-Wextra", "-Werror" } });
    tests.root_module.linkLibrary(library);

    const test_step = b.step("test", "Check the runtime through its C interface and run a fatal-error child");
    const stress = b.addRunArtifact(tests);
    // Zig would otherwise answer from its cache. The scripts decide when to
    // reuse a result.
    stress.has_side_effects = true;
    stress.expectExitCode(0);
    test_step.dependOn(&stress.step);

    const waits = b.addRunArtifact(tests);
    waits.addArg("waits");
    waits.expectExitCode(0);
    test_step.dependOn(&waits.step);

    for ([_][]const u8{ "src/stop.zig", "src/turns.zig" }) |file| {
        const units = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(file),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
                .sanitize_thread = sanitize_thread,
                .imports = &.{
                    .{ .name = "coro", .module = coro },
                    .{ .name = "zl_header", .module = header.createModule() },
                },
            }),
        });
        test_step.dependOn(&b.addRunArtifact(units).step);
    }

    const bench_step = b.step("bench", "Search longer for a stop or a switch that comes at the wrong moment");
    // Thread Sanitizer cannot follow a jump out of a signal handler.
    if (!sanitize_thread) {
        // Rounds of races, and signals that nobody asked for. 100 rounds try each
        // gap of the races both ways.
        const few = [_][]const u8{ "100", "500" };
        const many = [_][]const u8{ "500", "20000" };
        for ([_]*std.Build.Step{ test_step, bench_step }, [_][2][]const u8{ few, many }) |step, counts| {
            const stops = b.addRunArtifact(tests);
            stops.has_side_effects = true;
            stops.addArg("stops");
            stops.addArgs(&counts);
            stops.expectExitCode(0);
            step.dependOn(&stops.step);
        }
    }

    // The runtime, and what the test of a job's switch needs beside zl.h.
    const opened = b.addLibrary(.{
        .name = "zl-opened",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/preempt_test.zig"),
            .target = target,
            .optimize = optimize,
            .strip = true,
            .link_libc = true,
            .imports = &.{
                .{ .name = "coro", .module = coro },
                .{ .name = "zl_header", .module = header.createModule() },
            },
        }),
    });
    const switches = b.addExecutable(.{
        .name = "zl-switch-test",
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    switches.root_module.addIncludePath(b.path("include"));
    switches.root_module.addCSourceFile(.{ .file = b.path("src/preempt_test.c"), .flags = &.{ "-Wall", "-Wextra", "-Werror" } });
    switches.root_module.linkLibrary(opened);
    // The host of the jobs in tests/switch, which are Roc's. scripts/host_tests.roc
    // builds and runs them.
    const switch_host = b.addLibrary(.{
        .name = "zl-switch-host",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/preempt_test.zig"),
            .target = target,
            .optimize = optimize,
            .strip = true,
            .link_libc = true,
            .imports = &.{
                .{ .name = "coro", .module = coro },
                .{ .name = "zl_header", .module = header.createModule() },
            },
        }),
    });
    switch_host.bundle_compiler_rt = false;
    switch_host.root_module.addIncludePath(b.path("include"));
    switch_host.root_module.addCSourceFile(.{ .file = b.path("src/preempt_roc.c"), .flags = &.{ "-Wall", "-Wextra", "-Werror" } });
    b.step("switch-host", "Build the host of the Roc jobs in tests/switch").dependOn(&b.addInstallArtifact(switch_host, .{}).step);
    // Its jobs are in the assembly of arm64. Neither sanitizer follows the switch.
    if (target.result.cpu.arch == .aarch64 and !sanitize_thread) {
        b.step("switches", "Build the test of a job's switch").dependOn(&b.addInstallArtifact(switches, .{}).step);
        for ([_]*std.Build.Step{ test_step, bench_step }, [_][]const u8{ "500", "200000" }) |step, count| {
            const switching = b.addRunArtifact(switches);
            switching.has_side_effects = true;
            switching.addArg(count);
            switching.expectExitCode(0);
            step.dependOn(&switching.step);
        }
    }

    const startup_failure = b.addRunArtifact(tests);
    startup_failure.has_side_effects = true;
    startup_failure.addArg("startup-failure");
    startup_failure.expectExitCode(0);
    test_step.dependOn(&startup_failure.step);

    const nested = b.addRunArtifact(tests);
    nested.has_side_effects = true;
    nested.addArg("nested");
    nested.expectStdErrEqual("roc-native-macos: the worker runtime stopped: zl_spawn cannot run inside a worker coroutine\n");
    nested.expectExitCode(73);
    test_step.dependOn(&nested.step);

    const panic_child = b.addRunArtifact(tests);
    panic_child.has_side_effects = true;
    panic_child.addArg("panic");
    panic_child.expectStdErrEqual("roc-native-macos: the worker runtime stopped: zl_spawn called before the worker runtime started\n");
    panic_child.expectExitCode(73);
    test_step.dependOn(&panic_child.step);
}
