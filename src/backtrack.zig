//! Bounded backtracking engine for patterns the Pike VM cannot handle:
//! back-references, atomic groups / possessive quantifiers, recursion and
//! subroutine calls, conditional groups, backtracking control verbs,
//! non-atomic look-aheads, and unbounded repeats whose body can match
//! empty.  The last class needs PCRE's "the final empty iteration wins the
//! captures" semantics, which the Pike VM's per-PC state deduplication
//! cannot reproduce; `setmark`/`progress` implement the empty-iteration
//! guard here.
//!
//! The engine keeps an explicit alternative stack and a capture undo log,
//! so it never recurses with input length.  It is intentionally separate
//! from the linear-time Pike VM; ordinary patterns never reach this code.

const std = @import("std");
const ast = @import("ast.zig");
const options_mod = @import("options.zig");
const program = @import("program.zig");
const matcher = @import("matcher.zig");

pub const Error = error{ OutOfMemory, StepLimitExceeded };

pub const LimitedResult = union(enum) {
    matched: usize,
    no_match,
    budget_exceeded,
};

pub const Mode = enum { search, anchored, full };

/// Maximum subroutine/recursion nesting depth before the engine gives up.
const max_call_depth = 1000;

/// The PCRE2 release whose semantics zcre anchors; used by `(?(VERSION...)`.
const pcre2_version: u32 = 10 * 1000 + 49;

const BacktrackFrameKind = enum(u8) { plain, split, verb };

const Frame = struct {
    pc: u32,
    pos: usize,
    log_len: usize,
    kind: BacktrackFrameKind = .plain,
    /// For verb frames: the verb name packed as `(offset << 8) | len`.
    aux: u32 = 0,
    /// Subroutine-call stack at the time this alternative was pushed.  A
    /// backtrack restores it so subroutine frames opened since are
    /// discarded and previously popped ones are re-entered.
    calls: []CallFrame = &.{},
};
const LogKind = enum(u8) { cap, mark };

const LogEntry = struct {
    kind: LogKind,
    slot: u32,
    old: usize,
};

const CallFrame = struct {
    ret_pc: u32,
    log_len: usize,
    /// Frame stack height at call entry; verbs popping past this point
    /// fail the subroutine instead of the enclosing match.
    frames_floor: usize,
    group: u32,
    /// Capture snapshot at call entry.  The undo log can be truncated by
    /// backtracking frames, so a subroutine return restores from this
    /// snapshot instead of relying on the log.
    caps: []usize,
};

const Mark = struct {
    name_off: u32,
    name_len: u32,
    pos: usize,
};

const Step = struct { pc: u32, pos: usize };

const VerbEffect = union(enum) {
    /// The whole attempt fails (or, for COMMIT, the whole search).
    abort,
    /// Backtracking resumes at the given point (a (*THEN) alternative).
    step: Step,
    /// Keep popping frames (the verb failed a subroutine).
    keep_popping,
};

