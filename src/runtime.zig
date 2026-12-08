//! Runtime-compiled regular expressions.

const std = @import("std");
const backtrack = @import("backtrack.zig");
const compiler = @import("compiler.zig");
const match_mod = @import("match.zig");
const matcher = @import("matcher.zig");
const options_mod = @import("options.zig");
const program_mod = @import("program.zig");
const replace_mod = @import("replace.zig");

pub const Options = options_mod.Options;
pub const Diagnostic = compiler.Diagnostic;
pub const Range = match_mod.Range;
pub const MatchError = match_mod.MatchError;
pub const CaptureView = match_mod.CaptureView;
pub const Error = compiler.Error;

pub const RuntimeRegex = struct {
    arena: std.heap.ArenaAllocator,
    scratch_allocator: std.mem.Allocator,
    program: program_mod.Program,
    callout: ?options_mod.CalloutCallback = null,

    pub fn setCallout(self: *RuntimeRegex, callback: ?options_mod.CalloutCallback) void {
        self.callout = callback;
    }

    pub fn init(
        allocator: std.mem.Allocator,
        pattern: []const u8,
        options: Options,
    ) Error!RuntimeRegex {
        var diag = Diagnostic.init();
        return initDiag(allocator, pattern, options, &diag);
    }

    pub fn initDiag(
        allocator: std.mem.Allocator,
        pattern: []const u8,
        options: Options,
        diag: *Diagnostic,
    ) Error!RuntimeRegex {
        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();
        const prog = try compiler.compile(arena.allocator(), pattern, options, diag);
        return .{
            .arena = arena,
            .scratch_allocator = allocator,
            .program = prog,
        };
    }

    pub fn deinit(self: *RuntimeRegex) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn view(self: *const RuntimeRegex) program_mod.View {
        return self.program.view();
    }

    pub fn isMatch(self: *const RuntimeRegex, input: []const u8) bool {
        return self.findRange(input, 0, .search, .none) != null;
    }

    pub fn match(self: *const RuntimeRegex, input: []const u8) ?Range {
        _ = self.findRange(input, 0, .full, .none) orelse return null;
        return .{ .start = 0, .end = input.len };
    }

    pub fn search(self: *const RuntimeRegex, input: []const u8) ?Range {
        return self.find(input);
    }

    pub fn find(self: *const RuntimeRegex, input: []const u8) ?Range {
        return self.findFrom(input, 0);
    }

    pub fn findFrom(self: *const RuntimeRegex, input: []const u8, start: usize) ?Range {
        var caps_buffer: [64]usize = undefined;
        return self.findRange(input, start, .search, CapsTarget{ .inline_buffer = &caps_buffer });
    }

    pub fn findAt(self: *const RuntimeRegex, input: []const u8, start: usize) ?Range {
        var caps_buffer: [64]usize = undefined;
        return self.findRange(input, start, .anchored, CapsTarget{ .inline_buffer = &caps_buffer });
    }

    /// Fill `caps` with capture slots (2 * captureCount() entries) for a
    /// full-input match.  Returns the overall match range.
    ///
    /// Errors with `CapturesBufferTooSmall` when `caps` cannot hold every
    /// group; this is distinct from "no match", reported as `null`.
    pub fn matchCaptures(
        self: *const RuntimeRegex,
        input: []const u8,
        caps: []usize,
    ) MatchError!?Range {
        try self.checkCaps(caps);
        return self.findRange(input, 0, .full, CapsTarget{ .user = caps });
    }

    /// Leftmost match, writing all capture spans into `caps`.
    pub fn findCaptures(
        self: *const RuntimeRegex,
        input: []const u8,
        caps: []usize,
    ) MatchError!?Range {
        try self.checkCaps(caps);
        return self.findRange(input, 0, .search, CapsTarget{ .user = caps });
    }

    /// Like `findCaptures`, starting at `start`.
    pub fn findCapturesFrom(
        self: *const RuntimeRegex,
        input: []const u8,
        start: usize,
        caps: []usize,
    ) MatchError!?Range {
        try self.checkCaps(caps);
        return self.findRange(input, start, .search, CapsTarget{ .user = caps });
    }

    fn captureSlotCount(self: *const RuntimeRegex) usize {
        return self.program.meta.group_count * 2 + 2;
    }

    fn checkCaps(self: *const RuntimeRegex, caps: []usize) MatchError!void {
        if (caps.len < self.captureSlotCount()) return error.CapturesBufferTooSmall;
    }

    /// A null-safe view over capture slots produced by one of the
    /// `*Captures` methods.  Unset groups surface as `null` and named
    /// groups can be looked up by name, like the compile-time `Match`.
    pub fn captureView(
        self: *const RuntimeRegex,
        input: []const u8,
        caps: []const usize,
    ) CaptureView {
        const prog_view = self.program.view();
        return .{
            .input = input,
            .caps = caps[0..@min(caps.len, self.captureSlotCount())],
            .names = prog_view.names,
            .names_blob = prog_view.names_blob,
        };
    }

    pub fn captureCount(self: *const RuntimeRegex) usize {
        return self.program.meta.group_count + 1;
    }

    pub fn captureName(self: *const RuntimeRegex, group: usize) ?[]const u8 {
        if (group > self.program.meta.group_count) return null;
        return self.program.view().captureName(@intCast(group));
    }

    pub fn captureIndex(self: *const RuntimeRegex, name: []const u8) ?usize {
        const index = self.program.view().captureIndex(name) orelse return null;
        return index;
    }

    pub const Iter = struct {
        regex: *const RuntimeRegex,
        input: []const u8,
        pos: usize = 0,
        done: bool = false,

        pub fn next(self: *Iter) ?Range {
            if (self.done) return null;
            const range = self.regex.findFrom(self.input, self.pos) orelse {
                self.done = true;
                return null;
            };
            self.advance(range);
            return range;
        }

        /// Advance `pos` past `range`, handling empty matches.
        fn advance(self: *Iter, range: Range) void {
            if (range.start == range.end) {
                if (range.end >= self.input.len) {
                    self.done = true;
                } else {
                    self.pos = range.end + 1;
                }
            } else {
                self.pos = range.end;
            }
        }
    };

    pub fn findAll(self: *const RuntimeRegex, input: []const u8) Iter {
        return .{ .regex = self, .input = input };
    }

    /// Iterator over all successive matches with capture slots, like
    /// `findAll` but yielding a null-safe `CaptureView` per match.  `caps`
    /// must hold `2 * captureCount()` entries and is reused for every
    /// match; no allocation happens during iteration.
    pub const CapturesIter = struct {
        regex: *const RuntimeRegex,
        input: []const u8,
        caps: []usize,
        pos: usize = 0,
        done: bool = false,

        pub fn next(self: *CapturesIter) ?CaptureView {
            if (self.done) return null;
            const range = self.regex.findRange(
                self.input,
                self.pos,
                .search,
                CapsTarget{ .user = self.caps },
            ) orelse {
                self.done = true;
                return null;
            };
            self.advance(range);
            return self.regex.captureView(self.input, self.caps);
        }

        fn advance(self: *CapturesIter, range: Range) void {
            if (range.start == range.end) {
                if (range.end >= self.input.len) {
                    self.done = true;
                } else {
                    self.pos = range.end + 1;
                }
            } else {
                self.pos = range.end;
            }
        }
    };

    /// Iterate over all matches with captures.  Errors with
    /// `CapturesBufferTooSmall` when `caps` is too small, so that a later
    /// "no more matches" from `next` can never be confused with a buffer
    /// problem.
    pub fn findAllCaptures(
        self: *const RuntimeRegex,
        input: []const u8,
        caps: []usize,
    ) MatchError!CapturesIter {
        try self.checkCaps(caps);
        return .{ .regex = self, .input = input, .caps = caps };
    }

    /// Replace every match with `replacement`.  The template understands
    /// `$0`..`$9`, `${name}` and `$$`, like the compile-time `replaceAll`.
    pub fn replaceAll(
        self: *const RuntimeRegex,
        allocator: std.mem.Allocator,
        input: []const u8,
        replacement: []const u8,
    ) std.mem.Allocator.Error![]u8 {
        var output: std.ArrayList(u8) = .empty;
        errdefer output.deinit(allocator);

        const needed = self.captureSlotCount();
        var stack_caps: [64]usize = undefined;
        var heap_caps: ?[]usize = null;
        defer if (heap_caps) |slice| allocator.free(slice);
        const caps = if (needed <= stack_caps.len)
            stack_caps[0..needed]
        else blk: {
            heap_caps = try allocator.alloc(usize, needed);
            break :blk heap_caps.?;
        };

        var iterator = CapturesIter{ .regex = self, .input = input, .caps = caps };
        var last_end: usize = 0;
        while (iterator.next()) |m| {
            try output.appendSlice(allocator, input[last_end..m.start()]);
            try replace_mod.appendReplacement(allocator, &output, replacement, m);
            last_end = m.end();
        }
        try output.appendSlice(allocator, input[last_end..]);
        return output.toOwnedSlice(allocator);
    }

    const CapsTarget = union(enum) {
        none,
        user: []usize,
        inline_buffer: *[64]usize,
    };

    fn capsSlice(self: *const RuntimeRegex, target: CapsTarget, buffer: []usize) []usize {
        const needed = self.program.meta.group_count * 2 + 2;
        return switch (target) {
            .user => |slice| slice,
            .inline_buffer => |storage| storage[0..needed],
            .none => buffer[0..needed],
        };
    }

    fn findRange(
        self: *const RuntimeRegex,
        input: []const u8,
        start: usize,
        mode: matcher.Mode,
        target: CapsTarget,
    ) ?Range {
        if (start > input.len) return null;
        if (!self.program.view().hasRequiredByte(input, start)) return null;
        const needed = self.program.meta.group_count * 2 + 2;
        var fallback: [64]usize = undefined;
        var heap_caps: ?[]usize = null;
        defer if (heap_caps) |slice| self.scratch_allocator.free(slice);

        var caps: []usize = undefined;
        if (needed <= 64) {
            caps = self.capsSlice(target, &fallback);
        } else switch (target) {
            .user => |user| {
                if (user.len < needed) return null;
                caps = user;
            },
            else => {
                heap_caps = self.scratch_allocator.alloc(usize, needed) catch return null;
                caps = heap_caps.?;
            },
        }

        if (mode == .full) {
            if (input.len < self.program.meta.min_width) return null;
            if (self.program.meta.utf == 0) {
                if (self.program.meta.max_width) |max_width| {
                    if (input.len > max_width) return null;
                }
            }
        }

        const maybe_end = if (self.program.meta.complex)
            self.runBacktracking(input, start, mode, caps)
        else
            self.runPike(input, start, mode, caps);
        const actual_end = maybe_end orelse return null;
        return .{ .start = caps[0], .end = actual_end };
    }

    fn runPike(
        self: *const RuntimeRegex,
        input: []const u8,
        start: usize,
        mode: matcher.Mode,
        caps: []usize,
    ) ?usize {
        const prog_view = self.program.view();
        const layout = matcher.Layout.forProgram(prog_view) orelse return null;
        const allocator = self.scratch_allocator;

        const threads = allocator.alloc(matcher.Thread, layout.threads) catch return null;
        defer allocator.free(threads);
        const visited = allocator.alloc(u32, layout.visited) catch return null;
        defer allocator.free(visited);
        const caps_mem = allocator.alloc(usize, layout.caps) catch return null;
        defer allocator.free(caps_mem);
        const work = allocator.alloc(matcher.StackEntry, layout.work) catch return null;
        defer allocator.free(work);
        const best = allocator.alloc(usize, layout.best) catch return null;
        defer allocator.free(best);

        var scratch = matcher.Scratch.init(layout, threads, visited, caps_mem, work, best);
        return matcher.run(prog_view, input, start, mode, caps, &scratch);
    }

    fn runBacktracking(
        self: *const RuntimeRegex,
        input: []const u8,
        start: usize,
        mode: matcher.Mode,
        caps: []usize,
    ) ?usize {
        const bmode: backtrack.Mode = switch (mode) {
            .search => .search,
            .anchored => .anchored,
            .full => .full,
        };
        return backtrack.runWithCallback(
            self.scratch_allocator,
            self.program.view(),
            input,
            start,
            bmode,
            caps,
            self.callout,
        ) catch null;
    }
};

