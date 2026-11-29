//! PCRE2 ground truth for bounded/unbounded repeats of nullable bodies.
//! These pin the "iteration k+1 can only run if iteration k ran" ordering
//! and the last-iteration-wins capture semantics that a flat unroll gets
//! wrong.  Kept in their own test unit: each pattern instantiates a full
//! comptime-compiled regex, and nullable-loop programs are among the
//! largest.

const std = @import("std");
const z = @import("zcre");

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
