const std = @import("std");

/// What the host would link if it used `zio.coro` alone (the context
/// switch, the stacks and their growth handler) under a wait of its own:
/// built only to list its undefined symbols and its size.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const zio = b.dependency("zio", .{ .target = target, .optimize = optimize });
    const root = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize, .link_libc = true, .strip = true });
    root.addImport("zio", zio.module("zio"));
    const lib = b.addLibrary(.{ .name = "coroonly", .root_module = root, .linkage = .static });
    lib.bundle_compiler_rt = false;
    b.installArtifact(lib);
}
