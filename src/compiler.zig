//! AST -> bytecode compiler.
//!
//! Input is the index-based AST from `parser.zig`; output is a flat
//! instruction array plus character classes, capture metadata and
//! look-around/atomic sub-programs.  All allocated structures contain only
//! integers so the entire front end also works in Zig's comptime interpreter.

const std = @import("std");
const ast = @import("ast.zig");
const parser = @import("parser.zig");
const program = @import("program.zig");
const unicode = @import("unicode.zig");
const options_mod = @import("options.zig");

pub const Error = error{
    OutOfMemory,
    InvalidPattern,
    PatternTooComplex,
};

pub const Diagnostic = parser.Diagnostic;

const PendingSub = extern struct {
    child: u32,
    kind: program.SubKind,
    width: u32,
    min: u32,
    max_plus1: u32,
    greedy: u8,
    is_repeat: u8,
    is_call: u8 = 0,
    group: u32 = 0,
    neg: u8 = 0,
    max_width: u32 = 0,
};

const Compiler = struct {
    allocator: std.mem.Allocator,
    parsed: ast.Parsed,
    pattern: []const u8,
    opts: options_mod.Options,
    diag: *Diagnostic,

    insts: std.ArrayList(program.Inst) = .empty,
    classes: std.ArrayList(program.Class) = .empty,
    ranges: std.ArrayList(program.Range) = .empty,
    pending: std.ArrayList(PendingSub) = .empty,
    subs: std.ArrayList(program.Sub) = .empty,
    conds: std.ArrayList(program.Cond) = .empty,
    fast_repeats: std.ArrayList(program.FastRepeat) = .empty,
    names: std.ArrayList(program.Name) = .empty,
    names_blob: std.ArrayList(u8) = .empty,
    verb_names: std.ArrayList(u8) = .empty,

    emitted: u32 = 0,
    budget: u32,
    has_backrefs: bool = false,
    has_atomic: bool = false,
    complex: bool = false,
    mark_count: u32 = 0,
    main_end: u32 = 0,
    /// Groups referenced by subroutine calls / recursion.
    call_targets: std.ArrayList(u32) = .empty,

    fn fail(self: *Compiler, offset: usize, message: []const u8) Error {
        self.diag.* = .{ .offset = offset, .message = message };
        return error.InvalidPattern;
    }

    fn tooComplex(self: *Compiler, offset: usize) Error {
        self.diag.* = .{
            .offset = offset,
            .message = "compiled program exceeds the instruction budget",
        };
        return error.PatternTooComplex;
    }

    fn emit(self: *Compiler, op: program.Op, x: u32, y: u32) Error!u32 {
        if (self.emitted >= self.budget) return self.tooComplex(0);
        try self.insts.append(self.allocator, .{ .op = op, .x = x, .y = y });
        self.emitted += 1;
        return @intCast(self.insts.items.len - 1);
    }

    fn nextPc(self: *const Compiler) u32 {
        return @intCast(self.insts.items.len);
    }

    fn newMark(self: *Compiler) Error!u32 {
        const base: u32 = (self.parsed.group_count + 1) * 2;
        if (self.mark_count == std.math.maxInt(u32)) return self.tooComplex(0);
        const slot = base + self.mark_count;
        self.mark_count += 1;
        return slot;
    }

    fn childNullable(self: *Compiler, child: u32) bool {
        const width = widthOf(&self.parsed, child) catch return true;
        return width.min == 0;
    }

    fn newNode(self: *Compiler, kind: program.SubKind, child: u32, width: u32) Error!u32 {
        try self.pending.append(self.allocator, .{
            .child = child,
            .kind = kind,
            .width = width,
            .min = 0,
            .max_plus1 = 0,
            .greedy = 0,
            .is_repeat = 0,
        });
        return @intCast(self.pending.items.len - 1);
    }

    fn newRepeatSub(
        self: *Compiler,
        child: u32,
        min: u32,
        max: ?u32,
        greedy: bool,
    ) Error!u32 {
        try self.pending.append(self.allocator, .{
            .child = child,
            .kind = .atomic,
            .width = 0,
            .min = min,
            .max_plus1 = if (max) |value| value + 1 else 0,
            .greedy = @intFromBool(greedy),
            .is_repeat = 1,
        });
        return @intCast(self.pending.items.len - 1);
    }

    fn compileNode(self: *Compiler, index: u32) Error!void {
        const node = self.parsed.nodes[index];
        switch (node.tag) {
            ast.tag_empty => {},
            ast.tag_literal => {
                _ = try self.emit(
                    .literal,
                    node.p0,
                    @intFromBool((node.flags & ast.flag_icase) != 0),
                );
            },
            ast.tag_class => {
                const class_index = try self.addClass(
                    self.parsed.ranges[node.p0..][0..node.p1],
                    (node.flags & ast.flag_negated) != 0,
                );
                _ = try self.emit(
                    .class,
                    class_index,
                    @intFromBool((node.flags & ast.flag_icase) != 0),
                );
            },
            ast.tag_any => {
                _ = try self.emit(.any, 0, @intFromBool((node.flags & ast.flag_dotall) != 0));
            },
            ast.tag_any_byte => {
                _ = try self.emit(.any_byte, 0, 0);
            },
            ast.tag_grapheme => {
                _ = try self.emit(.grapheme, 0, 0);
            },
            ast.tag_anchor => {
                const anchor: program.Assert = switch (@as(ast.Anchor, @fromBackingInt(@intCast(node.p0)))) {
                    .begin_text => .begin_text,
                    .end_text => .end_text,
                    .end_text_optional => .end_text_optional,
                    .begin_line => .begin_line,
                    .end_line => .end_line,
                    .word_boundary => .word_boundary,
                    .not_word_boundary => .not_word_boundary,
                    .start_of_match => .start_of_match,
                };
                _ = try self.emit(.assert, @backingInt(anchor), 0);
            },
            ast.tag_kreset => {
                // `\K` resets the reported start of the match without
                // touching any captures.
                _ = try self.emit(.save, 0, 0);
            },
            ast.tag_concat => {
                for (self.parsed.children[node.p0..][0..node.p1]) |child| {
                    try self.compileNode(child);
                }
            },
            ast.tag_alternation => {
                try self.compileAlternation(self.parsed.children[node.p0..][0..node.p1]);
            },
            ast.tag_repeat => try self.compileRepeat(node),
            ast.tag_group => {
                if (node.p1 != 0) {
                    _ = try self.emit(.save, node.p1 * 2, 0);
                    try self.compileNode(node.p0);
                    _ = try self.emit(.save, node.p1 * 2 + 1, 0);
                } else {
                    try self.compileNode(node.p0);
                }
            },
            ast.tag_look => try self.compileLook(node),
            ast.tag_backref => try self.compileBackref(node),
            ast.tag_atomic => {
                const id = try self.newNode(.atomic, node.p0, 0);
                _ = try self.emit(.atomic, id, 0);
                self.has_atomic = true;
            },
            ast.tag_verb => try self.compileVerb(node),
            ast.tag_call => try self.compileCall(node),
            ast.tag_cond => try self.compileCond(index),
            ast.tag_callout => try self.compileCallout(node),
            else => return self.fail(0, "internal: unknown AST node"),
        }
    }

    fn compileVerb(self: *Compiler, node: ast.Node) Error!void {
        const name = self.pattern[node.p1..][0..node.p2];
        const offset: u32 = @intCast(self.verb_names.items.len);
        if (name.len > 0xFF or offset > 0xFFFFFF) return self.tooComplex(node.p3);
        try self.verb_names.appendSlice(self.allocator, name);
        const packed_name = (offset << 8) | @as(u32, @intCast(name.len));
        _ = try self.emit(.verb, node.p0, packed_name);
        self.complex = true;
    }

    fn compileCallout(self: *Compiler, node: ast.Node) Error!void {
        // `p0` = callout number, `p1` = name offset into the pattern,
        // `p2` = name length.
        const name_len = node.p2;
        var packed_name: u32 = 0;
        if (name_len != 0) {
            const name = self.pattern[node.p1..][0..name_len];
            const offset: u32 = @intCast(self.verb_names.items.len);
            if (name.len > 0xFF or offset > 0xFFFFFF) return self.tooComplex(node.p3);
            try self.verb_names.appendSlice(self.allocator, name);
            packed_name = (offset << 8) | @as(u32, @intCast(name_len));
        }
        _ = try self.emit(.callout, node.p0, packed_name);
        // Callouts are zero-width and do not affect matching; mark the
        // program complex so the backtrack engine is used (the Pike VM
        // skips `callout` instructions, but the user callback is only
        // invoked by the backtrack engine).
        self.complex = true;
    }

    fn resolveCallTarget(self: *Compiler, node: ast.Node) Error!u32 {
        var group = node.p0;
        if (group == 0 and node.p2 != 0) {
            const name = self.pattern[node.p1..][0..node.p2];
            for (self.parsed.names) |entry| {
                const candidate = self.pattern[entry.offset..][0..entry.len];
                if (std.mem.eql(u8, candidate, name)) {
                    group = entry.group;
                    break;
                }
            }
            if (group == 0) {
                return self.fail(node.p3, "subroutine call to an unknown capture group name");
            }
        }
        if (group > self.parsed.group_count) {
            return self.fail(node.p3, "subroutine call to a non-existent capture group");
        }
        return group;
    }

    fn newCallSub(self: *Compiler, group: u32) Error!u32 {
        const child = if (group == 0)
            self.parsed.root
        else blk: {
            const body = if (group - 1 < self.parsed.group_bodies.len)
                self.parsed.group_bodies[group - 1]
            else
                0;
            if (body == 0) {
                return self.fail(0, "subroutine call to a non-existent capture group");
            }
            break :blk body;
        };
        try self.pending.append(self.allocator, .{
            .child = child,
            .kind = .call,
            .width = 0,
            .min = 0,
            .max_plus1 = 0,
            .greedy = 0,
            .is_repeat = 0,
            .is_call = 1,
            .group = group,
        });
        return @intCast(self.pending.items.len - 1);
    }

    fn compileCall(self: *Compiler, node: ast.Node) Error!void {
        const group = try self.resolveCallTarget(node);
        if (self.subIndexForCall(group)) |existing| {
            _ = try self.emit(.call, existing, 0);
            self.complex = true;
            return;
        }
        try self.call_targets.append(self.allocator, group);
        const id = try self.newCallSub(group);
        _ = try self.emit(.call, id, 0);
        self.complex = true;
    }

    fn subIndexForCall(self: *Compiler, group: u32) ?u32 {
        for (self.pending.items, 0..) |pending, i| {
            if (pending.is_call != 0 and pending.group == group) return @intCast(i);
        }
        return null;
    }

    fn nameGroup(self: *Compiler, name: []const u8) ?u32 {
        for (self.parsed.names) |entry| {
            const candidate = self.pattern[entry.offset..][0..entry.len];
            if (std.mem.eql(u8, candidate, name)) return entry.group;
        }
        return null;
    }

    /// Append a condition name to the runtime name blob so `Cond.name()`
    /// can read it back; returns the `(offset << 16) | len` pair packed as
    /// a `u32` offset plus a separate length.
    fn addCondName(self: *Compiler, name: []const u8) Error!struct { offset: u32, len: u32 } {
        if (self.names_blob.items.len > std.math.maxInt(u32)) return self.fail(0, "pattern is too complex");
        const offset: u32 = @intCast(self.names_blob.items.len);
        try self.names_blob.appendSlice(self.allocator, name);
        return .{ .offset = offset, .len = @intCast(name.len) };
    }

    /// Resolve a `(?(condition)` into a runtime `Cond`, validating group
    /// numbers and names.
    fn resolveCond(self: *Compiler, node: ast.Node) Error!program.Cond {
        const kind: ast.CondKind = @enumFromInt(node.p0);
        const data = self.parsed.cond_data[node.p1];
        switch (kind) {
            .group => {
                if (data.group == 0 or data.group > self.parsed.group_count) {
                    return self.fail(0, "condition references a non-existent capture group");
                }
                return .{ .kind = @intFromEnum(program.CondKind.group), .group = data.group, .name_off = 0, .name_len = 0 };
            },
            .r_any => return .{ .kind = @intFromEnum(program.CondKind.r_any), .group = 0, .name_off = 0, .name_len = 0 },
            .r_group => {
                // A capture group named "R<n>" turns the condition into a
                // name test.
                const raw = self.pattern[data.offset..][0..data.len];
                if (self.nameGroup(raw) != null) {
                    const stored = try self.addCondName(raw);
                    return .{ .kind = @intFromEnum(program.CondKind.name), .group = 0, .name_off = stored.offset, .name_len = stored.len };
                }
                if (data.group == 0 or data.group > self.parsed.group_count) {
                    return self.fail(0, "condition references a non-existent capture group");
                }
                return .{ .kind = @intFromEnum(program.CondKind.r_group), .group = data.group, .name_off = 0, .name_len = 0 };
            },
            .r_name => {
                const name = self.pattern[data.offset..][0..data.len];
                if (self.nameGroup(name) == null) {
                    return self.fail(0, "condition references an unknown capture group name");
                }
                const stored = try self.addCondName(name);
                return .{ .kind = @intFromEnum(program.CondKind.r_name), .group = 0, .name_off = stored.offset, .name_len = stored.len };
            },
            .name => {
                const name = self.pattern[data.offset..][0..data.len];
                if (self.nameGroup(name) == null) {
                    return self.fail(0, "condition references an unknown capture group name");
                }
                const stored = try self.addCondName(name);
                return .{ .kind = @intFromEnum(program.CondKind.name), .group = 0, .name_off = stored.offset, .name_len = stored.len };
            },
            .define => return .{ .kind = @intFromEnum(program.CondKind.define), .group = 0, .name_off = 0, .name_len = 0 },
            .version_eq, .version_ge => {
                return .{
                    .kind = if (kind == .version_eq)
                        @intFromEnum(program.CondKind.version_eq)
                    else
                        @intFromEnum(program.CondKind.version_ge),
                    .group = data.group,
                    .name_off = 0,
                    .name_len = 0,
                };
            },
            .assert => unreachable,
        }
    }

    fn compileCond(self: *Compiler, index: u32) Error!void {
        const node = self.parsed.nodes[index];
        const kind: ast.CondKind = @enumFromInt(node.p0);
        const children = self.parsed.children[node.p2..][0..node.p3];
        // children: [assert_child?] yes [no]
        const branch_offset: usize = if (kind == .assert) 1 else 0;
        const yes = children[branch_offset];
        const no: ?u32 = if (children.len > branch_offset + 1) children[branch_offset + 1] else null;

        var cond_index: u32 = 0;
        var sub_index: u32 = 0;
        if (kind == .assert) {
            const assert_node = self.parsed.nodes[children[0]];
            const ahead = (assert_node.flags & ast.flag_ahead) != 0;
            const positive = (assert_node.flags & ast.flag_positive) != 0;
            var width: u32 = 0;
            var max_width: u32 = 0;
            if (!ahead) {
                const range = try self.lookBehindWidth(assert_node);
                width = @intCast(range.min);
                max_width = @intCast(range.max orelse range.min);
            }
            sub_index = try self.newNode(
                if (ahead) .look_ahead else .look_behind,
                assert_node.p0,
                width,
            );
            self.pending.items[sub_index].max_width = max_width;
            self.pending.items[sub_index].neg = @intFromBool(!positive);
        } else {
            const cond = try self.resolveCond(node);
            try self.conds.append(self.allocator, cond);
            cond_index = @intCast(self.conds.items.len - 1);
        }

        // Layout: cond/cond_assert x, y=yes_pc · jmp no_pc · yes · jmp end
        // · [no] · end
        const cond_pc = if (kind == .assert)
            try self.emit(.cond_assert, sub_index, 0)
        else
            try self.emit(.cond, cond_index, 0);
        const jmp_pc = try self.emit(.jmp, 0, 0);
        const yes_pc = self.nextPc();
        self.insts.items[cond_pc].y = yes_pc;
        try self.compileNode(yes);
        const end_jmp = try self.emit(.jmp, 0, 0);
        const no_pc = self.nextPc();
        self.insts.items[jmp_pc].x = no_pc;
        if (no) |branch| {
            try self.compileNode(branch);
        }
        const end = self.nextPc();
        self.insts.items[end_jmp].x = end;
        self.complex = true;
    }

    fn compileAlternation(self: *Compiler, branches: []const u32) Error!void {
        var end_jumps: std.ArrayList(u32) = .empty;
        defer end_jumps.deinit(self.allocator);

        for (branches, 0..) |branch, i| {
            if (i + 1 < branches.len) {
                const split_pc = try self.emit(.split, 0, 0);
                self.insts.items[split_pc].x = self.nextPc();
                try self.compileNode(branch);
                const jump_pc = try self.emit(.jmp, 0, 0);
                try end_jumps.append(self.allocator, jump_pc);
                self.insts.items[split_pc].y = self.nextPc();
            } else {
                try self.compileNode(branch);
            }
        }
        const end = self.nextPc();
        for (end_jumps.items) |jump_pc| self.insts.items[jump_pc].x = end;
    }

    fn compileRepeat(self: *Compiler, node: ast.Node) Error!void {
        const greedy = (node.flags & ast.flag_greedy) != 0;
        const possessive = (node.flags & ast.flag_possessive) != 0;
        const min = node.p1;
        const max = ast.repeatMax(node);
        if (possessive) {
            const id = try self.newRepeatSub(node.p0, min, max, greedy);
            _ = try self.emit(.atomic, id, 0);
            self.has_atomic = true;
            return;
        }
        try self.emitRepeatProgram(node.p0, min, max, greedy);
    }

    fn recordFastRepeat(
        self: *Compiler,
        child: u32,
        start: u32,
        end: u32,
        min: u32,
        max: ?u32,
        greedy: bool,
    ) Error!void {
        if (start == end) return;
        if (self.parsed.utf != 0) return;
        const node = self.parsed.nodes[child];
        const kind: program.RepeatAtomKind = switch (node.tag) {
            ast.tag_literal => .literal,
            ast.tag_class => .class,
            ast.tag_any => .any,
            else => return,
        };
        const expected_op: program.Op = switch (kind) {
            .literal => .literal,
            .class => .class,
            .any => .any,
        };
        var atom_x: u32 = 0;
        var atom_y: u32 = 0;
        var found_atom = false;
        for (self.insts.items[start..end]) |inst| {
            if (inst.op != expected_op) continue;
            atom_x = inst.x;
            atom_y = inst.y;
            found_atom = true;
            break;
        }
        if (!found_atom) return;
        try self.fast_repeats.append(self.allocator, .{
            .start = start,
            .end = end,
            .atom_x = atom_x,
            .atom_y = atom_y,
            .min = min,
            .max_plus1 = if (max) |value| value + 1 else 0,
            .atom_kind = kind,
            .greedy = @intFromBool(greedy),
        });
    }

    fn emitRepeatProgram(
        self: *Compiler,
        child: u32,
        min: u32,
        max: ?u32,
        greedy: bool,
    ) Error!void {
        const start = self.nextPc();
        // Unbounded nullable repeats always carry progress guards: they keep
        // the backtracking engine from iterating on an empty match, and they
        // record the final empty iteration's captures (PCRE semantics).
        const use_progress = self.childNullable(child);
        if (max == null) {
            if (min == 0) {
                const loop = self.nextPc();
                const split_pc = try self.emit(.split, 0, 0);
                const body = self.nextPc();
                var progress_pc: ?u32 = null;
                if (use_progress) {
                    const mark = try self.newMark();
                    _ = try self.emit(.setmark, mark, 0);
                    try self.compileNode(child);
                    progress_pc = try self.emit(.progress, mark, 0);
                } else {
                    try self.compileNode(child);
                }
                _ = try self.emit(.jmp, loop, 0);
                const end = self.nextPc();
                if (progress_pc) |pc| self.insts.items[pc].y = end;
                if (greedy) {
                    self.insts.items[split_pc].x = body;
                    self.insts.items[split_pc].y = end;
                } else {
                    self.insts.items[split_pc].x = end;
                    self.insts.items[split_pc].y = body;
                }
                try self.recordFastRepeat(child, start, end, min, max, greedy);
                return;
            }

            var mandatory: u32 = 1;
            while (mandatory < min) : (mandatory += 1) try self.compileNode(child);
            const body = self.nextPc();
            var progress_pc: ?u32 = null;
            if (use_progress) {
                const mark = try self.newMark();
                _ = try self.emit(.setmark, mark, 0);
                try self.compileNode(child);
                progress_pc = try self.emit(.progress, mark, 0);
            } else {
                try self.compileNode(child);
            }
            const split_pc = try self.emit(.split, 0, 0);
            const end = self.nextPc();
            if (progress_pc) |pc| self.insts.items[pc].y = end;
            if (greedy) {
                self.insts.items[split_pc].x = body;
                self.insts.items[split_pc].y = end;
            } else {
                self.insts.items[split_pc].x = end;
                self.insts.items[split_pc].y = body;
            }
            try self.recordFastRepeat(child, start, end, min, max, greedy);
            return;
        }

        var i: u32 = 0;
        while (i < min) : (i += 1) try self.compileNode(child);
        const maximum = max.?;
        if (maximum <= min) {
            try self.recordFastRepeat(child, start, self.nextPc(), min, max, greedy);
            return;
        }
        // PCRE orders a bounded repeat's iterations: iteration k+1 can only
        // run if iteration k ran.  Emit the optional copies as a chain whose
        // skip branches all jump past every remaining copy, so skipping an
        // iteration stops the repeat instead of jumping ahead to a later one.
        // (A flat chain of splits would explore "skip early, take late"
        // orderings that PCRE never tries, reporting the wrong iteration's
        // captures.)
        var split_pcs: std.ArrayList(u32) = .empty;
        defer split_pcs.deinit(self.allocator);
        var optionals = maximum - min;
        while (optionals > 0) : (optionals -= 1) {
            const split_pc = try self.emit(.split, 0, 0);
            try split_pcs.append(self.allocator, split_pc);
            const body = self.nextPc();
            try self.compileNode(child);
            if (greedy) {
                self.insts.items[split_pc].x = body;
            } else {
                self.insts.items[split_pc].y = body;
            }
        }
        const end = self.nextPc();
        for (split_pcs.items) |split_pc| {
            if (greedy) {
                self.insts.items[split_pc].y = end;
            } else {
                self.insts.items[split_pc].x = end;
            }
        }
        try self.recordFastRepeat(child, start, end, min, max, greedy);
    }

    fn compileLook(self: *Compiler, node: ast.Node) Error!void {
        const ahead = (node.flags & ast.flag_ahead) != 0;
        const positive = (node.flags & ast.flag_positive) != 0;
        const nonatomic = (node.flags & ast.flag_nonatomic) != 0;

        if (nonatomic) {
            // Non-atomic positive look-ahead: alternatives stay on the
            // main backtracking stack, so a later failure can re-enter
            // the assertion.  Compiled inline: alternatives jump to a
            // common position-restore point.
            try self.compileNonAtomicLookahead(node);
            return;
        }

        var width: u32 = 0;
        var max_width: u32 = 0;
        if (!ahead) {
            const range = try self.lookBehindWidth(node);
            width = @intCast(range.min);
            max_width = @intCast(range.max orelse range.min);
        }
        const id = try self.newNode(
            if (ahead) .look_ahead else .look_behind,
            node.p0,
            width,
        );
        self.pending.items[id].max_width = max_width;
        _ = try self.emit(.look, id, @intFromBool(!positive));
    }

    /// Validated minimum/maximum byte width of a look-behind body.  PCRE2
    /// 10.43+ allows variable-length look-behinds as long as they are
    /// bounded.
    fn lookBehindWidth(self: *Compiler, node: ast.Node) Error!WidthRange {
        var visiting: GroupStack = GroupStack.init({});
        defer visiting.deinit(self.allocator);
        const range = try self.widthRange(node.p0, &visiting);
        const max = range.max orelse
            return self.fail(node.p1, "look-behind must be bounded (no * or + or unbounded repeats)");
        if (max > 65535) {
            return self.fail(node.p1, "look-behind is too long (maximum is 65535 bytes)");
        }
        return .{ .min = range.min, .max = max };
    }

    const WidthRange = struct {
        min: usize,
        max: ?usize,
    };

    /// Groups whose width is currently being computed (recursion guard).
    /// A small stack with linear membership: comptime evaluation cannot
    /// use hash maps.
    const GroupStack = struct {
        items: std.ArrayList(u32) = .empty,

        fn init(_: void) GroupStack {
            return .{};
        }

        fn deinit(self: *GroupStack, allocator: std.mem.Allocator) void {
            self.items.deinit(allocator);
        }

        fn contains(self: *GroupStack, group: u32) bool {
            for (self.items.items) |g| {
                if (g == group) return true;
            }
            return false;
        }

        fn push(self: *GroupStack, allocator: std.mem.Allocator, group: u32) Error!void {
            try self.items.append(allocator, group);
        }

        fn pop(self: *GroupStack) void {
            _ = self.items.pop();
        }
    };

    fn widthRange(
        self: *Compiler,
        index: u32,
        visiting: *GroupStack,
    ) Error!WidthRange {
        const node = self.parsed.nodes[index];
        switch (node.tag) {
            ast.tag_empty, ast.tag_anchor, ast.tag_look, ast.tag_verb, ast.tag_kreset => return .{ .min = 0, .max = 0 },
            ast.tag_literal, ast.tag_class, ast.tag_any, ast.tag_any_byte, ast.tag_grapheme => return .{ .min = 1, .max = 1 },
            ast.tag_group, ast.tag_atomic => return self.widthRange(node.p0, visiting),
            ast.tag_concat => {
                var result: WidthRange = .{ .min = 0, .max = 0 };
                for (self.parsed.children[node.p0..][0..node.p1]) |child| {
                    const w = try self.widthRange(child, visiting);
                    result.min += w.min;
                    if (result.max != null) {
                        if (w.max) |m| result.max = result.max.? + m else result.max = null;
                    }
                }
                return result;
            },
            ast.tag_alternation => {
                var min: usize = std.math.maxInt(usize);
                var max: ?usize = 0;
                for (self.parsed.children[node.p0..][0..node.p1]) |child| {
                    const w = try self.widthRange(child, visiting);
                    min = @min(min, w.min);
                    if (w.max == null) {
                        max = null;
                    } else if (max != null) {
                        max = @max(max.?, w.max.?);
                    }
                }
                return .{ .min = min, .max = max };
            },
            ast.tag_repeat => {
                const base = try self.widthRange(node.p0, visiting);
                if (ast.repeatMax(node)) |maximum| {
                    if (maximum == 0) return .{ .min = 0, .max = 0 };
                    const max = if (base.max) |m| m * maximum else null;
                    return .{ .min = base.min * node.p1, .max = max };
                }
                return .{ .min = base.min * node.p1, .max = null };
            },
            ast.tag_backref => {
                // A back-reference matches exactly the text the referenced
                // group matched, so its width is the referenced group's.
                const group = self.backrefGroup(node) orelse
                    return .{ .min = 0, .max = null };
                const body = if (group - 1 < self.parsed.group_bodies.len)
                    self.parsed.group_bodies[group - 1]
                else
                    0;
                if (body == 0) return .{ .min = 0, .max = null };
                if (visiting.contains(group)) return .{ .min = 0, .max = null };
                try visiting.push(self.allocator, group);
                defer visiting.pop();
                return self.widthRange(body, visiting);
            },
            ast.tag_call => {
                const group = self.parsed.nodes[index].p0;
                const body = if (group == 0)
                    self.parsed.root
                else if (group - 1 < self.parsed.group_bodies.len)
                    self.parsed.group_bodies[group - 1]
                else
                    0;
                if (group != 0 and body == 0) return .{ .min = 0, .max = null };
                if (visiting.contains(group)) return .{ .min = 0, .max = null };
                try visiting.push(self.allocator, group);
                defer visiting.pop();
                return self.widthRange(body, visiting);
            },
            ast.tag_cond => {
                const children = self.parsed.children[node.p2..][0..node.p3];
                const kind: ast.CondKind = @enumFromInt(node.p0);
                const branches = children[(if (kind == .assert) @as(usize, 1) else 0)..];
                var min: usize = std.math.maxInt(usize);
                var max: ?usize = 0;
                for (branches) |child| {
                    const w = try self.widthRange(child, visiting);
                    min = @min(min, w.min);
                    if (w.max == null) {
                        max = null;
                    } else if (max != null) {
                        max = @max(max.?, w.max.?);
                    }
                }
                return .{ .min = min, .max = max };
            },
            else => return .{ .min = 0, .max = null },
        }
    }

    fn backrefGroup(self: *Compiler, node: ast.Node) ?u32 {
        var group = node.p0;
        if (group == 0) {
            const name = self.pattern[node.p1..][0..node.p2];
            group = self.nameGroup(name) orelse return null;
        }
        return group;
    }

    /// `(*napla:...)` / `(?*...)`: a positive look-ahead whose alternatives
    /// remain on the backtracking stack.  Each alternative jumps to a
    /// common position-restore point, so a later failure retries the other
    /// alternatives of the assertion.
    fn compileNonAtomicLookahead(self: *Compiler, node: ast.Node) Error!void {
        const slot = try self.newMark();
        _ = try self.emit(.setmark, slot, 0);
        const child = self.parsed.nodes[node.p0];

        if (child.tag == ast.tag_alternation) {
            const branches = self.parsed.children[child.p0..][0..child.p1];
            var end_jumps: std.ArrayList(u32) = .empty;
            defer end_jumps.deinit(self.allocator);
            for (branches, 0..) |branch, i| {
                if (i + 1 < branches.len) {
                    const split_pc = try self.emit(.split, 0, 0);
                    self.insts.items[split_pc].x = self.nextPc();
                    try self.compileNode(branch);
                    const jump_pc = try self.emit(.jmp, 0, 0);
                    try end_jumps.append(self.allocator, jump_pc);
                    self.insts.items[split_pc].y = self.nextPc();
                } else {
                    try self.compileNode(branch);
                }
            }
            const restore = self.nextPc();
            for (end_jumps.items) |jump_pc| self.insts.items[jump_pc].x = restore;
            _ = try self.emit(.setpos, slot, 0);
        } else {
            try self.compileNode(node.p0);
            _ = try self.emit(.setpos, slot, 0);
        }
        self.complex = true;
    }

    fn compileBackref(self: *Compiler, node: ast.Node) Error!void {
        self.has_backrefs = true;
        const icase = @intFromBool((node.flags & ast.flag_icase) != 0);
        var group = node.p0;
        if (group == 0) {
            const name = self.pattern[node.p1..][0..node.p2];
            var groups: std.ArrayList(u32) = .empty;
            defer groups.deinit(self.allocator);
            for (self.parsed.names) |entry| {
                const candidate = self.pattern[entry.offset..][0..entry.len];
                if (std.mem.eql(u8, candidate, name)) {
                    try groups.append(self.allocator, entry.group);
                }
            }
            if (groups.items.len == 0) {
                return self.fail(node.p3, "back-reference to an unknown capture group name");
            }
            if (groups.items.len > 1) {
                // Duplicate names (branch reset / (?J)): the first group
                // that is set wins; resolved at match time.
                const offset: u32 = @intCast(self.names_blob.items.len);
                _ = try self.emit(.backref_multi, (offset << 8) | @as(u32, @intCast(name.len)), icase);
                try self.names_blob.appendSlice(self.allocator, name);
                return;
            }
            group = groups.items[0];
        }
        if (group == 0 or group > self.parsed.group_count) {
            return self.fail(node.p3, "back-reference to a non-existent capture group");
        }
        _ = try self.emit(.backref, group, icase);
    }
    fn addClass(self: *Compiler, ranges: []const ast.Range, negated: bool) Error!u32 {
        if (ranges.len > std.math.maxInt(u32)) return self.tooComplex(0);
        const first: u32 = @intCast(self.ranges.items.len);
        for (ranges) |r| {
            try self.ranges.append(self.allocator, .{ .lo = r.lo, .hi = r.hi });
        }
        try self.classes.append(self.allocator, .{
            .first = first,
            .count = @intCast(ranges.len),
            .negated = @intFromBool(negated),
        });
        return @intCast(self.classes.items.len - 1);
    }

    fn buildNames(self: *Compiler) Error!void {
        for (self.parsed.names) |entry| {
            if (self.names_blob.items.len > std.math.maxInt(u32) or
                entry.len > std.math.maxInt(u32))
            {
                return self.tooComplex(0);
            }
            try self.names.append(self.allocator, .{
                .offset = @intCast(self.names_blob.items.len),
                .len = entry.len,
                .group = entry.group,
            });
            try self.names_blob.appendSlice(
                self.allocator,
                self.pattern[entry.offset..][0..entry.len],
            );
        }
    }

    fn compileSubprograms(self: *Compiler) Error!void {
        var index: usize = 0;
        while (index < self.pending.items.len) : (index += 1) {
            const pending = self.pending.items[index];
            const start = self.nextPc();
            if (pending.is_repeat != 0) {
                const max: ?u32 = if (pending.max_plus1 == 0) null else pending.max_plus1 - 1;
                try self.emitRepeatProgram(
                    pending.child,
                    pending.min,
                    max,
                    pending.greedy != 0,
                );
            } else {
                try self.compileNode(pending.child);
            }
            // Called sub-programs end with `ret`, which restores captures
            // to their state at call entry (PCRE2 subroutine semantics).
            _ = try self.emit(
                if (pending.is_call != 0) program.Op.ret else program.Op.match,
                0,
                0,
            );
            try self.subs.append(self.allocator, .{
                .start = start,
                .end = self.nextPc(),
                .kind = pending.kind,
                .width = pending.width,
                .max_width = pending.max_width,
                .group = pending.group,
                .neg = pending.neg,
            });
        }
    }

    fn finish(self: *Compiler) Error!program.Program {
        // The Pike VM advances its shared frontier by one code point per
        // step in UTF mode, so every consuming instruction must consume
        // exactly that much.  `\C` (one byte) and `\X` (one grapheme
        // cluster) can consume a different number of bytes, which would
        // desynchronize the thread positions from the frontier and corrupt
        // both the match end and the full-match check.  Route such programs
        // to the backtracking engine, which tracks positions per thread.
        if (self.parsed.utf != 0) {
            for (self.insts.items) |inst| {
                switch (inst.op) {
                    .any_byte, .grapheme => {
                        self.complex = true;
                        break;
                    },
                    else => {},
                }
            }
        }
        return .{
            .insts = try self.insts.toOwnedSlice(self.allocator),
            .classes = try self.classes.toOwnedSlice(self.allocator),
            .ranges = try self.ranges.toOwnedSlice(self.allocator),
            .subs = try self.subs.toOwnedSlice(self.allocator),
            .conds = try self.conds.toOwnedSlice(self.allocator),
            .fast_repeats = try self.fast_repeats.toOwnedSlice(self.allocator),
            .names = try self.names.toOwnedSlice(self.allocator),
            .names_blob = try self.names_blob.toOwnedSlice(self.allocator),
            .verb_names = try self.verb_names.toOwnedSlice(self.allocator),
            .prefix = &.{},
            .meta = .{
                .group_count = self.parsed.group_count,
                .min_width = 0,
                .max_width = null,
                .prefix_icase = false,
                .anchored_start = false,
                .literal_only = false,
                .look_depth = 0,
                .has_backrefs = self.has_backrefs,
                .has_atomic = self.has_atomic,
                .complex = self.complex,
                .mark_count = self.mark_count,
                .main_end = self.main_end,
                .newline = self.parsed.newline,
                .bsr_anycrlf = self.parsed.bsr_anycrlf,
                .notempty = self.parsed.notempty,
                .notempty_atstart = self.parsed.notempty_atstart,
                .utf = self.parsed.utf,
                .ucp = self.parsed.ucp,
            },
        };
    }
};