const Runner = struct {
    allocator: std.mem.Allocator,
    prog: program.View,
    input: []const u8,
    caps: []usize,
    frames: std.ArrayList(Frame) = .empty,
    log: std.ArrayList(LogEntry) = .empty,
    calls: std.ArrayList(CallFrame) = .empty,
    marks: std.ArrayList(Mark) = .empty,
    /// Every capture snapshot handed to a call frame.  Snapshots are kept
    /// alive until the whole match ends because a backtrack can re-enter a
    /// subroutine whose frame was already popped.
    snapshots: std.ArrayList([]usize) = .empty,
    /// Call-stack copies attached to backtracking frames.
    call_snapshots: std.ArrayList([]CallFrame) = .empty,
    fixed_workspace: bool = false,
    attempt_start: usize = 0,
    epsilon_steps: usize = 0,
    last_pos: usize = 0,
    steps_left: usize = std.math.maxInt(usize),
    /// Set when (*COMMIT) has been backtracked over at the top level.
    committed: bool = false,
    /// Next search start position requested by (*SKIP), if any.
    skip_to: ?usize = null,
    /// Optional callout callback; null when no callback is installed.
    callout: ?options_mod.CalloutCallback = null,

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
        for (self.snapshots.items) |snapshot| self.allocator.free(snapshot);
        for (self.call_snapshots.items) |snapshot| self.allocator.free(snapshot);
        if (!self.fixed_workspace) {
            self.frames.deinit(self.allocator);
            self.log.deinit(self.allocator);
            self.calls.deinit(self.allocator);
            self.marks.deinit(self.allocator);
        }
        self.snapshots.deinit(self.allocator);
        self.call_snapshots.deinit(self.allocator);
    }

    fn newSnapshot(self: *Runner) Error![]usize {
        const snapshot = try self.allocator.dupe(usize, self.caps);
        try self.snapshots.append(self.allocator, snapshot);
        return snapshot;
    }

    fn logEntry(self: *Runner, entry: LogEntry) Error!void {
        if (self.fixed_workspace) {
            if (self.log.items.len >= self.log.capacity) return error.OutOfMemory;
            self.log.appendAssumeCapacity(entry);
        } else {
            try self.log.append(self.allocator, entry);
        }
    }

    fn logSave(self: *Runner, slot: u32, value: usize) Error!void {
        if (slot >= self.caps.len) return;
        try self.logEntry(.{ .kind = .cap, .slot = slot, .old = self.caps[slot] });
        self.caps[slot] = value;
    }

    fn logMark(self: *Runner, name_off: u32, name_len: u32, pos: usize) Error!void {
        try self.logEntry(.{ .kind = .mark, .slot = 0, .old = self.marks.items.len });
        if (self.fixed_workspace) {
            if (self.marks.items.len >= self.marks.capacity) return error.OutOfMemory;
            self.marks.appendAssumeCapacity(.{ .name_off = name_off, .name_len = name_len, .pos = pos });
        } else {
            try self.marks.append(self.allocator, .{ .name_off = name_off, .name_len = name_len, .pos = pos });
        }
    }

    fn restoreTo(self: *Runner, target: usize) void {
        while (self.log.items.len > target) {
            const entry = self.log.pop().?;
            switch (entry.kind) {
                .cap => {
                    if (entry.slot < self.caps.len) self.caps[entry.slot] = entry.old;
                },
                .mark => self.marks.shrinkRetainingCapacity(entry.old),
            }
        }
    }

    /// Restore the subroutine-call stack to a saved copy.  Snapshots are
    /// owned by the runner and stay alive until the match ends.
    fn restoreCalls(self: *Runner, saved: []const CallFrame) Error!void {
        self.calls.clearRetainingCapacity();
        try self.calls.appendSlice(self.allocator, saved);
    }
    fn pushFrame(self: *Runner, pc: u32, pos: usize) Error!void {
        return self.pushFrameKind(pc, pos, .plain, 0);
    }

    fn pushFrameKind(self: *Runner, pc: u32, pos: usize, kind: BacktrackFrameKind, aux: u32) Error!void {
        // Only snapshot the call stack when a subroutine is active; the
        // common non-recursive case pays nothing.
        var calls_copy: []CallFrame = &.{};
        if (self.calls.items.len > 0) {
            calls_copy = try self.allocator.dupe(CallFrame, self.calls.items);
            try self.call_snapshots.append(self.allocator, calls_copy);
        }
        const frame = Frame{
            .pc = pc,
            .pos = pos,
            .log_len = self.log.items.len,
            .kind = kind,
            .aux = aux,
            .calls = calls_copy,
        };
        if (self.fixed_workspace) {
            if (self.frames.items.len >= self.frames.capacity) return error.OutOfMemory;
            self.frames.appendAssumeCapacity(frame);
        } else {
            try self.frames.append(self.allocator, frame);
        }
    }

    /// Backtracking failure: pop frames (applying any verb frames that are
    /// crossed) and return the point to resume from, or null when the
    /// attempt is over.
    fn failure(self: *Runner) Error!?Step {
        while (self.frames.items.len > 0) {
            const frame = self.frames.pop().?;
            self.restoreTo(frame.log_len);
            try self.restoreCalls(frame.calls);
            if (frame.kind != .verb) {
                return .{ .pc = frame.pc, .pos = frame.pos };
            }
            switch (try self.applyVerb(frame)) {
                .abort => return null,
                .step => |step| return step,
                .keep_popping => {},
            }
        }
        return null;
    }

    fn inSubroutine(self: *const Runner) bool {
        return self.calls.items.len > 0;
    }

    fn atSubroutineBoundary(self: *const Runner) bool {
        if (self.calls.items.len == 0) return false;
        return self.frames.items.len <= self.calls.items[self.calls.items.len - 1].frames_floor;
    }

    fn verbName(self: *const Runner, aux: u32) []const u8 {
        const off = aux >> 8;
        const len = aux & 0xFF;
        if (off + len > self.prog.verb_names.len) return "";
        return self.prog.verb_names[off..][0..len];
    }

    fn marksEqual(self: *const Runner, mark: Mark, name: []const u8) bool {
        if (mark.name_len != name.len) return false;
        const off = mark.name_off;
        if (off + mark.name_len > self.prog.verb_names.len) return false;
        return std.mem.eql(
            u8,
            self.prog.verb_names[off..][0..mark.name_len],
            name,
        );
    }

    /// The action of a backtracking control verb that has been reached by
    /// unwinding (PCRE2: the verbs do nothing when first encountered and
    /// act only when a later failure backtracks onto them).
    fn applyVerb(self: *Runner, frame: Frame) Error!VerbEffect {
        const verb: ast.Verb = @enumFromInt(@as(u8, @truncate(frame.pc)));
        switch (verb) {
            .commit => {
                if (self.atSubroutineBoundary()) return .keep_popping;
                self.committed = true;
                return .abort;
            },
            .prune => {
                if (self.atSubroutineBoundary()) return .keep_popping;
                return .abort;
            },
            .skip => {
                if (self.atSubroutineBoundary()) return .keep_popping;
                var skip = frame.pos;
                const name = self.verbName(frame.aux);
                if (name.len > 0) {
                    // The most recent (*MARK:name) on the abandoned path.
                    var found = false;
                    var i = self.marks.items.len;
                    while (i > 0) {
                        i -= 1;
                        const mark = self.marks.items[i];
                        if (self.marksEqual(mark, name)) {
                            skip = mark.pos;
                            found = true;
                            break;
                        }
                    }
                    if (!found) return .abort; // (*SKIP:name) is ignored
                }
                if (skip > self.attempt_start) self.skip_to = skip;
                return .abort;
            },
            .then => {
                const name = self.verbName(frame.aux);
                _ = name;
                while (self.frames.items.len > 0) {
                    if (self.atSubroutineBoundary()) return .keep_popping;
                    const f = self.frames.items[self.frames.items.len - 1];
                    _ = self.frames.pop();
                    self.restoreTo(f.log_len);
                    if (f.kind == .split) {
                        return .{ .step = .{ .pc = f.pc, .pos = f.pos } };
                    }
                    if (f.kind == .verb) {
                        switch (try self.applyVerb(f)) {
                            .abort => return .abort,
                            .step => |step| return .{ .step = step },
                            .keep_popping => {},
                        }
                        continue;
                    }
                }
                if (self.inSubroutine()) return .keep_popping;
                return .abort;
            },
            else => unreachable,
        }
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
        // Recursive/subroutine patterns legitimately revisit the same
        // input position many times (once per recursion level), so the
        // epsilon budget must scale with the call depth as well.
        const base = self.prog.insts.len * 16 + 256;
        const depth_bonus = self.calls.items.len * self.prog.insts.len * 16;
        return base + depth_bonus;
    }

    fn groupSet(self: *const Runner, group: u32) bool {
        const begin = @as(usize, group) * 2;
        if (begin + 1 >= self.caps.len) return false;
        return self.caps[begin] != matcher.unset and
            self.caps[begin + 1] != matcher.unset;
    }

    fn groupsOfName(self: *const Runner, name: []const u8, cb: anytype) !void {
        _ = self;
        _ = name;
        _ = cb;
    }

    fn condHolds(self: *const Runner, cond: program.Cond) bool {
        const kind: program.CondKind = @enumFromInt(cond.kind);
        switch (kind) {
            .group => return self.groupSet(cond.group),
            .r_any => return self.calls.items.len > 0,
            .r_group => {
                if (self.calls.items.len == 0) return false;
                return self.calls.items[self.calls.items.len - 1].group == cond.group;
            },
            .r_name => {
                if (self.calls.items.len == 0) return false;
                const top = self.calls.items[self.calls.items.len - 1].group;
                const name = cond.name(self.prog.names_blob);
                for (self.prog.names) |entry| {
                    const candidate = self.prog.names_blob[entry.offset..][0..entry.len];
                    if (std.mem.eql(u8, candidate, name) and entry.group == top) return true;
                }
                return false;
            },
            .name => {
                const name = cond.name(self.prog.names_blob);
                for (self.prog.names) |entry| {
                    const candidate = self.prog.names_blob[entry.offset..][0..entry.len];
                    if (!std.mem.eql(u8, candidate, name)) continue;
                    if (self.groupSet(entry.group)) return true;
                }
                return false;
            },
            .define => return false,
            .version_eq => return cond.group == pcre2_version,
            .version_ge => return pcre2_version >= cond.group,
        }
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
                const st = try self.failure() orelse return null;
                pc = st.pc;
                pos = st.pos;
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
                while (count < maximum and
                    fastRepeatMatches(self.prog, repeat, self.input, pos + count)) : (count += 1)
                {}
                const minimum: usize = repeat.min;
                if (count > self.steps_left) return error.StepLimitExceeded;
                self.steps_left -= count;

                if (count < minimum) {
                    const st = try self.failure() orelse return null;
                    pc = st.pc;
                    pos = st.pos;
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
                    try self.pushFrameKind(inst.y, pos, .split, 0);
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
                .setpos => {
                    if (inst.x < self.caps.len) pos = self.caps[inst.x];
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
                    if (!matcher.assertHolds(
                        self.prog,
                        @fromBackingInt(@intCast(inst.x)),
                        self.input,
                        pos,
                        self.attempt_start,
                    )) {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    } else {
                        pc += 1;
                        self.epsilon_steps += 1;
                    }
                },
                .literal => {
                    const utf = self.prog.meta.utf != 0;
                    const ucp = self.prog.meta.ucp != 0;
                    const decoded = program.decodeAt(self.input, pos, utf);
                    if (decoded != null and
                        matcher.literalEquals(inst.x, decoded.?.cp, (inst.y & 1) != 0, utf, ucp))
                    {
                        pos += decoded.?.len;
                        pc += 1;
                        self.epsilon_steps = 0;
                    } else {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    }
                },
                .class => {
                    const decoded = program.decodeAt(self.input, pos, self.prog.meta.utf != 0);
                    if (decoded != null and
                        matcher.classMatches(self.prog, inst.x, decoded.?.cp, (inst.y & 1) != 0))
                    {
                        pos += decoded.?.len;
                        pc += 1;
                        self.epsilon_steps = 0;
                    } else {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    }
                },
                .any => {
                    const decoded = program.decodeAt(self.input, pos, self.prog.meta.utf != 0);
                    if (decoded != null and
                        ((inst.y & 1) != 0 or
                            !program.dotExcludesCp(self.input, pos, self.prog.meta.newlineConvention(), self.prog.meta.utf != 0)))
                    {
                        pos += decoded.?.len;
                        pc += 1;
                        self.epsilon_steps = 0;
                    } else {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    }
                },
                .any_byte => {
                    if (pos >= self.input.len) {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    } else {
                        pos += 1;
                        pc += 1;
                        self.epsilon_steps = 0;
                    }
                },
                .grapheme => {
                    if (pos >= self.input.len) {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    } else {
                        pos += program.graphemeLen(self.input, pos, self.prog.meta.utf != 0);
                        pc += 1;
                        self.epsilon_steps = 0;
                    }
                },
                .backref => {
                    const group = inst.x;
                    const matched = try self.matchBackref(group, pos, (inst.y & 1) != 0);
                    if (matched) |next| {
                        pos = next;
                        pc += 1;
                        self.epsilon_steps = 0;
                    } else {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    }
                },
                .backref_multi => {
                    const off = inst.x >> 8;
                    const len = inst.x & 0xFF;
                    if (off + len > self.prog.names_blob.len) {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                        continue;
                    }
                    const name = self.prog.names_blob[off..][0..len];
                    var next: ?usize = null;
                    for (self.prog.names) |entry| {
                        const candidate = self.prog.names_blob[entry.offset..][0..entry.len];
                        if (!std.mem.eql(u8, candidate, name)) continue;
                        // The first group of the name that is set wins.
                        const begin = @as(usize, entry.group) * 2;
                        if (begin + 1 >= self.caps.len) continue;
                        if (self.caps[begin] == matcher.unset or
                            self.caps[begin + 1] == matcher.unset) continue;
                        if (try self.matchGroupRange(entry.group, pos, (inst.y & 1) != 0)) |end_pos| {
                            next = end_pos;
                            break;
                        }
                    }
                    if (next) |end_pos| {
                        pos = end_pos;
                        pc += 1;
                        self.epsilon_steps = 0;
                    } else {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    }
                },
                .look => {
                    const sub = self.prog.subs[inst.x];
                    const negated = (inst.y & 1) != 0;
                    var ok = false;
                    var sub_caps: ?[]usize = null;
                    if (sub.kind == .look_behind) {
                        // Try the longest width first; the sub-match must
                        // end exactly at the current position.
                        const min_w = sub.width;
                        const max_w = if (sub.max_width > sub.width) sub.max_width else sub.width;
                        var w = max_w;
                        while (true) {
                            if (program.stepBack(self.input, pos, w, self.prog.meta.utf != 0)) |start_w| {
                                const caps_copy = try self.allocator.dupe(usize, self.caps);
                                var sub_runner = Runner.init(self.allocator, self.prog, self.input, caps_copy);
                                sub_runner.attempt_start = start_w;
                                const sub_end = sub_runner.runFrom(sub.start, start_w, false);
                                sub_runner.deinit();
                                if (try sub_end) |end| {
                                    if (end == pos) {
                                        ok = true;
                                        sub_caps = caps_copy;
                                        break;
                                    }
                                }
                                self.allocator.free(caps_copy);
                            }
                            if (w == min_w) break;
                            w -= 1;
                        }
                    } else {
                        const caps_copy = try self.allocator.dupe(usize, self.caps);
                        var sub_runner = Runner.init(self.allocator, self.prog, self.input, caps_copy);
                        sub_runner.attempt_start = pos;
                        const sub_end = sub_runner.runFrom(sub.start, pos, false);
                        sub_runner.deinit();
                        if (try sub_end) |_| {
                            ok = true;
                            sub_caps = caps_copy;
                        } else {
                            self.allocator.free(caps_copy);
                        }
                    }
                    if (sub_caps) |caps_copy| {
                        defer self.allocator.free(caps_copy);
                        if (!negated) try self.mergeCaps(caps_copy);
                    }
                    if (ok == negated) {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    } else {
                        pc += 1;
                        self.epsilon_steps += 1;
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
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                        continue;
                    };
                    try self.mergeCaps(sub_caps);
                    pos = sub_end;
                    pc += 1;
                    self.epsilon_steps = 0;
                },
                .call => {
                    const sub = self.prog.subs[inst.x];
                    if (self.calls.items.len >= max_call_depth) return error.StepLimitExceeded;
                    const snapshot = try self.newSnapshot();
                    try self.calls.append(self.allocator, .{
                        .ret_pc = pc + 1,
                        .log_len = self.log.items.len,
                        .frames_floor = self.frames.items.len,
                        .group = sub.group,
                        .caps = snapshot,
                    });
                    pc = sub.start;
                    self.epsilon_steps += 1;
                },
                .ret => {
                    if (self.calls.items.len == 0) return null;
                    const call = self.calls.pop().?;
                    // Captures revert to the state at call entry, matching
                    // PCRE2 subroutine semantics.  The call frame itself is
                    // restored by a backtracking frame's call snapshot.
                    const limit = @min(self.caps.len, call.caps.len);
                    for (0..limit) |slot| {
                        if (self.caps[slot] != call.caps[slot]) {
                            try self.logSave(@intCast(slot), call.caps[slot]);
                        }
                    }
                    pc = call.ret_pc;
                    self.epsilon_steps += 1;
                },
                .verb => {
                    const verb: ast.Verb = @enumFromInt(@as(u8, @truncate(inst.x)));
                    switch (verb) {
                        .accept => {
                            if (self.calls.items.len > 0) {
                                // End only the innermost subroutine call.
                                const call = self.calls.pop().?;
                                self.restoreTo(call.log_len);
                                pc = call.ret_pc;
                                self.epsilon_steps += 1;
                            } else {
                                // Accepting ends the match here.  The overall
                                // capture is closed at the current position,
                                // because the trailing `save` that closes it
                                // has not run yet.
                                if (self.caps.len > 1) self.caps[1] = pos;
                                return pos;
                            }
                        },
                        .fail => {
                            const st = try self.failure() orelse return null;
                            pc = st.pc;
                            pos = st.pos;
                            self.epsilon_steps = 0;
                        },
                        .mark => {
                            try self.logMark(inst.y >> 8, inst.y & 0xFF, pos);
                            pc += 1;
                            self.epsilon_steps += 1;
                        },
                        else => {
                            // commit/prune/skip/then are inert when first
                            // encountered; a verb frame makes them act when
                            // a later failure backtracks across them.
                            try self.pushFrameKind(@intFromEnum(verb), pos, .verb, inst.y);
                            pc += 1;
                            self.epsilon_steps += 1;
                        },
                    }
                },
                .callout => {
                    if (self.callout) |cb| {
                        var name: []const u8 = "";
                        if (inst.y != 0) {
                            const off: usize = inst.y >> 8;
                            const len: u8 = @intCast(inst.y & 0xFF);
                            name = self.prog.verb_names[off..][0..len];
                        }
                        const action = cb(inst.x, name, self.input, self.attempt_start, pos);
                        if (action == .fail) {
                            const st = try self.failure() orelse return null;
                            pc = st.pc;
                            pos = st.pos;
                            self.epsilon_steps = 0;
                            continue;
                        }
                    }
                    pc += 1;
                    self.epsilon_steps += 1;
                },
                .cond => {
                    const cond = self.prog.conds[inst.x];
                    if (self.condHolds(cond)) {
                        pc = inst.y;
                    } else {
                        pc += 1;
                    }
                    self.epsilon_steps += 1;
                },
                .cond_assert => {
                    const sub = self.prog.subs[inst.x];
                    var ok = false;
                    var caps_copy: ?[]usize = null;
                    if (sub.kind == .look_behind) {
                        const min_w = sub.width;
                        const max_w = if (sub.max_width > sub.width) sub.max_width else sub.width;
                        var w = max_w;
                        while (true) {
                            if (program.stepBack(self.input, pos, w, self.prog.meta.utf != 0)) |start_w| {
                                const copy = try self.allocator.dupe(usize, self.caps);
                                var sub_runner = Runner.init(self.allocator, self.prog, self.input, copy);
                                sub_runner.attempt_start = start_w;
                                const sub_end = sub_runner.runFrom(sub.start, start_w, false);
                                sub_runner.deinit();
                                if (try sub_end) |end| {
                                    if (end == pos) {
                                        ok = true;
                                        caps_copy = copy;
                                        break;
                                    }
                                }
                                self.allocator.free(copy);
                            }
                            if (w == min_w) break;
                            w -= 1;
                        }
                    } else {
                        const copy = try self.allocator.dupe(usize, self.caps);
                        var sub_runner = Runner.init(self.allocator, self.prog, self.input, copy);
                        sub_runner.attempt_start = pos;
                        const sub_end = sub_runner.runFrom(sub.start, pos, false);
                        sub_runner.deinit();
                        if (try sub_end) |end| {
                            ok = true;
                            _ = end;
                            caps_copy = copy;
                        } else {
                            self.allocator.free(copy);
                        }
                    }
                    // Captures from an assertion condition are retained
                    // whether it succeeds or fails (PCRE2).
                    if (caps_copy) |copy| {
                        defer self.allocator.free(copy);
                        try self.mergeCaps(copy);
                    }
                    const cond_true = if (sub.neg != 0) !ok else ok;
                    pc = if (cond_true) inst.y else pc + 1;
                    self.epsilon_steps += 1;
                },
                .match => {
                    if (must_end and pos != self.input.len) {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    } else if (pos == self.attempt_start and
                        (self.prog.meta.notempty != 0 or
                            (self.prog.meta.notempty_atstart != 0 and self.attempt_start == 0)))
                    {
                        const st = try self.failure() orelse return null;
                        pc = st.pc;
                        pos = st.pos;
                        self.epsilon_steps = 0;
                    } else {
                        return pos;
                    }
                },
            }
        }
    }

    fn matchBackref(self: *Runner, group: u32, pos: usize, icase: bool) Error!?usize {
        return self.matchGroupRange(group, pos, icase);
    }

    fn matchGroupRange(self: *Runner, group: u32, pos: usize, icase: bool) Error!?usize {
        const begin_slot = @as(usize, group) * 2;
        if (begin_slot + 1 >= self.caps.len) return null;
        const begin = self.caps[begin_slot];
        const end = self.caps[begin_slot + 1];
        if (begin == matcher.unset or end == matcher.unset or begin > end or end > self.input.len) {
            return null;
        }
        const length = end - begin;
        if (pos + length > self.input.len) return null;
        const utf = self.prog.meta.utf != 0;
        const ucp = self.prog.meta.ucp != 0;
        if (!icase) {
            // UTF-8 is canonical, so byte equality is code point equality.
            if (!std.mem.eql(u8, self.input[begin..end], self.input[pos..][0..length])) return null;
            return pos + length;
        }
        if (!utf and !ucp) {
            for (0..length) |i| {
                if (!matcher.literalEquals(self.input[begin + i], self.input[pos + i], true, false, false)) {
                    return null;
                }
            }
            return pos + length;
        }
        // Compare character by character with Unicode case folding.
        var src = begin;
        var dst = pos;
        while (src < end) {
            const a = program.decodeAt(self.input, src, utf) orelse return null;
            const b = program.decodeAt(self.input, dst, utf) orelse return null;
            if (program.foldCp(a.cp, utf, ucp) != program.foldCp(b.cp, utf, ucp)) return null;
            src += a.len;
            dst += b.len;
        }
        return dst;
    }
};

