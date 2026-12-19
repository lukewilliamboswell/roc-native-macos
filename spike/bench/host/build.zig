const std = @import("std");

/// The bench host as `libhost.a`, which Roc's linker joins with the app.
///   zig build -Doptimize=ReleaseFast [-Dpinned=true] [-Dtarget=x86_64-macos]
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const pinned = b.option(bool, "pinned", "zio's pinned scheduling in place of work stealing") orelse false;
    const tsan = b.option(bool, "tsan", "build with Thread Sanitizer") orelse false;

    const zio = b.dependency("zio", .{ .target = target, .optimize = optimize });
    const options = b.addOptions();
    options.addOption(bool, "pinned", pinned);

    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .sanitize_thread = if (tsan) true else null,
    });
    root.addImport("zio", zio.module("zio"));
    root.addOptions("build_options", options);
    root.addCSourceFile(.{ .file = b.path("src/canary.S"), .flags = &.{} });
    root.addCSourceFile(.{ .file = b.path("src/shim.c"), .flags = &.{"-O2"} });

    const lib = b.addLibrary(.{ .name = "host", .root_module = root, .linkage = .static });
    lib.bundle_compiler_rt = true;
    b.installArtifact(lib);
}
