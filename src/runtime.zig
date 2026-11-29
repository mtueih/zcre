//! Runtime-compiled regular expressions.

const std = @import("std");
const backtrack = @import("backtrack.zig");
const compiler = @import("compiler.zig");
const match_mod = @import("match.zig");
const matcher = @import("matcher.zig");
const options_mod = @import("options.zig");
const program_mod = @import("program.zig");

pub const Options = options_mod.Options;
pub const Diagnostic = compiler.Diagnostic;
pub const Range = match_mod.Range;
pub const Error = compiler.Error;

pub const RuntimeRegex = struct {
    arena: std.heap.ArenaAllocator,
    scratch_allocator: std.mem.Allocator,
    program: program_mod.Program,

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

    /// Fill `caps` with capture slots (2 * (group_count + 1) entries).
    /// Returns the overall match range.
    pub fn matchCaptures(
        self: *const RuntimeRegex,
        input: []const u8,
        caps: []usize,
    ) ?Range {
        if (caps.len < self.program.meta.group_count * 2 + 2) return null;
        return self.findRange(input, 0, .full, CapsTarget{ .user = caps });
    }

    pub fn findCaptures(
        self: *const RuntimeRegex,
        input: []const u8,
        caps: []usize,
    ) ?Range {
        if (caps.len < self.program.meta.group_count * 2 + 2) return null;
        return self.findRange(input, 0, .search, CapsTarget{ .user = caps });
    }

    pub fn findCapturesFrom(
        self: *const RuntimeRegex,
        input: []const u8,
        start: usize,
        caps: []usize,
    ) ?Range {
        if (caps.len < self.program.meta.group_count * 2 + 2) return null;
        return self.findRange(input, start, .search, CapsTarget{ .user = caps });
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
            if (range.start == range.end) {
                if (range.end >= self.input.len) {
                    self.done = true;
                } else {
                    self.pos = range.end + 1;
                }
            } else {
                self.pos = range.end;
            }
            return range;
        }
    };

    pub fn findAll(self: *const RuntimeRegex, input: []const u8) Iter {
        return .{ .regex = self, .input = input };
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
            if (self.program.meta.max_width) |max_width| {
                if (input.len > max_width) return null;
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
        return backtrack.run(
            self.scratch_allocator,
            self.program.view(),
            input,
            start,
            bmode,
            caps,
        ) catch null;
    }
};

test "runtime regex" {
    var re = try RuntimeRegex.init(std.testing.allocator, "(?<word>[a-z]+)-(\\d+)", .{});
    defer re.deinit();
    try std.testing.expect(re.isMatch("xx abc-123 yy"));
    var caps: [6]usize = undefined;
    const range = re.findCaptures("xx abc-123 yy", &caps).?;
    try std.testing.expectEqual(@as(usize, 3), range.start);
    try std.testing.expectEqual(@as(usize, 10), range.end);
    try std.testing.expectEqualStrings("abc", "xx abc-123 yy"[caps[2]..caps[3]]);
    try std.testing.expectEqual(@as(?usize, 1), re.captureIndex("word"));
}
