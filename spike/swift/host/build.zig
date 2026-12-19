const std = @import("std");

/// Stage B's host as an object archive: zio coroutines under Swift frames.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const pinned = b.option(bool, "pinned", "zio's pinned scheduling in place of work stealing") orelse false;
    const zio = b.dependency("zio", .{ .target = target, .optimize = optimize });
    const options = b.addOptions();
    options.addOption(bool, "pinned", pinned);
    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    root.addImport("zio", zio.module("zio"));
    root.addOptions("build_options", options);
    root.addCSourceFile(.{ .file = b.path("src/shim.c"), .flags = &.{"-O2"} });
    const lib = b.addLibrary(.{ .name = "host", .root_module = root, .linkage = .static });
    lib.bundle_compiler_rt = true;
    b.installArtifact(lib);
}
