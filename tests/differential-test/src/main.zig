//! Differential test runner: zcre (comptime-compiled probes) vs PCRE2
//! (in-process oracle, linked directly into this binary — no subprocess).
//!
//! For every pattern in data/patterns.zig (grouped by syntax category):
//!   1. Generate a probe.zig embedding the pattern as a comptime constant.
//!   2. `zig build-exe` the probe. A non-zero exit is data (compile_error),
//!      not a runner failure — zcre rejects patterns at comptime, which the
//!      report tracks as its own category. The PCRE2 oracle still runs on
//!      every input of a rejected pattern, so parity rejections (patterns
//!      PCRE2 also refuses) show up as consistent rows.
//!   3. On success, run the probe once per input (input arrives via stdin,
//!      i.e. the runtime engine path — the real usage scenario).
//!   4. Evaluate the same input with the PCRE2 oracle in-process and compare.
//!
//! Output: result/differential-result.json + a console summary. Each row
//! carries the category index and the case's position inside that category —
//! coordinates, not prose — so the publish layer can group the rows and resolve
//! the labels of either locale from the catalog without re-importing it.
//!
//! Usage:
//!   zig build diff -- [--output <results.json>] [--jobs <n>] [--mem-per-job <MiB>] [pattern-substring-filter]
//!
//! `--jobs` caps how many probes compile concurrently (default: half the CPU
//! count). The cap exists for the dev machine's sake: each probe is a separate
//! `zig build-exe`, and letting all of them run at once saturates memory and
//! the linker. `--jobs` is a ceiling only: the width of every batch is also
//! limited by the free physical memory at that moment (`--mem-per-job` is the
//! assumed per-probe peak, default 768 MiB), so a machine that is busy with
//! something else is never handed more probes than it can hold. Use
//! `--jobs 1` to make a run barely noticeable.
//!
//! Every successful probe binary is also kept in
//! `.zig-cache/differential/memo`, keyed by the generated probe source and a
//! hash of the zcre source tree. A rerun therefore only recompiles the probes
//! whose pattern or engine sources actually changed — the rest are reused
//! as-is, which turns a repeat run from minutes into seconds and skips the
//! memory and linker load entirely. Rejected patterns are cached the same way
//! (their compiler message), so both halves of the catalog are incremental.
//! The memo is pruned to the current tree hash and Zig version on every run
//! (~2.6 MiB per probe, ~650 MiB for the whole catalog).
//!
//! Exit code is 0 whenever the pipeline itself ran and the JSON was written.
//! Every row outcome — consistent, mismatch, compile_error, engine errors —
//! is data recorded in the report and never affects the exit code: the suite
//! exists to *produce* data. Only real runner failures (see fatal) exit
//! non-zero.
//!
//! Result format (both engines): "OK <s0> <e0> ..." ("-1 -1" for unset
//! capture groups) | "NO" (no match) | "ERR" (PCRE2 compile failure).

const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const patterns = @import("data").patterns;

// PCRE2 headers, translated at build time (see build.zig; @cImport no
// longer exists as of Zig 0.17 — translate-c moved into the build system).
const pcre2 = @import("pcre2");

const Result = enum { consistent, mismatch, compile_error, pcre2_error, zcre_error };

/// Run provenance recorded next to the results. Deliberately small: when the
/// run happened, on what kind of machine, against which oracle. Publishing is
/// open to any origin (dev machine or CI); the signature line distinguishes
/// them, and it is supplied at publish time, not baked in here.
const Meta = struct {
    os: []const u8,
    arch: []const u8,
    zig: []const u8,
    pcre2: []const u8,
    generated: []const u8,
};

const CaseResult = struct {
    index: usize,
    category: usize,
    /// Position of the case inside its category (labels are looked up by it).
    case_index: usize,
    pattern: []const u8,
    input: []const u8,
    mode: patterns.Mode,
    result: Result,
    pcre2_output: []const u8 = "",
    zcre_output: []const u8 = "",
    compile_error_msg: []const u8 = "",
};

/// One catalog case flattened with its position: global index (row order),
/// category index (report grouping) and position inside that category (label
/// lookup).
const FlatCase = struct {
    case: patterns.Case,
    category: usize,
    case_index: usize,
};

fn flatCases() [patterns.total]FlatCase {
    var out: [patterns.total]FlatCase = undefined;
    var i: usize = 0;
    for (patterns.groups, 0..) |group, cat| {
        for (group, 0..) |case, ci| {
            out[i] = .{ .case = case, .category = cat, .case_index = ci };
            i += 1;
        }
    }
    return out;
}

const flat_cases = flatCases();

/// Shared state across the per-case tasks. Each task owns exactly one slot
/// of `case_rows`, so no locking is needed on the results themselves.
const Ctx = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    zcre_root: []const u8,
    work_dir: []const u8,
    case_rows: []std.ArrayList(CaseResult),
    failed: std.atomic.Value(bool) = .init(false),
    /// Content hash of the zcre source tree, or null when hashing failed (the
    /// memo is then disabled and every probe is compiled as before).
    zcre_hash: ?[32]u8 = null,
    /// Directory holding this run's reused probe binaries, keyed by the zcre
    /// tree hash; null when the memo is disabled.
    memo_dir: ?std.Io.Dir = null,
    /// Path of `memo_dir`, needed to spawn a memoized probe.
    memo_dir_path: []const u8 = "",
    memo_hits: std.atomic.Value(usize) = .init(0),
};