const Width = struct {
    min: usize,
    max: ?usize,
};

const ByteSet = struct {
    words: [4]u64 = .{ 0, 0, 0, 0 },

    fn add(self: *ByteSet, byte: u8) void {
        const word: usize = byte / 64;
        const bit: u6 = @intCast(byte % 64);
        self.words[word] |= @as(u64, 1) << bit;
    }

    fn unionWith(self: *ByteSet, other: ByteSet) void {
        for (0..self.words.len) |i| self.words[i] |= other.words[i];
    }

    fn count(self: ByteSet) u32 {
        var total: u32 = 0;
        for (self.words) |word| total += @intCast(@popCount(word));
        return total;
    }
};

const RequiredByteInfo = struct {
    bytes: ByteSet = .{},
    valid: bool = false,
};

const FirstByteInfo = struct {
    bytes: ByteSet = .{},
    nullable: bool = true,
};

fn byteInSet(bits: [4]u64, byte: u8) bool {
    return ((bits[byte >> 6] >> @intCast(byte & 63)) & 1) != 0;
}

fn allBytesSet() ByteSet {
    var result = ByteSet{};
    for (0..256) |raw| result.add(@intCast(raw));
    return result;
}

fn anyByteSet(parsed: *const ast.Parsed, dotall: bool) ByteSet {
    if (dotall) return allBytesSet();
    const excluded = program.dotExcludedByteSet(@enumFromInt(parsed.newline));
    var result = ByteSet{};
    for (0..256) |raw| {
        const byte: u8 = @intCast(raw);
        if (!byteInSet(excluded, byte)) result.add(byte);
    }
    return result;
}

