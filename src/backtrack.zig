//! Bounded backtracking engine for patterns the Pike VM cannot handle:
//! back-references, atomic groups / possessive quantifiers, and unbounded
//! repeats whose body can match empty.  The last class needs PCRE's
//! "the final empty iteration wins the captures" semantics, which the Pike
//! VM's per-PC state deduplication cannot reproduce; `setmark`/`progress`
//! implement the empty-iteration guard here.
//!
//! The engine keeps an explicit alternative stack and a capture undo log, so
//! it never recurses with input length.  It is intentionally separate from
//! the linear-time Pike VM; ordinary patterns never reach this code.

const std = @import("std");
const program = @import("program.zig");
const matcher = @import("matcher.zig");

pub const Error = error{ OutOfMemory, StepLimitExceeded };

pub const LimitedResult = union(enum) {
    matched: usize,
    no_match,
    budget_exceeded,
};

pub const Mode = enum { search, anchored, full };

const Frame = struct {
    pc: u32,
    pos: usize,
    log_len: usize,
};

const LogEntry = struct {
    slot: u32,
    old: usize,
};

const Runner = struct {
    allocator: std.mem.Allocator,
    prog: program.View,
    input: []const u8,
    caps: []usize,
    frames: std.ArrayList(Frame) = .empty,
    log: std.ArrayList(LogEntry) = .empty,
    fixed_workspace: bool = false,
    attempt_start: usize = 0,
    epsilon_steps: usize = 0,
    last_pos: usize = 0,
    steps_left: usize = std.math.maxInt(usize),

    fn init(
        allocator: std.mem.Allocator,
        prog: program.View,
        input: []const u8,
        caps: []usize,
    ) Runner {
        return .{
            .allocator = allocator,
            .prog = prog,
            .input = input,
            .caps = caps,
        };
    }

    fn deinit(self: *Runner) void {
        if (self.fixed_workspace) return;
        self.frames.deinit(self.allocator);
        self.log.deinit(self.allocator);
    }

    fn logSave(self: *Runner, slot: u32, value: usize) Error!void {
        if (slot >= self.caps.len) return;
        const entry = LogEntry{ .slot = slot, .old = self.caps[slot] };
        if (self.fixed_workspace) {
            if (self.log.items.len >= self.log.capacity) return error.OutOfMemory;
            self.log.appendAssumeCapacity(entry);
        } else {
            try self.log.append(self.allocator, entry);
        }
        self.caps[slot] = value;
    }

    fn restoreTo(self: *Runner, target: usize) void {
        while (self.log.items.len > target) {
            const entry = self.log.pop().?;
            self.caps[entry.slot] = entry.old;
        }
    }

    fn pushFrame(self: *Runner, pc: u32, pos: usize) Error!void {
        const frame = Frame{
            .pc = pc,
            .pos = pos,
            .log_len = self.log.items.len,
        };
        if (self.fixed_workspace) {
            if (self.frames.items.len >= self.frames.capacity) return error.OutOfMemory;
            self.frames.appendAssumeCapacity(frame);
        } else {
            try self.frames.append(self.allocator, frame);
        }
    }

    fn popFrame(self: *Runner) ?Frame {
        if (self.frames.items.len == 0) return null;
        const frame = self.frames.pop().?;
        self.restoreTo(frame.log_len);
        return frame;
    }

    fn mergeCaps(self: *Runner, source: []const usize) Error!void {
        const limit = @min(self.caps.len, source.len);
        for (0..limit) |slot| {
            if (self.caps[slot] != source[slot]) {
                try self.logSave(@intCast(slot), source[slot]);
            }
        }
    }

    fn epsilonLimit(self: *const Runner) usize {
        return self.prog.insts.len * 16 + 256;
    }

    fn runFrom(self: *Runner, pc_start: u32, start: usize, must_end: bool) Error!?usize {
        var pc = pc_start;
        var pos = start;
        self.epsilon_steps = 0;
        self.last_pos = pos;

        while (true) {
            if (self.steps_left == 0) return error.StepLimitExceeded;
            self.steps_left -= 1;
            if (pos != self.last_pos) {
                self.last_pos = pos;
                self.epsilon_steps = 0;
            }
            if (self.epsilon_steps > self.epsilonLimit()) {
                const frame = self.popFrame() orelse return null;
                pc = frame.pc;
                pos = frame.pos;
                self.epsilon_steps = 0;
                continue;
            }
            if (pc >= self.prog.insts.len) return null;
            if (self.prog.fastRepeatAt(pc)) |repeat| {
                const available = self.input.len - pos;
                const maximum: usize = if (repeat.max_plus1 == 0)
                    available
                else
                    @min(available, @as(usize, repeat.max_plus1 - 1));
                var count: usize = 0;
                while (count < maximum and fastRepeatMatches(self.prog, repeat, self.input[pos + count])) : (count += 1) {}
                const minimum: usize = repeat.min;

                if (count > self.steps_left) return error.StepLimitExceeded;
                self.steps_left -= count;

                if (count < minimum) {
                    const frame = self.popFrame() orelse return null;
                    pc = frame.pc;
                    pos = frame.pos;
                    self.epsilon_steps = 0;
                    continue;
                }

                if (repeat.greedy != 0) {
                    var alternative = minimum;
                    while (alternative < count) : (alternative += 1) {
                        try self.pushFrame(repeat.end, pos + alternative);
                    }
                    pos += count;
                } else {
                    var alternative = count;
                    while (alternative > minimum + 1) {
                        try self.pushFrame(repeat.end, pos + alternative);
                        alternative -= 1;
                    }
                    if (count > minimum) {
                        try self.pushFrame(repeat.end, pos + minimum + 1);
                    }
                    pos += minimum;
                }
                pc = repeat.end;
                if (count == 0) {
                    self.epsilon_steps += 1;
                } else {
                    self.epsilon_steps = 0;
                }
                continue;
            }
            const inst = self.prog.insts[pc];
            switch (inst.op) {
                .jmp => {
                    pc = inst.x;
                    self.epsilon_steps += 1;
                },
                .split => {
                    try self.pushFrame(inst.y, pos);
                    pc = inst.x;
                    self.epsilon_steps += 1;
                },
                .save => {
                    try self.logSave(inst.x, pos);
                    pc += 1;
                    self.epsilon_steps += 1;
                },
                .setmark => {
                    // Hidden progress slot; logged so backtracking restores it.
                    try self.logSave(inst.x, pos);
                    pc += 1;
                    self.epsilon_steps += 1;
                },
                .progress => {
                    // The loop body matched empty: PCRE stops iterating and
                    // keeps this iteration's captures.
                    if (inst.x < self.caps.len and self.caps[inst.x] == pos) {
                        pc = inst.y;
                    } else {
                        pc += 1;
                    }
                    self.epsilon_steps += 1;
                },
                .assert => {
                    if (!matcher.assertHolds(@fromBackingInt(@intCast(inst.x)), self.input, pos, self.attempt_start)) {
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                    } else {
                        pc += 1;
                        self.epsilon_steps += 1;
                    }
                },
                .literal => {
                    if (pos >= self.input.len or
                        !matcher.literalEquals(@intCast(inst.x), self.input[pos], (inst.y & 1) != 0))
                    {
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                    } else {
                        pos += 1;
                        pc += 1;
                        self.epsilon_steps = 0;
                    }
                },
                .class => {
                    if (pos >= self.input.len or
                        !matcher.classMatches(self.prog, inst.x, self.input[pos], (inst.y & 1) != 0))
                    {
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                    } else {
                        pos += 1;
                        pc += 1;
                        self.epsilon_steps = 0;
                    }
                },
                .any => {
                    if (pos >= self.input.len or
                        ((inst.y & 1) == 0 and self.input[pos] == '\n'))
                    {
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                    } else {
                        pos += 1;
                        pc += 1;
                        self.epsilon_steps = 0;
                    }
                },
                .backref => {
                    const group = inst.x;
                    const begin_slot = @as(usize, group) * 2;
                    if (begin_slot + 1 >= self.caps.len) {
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                        continue;
                    }
                    const begin = self.caps[begin_slot];
                    const end = self.caps[begin_slot + 1];
                    if (begin == matcher.unset or end == matcher.unset or begin > end or end > self.input.len) {
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                        continue;
                    }
                    const length = end - begin;
                    if (pos + length > self.input.len) {
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                        continue;
                    }
                    const icase = (inst.y & 1) != 0;
                    var ok = true;
                    for (0..length) |i| {
                        if (!matcher.literalEquals(self.input[begin + i], self.input[pos + i], icase)) {
                            ok = false;
                            break;
                        }
                    }
                    if (!ok) {
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                    } else {
                        pos += length;
                        pc += 1;
                        self.epsilon_steps = 0;
                    }
                },
                .look => {
                    const sub = self.prog.subs[inst.x];
                    const negated = (inst.y & 1) != 0;
                    if (sub.kind == .look_behind and pos < sub.width) {
                        if (negated) {
                            pc += 1;
                            self.epsilon_steps += 1;
                            continue;
                        }
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                        continue;
                    }
                    var sub_start = pos;
                    if (sub.kind == .look_behind) {
                        sub_start = pos - sub.width;
                    }
                    const sub_caps = try self.allocator.dupe(usize, self.caps);
                    defer self.allocator.free(sub_caps);
                    var sub_runner = Runner.init(self.allocator, self.prog, self.input, sub_caps);
                    defer sub_runner.deinit();
                    sub_runner.attempt_start = sub_start;
                    const sub_end = try sub_runner.runFrom(sub.start, sub_start, false);
                    const ok = if (sub_end) |end|
                        (sub.kind != .look_behind or end == pos)
                    else
                        false;
                    if (negated) {
                        if (ok) {
                            const frame = self.popFrame() orelse return null;
                            pc = frame.pc;
                            pos = frame.pos;
                            self.epsilon_steps = 0;
                        } else {
                            pc += 1;
                            self.epsilon_steps += 1;
                        }
                    } else {
                        if (!ok) {
                            const frame = self.popFrame() orelse return null;
                            pc = frame.pc;
                            pos = frame.pos;
                            self.epsilon_steps = 0;
                        } else {
                            try self.mergeCaps(sub_caps);
                            pc += 1;
                            self.epsilon_steps += 1;
                        }
                    }
                },
                .atomic => {
                    const sub = self.prog.subs[inst.x];
                    const sub_caps = try self.allocator.dupe(usize, self.caps);
                    defer self.allocator.free(sub_caps);
                    var sub_runner = Runner.init(self.allocator, self.prog, self.input, sub_caps);
                    defer sub_runner.deinit();
                    sub_runner.attempt_start = self.attempt_start;
                    const sub_end = try sub_runner.runFrom(sub.start, pos, false) orelse {
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                        continue;
                    };
                    try self.mergeCaps(sub_caps);
                    pos = sub_end;
                    pc += 1;
                    self.epsilon_steps = 0;
                },
                .match => {
                    if (must_end and pos != self.input.len) {
                        const frame = self.popFrame() orelse return null;
                        pc = frame.pc;
                        pos = frame.pos;
                        self.epsilon_steps = 0;
                    } else {
                        return pos;
                    }
                },
            }
        }
    }
};