var g_io: std.Io = undefined;

/// Memory one probe compile is assumed to peak at, in bytes. A Debug
/// `zig build-exe` of the zcre module plus the link peaks around 320 MiB on
/// the dev machine; the rest is headroom for cold caches and for probes that
/// instantiate deeper comptime paths. The number only drives admission (see
/// batchWidth), so pessimism costs throughput, never correctness.
/// `--mem-per-job <MiB>` overrides it.
var mem_per_job_bytes: u64 = 768 * 1024 * 1024;

/// Width of the next batch: the `--jobs` ceiling, further limited by how many
/// probes the free physical memory can hold at `mem_per_job_bytes` each. A
/// third of the free memory is always left to the rest of the desktop.
fn batchWidth(gpa: std.mem.Allocator, io: std.Io, ceiling: usize) usize {
    const free = freeMemoryBytes(gpa, io) orelse return ceiling;
    const budget = free - free / 3;
    const fits = budget / mem_per_job_bytes;
    const capped: u64 = @min(fits, @as(u64, @intCast(ceiling)));
    return @intCast(@max(1, capped));
}

/// Free physical memory in bytes, or null where asking is not cheap (callers
/// then fall back to the CPU-derived ceiling). Windows asks
/// GlobalMemoryStatusEx; Linux reads MemAvailable from /proc/meminfo; other
/// platforms return null.
fn freeMemoryBytes(gpa: std.mem.Allocator, io: std.Io) ?u64 {
    switch (builtin.os.tag) {
        .windows => {
            var status: MEMORYSTATUSEX = std.mem.zeroes(MEMORYSTATUSEX);
            status.dwLength = @sizeOf(MEMORYSTATUSEX);
            if (GlobalMemoryStatusEx(&status) == 0) return null;
            return status.ullAvailPhys;
        },
        .linux => {
            const text = std.Io.Dir.cwd().readFileAlloc(io, "/proc/meminfo", gpa, .limited(64 << 10)) catch return null;
            defer gpa.free(text);
            const marker = "MemAvailable:";
            const at = std.mem.indexOf(u8, text, marker) orelse return null;
            const rest = std.mem.trimStart(u8, text[at + marker.len ..], " \t");
            const end = std.mem.indexOfAny(u8, rest, " \t\r\n") orelse rest.len;
            const kib = std.fmt.parseInt(u64, rest[0..end], 10) catch return null;
            return kib * 1024;
        },
        else => return null,
    }
}

/// SHA-256 over every .zig/.zon file under `root`, in sorted path order, so
/// any source edit invalidates the probe memo. Returns an error (and the
/// caller disables the memo) rather than aborting the run: hashing is an
/// optimisation, not a requirement.
fn hashZcreTree(gpa: std.mem.Allocator, io: std.Io, root: []const u8) ![32]u8 {
    const dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
    defer dir.close(io);

    var walker = try dir.walk(gpa);
    defer walker.deinit();

    var paths: std.ArrayList([]const u8) = .empty;
    defer {
        for (paths.items) |p| gpa.free(p);
        paths.deinit(gpa);
    }
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.path, ".zig") and !std.mem.endsWith(u8, entry.path, ".zon")) continue;
        try paths.append(gpa, try gpa.dupe(u8, entry.path));
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);

    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    for (paths.items) |rel| {
        const full = try std.fs.path.join(gpa, &.{ root, rel });
        defer gpa.free(full);
        const text = try std.Io.Dir.cwd().readFileAlloc(io, full, gpa, .limited(8 << 20));
        defer gpa.free(text);
        hasher.update(rel);
        hasher.update("\x00");
        hasher.update(text);
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}

const MEMORYSTATUSEX = extern struct {
    dwLength: u32,
    dwMemoryLoad: u32,
    ullTotalPhys: u64,
    ullAvailPhys: u64,
    ullTotalPageFile: u64,
    ullAvailPageFile: u64,
    ullTotalVirtual: u64,
    ullAvailVirtual: u64,
    ullAvailExtendedVirtual: u64,
};

extern "kernel32" fn GlobalMemoryStatusEx(lpBuffer: *MEMORYSTATUSEX) callconv(.winapi) i32;

