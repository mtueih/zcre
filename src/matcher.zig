//! Pike VM: a linear-time NFA simulation with leftmost-first (Perl)
//! priority semantics and capture registers.
//!
//! The engine never backtracks, so it cannot suffer from catastrophic
//! backtracking.  Patterns containing back-references or atomic groups are
//! routed to the separate backtracking engine in `backtrack.zig`.

const std = @import("std");
const program = @import("program.zig");
const unicode = @import("unicode.zig");

pub const unset = std.math.maxInt(usize);

pub const Mode = enum {
    /// Unanchored search starting at `start`.
    search,
    /// Try exactly at `start`.
    anchored,
    /// The whole input must match; anchored at zero.
    full,
};

pub const ExecResult = struct {
    end: usize,
    caps: []usize,
};

pub const Thread = struct {
    pc: u32,
    caps: []usize,
    attempt_start: usize,
};

const List = struct {
    items: []Thread,
    len: usize = 0,
};

const Pool = struct {
    mem: []usize,
    len: usize = 0,
    caps_count: usize,

    fn clear(self: *Pool) void {
        self.len = 0;
    }

    fn alloc(self: *Pool) ?[]usize {
        if (self.caps_count == 0) return &.{};
        if (self.len > self.mem.len or self.mem.len - self.len < self.caps_count) return null;
        const slice = self.mem[self.len..][0..self.caps_count];
        self.len += self.caps_count;
        return slice;
    }

    fn copyFrom(self: *Pool, source: []const usize) ?[]usize {
        const dest = self.alloc() orelse return null;
        @memcpy(dest, source);
        return dest;
    }
};

pub const StackEntry = struct {
    pc: u32,
    caps: []usize,
};

/// Preallocated scratch memory for one match.  The same allocation can host
/// nested look-around evaluation: each nesting level gets a disjoint slice.
pub const Layout = struct {
    n: usize,
    caps_count: usize,
    levels: usize,
    threads: usize,
    visited: usize,
    caps: usize,
    work: usize,
    best: usize,

    pub fn forProgram(prog: program.View) ?Layout {
        const n = prog.insts.len;
        const caps_count = prog.totalSlotCount();
        const levels = @as(usize, prog.meta.look_depth) + 1;
        return forCounts(n, caps_count, levels);
    }

    pub fn forCounts(n_in: usize, caps_count_in: usize, levels_in: usize) ?Layout {
        const n: usize = @max(n_in, 1);
        const caps_count: usize = @max(caps_count_in, 2);
        const levels: usize = @max(levels_in, 1);

        const thread_lists = std.math.mul(usize, n + 1, 2) catch return null;
        const threads = std.math.mul(usize, thread_lists, levels) catch return null;
        const visited = std.math.mul(usize, n, levels) catch return null;
        const pool_sets = std.math.mul(usize, n + 1, 4) catch return null;
        const caps_per_level = std.math.mul(usize, pool_sets, caps_count) catch return null;
        const caps = std.math.mul(usize, caps_per_level, levels) catch return null;
        const work = std.math.mul(usize, n + 2, levels) catch return null;
        const best = std.math.mul(usize, caps_count, levels) catch return null;
        return .{
            .n = n,
            .caps_count = caps_count,
            .levels = levels,
            .threads = threads,
            .visited = visited,
            .caps = caps,
            .work = work,
            .best = best,
        };
    }
};