fn classByteSet(parsed: *const ast.Parsed, node: ast.Node) ByteSet {
    var result = ByteSet{};
    for (0..256) |raw| {
        const byte: u8 = @intCast(raw);
        if (classAcceptsByte(parsed, node, byte)) result.add(byte);
    }
    return result;
}

fn firstBytesOf(parsed: *const ast.Parsed, index: u32) FirstByteInfo {
    const node = parsed.nodes[index];
    switch (node.tag) {
        ast.tag_literal => {
            var result = FirstByteInfo{ .nullable = false };
            const byte: u8 = @intCast(node.p0);
            result.bytes.add(byte);
            if ((node.flags & ast.flag_icase) != 0 and byte < 0x80 and std.ascii.isAlphabetic(byte)) {
                result.bytes.add(std.ascii.toLower(byte));
                result.bytes.add(std.ascii.toUpper(byte));
            }
            return result;
        },
        ast.tag_class => return .{ .bytes = classByteSet(parsed, node), .nullable = false },
        ast.tag_any => {
            return .{
                .bytes = anyByteSet(parsed, (node.flags & ast.flag_dotall) != 0),
                .nullable = false,
            };
        },
        ast.tag_group, ast.tag_atomic => return firstBytesOf(parsed, node.p0),
        ast.tag_concat => {
            var result = FirstByteInfo{};
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                const next = firstBytesOf(parsed, child);
                result.bytes.unionWith(next.bytes);
                if (!next.nullable) {
                    result.nullable = false;
                    break;
                }
            }
            return result;
        },
        ast.tag_alternation => {
            var result = FirstByteInfo{};
            result.nullable = false;
            for (parsed.children[node.p0..][0..node.p1]) |branch| {
                const next = firstBytesOf(parsed, branch);
                result.bytes.unionWith(next.bytes);
                result.nullable = result.nullable or next.nullable;
            }
            return result;
        },
        ast.tag_repeat => {
            if (ast.repeatMax(node)) |maximum| {
                if (maximum == 0) return .{};
            }
            var result = firstBytesOf(parsed, node.p0);
            result.nullable = node.p1 == 0 or result.nullable;
            return result;
        },
        ast.tag_backref => return .{ .bytes = allBytesSet(), .nullable = true },
        else => return .{},
    }
}

