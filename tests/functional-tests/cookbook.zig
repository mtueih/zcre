//! Black-box tests for the website Cookbook examples. Every snippet in
//! `website/src/content/docs/cookbook.md` is compiled and executed here,
//! so the documentation cannot drift from the API.

const std = @import("std");
const z = @import("zcre");

test "cookbook: validate a complete input" {
    try std.testing.expect(z.match("\\d{4}-\\d{2}-\\d{2}", "2026-11-30"));
    try std.testing.expect(!z.match("\\d{4}-\\d{2}-\\d{2}", "date: 2026-11-30"));
}

test "cookbook: extract named fields" {
    const date = z.regex("(?<year>\\d{4})-(?<month>\\d{2})-(?<day>\\d{2})");
    const m = date.search("released 2026-11-30").?;
    try std.testing.expectEqualStrings("2026", m.named("year").?);
    try std.testing.expectEqualStrings("11", m.named("month").?);
    try std.testing.expectEqualStrings("30", m.named("day").?);
}

test "cookbook: iterate over every match" {
    const number = z.regex("\\d+");
    var matches = number.findAll("a1b22c333");
    const slices = [_][]const u8{ "1", "22", "333" };
    var i: usize = 0;
    while (matches.next()) |m| : (i += 1) {
        try std.testing.expect(i < slices.len);
        try std.testing.expectEqualStrings(slices[i], m.slice());
    }
    try std.testing.expectEqual(@as(usize, 3), i);
}

test "cookbook: replace with capture groups" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const rewritten = try z.replaceAll(
        "(?<year>\\d{4})-(?<month>\\d{2})-(?<day>\\d{2})",
        arena_state.allocator(),
        "2026-11-30",
        "${day}/${month}/${year}",
    );
    try std.testing.expectEqualStrings("30/11/2026", rewritten);
}

test "cookbook: search line-oriented text" {
    const error_line = z.regexWith("^ERROR: (?<message>.*)$", .{ .multiline = true });
    const m = error_line.search("INFO: ready\nERROR: disk full\n").?;
    try std.testing.expectEqualStrings("disk full", m.named("message").?);
}

fn acceptsPattern(allocator: std.mem.Allocator, pattern: []const u8) !bool {
    var diagnostic: z.Diagnostic = .init();
    var re = try z.compileRuntimeDiag(allocator, pattern, .{}, &diagnostic);
    defer re.deinit();
    return re.isMatch("candidate input");
}

test "cookbook: compile a user-supplied pattern" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    try std.testing.expect(try acceptsPattern(arena_state.allocator(), "(?<word>\\w+)"));
}
