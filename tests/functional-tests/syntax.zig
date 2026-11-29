//! Syntax-level tests: literals, classes, quantifiers, anchors, escapes,
//! and inline flags.  Split from the old monolithic `tests.zig` so each test
//! executable compiles only a fraction of the comptime-compiled regexes
//! (the ReleaseFast compiler memory peak scales with unit size).

const std = @import("std");
const z = @import("zcre");

fn expectSearch(comptime pattern: []const u8, input: []const u8, expected: bool) !void {
    const re = z.regex(pattern);
    try std.testing.expectEqual(expected, re.isMatch(input));
}

fn expectFull(comptime pattern: []const u8, input: []const u8, expected: bool) !void {
    const re = z.regex(pattern);
    try std.testing.expectEqual(expected, re.match(input) != null);
}

test "literals and dot" {
    try expectFull("abc", "abc", true);
    try expectFull("abc", "abcd", false);
    try expectSearch("abc", "xxabcxx", true);
    try expectSearch("a.c", "abc", true);
    try expectSearch("a.c", "a\nc", false);
    try expectSearch("(?s)a.c", "a\nc", true);
    try expectFull("", "", true);
    try expectSearch("", "anything", true);
}

test "character classes" {
    try expectFull("[abc]+", "abcab", true);
    try expectFull("[^0-9]+", "abc", true);
    try expectFull("[^0-9]+", "ab1c", false);
    try expectFull("[a-fA-F0-9]+", "DeadBeef123", true);
    try expectFull("[[:digit:]]+", "12345", true);
    try expectFull("[[:^digit:]]+", "abc", true);
    try expectSearch("[\\d]+", "x123y", true);
    try expectFull("\\w+", "a_1", true);
    try expectFull("\\s+", " \t\n", true);
    try expectFull("\\D+", "abc", true);
    try expectFull("[-a]+", "-a-a", true);
    try expectFull("[]a]+", "]a]a", true);
    try expectFull("[\\x41-\\x43]+", "ABC", true);
}

test "required-byte prefilter preserves alternative branches" {
    const re = z.regex("(?:[ab]|a)");
    try std.testing.expect(re.isMatch("b"));
    try std.testing.expect(re.match("b") != null);
    try std.testing.expect(!re.isMatch("c"));
}

test "fast repeated atom uses compiled class indexes" {
    const m = z.regex("[0-9a-z]([bc]{2,4})?x").match("abbx").?;
    try std.testing.expectEqualStrings("abbx", m.slice());
    try std.testing.expectEqualStrings("bb", m.get(1).?);
}

test "quantifiers" {
    try expectFull("a*", "aaaa", true);
    try expectFull("a+", "aaaa", true);
    try expectFull("a+", "", false);
    try expectFull("a?", "", true);
    try expectFull("a{3}", "aaa", true);
    try expectFull("a{3}", "aa", false);
    try expectFull("a{2,4}", "aaaa", true);
    try expectFull("a{2,4}", "aaaaa", false);
    try expectFull("a{2,}", "aaaaaa", true);
    try expectFull("(?:ab)+", "ababab", true);

    const lazy = z.regex("a+?").search("aaa").?;
    try std.testing.expectEqualStrings("a", lazy.slice());
    const greedy = z.regex("a+").search("aaa").?;
    try std.testing.expectEqualStrings("aaa", greedy.slice());

    const captures = z.regex("(a+?)(a+)").match("aaa").?;
    try std.testing.expectEqualStrings("a", captures.get(1).?);
    try std.testing.expectEqualStrings("aa", captures.get(2).?);
}

test "alternation and leftmost-first" {
    const m = z.regex("foo|foobar").search("foobar").?;
    try std.testing.expectEqualStrings("foo", m.slice());
    try expectFull("foo|foobar", "foobar", true);
    try expectFull("(?:foo|bar)+", "foobarfoo", true);
}

test "anchors and boundaries" {
    try expectFull("^abc$", "abc", true);
    try expectFull("^abc$", "xabc", false);
    try expectFull("\\Aabc\\z", "abc", true);
    try expectFull("\\Aabc\\z", "abc\n", false);
    try expectSearch("abc\\Z", "abc\n", true);
    try expectFull("abc\\Z", "abc\n", false);
    try expectSearch("(?m)^b$", "a\nb\nc", true);
    try expectSearch("(?m)^b$", "a\nbc\n", false);
    try expectSearch("\\bfoo\\b", "a foo b", true);
    try expectSearch("\\bfoo\\b", "afoob", false);
    try expectSearch("\\Bfoo\\B", "afoob", true);
}

test "inline flags and extended mode" {
    try expectFull("(?i)abc", "AbC", true);
    try expectFull("(?i:abc)def", "AbCdef", true);
    try expectFull("(?i:abc)def", "AbCDEF", false);
    try expectFull("(?x) a b c # comment", "abc", true);
    try expectFull("(?x)[a b]+", "a b", true);
    try expectSearch("(?s).", "\n", true);
    try expectSearch("(?m)$", "a\nb", true);
}

test "escapes" {
    try expectFull("\\Qa.b\\E", "a.b", true);
    try expectFull("\\Qa.b\\E", "axb", false);
    try expectFull("\\x41\\x42", "AB", true);
    try expectFull("\\u{1F600}", "\u{1F600}", true);
    try expectFull("\\cA", "\x01", true);
    try expectFull("\\R", "\r\n", true);
    try expectFull("\\N", "\n", false);
    try expectFull("\\h+", " \t", true);
    try expectFull("\\v+", "\n\r", true);
}