test "runtime regex" {
    var re = try RuntimeRegex.init(std.testing.allocator, "(?<word>[a-z]+)-(\\d+)", .{});
    defer re.deinit();
    try std.testing.expect(re.isMatch("xx abc-123 yy"));
    var caps: [6]usize = undefined;
    const range = (try re.findCaptures("xx abc-123 yy", &caps)).?;
    try std.testing.expectEqual(@as(usize, 3), range.start);
    try std.testing.expectEqual(@as(usize, 10), range.end);
    try std.testing.expectEqualStrings("abc", "xx abc-123 yy"[caps[2]..caps[3]]);
    try std.testing.expectEqual(@as(?usize, 1), re.captureIndex("word"));
}

test "runtime capture view" {
    var re = try RuntimeRegex.init(std.testing.allocator, "(?<word>[a-z]+)-(\\d+)", .{});
    defer re.deinit();
    var caps: [6]usize = undefined;
    const range = (try re.findCaptures("xx abc-123 yy", &caps)).?;
    const view = re.captureView("xx abc-123 yy", &caps);
    try std.testing.expectEqual(range, view.range());
    try std.testing.expectEqualStrings("abc-123", view.slice());
    try std.testing.expectEqualStrings("abc", view.named("word").?);
    try std.testing.expectEqualStrings("123", view.capture(2).?);
    try std.testing.expect(view.capture(3) == null); // out of range
}

