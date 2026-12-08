//! zcre — Zig Comptime Regular Expressions.
//!
//! A PCRE-flavoured regular expression engine whose patterns can be parsed
//! and compiled by Zig's comptime interpreter:
//!
//! ```zig
//! const zcre = @import("zcre");
//! const re = zcre.regex("(\\d{4})-(\\d{2})-(\\d{2})");
//!
//! const m = re.search("date: 2026-11-28").?;
//! const year = m.get(1).?; // "2026"
//! ```
//!
//! Ordinary patterns are matched by a Pike VM with captures, giving linear
//! time and leftmost-first (Perl) priority semantics.  Back-references,
//! recursion, conditionals, control verbs, atomic groups and possessive
//! quantifiers use a separate bounded backtracking engine; they are the
//! only non-regular features.  Matching is byte-oriented by default;
//! `(*UTF)` mode adds code-point matching, Unicode property escapes and
//! grapheme clusters.
//!
//! `RuntimeRegex` provides the same parser/compiler at runtime for patterns
//! that are not known at compile time.

const std = @import("std");
const compiler = @import("compiler.zig");
const match_mod = @import("match.zig");
const options_mod = @import("options.zig");
const runtime = @import("runtime.zig");
const static = @import("static.zig");

pub const version = "0.1.0";

pub const Options = options_mod.Options;
pub const Diagnostic = compiler.Diagnostic;
pub const CompileError = compiler.Error;
pub const Range = match_mod.Range;
pub const Match = match_mod.Match;
pub const CaptureView = match_mod.CaptureView;
pub const MatchError = match_mod.MatchError;
pub const RuntimeRegex = runtime.RuntimeRegex;
pub const CalloutAction = options_mod.CalloutAction;
pub const CalloutCallback = options_mod.CalloutCallback;

/// Compile a pattern at compile time.  The resulting value is zero-sized;
/// all program data lives in type-level constants.
pub fn Regex(comptime pattern: []const u8, comptime options: Options) type {
    return static.Regex(pattern, options);
}

/// Compile a pattern with the default options.
pub fn regex(comptime pattern: []const u8) Regex(pattern, .{}) {
    return .{};
}

/// Compile a pattern with explicit options.
pub fn regexWith(comptime pattern: []const u8, comptime options: Options) Regex(pattern, options) {
    return .{};
}

/// Compile a pattern at runtime.  The returned value owns an arena; call
/// `deinit` when finished.
pub fn compileRuntime(
    allocator: std.mem.Allocator,
    pattern: []const u8,
    options: Options,
) CompileError!RuntimeRegex {
    return runtime.RuntimeRegex.init(allocator, pattern, options);
}

/// Like `compileRuntime`, but records a diagnostic (offset + message) on
/// failure.
pub fn compileRuntimeDiag(
    allocator: std.mem.Allocator,
    pattern: []const u8,
    options: Options,
    diag: *Diagnostic,
) CompileError!RuntimeRegex {
    return runtime.RuntimeRegex.initDiag(allocator, pattern, options, diag);
}

/// True when the whole input matches (CTRE's `match`).
pub fn match(comptime pattern: []const u8, input: []const u8) bool {
    return regex(pattern).match(input) != null;
}

/// True when the pattern matches anywhere in the input (CTRE's `search`).
pub fn search(comptime pattern: []const u8, input: []const u8) bool {
    return regex(pattern).isMatch(input);
}

/// Alias for `search`, phrased as a predicate.
pub fn isMatch(comptime pattern: []const u8, input: []const u8) bool {
    return search(pattern, input);
}

/// Find the leftmost match and its captures.
pub fn find(comptime pattern: []const u8, input: []const u8) ?MatchType(pattern, .{}) {
    return regex(pattern).find(input);
}

/// Full-input match with captures.
pub fn matchWithCaptures(
    comptime pattern: []const u8,
    input: []const u8,
) ?MatchType(pattern, .{}) {
    return regex(pattern).match(input);
}

pub fn MatchType(comptime pattern: []const u8, comptime options: Options) type {
    return static.Regex(pattern, options).MatchType;
}

/// Replace every match.  Replacement text understands `$0`..`$9`, `${name}`
/// and `$$`.
pub fn replaceAll(
    comptime pattern: []const u8,
    allocator: std.mem.Allocator,
    input: []const u8,
    replacement: []const u8,
) ![]u8 {
    return regex(pattern).replaceAll(allocator, input, replacement);
}

test "public API" {
    const re = regex("a(b+)c");
    try std.testing.expect(re.isMatch("xxabbbcyy"));
    const m = re.search("xxabbbcyy").?;
    try std.testing.expectEqualStrings("bbb", m.get(1).?);
    try std.testing.expect(match("ab+c", "abbbc"));
    try std.testing.expect(!match("ab+c", "xabbbc"));
    try std.testing.expect(search("ab+c", "xabbbc"));
}

test "comptime matching" {
    const yes = comptime regex("(\\d{4})-(\\d{2})").isMatch("2026-11");
    const no = comptime regex("(\\d{4})-(\\d{2})").isMatch("2026-1");
    try std.testing.expect(yes);
    try std.testing.expect(!no);
}