pub const Scratch = struct {
    layout: Layout,
    threads: []Thread,
    visited: []u32,
    caps: []usize,
    work: []StackEntry,
    best: []usize,

    pub fn init(
        layout: Layout,
        threads: []Thread,
        visited: []u32,
        caps: []usize,
        work: []StackEntry,
        best: []usize,
    ) Scratch {
        std.debug.assert(threads.len >= layout.threads);
        std.debug.assert(visited.len >= layout.visited);
        std.debug.assert(caps.len >= layout.caps);
        std.debug.assert(work.len >= layout.work);
        std.debug.assert(best.len >= layout.best);
        return .{
            .layout = layout,
            .threads = threads,
            .visited = visited,
            .caps = caps,
            .work = work,
            .best = best,
        };
    }

    fn threadArea(self: *Scratch, depth: usize) []Thread {
        const stride = (self.layout.n + 1) * 2;
        return self.threads[depth * stride ..][0..stride];
    }

    fn visitedArea(self: *Scratch, depth: usize) []u32 {
        return self.visited[depth * self.layout.n ..][0..self.layout.n];
    }

    fn poolArea(self: *Scratch, depth: usize) []usize {
        const sets = (self.layout.n + 1) * 4;
        const stride = sets * self.layout.caps_count;
        return self.caps[depth * stride ..][0..stride];
    }

    fn workArea(self: *Scratch, depth: usize) []StackEntry {
        const stride = self.layout.n + 2;
        return self.work[depth * stride ..][0..stride];
    }

    fn bestArea(self: *Scratch, depth: usize) []usize {
        const stride = self.layout.caps_count;
        return self.best[depth * stride ..][0..stride];
    }
};