pub fn main(init: std.process.Init) !void {
    g_io = init.io;
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var output_path: ?[]const u8 = null;
    var filter: ?[]const u8 = null;
    var jobs: usize = 0;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--output")) {
            i += 1;
            if (i >= args.len) fatal("missing value for --output", .{});
            output_path = args[i];
        } else if (std.mem.eql(u8, arg, "--jobs")) {
            i += 1;
            if (i >= args.len) fatal("missing value for --jobs", .{});
            jobs = std.fmt.parseInt(usize, args[i], 10) catch fatal("bad --jobs value: {s}", .{args[i]});
        } else if (std.mem.eql(u8, arg, "--mem-per-job")) {
            i += 1;
            if (i >= args.len) fatal("missing value for --mem-per-job", .{});
            const mib = std.fmt.parseInt(u64, args[i], 10) catch fatal("bad --mem-per-job value: {s}", .{args[i]});
            mem_per_job_bytes = mib * 1024 * 1024;
        } else if (!std.mem.startsWith(u8, arg, "-")) {
            filter = arg;
        } else {
            fatal("unknown option: {s}", .{arg});
        }
    }
    if (jobs == 0) {
        // Half the CPU count by default: enough to keep the suite fast, few
        // enough that a full run stays usable on the dev machine (each task
        // is a `zig build-exe` child with its own thread pool).
        const cpus = std.Thread.getCpuCount() catch 4;
        jobs = @max(2, cpus / 2);
    }

    var buf: [1024]u8 = undefined;
    var w = std.Io.File.stdout().writer(io, &buf);
    const stdout = &w.interface;

    // Locate the zcre source (path baked in at build time) and a work dir.
    // Paths are resolved against the cwd, which `zig build` sets to the
    // directory containing this build.zig (tests/differential-test).
    var cwd_buf: [std.fs.max_path_bytes]u8 = undefined;
    const cwd_len = try std.Io.Dir.cwd().realPath(io, &cwd_buf);
    const cwd = cwd_buf[0..cwd_len];
    const zcre_root = try std.fs.path.resolveAlloc(gpa, &.{ cwd, build_options.zcre_root });
    const work_dir = try std.fs.path.resolveAlloc(gpa, &.{ cwd, ".zig-cache", "differential" });
    try std.Io.Dir.cwd().createDirPath(io, work_dir);

    // Incremental reuse: probes are content-addressed by the zcre source tree
    // plus the probe source, so a run only recompiles what actually changed.
    // A probe is ~2.6 MiB, so the memo is pruned to the current tree hash and
    // Zig version at the start of every run: it stays bounded (~650 MiB for
    // the whole catalog) and no binary from another engine or compiler
    // revision can ever be reused.
    var zcre_hash: ?[32]u8 = null;
    var memo_dir_handle: ?std.Io.Dir = null;
    var memo_dir_path: []const u8 = "";
    // zcre_root is the library entry point (src/root.zig), so the tree to
    // hash is its directory.
    const zcre_src_dir = std.fs.path.dirname(zcre_root) orelse zcre_root;
    if (hashZcreTree(gpa, io, zcre_src_dir)) |h| {
        zcre_hash = h;
        const memo_root = try std.fs.path.join(gpa, &.{ work_dir, "memo" });
        try std.Io.Dir.cwd().createDirPath(io, memo_root);
        const hex = std.fmt.bytesToHex(h, .lower);
        // Probe compatibility also depends on the compiler: a Zig upgrade can
        // change comptime behaviour, so its version is part of the key.
        const zig_ver = try std.fmt.allocPrint(gpa, "{d}.{d}.{d}", .{
            builtin.zig_version.major, builtin.zig_version.minor, builtin.zig_version.patch,
        });
        const keep = try std.fmt.allocPrint(gpa, "{s}-{s}", .{ hex[0..16], zig_ver });
        // Prune trees from earlier engine revisions: their binaries can never
        // be reused, and keeping them would grow the memo without bound.
        if (std.Io.Dir.cwd().openDir(io, memo_root, .{ .iterate = true })) |dir| {
            defer dir.close(io);
            var it = dir.iterate();
            while (it.next(io) catch null) |entry| {
                if (entry.kind != .directory) continue;
                if (std.mem.eql(u8, entry.name, keep)) continue;
                dir.deleteTree(io, entry.name) catch {};
            }
        } else |_| {}
        const current = try std.fs.path.join(gpa, &.{ memo_root, keep });
        try std.Io.Dir.cwd().createDirPath(io, current);
        memo_dir_path = current;
        memo_dir_handle = std.Io.Dir.cwd().openDir(io, current, .{}) catch |err| blk: {
            try stdout.print("memo: cannot open {s} ({s})\n", .{ current, @errorName(err) });
            break :blk null;
        };
    } else |err| {
        try stdout.print("memo disabled: cannot hash the zcre tree ({s})\n", .{@errorName(err)});
    }

    // Probe compilation dominates wall time (~tens of seconds per pattern),
    // so cases are dispatched as tasks onto the Io thread pool in batches of
    // `jobs`. The batch cap matters as much as the parallelism: dispatching
    // one task per case lets every `zig build-exe` child (each with its own
    // thread pool) run at once, which floods memory and the linker and makes
    // the host unusable for anything else. Each task owns one case_rows
    // slot; merging in cases order keeps the output deterministic.
    const case_rows = try gpa.alloc(std.ArrayList(CaseResult), flat_cases.len);
    for (case_rows) |*rows| rows.* = .empty;

    var ctx: Ctx = .{
        .gpa = gpa,
        .io = io,
        .zcre_root = zcre_root,
        .work_dir = work_dir,
        .case_rows = case_rows,
        .zcre_hash = zcre_hash,
        .memo_dir = memo_dir_handle,
        .memo_dir_path = memo_dir_path,
    };

    var selected: std.ArrayList(usize) = .empty;
    for (flat_cases, 0..) |fc, idx| {
        if (filter) |f| {
            if (std.mem.indexOf(u8, fc.case.pattern, f) == null) continue;
        }
        try selected.append(gpa, idx);
    }
    try stdout.print("running {d} cases, up to {d} at a time (memory-adaptive)\n", .{ selected.items.len, jobs });
    try stdout.flush();
    // Admission control, batch by batch: `jobs` is only the ceiling. Each
    // batch's width is recomputed from the memory free *right now*, so a
    // desktop that shrinks mid-run (browser growing, another build starting)
    // narrows the suite instead of pushing it into swap. Batches are the
    // adaptation granularity: probes already compiling are not stopped.
    var start: usize = 0;
    while (start < selected.items.len) {
        const width = batchWidth(gpa, io, jobs);
        const end = @min(start + width, selected.items.len);
        if (freeMemoryBytes(gpa, io)) |free| {
            try stdout.print("  batch [{d}..{d}) width {d}, free {d} MiB\n", .{ start, end, width, free / (1 << 20) });
        } else {
            try stdout.print("  batch [{d}..{d}) width {d}\n", .{ start, end, width });
        }
        try stdout.flush();
        var group: std.Io.Group = .init;
        for (selected.items[start..end]) |idx| group.async(io, runCaseTask, .{ &ctx, idx });
        try group.await(io);
        if (ctx.failed.load(.acquire)) break;
        start = end;
    }
    if (ctx.failed.load(.acquire)) fatal("runner error in a task (see stderr)", .{});
    if (ctx.memo_hits.load(.monotonic) > 0) {
        try stdout.print("memo: reused {d} of {d} cases\n", .{ ctx.memo_hits.load(.monotonic), selected.items.len });
        try stdout.flush();
    }

    var results: std.ArrayList(CaseResult) = .empty;
    for (case_rows) |*rows| try results.appendSlice(gpa, rows.items);

    const meta = try collectMeta(gpa, io);
    const out_path = output_path orelse
        try std.fs.path.resolveAlloc(gpa, &.{ cwd, "result", "differential-result.json" });
    // The suite's own output directory (git-ignored). `--output` may name any
    // path; create its parent too so a fresh checkout works unattended.
    if (std.fs.path.dirname(out_path)) |out_dir| try std.Io.Dir.cwd().createDirPath(io, out_dir);
    try writeJson(gpa, io, out_path, meta, results.items, stdout);
    try printSummary(stdout, results.items);
    try stdout.flush();

    // Deliberately no exit code for data: mismatches, engine errors and
    // compile-time rejections are the *output* of this suite. The process
    // exits 0 here — the pipeline ran and the JSON was written. Real runner
    // failures already went through fatal() above.
}

