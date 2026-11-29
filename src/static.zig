//! Compile-time-compiled regular expressions.
//!
//! `zcre.regex("...")` returns an instance of a zero-sized type carrying the
//! compiled program as type-level constants.  Matching is allocation-free for
//! ordinary patterns; only back-reference/atomic patterns use a scratch
//! allocator in the backtracking engine.

const std = @import("std");
const compiler = @import("compiler.zig");
const backtrack = @import("backtrack.zig");
const match_mod = @import("match.zig");
const matcher = @import("matcher.zig");
const options_mod = @import("options.zig");
const program_mod = @import("program.zig");

pub const Options = options_mod.Options;
pub const Diagnostic = compiler.Diagnostic;

/// A tiny comptime-friendly bump allocator.  `std.heap.FixedBufferAllocator`
/// currently uses pointer-to-int conversions internally that the comptime
/// interpreter does not accept, so compile-time builds use this allocator
/// instead.  Allocations are never freed; the backing buffer is temporary and
/// the resulting program arrays are copied into type-level constants.
const BumpAllocator = struct {
    buffer: []align(16) u8,
    index: usize = 0,

    fn allocator(self: *BumpAllocator) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    fn alloc(
        context: *anyopaque,
        len: usize,
        alignment: std.mem.Alignment,
        ret_addr: usize,
    ) ?[*]u8 {
        _ = ret_addr;
        const self: *BumpAllocator = @ptrCast(@alignCast(context));
        const align_bytes = alignment.toByteUnits();
        const start = std.mem.alignForward(usize, self.index, align_bytes);
        if (start > self.buffer.len or len > self.buffer.len - start) return null;
        const ptr = self.buffer.ptr + start;
        self.index = start + len;
        return ptr;
    }

    fn resize(
        context: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        new_len: usize,
        ret_addr: usize,
    ) bool {
        _ = context;
        _ = memory;
        _ = alignment;
        _ = new_len;
        _ = ret_addr;
        return false;
    }

    fn remap(
        context: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        new_len: usize,
        ret_addr: usize,
    ) ?[*]u8 {
        _ = context;
        _ = memory;
        _ = alignment;
        _ = new_len;
        _ = ret_addr;
        return null;
    }

    fn free(
        context: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        ret_addr: usize,
    ) void {
        _ = context;
        _ = memory;
        _ = alignment;
        _ = ret_addr;
    }

    const vtable = std.mem.Allocator.VTable{
        .alloc = alloc,
        .resize = resize,
        .remap = remap,
        .free = free,
    };
};

