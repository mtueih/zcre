//! Unicode property tests (classes + caseless).  Split across files to keep
//! the comptime memory peak of each test executable within CI limits.

const std = @import("std");
const z = @import("zcre");

fn expectFull(comptime pattern: []const u8, input: []const u8, expected: bool) !void {
    const re = z.regex(pattern);
    try std.testing.expectEqual(expected, re.match(input) != null);
}

test "unicode properties in classes" {
    try expectFull("(*UTF)[\\p{L}\\p{N}]+", "a1é2", true);
    try expectFull("(*UTF)[^\\p{L}]+", "123", true);
    try expectFull("(*UTF)(?i)[\\P{Lu}]", "a", false);
    try expectFull("(*UTF)(?i)[\\P{Lu}]", "1", true);
}

test "unicode properties caseless" {
    // PCRE2 10.45: caseless Lu/Ll/Lt property tests match any cased letter,
    // but other properties are tested directly.
    try expectFull("(*UTF)(?i)\\p{Lu}", "a", true);
    try expectFull("(*UTF)(?i)\\P{Lu}", "a", false);
    try expectFull("(*UTF)(?i)\\p{Lowercase}", "A", false);
    try expectFull("(*UTF)(?i)\\p{Greek}", "α", true);
}