fn requiredBytesOf(parsed: *const ast.Parsed, index: u32) RequiredByteInfo {
    const node = parsed.nodes[index];
    switch (node.tag) {
        ast.tag_literal => {
            var result = RequiredByteInfo{ .valid = true };
            const byte: u8 = @intCast(node.p0);
            result.bytes.add(byte);
            if ((node.flags & ast.flag_icase) != 0 and byte < 0x80 and std.ascii.isAlphabetic(byte)) {
                result.bytes.add(std.ascii.toLower(byte));
                result.bytes.add(std.ascii.toUpper(byte));
            }
            return result;
        },
        ast.tag_class => {
            var result = RequiredByteInfo{ .bytes = classByteSet(parsed, node), .valid = true };
            result.valid = result.bytes.count() != 0;
            return result;
        },
        ast.tag_any => {
            var result = RequiredByteInfo{
                .bytes = anyByteSet(parsed, (node.flags & ast.flag_dotall) != 0),
                .valid = true,
            };
            result.valid = result.bytes.count() != 0;
            return result;
        },
        ast.tag_group, ast.tag_atomic => return requiredBytesOf(parsed, node.p0),
        ast.tag_concat => {
            var best = RequiredByteInfo{};
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                const candidate = requiredBytesOf(parsed, child);
                if (candidate.valid and
                    (!best.valid or candidate.bytes.count() < best.bytes.count()))
                {
                    best = candidate;
                }
            }
            return best;
        },
        ast.tag_alternation => {
            const branches = parsed.children[node.p0..][0..node.p1];
            if (branches.len == 0) return .{};
            var required = requiredBytesOf(parsed, branches[0]);
            if (!required.valid) return .{};
            for (branches[1..]) |branch| {
                const next = requiredBytesOf(parsed, branch);
                if (!next.valid) return .{};
                required.bytes.unionWith(next.bytes);
            }
            return required;
        },
        ast.tag_repeat => {
            if (node.p1 == 0) return .{};
            if (ast.repeatMax(node)) |maximum| {
                if (maximum == 0) return .{};
            }
            return requiredBytesOf(parsed, node.p0);
        },
        else => return .{},
    }
}