fn fatal(comptime fmt: []const u8, args: anytype) noreturn {
    var msg_buf: [512]u8 = undefined;
    const msg = std.fmt.bufPrint(&msg_buf, fmt, args) catch "fatal error";
    std.Io.File.stderr().writeStreamingAll(g_io, msg) catch {};
    std.process.exit(2);
}

/// Gather run provenance: when, on what kind of machine, against which
/// oracle. The linked PCRE2 reports its own version, so the oracle identity
/// comes from the library itself rather than an assumption. Origin (dev vs
/// CI) is deliberately NOT recorded here — publishing is open to any origin,
/// and the signature line is supplied at publish time.
fn collectMeta(gpa: std.mem.Allocator, io: std.Io) !Meta {
    // Oracle version straight from the linked library. The returned length
    // includes the terminating NUL; the string may be shorter than that.
    const pcre2_version: []const u8 = blk: {
        var vbuf: [128]u8 = undefined;
        const len = pcre2.pcre2_config_8(pcre2.PCRE2_CONFIG_VERSION, &vbuf);
        if (len > 0 and len <= vbuf.len) {
            const raw = vbuf[0..@intCast(len)];
            const str = raw[0 .. std.mem.indexOfScalar(u8, raw, 0) orelse raw.len];
            break :blk try gpa.dupe(u8, str);
        }
        break :blk "unknown";
    };

    return .{
        .os = @tagName(builtin.os.tag),
        .arch = @tagName(builtin.cpu.arch),
        .zig = try std.fmt.allocPrint(gpa, "{d}.{d}.{d}", .{
            builtin.zig_version.major, builtin.zig_version.minor, builtin.zig_version.patch,
        }),
        .pcre2 = pcre2_version,
        .generated = try formatUtcTimestamp(gpa, io),
    };
}

/// "YYYY-MM-DDTHH:MM:SSZ" from the real-time clock, without any external
/// dependency (std.time.epoch does the calendar math).
fn formatUtcTimestamp(gpa: std.mem.Allocator, io: std.Io) ![]const u8 {
    const secs: u64 = @intCast(std.Io.Timestamp.now(io, .real).toSeconds());
    const es = std.time.epoch.EpochSeconds{ .secs = secs };
    const year_day = es.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_secs = es.getDaySeconds();
    return std.fmt.allocPrint(gpa, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        year_day.year,
        month_day.month.numeric(),
        month_day.day_index + 1,
        day_secs.getHoursIntoDay(),
        day_secs.getMinutesIntoHour(),
        day_secs.getSecondsIntoMinute(),
    });
}

