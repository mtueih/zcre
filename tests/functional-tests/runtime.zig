//! Runtime-compiled regex tests: parity with the comptime engine and
//! diagnostics.

const std = @import("std");
const z = @import("zcre");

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