fn fastRepeatMatches(prog: program.View, repeat: program.FastRepeat, byte: u8) bool {
    return switch (repeat.atom_kind) {
        .literal => matcher.literalEquals(@intCast(repeat.atom_x), byte, (repeat.atom_y & 1) != 0),
        .class => matcher.classMatches(prog, repeat.atom_x, byte, (repeat.atom_y & 1) != 0),
        .any => (repeat.atom_y & 1) != 0 or byte != '\n',
    };
}

/// The acyclic fast path can only expand programs whose control flow always
/// moves forward: loops stay in the bytecode interpreter above.  Instructions
/// inside a `FastRepeat` range are executed by the repeat scanner, so their
/// back-edges are irrelevant.  Keeping the program small bounds the amount of
/// code the inliner has to duplicate.
pub fn canExpand(comptime prog: program.View) bool {
    @setEvalBranchQuota(100_000);
    if (prog.meta.complex or prog.meta.look_depth != 0 or prog.meta.mark_count != 0) return false;
    if (prog.insts.len > 64) return false;
    const covered = comptime repeatCoverage(prog);
    for (prog.insts, 0..) |inst, i| {
        if (covered[i]) continue;
        switch (inst.op) {
            .save, .literal, .class, .any, .assert, .match => {},
            .jmp => if (inst.x <= i) return false,
            .split => if (inst.x <= i or inst.y <= i) return false,
            else => return false,
        }
    }
    return true;
}