/// Group.async requires `Cancelable!void` and swallows other errors, so a
/// real failure is recorded in ctx.failed and reported on stderr here.
fn runCaseTask(ctx: *Ctx, idx: usize) std.Io.Cancelable!void {
    const fc = flat_cases[idx];
    runCase(ctx, fc, idx) catch |err| {
        if (err == error.Canceled) return error.Canceled;
        _ = ctx.failed.swap(true, .acq_rel);
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "case {d} ({s}) failed: {s}\n", .{
            idx, fc.case.pattern, @errorName(err),
        }) catch "case failed\n";
        std.Io.File.stderr().writeStreamingAll(ctx.io, msg) catch {};
    };
}

fn runCase(ctx: *Ctx, fc: FlatCase, idx: usize) !void {
    const gpa = ctx.gpa;
    const io = ctx.io;
    const rows = &ctx.case_rows[idx];
    const case = fc.case;
    const category = fc.category;
    const case_index = fc.case_index;
    const exe_suffix: []const u8 = if (builtin.os.tag == .windows) ".exe" else "";

    // 1. Generate the probe source with the pattern baked in at comptime.
    const src = generateProbeSource(gpa, case.pattern);
    const probe_name = try std.fmt.allocPrint(gpa, "probe_{d}", .{idx});

    // 1a. Content-addressed reuse: the probe binary depends only on the zcre
    //     tree (already hashed, see hashZcreTree) and this source text, so a
    //     hit skips the compiler entirely — the point of the memo, because a
    //     single `zig build-exe` costs seconds and hundreds of MiB.
    var memo_name: ?[]const u8 = null;
    var memo_err_name: ?[]const u8 = null;
    var probe_exe: ?[]const u8 = null;
    if (ctx.zcre_hash) |zh| {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update(&zh);
        hasher.update("\x00");
        hasher.update(src);
        var digest: [32]u8 = undefined;
        hasher.final(&digest);
        const hex = std.fmt.bytesToHex(digest, .lower);
        const name = try std.fmt.allocPrint(gpa, "{s}{s}", .{ hex[0..40], exe_suffix });
        const err_name = try std.fmt.allocPrint(gpa, "{s}.err", .{hex[0..40]});
        if (ctx.memo_dir) |d| {
            memo_name = name;
            memo_err_name = err_name;
            // A rejected pattern is deterministic too, so its compiler message
            // is memoized as well; that keeps reruns cheap even for the
            // catalog's compile_error half.
            if (d.readFileAlloc(io, err_name, gpa, .limited(1 << 20))) |raw_msg| {
                defer gpa.free(raw_msg);
                // Older memos stored the full compiler stderr; distill on read.
                const msg = try extractCompileError(gpa, raw_msg);
                // zcre rejected the pattern at comptime; the oracle still runs
                // on every input. When PCRE2 also rejects it ("ERR"), the row
                // is consistent — a parity rejection, not a gap.
                for (case.inputs) |input| {
                    const oracle_out = try runOracle(gpa, case.pattern, input);
                    const result: Result = if (std.mem.eql(u8, oracle_out, "ERR")) .consistent else .compile_error;
                    try rows.append(gpa, .{
                        .index = idx,
                        .category = category,
                        .case_index = case_index,
                        .pattern = case.pattern,
                        .input = input.text,
                        .mode = input.mode,
                        .result = result,
                        .pcre2_output = oracle_out,
                        .compile_error_msg = msg,
                    });
                }
                _ = ctx.memo_hits.fetchAdd(1, .monotonic);
                return;
            } else |_| {}
            if (d.access(io, name, .{})) |_| {
                _ = ctx.memo_hits.fetchAdd(1, .monotonic);
                probe_exe = try std.fs.path.join(gpa, &.{ ctx.memo_dir_path, name });
            } else |_| {}
        }
    }

    // 2. Compile the probe (or take the memoized binary). A non-zero exit
    //    means zcre rejected the pattern; compileProbe records that as data.
    if (probe_exe == null) {
        probe_exe = (try compileProbe(ctx, fc, idx, src, probe_name, memo_name, memo_err_name, rows)) orelse return;
    }

    // 3. Probe available — run both engines per input and compare.
    const probe_exe_path = probe_exe.?;
    for (case.inputs) |input| {
        const mode_str: []const u8 = if (input.mode == .full) "full" else "search";
        const oracle_out = try runOracle(gpa, case.pattern, input);

        // Spawn the probe with piped stdio: mode on argv, raw input on stdin
        // (binary-safe — inputs may contain newlines or NUL bytes).
        var child = try std.process.spawn(io, .{
            .argv = &.{ probe_exe_path, mode_str },
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .pipe,
        });
        try child.stdin.?.writeStreamingAll(io, input.text);
        child.stdin.?.close(io); // close the pipe so the probe sees EOF
        child.stdin = null;
        var read_buf: [4096]u8 = undefined;
        var fr = child.stdout.?.readerStreaming(io, &read_buf);
        const out = try fr.interface.allocRemaining(gpa, .unlimited);
        const term = try child.wait(io);
        const zcre_out = std.mem.trimEnd(u8, out, "\r\n");

        const result: Result = blk: {
            if (!exitedOk(term)) break :blk .zcre_error;
            if (std.mem.eql(u8, oracle_out, "ERR")) break :blk .pcre2_error;
            break :blk if (std.mem.eql(u8, oracle_out, zcre_out)) .consistent else .mismatch;
        };
        try rows.append(gpa, .{
            .index = idx,
            .category = category,
            .case_index = case_index,
            .pattern = case.pattern,
            .input = input.text,
            .mode = input.mode,
            .result = result,
            .pcre2_output = oracle_out,
            .zcre_output = try gpa.dupe(u8, zcre_out),
        });
    }
}