const Engine = struct {
    prog: program.View,
    input: []const u8,
    scratch: *Scratch,
    depth: usize,
    capture_slots: usize,

    clist: List,
    nlist: List,
    clist_pool: Pool,
    nlist_pool: Pool,
    visited: []u32,
    work: []StackEntry,

    gen: u32 = 1,
    next_gen: u32 = 2,
    matched: bool = false,
    best_end: usize = 0,
    caps_out: ?[]usize,

    fn init(
        prog: program.View,
        input: []const u8,
        scratch: *Scratch,
        depth: usize,
        caps_out: ?[]usize,
    ) Engine {
        const area = scratch.threadArea(depth);
        const list_len = (scratch.layout.n + 1);
        const pools = scratch.poolArea(depth);
        const pool_stride = (scratch.layout.n + 1) * 2 * scratch.layout.caps_count;
        return .{
            .prog = prog,
            .input = input,
            .scratch = scratch,
            .depth = depth,
            .capture_slots = prog.captureSlotCount(),
            .clist = .{ .items = area[0..list_len] },
            .nlist = .{ .items = area[list_len..][0..list_len] },
            .clist_pool = .{
                .mem = pools[0..pool_stride],
                .caps_count = scratch.layout.caps_count,
            },
            .nlist_pool = .{
                .mem = pools[pool_stride..][0..pool_stride],
                .caps_count = scratch.layout.caps_count,
            },
            .visited = scratch.visitedArea(depth),
            .work = scratch.workArea(depth),
            .caps_out = caps_out,
        };
    }

    fn recordMatch(self: *Engine, caps: []const usize, end: usize) void {
        if (self.caps_out) |out| {
            @memcpy(out, caps[0..self.capture_slots]);
        } else {
            @memcpy(self.scratch.bestArea(self.depth)[0..self.capture_slots], caps[0..self.capture_slots]);
        }
        self.matched = true;
        self.best_end = end;
    }

    fn resultCaps(self: *Engine) []usize {
        return self.caps_out orelse self.scratch.bestArea(self.depth);
    }

    fn swap(self: *Engine) void {
        const tmp_list = self.clist;
        self.clist = self.nlist;
        self.nlist = tmp_list;
        const tmp_pool = self.clist_pool;
        self.clist_pool = self.nlist_pool;
        self.nlist_pool = tmp_pool;
        self.gen = self.next_gen;
        self.next_gen +%= 1;
        if (self.next_gen == 0) self.next_gen = 1;
        if (self.gen == 0) self.gen = 1;
    }

    fn addThread(
        self: *Engine,
        list: *List,
        pool: *Pool,
        pc_in: u32,
        caps_in: []usize,
        pos: usize,
        attempt_start: usize,
        gen: u32,
    ) void {
        // Capture slices must be owned by the pool of the list that holds the
        // thread.  Transitions copy into that pool up front; without this,
        // swapping clist/nlist could later clear a pool still referenced by
        // a capture snapshot.
        const caps_entry = pool.copyFrom(caps_in) orelse return;
        var sp: usize = 0;
        self.work[sp] = .{ .pc = pc_in, .caps = caps_entry };
        sp += 1;

        while (sp > 0) {
            sp -= 1;
            var pc = self.work[sp].pc;
            var caps = self.work[sp].caps;

            closure: while (true) {
                if (pc >= self.prog.insts.len) break :closure;
                if (self.visited[pc] == gen) break :closure;
                self.visited[pc] = gen;

                const inst = self.prog.insts[pc];
                switch (inst.op) {
                    .jmp => {
                        pc = inst.x;
                    },
                    .split => {
                        // The second branch is lower priority and gets its
                        // own capture snapshot.
                        if (pool.copyFrom(caps)) |branch_caps| {
                            if (sp < self.work.len) {
                                self.work[sp] = .{ .pc = inst.y, .caps = branch_caps };
                                sp += 1;
                            }
                        }
                        pc = inst.x;
                    },
                    .save => {
                        if (inst.x < caps.len) caps[inst.x] = pos;
                        pc += 1;
                    },
                    .setmark => {
                        if (inst.x < caps.len) caps[inst.x] = pos;
                        pc += 1;
                    },
                    .progress => {
                        if (inst.x < caps.len and caps[inst.x] == pos) {
                            pc = inst.y;
                        } else {
                            pc += 1;
                        }
                    },
                    .assert => {
                        if (!assertHolds(
                            self.prog,
                            @fromBackingInt(@intCast(inst.x)),
                            self.input,
                            pos,
                            attempt_start,
                        )) {
                            break :closure;
                        }
                        pc += 1;
                    },
                    .look => {
                        const sub = self.prog.subs[inst.x];
                        const negated = (inst.y & 1) != 0;
                        var ok = false;
                        var sub_result: ?ExecResult = null;
                        if (sub.kind == .look_behind) {
                            // Try the longest width first (PCRE2 anchors a
                            // variable look-behind as far back as it can).
                            const min_w = sub.width;
                            const max_w = if (sub.max_width > sub.width) sub.max_width else sub.width;
                            var w = max_w;
                            while (true) {
                                if (program.stepBack(self.input, pos, w, self.prog.meta.utf != 0)) |start_w| {
                                    sub_result = execute(
                                        self.prog,
                                        self.input,
                                        start_w,
                                        sub.start,
                                        .anchored,
                                        caps,
                                        self.scratch,
                                        self.depth + 1,
                                        null,
                                    );
                                    if (sub_result) |r| {
                                        if (r.end == pos) {
                                            ok = true;
                                            break;
                                        }
                                    }
                                }
                                if (w == min_w) break;
                                w -= 1;
                            }
                        } else {
                            sub_result = execute(
                                self.prog,
                                self.input,
                                pos,
                                sub.start,
                                .anchored,
                                caps,
                                self.scratch,
                                self.depth + 1,
                                null,
                            );
                            ok = sub_result != null;
                        }
                        if (negated) {
                            if (ok) break :closure;
                        } else {
                            const result = sub_result orelse break :closure;
                            const new_caps = pool.alloc() orelse break :closure;
                            @memcpy(new_caps[0..self.capture_slots], result.caps[0..self.capture_slots]);
                            @memcpy(
                                new_caps[self.capture_slots..],
                                caps[self.capture_slots..],
                            );
                            caps = new_caps;
                        }
                        pc += 1;
                    },
                    .atomic, .backref, .backref_multi, .verb, .call, .ret, .cond, .cond_assert, .setpos => {
                        // Such programs are routed to the backtracking engine.
                        break :closure;
                    },
                    .callout => {
                        // Callouts are zero-width no-ops in the Pike VM
                        // (callbacks can only fire in the backtrack engine).
                        pc += 1;
                    },
                    .literal, .class, .any, .any_byte, .grapheme, .match => {
                        if (list.len >= list.items.len) break :closure;
                        list.items[list.len] = .{
                            .pc = pc,
                            .caps = caps,
                            .attempt_start = attempt_start,
                        };
                        list.len += 1;
                        break :closure;
                    },
                }
            }
        }
    }

    fn run(self: *Engine, pc_start: u32, start: usize, mode: Mode, initial_caps: ?[]const usize) ?usize {
        if (start > self.input.len) return null;

        const initial = self.clist_pool.alloc() orelse return null;
        if (initial_caps) |caps| {
            @memcpy(initial, caps);
        } else {
            @memset(initial, unset);
        }
        @memset(self.visited, 0);
        self.next_gen = 2;
        self.gen = 1;
        if (mode != .search or !self.prog.meta.first_byte_filter or
            (start < self.input.len and self.prog.canStartWith(self.input[start])))
        {
            self.addThread(&self.clist, &self.clist_pool, pc_start, initial, start, start, self.gen);
        }

        var pos = start;
        var first = true;

        while (true) {
            if (mode == .search and !self.matched and !first and
                (!self.prog.meta.first_byte_filter or
                    (pos < self.input.len and self.prog.canStartWith(self.input[pos]))))
            {
                if (self.clist_pool.alloc()) |fresh| {
                    @memset(fresh, unset);
                    self.addThread(&self.clist, &self.clist_pool, 0, fresh, pos, pos, self.gen);
                }
            }
            first = false;

            self.nlist.len = 0;
            self.nlist_pool.clear();

            // In UTF mode every thread consumes one code point per step, so
            // the whole frontier advances by the current character's width.
            const step: usize = blk: {
                if (self.prog.meta.utf == 0) break :blk 1;
                const d = program.decodeAt(self.input, pos, true) orelse break :blk 1;
                break :blk d.len;
            };
            const decoded = program.decodeAt(self.input, pos, self.prog.meta.utf != 0);

            var i: usize = 0;
            var stop_processing = false;
            while (i < self.clist.len) : (i += 1) {
                if (stop_processing) break;
                const thread = self.clist.items[i];
                const inst = self.prog.insts[thread.pc];
                switch (inst.op) {
                    .match => {
                        if (mode == .full and pos != self.input.len) continue;
                        // (*NOTEMPTY): an empty match is never accepted.
                        if (pos == thread.attempt_start and
                            (self.prog.meta.notempty != 0 or
                                (self.prog.meta.notempty_atstart != 0 and thread.attempt_start == 0)))
                        {
                            continue;
                        }
                        self.recordMatch(thread.caps, pos);
                        stop_processing = true;
                    },
                    .literal => {
                        const d = decoded orelse continue;
                        const flag = (inst.y & 1) != 0;
                        if (literalEquals(inst.x, d.cp, flag, self.prog.meta.utf != 0, self.prog.meta.ucp != 0)) {
                            self.addThread(
                                &self.nlist,
                                &self.nlist_pool,
                                thread.pc + 1,
                                thread.caps,
                                pos + step,
                                thread.attempt_start,
                                self.next_gen,
                            );
                        }
                    },
                    .class => {
                        const d = decoded orelse continue;
                        const flag = (inst.y & 1) != 0;
                        if (classMatches(self.prog, inst.x, d.cp, flag)) {
                            self.addThread(
                                &self.nlist,
                                &self.nlist_pool,
                                thread.pc + 1,
                                thread.caps,
                                pos + step,
                                thread.attempt_start,
                                self.next_gen,
                            );
                        }
                    },
                    .any => {
                        if (decoded == null) continue;
                        const dotall = (inst.y & 1) != 0;
                        if (dotall or !program.dotExcludesCp(self.input, pos, self.prog.meta.newlineConvention(), self.prog.meta.utf != 0)) {
                            self.addThread(
                                &self.nlist,
                                &self.nlist_pool,
                                thread.pc + 1,
                                thread.caps,
                                pos + step,
                                thread.attempt_start,
                                self.next_gen,
                            );
                        }
                    },
                    .any_byte => {
                        if (pos >= self.input.len) continue;
                        self.addThread(
                            &self.nlist,
                            &self.nlist_pool,
                            thread.pc + 1,
                            thread.caps,
                            pos + 1,
                            thread.attempt_start,
                            self.next_gen,
                        );
                    },
                    .grapheme => {
                        if (pos >= self.input.len) continue;
                        const len = program.graphemeLen(self.input, pos, self.prog.meta.utf != 0);
                        self.addThread(
                            &self.nlist,
                            &self.nlist_pool,
                            thread.pc + 1,
                            thread.caps,
                            pos + len,
                            thread.attempt_start,
                            self.next_gen,
                        );
                    },
                    else => {},
                }
            }

            if (self.matched and self.nlist.len == 0) break;
            if (mode != .search and !self.matched and self.nlist.len == 0) break;
            if (pos == self.input.len) break;

            self.swap();
            pos += step;
        }

        if (!self.matched) return null;
        return self.best_end;
    }
};