fn repeatCoverage(comptime prog: program.View) [prog.insts.len]bool {
    @setEvalBranchQuota(100_000);
    var covered: [prog.insts.len]bool = undefined;
    @memset(&covered, false);
    for (prog.fast_repeats) |repeat| {
        for (repeat.start..repeat.end) |pc| covered[pc] = true;
    }
    return covered;
}

/// Program counters that can appear in a saved frame.
fn resumeTargets(comptime prog: program.View) [prog.insts.len]bool {
    @setEvalBranchQuota(100_000);
    var targets: [prog.insts.len]bool = undefined;
    @memset(&targets, false);
    const covered = comptime repeatCoverage(prog);
    for (prog.insts, 0..) |inst, i| {
        if (covered[i]) continue;
        if (inst.op == .split and inst.y < prog.insts.len) targets[inst.y] = true;
    }
    for (prog.fast_repeats) |repeat| {
        if (repeat.end < prog.insts.len) targets[repeat.end] = true;
    }
    return targets;
}

fn fastRepeatFor(comptime prog: program.View, comptime pc: u32) ?program.FastRepeat {
    @setEvalBranchQuota(100_000);
    inline for (prog.fast_repeats) |repeat| {
        if (repeat.start == pc) return repeat;
    }
    return null;
}

fn setByte(bits: *[4]u64, byte: u8) void {
    bits[byte >> 6] |= @as(u64, 1) << @intCast(byte & 63);
}

fn byteInSet(bits: [4]u64, byte: u8) bool {
    return ((bits[byte >> 6] >> @intCast(byte & 63)) & 1) != 0;
}

fn atomBytes(
    comptime prog: program.View,
    comptime kind: program.RepeatAtomKind,
    comptime x: u32,
    comptime y: u32,
) [4]u64 {
    @setEvalBranchQuota(1_000_000);
    var bits: [4]u64 = .{ 0, 0, 0, 0 };
    switch (kind) {
        .literal => {
            const byte: u8 = @intCast(x);
            setByte(&bits, byte);
            if ((y & 1) != 0 and byte < 0x80 and std.ascii.isAlphabetic(byte)) {
                setByte(&bits, if (std.ascii.isLower(byte)) std.ascii.toUpper(byte) else std.ascii.toLower(byte));
            }
        },
        .class => for (0..256) |i| {
            if (matcher.classMatches(prog, x, @intCast(i), (y & 1) != 0)) {
                setByte(&bits, @intCast(i));
            }
        },
        .any => for (0..256) |i| {
            if ((y & 1) != 0 or i != '\n') setByte(&bits, @intCast(i));
        },
    }
    return bits;
}