/// Compiles one probe and returns its binary path, or null after recording a
/// row for every input of `case` (a non-zero compiler exit is data, not a
/// runner failure): consistent when PCRE2 also rejects the pattern, otherwise
/// compile_error. On success the binary is also copied into the memo
/// directory, so a later run with the same sources skips all of this.
fn compileProbe(
    ctx: *Ctx,
    fc: FlatCase,
    idx: usize,
    src: []const u8,
    probe_name: []const u8,
    memo_name: ?[]const u8,
    memo_err_name: ?[]const u8,
    rows: *std.ArrayList(CaseResult),
) !?[]const u8 {
    const gpa = ctx.gpa;
    const io = ctx.io;
    const case = fc.case;
    const category = fc.category;
    const exe_suffix: []const u8 = if (builtin.os.tag == .windows) ".exe" else "";

    const probe_src = try std.fmt.allocPrint(gpa, "{s}.zig", .{probe_name});
    const probe_path = try std.fs.path.join(gpa, &.{ ctx.work_dir, probe_src });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = probe_path, .data = src });

    // The main module must be named "root" via -Mroot=<path> (std imports
    // @import("root"), which resolves only when the main module is "root");
    // `--dep zcre` applies to the *next* -M, i.e. the main module; and
    // `-Mzcre=<abs path>` defines the library module the probe imports.
    // Verified against Zig 0.17.1 CLI semantics.
    // Compile in Debug: fastest compile time across the catalog, and safety
    // checks stay on. Optimisation mode cannot affect match semantics.
    const root_mod = try std.fmt.allocPrint(gpa, "-Mroot={s}", .{probe_path});
    const zcre_mod = try std.fmt.allocPrint(gpa, "-Mzcre={s}", .{ctx.zcre_root});
    // Keep the child compiler's caches inside the harness work directory.
    // Besides avoiding pollution of the user's global Zig cache, this is
    // required on Windows hosts where the default global cache directory is
    // not writable by nested compiler invocations (compiler_rt is built by a
    // child `zig` process).
    const local_cache = try std.fs.path.join(gpa, &.{ ctx.work_dir, "zig-local-cache" });
    const global_cache = try std.fs.path.join(gpa, &.{ ctx.work_dir, "zig-global-cache" });
    const compile = try std.process.run(gpa, io, .{ .argv = &.{
        // The compiler that built this runner (baked by build.zig), not
        // whatever `zig` PATH happens to resolve to now.
        build_options.zig_exe,
        "build-exe",
        "--dep",              "zcre",
        root_mod,             zcre_mod,
        "--name",             probe_name,
        "--cache-dir",        local_cache,
        "--global-cache-dir", global_cache,
    }, .cwd = .{ .path = ctx.work_dir } });

    if (!exitedOk(compile.term)) {
        const msg = try extractCompileError(gpa, compile.stderr);
        for (case.inputs) |input| {
            const oracle_out = try runOracle(gpa, case.pattern, input);
            const result: Result = if (std.mem.eql(u8, oracle_out, "ERR")) .consistent else .compile_error;
            try rows.append(gpa, .{
                .index = idx,
                .category = category,
                .case_index = fc.case_index,
                .pattern = case.pattern,
                .input = input.text,
                .mode = input.mode,
                .result = result,
                .pcre2_output = oracle_out,
                .compile_error_msg = msg,
            });
        }
        if (memo_err_name) |en| {
            if (ctx.memo_dir) |d| d.writeFile(io, .{ .sub_path = en, .data = msg }) catch {};
        }
        return null;
    }

    const exe = try std.fmt.allocPrint(gpa, "{s}{s}", .{
        try std.fs.path.join(gpa, &.{ ctx.work_dir, probe_name }), exe_suffix,
    });
    // A memo write is an optimisation; a failure must not fail the run, and
    // the memo directory handle keeps the write inside the zcre-hash tree.
    if (memo_name) |mn| {
        if (ctx.memo_dir) |memo_dir| {
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, exe, gpa, .limited(64 << 20)) catch null;
            if (bytes) |b| {
                defer gpa.free(b);
                memo_dir.writeFile(io, .{ .sub_path = mn, .data = b }) catch {};
            }
        }
    }
    return exe;
}

fn exitedOk(term: std.process.Child.Term) bool {
    return switch (term) {
        .exited => |code| code == 0,
        else => false,
    };
}

