const std = @import("std");
const z = @import("root.zig");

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

test "expanded fast path covers unrolled repeats" {
    const Re = z.Regex("([0-9]{4,16})?A", .{});
    try std.testing.expect(@import("backtrack.zig").canExpand(Re.program));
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

test "captures" {
    const m = z.regex("(a)(b)?").search("a").?;
    try std.testing.expectEqualStrings("a", m.get(1).?);
    try std.testing.expect(m.get(2) == null);

    const repeated = z.regex("(a)+").match("aaa").?;
    try std.testing.expectEqualStrings("a", repeated.get(1).?);
    try std.testing.expectEqual(@as(usize, 2), repeated.get(1).?.ptr - repeated.input.ptr);

    const named = z.regex("(?<year>\\d{4})-(?<month>\\d{2})").search("on 2026-11").?;
    try std.testing.expectEqualStrings("2026", named.named("year").?);
    try std.testing.expectEqualStrings("11", named.named("month").?);
    try std.testing.expectEqualStrings("2026-11", named.slice());
    try std.testing.expectEqual(@as(?usize, 1), z.regex("(?<y>a)(b)").captureIndex("y").?);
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

test "look-around" {
    try expectSearch("foo(?=bar)", "foobar", true);
    try expectSearch("foo(?=bar)", "foobaz", false);
    try expectSearch("foo(?!bar)", "foobaz", true);
    try expectSearch("foo(?!bar)", "foobar", false);
    try expectSearch("(?<=foo)bar", "foobar", true);
    try expectSearch("(?<=foo)bar", "bazbar", false);
    try expectSearch("(?<!foo)bar", "bazbar", true);
    try expectSearch("(?<!foo)bar", "foobar", false);
    try expectSearch("(?<=a{3})b", "aaab", true);
    try expectSearch("(?<=(?:ab){2})c", "ababc", true);
}

test "backreferences and atomic" {
    try expectFull("(a|b)\\1", "bb", true);
    try expectFull("(a|b)\\1", "ab", false);
    try expectFull("(?<x>a|b)\\k<x>", "aa", true);
    try expectFull("(?i)(a)\\1", "aA", true);
    try expectFull("(?>a+)a", "aaa", false);
    try expectFull("a++a", "aaa", false);
    try expectFull("a++b", "aaab", true);

    const m = z.regex("(a|b)\\1").search("xxbbyy").?;
    try std.testing.expectEqualStrings("bb", m.slice());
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

test "iteration and replacement" {
    const re = z.regex("\\d+");
    var it = re.findAll("a1b22c333");
    try std.testing.expectEqualStrings("1", it.next().?.slice());
    try std.testing.expectEqualStrings("22", it.next().?.slice());
    try std.testing.expectEqualStrings("333", it.next().?.slice());
    try std.testing.expect(it.next() == null);

    const empty = z.regex("a*");
    var empty_it = empty.findAll("bbb");
    try std.testing.expectEqualStrings("", empty_it.next().?.slice());
    try std.testing.expectEqualStrings("", empty_it.next().?.slice());
    try std.testing.expectEqualStrings("", empty_it.next().?.slice());
    try std.testing.expectEqualStrings("", empty_it.next().?.slice());
    try std.testing.expect(empty_it.next() == null);

    const replaced = try z.regex("(\\w+)").replaceAll(
        std.testing.allocator,
        "hello world",
        "<$1>",
    );
    defer std.testing.allocator.free(replaced);
    try std.testing.expectEqualStrings("<hello> <world>", replaced);

    const named = try z.regex("(?<x>\\w+)").replaceAll(
        std.testing.allocator,
        "one two",
        "${x}:",
    );
    defer std.testing.allocator.free(named);
    try std.testing.expectEqualStrings("one: two:", named);
}

test "runtime parity" {
    const cases = [_]struct {
        pattern: []const u8,
        input: []const u8,
        full: bool,
        search: bool,
    }{
        .{ .pattern = "a(b+)c", .input = "xxabbbcyy", .full = false, .search = true },
        .{ .pattern = "a(b+)c", .input = "abbbc", .full = true, .search = true },
        .{ .pattern = "(?i)hello", .input = "HeLLo", .full = true, .search = true },
        .{ .pattern = "(a|b)\\1", .input = "xxbbyy", .full = false, .search = true },
        .{ .pattern = "(?<=foo)bar", .input = "foobar", .full = false, .search = true },
        .{ .pattern = "a*", .input = "", .full = true, .search = true },
        .{ .pattern = "^x$", .input = "x\n", .full = false, .search = false },
    };
    inline for (cases) |case| {
        var re = try z.RuntimeRegex.init(std.testing.allocator, case.pattern, .{});
        defer re.deinit();
        try std.testing.expectEqual(case.full, re.match(case.input) != null);
        try std.testing.expectEqual(case.search, re.find(case.input) != null);

        const S = z.Regex(case.pattern, .{});
        const s = S{};
        try std.testing.expectEqual(case.full, s.match(case.input) != null);
        try std.testing.expectEqual(case.search, s.find(case.input) != null);
    }
}

test "runtime diagnostics" {
    var diag = z.Diagnostic.init();
    try std.testing.expectError(
        error.InvalidPattern,
        z.compileRuntimeDiag(std.testing.allocator, "a[b", .{}, &diag),
    );
    try std.testing.expectEqualStrings("unclosed character class", diag.message);
    try std.testing.expect(diag.offset >= 1);
}

/// Return the `[begin, end)` span of capture group `i`, or null if unset.
fn spanOf(m: anytype, comptime i: usize) ?[2]usize {
    const cap = m.capture(i) orelse return null;
    const begin = @intFromPtr(cap.ptr) - @intFromPtr(m.input.ptr);
    return .{ begin, begin + cap.len };
}

fn expectSpan(m: anytype, comptime i: usize, begin: usize, end: usize) !void {
    const got = spanOf(m, i) orelse
        return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, begin), got[0]);
    try std.testing.expectEqual(@as(usize, end), got[1]);
}

// PCRE2 ground truth for bounded repeats of nullable bodies.  These pin the
// "iteration k+1 can only run if iteration k ran" ordering and the
// last-iteration-wins capture semantics that a flat unroll gets wrong.
test "bounded nullable repeat captures (PCRE2 parity)" {
    // The minimal repro: a lazy bounded repeat must report the LAST
    // iteration's captures, not an earlier one.
    {
        const m = z.regex("(.+?){0,2}?").match("1c").?;
        try expectSpan(m, 0, 0, 2);
        try expectSpan(m, 1, 1, 2);
    }
    {
        const m = z.regex("(.+?){1,3}?").match("abc").?;
        try expectSpan(m, 0, 0, 3);
        try expectSpan(m, 1, 2, 3);
    }
    {
        const m = z.regex("((a|b){0,2}?.+?){0,2}?").match("1c").?;
        try expectSpan(m, 0, 0, 2);
        try expectSpan(m, 1, 1, 2);
        try std.testing.expect(spanOf(m, 2) == null);
    }

    // Greedy bounded repeats: last iteration wins.
    {
        const m = z.regex("(a?){1,3}").match("a").?;
        try expectSpan(m, 0, 0, 1);
        try expectSpan(m, 1, 1, 1);
    }
    {
        const m = z.regex("(|a){2}").match("a").?;
        try expectSpan(m, 0, 0, 1);
        try expectSpan(m, 1, 0, 1);
    }
    {
        const m = z.regex("(a|){2}").match("a").?;
        try expectSpan(m, 0, 0, 1);
        try expectSpan(m, 1, 1, 1);
    }
    {
        const m = z.regex("((a)|b){2}").match("ab").?;
        try expectSpan(m, 0, 0, 2);
        try expectSpan(m, 1, 1, 2);
        try expectSpan(m, 2, 0, 1);
    }
    {
        const m = z.regex("(\\s*?|b){1,3}c").match("bc").?;
        try expectSpan(m, 0, 0, 2);
        try expectSpan(m, 1, 0, 1);
    }

    // No-match case.
    try std.testing.expect(z.regex("(a?){0,2}").match("b") == null);
}

test "unbounded nullable repeat captures (PCRE2 parity)" {
    // Final empty iteration wins the captures.
    {
        const m = z.regex("(a?)*").find("a\nb").?;
        try expectSpan(m, 0, 0, 1);
        try expectSpan(m, 1, 1, 1);
    }
    {
        const m = z.regex("(a?)*a").find("a").?;
        try expectSpan(m, 0, 0, 1);
        try expectSpan(m, 1, 0, 0);
    }
    {
        const m = z.regex("(a?)*?").find("ab").?;
        try expectSpan(m, 0, 0, 0);
        try std.testing.expect(spanOf(m, 1) == null);
    }
    {
        const m = z.regex("(a?)+").find("ab").?;
        try expectSpan(m, 0, 0, 1);
        try expectSpan(m, 1, 1, 1);
    }
    {
        const m = z.regex("(^)*").find("ab").?;
        try expectSpan(m, 0, 0, 0);
        try expectSpan(m, 1, 0, 0);
    }
    {
        const m = z.regex("((a?)*b)*").match("aab").?;
        try expectSpan(m, 0, 0, 3);
        try expectSpan(m, 1, 0, 3);
        try expectSpan(m, 2, 2, 2);
    }
    {
        const m = z.regex("(|a)*b").find("ab").?;
        try expectSpan(m, 0, 0, 2);
        try expectSpan(m, 1, 1, 1);
    }
    {
        const m = z.regex("(1??|(?:c{1,3})?(b)?)*").match("b").?;
        try expectSpan(m, 0, 0, 1);
        try expectSpan(m, 1, 1, 1);
        try expectSpan(m, 2, 0, 1);
    }
    {
        const m = z.regex("(1??|(?:c{1,3})?(b)?)*").match("c").?;
        try expectSpan(m, 0, 0, 1);
        try expectSpan(m, 1, 1, 1);
        try std.testing.expect(spanOf(m, 2) == null);
    }
}
