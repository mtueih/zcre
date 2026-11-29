//! zcre benchmark binary.
//!
//! Mirrors `bench/ctre_bench.cpp` workload-for-workload so the two engines can
//! be compared directly on the same machine:
//!
//! - dense corpora: every line matches
//! - sparse corpora: one line in eight matches
//! - bool scenarios use `isMatch`, capture scenarios use `search` and read
//!   group 1
//!
//! Output is one line per scenario:
//!
//! ```text
//! zcre-bool-dense matches=1500000 checksum=43500000 elapsed_ms=39
//! ```
//!
//! `tests/benchmark-tests/bench_compare.py` parses these lines, verifies that both engines
//! agree on matches/checksum, and prints a comparison table.
//!
//! Usage: `zcre-bench [rounds] [scenario]`
//!
//! - `rounds` defaults to 5; each round scans the whole corpus.
//! - `scenario` is one of `bool-dense`, `captures-dense`, `bool-sparse`,
//!   `captures-sparse`, or `all` (default). Running a single scenario per
//!   process keeps measurements independent of scenario order.

const std = @import("std");
const z = @import("zcre");

const default_rounds = 5;
const line_count = 300_000;

const re = z.regex("([0-9]{4,16})?A");

const Scenario = enum { bool_dense, captures_dense, bool_sparse, captures_sparse };

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const rounds: usize = if (args.len > 1)
        std.fmt.parseInt(usize, args[1], 10) catch default_rounds
    else
        default_rounds;
    const only: ?[]const u8 = if (args.len > 2) args[2] else null;

    inline for (comptime std.meta.tags(Scenario)) |tag| {
        const name = comptime scenarioName(tag);
        const arg = comptime scenarioArg(tag);
        if (only == null or std.mem.eql(u8, only.?, arg) or std.mem.eql(u8, only.?, "all")) {
            const corpus = try buildCorpus(allocator, comptime corpusIsDense(tag));
            defer allocator.free(corpus);
            try scenario(init, name, corpus, rounds, comptime scenarioCaptures(tag));
        }
    }
}

/// CLI token for a scenario (the output line name minus the engine prefix).
fn scenarioArg(comptime tag: Scenario) []const u8 {
    return switch (tag) {
        .bool_dense => "bool-dense",
        .captures_dense => "captures-dense",
        .bool_sparse => "bool-sparse",
        .captures_sparse => "captures-sparse",
    };
}

fn scenarioName(comptime tag: Scenario) []const u8 {
    return switch (tag) {
        .bool_dense => "zcre-bool-dense",
        .captures_dense => "zcre-captures-dense",
        .bool_sparse => "zcre-bool-sparse",
        .captures_sparse => "zcre-captures-sparse",
    };
}

fn corpusIsDense(comptime tag: Scenario) bool {
    return switch (tag) {
        .bool_dense, .captures_dense => true,
        .bool_sparse, .captures_sparse => false,
    };
}

fn scenarioCaptures(comptime tag: Scenario) bool {
    return switch (tag) {
        .captures_dense, .captures_sparse => true,
        .bool_dense, .bool_sparse => false,
    };
}

fn buildCorpus(allocator: std.mem.Allocator, comptime dense: bool) ![]u8 {
    var corpus: std.ArrayList(u8) = .empty;
    errdefer corpus.deinit(allocator);
    for (0..line_count) |i| {
        const hit = dense or i % 8 == 0;
        try corpus.appendSlice(
            allocator,
            if (hit)
                "prefix alpha 01234567A suffix\n"
            else
                "prefix alpha 01234567Z suffix\n",
        );
    }
    return corpus.toOwnedSlice(allocator);
}

fn scenario(
    init: std.process.Init,
    name: []const u8,
    corpus: []const u8,
    rounds: usize,
    comptime capture: bool,
) !void {
    var matches: u64 = 0;
    var checksum: u64 = 0;
    const started = std.Io.Clock.awake.now(init.io).nanoseconds;
    for (0..rounds) |_| {
        var line_start: usize = 0;
        for (corpus, 0..) |byte, i| {
            if (byte != '\n') continue;
            const line = corpus[line_start..i];
            if (capture) {
                if (re.search(line)) |m| {
                    matches += 1;
                    checksum +%= m.get(1).?.len;
                }
            } else {
                if (re.isMatch(line)) {
                    matches += 1;
                    checksum +%= line.len;
                }
            }
            line_start = i + 1;
        }
    }
    const elapsed = std.Io.Clock.awake.now(init.io).nanoseconds - started;
    std.debug.print(
        "{s} matches={d} checksum={d} elapsed_ms={d}\n",
        .{ name, matches, checksum, @divTrunc(elapsed, std.time.ns_per_ms) },
    );
}