fn classAcceptsByte(parsed: *const ast.Parsed, node: ast.Node, byte: u8) bool {
    var hit = false;
    for (parsed.ranges[node.p0..][0..node.p1]) |range| {
        if (unicode.isEncodedProperty(range.lo)) {
            if (unicode.encodedPropertyMatches(byte, range.lo, false)) {
                hit = true;
                break;
            }
        } else if (byte >= range.lo and byte <= range.hi) {
            hit = true;
            break;
        }
    }
    if (!hit and (node.flags & ast.flag_icase) != 0 and
        byte < 0x80 and std.ascii.isAlphabetic(byte))
    {
        const swapped: u8 = if (std.ascii.isLower(byte))
            std.ascii.toUpper(byte)
        else
            std.ascii.toLower(byte);
        for (parsed.ranges[node.p0..][0..node.p1]) |range| {
            if (unicode.isEncodedProperty(range.lo)) {
                if (unicode.encodedPropertyMatches(swapped, range.lo, true)) {
                    hit = true;
                    break;
                }
            } else if (swapped >= range.lo and swapped <= range.hi) {
                hit = true;
                break;
            }
        }
    }
    return if ((node.flags & ast.flag_negated) != 0) !hit else hit;
}

fn addWidth(a: Width, b: Width) Error!Width {
    const min = std.math.add(usize, a.min, b.min) catch return error.PatternTooComplex;
    const max: ?usize = if (a.max != null and b.max != null)
        std.math.add(usize, a.max.?, b.max.?) catch return error.PatternTooComplex
    else
        null;
    return .{ .min = min, .max = max };
}

