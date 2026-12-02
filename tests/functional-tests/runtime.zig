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
        // `$` matches before a final newline, so a search finds "x";
        // a full-input match requires the whole "x\n" and fails.
        .{ .pattern = "^x$", .input = "x\n", .full = false, .search = true },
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

test "runtime capture API parity" {
    const pattern = "(?<year>\\d{4})-(\\d{2})";
    const input = "from 2026-11 until 2027-01";

    var re = try z.RuntimeRegex.init(std.testing.allocator, pattern, .{});
    defer re.deinit();

    // replaceAll matches the compile-time result.
    const runtime_out = try re.replaceAll(std.testing.allocator, input, "${year}/$2!");
    defer std.testing.allocator.free(runtime_out);
    const comptime_out = try z.replaceAll(pattern, std.testing.allocator, input, "${year}/$2!");
    defer std.testing.allocator.free(comptime_out);
    try std.testing.expectEqualStrings(comptime_out, runtime_out);

    // CaptureView resolves named groups like the typed Match.
    var caps: [6]usize = undefined;
    _ = try re.findCaptures(input, &caps);
    const view = re.captureView(input, &caps);
    const S = z.Regex(pattern, .{});
    const s_match = S{};
    const s = s_match.find(input).?;
    try std.testing.expectEqualStrings(s.named("year").?, view.named("year").?);
    try std.testing.expectEqualStrings(s.get(2).?, view.capture(2).?);

    // Buffer-too-small is an error, not a silent null.
    var too_small: [4]usize = undefined; // needs 6 slots
    try std.testing.expectError(error.CapturesBufferTooSmall, re.findCaptures(input, &too_small));

    // findAllCaptures yields every match with captures.
    var it = try re.findAllCaptures(input, &caps);
    var count: usize = 0;
    while (it.next()) |m| {
        try std.testing.expect(m.named("year") != null);
        try std.testing.expect(m.capture(2) != null);
        count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), count);
}