/// A capture-free Pike VM used by boolean queries. Keeping this as a separate
/// engine avoids allocating and copying capture snapshots for `isMatch`.
const BooleanEngine = struct {
    prog: program.View,
    input: []const u8,
    scratch: *Scratch,
    depth: usize,
    /// When set, `.match` only succeeds at this position (look-behind
    /// sub-matches must end exactly at the current position).
    end_anchor: ?usize = null,
    clist: List,
    nlist: List,
    visited: []u32,
    work: []StackEntry,
    gen: u32 = 1,
    next_gen: u32 = 2,

    fn init(prog: program.View, input: []const u8, scratch: *Scratch, depth: usize) BooleanEngine {
        const area = scratch.threadArea(depth);
        const list_len = scratch.layout.n + 1;
        return .{
            .prog = prog,
            .input = input,
            .scratch = scratch,
            .depth = depth,
            .clist = .{ .items = area[0..list_len] },
            .nlist = .{ .items = area[list_len..][0..list_len] },
            .visited = scratch.visitedArea(depth),
            .work = scratch.workArea(depth),
        };
    }

    fn swap(self: *BooleanEngine) void {
        const tmp = self.clist;
        self.clist = self.nlist;
        self.nlist = tmp;
        self.gen = self.next_gen;
        self.next_gen +%= 1;
        if (self.next_gen == 0) self.next_gen = 1;
        if (self.gen == 0) self.gen = 1;
    }

    fn addThread(
        self: *BooleanEngine,
        list: *List,
        pc_in: u32,
        pos: usize,
        attempt_start: usize,
        gen: u32,
    ) void {
        var sp: usize = 1;
        self.work[0] = .{ .pc = pc_in, .caps = &.{} };

        while (sp > 0) {
            sp -= 1;
            var pc = self.work[sp].pc;

            closure: while (true) {
                if (pc >= self.prog.insts.len) break :closure;
                if (self.visited[pc] == gen) break :closure;
                self.visited[pc] = gen;

                const inst = self.prog.insts[pc];
                switch (inst.op) {
                    .jmp => pc = inst.x,
                    .split => {
                        if (sp < self.work.len) {
                            self.work[sp] = .{ .pc = inst.y, .caps = &.{} };
                            sp += 1;
                        }
                        pc = inst.x;
                    },
                    .save, .setmark, .progress => pc += 1,
                    .assert => {
                        if (!assertHolds(
                            self.prog,
                            @fromBackingInt(@intCast(inst.x)),
                            self.input,
                            pos,
                            attempt_start,
                        )) {
                            break :closure;
                        }
                        pc += 1;
                    },
                    .look => {
                        const sub = self.prog.subs[inst.x];
                        const negated = (inst.y & 1) != 0;
                        var ok = false;
                        if (sub.kind == .look_behind) {
                            // Try the longest width first; the sub-match
                            // must end exactly at the current position.
                            const min_w = sub.width;
                            const max_w = if (sub.max_width > sub.width) sub.max_width else sub.width;
                            var w = max_w;
                            while (true) {
                                if (program.stepBack(self.input, pos, w, self.prog.meta.utf != 0)) |start_w| {
                                    if (executeBoolean(
                                        self.prog,
                                        self.input,
                                        start_w,
                                        sub.start,
                                        .anchored,
                                        self.scratch,
                                        self.depth + 1,
                                        pos,
                                    )) {
                                        ok = true;
                                        break;
                                    }
                                }
                                if (w == min_w) break;
                                w -= 1;
                            }
                        } else {
                            ok = executeBoolean(
                                self.prog,
                                self.input,
                                pos,
                                sub.start,
                                .anchored,
                                self.scratch,
                                self.depth + 1,
                                null,
                            );
                        }
                        if (ok == negated) break :closure;
                        pc += 1;
                    },
                    .atomic, .backref, .backref_multi, .verb, .call, .ret, .cond, .cond_assert, .setpos => break :closure,
                    .callout => pc += 1,
                    .literal, .class, .any, .any_byte, .grapheme, .match => {
                        if (list.len >= list.items.len) break :closure;
                        list.items[list.len] = .{
                            .pc = pc,
                            .caps = &.{},
                            .attempt_start = attempt_start,
                        };
                        list.len += 1;
                        break :closure;
                    },
                }
            }
        }
    }

    fn run(self: *BooleanEngine, pc_start: u32, start: usize, mode: Mode) bool {
        if (start > self.input.len) return false;
        @memset(self.visited, 0);
        self.next_gen = 2;
        self.gen = 1;
        self.clist.len = 0;
        if (mode != .search or !self.prog.meta.first_byte_filter or
            (start < self.input.len and self.prog.canStartWith(self.input[start])))
        {
            self.addThread(&self.clist, pc_start, start, start, self.gen);
        }

        var pos = start;
        var first = true;
        while (true) {
            if (mode == .search and !first and
                (!self.prog.meta.first_byte_filter or
                    (pos < self.input.len and self.prog.canStartWith(self.input[pos]))))
            {
                self.addThread(&self.clist, 0, pos, pos, self.gen);
            }
            first = false;
            self.nlist.len = 0;

            const step: usize = blk: {
                if (self.prog.meta.utf == 0) break :blk 1;
                const d = program.decodeAt(self.input, pos, true) orelse break :blk 1;
                break :blk d.len;
            };
            const decoded = program.decodeAt(self.input, pos, self.prog.meta.utf != 0);

            var i: usize = 0;
            while (i < self.clist.len) : (i += 1) {
                const thread = self.clist.items[i];
                const inst = self.prog.insts[thread.pc];
                switch (inst.op) {
                    .match => {
                        if (self.end_anchor) |anchor| {
                            if (pos != anchor) continue;
                        }
                        if (mode != .full or pos == self.input.len) return true;
                    },
                    .literal => {
                        if (decoded) |d| {
                            if (literalEquals(
                                inst.x,
                                d.cp,
                                (inst.y & 1) != 0,
                                self.prog.meta.utf != 0,
                                self.prog.meta.ucp != 0,
                            )) {
                                self.addThread(
                                    &self.nlist,
                                    thread.pc + 1,
                                    pos + step,
                                    thread.attempt_start,
                                    self.next_gen,
                                );
                            }
                        }
                    },
                    .class => {
                        if (decoded) |d| {
                            if (classMatches(
                                self.prog,
                                inst.x,
                                d.cp,
                                (inst.y & 1) != 0,
                            )) {
                                self.addThread(
                                    &self.nlist,
                                    thread.pc + 1,
                                    pos + step,
                                    thread.attempt_start,
                                    self.next_gen,
                                );
                            }
                        }
                    },
                    .any => {
                        if (decoded != null and
                            ((inst.y & 1) != 0 or
                                !program.dotExcludesCp(self.input, pos, self.prog.meta.newlineConvention(), self.prog.meta.utf != 0)))
                        {
                            self.addThread(
                                &self.nlist,
                                thread.pc + 1,
                                pos + step,
                                thread.attempt_start,
                                self.next_gen,
                            );
                        }
                    },
                    .any_byte => {
                        if (pos < self.input.len) {
                            self.addThread(
                                &self.nlist,
                                thread.pc + 1,
                                pos + 1,
                                thread.attempt_start,
                                self.next_gen,
                            );
                        }
                    },
                    .grapheme => {
                        if (pos < self.input.len) {
                            const len = program.graphemeLen(self.input, pos, self.prog.meta.utf != 0);
                            self.addThread(
                                &self.nlist,
                                thread.pc + 1,
                                pos + len,
                                thread.attempt_start,
                                self.next_gen,
                            );
                        }
                    },
                    else => {},
                }
            }

            if (mode != .search and self.nlist.len == 0) return false;
            if (pos == self.input.len) return false;
            self.swap();
            pos += step;
        }
    }
};