fn mulWidth(w: Width, count: u32) Error!Width {
    const n: usize = count;
    const min = std.math.mul(usize, w.min, n) catch return error.PatternTooComplex;
    const max: ?usize = if (w.max) |m|
        std.math.mul(usize, m, n) catch return error.PatternTooComplex
    else
        null;
    return .{ .min = min, .max = max };
}

fn widthOf(parsed: *const ast.Parsed, index: u32) Error!Width {
    const node = parsed.nodes[index];
    switch (node.tag) {
        ast.tag_empty, ast.tag_anchor, ast.tag_look => return .{ .min = 0, .max = 0 },
        ast.tag_literal, ast.tag_class, ast.tag_any, ast.tag_any_byte, ast.tag_grapheme => return .{ .min = 1, .max = 1 },
        ast.tag_backref => return .{ .min = 0, .max = null },
        ast.tag_group, ast.tag_atomic => return widthOf(parsed, node.p0),
        ast.tag_concat => {
            var result: Width = .{ .min = 0, .max = 0 };
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                result = try addWidth(result, try widthOf(parsed, child));
            }
            return result;
        },
        ast.tag_alternation => {
            var min: usize = std.math.maxInt(usize);
            var max: ?usize = 0;
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                const w = try widthOf(parsed, child);
                min = @min(min, w.min);
                if (w.max == null) {
                    max = null;
                } else if (max != null) {
                    max = @max(max.?, w.max.?);
                }
            }
            return .{ .min = min, .max = max };
        },
        ast.tag_repeat => {
            const child = try widthOf(parsed, node.p0);
            if (ast.repeatMax(node)) |maximum| {
                if (maximum == 0) return .{ .min = 0, .max = 0 };
                const base = try mulWidth(child, maximum);
                if (node.p1 == maximum) return base;
                const mandatory = try mulWidth(child, node.p1);
                return .{
                    .min = mandatory.min,
                    .max = if (base.max != null and child.min == 0) null else base.max,
                };
            }
            const mandatory = try mulWidth(child, node.p1);
            return .{
                .min = mandatory.min,
                .max = if (child.max != null and child.max.? == 0) 0 else null,
            };
        },
        else => return .{ .min = 0, .max = null },
    }
}

