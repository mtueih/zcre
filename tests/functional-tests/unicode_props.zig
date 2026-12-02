//! Unicode property tests (subset of 4, the largest).  Split across files to
//! keep the comptime memory peak of each test executable within CI limits.

const std = @import("std");
const z = @import("zcre");

fn expectFull(comptime pattern: []const u8, input: []const u8, expected: bool) !void {
    const re = z.regex(pattern);
    try std.testing.expectEqual(expected, re.match(input) != null);
}

test "unicode properties" {
    try expectFull("(*UTF)\\p{L}+", "héllo", true);
    try expectFull("(*UTF)\\p{Lu}", "A", true);
    try expectFull("(*UTF)\\p{Lu}", "a", false);
    try expectFull("(*UTF)\\p{^Lu}", "a", true);
    try expectFull("(*UTF)\\P{Lu}", "a", true);
}

test "unicode properties scripts" {
    try expectFull("(*UTF)\\p{Greek}", "α", true);
    try expectFull("(*UTF)\\p{Greek}", "a", false);
    // U+0342 has Script=Inherited but Script_Extensions=Greek.
    try expectFull("(*UTF)\\p{scx:Greek}", "\u{0342}", true);
    try expectFull("(*UTF)\\p{sc:Greek}", "\u{0342}", false);
    try expectFull("(*UTF)\\p{Nd}+", "١٢٣", true);
}