pub fn Regex(comptime pattern: []const u8, comptime options: Options) type {
    @setEvalBranchQuota(10_000_000);
    return comptime blk: {
        var diag = Diagnostic.init();
        const capacity = (1 << 18) + pattern.len * 256;
        var buffer: [capacity]u8 align(16) = undefined;
        var bump = BumpAllocator{ .buffer = &buffer };
        const p = compiler.compile(bump.allocator(), pattern, options, &diag) catch |err| {
            @compileError(compileErrorText(pattern, diag, err));
        };

        const inst_count = p.insts.len;
        const groups: usize = p.meta.group_count;
        const capture_slots = (groups + 1) * 2;
        const total_slots = capture_slots + @as(usize, p.meta.mark_count);
        const levels = @as(usize, p.meta.look_depth) + 1;
        const layout = matcher.Layout.forCounts(inst_count, total_slots, levels) orelse
            @compileError("zcre: pattern is too large for compile-time matching");
        const boolean_layout = matcher.Layout.forCounts(inst_count, 0, levels) orelse
            @compileError("zcre: pattern is too large for compile-time matching");

        const Insts = [inst_count]program_mod.Inst;
        const Classes = [p.classes.len]program_mod.Class;
        const Ranges = [p.ranges.len]program_mod.Range;
        const Subs = [p.subs.len]program_mod.Sub;
        const FastRepeats = [p.fast_repeats.len]program_mod.FastRepeat;
        const Names = [p.names.len]program_mod.Name;
        const NamesBlob = [p.names_blob.len]u8;
        const Prefix = [p.prefix.len]u8;

        const insts: Insts = p.insts[0..inst_count].*;
        const classes: Classes = p.classes[0..p.classes.len].*;
        const ranges: Ranges = p.ranges[0..p.ranges.len].*;
        const subs: Subs = p.subs[0..p.subs.len].*;
        const fast_repeats: FastRepeats = p.fast_repeats[0..p.fast_repeats.len].*;
        const names: Names = p.names[0..p.names.len].*;
        const names_blob: NamesBlob = p.names_blob[0..p.names_blob.len].*;
        const prefix: Prefix = p.prefix[0..p.prefix.len].*;
        const meta = p.meta;

        break :blk struct {
            const Self = @This();

            const Storage = struct {
                pub const insts_storage = insts;
                pub const classes_storage = classes;
                pub const ranges_storage = ranges;
                pub const subs_storage = subs;
                pub const fast_repeats_storage = fast_repeats;
                pub const names_storage = names;
                pub const names_blob_storage = names_blob;
                pub const prefix_storage = prefix;
            };

            pub const pattern_bytes = pattern;
            pub const options_value = options;
            pub const group_count = groups;
            pub const capture_count = groups + 1;
            pub const capture_slot_count = capture_slots;
            pub const layout_value = layout;

            pub const program = program_mod.View{
                .insts = &Storage.insts_storage,
                .classes = &Storage.classes_storage,
                .ranges = &Storage.ranges_storage,
                .subs = &Storage.subs_storage,
                .fast_repeats = &Storage.fast_repeats_storage,
                .names = &Storage.names_storage,
                .names_blob = &Storage.names_blob_storage,
                .prefix = &Storage.prefix_storage,
                .meta = meta,
            };

            pub const MatchType = match_mod.Match(groups);
            pub const Match = MatchType;

            pub fn init() Self {
                return .{};
            }

            pub fn isMatch(self: Self, input: []const u8) bool {
                _ = self;
                if (program.meta.complex) {
                    var caps: [capture_slots]usize = undefined;
                    return findRange(input, 0, .search, &caps) != null;
                }
                if (isSimpleLiteral()) {
                    var caps: [2]usize = undefined;
                    return findRange(input, 0, .search, &caps) != null;
                }
                const mode: matcher.Mode = if (program.meta.anchored_start) .anchored else .search;
                return runPikeBoolean(input, 0, mode);
            }

            /// Full-input match (like `std.mem.eql` for a literal pattern).
            pub fn match(self: Self, input: []const u8) ?MatchType {
                _ = self;
                var caps: [capture_slots]usize = undefined;
                const end = findRange(input, 0, .full, &caps) orelse return null;
                if (end != input.len) return null;
                return MatchType.init(input, &caps, program.names, program.names_blob);
            }

            /// Leftmost match anywhere in the input.
            pub fn search(self: Self, input: []const u8) ?MatchType {
                return self.findFrom(input, 0);
            }

            pub fn find(self: Self, input: []const u8) ?MatchType {
                return self.search(input);
            }

            pub fn findFrom(self: Self, input: []const u8, start: usize) ?MatchType {
                _ = self;
                if (start > input.len) return null;
                var caps: [capture_slots]usize = undefined;
                _ = findRange(input, start, .search, &caps) orelse return null;
                return MatchType.init(input, &caps, program.names, program.names_blob);
            }

            /// Match exactly at `start` (no searching).
            pub fn findAt(self: Self, input: []const u8, start: usize) ?MatchType {
                _ = self;
                if (start > input.len) return null;
                var caps: [capture_slots]usize = undefined;
                _ = findRange(input, start, .anchored, &caps) orelse return null;
                return MatchType.init(input, &caps, program.names, program.names_blob);
            }

            pub fn captureIndex(self: Self, name: []const u8) ?usize {
                _ = self;
                const index = program.captureIndex(name) orelse return null;
                return index;
            }

            pub fn captureName(self: Self, group: usize) ?[]const u8 {
                _ = self;
                if (group > group_count) return null;
                return program.captureName(@intCast(group));
            }

            pub const Matches = struct {
                input: []const u8,
                pos: usize,
                done: bool = false,

                pub fn next(self: *Matches) ?MatchType {
                    if (self.done) return null;
                    var caps: [capture_slots]usize = undefined;
                    const end = Self.findRange(self.input, self.pos, .search, &caps) orelse {
                        self.done = true;
                        return null;
                    };
                    const m = MatchType.init(
                        self.input,
                        &caps,
                        program.names,
                        program.names_blob,
                    );
                    const start = caps[0];
                    if (end == start) {
                        if (end >= self.input.len) {
                            self.done = true;
                        } else {
                            self.pos = end + 1;
                        }
                    } else {
                        self.pos = end;
                    }
                    return m;
                }
            };

            pub fn findAll(self: Self, input: []const u8) Matches {
                _ = self;
                return .{ .input = input, .pos = 0 };
            }

            fn findRange(
                input: []const u8,
                start: usize,
                mode: matcher.Mode,
                caps: []usize,
            ) ?usize {
                if (start > input.len) return null;
                const short_candidate_search = mode == .search and
                    input.len - start <= 64 and
                    !program.meta.complex and
                    program.meta.look_depth == 0 and
                    program.meta.mark_count == 0 and
                    program.meta.first_byte_filter;
                // Short inputs go through the expanded engine first; checking
                // for the required byte there would add a scan to every
                // successful attempt.  Long inputs and fallbacks keep the
                // prefilter.
                if ((mode != .search or input.len - start > 64) and
                    !program.hasRequiredByte(input, start)) return null;

                if (mode == .full) {
                    const min_width = program.meta.min_width;
                    if (input.len < min_width) return null;
                    if (program.meta.max_width) |max_width| {
                        if (input.len > max_width) return null;
                    }
                    if (isSimpleLiteral()) {
                        if (input.len != program.prefix.len) return null;
                        if (!prefixEquals(input, 0, program.prefix, program.meta.prefix_icase)) return null;
                        caps[0] = 0;
                        caps[1] = input.len;
                        return input.len;
                    }
                    return runProgram(input, 0, .full, caps);
                }

                if (mode == .anchored) {
                    if (isSimpleLiteral()) {
                        if (start + program.prefix.len > input.len) return null;
                        if (!prefixEquals(input, start, program.prefix, program.meta.prefix_icase)) return null;
                        caps[0] = start;
                        caps[1] = start + program.prefix.len;
                        return start + program.prefix.len;
                    }
                    return runProgram(input, start, .anchored, caps);
                }

                if (isSimpleLiteral()) {
                    const found = findSubstring(input, program.prefix, start, program.meta.prefix_icase) orelse return null;
                    caps[0] = found;
                    caps[1] = found + program.prefix.len;
                    return found + program.prefix.len;
                }

                if (program.meta.anchored_start) {
                    if (start > 0) return null;
                    return runProgram(input, 0, .anchored, caps);
                }

                // Required-prefix prefilter.  A one-byte prefix is left to
                // the NFA search (which is already linear); multi-byte
                // prefixes let us skip large irrelevant regions.
                if (program.prefix.len >= 2) {
                    var from = start;
                    while (findSubstring(input, program.prefix, from, program.meta.prefix_icase)) |candidate| {
                        if (runProgram(input, candidate, .anchored, caps)) |end| {
                            return end;
                        }
                        from = candidate + 1;
                        if (from > input.len) break;
                    }
                    return null;
                }

                // A short anchored probe at the earliest possible start can
                // avoid carrying search threads through a long irrelevant
                // prefix. Limit it to one candidate so a failed probe adds
                // only a constant factor before the regular linear search.
                if (short_candidate_search) {
                    var candidate = start;
                    while (candidate < input.len and !program.canStartWith(input[candidate])) : (candidate += 1) {}
                    if (candidate == input.len) return null;
                    switch (runBacktrackingLimited(input, candidate, .anchored, caps)) {
                        .matched => |end| return end,
                        .no_match, .budget_exceeded => if (!program.hasRequiredByte(input, candidate)) return null,
                    }
                } else if (!program.meta.complex and program.meta.first_byte_filter and
                    input.len - start <= 4096)
                {
                    var candidate = start;
                    while (candidate < input.len and !program.canStartWith(input[candidate])) : (candidate += 1) {}
                    if (candidate == input.len) return null;
                    if (runProgram(input, candidate, .anchored, caps)) |end| return end;
                }

                return runProgram(input, start, .search, caps);
            }

            fn isSimpleLiteral() bool {
                return program.meta.literal_only and
                    program.meta.min_width == program.prefix.len and
                    program.meta.max_width != null and
                    program.meta.max_width.? == program.prefix.len;
            }

            fn runProgram(
                input: []const u8,
                start: usize,
                mode: matcher.Mode,
                caps: []usize,
            ) ?usize {
                if (program.meta.complex) {
                    return runBacktracking(input, start, mode, caps);
                }
                if (!@inComptime() and input.len <= 64 and
                    program.meta.look_depth == 0 and program.meta.mark_count == 0)
                {
                    switch (runBacktrackingLimited(input, start, mode, caps)) {
                        .matched => |end| return end,
                        .no_match => return null,
                        .budget_exceeded => {},
                    }
                }
                if (!program.hasRequiredByte(input, start)) return null;
                var threads: [layout.threads]matcher.Thread = undefined;
                var visited: [layout.visited]u32 = undefined;
                var caps_mem: [layout.caps]usize = undefined;
                var work: [layout.work]matcher.StackEntry = undefined;
                var best: [layout.best]usize = undefined;
                var scratch = matcher.Scratch.init(
                    layout,
                    &threads,
                    &visited,
                    &caps_mem,
                    &work,
                    &best,
                );
                return matcher.run(program, input, start, mode, caps, &scratch);
            }

            fn runPikeBoolean(
                input: []const u8,
                start: usize,
                mode: matcher.Mode,
            ) bool {
                if (!@inComptime() and input.len <= 64 and
                    program.meta.look_depth == 0 and program.meta.mark_count == 0)
                {
                    const budget = limitedBudget(input);
                    if (mode == .search and program.meta.first_byte_filter) {
                        var candidate = start;
                        while (candidate < input.len and !program.canStartWith(input[candidate])) : (candidate += 1) {}
                        if (candidate == input.len) return false;
                        switch (backtrack.runLimitedBoolean(
                            program,
                            input,
                            candidate,
                            .anchored,
                            budget,
                        ) catch .budget_exceeded) {
                            .matched => return true,
                            .no_match, .budget_exceeded => {},
                        }
                    } else {
                        switch (backtrack.runLimitedBoolean(
                            program,
                            input,
                            start,
                            switch (mode) {
                                .search => .search,
                                .anchored => .anchored,
                                .full => .full,
                            },
                            budget,
                        ) catch .budget_exceeded) {
                            .matched => return true,
                            .no_match => return false,
                            .budget_exceeded => {},
                        }
                    }
                }
                var threads: [boolean_layout.threads]matcher.Thread = undefined;
                var visited: [boolean_layout.visited]u32 = undefined;
                var caps_mem: [boolean_layout.caps]usize = undefined;
                var work: [boolean_layout.work]matcher.StackEntry = undefined;
                var best: [boolean_layout.best]usize = undefined;
                var scratch = matcher.Scratch.init(
                    boolean_layout,
                    &threads,
                    &visited,
                    &caps_mem,
                    &work,
                    &best,
                );
                return matcher.runBoolean(program, input, start, mode, &scratch);
            }

            fn limitedBudget(input: []const u8) usize {
                const product = std.math.mul(usize, input.len + 1, program.insts.len + 1) catch 25_000;
                const scaled = std.math.mul(usize, product, 4) catch 100_000;
                return @max(@min(scaled, 100_000), 256);
            }

            inline fn runBacktrackingLimited(
                input: []const u8,
                start: usize,
                mode: matcher.Mode,
                caps: []usize,
            ) backtrack.LimitedResult {
                return backtrack.runLimited(
                    std.heap.smp_allocator,
                    program,
                    input,
                    start,
                    switch (mode) {
                        .search => .search,
                        .anchored => .anchored,
                        .full => .full,
                    },
                    caps,
                    limitedBudget(input),
                ) catch .budget_exceeded;
            }

            fn runBacktracking(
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
                if (@inComptime()) {
                    var bt_buffer: [4 << 20]u8 = undefined;
                    var fba = std.heap.FixedBufferAllocator.init(&bt_buffer);
                    return backtrack.run(fba.allocator(), program, input, start, bmode, caps) catch null;
                } else {
                    return backtrack.run(std.heap.smp_allocator, program, input, start, bmode, caps) catch null;
                }
            }

            pub fn replaceAll(
                self: Self,
                allocator: std.mem.Allocator,
                input: []const u8,
                replacement: []const u8,
            ) ![]u8 {
                _ = self;
                var output: std.ArrayList(u8) = .empty;
                errdefer output.deinit(allocator);

                var iterator = Matches{ .input = input, .pos = 0 };
                var last_end: usize = 0;
                while (iterator.next()) |m| {
                    try output.appendSlice(allocator, input[last_end..m.start()]);
                    try appendReplacement(allocator, &output, replacement, m);
                    last_end = m.end();
                }
                try output.appendSlice(allocator, input[last_end..]);
                return output.toOwnedSlice(allocator);
            }

            fn appendReplacement(
                allocator: std.mem.Allocator,
                output: *std.ArrayList(u8),
                replacement: []const u8,
                m: MatchType,
            ) !void {
                var i: usize = 0;
                while (i < replacement.len) {
                    const c = replacement[i];
                    if (c != '$') {
                        try output.append(allocator, c);
                        i += 1;
                        continue;
                    }
                    i += 1;
                    if (i >= replacement.len) {
                        try output.append(allocator, '$');
                        break;
                    }
                    if (replacement[i] == '$') {
                        try output.append(allocator, '$');
                        i += 1;
                        continue;
                    }
                    if (replacement[i] == '{') {
                        i += 1;
                        const begin = i;
                        while (i < replacement.len and replacement[i] != '}') i += 1;
                        if (i >= replacement.len) {
                            try output.appendSlice(allocator, replacement[begin - 2 ..]);
                            break;
                        }
                        const name = replacement[begin..i];
                        i += 1;
                        if (m.namedRuntime(name)) |text| {
                            try output.appendSlice(allocator, text);
                        }
                        continue;
                    }
                    if (replacement[i] >= '0' and replacement[i] <= '9') {
                        const group = replacement[i] - '0';
                        i += 1;
                        if (m.capture(group)) |text| {
                            try output.appendSlice(allocator, text);
                        }
                        continue;
                    }
                    try output.append(allocator, '$');
                }
            }
        };
    };
}