fn fixedWidth(parsed: *const ast.Parsed, index: u32) Error!?usize {
    const node = parsed.nodes[index];
    switch (node.tag) {
        ast.tag_empty, ast.tag_anchor, ast.tag_look => return 0,
        ast.tag_literal, ast.tag_class, ast.tag_any, ast.tag_any_byte, ast.tag_grapheme => return 1,
        ast.tag_backref => return null,
        ast.tag_group, ast.tag_atomic => return fixedWidth(parsed, node.p0),
        ast.tag_concat => {
            var total: usize = 0;
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                const w = (try fixedWidth(parsed, child)) orelse return null;
                total = std.math.add(usize, total, w) catch return error.PatternTooComplex;
            }
            return total;
        },
        ast.tag_alternation => {
            var first: ?usize = null;
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                const w = (try fixedWidth(parsed, child)) orelse return null;
                if (first) |f| {
                    if (f != w) return null;
                } else {
                    first = w;
                }
            }
            return first orelse 0;
        },
        ast.tag_repeat => {
            const max = ast.repeatMax(node);
            if (max == null) {
                if (node.p1 == 0) return 0;
                return null;
            }
            if (max.? == 0) return 0;
            if (node.p1 != max.?) return null;
            const w = (try fixedWidth(parsed, node.p0)) orelse return null;
            return std.math.mul(usize, w, max.?) catch error.PatternTooComplex;
        },
        else => return null,
    }
}

fn nestingDepth(parsed: *const ast.Parsed, index: u32) u16 {
    const node = parsed.nodes[index];
    const child_depth = switch (node.tag) {
        ast.tag_empty, ast.tag_literal, ast.tag_class, ast.tag_any, ast.tag_any_byte, ast.tag_grapheme, ast.tag_anchor, ast.tag_backref => 0,
        ast.tag_group, ast.tag_atomic => nestingDepth(parsed, node.p0),
        ast.tag_concat, ast.tag_alternation => blk: {
            var depth: u16 = 0;
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                depth = @max(depth, nestingDepth(parsed, child));
            }
            break :blk depth;
        },
        ast.tag_repeat => nestingDepth(parsed, node.p0),
        ast.tag_look => @as(u16, 1) + nestingDepth(parsed, node.p0),
        else => 0,
    };
    return child_depth;
}

const PrefixBuilder = struct {
    allocator: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,
    icase: bool = false,
    stopped: bool = false,

    fn add(self: *PrefixBuilder, byte: u8, icase: bool) Error!void {
        if (self.stopped) return;
        if (self.bytes.items.len >= 64) {
            self.stopped = true;
            return;
        }
        if (self.bytes.items.len == 0) {
            self.icase = icase;
        } else if (self.icase != icase) {
            self.stopped = true;
            return;
        }
        try self.bytes.append(self.allocator, byte);
    }

    fn deinit(self: *PrefixBuilder) void {
        self.bytes.deinit(self.allocator);
    }
};

fn collectPrefix(
    parsed: *const ast.Parsed,
    index: u32,
    builder: *PrefixBuilder,
) Error!bool {
    if (builder.stopped) return false;
    const node = parsed.nodes[index];
    switch (node.tag) {
        ast.tag_empty, ast.tag_anchor, ast.tag_look => return true,
        ast.tag_literal => {
            try builder.add(@intCast(node.p0), (node.flags & ast.flag_icase) != 0);
            return !builder.stopped;
        },
        ast.tag_class => {
            const ranges = parsed.ranges[node.p0..][0..node.p1];
            if ((node.flags & ast.flag_negated) == 0 and
                ranges.len == 1 and ranges[0].lo == ranges[0].hi)
            {
                if (ranges[0].lo > 0xFF) {
                    builder.stopped = true;
                    return false;
                }
                try builder.add(@intCast(ranges[0].lo), (node.flags & ast.flag_icase) != 0);
                return !builder.stopped;
            }
            builder.stopped = true;
            return false;
        },
        ast.tag_any, ast.tag_backref => {
            builder.stopped = true;
            return false;
        },
        ast.tag_group, ast.tag_atomic => return collectPrefix(parsed, node.p0, builder),
        ast.tag_concat => {
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                if (!try collectPrefix(parsed, child, builder)) return false;
            }
            return true;
        },
        ast.tag_alternation => {
            var common_storage: ?[]u8 = null;
            defer if (common_storage) |bytes| builder.allocator.free(bytes);
            var common_len: usize = 0;
            var common_icase = false;
            var first = true;
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                var branch = PrefixBuilder{ .allocator = builder.allocator };
                defer branch.deinit();
                _ = try collectPrefix(parsed, child, &branch);
                if (first) {
                    common_storage = try builder.allocator.dupe(u8, branch.bytes.items);
                    common_len = branch.bytes.items.len;
                    common_icase = branch.icase;
                    first = false;
                } else {
                    const limit = @min(common_len, branch.bytes.items.len);
                    var i: usize = 0;
                    while (i < limit and common_storage.?[i] == branch.bytes.items[i]) : (i += 1) {}
                    common_len = i;
                    if (common_icase != branch.icase) common_len = 0;
                }
                if (common_len == 0) break;
            }
            if (common_storage) |bytes| {
                for (bytes[0..common_len]) |byte| try builder.add(byte, common_icase);
            }
            builder.stopped = true;
            return false;
        },
        ast.tag_repeat => {
            const max = ast.repeatMax(node);
            if (max != null and max.? == 0) return true;
            if (node.p1 == 0) {
                if (ast.isZeroWidth(parsed, node.p0)) return true;
                builder.stopped = true;
                return false;
            }
            const complete = try collectPrefix(parsed, node.p0, builder);
            if (!complete) return false;
            if (node.p1 == 1 and max != null and max.? == 1) return true;
            builder.stopped = true;
            return false;
        },
        else => {
            builder.stopped = true;
            return false;
        },
    }
}