/// First bytes that the continuation starting at `start` can consume, or null
/// when the continuation may match empty / cannot be analyzed.  Used to skip
/// repeat lengths whose next byte can never start the continuation.
fn nextByteSet(comptime prog: program.View, comptime start: u32) ?[4]u64 {
    @setEvalBranchQuota(1_000_000);
    if (start >= prog.insts.len) return null;
    var seen: [prog.insts.len]bool = undefined;
    @memset(&seen, false);
    var stack: [prog.insts.len + 1]u32 = undefined;
    var top: usize = 1;
    stack[0] = start;
    var bits: [4]u64 = .{ 0, 0, 0, 0 };
    while (top > 0) {
        top -= 1;
        const pc = stack[top];
        if (pc >= prog.insts.len) return null;
        if (seen[pc]) continue;
        seen[pc] = true;
        if (comptime fastRepeatFor(prog, pc)) |repeat| {
            const atom = atomBytes(prog, repeat.atom_kind, repeat.atom_x, repeat.atom_y);
            for (0..4) |word| bits[word] |= atom[word];
            continue;
        }
        const inst = prog.insts[pc];
        switch (inst.op) {
            .literal => {
                const atom = atomBytes(prog, .literal, inst.x, inst.y);
                for (0..4) |word| bits[word] |= atom[word];
            },
            .class => {
                const atom = atomBytes(prog, .class, inst.x, inst.y);
                for (0..4) |word| bits[word] |= atom[word];
            },
            .any => {
                const atom = atomBytes(prog, .any, 0, inst.y);
                for (0..4) |word| bits[word] |= atom[word];
            },
            .save, .assert => {
                if (top == stack.len) return null;
                stack[top] = pc + 1;
                top += 1;
            },
            .jmp => {
                if (top == stack.len) return null;
                stack[top] = inst.x;
                top += 1;
            },
            .split => {
                if (top + 2 > stack.len) return null;
                stack[top] = inst.x;
                stack[top + 1] = inst.y;
                top += 2;
            },
            else => return null,
        }
    }
    return bits;
}

/// A capture log entry sized for the short-input fast path.  Positions never
/// exceed the 64-byte input bound, so `old` stores `value + 1` and uses zero
/// for "unset".
const CompactLog = struct {
    slot: u16,
    old: u8,
};

