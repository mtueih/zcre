const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Expose the library as the `zcre` module to package consumers.
    const zcre_module = b.addModule("zcre", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    const test_step = b.step("test", "Run zcre tests");

    // White-box unit tests, kept inline next to the code under test.
    const unit_module = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const unit_tests = b.addTest(.{ .root_module = unit_module });
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);

    // Black-box unit tests in tests/functional-tests/ consume the library through the
    // public `zcre` module, exactly as package consumers do; they double as
    // usage documentation.  The suite is split into several small executables
    // instead of one: every test instantiates full comptime-compiled regexes,
    // and a single unit containing all of them pushes the ReleaseFast compiler
    // memory peak past what CI runners provide.  Smaller units keep every
    // optimize mode testable.
    const api_test_roots = [_][]const u8{
        "tests/functional-tests/syntax.zig",
        "tests/functional-tests/pcre2.zig",
        "tests/functional-tests/unicode.zig",
        "tests/functional-tests/unicode_ucp.zig",
        "tests/functional-tests/unicode_props.zig",
        "tests/functional-tests/unicode_props2.zig",
        "tests/functional-tests/captures.zig",
        "tests/functional-tests/nullable_parity.zig",
        "tests/functional-tests/runtime.zig",
        "tests/functional-tests/cookbook.zig",
    };
    for (api_test_roots) |root| {
        const test_module = b.createModule(.{
            .root_source_file = b.path(root),
            .target = target,
            .optimize = optimize,
        });
        test_module.addImport("zcre", zcre_module);
        const test_binary = b.addTest(.{ .root_module = test_module });
        const run_tests = b.addRunArtifact(test_binary);
        test_step.dependOn(&run_tests.step);
        // Note: the default step intentionally does NOT depend on the test
        // runs.  A plain `zig build` compiles the artifacts and re-uses the
        // cached library; it never pays the full test-suite cost.  CI and
        // local runs that want the suite invoke `zig build test`, which wires
        // up every root above.  This keeps the default build cheap and
        // decouples "build the library" from "run the tests".
    }

    // Capture dumper used by tests/differential-tests/differential.py against a
    // PCRE2 reference dumper (tests/differential-tests/pcre2_dump.c).
    // Built in-place next to the test directory so no artifacts land at the
    // repo root.
    const dump_module = b.createModule(.{
        .root_source_file = b.path("tests/differential-tests/dump.zig"),
        .target = target,
        .optimize = optimize,
    });
    dump_module.addImport("zcre", zcre_module);
    const dump_binary = b.addExecutable(.{ .name = "zcre-dump", .root_module = dump_module });
    b.installArtifact(dump_binary, .{
        .destination = b.path("tests/differential-tests"),
    });
    const dump_step = b.step("dump", "Build the capture dumper for the differential test");
    dump_step.dependOn(&dump_binary.step);

    // Benchmark binary; workload-matched against tests/benchmark-tests/ctre_bench.cpp.
    // Built in-place next to the test directory for the same reason.
    const bench_module = b.createModule(.{
        .root_source_file = b.path("tests/benchmark-tests/bench.zig"),
        .target = target,
        .optimize = optimize,
    });
    bench_module.addImport("zcre", zcre_module);
    const bench_binary = b.addExecutable(.{ .name = "zcre-bench", .root_module = bench_module });
    b.installArtifact(bench_binary, .{
        .destination = b.path("tests/benchmark-tests"),
    });
    const bench_step = b.step("bench", "Build the zcre benchmark binary");
    bench_step.dependOn(&bench_binary.step);
}