fn executeBoolean(
    prog: program.View,
    input: []const u8,
    start: usize,
    pc_start: u32,
    mode: Mode,
    scratch: *Scratch,
    depth: usize,
    end_anchor: ?usize,
) bool {
    if (depth >= scratch.layout.levels or start > input.len) return false;
    var engine = BooleanEngine.init(prog, input, scratch, depth);
    engine.end_anchor = end_anchor;
    return engine.run(pc_start, start, mode);
}

pub fn literalEquals(pattern_cp: u32, input_cp: u32, icase: bool, utf: bool, ucp: bool) bool {
    if (pattern_cp == input_cp) return true;
    if (!icase) return false;
    return program.foldCp(@intCast(pattern_cp), utf, ucp) == program.foldCp(@intCast(input_cp), utf, ucp);
}

fn classContains(prog: program.View, class_index: u32, cp: u32, icase: bool) bool {
    const ranges = prog.classRanges(class_index);
    for (ranges) |r| {
        if (unicode.isEncodedProperty(r.lo)) {
            if (cp <= 0x10FFFF and
                unicode.encodedPropertyMatches(@intCast(cp), r.lo, icase)) return true;
        } else if (cp >= r.lo and cp <= r.hi) {
            return true;
        }
    }
    return false;
}

/// True when `cp` is in any plain code-point range (not a property term).
/// Used when testing case-group variants: properties already handle icase
/// internally, so variants should only be tested against literal ranges.
fn classContainsRange(prog: program.View, class_index: u32, cp: u32) bool {
    const ranges = prog.classRanges(class_index);
    for (ranges) |r| {
        if (!unicode.isEncodedProperty(r.lo) and cp >= r.lo and cp <= r.hi) return true;
    }
    return false;
}