test "runtime capture buffer too small" {
    var re = try RuntimeRegex.init(std.testing.allocator, "a(b)(c)", .{});
    defer re.deinit();
    var too_small: [4]usize = undefined; // needs 8 slots
    try std.testing.expectError(
        error.CapturesBufferTooSmall,
        re.findCaptures("abc", &too_small),
    );
    try std.testing.expectError(
        error.CapturesBufferTooSmall,
        re.findAllCaptures("abc", &too_small),
    );
    // "no match" is still null, not an error.
    var caps: [8]usize = undefined;
    try std.testing.expect((try re.findCaptures("xyz", &caps)) == null);
}

test "runtime iterate with captures" {
    var re = try RuntimeRegex.init(std.testing.allocator, "(\\w)-(\\w)", .{});
    defer re.deinit();
    var caps: [6]usize = undefined;
    var it = try re.findAllCaptures("a-b c-d", &caps);
    var first = it.next().?;
    try std.testing.expectEqualStrings("a", first.capture(1).?);
    try std.testing.expectEqualStrings("b", first.capture(2).?);
    var second = it.next().?;
    try std.testing.expectEqualStrings("c", second.capture(1).?);
    try std.testing.expectEqualStrings("d", second.capture(2).?);
    try std.testing.expect(it.next() == null);
}

test "runtime replaceAll" {
    var re = try RuntimeRegex.init(std.testing.allocator, "(?<year>\\d{4})-(\\d{2})", .{});
    defer re.deinit();
    const result = try re.replaceAll(
        std.testing.allocator,
        "from 2026-11 until 2027-01",
        "${year}/$2!",
    );
    defer std.testing.allocator.free(result);
    try std.testing.expectEqualStrings("from 2026/11! until 2027/01!", result);
}

test "runtime replaceAll empty-match input" {
    var re = try RuntimeRegex.init(std.testing.allocator, "a*", .{});
    defer re.deinit();
    const runtime_result = try re.replaceAll(std.testing.allocator, "bab", "-");
    defer std.testing.allocator.free(runtime_result);
    const comptime_result = try @import("static.zig").Regex("a*", .{}).replaceAll(
        std.testing.allocator,
        "bab",
        "-",
    );
    defer std.testing.allocator.free(comptime_result);
    try std.testing.expectEqualStrings(comptime_result, runtime_result);
}
