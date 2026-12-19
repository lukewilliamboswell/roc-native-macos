const std = @import("std");

/// SPIKE (spike/REPORT.md, stage C): the Zig layer of the host, an archive
/// scripts/build.roc joins with the Swift objects in libhost.a.
///   zig build -Doptimize=ReleaseFast -Dtarget=aarch64-macos.15.0 [-Dpinned=true]
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const pinned = b.option(bool, "pinned", "zio's pinned scheduling in place of work stealing") orelse false;
    const zio = b.dependency("zio", .{ .target = target, .optimize = optimize });
    const options = b.addOptions();
    options.addOption(bool, "pinned", pinned);
    const root = b.createModule(.{
        .root_source_file = b.path("src/zl.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = true,
    });
    root.addImport("zio", zio.module("zio"));
    root.addOptions("build_options", options);
    const lib = b.addLibrary(.{ .name = "zl", .root_module = root, .linkage = .static });
    // Not bundled: Zig's compiler_rt also defines cos, sin, exp2, log10 and
    // the stack protector's symbols, which would replace libSystem's for the
    // whole host.
    lib.bundle_compiler_rt = false;
    b.installArtifact(lib);
}