pub fn classMatches(prog: program.View, class_index: u32, cp: u32, icase: bool) bool {
    const class = prog.classes[class_index];
    if (classContains(prog, class_index, cp, icase)) return class.negated == 0;
    // PCRE2 10.45: caseless classes test every code point in the subject's
    // case group against the class's plain code-point ranges.  Property terms
    // (`\p{...}`) already handle icase semantics inside
    // `encodedPropertyMatches`; applying variants to them would produce wrong
    // results (e.g. `(?i)\p{Lowercase}` matching 'A' via its variant 'a').
    if (icase) {
        if (unicode.caseGroup(@intCast(cp))) |group| {
            for (group) |variant| {
                if (classContainsRange(prog, class_index, variant)) return class.negated == 0;
            }
        }
    }
    return class.negated != 0;
}

pub fn assertHolds(
    prog: program.View,
    kind: program.Assert,
    input: []const u8,
    pos: usize,
    attempt_start: usize,
) bool {
    const newline = prog.meta.newlineConvention();
    const utf = prog.meta.utf != 0;
    return switch (kind) {
        .begin_text => pos == 0,
        .end_text => pos == input.len,
        .end_text_optional => pos == input.len or
            (pos + program.newlineLenAtCp(input, pos, newline, utf) == input.len),
        .begin_line => pos == 0 or program.afterNewlineAtCp(input, pos, newline, utf),
        .end_line => pos == input.len or program.newlineLenAtCp(input, pos, newline, utf) > 0,
        .word_boundary => isWordBefore(prog, input, pos) != isWordAfter(prog, input, pos),
        .not_word_boundary => isWordBefore(prog, input, pos) == isWordAfter(prog, input, pos),
        .start_of_match => pos == attempt_start,
    };
}

