//! Standalone build for the differential-test harness.
//!
//! This build is intentionally decoupled from the root `build.zig` so that
//! the differential test harness can be moved, deleted, or restructured
//! without touching the library's build definition. It consumes `zcre`
//! through the Zig package manager (a path dependency declared in
//! `build.zig.zon`), which mirrors how an external consumer would use
//! the library.
//!
//! Steps:
//!   zig build diff           — run the full differential test
//!   zig build pattern-validate — check all patterns compile with PCRE2
//!   zig build result-publish — publish results (README + website)
//!
//! The diff runner (src/main.zig) reads the catalog in data/patterns.zig,
//! compiles one probe per pattern, and compares results against PCRE2
//! in-process (the oracle is linked directly into the runner — no dumper
//! subprocess). Results are written to result/differential-result.json.
//! tools/result_publisher.zig turns that JSON into the summary marker blocks
//! and the full report files.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zcre_dep = b.dependency("zcre", .{});
    const zcre = zcre_dep.module("zcre");
    _ = zcre; // probes import zcre by source path (see diff_options below)

    // --- PCRE2 (the oracle), compiled from the fetched 10.49 sources ---
    // The tarball ships only templates (pcre2.h.generic, config-cmake.h.in,
    // pcre2_chartables.c.dist), and upstream's own bundled build.zig targets
    // older Zig versions, so the (small) build recipe lives here. The source
    // tree is version-locked by the dependency hash in build.zig.zon.
    const pcre2_dep = b.dependency("pcre2", .{});
    // The release tarball wraps everything in a top-level pcre2-10.49/
    // directory, which the package manager preserves.
    const pcre2_root = pcre2_dep.path("pcre2-10.49");
    const pcre2_src = pcre2_root.path(b, "src");

    // pcre2.h is generated from the shipped generic copy.
    const pcre2_h_dir = b.addWriteFiles();
    _ = pcre2_h_dir.addCopyFile(pcre2_root.path(b, "src/pcre2.h.generic"), "pcre2.h");

    // config.h, from the CMake template. Values mirror upstream's own
    // build.zig: 8-bit only, Unicode on, JIT off.
    const rt = target.result;
    const is_unix = rt.os.tag != .windows;
    const pcre2_config = b.addConfigHeader(.{
        .style = .{ .cmake = pcre2_root.path(b, "src/config-cmake.h.in") },
        .include_path = "config.h",
    }, .{
        .HAVE_ASSERT_H = true,
        .HAVE_DIRENT_H = is_unix or rt.isMinGW(),
        .HAVE_SYS_STAT_H = true,
        .HAVE_SYS_TYPES_H = true,
        .HAVE_UNISTD_H = is_unix or rt.isMinGW(),
        .HAVE_WINDOWS_H = rt.os.tag == .windows,
        .HAVE_MEMFD_CREATE = rt.isMuslLibC() or rt.isGnuLibC() or rt.isFreeBSDLibC(),
        .HAVE_SECURE_GETENV = rt.isMuslLibC() or rt.isGnuLibC() or rt.isFreeBSDLibC(),
        .HAVE_SETRLIMIT = is_unix and !rt.isMinGW(),
        .HAVE_BUILTIN_MUL_OVERFLOW = true,
        .HAVE_BUILTIN_UNREACHABLE = true,
        .HAVE_ATTRIBUTE_UNINITIALIZED = true,
        .SUPPORT_PCRE2_8 = true,
        .SUPPORT_UNICODE = true,
        .SUPPORT_JIT = false,
        .PCRE2_EXPORT = "__attribute__ ((visibility (\"default\")))",
        .PCRE2_LINK_SIZE = 2,
        .PCRE2_PARENS_NEST_LIMIT = 250,
        .PCRE2_HEAP_LIMIT = 20000000,
        .PCRE2_MAX_VARLOOKBEHIND = 255,
        .PCRE2_MATCH_LIMIT = 10000000,
        .PCRE2_MATCH_LIMIT_DEPTH = "MATCH_LIMIT",
        .PCRE2GREP_BUFSIZE = 20480,
        .PCRE2GREP_MAX_BUFSIZE = 1048576,
        .NEWLINE_DEFAULT = 2,
    });

    const pcre2_lib_mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
    });
    pcre2_lib_mod.addCMacro("HAVE_CONFIG_H", "");
    pcre2_lib_mod.addCMacro("PCRE2_CODE_UNIT_WIDTH", "8");
    pcre2_lib_mod.addCMacro("PCRE2_STATIC", "");
    pcre2_lib_mod.addConfigHeader(pcre2_config);
    pcre2_lib_mod.addIncludePath(pcre2_h_dir.getDirectory());
    pcre2_lib_mod.addIncludePath(pcre2_src);
    pcre2_lib_mod.addCSourceFile(.{
        .file = b.addWriteFiles().addCopyFile(pcre2_root.path(b, "src/pcre2_chartables.c.dist"), "pcre2_chartables.c"),
        .flags = &.{"-fvisibility=hidden"},
    });
    pcre2_lib_mod.addCSourceFiles(.{
        .root = pcre2_src,
        .files = &.{
            "pcre2_auto_possess.c",
            "pcre2_chkdint.c",
            "pcre2_compile.c",
            "pcre2_compile_cgroup.c",
            "pcre2_compile_class.c",
            "pcre2_config.c",
            "pcre2_context.c",
            "pcre2_convert.c",
            "pcre2_dfa_match.c",
            "pcre2_error.c",
            "pcre2_extuni.c",
            "pcre2_find_bracket.c",
            "pcre2_jit_compile.c",
            "pcre2_maketables.c",
            "pcre2_match.c",
            "pcre2_match_data.c",
            "pcre2_match_next.c",
            "pcre2_newline.c",
            "pcre2_ord2utf.c",
            "pcre2_pattern_info.c",
            "pcre2_script_run.c",
            "pcre2_serialize.c",
            "pcre2_string_utils.c",
            "pcre2_study.c",
            "pcre2_substitute.c",
            "pcre2_substring.c",
            "pcre2_tables.c",
            "pcre2_ucd.c",
            "pcre2_valid_utf.c",
            "pcre2_xclass.c",
        },
        .flags = &.{"-fvisibility=hidden"},
    });

    const pcre2_lib = b.addLibrary(.{
        .name = "pcre2-8",
        .root_module = pcre2_lib_mod,
        .linkage = .static,
    });

    // pcre2.h is translated to Zig at build time (@cImport was removed from
    // the language in Zig 0.17). The shim root is generated here: PCRE2
    // requires exactly one code-unit width before including pcre2.h, and
    // PCRE2_STATIC matches the static linkage above (on Windows it keeps
    // PCRE2_EXP_DECL from expanding to __declspec(dllimport)).
    const pcre2_import_h = b.addWriteFiles().add("pcre2_import.h",
        \\#define PCRE2_CODE_UNIT_WIDTH 8
        \\#define PCRE2_STATIC
        \\#include <pcre2.h>
        \\
    );
    const pcre2_translate = b.addTranslateC(.{
        .root_source_file = pcre2_import_h,
        .target = target,
        .optimize = optimize,
    });
    pcre2_translate.addIncludePath(pcre2_h_dir.getDirectory());
    const pcre2_module = pcre2_translate.createModule();

    // --- catalog + presentation tables (data, not code) ---
    // One module rooted at `data/data.zig`, which re-exports the three tables.
    // Zig only imports files inside the importing module's own root directory,
    // so `src/` and `tools/` cannot reach `../data/` on their own; the
    // aggregate gives them a single `@import("data")` entry point.
    const data_module = b.createModule(.{
        .root_source_file = b.path("data/data.zig"),
        .target = target,
        .optimize = .ReleaseFast,
    });

    // --- diff runner ---
    // Always ReleaseFast: the runner is a tool, not the code under test, and a
    // Debug build would report harmless exit-time leaks from its allocator.
    const diff_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = .ReleaseFast,
    });

    const diff_binary = b.addExecutable(.{
        .name = "diff",
        .root_module = diff_module,
    });

    // Bake the path to the zcre library source into the runner so generated
    // probes can import it (`-Mzcre=<path>`), independent of where the
    // runner executable itself ends up in the cache.
    const diff_options = b.addOptions();
    diff_options.addOption([]const u8, "zcre_root", zcre_dep.builder.root.joinString(b.allocator, "src/root.zig") catch @panic("OOM"));
    // Bake the compiler that is running this build (absolute, as the build
    // runner received it) so probes are compiled by the very same binary.
    // Relying on `zig` from PATH could pick a different version, or none.
    diff_options.addOption([]const u8, "zig_exe", b.graph.zig_exe);
    diff_module.addOptions("build_options", diff_options);

    diff_module.addImport("data", data_module);
    diff_module.addImport("pcre2", pcre2_module);
    diff_module.linkLibrary(pcre2_lib);
    diff_module.link_libc = true;

    const diff_step = b.step("diff", "Run differential tests against PCRE2");
    const diff_run = b.addRunArtifact(diff_binary);
    diff_run.addPassthruArgs();
    diff_step.dependOn(&diff_run.step);

    // --- pattern-validate (maintenance tool, links PCRE2) ---
    // Like the other two tools, always ReleaseFast: this is a batch tool run
    // over all the cases, not something to debug in Debug mode.
    const pattern_validate_module = b.createModule(.{
        .root_source_file = b.path("tools/patterns_validator.zig"),
        .target = target,
        .optimize = .ReleaseFast,
    });

    pattern_validate_module.addImport("data", data_module);
    pattern_validate_module.addImport("pcre2", pcre2_module);
    pattern_validate_module.linkLibrary(pcre2_lib);
    pattern_validate_module.link_libc = true;

    const pattern_validate_binary = b.addExecutable(.{
        .name = "pattern-validate",
        .root_module = pattern_validate_module,
    });

    const pattern_validate_step = b.step("pattern-validate", "Validate catalog patterns against PCRE2");
    const pattern_validate_run = b.addRunArtifact(pattern_validate_binary);
    pattern_validate_step.dependOn(&pattern_validate_run.step);

    // --- result-publish (pure Zig, no PCRE2 link) ---
    // Turns result/differential-result.json into the brief marker blocks (README +
    // website) and the full report files. A tool, so ReleaseFast as well.
    const result_publisher_module = b.createModule(.{
        .root_source_file = b.path("tools/result_publisher.zig"),
        .target = target,
        .optimize = .ReleaseFast,
    });
    result_publisher_module.addImport("data", data_module);

    const result_publisher_binary = b.addExecutable(.{
        .name = "result-publish",
        .root_module = result_publisher_module,
    });
    const result_publisher_step = b.step("result-publish", "Publish differential results into README and website");
    const result_publisher_run = b.addRunArtifact(result_publisher_binary);
    result_publisher_run.addPassthruArgs();
    result_publisher_step.dependOn(&result_publisher_run.step);
}
