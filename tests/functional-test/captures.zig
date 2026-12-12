//! Capture, look-around, back-reference, and iteration/replacement tests.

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