fn anchoredAtStart(parsed: *const ast.Parsed, index: u32) bool {
    const node = parsed.nodes[index];
    switch (node.tag) {
        ast.tag_anchor => return @as(ast.Anchor, @fromBackingInt(@intCast(node.p0))) == .begin_text,
        ast.tag_group, ast.tag_atomic => return anchoredAtStart(parsed, node.p0),
        ast.tag_concat => {
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                if (anchoredAtStart(parsed, child)) return true;
                if (!ast.isZeroWidth(parsed, child)) return false;
            }
            return false;
        },
        ast.tag_alternation => {
            if (node.p1 == 0) return false;
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                if (!anchoredAtStart(parsed, child)) return false;
            }
            return true;
        },
        ast.tag_repeat => {
            if (node.p1 == 0) return false;
            return anchoredAtStart(parsed, node.p0);
        },
        else => return false,
    }
}

fn literalOnly(parsed: *const ast.Parsed, index: u32) bool {
    const node = parsed.nodes[index];
    switch (node.tag) {
        ast.tag_empty, ast.tag_literal => return true,
        ast.tag_group => return node.p1 == 0 and literalOnly(parsed, node.p0),
        ast.tag_concat => {
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                if (!literalOnly(parsed, child)) return false;
            }
            return true;
        },
        ast.tag_repeat => {
            const max = ast.repeatMax(node);
            return node.p1 == 1 and max != null and max.? == 1 and literalOnly(parsed, node.p0);
        },
        else => return false,
    }
}

fn needsBacktrack(parsed: *const ast.Parsed, index: u32) bool {
    const node = parsed.nodes[index];
    return switch (node.tag) {
        ast.tag_backref, ast.tag_atomic => true,
        ast.tag_verb, ast.tag_call, ast.tag_cond => true,
        ast.tag_look => (node.flags & ast.flag_nonatomic) != 0 or needsBacktrack(parsed, node.p0),
        ast.tag_repeat => blk: {
            if ((node.flags & ast.flag_possessive) != 0) break :blk true;
            // An unbounded repeat whose body can match empty needs PCRE's
            // "final empty iteration wins the captures" semantics, which the
            // Pike VM's per-PC state deduplication cannot reproduce.
            if (ast.repeatMax(node) == null) {
                const width = widthOf(parsed, node.p0) catch break :blk true;
                if (width.min == 0) break :blk true;
            }
            break :blk needsBacktrack(parsed, node.p0);
        },
        ast.tag_group => needsBacktrack(parsed, node.p0),
        ast.tag_concat, ast.tag_alternation => blk: {
            for (parsed.children[node.p0..][0..node.p1]) |child| {
                if (needsBacktrack(parsed, child)) break :blk true;
            }
            break :blk false;
        },
        else => false,
    };
}
pub fn compile(
    allocator: std.mem.Allocator,
    pattern: []const u8,
    opts: options_mod.Options,
    diag: *Diagnostic,
) Error!program.Program {
    const parsed = parser.parse(allocator, pattern, opts, diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidPattern => return error.InvalidPattern,
        error.PatternTooComplex => return error.PatternTooComplex,
    };

    var compiler = Compiler{
        .allocator = allocator,
        .parsed = parsed,
        .pattern = pattern,
        .opts = opts,
        .diag = diag,
        .budget = if (opts.max_instructions == 0) 1_000_000 else opts.max_instructions,
        .complex = needsBacktrack(&parsed, parsed.root),
    };

    try compiler.buildNames();
    _ = try compiler.emit(.save, 0, 0);
    try compiler.compileNode(parsed.root);
    _ = try compiler.emit(.save, 1, 0);
    _ = try compiler.emit(.match, 0, 0);
    compiler.main_end = compiler.nextPc();
    try compiler.compileSubprograms();

    var result = try compiler.finish();

    const width = widthOf(&parsed, parsed.root) catch |err| switch (err) {
        error.PatternTooComplex => return error.PatternTooComplex,
        else => return err,
    };

    var prefix = PrefixBuilder{ .allocator = allocator };
    defer prefix.deinit();
    if (parsed.utf == 0) {
        _ = try collectPrefix(&parsed, parsed.root, &prefix);
        result.prefix = try allocator.dupe(u8, prefix.bytes.items);
    }

    result.meta.min_width = width.min;
    result.meta.max_width = width.max;
    result.meta.prefix_icase = prefix.icase;
    result.meta.anchored_start = anchoredAtStart(&parsed, parsed.root);
    result.meta.literal_only = literalOnly(&parsed, parsed.root) and parsed.group_count == 0;
    result.meta.look_depth = nestingDepth(&parsed, parsed.root);
    // Byte-set prefilters assume one byte per character, so they only apply
    // in byte mode.
    if (parsed.utf == 0) {
        const required = requiredBytesOf(&parsed, parsed.root);
        if (width.min > 0 and required.valid and required.bytes.count() <= 64) {
            result.meta.required_bytes = required.bytes.words;
            result.meta.required_byte_filter = true;
            if (required.bytes.count() == 1) {
                for (required.bytes.words, 0..) |word, i| {
                    if (word == 0) continue;
                    result.meta.required_byte = @intCast(i * 64 + @ctz(word));
                    result.meta.required_byte_single = true;
                    break;
                }
            }
        }
        const first = firstBytesOf(&parsed, parsed.root);
        if (width.min > 0 and first.bytes.count() > 0 and first.bytes.count() <= 64) {
            result.meta.first_bytes = first.bytes.words;
            result.meta.first_byte_filter = true;
        }
    }
    return result;
}

test "compiler emits a program" {
    var diag = Diagnostic.init();
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const prog = try compile(arena_state.allocator(), "a(b+)c", .{}, &diag);
    try std.testing.expect(prog.meta.group_count == 1);
    try std.testing.expect(prog.insts.len > 4);
    try std.testing.expectEqualStrings("ab", prog.prefix);
}

test "lookbehind width" {
    var diag = Diagnostic.init();
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    try std.testing.expectError(
        error.InvalidPattern,
        compile(arena_state.allocator(), "(?<=a+)b", .{}, &diag),
    );
}