/// Executes an acyclic program with every instruction expanded at compile
/// time.  `step` is instantiated once per program counter and inlines its
/// successor, so a straight-line run has no dispatch loop at all.  Failures
/// jump to `resumeFrom`, which is kept out of line: it is only reached when
/// backtracking, and inlining all resume points into every step would make
/// the generated code quadratic.
fn AcyclicRunner(comptime prog: program.View, comptime track: bool) type {
    return struct {
        const Self = @This();
        const inst_count = prog.insts.len;
        // A successful or failing walk visits each program counter at most
        // once, so these bounds are exact for acyclic programs.  Keeping the
        // arrays small also keeps the call below the stack-probe threshold.
        const frame_capacity = inst_count + 2;
        const log_capacity = inst_count + 1;

        const FrameKind = enum(u8) {
            plain,
            greedy,
            lazy,
        };

        /// A saved alternative.  Repeat alternatives are materialized lazily:
        /// the frame remembers the next shorter/longer length and is re-pushed
        /// only when the current length's continuation fails.
        const ExpandedFrame = struct {
            pos: u8,
            next: u8,
            limit: u8,
            pc: u8,
            kind: FrameKind,
            log_len: u8,
        };

        const compact_cap_count = if (track) prog.captureSlotCount() else 0;
        const compact_unset: u8 = 0xff;

        input: []const u8,
        out_caps: []usize,
        compact_caps: [compact_cap_count]u8 = undefined,
        frames: [frame_capacity]ExpandedFrame = undefined,
        frame_len: usize = 0,
        log: [log_capacity]CompactLog = undefined,
        log_len: usize = 0,
        steps_left: usize,
        attempt_start: usize = 0,
        must_end: bool = false,

        /// Class membership for every compiled class, folded once at compile
        /// time into a 256-bit set.  The second index selects the icase
        /// variant.
        const class_bits = buildClassBits(prog);

        fn buildClassBits(comptime p: program.View) [p.classes.len][2][4]u64 {
            @setEvalBranchQuota(1_000_000);
            var result: [p.classes.len][2][4]u64 = undefined;
            for (0..p.classes.len) |class_index| {
                for (0..2) |icase| {
                    var bits: [4]u64 = .{ 0, 0, 0, 0 };
                    for (0..256) |byte| {
                        if (matcher.classMatches(
                            p,
                            @intCast(class_index),
                            @intCast(byte),
                            icase != 0,
                        )) {
                            bits[byte / 64] |= @as(u64, 1) << @intCast(byte % 64);
                        }
                    }
                    result[class_index][icase] = bits;
                }
            }
            return result;
        }

        inline fn containsBit(bits: [4]u64, byte: u8) bool {
            return ((bits[byte >> 6] >> @intCast(byte & 63)) & 1) != 0;
        }

        inline fn literalMatches(comptime inst: program.Inst, byte: u8) bool {
            const expected: u8 = @intCast(inst.x);
            if (comptime (inst.y & 1) == 0) return byte == expected;
            return matcher.literalEquals(expected, byte, true);
        }

        inline fn repeatMatches(comptime repeat: program.FastRepeat, byte: u8) bool {
            return switch (repeat.atom_kind) {
                .literal => blk: {
                    const expected: u8 = @intCast(repeat.atom_x);
                    if (comptime (repeat.atom_y & 1) == 0) break :blk byte == expected;
                    break :blk matcher.literalEquals(expected, byte, true);
                },
                .class => containsBit(
                    class_bits[repeat.atom_x][@intFromBool((repeat.atom_y & 1) != 0)],
                    byte,
                ),
                .any => (repeat.atom_y & 1) != 0 or byte != '\n',
            };
        }

        inline fn pushFrame(self: *Self, comptime pc: u32, pos: usize) Error!void {
            if (self.steps_left == 0) return error.StepLimitExceeded;
            self.steps_left -= 1;
            if (self.frame_len == frame_capacity) return error.OutOfMemory;
            self.frames[self.frame_len] = .{
                .pos = @intCast(pos),
                .next = 0,
                .limit = 0,
                .pc = @intCast(pc),
                .kind = .plain,
                .log_len = @intCast(self.log_len),
            };
            self.frame_len += 1;
        }

        inline fn pushHold(
            self: *Self,
            pc: u32,
            base: usize,
            next: usize,
            limit: usize,
            comptime kind: FrameKind,
        ) Error!void {
            if (self.steps_left == 0) return error.StepLimitExceeded;
            self.steps_left -= 1;
            if (self.frame_len == frame_capacity) return error.OutOfMemory;
            self.frames[self.frame_len] = .{
                .pos = @intCast(base),
                .next = @intCast(next),
                .limit = @intCast(limit),
                .pc = @intCast(pc),
                .kind = kind,
                .log_len = @intCast(self.log_len),
            };
            self.frame_len += 1;
        }

        inline fn getCap(self: *const Self, comptime slot: u32) usize {
            if (comptime !track) unreachable;
            const value = self.compact_caps[slot];
            return if (value == compact_unset) matcher.unset else value;
        }

        inline fn setCap(self: *Self, comptime slot: u32, value: usize) void {
            if (comptime !track) unreachable;
            self.compact_caps[slot] = if (value == matcher.unset) compact_unset else @intCast(value);
        }

        inline fn logSave(self: *Self, comptime slot: u32, value: usize) Error!void {
            if (comptime !track) unreachable;
            // A failure with no pending alternative ends the attempt; the
            // caller resets captures before the next one, so only saves made
            // while backtracking is possible need an undo entry.
            if (self.frame_len == 0) {
                self.setCap(slot, value);
                return;
            }
            if (self.log_len == log_capacity) return error.OutOfMemory;
            const old = self.compact_caps[slot];
            self.log[self.log_len] = .{
                .slot = @intCast(slot),
                .old = old,
            };
            self.log_len += 1;
            self.setCap(slot, value);
        }

        noinline fn failure(self: *Self) Error!?usize {
            if (self.frame_len == 0) return null;
            self.frame_len -= 1;
            const frame = self.frames[self.frame_len];
            const log_len: usize = frame.log_len;
            if (comptime track) {
                while (self.log_len > log_len) {
                    self.log_len -= 1;
                    const entry = self.log[self.log_len];
                    self.compact_caps[entry.slot] = entry.old;
                }
            } else {
                self.log_len = log_len;
            }
            const base: usize = frame.pos;
            switch (frame.kind) {
                .plain => return self.resumeFrom(frame.pc, base),
                .greedy => {
                    const next: usize = frame.next;
                    if (next > frame.limit) {
                        try self.pushHold(frame.pc, base, next - 1, frame.limit, .greedy);
                    }
                    return self.resumeFrom(frame.pc, base + next);
                },
                .lazy => {
                    const next: usize = frame.next;
                    if (next < frame.limit) {
                        try self.pushHold(frame.pc, base, next + 1, frame.limit, .lazy);
                    }
                    return self.resumeFrom(frame.pc, base + next);
                },
            }
        }

        noinline fn resumeFrom(self: *Self, pc: u32, pos: usize) Error!?usize {
            switch (pc) {
                inline 0...@as(u32, inst_count - 1) => |ipc| {
                    if (comptime resumeTargets(prog)[ipc]) return self.step(ipc, pos);
                    return null;
                },
                else => return null,
            }
        }

        inline fn step(self: *Self, comptime pc: u32, pos: usize) Error!?usize {
            if (comptime pc >= inst_count) return null;
            if (comptime fastRepeatFor(prog, pc)) |repeat| {
                return self.fastRepeat(repeat, pos);
            }
            const inst = comptime prog.insts[pc];
            switch (inst.op) {
                .literal => {
                    if (pos >= self.input.len or !literalMatches(inst, self.input[pos])) {
                        return self.failure();
                    }
                    return self.step(pc + 1, pos + 1);
                },
                .class => {
                    if (pos >= self.input.len or !containsBit(
                        class_bits[inst.x][@intFromBool((inst.y & 1) != 0)],
                        self.input[pos],
                    )) {
                        return self.failure();
                    }
                    return self.step(pc + 1, pos + 1);
                },
                .any => {
                    if (pos >= self.input.len or ((inst.y & 1) == 0 and self.input[pos] == '\n')) {
                        return self.failure();
                    }
                    return self.step(pc + 1, pos + 1);
                },
                .split => {
                    try self.pushFrame(inst.y, pos);
                    return self.step(inst.x, pos);
                },
                .jmp => return self.step(inst.x, pos),
                .save => {
                    if (comptime track) try self.logSave(inst.x, pos);
                    return self.step(pc + 1, pos);
                },
                .assert => {
                    if (!matcher.assertHolds(
                        @fromBackingInt(@intCast(inst.x)),
                        self.input,
                        pos,
                        self.attempt_start,
                    )) {
                        return self.failure();
                    }
                    return self.step(pc + 1, pos);
                },
                .match => {
                    if (self.must_end and pos != self.input.len) return self.failure();
                    if (comptime track) {
                        inline for (0..compact_cap_count) |slot| {
                            self.out_caps[slot] = self.getCap(slot);
                        }
                    }
                    return pos;
                },
                else => unreachable,
            }
        }

        inline fn fastRepeat(self: *Self, comptime repeat: program.FastRepeat, pos: usize) Error!?usize {
            const available = self.input.len - pos;
            const maximum: usize = if (repeat.max_plus1 == 0)
                available
            else
                @min(available, @as(usize, repeat.max_plus1 - 1));
            var count: usize = 0;
            while (count < maximum and repeatMatches(repeat, self.input[pos + count])) : (count += 1) {}
            if (count > self.steps_left) return error.StepLimitExceeded;
            self.steps_left -= count;

            const minimum: usize = repeat.min;
            if (count < minimum) return self.failure();
            if (comptime nextByteSet(prog, repeat.end)) |bits| {
                var viable = false;
                var length = minimum;
                while (length <= count) : (length += 1) {
                    const at = pos + length;
                    if (at < self.input.len and byteInSet(bits, self.input[at])) {
                        viable = true;
                        break;
                    }
                }
                if (!viable) return self.failure();
            }
            if (repeat.greedy != 0) {
                if (count > minimum) {
                    try self.pushHold(repeat.end, pos, count - 1, minimum, .greedy);
                }
                return self.step(repeat.end, pos + count);
            }
            if (count > minimum) {
                try self.pushHold(repeat.end, pos, minimum + 1, count, .lazy);
            }
            return self.step(repeat.end, pos + minimum);
        }

        inline fn resetCaps(self: *Self) void {
            if (comptime track) @memset(&self.compact_caps, compact_unset);
        }

        fn run(self: *Self, start: usize, mode: Mode) Error!?usize {
            return switch (mode) {
                .full => blk: {
                    self.resetCaps();
                    self.attempt_start = 0;
                    self.must_end = true;
                    break :blk self.step(0, 0);
                },
                .anchored => blk: {
                    self.resetCaps();
                    self.attempt_start = start;
                    self.must_end = false;
                    break :blk self.step(0, start);
                },
                .search => blk: {
                    var pos = start;
                    self.must_end = false;
                    while (pos <= self.input.len) : (pos += 1) {
                        self.resetCaps();
                        self.frame_len = 0;
                        self.log_len = 0;
                        self.attempt_start = pos;
                        if (try self.step(0, pos)) |found| break :blk found;
                    }
                    break :blk null;
                },
            };
        }
    };
}