fn compileErrorText(
    comptime pattern: []const u8,
    diag: Diagnostic,
    err: anyerror,
) []const u8 {
    const kind: []const u8 = switch (err) {
        error.OutOfMemory => "pattern is too large for compile-time compilation (use RuntimeRegex)",
        error.PatternTooComplex => "pattern is too complex",
        else => "invalid regular expression",
    };
    return std.fmt.comptimePrint(
        "zcre: {s}\n  pattern: \"{s}\"\n  at byte {d}: {s}",
        .{ kind, pattern, diag.offset, diag.message },
    );
}

fn prefixEquals(input: []const u8, start: usize, prefix: []const u8, icase: bool) bool {
    if (start + prefix.len > input.len) return false;
    for (prefix, 0..) |byte, i| {
        if (!matcher.literalEquals(byte, input[start + i], icase)) return false;
    }
    return true;
}

fn findSubstring(
    input: []const u8,
    needle: []const u8,
    start: usize,
    icase: bool,
) ?usize {
    if (needle.len == 0) return start;
    if (start > input.len or needle.len > input.len - start) return null;
    const limit = input.len - needle.len;
    var i = start;
    while (i <= limit) : (i += 1) {
        if (prefixEquals(input, i, needle, icase)) return i;
    }
    return null;
}

test "static regex basics" {
    const re = zcre_regex("a(b+)c");
    try std.testing.expect(re.isMatch("xxabbbcyy"));
    const m = re.search("xxabbbcyy").?;
    try std.testing.expectEqualStrings("abbbc", m.slice());
    try std.testing.expectEqualStrings("bbb", m.get(1).?);
    try std.testing.expect(re.match("abbbc") != null);
    try std.testing.expect(re.match("abbb") == null);
}

fn zcre_regex(comptime pattern: []const u8) Regex(pattern, .{}) {
    return .{};
}