fn isWordBefore(prog: program.View, input: []const u8, pos: usize) bool {
    if (pos == 0) return false;
    const d = program.prevAt(input, pos, prog.meta.utf != 0) orelse return false;
    return program.isWordCp(d.cp, prog.meta.ucp != 0);
}

fn isWordAfter(prog: program.View, input: []const u8, pos: usize) bool {
    const d = program.decodeAt(input, pos, prog.meta.utf != 0) orelse return false;
    return program.isWordCp(d.cp, prog.meta.ucp != 0);
}

/// Run a compiled program.  `caps_out` must have `prog.captureSlotCount()`
/// slots; it receives the captures of the leftmost-first match.
pub fn run(
    prog: program.View,
    input: []const u8,
    start: usize,
    mode: Mode,
    caps_out: []usize,
    scratch: *Scratch,
) ?usize {
    std.debug.assert(caps_out.len >= prog.captureSlotCount());
    var engine = Engine.init(prog, input, scratch, 0, caps_out);
    return engine.run(0, start, mode, null);
}

/// Test whether a regular program matches without maintaining capture state.
pub fn runBoolean(
    prog: program.View,
    input: []const u8,
    start: usize,
    mode: Mode,
    scratch: *Scratch,
) bool {
    if (start > input.len) return false;
    if (!prog.hasRequiredByte(input, start)) return false;
    if (mode == .search and prog.meta.first_byte_filter and input.len - start <= 4096) {
        var pos = start;
        var attempts: usize = 0;
        while (pos < input.len) : (pos += 1) {
            if (!prog.canStartWith(input[pos])) continue;
            if (attempts == 1) break;
            attempts += 1;
            var candidate = BooleanEngine.init(prog, input, scratch, 0);
            if (candidate.run(0, pos, .anchored)) return true;
        }
        if (pos == input.len) return false;
    }
    var engine = BooleanEngine.init(prog, input, scratch, 0);
    return engine.run(0, start, mode);
}