fn runExpanded(
    comptime prog: program.View,
    comptime track: bool,
    input: []const u8,
    start: usize,
    mode: Mode,
    caps: []usize,
    step_budget: usize,
) Error!LimitedResult {
    const Expanded = AcyclicRunner(prog, track);
    var runner = Expanded{
        .input = input,
        .out_caps = caps,
        .steps_left = step_budget,
    };
    const end = runner.run(start, mode) catch |err| switch (err) {
        error.StepLimitExceeded => return .budget_exceeded,
        else => return err,
    };
    return if (end) |found| .{ .matched = found } else .no_match;
}

/// Try a regular program with bounded backtracking. This is a short-input fast
/// path; callers fall back to the Pike VM when the step budget or workspace is
/// exhausted. Programs with look-around or hidden nullable-loop slots are
/// left to the normal engines.
pub inline fn runLimited(
    allocator: std.mem.Allocator,
    comptime prog: program.View,
    input: []const u8,
    start: usize,
    mode: Mode,
    caps: []usize,
    step_budget: usize,
) Error!LimitedResult {
    if (start > input.len) return .no_match;
    if (input.len > 64) return .budget_exceeded;
    if (prog.meta.complex or prog.meta.look_depth != 0 or prog.meta.mark_count != 0 or
        caps.len < prog.captureSlotCount())
    {
        return .budget_exceeded;
    }
    if (comptime canExpand(prog)) {
        return runExpanded(prog, true, input, start, mode, caps, step_budget);
    }
    return runInterpreted(allocator, prog, input, start, mode, caps, step_budget);
}

