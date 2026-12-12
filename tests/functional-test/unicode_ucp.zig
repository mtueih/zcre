//! Unicode UCP and grapheme tests (subset 2 of 3).  Split across files to
//! keep the comptime memory peak of each test executable within CI limits.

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

test "ucp character types" {
    try expectSearch("(*UTF)(*UCP)\\w+", "héllo", true);
    try expectSearch("(*UTF)(*UCP)\\d+", "١٢٣", true);
    try expectSearch("(*UTF)(*UCP)\\s+", "\u{00A0}", true);
    // Without UCP, \w and \d are ASCII-only.
    try expectSearch("(*UTF)\\w+", "é", false);
    try expectSearch("(*UTF)\\d+", "١", false);
}

test "grapheme clusters" {
    // A base character plus a combining mark is one cluster.
    try expectFull("(*UTF)\\X", "e\u{0301}", true);
    try expectFull("(*UTF)\\X\\X", "e\u{0301}", false);
    // Emoji ZWJ sequences form one cluster.
    try expectFull("(*UTF)\\X", "👨\u{200D}👩\u{200D}👧", true);
    // Regional-indicator flags pair up.
    try expectFull("(*UTF)\\X", "🇩🇪", true);
    try expectFull("(*UTF)\\X\\X", "🇩🇪", false);
}

test "utf anchors and word boundaries" {
    try expectFull("(*UTF)(*UCP)^\\w+$", "héllo", true);
    try expectSearch("(*UTF)(*UCP)\\bé\\b", " é ", true);
}