/// Execute at a specific nesting depth.  Used internally for look-arounds.
fn execute(
    prog: program.View,
    input: []const u8,
    start: usize,
    pc_start: u32,
    mode: Mode,
    initial_caps: []const usize,
    scratch: *Scratch,
    depth: usize,
    caps_out: ?[]usize,
) ?ExecResult {
    if (depth >= scratch.layout.levels) return null;
    var engine = Engine.init(prog, input, scratch, depth, caps_out);
    const end = engine.run(pc_start, start, mode, initial_caps) orelse return null;
    return .{ .end = end, .caps = engine.resultCaps() };
}

test "literal matching and captures" {
    const compiler = @import("compiler.zig");
    var diag = compiler.Diagnostic.init();
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const prog = try compiler.compile(arena_state.allocator(), "a(b+)c", .{}, &diag);
    const view = prog.view();
    const layout = Layout.forProgram(view).?;
    const allocator = std.testing.allocator;

    const threads = try allocator.alloc(Thread, layout.threads);
    defer allocator.free(threads);
    const visited = try allocator.alloc(u32, layout.visited);
    defer allocator.free(visited);
    const caps_mem = try allocator.alloc(usize, layout.caps);
    defer allocator.free(caps_mem);
    const work = try allocator.alloc(StackEntry, layout.work);
    defer allocator.free(work);
    const best = try allocator.alloc(usize, layout.best);
    defer allocator.free(best);
    var scratch = Scratch.init(layout, threads, visited, caps_mem, work, best);

    var caps: [4]usize = undefined;
    try std.testing.expectEqual(@as(?usize, 7), run(view, "xxabbbcyy", 0, .search, &caps, &scratch));
    try std.testing.expectEqualSlices(usize, &.{ 2, 7, 3, 6 }, &caps);
    try std.testing.expect(run(view, "abbbc", 0, .full, &caps, &scratch) == 5);
    try std.testing.expect(run(view, "abbb", 0, .full, &caps, &scratch) == null);
}