/// Boolean variant of `runLimited`: capture bookkeeping is compiled out.
pub inline fn runLimitedBoolean(
    comptime prog: program.View,
    input: []const u8,
    start: usize,
    mode: Mode,
    step_budget: usize,
) Error!LimitedResult {
    if (start > input.len) return .no_match;
    if (input.len > 64) return .budget_exceeded;
    if (prog.meta.complex or prog.meta.look_depth != 0 or prog.meta.mark_count != 0) {
        return .budget_exceeded;
    }
    if (comptime canExpand(prog)) {
        return runExpanded(prog, false, input, start, mode, &.{}, step_budget);
    }
    return .budget_exceeded;
}

fn runInterpreted(
    allocator: std.mem.Allocator,
    comptime prog: program.View,
    input: []const u8,
    start: usize,
    mode: Mode,
    caps: []usize,
    step_budget: usize,
) Error!LimitedResult {
    var frame_buffer: [96]Frame = undefined;
    var log_buffer: [128]LogEntry = undefined;
    var runner = Runner.init(allocator, prog, input, caps);
    runner.frames = .initBuffer(&frame_buffer);
    runner.log = .initBuffer(&log_buffer);
    runner.fixed_workspace = true;
    defer runner.deinit();
    runner.steps_left = step_budget;

    const end = switch (mode) {
        .full => blk: {
            @memset(caps[0..prog.captureSlotCount()], matcher.unset);
            runner.attempt_start = 0;
            break :blk runner.runFrom(0, 0, true);
        },
        .anchored => blk: {
            @memset(caps[0..prog.captureSlotCount()], matcher.unset);
            runner.attempt_start = start;
            break :blk runner.runFrom(0, start, false);
        },
        .search => blk: {
            var pos = start;
            while (pos <= input.len) : (pos += 1) {
                @memset(caps[0..prog.captureSlotCount()], matcher.unset);
                runner.frames.clearRetainingCapacity();
                runner.log.clearRetainingCapacity();
                runner.attempt_start = pos;
                if (try runner.runFrom(0, pos, false)) |found| break :blk found;
            }
            break :blk null;
        },
    } catch |err| switch (err) {
        error.StepLimitExceeded => return .budget_exceeded,
        else => return err,
    };
    return if (end) |found| .{ .matched = found } else .no_match;
}

/// Run a pattern that needs backtracking.  `caps` (capture slots only) is
/// filled on success.
pub fn run(
    allocator: std.mem.Allocator,
    prog: program.View,
    input: []const u8,
    start: usize,
    mode: Mode,
    caps: []usize,
) Error!?usize {
    if (start > input.len) return null;
    const capture_slots = prog.captureSlotCount();
    if (prog.totalSlotCount() == capture_slots) {
        return runWith(allocator, prog, input, start, mode, caps);
    }
    // Nullable loops need hidden progress-mark slots behind the capture
    // slots.  Run on a widened workspace and copy the captures back.
    const work = try allocator.alloc(usize, prog.totalSlotCount());
    defer allocator.free(work);
    const end = try runWith(allocator, prog, input, start, mode, work) orelse return null;
    @memcpy(caps[0..capture_slots], work[0..capture_slots]);
    return end;
}

fn runWith(
    allocator: std.mem.Allocator,
    prog: program.View,
    input: []const u8,
    start: usize,
    mode: Mode,
    caps: []usize,
) Error!?usize {
    if (mode == .full) {
        @memset(caps, matcher.unset);
        var runner = Runner.init(allocator, prog, input, caps);
        defer runner.deinit();
        runner.attempt_start = 0;
        return runner.runFrom(0, 0, true);
    }
    if (mode == .anchored) {
        @memset(caps, matcher.unset);
        var runner = Runner.init(allocator, prog, input, caps);
        defer runner.deinit();
        runner.attempt_start = start;
        return runner.runFrom(0, start, false);
    }

    var runner = Runner.init(allocator, prog, input, caps);
    defer runner.deinit();
    var pos = start;
    while (pos <= input.len) : (pos += 1) {
        @memset(caps, matcher.unset);
        runner.frames.clearRetainingCapacity();
        runner.log.clearRetainingCapacity();
        runner.attempt_start = pos;
        if (try runner.runFrom(0, pos, false)) |end| return end;
    }
    return null;
}

