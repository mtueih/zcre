//! Unicode UTF-8 matching tests (subset 1 of 3).  Split across files to keep
//! the comptime memory peak of each test executable within CI limits.

const std = @import("std");
const z = @import("zcre");

fn expectFull(comptime pattern: []const u8, input: []const u8, expected: bool) !void {
    const re = z.regex(pattern);
    try std.testing.expectEqual(expected, re.match(input) != null);
}

fn expectSearch(comptime pattern: []const u8, input: []const u8, expected: bool) !void {
    const re = z.regex(pattern);
    try std.testing.expectEqual(expected, re.isMatch(input));
}

test "utf literals and dot" {
    // A UTF-8 literal is one code point.
    try expectFull("(*UTF)é", "é", true);
    try expectFull("(*UTF)é", "É", false);
    // `.` matches one code point, not one byte.
    try expectFull("(*UTF).", "é", true);
    try expectFull("(*UTF)..", "é", false);
    try expectFull("(*UTF)..", "éé", true);
    // Classes range over code points.
    try expectFull("(*UTF)[à-ÿ]", "é", true);
    try expectFull("(*UTF)[à-ÿ]", "e", false);
    // \x{...} and \N{U+...} produce code points.
    try expectFull("(*UTF)\\x{E9}", "é", true);
    try expectFull("(*UTF)\\N{U+E9}", "é", true);
    try expectFull("(*UTF)\\x{1F600}", "😀", true);
}

test "utf options without inline flag" {
    const re = z.regexWith("é+", .{ .utf = true });
    try std.testing.expect(re.isMatch("éé"));
    // Without UTF mode a code point above 0xFF is an error.
    var diag = z.Diagnostic.init();
    try std.testing.expectError(
        error.InvalidPattern,
        z.compileRuntimeDiag(std.testing.allocator, "\\x{100}", .{}, &diag),
    );
}

test "byte escape" {
    // \C matches a single byte even in UTF mode.
    try expectFull("(*UTF)\\C", "é", false);
    try expectFull("(*UTF)\\C\\C", "é", true);
}

test "utf case folding" {
    try expectFull("(*UTF)(?i)é", "É", true);
    try expectFull("(*UTF)(?i)Σ", "σ", true);
    try expectFull("(*UTF)(?i)[a-z]+", "ABC", true);
    try expectFull("(*UTF)(?i)[A-Z]+", "abc", true);
}