/// Distill a zcre comptime rejection out of the compiler's stderr. The raw
/// output is a full Zig error trace with absolute host paths and reference
/// chains — useless in a published report. What matters is zcre's own
/// diagnostic block: "error: zcre: invalid regular expression", the pattern
/// line, and the "at byte N: <reason>" line. Falls back to the first error
/// line if the shape ever changes.
fn extractCompileError(gpa: std.mem.Allocator, stderr: []const u8) ![]const u8 {
    var reason: ?[]const u8 = null;
    var saw_zcre_error = false;
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (std.mem.indexOf(u8, line, "error: zcre:") != null) saw_zcre_error = true;
        if (saw_zcre_error and std.mem.startsWith(u8, line, "at byte ")) {
            reason = line;
            break;
        }
    }
    if (reason) |r| return gpa.dupe(u8, r);
    // Fallback: first line containing "error:" without its file-position prefix.
    lines = std.mem.splitScalar(u8, stderr, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (std.mem.indexOf(u8, line, "error:")) |pos| {
            return gpa.dupe(u8, line[pos..]);
        }
    }
    return gpa.dupe(u8, std.mem.trimEnd(u8, stderr, "\r\n"));
}

/// Run the PCRE2 oracle in-process (libpcre2-8 is linked directly into the
/// runner). Returns "OK <s0> <e0> ..." ("-1 -1" for unset groups) | "NO" |
/// "ERR" (PCRE2-side failure). `full` mode maps to PCRE2_ANCHORED |
/// PCRE2_ENDANCHORED, matching zcre's match() semantics.
fn runOracle(gpa: std.mem.Allocator, pattern: []const u8, input: patterns.Input) ![]const u8 {
    var options: c_uint = 0;
    if (input.mode == .full) options |= pcre2.PCRE2_ANCHORED | pcre2.PCRE2_ENDANCHORED;

    var err_code: c_int = undefined;
    var err_offset: usize = undefined;
    const code = pcre2.pcre2_compile_8(pattern.ptr, pattern.len, options, &err_code, &err_offset, null);
    if (code == null) return gpa.dupe(u8, "ERR");
    defer pcre2.pcre2_code_free_8(code);

    const md = pcre2.pcre2_match_data_create_from_pattern_8(code, null) orelse return gpa.dupe(u8, "ERR");
    defer pcre2.pcre2_match_data_free_8(md);

    const rc = pcre2.pcre2_match_8(code, input.text.ptr, input.text.len, 0, 0, md, null);
    if (rc < 0) return gpa.dupe(u8, "NO");

    var capture_count: u32 = 0;
    _ = pcre2.pcre2_pattern_info_8(code, @intCast(pcre2.PCRE2_INFO_CAPTURECOUNT), &capture_count);
    const ovec = pcre2.pcre2_get_ovector_pointer_8(md);

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try out.writer.writeAll("OK");
    var g: usize = 0;
    while (g <= capture_count) : (g += 1) {
        const s = ovec[2 * g];
        const e = ovec[2 * g + 1];
        // PCRE2_UNSET is ~(PCRE2_SIZE)0; translate-c cannot translate the
        // macro, so compare against maxInt(usize) directly.
        if (s == std.math.maxInt(usize)) {
            try out.writer.writeAll(" -1 -1");
        } else {
            try out.writer.print(" {d} {d}", .{ s, e });
        }
    }
    return gpa.dupe(u8, out.written());
}

/// Emit the probe source for one pattern. The probe reads the raw subject
/// bytes from stdin and prints one "OK ..." / "NO" line, mirroring the
/// oracle's output format.
fn generateProbeSource(gpa: std.mem.Allocator, pattern: []const u8) []const u8 {
    var src: std.ArrayList(u8) = .empty;
    src.appendSlice(gpa,
        \\const std = @import("std");
        \\const z = @import("zcre");
        \\
        \\const pattern = "
    ) catch @panic("oom");
    // Escape the pattern as a Zig string literal.
    for (pattern) |ch| {
        switch (ch) {
            '"' => src.appendSlice(gpa, "\\\"") catch @panic("oom"),
            '\\' => src.appendSlice(gpa, "\\\\") catch @panic("oom"),
            '\n' => src.appendSlice(gpa, "\\n") catch @panic("oom"),
            '\r' => src.appendSlice(gpa, "\\r") catch @panic("oom"),
            '\t' => src.appendSlice(gpa, "\\t") catch @panic("oom"),
            else => src.append(gpa, ch) catch @panic("oom"),
        }
    }
    src.appendSlice(gpa,
        \\";
        \\
        \\const re = z.regex(pattern);
        \\
        \\// argv[1] selects the mode ("search" | "full"); the raw subject bytes
        \\// come from stdin (read to EOF), so inputs may contain newlines/NUL.
        \\pub fn main(init: std.process.Init) !void {
        \\    const gpa = init.gpa;
        \\    const io = init.io;
        \\    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, gpa);
        \\    defer args.deinit();
        \\    _ = args.next();
        \\    const mode = args.next() orelse return error.MissingModeArg;
        \\    var stdin_buf: [4096]u8 = undefined;
        \\    var r = std.Io.File.stdin().reader(io, &stdin_buf);
        \\    const input = try r.interface.allocRemaining(gpa, .unlimited);
        \\    var out_buf: [4096]u8 = undefined;
        \\    var w = std.Io.File.stdout().writer(io, &out_buf);
        \\    const stdout = &w.interface;
        \\    const m = (if (std.mem.eql(u8, mode, "full")) re.match(input) else re.search(input)) orelse {
        \\        try stdout.print("NO\n", .{});
        \\        try stdout.flush();
        \\        return;
        \\    };
        \\    const subject = m.slice();
        \\    const s0 = @intFromPtr(subject.ptr) - @intFromPtr(input.ptr);
        \\    try stdout.print("OK {d} {d}", .{ s0, s0 + subject.len });
        \\    var gi: usize = 1;
        \\    while (gi < m.captureCount()) : (gi += 1) {
        \\        if (m.capture(gi)) |span| {
        \\            const s = @intFromPtr(span.ptr) - @intFromPtr(input.ptr);
        \\            try stdout.print(" {d} {d}", .{ s, s + span.len });
        \\        } else {
        \\            try stdout.print(" -1 -1", .{});
        \\        }
        \\    }
        \\    try stdout.print("\n", .{});
        \\    try stdout.flush();
        \\}
        \\
    ) catch @panic("oom");
    return src.items;
}