test "backrefs and atomic groups" {
    const compiler = @import("compiler.zig");
    var diag = compiler.Diagnostic.init();
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const allocator = arena_state.allocator();

    const prog = try compiler.compile(allocator, "(a|b)\\1", .{}, &diag);
    const view = prog.view();
    var caps: [4]usize = undefined;
    try std.testing.expectEqual(
        @as(?usize, 4),
        try run(allocator, view, "xxbbyy", 0, .search, &caps),
    );
    try std.testing.expectEqual(@as(usize, 2), caps[0]);
    try std.testing.expectEqual(@as(usize, 4), caps[1]);

    const atomic = try compiler.compile(allocator, "(?>a+)a", .{}, &diag);
    var caps2: [2]usize = undefined;
    try std.testing.expectEqual(
        @as(?usize, null),
        try run(allocator, atomic.view(), "aaa", 0, .full, &caps2),
    );
}

test "expanded fast path covers unrolled repeats" {
    // Compiled program for `([0-9]{4,16})?A`, emitted by
    // `zig build dump && zcre-dump --emit-view '([0-9]{4,16})?A'`.
    // Kept as a literal so this white-box test can live next to the engine
    // without importing the public API or the runtime compiler.
    const prog_view: program.View = .{
        .insts = &.{
            .{ .op = .save, .x = 0, .y = 0 }, .{ .op = .split, .x = 2, .y = 32 }, .{ .op = .save, .x = 2, .y = 0 }, .{ .op = .class, .x = 0, .y = 0 }, .{ .op = .class, .x = 1, .y = 0 }, .{ .op = .class, .x = 2, .y = 0 },
            .{ .op = .class, .x = 3, .y = 0 }, .{ .op = .split, .x = 8, .y = 31 }, .{ .op = .class, .x = 4, .y = 0 }, .{ .op = .split, .x = 10, .y = 31 }, .{ .op = .class, .x = 5, .y = 0 }, .{ .op = .split, .x = 12, .y = 31 },
            .{ .op = .class, .x = 6, .y = 0 }, .{ .op = .split, .x = 14, .y = 31 }, .{ .op = .class, .x = 7, .y = 0 }, .{ .op = .split, .x = 16, .y = 31 }, .{ .op = .class, .x = 8, .y = 0 }, .{ .op = .split, .x = 18, .y = 31 },
            .{ .op = .class, .x = 9, .y = 0 }, .{ .op = .split, .x = 20, .y = 31 }, .{ .op = .class, .x = 10, .y = 0 }, .{ .op = .split, .x = 22, .y = 31 }, .{ .op = .class, .x = 11, .y = 0 }, .{ .op = .split, .x = 24, .y = 31 },
            .{ .op = .class, .x = 12, .y = 0 }, .{ .op = .split, .x = 26, .y = 31 }, .{ .op = .class, .x = 13, .y = 0 }, .{ .op = .split, .x = 28, .y = 31 }, .{ .op = .class, .x = 14, .y = 0 }, .{ .op = .split, .x = 30, .y = 31 },
            .{ .op = .class, .x = 15, .y = 0 }, .{ .op = .save, .x = 3, .y = 0 }, .{ .op = .literal, .x = 65, .y = 0 }, .{ .op = .save, .x = 1, .y = 0 }, .{ .op = .match, .x = 0, .y = 0 },
        },
        .classes = &.{
            .{ .first = 0, .count = 1, .negated = 0 }, .{ .first = 1, .count = 1, .negated = 0 }, .{ .first = 2, .count = 1, .negated = 0 }, .{ .first = 3, .count = 1, .negated = 0 }, .{ .first = 4, .count = 1, .negated = 0 }, .{ .first = 5, .count = 1, .negated = 0 },
            .{ .first = 6, .count = 1, .negated = 0 }, .{ .first = 7, .count = 1, .negated = 0 }, .{ .first = 8, .count = 1, .negated = 0 }, .{ .first = 9, .count = 1, .negated = 0 }, .{ .first = 10, .count = 1, .negated = 0 }, .{ .first = 11, .count = 1, .negated = 0 },
            .{ .first = 12, .count = 1, .negated = 0 }, .{ .first = 13, .count = 1, .negated = 0 }, .{ .first = 14, .count = 1, .negated = 0 }, .{ .first = 15, .count = 1, .negated = 0 },
        },
        .ranges = &.{
            .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 },
            .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 },
            .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 }, .{ .lo = 48, .hi = 57 },
        },
        .subs = &.{},
        .fast_repeats = &.{
            .{ .start = 3, .end = 31, .atom_x = 0, .atom_y = 0, .min = 4, .max_plus1 = 17, .atom_kind = .class, .greedy = 1 },
        },
        .names = &.{},
        .names_blob = "",
        .prefix = "",
        .meta = .{
            .group_count = 1,
            .min_width = 1,
            .max_width = 17,
            .prefix_icase = false,
            .anchored_start = false,
            .literal_only = false,
            .look_depth = 0,
            .has_backrefs = false,
            .has_atomic = false,
            .complex = false,
            .mark_count = 0,
            .main_end = 35,
            .required_bytes = .{ 0, 2, 0, 0 },
            .required_byte_filter = true,
            .required_byte_single = true,
            .required_byte = 65,
            .first_bytes = .{ 287948901175001088, 2, 0, 0 },
            .first_byte_filter = true,
        },
    };
    try std.testing.expect(canExpand(prog_view));
}
