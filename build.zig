const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Expose the library as the `zcre` module to package consumers.
    const zcre_module = b.addModule("zcre", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    const test_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    const test_binary = b.addTest(.{ .root_module = test_module });
    const run_tests = b.addRunArtifact(test_binary);

    const test_step = b.step("test", "Run zcre tests");
    test_step.dependOn(&run_tests.step);
    b.default_step.dependOn(&run_tests.step);

    // Capture dumper used by tools/differential.py against a PCRE2 reference
    // dumper (tools/pcre2_dump.c).
    const dump_module = b.createModule(.{
        .root_source_file = b.path("src/dump.zig"),
        .target = target,
        .optimize = optimize,
    });
    const dump_binary = b.addExecutable(.{ .name = "zcre-dump", .root_module = dump_module });
    const install_dump = b.addInstallArtifact(dump_binary, .{});
    const dump_step = b.step("dump", "Build the capture dumper for the differential test");
    dump_step.dependOn(&install_dump.step);

    // Benchmark binary; workload-matched against bench/ctre_bench.cpp.
    const bench_module = b.createModule(.{
        .root_source_file = b.path("bench/bench.zig"),
        .target = target,
        .optimize = optimize,
    });
    bench_module.addImport("zcre", zcre_module);
    const bench_binary = b.addExecutable(.{ .name = "zcre-bench", .root_module = bench_module });
    const install_bench = b.addInstallArtifact(bench_binary, .{});
    const bench_step = b.step("bench", "Build the zcre benchmark binary");
    bench_step.dependOn(&install_bench.step);
}