fn writeJson(
    gpa: std.mem.Allocator,
    io: std.Io,
    out_path: []const u8,
    meta: Meta,
    items: []const CaseResult,
    stdout: *std.Io.Writer,
) !void {
    var json: std.Io.Writer.Allocating = .init(gpa);
    defer json.deinit();
    const jw = &json.writer;
    try jw.writeAll("{\"meta\":{\n");
    const meta_fields = @typeInfo(Meta).@"struct";
    inline for (meta_fields.field_names, 0..) |name, n| {
        if (n > 0) try jw.writeAll(",");
        try jw.print("\"{s}\":", .{name});
        try writeJsonString(jw, @field(meta, name));
    }
    try jw.writeAll("\n},\"results\":[\n");
    for (items, 0..) |r, n| {
        if (n > 0) try jw.writeAll(",\n");
        try jw.print("{{\"index\":{d},\"category\":{d},\"case\":{d},\"pattern\":", .{ r.index, r.category, r.case_index });
        try writeJsonString(jw, r.pattern);
        try jw.writeAll(",\"input\":");
        try writeJsonString(jw, r.input);
        try jw.print(",\"mode\":\"{s}\",\"result\":\"{s}\",\"pcre2_output\":", .{ @tagName(r.mode), @tagName(r.result) });
        try writeJsonString(jw, r.pcre2_output);
        try jw.writeAll(",\"zcre_output\":");
        try writeJsonString(jw, r.zcre_output);
        if (r.compile_error_msg.len > 0) {
            try jw.writeAll(",\"compile_error_msg\":");
            try writeJsonString(jw, r.compile_error_msg);
        }
        try jw.writeAll("}");
    }
    try jw.writeAll("\n]}\n");

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = json.written() });
    try stdout.print("\nResults written to {s}\n", .{out_path});
}

fn writeJsonString(w: anytype, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |ch| {
        switch (ch) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => {
                if (ch < 0x20) {
                    try w.print("\\u{x:0>4}", .{ch});
                } else {
                    try w.writeByte(ch);
                }
            },
        }
    }
    try w.writeByte('"');
}

fn printSummary(stdout: *std.Io.Writer, items: []const CaseResult) !void {
    const n_results = @typeInfo(Result).@"enum".field_names.len;
    var counts: [n_results]usize = @splat(0);
    for (items) |r| counts[@backingInt(r.result)] += 1;
    try stdout.print("\n=== Differential summary ===\n", .{});
    inline for (@typeInfo(Result).@"enum".field_names, 0..) |name, value| {
        try stdout.print("  {s}: {d}\n", .{ name, counts[value] });
    }
    try stdout.print("  total: {d}\n", .{items.len});

    // Per-category pattern pass/fail (a pattern passes when every one of its
    // rows is consistent). This mirrors the report's summary table.
    var cat_total: [patterns.groups.len]usize = @splat(0);
    var cat_fail: [patterns.groups.len]usize = @splat(0);
    var seen: [flat_cases.len]bool = @splat(false);
    var failed_pattern: [flat_cases.len]bool = @splat(false);
    for (items) |r| {
        if (!seen[r.index]) {
            seen[r.index] = true;
            cat_total[r.category] += 1;
        }
        if (r.result != .consistent and !failed_pattern[r.index]) {
            failed_pattern[r.index] = true;
            cat_fail[r.category] += 1;
        }
    }
    try stdout.print("\n=== By category (patterns passed / total) ===\n", .{});
    for (cat_total, 0..) |total, cat| {
        try stdout.print("  {d:>2}. {d}/{d} passed\n", .{ cat + 1, total - cat_fail[cat], total });
    }

    for (items) |r| {
        if (r.result == .mismatch) {
            try stdout.print("\nMISMATCH pattern={s} input={s} mode={s}\n  pcre2: {s}\n  zcre:  {s}\n", .{ r.pattern, r.input, @tagName(r.mode), r.pcre2_output, r.zcre_output });
        } else if (r.result == .compile_error and r.input.ptr == firstInput(items, r.index)) {
            try stdout.print("\nCOMPILE-ERROR pattern={s}\n  {s}\n", .{ r.pattern, r.compile_error_msg });
        }
    }
}

fn firstInput(items: []const CaseResult, index: usize) [*]const u8 {
    for (items) |r| {
        if (r.index == index) return r.input.ptr;
    }
    unreachable;
}