fn fastRepeatMatches(prog: program.View, repeat: program.FastRepeat, input: []const u8, pos: usize) bool {
    return switch (repeat.atom_kind) {
        .literal => matcher.literalEquals(repeat.atom_x, input[pos], (repeat.atom_y & 1) != 0, prog.meta.utf != 0, prog.meta.ucp != 0),
        .class => matcher.classMatches(prog, repeat.atom_x, input[pos], (repeat.atom_y & 1) != 0),
        .any => (repeat.atom_y & 1) != 0 or
            !program.dotExcludes(input, pos, prog.meta.newlineConvention()),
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
    if (prog.meta.utf != 0) return false;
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
        .any => {
            const excluded = comptime program.dotExcludedByteSet(prog.meta.newlineConvention());
            for (0..256) |i| {
                if ((y & 1) != 0 or !byteInSet(excluded, @intCast(i))) {
                    setByte(&bits, @intCast(i));
                }
            }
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
            const expected: u32 = inst.x;
            if (comptime (inst.y & 1) == 0) return @as(u32, byte) == expected;
            return matcher.literalEquals(expected, byte, true, prog.meta.utf != 0, prog.meta.ucp != 0);
        }

        inline fn repeatMatches(comptime repeat: program.FastRepeat, byte: u8) bool {
            return switch (repeat.atom_kind) {
                .literal => blk: {
                    const expected: u32 = repeat.atom_x;
                    if (comptime (repeat.atom_y & 1) == 0) break :blk @as(u32, byte) == expected;
                    break :blk matcher.literalEquals(expected, byte, true, prog.meta.utf != 0, prog.meta.ucp != 0);
                },
                .class => containsBit(
                    class_bits[repeat.atom_x][@intFromBool((repeat.atom_y & 1) != 0)],
                    byte,
                ),
                .any => blk: {
                    if (comptime (repeat.atom_y & 1) != 0) break :blk true;
                    const excluded = comptime program.dotExcludedByteSet(
                        prog.meta.newlineConvention(),
                    );
                    break :blk !containsBit(excluded, byte);
                },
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
                    if (pos >= self.input.len or
                        ((inst.y & 1) == 0 and
                            program.dotExcludes(self.input, pos, prog.meta.newlineConvention())))
                    {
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
                        prog,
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
    return runWithCallback(allocator, prog, input, start, mode, caps, null);
}

/// Run a backtracking pattern with a user callout callback.
/// `callback` is invoked at every `(?C...)` position; return
/// `.continue` to proceed, `.fail` to abort the match attempt.
pub fn runWithCallback(
    allocator: std.mem.Allocator,
    prog: program.View,
    input: []const u8,
    start: usize,
    mode: Mode,
    caps: []usize,
    callback: ?options_mod.CalloutCallback,
) Error!?usize {
    if (start > input.len) return null;
    const capture_slots = prog.captureSlotCount();
    if (prog.totalSlotCount() == capture_slots) {
        return runWithCallbackImpl(allocator, prog, input, start, mode, caps, callback);
    }
    const work = try allocator.alloc(usize, prog.totalSlotCount());
    defer allocator.free(work);
    const end = try runWithCallbackImpl(allocator, prog, input, start, mode, work, callback) orelse return null;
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
    return runWithCallbackImpl(allocator, prog, input, start, mode, caps, null);
}

fn runWithCallbackImpl(
    allocator: std.mem.Allocator,
    prog: program.View,
    input: []const u8,
    start: usize,
    mode: Mode,
    caps: []usize,
    callback: ?options_mod.CalloutCallback,
) Error!?usize {
    if (mode == .full) {
        @memset(caps, matcher.unset);
        var runner = Runner.init(allocator, prog, input, caps);
        defer runner.deinit();
        runner.callout = callback;
        runner.attempt_start = 0;
        return runner.runFrom(0, 0, true);
    }
    if (mode == .anchored) {
        @memset(caps, matcher.unset);
        var runner = Runner.init(allocator, prog, input, caps);
        defer runner.deinit();
        runner.callout = callback;
        runner.attempt_start = start;
        return runner.runFrom(0, start, false);
    }

    var runner = Runner.init(allocator, prog, input, caps);
    defer runner.deinit();
    runner.callout = callback;
    var pos = start;
    runner.committed = false;
    while (pos <= input.len) {
        @memset(caps, matcher.unset);
        runner.frames.clearRetainingCapacity();
        runner.log.clearRetainingCapacity();
        runner.calls.clearRetainingCapacity();
        runner.marks.clearRetainingCapacity();
        runner.attempt_start = pos;
        runner.skip_to = null;
        if (try runner.runFrom(0, pos, false)) |end| return end;
        if (runner.committed) return null;
        if (runner.skip_to) |skip| {
            // (*SKIP): the next attempt starts at the verb/mark position.
            pos = if (skip > pos) skip else pos + 1;
        } else if (prog.meta.utf != 0) {
            // In UTF mode a match may only start on a code point boundary,
            // so the next attempt advances by one code point, not one byte.
            const d = program.decodeAt(input, pos, true) orelse break;
            pos += d.len;
        } else {
            pos += 1;
        }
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
        .verb_names = "",
        .conds = &.{},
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
