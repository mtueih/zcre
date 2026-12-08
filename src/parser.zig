//! Recursive-descent parser for the supported PCRE2 pattern syntax.
//!
//! The parser is index-based (see `ast.zig`) so that the whole front end can
//! run in Zig's comptime interpreter.  Inline flags are resolved into node
//! flags while parsing; named captures, forward references and subroutine
//! targets are validated by the compiler.
//!
//! Semantics are anchored to PCRE2 10.49 (the differential-suite oracle).

const std = @import("std");
const ast = @import("ast.zig");
const options_mod = @import("options.zig");
const program_mod = @import("program.zig");
const unicode = @import("unicode.zig");

pub const Error = error{
    OutOfMemory,
    InvalidPattern,
    PatternTooComplex,
};

pub const Diagnostic = struct {
    offset: usize = 0,
    message: []const u8 = "invalid pattern",

    pub fn init() Diagnostic {
        return .{};
    }
};

const max_group_depth = 512;
const max_class_ranges = 4096;
const max_repeat = 10_000_000;

const NameSpan = struct {
    offset: u32,
    len: u32,
};

/// A parsed `(?(condition)` before name resolution, which happens in the
/// compiler once the full name table is known.
const RawCond = struct {
    kind: ast.CondKind,
    group: u32 = 0,
    name: NameSpan = .{ .offset = 0, .len = 0 },
    version: u32 = 0,
    assert_child: u32 = 0,
};

const Parser = struct {
    arena: ast.Arena,
    pattern: []const u8,
    pos: usize = 0,
    group_count: u32 = 0,
    diag: *Diagnostic,
    flags: options_mod.Flags,
    depth: u32 = 0,
    instruction_budget: u32,
    /// Nesting depth of look-around assertions; `\K` is not allowed inside.
    look_depth: u32 = 0,
    newline: options_mod.Newline = .lf,
    bsr_anycrlf: bool = false,
    notempty: bool = false,
    notempty_atstart: bool = false,

    fn peek(self: *const Parser) ?u8 {
        if (self.pos >= self.pattern.len) return null;
        return self.pattern[self.pos];
    }

    fn peekAt(self: *const Parser, offset: usize) ?u8 {
        const p = self.pos + offset;
        if (p >= self.pattern.len) return null;
        return self.pattern[p];
    }

    fn eat(self: *Parser, byte: u8) bool {
        if (self.pos < self.pattern.len and self.pattern[self.pos] == byte) {
            self.pos += 1;
            return true;
        }
        return false;
    }

    fn expect(self: *Parser, byte: u8, message: []const u8) Error!void {
        if (!self.eat(byte)) return self.fail(self.pos, message);
    }

    fn fail(self: *Parser, offset: usize, message: []const u8) Error {
        self.diag.* = .{ .offset = offset, .message = message };
        return error.InvalidPattern;
    }

    fn tooComplex(self: *Parser, offset: usize) Error {
        self.diag.* = .{
            .offset = offset,
            .message = "pattern is too complex (quantifier/program expansion limit exceeded)",
        };
        return error.PatternTooComplex;
    }

    /// Skip spaces and horizontal tabs (allowed inside brace groups such as
    /// `\g{ 2 }` and quantifiers `{2, 4}`).
    fn skipBraceSpace(self: *Parser) void {
        while (self.peek()) |c| {
            if (c != ' ' and c != '\t') break;
            self.pos += 1;
        }
    }

    fn skipIgnored(self: *Parser) void {
        if (!self.flags.extended) return;
        while (self.pos < self.pattern.len) {
            const c = self.pattern[self.pos];
            if (isPatternSpace(c)) {
                self.pos += 1;
            } else if (c == '#') {
                while (self.pos < self.pattern.len) {
                    const nl = newlineLenAt(self.pattern, self.pos, self.newline);
                    if (nl > 0) {
                        self.pos += nl;
                        break;
                    }
                    self.pos += 1;
                }
            } else {
                break;
            }
        }
    }

    fn parseAlternation(self: *Parser, flags: *options_mod.Flags) Error!u32 {
        var branches: std.ArrayList(u32) = .empty;
        defer branches.deinit(self.arena.allocator);
        try branches.append(self.arena.allocator, try self.parseConcat(flags));
        while (true) {
            self.skipIgnored();
            if (!self.eat('|')) break;
            try branches.append(self.arena.allocator, try self.parseConcat(flags));
        }
        if (branches.items.len == 1) return branches.items[0];
        return self.arena.list(ast.tag_alternation, branches.items);
    }

    fn parseConcat(self: *Parser, flags: *options_mod.Flags) Error!u32 {
        var items: std.ArrayList(u32) = .empty;
        defer items.deinit(self.arena.allocator);
        while (true) {
            self.skipIgnored();
            const c = self.peek() orelse break;
            if (c == ')' or c == '|') break;
            try items.append(self.arena.allocator, try self.parseRepeat(flags));
        }
        if (items.items.len == 0) return self.arena.empty();
        if (items.items.len == 1) return items.items[0];
        return self.arena.list(ast.tag_concat, items.items);
    }

    const Quantifier = struct {
        min: u32,
        max: ?u32,
        greedy: bool,
        possessive: bool,
    };

    fn parseRepeat(self: *Parser, flags: *options_mod.Flags) Error!u32 {
        const atom = try self.parseAtom(flags);
        self.skipIgnored();

        var quant: ?Quantifier = try self.parseQuantifier();
        if (quant == null) return atom;

        // Backtracking control verbs cannot be quantified (PCRE2 allows a
        // lazy `(*ACCEPT)`; zcre reports it as unsupported instead).
        if (self.arena.nodes.items[atom].tag == ast.tag_verb) {
            return self.fail(self.pos, "quantifier after a backtracking control verb is not supported");
        }

        if (self.peek() == '?') {
            self.pos += 1;
            quant.?.greedy = !quant.?.greedy;
        } else if (self.peek() == '+') {
            self.pos += 1;
            quant.?.possessive = true;
            // Possessive quantifiers are always greedy; PCRE2 ignores the
            // ungreedy flag for them.
            quant.?.greedy = true;
        }

        const after = self.pos;
        const next_quant = try self.parseQuantifier();
        if (next_quant != null) {
            return self.fail(after, "nested quantifier");
        }

        const q = quant.?;
        if (q.min > max_repeat or (q.max != null and q.max.? > max_repeat)) {
            return self.tooComplex(after);
        }
        if (q.max != null and q.min > q.max.?) {
            return self.fail(after, "quantifier minimum is greater than maximum");
        }

        const expanded: u64 = if (q.max) |maximum| @as(u64, maximum) else @as(u64, q.min) + 1;
        if (expanded > self.instruction_budget) return self.tooComplex(after);
        self.instruction_budget -= @intCast(@min(expanded, self.instruction_budget));

        var node_flags: u8 = 0;
        if (q.greedy) node_flags |= ast.flag_greedy;
        if (q.possessive) node_flags |= ast.flag_possessive;
        const index = try self.arena.newNode(ast.tag_repeat, node_flags);
        const node = &self.arena.nodes.items[index];
        node.p0 = atom;
        node.p1 = q.min;
        node.p2 = if (q.max) |maximum| maximum + 1 else ast.unbounded;
        return index;
    }

    fn parseQuantifier(self: *Parser) Error!?Quantifier {
        const start = self.pos;
        const c = self.peek() orelse return null;
        switch (c) {
            '*' => {
                self.pos += 1;
                return .{ .min = 0, .max = null, .greedy = !self.flags.ungreedy, .possessive = false };
            },
            '+' => {
                self.pos += 1;
                return .{ .min = 1, .max = null, .greedy = !self.flags.ungreedy, .possessive = false };
            },
            '?' => {
                self.pos += 1;
                return .{ .min = 0, .max = 1, .greedy = !self.flags.ungreedy, .possessive = false };
            },
            '{' => {
                self.pos += 1;
                self.skipBraceSpace();
                const min: ?u32 = self.parseDecimal();
                self.skipBraceSpace();
                if (self.eat('}')) {
                    // {m}
                    if (min == null) {
                        self.pos = start;
                        return null;
                    }
                    return .{ .min = min.?, .max = min.?, .greedy = !self.flags.ungreedy, .possessive = false };
                }
                if (!self.eat(',')) {
                    self.pos = start;
                    return null;
                }
                self.skipBraceSpace();
                const max: ?u32 = self.parseDecimal();
                self.skipBraceSpace();
                if (!self.eat('}')) {
                    self.pos = start;
                    return null;
                }
                // `{,n}` is `{0,n}` (PCRE2 10.43+); `{,}` is not a
                // quantifier because the upper limit must be present.
                if (min == null and max == null) {
                    self.pos = start;
                    return null;
                }
                return .{
                    .min = min orelse 0,
                    .max = max,
                    .greedy = !self.flags.ungreedy,
                    .possessive = false,
                };
            },
            else => return null,
        }
    }

    fn parseDecimal(self: *Parser) ?u32 {
        if (self.peek()) |c| {
            if (!std.ascii.isDigit(c)) return null;
        } else return null;
        var value: u64 = 0;
        while (self.peek()) |c| {
            if (!std.ascii.isDigit(c)) break;
            self.pos += 1;
            value = value * 10 + (c - '0');
            if (value > max_repeat * 10) {
                while (self.peek()) |d| {
                    if (!std.ascii.isDigit(d)) break;
                    self.pos += 1;
                }
                return max_repeat * 10;
            }
        }
        return @intCast(value);
    }

    fn parseAtom(self: *Parser, flags: *options_mod.Flags) Error!u32 {
        self.skipIgnored();
        const start = self.pos;
        const c = self.peek() orelse return self.arena.empty();
        switch (c) {
            '(' => return self.parseGroup(flags),
            '[' => return self.parseClass(flags.*),
            '.' => {
                self.pos += 1;
                return self.arena.newNode(
                    ast.tag_any,
                    if (flags.dotall) ast.flag_dotall else 0,
                );
            },
            '^' => {
                self.pos += 1;
                return self.anchorNode(if (flags.multiline) .begin_line else .begin_text);
            },
            '$' => {
                self.pos += 1;
                return self.anchorNode(if (flags.multiline) .end_line else .end_text_optional);
            },
            '\\' => return self.parseEscape(flags.*),
            '*', '+', '?' => return self.fail(start, "nothing to repeat"),
            else => {
                if (flags.utf and c >= 0x80) {
                    const decoded = program_mod.decodeAt(self.pattern, self.pos, true) orelse
                        return self.fail(self.pos, "invalid UTF-8 sequence in pattern");
                    self.pos += decoded.len;
                    return self.arena.literal(decoded.cp, flags.case_insensitive);
                }
                self.pos += 1;
                return self.arena.literal(c, flags.case_insensitive);
            },
        }
    }

    fn anchorNode(self: *Parser, anchor: ast.Anchor) !u32 {
        const index = try self.arena.newNode(ast.tag_anchor, 0);
        self.arena.nodes.items[index].p0 = @intFromEnum(anchor);
        return index;
    }

    fn groupNode(self: *Parser, child: u32, capture: u32) !u32 {
        const index = try self.arena.newNode(ast.tag_group, 0);
        self.arena.nodes.items[index].p0 = child;
        self.arena.nodes.items[index].p1 = capture;
        while (self.arena.group_bodies.items.len < capture) {
            try self.arena.group_bodies.append(self.arena.allocator, 0);
        }
        // With branch-reset groups the first occurrence of a number is the
        // subroutine-call target.
        if (self.arena.group_bodies.items[capture - 1] == 0) {
            self.arena.group_bodies.items[capture - 1] = child;
        }
        return index;
    }

    fn lookNode(self: *Parser, child: u32, ahead: bool, positive: bool, offset: usize, nonatomic: bool) !u32 {
        var node_flags: u8 = 0;
        if (ahead) node_flags |= ast.flag_ahead;
        if (positive) node_flags |= ast.flag_positive;
        if (nonatomic) node_flags |= ast.flag_nonatomic;
        const index = try self.arena.newNode(ast.tag_look, node_flags);
        self.arena.nodes.items[index].p0 = child;
        self.arena.nodes.items[index].p1 = @intCast(offset);
        return index;
    }

    fn verbNode(self: *Parser, verb: ast.Verb, name: NameSpan, offset: usize) !u32 {
        const index = try self.arena.newNode(ast.tag_verb, 0);
        const node = &self.arena.nodes.items[index];
        node.p0 = @intFromEnum(verb);
        node.p1 = name.offset;
        node.p2 = name.len;
        node.p3 = @intCast(offset);
        return index;
    }

    fn callNode(self: *Parser, group: u32, name: NameSpan, offset: usize) !u32 {
        const index = try self.arena.newNode(ast.tag_call, 0);
        const node = &self.arena.nodes.items[index];
        node.p0 = group;
        node.p1 = name.offset;
        node.p2 = name.len;
        node.p3 = @intCast(offset);
        return index;
    }

    fn kresetNode(self: *Parser, offset: usize) !u32 {
        const index = try self.arena.newNode(ast.tag_kreset, 0);
        self.arena.nodes.items[index].p3 = @intCast(offset);
        return index;
    }

    fn namedBackref(self: *Parser, name: NameSpan, icase: bool, offset: usize) !u32 {
        const index = try self.arena.newNode(
            ast.tag_backref,
            if (icase) ast.flag_icase else 0,
        );
        const node = &self.arena.nodes.items[index];
        node.p1 = name.offset;
        node.p2 = name.len;
        node.p3 = @intCast(offset);
        return index;
    }

    fn nextGroupIndex(self: *Parser) u32 {
        self.group_count += 1;
        return self.group_count;
    }

    fn addName(self: *Parser, name: NameSpan, group: u32, offset: usize) Error!void {
        const candidate = self.pattern[name.offset..][0..name.len];
        for (self.arena.names.items) |existing| {
            const existing_text = self.pattern[existing.offset..][0..existing.len];
            const same_name = std.mem.eql(u8, existing_text, candidate);
            if (existing.group == group) {
                // Same group number: the same name is fine (branch reset),
                // a different name for the same number is always an error.
                if (!same_name) {
                    return self.fail(offset, "different names for the same capture group number");
                }
            } else if (same_name and !self.flags.dup_names) {
                return self.fail(offset, "duplicate capture group name");
            }
        }
        try self.arena.names.append(self.arena.allocator, .{
            .offset = name.offset,
            .len = name.len,
            .group = group,
        });
    }

    fn parseNameUntil(self: *Parser, terminator: u8, message: []const u8) Error!NameSpan {
        const start = self.pos;
        while (self.peek()) |c| {
            if (c == terminator) {
                if (self.pos == start) return self.fail(start, "empty group name");
                const name = self.pattern[start..self.pos];
                if (!isValidGroupName(name)) {
                    return self.fail(start, "invalid capture group name");
                }
                const span = NameSpan{
                    .offset = @intCast(start),
                    .len = @intCast(name.len),
                };
                self.pos += 1;
                return span;
            }
            self.pos += 1;
        }
        return self.fail(start, message);
    }

    // ------------------------------------------------------------------
    // Groups
    // ------------------------------------------------------------------

    fn parseGroup(self: *Parser, flags: *options_mod.Flags) Error!u32 {
        const group_start = self.pos;
        self.pos += 1;
        if (self.depth >= max_group_depth) {
            return self.fail(group_start, "groups are nested too deeply");
        }
        self.depth += 1;
        defer self.depth -= 1;

        // `(*VERB)`, `(*pla:...)` and friends have no `?` after the
        // opening parenthesis.
        if (self.peek() == '*') {
            self.pos += 1;
            return self.parseStarGroup(flags, group_start, group_start + 1);
        }

        if (!self.eat('?')) {
            if (flags.no_auto_capture) {
                var local_flags = flags.*;
                const child = try self.parseAlternation(&local_flags);
                self.skipIgnored();
                try self.expect(')', "unclosed group");
                return child;
            }
            const index = self.nextGroupIndex();
            var local_flags = flags.*;
            const child = try self.parseAlternation(&local_flags);
            self.skipIgnored();
            try self.expect(')', "unclosed group");
            return self.groupNode(child, index);
        }

        const kind_pos = self.pos;
        const c = self.peek() orelse return self.fail(group_start, "unclosed group");
        switch (c) {
            ':' => {
                self.pos += 1;
                var local_flags = flags.*;
                const child = try self.parseAlternation(&local_flags);
                self.skipIgnored();
                try self.expect(')', "unclosed non-capturing group");
                return child;
            },
            '=', '!' => {
                self.pos += 1;
                return self.parseLookBody(flags, true, c == '=', false, group_start);
            },
            '*' => {
                // `(?*...)` is the non-atomic look-ahead shorthand; the
                // body follows directly (no colon).
                self.pos += 1;
                return self.parseLookBody(flags, true, true, true, kind_pos);
            },
            '(' => {
                self.pos += 1;
                return self.parseConditional(flags, group_start, kind_pos);
            },
            '>' => {
                self.pos += 1;
                var local_flags = flags.*;
                const child = try self.parseAlternation(&local_flags);
                self.skipIgnored();
                try self.expect(')', "unclosed atomic group");
                const index = try self.arena.newNode(ast.tag_atomic, 0);
                self.arena.nodes.items[index].p0 = child;
                return index;
            },
            '#' => {
                self.pos += 1;
                while (self.pos < self.pattern.len and self.pattern[self.pos] != ')') {
                    self.pos += 1;
                }
                try self.expect(')', "unclosed comment group");
                return self.arena.empty();
            },
            '\'' => {
                self.pos += 1;
                const name = try self.parseNameUntil('\'', "unterminated group name");
                const index = self.nextGroupIndex();
                try self.addName(name, index, group_start);
                var local_flags = flags.*;
                const child = try self.parseAlternation(&local_flags);
                self.skipIgnored();
                try self.expect(')', "unclosed named group");
                return self.groupNode(child, index);
            },
            '<' => {
                self.pos += 1;
                if (self.eat('=')) {
                    return self.parseLookBody(flags, false, true, false, group_start);
                }
                if (self.eat('!')) {
                    return self.parseLookBody(flags, false, false, false, group_start);
                }
                if (self.eat('*')) {
                    // Non-atomic look-behind `(?*<=...)`: allows backtracking
                    // into the body.  PCRE2 10.40+.
                    return self.parseLookBody(flags, false, true, false, group_start);
                }
                const name = try self.parseNameUntil('>', "unterminated group name");
                const index = self.nextGroupIndex();
                try self.addName(name, index, group_start);
                var local_flags = flags.*;
                const child = try self.parseAlternation(&local_flags);
                self.skipIgnored();
                try self.expect(')', "unclosed named group");
                return self.groupNode(child, index);
            },
            'P' => {
                self.pos += 1;
                if (self.eat('<')) {
                    const name = try self.parseNameUntil('>', "unterminated group name");
                    const index = self.nextGroupIndex();
                    try self.addName(name, index, group_start);
                    var local_flags = flags.*;
                    const child = try self.parseAlternation(&local_flags);
                    self.skipIgnored();
                    try self.expect(')', "unclosed named group");
                    return self.groupNode(child, index);
                }
                if (self.eat('=')) {
                    const name = try self.parseNameUntil(')', "unclosed named back-reference");
                    return self.namedBackref(name, flags.case_insensitive, group_start);
                }
                if (self.eat('>')) {
                    const name = try self.parseNameUntil(')', "unclosed subroutine call");
                    return self.callNode(0, name, group_start);
                }
                return self.fail(kind_pos, "unsupported (?P...) construct");
            },
            '|' => {
                self.pos += 1;
                return self.parseBranchReset(flags, group_start);
            },
            'R' => {
                self.pos += 1;
                try self.expect(')', "unclosed recursion");
                return self.callNode(0, .{ .offset = 0, .len = 0 }, group_start);
            },
            '0'...'9', '+', '-' => {
                // `(?1)`, `(?+2)`, `(?-1)` are subroutine calls; `(?-...)`
                // and `(?+...)` followed by a non-digit start an inline
                // flag group (`(?-i)`, `(?+i)`).
                const next = self.peekAt(1) orelse 0;
                if ((c == '-' or c == '+') and !std.ascii.isDigit(next)) {
                    return self.parseFlagGroup(flags, kind_pos);
                }
                const group = try self.parseCallNumber(group_start);
                try self.expect(')', "unclosed subroutine call");
                return self.callNode(group, .{ .offset = 0, .len = 0 }, group_start);
            },
            '&' => {
                self.pos += 1;
                const name = try self.parseNameUntil(')', "unclosed subroutine call");
                return self.callNode(0, name, group_start);
            },
            'i', 'm', 's', 'x', 'n', 'J', 'U', 'r', 'a', '^' => {
                return self.parseFlagGroup(flags, kind_pos);
            },
            'C' => {
                self.pos += 1;
                // `(?C)` — no-arg callout at this position.
                if (self.eat(')')) {
                    return self.calloutNode(0, .{ .offset = 0, .len = 0 }, group_start);
                }
                // `(?C123)` — callout with numeric user data.
                var num: u32 = 0;
                var has_num = false;
                while (self.peek()) |ch| {
                    if (std.ascii.isDigit(ch)) {
                        num = num * 10 + (ch - '0');
                        has_num = true;
                        self.pos += 1;
                        continue;
                    }
                    break;
                }
                if (has_num) {
                    try self.expect(')', "unclosed callout");
                    return self.calloutNode(num, .{ .offset = 0, .len = 0 }, group_start);
                }
                // `(?C"name")` — callout with a name string.
                if (self.eat('"')) {
                    var len: u32 = 0;
                    const begin = self.pos;
                    while (self.peek()) |ch| {
                        if (ch == '"') break;
                        self.pos += 1;
                        len += 1;
                    }
                    if (self.peek() != '"') {
                        return self.fail(begin, "unterminated callout name");
                    }
                    self.pos += 1; // consume closing "
                    try self.expect(')', "unclosed callout");
                    return self.calloutNode(0, .{ .offset = @intCast(begin), .len = len }, group_start);
                }
                return self.fail(kind_pos, "invalid callout syntax");
            },
            else => return self.fail(kind_pos, "unsupported group construct"),
        }
    }

    /// `(?C)` / `(?C123)` / `(?C"name")`: a zero-width callout.  The
    /// callout number or name is recorded for the runtime callback; in
    /// comptime mode the callout is a no-op (functions cannot be called
    /// at comptime).
    fn calloutNode(self: *Parser, num: u32, name: NameSpan, offset: usize) Error!u32 {
        _ = offset;
        const index = try self.arena.newNode(ast.tag_callout, 0);
        const node = &self.arena.nodes.items[index];
        node.p0 = num;
        node.p1 = name.offset;
        node.p2 = name.len;
        return index;
    }

    /// The body of a look-around assertion.  `\K` is not allowed inside.
    fn parseLookBody(
        self: *Parser,
        flags: *options_mod.Flags,
        ahead: bool,
        positive: bool,
        nonatomic: bool,
        offset: usize,
    ) Error!u32 {
        if (nonatomic and (!ahead or !positive)) {
            return self.fail(offset, "non-atomic assertions must be positive look-aheads");
        }
        self.look_depth += 1;
        defer self.look_depth -= 1;
        var local_flags = flags.*;
        const child = try self.parseAlternation(&local_flags);
        self.skipIgnored();
        try self.expect(')', "unclosed look-around assertion");
        return self.lookNode(child, ahead, positive, offset, nonatomic);
    }

    /// `(*` group introductions: alphabetic assertions, atomic groups and
    /// backtracking control verbs.
    fn parseStarGroup(self: *Parser, flags: *options_mod.Flags, group_start: usize, kind_pos: usize) Error!u32 {
        const name_start = self.pos;
        var name_end = self.pos;
        while (name_end < self.pattern.len and
            (std.ascii.isAlphabetic(self.pattern[name_end]) or self.pattern[name_end] == '_'))
        {
            name_end += 1;
        }
        const word = self.pattern[name_start..name_end];
        self.pos = name_end;

        // Alphabetic assertion / atomic group synonyms.
        if (std.ascii.eqlIgnoreCase(word, "pla") or
            std.ascii.eqlIgnoreCase(word, "positive_lookahead"))
        {
            try self.expect(':', "expected ':' after (*pla");
            return self.parseLookBody(flags, true, true, false, group_start);
        }
        if (std.ascii.eqlIgnoreCase(word, "nla") or
            std.ascii.eqlIgnoreCase(word, "negative_lookahead"))
        {
            try self.expect(':', "expected ':' after (*nla");
            return self.parseLookBody(flags, true, false, false, group_start);
        }
        if (std.ascii.eqlIgnoreCase(word, "plb") or
            std.ascii.eqlIgnoreCase(word, "positive_lookbehind"))
        {
            try self.expect(':', "expected ':' after (*plb");
            return self.parseLookBody(flags, false, true, false, group_start);
        }
        if (std.ascii.eqlIgnoreCase(word, "nlb") or
            std.ascii.eqlIgnoreCase(word, "negative_lookbehind"))
        {
            try self.expect(':', "expected ':' after (*nlb");
            return self.parseLookBody(flags, false, false, false, group_start);
        }
        if (std.ascii.eqlIgnoreCase(word, "atomic")) {
            try self.expect(':', "expected ':' after (*atomic");
            var local_flags = flags.*;
            const child = try self.parseAlternation(&local_flags);
            self.skipIgnored();
            try self.expect(')', "unclosed atomic group");
            const index = try self.arena.newNode(ast.tag_atomic, 0);
            self.arena.nodes.items[index].p0 = child;
            return index;
        }
        if (std.ascii.eqlIgnoreCase(word, "napla") or
            std.ascii.eqlIgnoreCase(word, "non_atomic_positive_lookahead"))
        {
            try self.expect(':', "expected ':' after (*napla");
            return self.parseLookBody(flags, true, true, true, group_start);
        }
        if (std.ascii.eqlIgnoreCase(word, "naplb") or
            std.ascii.eqlIgnoreCase(word, "non_atomic_positive_lookbehind"))
        {
            try self.expect(':', "expected ':' after (*naplb");
            return self.parseLookBody(flags, false, true, false, group_start);
        }

        // Backtracking control verbs.
        const verb: ?ast.Verb = if (std.ascii.eqlIgnoreCase(word, "accept"))
            .accept
        else if (std.ascii.eqlIgnoreCase(word, "fail"))
            .fail
        else if (std.ascii.eqlIgnoreCase(word, "f"))
            .fail
        else if (std.ascii.eqlIgnoreCase(word, "commit"))
            .commit
        else if (std.ascii.eqlIgnoreCase(word, "prune"))
            .prune
        else if (std.ascii.eqlIgnoreCase(word, "skip"))
            .skip
        else if (std.ascii.eqlIgnoreCase(word, "then"))
            .then
        else if (std.ascii.eqlIgnoreCase(word, "mark"))
            .mark
        else
            null;
        if (verb == null and word.len == 0) {
            // `(*:NAME)` is the shorthand for `(*MARK:NAME)`.
            if (self.eat(':')) {
                const name = try self.parseVerbName();
                return self.verbNode(.mark, name, group_start);
            }
        }
        if (verb) |v| {
            var name = NameSpan{ .offset = 0, .len = 0 };
            if (self.eat(':')) {
                name = try self.parseVerbName();
            } else {
                try self.expect(')', "unclosed backtracking verb");
            }
            if (v == .mark and name.len == 0) {
                return self.fail(kind_pos, "(*MARK) requires a name");
            }
            return self.verbNode(v, name, group_start);
        }
        return self.fail(name_start, "unsupported (*...) construct");
    }

    /// A verb name runs to the closing parenthesis (PCRE2's default,
    /// Perl-compatible name rules).  The closing parenthesis is consumed.
    fn parseVerbName(self: *Parser) Error!NameSpan {
        const begin = self.pos;
        while (self.peek()) |c| {
            if (c == ')') break;
            self.pos += 1;
        }
        const name = NameSpan{ .offset = @intCast(begin), .len = @intCast(self.pos - begin) };
        try self.expect(')', "unclosed backtracking verb");
        return name;
    }

    /// `(?|...)`: each branch restarts capture numbering.  Inline flags
    /// carry across branches like an ordinary alternation.
    fn parseBranchReset(self: *Parser, flags: *options_mod.Flags, group_start: usize) Error!u32 {
        _ = group_start;
        const base = self.group_count;
        var branches: std.ArrayList(u32) = .empty;
        defer branches.deinit(self.arena.allocator);
        var max_used: u32 = 0;
        var branch_flags = flags.*;

        while (true) {
            self.group_count = base;
            const branch = try self.parseConcat(&branch_flags);
            try branches.append(self.arena.allocator, branch);
            max_used = @max(max_used, self.group_count - base);
            self.skipIgnored();
            if (!self.eat('|')) break;
        }
        self.skipIgnored();
        try self.expect(')', "unclosed branch-reset group");
        flags.* = branch_flags;
        self.group_count = base + max_used;
        return self.arena.list(ast.tag_alternation, branches.items);
    }

    /// Relative subroutine call / condition numbers resolve against the
    /// groups opened so far (`(?-1)` is the most recently opened group,
    /// `(?+1)` the next group to be opened).
    fn parseCallNumber(self: *Parser, start: usize) Error!u32 {
        const negative = self.eat('-');
        _ = self.eat('+');
        const n = self.parseDecimal() orelse
            return self.fail(start, "missing group number in subroutine call");
        if (negative) {
            if (n == 0 or n > self.group_count) {
                return self.fail(start, "relative subroutine call is out of range");
            }
            return self.group_count - n + 1;
        }
        return n;
    }

    /// `(?(condition)yes|no)`.
    fn parseConditional(self: *Parser, flags: *options_mod.Flags, group_start: usize, kind_pos: usize) Error!u32 {
        _ = group_start;
        var raw = RawCond{ .kind = .define };
        const c = self.peek() orelse return self.fail(kind_pos, "unclosed conditional group");
        switch (c) {
            '<', '\'' => {
                const terminator: u8 = if (c == '<') '>' else '\'';
                self.pos += 1;
                raw = .{ .kind = .name, .name = try self.parseCondName(terminator, kind_pos) };
                try self.expect(')', "unclosed condition");
            },
            '?' => {
                // An assertion forms the condition; the assertion itself is
                // written as (?=...), (?!...), (?<=...) or (?<!...).
                self.pos += 1;
                const a = self.peek() orelse return self.fail(kind_pos, "unclosed condition");
                var ahead = true;
                var positive = true;
                switch (a) {
                    '=' => {
                        self.pos += 1;
                    },
                    '!' => {
                        self.pos += 1;
                        positive = false;
                    },
                    '<' => {
                        self.pos += 1;
                        ahead = false;
                        const b = self.peek() orelse return self.fail(kind_pos, "unclosed condition");
                        if (b == '=') {
                            self.pos += 1;
                        } else if (b == '!') {
                            self.pos += 1;
                            positive = false;
                        } else {
                            return self.fail(kind_pos, "invalid assertion condition");
                        }
                    },
                    else => return self.fail(kind_pos, "invalid assertion condition"),
                }
                const child = try self.parseLookBody(flags, ahead, positive, false, kind_pos);
                raw = .{ .kind = .assert, .assert_child = child };
            },
            '0'...'9' => {
                const start = self.pos;
                const n = self.parseDecimal() orelse
                    return self.fail(start, "invalid condition");
                try self.expect(')', "unclosed condition");
                raw = .{ .kind = .group, .group = n };
            },
            '+', '-' => {
                const start = self.pos;
                const n = try self.parseCallNumber(start);
                try self.expect(')', "unclosed condition");
                if (n == 0) return self.fail(start, "condition group number 0 is not allowed");
                raw = .{ .kind = .group, .group = n };
            },
            else => {
                // A bare word condition: R, Rn, R&name, DEFINE, VERSION...,
                // or an undelimited group name.
                const begin = self.pos;
                while (self.peek()) |ch| {
                    if (ch == ')') break;
                    self.pos += 1;
                }
                if (self.peek() == null) return self.fail(begin, "unclosed condition");
                const text = self.pattern[begin..self.pos];
                try self.expect(')', "unclosed condition");
                raw = try self.classifyBareCond(begin, text);
            },
        }

        var cond_flags = flags.*;
        const yes = try self.parseConcat(&cond_flags);
        var children: std.ArrayList(u32) = .empty;
        defer children.deinit(self.arena.allocator);
        if (raw.kind == .assert) {
            try children.append(self.arena.allocator, raw.assert_child);
        }
        try children.append(self.arena.allocator, yes);
        self.skipIgnored();
        if (self.eat('|')) {
            if (raw.kind == .define) {
                return self.fail(kind_pos, "a DEFINE condition allows only one alternative");
            }
            const no = try self.parseConcat(&cond_flags);
            try children.append(self.arena.allocator, no);
            self.skipIgnored();
            if (self.peek() == '|') {
                return self.fail(kind_pos, "conditional group has more than two alternatives");
            }
        }
        try self.expect(')', "unclosed conditional group");

        const span = try self.arena.addChildren(children.items);
        const data_index = try self.arena.addCondData(.{
            .offset = raw.name.offset,
            .len = raw.name.len,
            .group = if (raw.kind == .version_eq or raw.kind == .version_ge)
                raw.version
            else
                raw.group,
        });
        const index = try self.arena.newNode(ast.tag_cond, 0);
        const node = &self.arena.nodes.items[index];
        node.p0 = @intFromEnum(raw.kind);
        node.p1 = data_index;
        node.p2 = span.start;
        node.p3 = span.len;
        return index;
    }

    fn parseCondName(self: *Parser, terminator: u8, start: usize) Error!NameSpan {
        const begin = self.pos;
        while (self.peek()) |c| {
            if (c == terminator) break;
            self.pos += 1;
        }
        if (self.peek() == null or self.pos == begin) {
            return self.fail(start, "empty condition name");
        }
        const span = NameSpan{ .offset = @intCast(begin), .len = @intCast(self.pos - begin) };
        self.pos += 1;
        return span;
    }

    fn classifyBareCond(self: *Parser, offset: usize, text: []const u8) Error!RawCond {
        if (std.mem.eql(u8, text, "DEFINE")) return .{ .kind = .define };
        if (std.mem.eql(u8, text, "R")) return .{ .kind = .r_any };
        if (text.len > 0 and text[0] == 'R') {
            if (text.len > 1 and std.ascii.isDigit(text[1])) {
                // (?(Rn)...) — a group named "Rn" takes precedence; the
                // name check happens in the compiler against the full
                // name table.
                const digits = text[1..];
                for (digits) |d| {
                    if (!std.ascii.isDigit(d)) return self.fail(offset, "invalid condition");
                }
                const n = std.fmt.parseInt(u32, digits, 10) catch
                    return self.fail(offset, "condition group number is too large");
                return .{ .kind = .r_group, .group = n, .name = .{ .offset = @intCast(offset), .len = @intCast(text.len) } };
            }
            if (text.len > 1 and text[1] == '&') {
                return .{ .kind = .r_name, .name = .{ .offset = @intCast(offset + 2), .len = @intCast(text.len - 2) } };
            }
        }
        if (std.mem.startsWith(u8, text, "VERSION")) {
            const rest = text["VERSION".len..];
            var eq = false;
            var digits: []const u8 = rest;
            if (std.mem.startsWith(u8, rest, ">=")) {
                digits = rest[2..];
            } else if (std.mem.startsWith(u8, rest, "=")) {
                eq = true;
                digits = rest[1..];
            } else {
                return self.fail(offset, "VERSION condition requires '=' or '>='");
            }
            var major: u32 = 0;
            var minor: u32 = 0;
            var seen_digit = false;
            var after_dot = false;
            for (digits) |d| {
                if (d == '.' and !after_dot) {
                    if (!seen_digit) return self.fail(offset, "invalid version condition");
                    after_dot = true;
                    continue;
                }
                if (!std.ascii.isDigit(d)) return self.fail(offset, "invalid version condition");
                seen_digit = true;
                if (after_dot) {
                    minor = minor * 10 + (d - '0');
                    if (minor > 999) return self.fail(offset, "invalid version condition");
                } else {
                    major = major * 10 + (d - '0');
                    if (major > 999) return self.fail(offset, "invalid version condition");
                }
            }
            if (!seen_digit) return self.fail(offset, "invalid version condition");
            return .{ .kind = if (eq) .version_eq else .version_ge, .version = major * 1000 + minor };
        }
        // Otherwise an undelimited group name.
        if (!isValidGroupName(text)) return self.fail(offset, "invalid condition");
        return .{ .kind = .name, .name = .{ .offset = @intCast(offset), .len = @intCast(text.len) } };
    }

    /// `(?flags)`, `(?flags:...)`, `(?^...)`.
    fn parseFlagGroup(self: *Parser, flags: *options_mod.Flags, kind_pos: usize) Error!u32 {
        var new_flags = flags.*;
        var negate = false;
        var saw_flag = false;
        loop: while (self.peek()) |fc| {
            switch (fc) {
                '^' => {
                    if (saw_flag or negate) return self.fail(self.pos, "'^' must start an inline flag group");
                    // (?^) is equivalent to (?-imnrsx).  The PCRE2-specific
                    // letters (J, U, a...) are not affected.
                    new_flags = .{
                        .case_insensitive = false,
                        .multiline = false,
                        .dotall = false,
                        .extended = false,
                        .extended_more = false,
                        .ungreedy = new_flags.ungreedy,
                        .no_auto_capture = new_flags.no_auto_capture,
                        .dup_names = new_flags.dup_names,
                    };
                    saw_flag = true;
                    self.pos += 1;
                },
                'i', 'm', 's', 'n', 'J', 'U', 'r' => {
                    _ = new_flags.applyLetter(fc, negate);
                    saw_flag = true;
                    self.pos += 1;
                },
                'x' => {
                    self.pos += 1;
                    if (!negate and (self.peek() == 'x')) {
                        self.pos += 1;
                        new_flags.extended = true;
                        new_flags.extended_more = true;
                    } else {
                        _ = new_flags.applyLetter('x', negate);
                    }
                    saw_flag = true;
                },
                'a' => {
                    // ASCII restrictions (aD aS aW aP aT): they take effect
                    // together with UCP mode; recognized and stored here.
                    self.pos += 1;
                    switch (self.peek() orelse 0) {
                        'D', 'S', 'W', 'P', 'T' => self.pos += 1,
                        else => {},
                    }
                    saw_flag = true;
                },
                '-' => {
                    if (negate) return self.fail(self.pos, "duplicate '-' in inline flags");
                    negate = true;
                    saw_flag = true;
                    self.pos += 1;
                },
                ':' => {
                    self.pos += 1;
                    if (!saw_flag) return self.fail(kind_pos, "empty inline flag group");
                    var local_flags = new_flags;
                    const saved = self.flags;
                    self.flags = local_flags;
                    defer self.flags = saved;
                    const child = try self.parseAlternation(&local_flags);
                    self.skipIgnored();
                    try self.expect(')', "unclosed flag group");
                    return child;
                },
                ')' => {
                    self.pos += 1;
                    if (!saw_flag) return self.fail(kind_pos, "empty inline flag group");
                    flags.* = new_flags;
                    return self.arena.empty();
                },
                else => break :loop,
            }
        }
        return self.fail(self.pos, "invalid inline flag");
    }

    // ------------------------------------------------------------------
    // Escapes
    // ------------------------------------------------------------------

    fn parseEscape(self: *Parser, flags: options_mod.Flags) Error!u32 {
        const escape_start = self.pos;
        self.pos += 1;
        const c = self.peek() orelse return self.fail(escape_start, "trailing backslash");
        switch (c) {
            'd', 'D', 'w', 'W', 's', 'S', 'h', 'H', 'v', 'V' => {
                self.pos += 1;
                var ranges: std.ArrayList(ast.Range) = .empty;
                defer ranges.deinit(self.arena.allocator);
                try self.addShorthandClass(&ranges, c);
                return self.classNode(ranges.items, false, flags.case_insensitive);
            },
            'b' => {
                self.pos += 1;
                return self.anchorNode(.word_boundary);
            },
            'B' => {
                self.pos += 1;
                return self.anchorNode(.not_word_boundary);
            },
            'A' => {
                self.pos += 1;
                return self.anchorNode(.begin_text);
            },
            'z' => {
                self.pos += 1;
                return self.anchorNode(.end_text);
            },
            'Z' => {
                self.pos += 1;
                return self.anchorNode(.end_text_optional);
            },
            'G' => {
                self.pos += 1;
                return self.anchorNode(.start_of_match);
            },
            'N' => {
                self.pos += 1;
                if (self.eat('{')) {
                    // \N{U+hhhh}: a code point by value; UTF mode only.
                    if (!self.flags.utf) {
                        return self.fail(escape_start, "\\N{U+...} requires UTF mode");
                    }
                    const begin = self.pos;
                    if (self.peek() == 'U' or self.peek() == 'u') self.pos += 1;
                    if (self.eat('+')) {}
                    const digits = self.pos;
                    while (self.peek()) |ch| {
                        if (ch == '}') break;
                        if (digitValue(ch) == null) return self.fail(self.pos, "invalid \\N{U+...} digits");
                        self.pos += 1;
                    }
                    if (self.peek() != '}' or self.pos == digits) {
                        return self.fail(begin, "invalid \\N{U+...} escape");
                    }
                    const value = std.fmt.parseInt(u32, self.pattern[digits..self.pos], 16) catch
                        return self.fail(digits, "invalid \\N{U+...} digits");
                    self.pos += 1;
                    if (value > 0x10FFFF or (value >= 0xD800 and value <= 0xDFFF)) {
                        return self.fail(digits, "Unicode code point out of range");
                    }
                    return self.arena.literal(value, flags.case_insensitive);
                }
                return self.arena.newNode(ast.tag_any, 0);
            },
            'R' => {
                self.pos += 1;
                return self.makeNewlineSequence();
            },
            'Q' => {
                self.pos += 1;
                return self.parseQuoted(flags.case_insensitive);
            },
            'E' => {
                self.pos += 1;
                return self.arena.empty();
            },
            'K' => {
                self.pos += 1;
                if (self.look_depth > 0) {
                    return self.fail(escape_start, "\\K is not allowed inside look-around assertions");
                }
                return self.kresetNode(escape_start);
            },
            'C' => {
                self.pos += 1;
                return self.arena.newNode(ast.tag_any_byte, 0);
            },
            'X' => {
                self.pos += 1;
                return self.arena.newNode(ast.tag_grapheme, 0);
            },
            'p', 'P' => {
                const prop = try self.parseProperty(escape_start);
                const ranges = [_]ast.Range{.{ .lo = unicode.encodeProperty(prop.prop, prop.negated), .hi = 0 }};
                return self.classNode(&ranges, false, flags.case_insensitive);
            },
            'a' => {
                self.pos += 1;
                return self.arena.literal(0x07, flags.case_insensitive);
            },
            'e' => {
                self.pos += 1;
                return self.arena.literal(0x1B, flags.case_insensitive);
            },
            'f' => {
                self.pos += 1;
                return self.arena.literal(0x0C, flags.case_insensitive);
            },
            'n' => {
                self.pos += 1;
                return self.arena.literal('\n', flags.case_insensitive);
            },
            'r' => {
                self.pos += 1;
                return self.arena.literal('\r', flags.case_insensitive);
            },
            't' => {
                self.pos += 1;
                return self.arena.literal('\t', flags.case_insensitive);
            },
            'x' => {
                self.pos += 1;
                const codepoint = try self.parseCodepoint(c, escape_start);
                return self.literalFromCodepoint(codepoint, flags.case_insensitive, escape_start);
            },
            'u', 'U' => return self.fail(escape_start, "unknown escape sequence (\\u and \\U require PCRE2_ALT_BSUX, which is not supported)"),
            'c' => {
                self.pos += 1;
                const next = self.peek() orelse return self.fail(escape_start, "incomplete control escape");
                const code = std.ascii.toUpper(next);
                if (code < 32 or code > 126) {
                    return self.fail(escape_start, "\\c must be followed by an ASCII character in the range 32-126");
                }
                self.pos += 1;
                return self.arena.literal(@intCast(code ^ 0x40), flags.case_insensitive);
            },
            'o' => {
                self.pos += 1;
                const codepoint = try self.parseCodepoint(c, escape_start);
                return self.literalFromCodepoint(codepoint, flags.case_insensitive, escape_start);
            },
            '0' => {
                self.pos += 1;
                const value = try self.parseOctal(2, escape_start);
                return self.arena.literal(@intCast(value), flags.case_insensitive);
            },
            '1'...'9' => {
                return self.parseBackslashDigits(flags, escape_start);
            },
            'g' => {
                self.pos += 1;
                return self.parseGEscape(flags, escape_start);
            },
            'k' => {
                self.pos += 1;
                return self.parseKBackref(flags.case_insensitive, escape_start);
            },
            else => {
                self.pos += 1;
                if (std.ascii.isAlphanumeric(c)) {
                    return self.fail(escape_start, "unknown escape sequence");
                }
                return self.arena.literal(c, flags.case_insensitive);
            },
        }
    }

    /// Perl rules for `\` followed by digits other than zero: the whole
    /// digit run is a back-reference when the number is less than 10,
    /// starts with 8 or 9, or there are at least that many previously
    /// opened capture groups; otherwise up to three octal digits form a
    /// character code and any remaining digits are literal.
    fn parseBackslashDigits(self: *Parser, flags: options_mod.Flags, start: usize) Error!u32 {
        const digits_start = self.pos;
        var value: u64 = 0;
        var count: usize = 0;
        var first: u8 = '0';
        while (self.peek()) |c| {
            if (!std.ascii.isDigit(c)) break;
            if (count == 0) first = c;
            self.pos += 1;
            count += 1;
            value = value * 10 + (c - '0');
            if (value > std.math.maxInt(u32)) break;
        }
        if (value < 10 or first == '8' or first == '9' or self.group_count >= value) {
            const group: u32 = @intCast(value);
            return self.numericBackref(group, flags.case_insensitive, start);
        }
        // Octal escape: up to three digits.
        self.pos = digits_start;
        const octal = try self.parseOctal(3, start);
        const lit = try self.arena.literal(@intCast(octal), flags.case_insensitive);
        // Remaining digits are literal characters.
        var items: std.ArrayList(u32) = .empty;
        defer items.deinit(self.arena.allocator);
        try items.append(self.arena.allocator, lit);
        while (self.peek()) |c| {
            if (!std.ascii.isDigit(c)) break;
            self.pos += 1;
            try items.append(self.arena.allocator, try self.arena.literal(c, flags.case_insensitive));
        }
        if (items.items.len == 1) return lit;
        return self.arena.list(ast.tag_concat, items.items);
    }

    /// `\g`: `\\g{...}` (with an optional sign) is a back-reference;
    /// `\\g<n>` and `\\g'n'` are Oniguruma subroutine calls.
    fn parseGEscape(self: *Parser, flags: options_mod.Flags, start: usize) Error!u32 {
        const c = self.peek() orelse return self.fail(start, "unterminated \\g sequence");
        if (c == '{') {
            self.pos += 1;
            self.skipBraceSpace();
            const negative = self.eat('-');
            _ = self.eat('+');
            const n = self.parseDecimal() orelse
                return self.fail(start, "missing number in \\g back-reference");
            self.skipBraceSpace();
            try self.expect('}', "unterminated \\g back-reference");
            var group = n;
            if (negative) {
                if (n == 0 or n > self.group_count + 1) {
                    return self.fail(start, "relative back-reference is out of range");
                }
                group = self.group_count + 1 - n;
            }
            return self.numericBackref(group, flags.case_insensitive, start);
        }
        if (c == '<' or c == '\'') {
            // Oniguruma subroutine call: \g<n>, \g'name', \g<-n>, \g<+n>.
            // The closing delimiter of the angle-bracket form is '>'.
            const terminator: u8 = if (c == '<') '>' else c;
            self.pos += 1;
            const negative = self.eat('-');
            _ = self.eat('+');
            if (self.peek() != null and std.ascii.isDigit(self.peek().?)) {
                const n = self.parseDecimal().?;
                try self.expect(terminator, "unterminated subroutine call");
                var group = n;
                if (negative) {
                    if (n == 0 or n > self.group_count) {
                        return self.fail(start, "relative subroutine call is out of range");
                    }
                    group = self.group_count - n + 1;
                }
                return self.callNode(group, .{ .offset = 0, .len = 0 }, start);
            }
            if (negative) return self.fail(start, "missing number in subroutine call");
            const name = try self.parseNameUntil(terminator, "unterminated subroutine call");
            return self.callNode(0, name, start);
        }
        if (std.ascii.isDigit(c)) {
            const group = try self.parseBackrefNumber(start);
            return self.numericBackref(group, flags.case_insensitive, start);
        }
        return self.fail(start, "expected {, < or ' after \\g");
    }

    fn numericBackref(self: *Parser, group: u32, icase: bool, offset: usize) !u32 {
        const index = try self.arena.newNode(
            ast.tag_backref,
            if (icase) ast.flag_icase else 0,
        );
        const node = &self.arena.nodes.items[index];
        node.p0 = group;
        node.p3 = @intCast(offset);
        return index;
    }

    fn parseQuoted(self: *Parser, case_insensitive: bool) Error!u32 {
        var items: std.ArrayList(u32) = .empty;
        defer items.deinit(self.arena.allocator);
        while (self.pos < self.pattern.len) {
            if (self.pattern[self.pos] == '\\' and
                self.pos + 1 < self.pattern.len and
                self.pattern[self.pos + 1] == 'E')
            {
                self.pos += 2;
                break;
            }
            if (self.flags.utf and self.pattern[self.pos] >= 0x80) {
                const decoded = program_mod.decodeAt(self.pattern, self.pos, true) orelse
                    return self.fail(self.pos, "invalid UTF-8 sequence in pattern");
                try items.append(self.arena.allocator, try self.arena.literal(decoded.cp, case_insensitive));
                self.pos += decoded.len;
                continue;
            }
            try items.append(
                self.arena.allocator,
                try self.arena.literal(self.pattern[self.pos], case_insensitive),
            );
            self.pos += 1;
        }
        if (items.items.len == 0) return self.arena.empty();
        if (items.items.len == 1) return items.items[0];
        return self.arena.list(ast.tag_concat, items.items);
    }

    fn parseBackrefNumber(self: *Parser, start: usize) Error!u32 {
        var value: u64 = 0;
        while (self.peek()) |c| {
            if (!std.ascii.isDigit(c)) break;
            self.pos += 1;
            value = value * 10 + (c - '0');
            if (value > std.math.maxInt(u32)) {
                return self.fail(start, "back-reference number is too large");
            }
        }
        return @intCast(value);
    }

    fn parseKBackref(self: *Parser, case_insensitive: bool, start: usize) Error!u32 {
        const terminator: u8 = switch (self.peek() orelse return self.fail(start, "unterminated \\k back-reference")) {
            '{' => '}',
            '<' => '>',
            '\'' => '\'',
            else => return self.fail(start, "expected {, < or ' after \\k"),
        };
        self.pos += 1;
        self.skipBraceSpace();
        const name = try self.parseNameUntil(terminator, "unterminated \\k back-reference");
        return self.namedBackref(name, case_insensitive, start);
    }

    fn makeNewlineSequence(self: *Parser) Error!u32 {
        var branches: std.ArrayList(u32) = .empty;
        defer branches.deinit(self.arena.allocator);

        var crlf: std.ArrayList(u32) = .empty;
        defer crlf.deinit(self.arena.allocator);
        try crlf.append(self.arena.allocator, try self.arena.literal('\r', false));
        try crlf.append(self.arena.allocator, try self.arena.literal('\n', false));
        const crlf_node = try self.arena.list(ast.tag_concat, crlf.items);
        const atomic = try self.arena.newNode(ast.tag_atomic, 0);
        self.arena.nodes.items[atomic].p0 = crlf_node;
        try branches.append(self.arena.allocator, atomic);

        if (!self.bsr_anycrlf) {
            const ranges = [_]ast.Range{
                .{ .lo = '\n', .hi = '\n' },
                .{ .lo = 0x0B, .hi = 0x0D },
                .{ .lo = 0x85, .hi = 0x85 },
            };
            try branches.append(
                self.arena.allocator,
                try self.classNode(&ranges, false, false),
            );
        } else {
            const ranges = [_]ast.Range{
                .{ .lo = '\n', .hi = '\n' },
                .{ .lo = '\r', .hi = '\r' },
            };
            try branches.append(
                self.arena.allocator,
                try self.classNode(&ranges, false, false),
            );
        }
        return self.arena.list(ast.tag_alternation, branches.items);
    }

    const ParsedProperty = struct { prop: unicode.Property, negated: bool };

    /// Parse `\p{...}` / `\P{...}` / `\pL`, leaving `self.pos` after the name.
    fn parseProperty(self: *Parser, escape_start: usize) Error!ParsedProperty {
        var negated = false;
        if (self.peek() == 'P') negated = true;
        self.pos += 1; // p or P
        var name: []const u8 = undefined;
        if (self.eat('{')) {
            const begin = self.pos;
            while (self.peek()) |ch| {
                if (ch == '}') break;
                self.pos += 1;
            }
            if (self.peek() != '}') return self.fail(escape_start, "unclosed \\p{...} property name");
            name = self.pattern[begin..self.pos];
            self.pos += 1;
            if (name.len > 0 and name[0] == '^') {
                negated = !negated;
                name = name[1..];
            }
        } else {
            if (self.peek() == null) return self.fail(escape_start, "\\p without a property name");
            name = self.pattern[self.pos..][0..1];
            self.pos += 1;
        }
        const prop = (try unicode.resolveProperty(self.arena.allocator, name)) orelse
            return self.fail(escape_start, "unknown Unicode property name");
        return .{ .prop = prop, .negated = negated };
    }

    /// Sorted, merged code point ranges for a property.
    fn propertyRanges(self: *Parser, prop: unicode.Property) Error![]ast.Range {
        var raw: std.ArrayList(unicode.Range) = .empty;
        defer raw.deinit(self.arena.allocator);
        try unicode.appendRanges(self.arena.allocator, &raw, prop);
        const ranges = try self.arena.allocator.alloc(ast.Range, raw.items.len);
        for (raw.items, 0..) |r, i| ranges[i] = .{ .lo = r.lo, .hi = r.hi };
        const count = normalizeRanges(ranges);
        return ranges[0..count];
    }

    /// Append a property (or its complement) to a character-class range list.
    fn addPropertyToClass(
        self: *Parser,
        out: *std.ArrayList(ast.Range),
        prop: unicode.Property,
        negated: bool,
    ) Error!void {
        // Tag the property instead of expanding it: large properties such as
        // \p{L} have 600+ ranges, which makes compile-time (`z.regex`) builds
        // exceed Zig's interpreter memory budget.  The tag is tested at match
        // time against the generated Unicode tables.
        try out.append(self.arena.allocator, .{
            .lo = unicode.encodeProperty(prop, negated),
            .hi = 0,
        });
    }

    /// A single tagged property member for use as a class range item.
    fn classPropertyRanges(
        self: *Parser,
        prop: unicode.Property,
        negated: bool,
    ) Error![]const ast.Range {
        const range = ast.Range{
            .lo = unicode.encodeProperty(prop, negated),
            .hi = 0,
        };
        return self.arena.allocator.dupe(ast.Range, &.{range});
    }

    fn literalFromCodepoint(
        self: *Parser,
        codepoint: u21,
        case_insensitive: bool,
        offset: usize,
    ) Error!u32 {
        if (codepoint <= 0x7F) {
            return self.arena.literal(@intCast(codepoint), case_insensitive);
        }
        if (!self.flags.utf) {
            if (codepoint > 0xFF) {
                return self.fail(offset, "code point escape is larger than one byte in non-UTF mode");
            }
            return self.arena.literal(@intCast(codepoint), false);
        }
        return self.arena.literal(@intCast(codepoint), case_insensitive);
    }

    fn parseCodepoint(self: *Parser, kind: u8, start: usize) Error!u21 {
        if (self.eat('{')) {
            self.skipBraceSpace();
            const begin = self.pos;
            while (self.peek()) |c| {
                if (c == '}') break;
                self.pos += 1;
            }
            if (self.peek() == null or self.pos == begin) {
                return self.fail(start, "invalid braced escape");
            }
            const digits = self.pattern[begin..self.pos];
            self.skipBraceSpace();
            self.pos += 1;
            const base: u8 = if (kind == 'o') 8 else 16;
            const value = std.fmt.parseInt(u32, digits, base) catch
                return self.fail(begin, "invalid code point digits");
            if (value > 0x10FFFF) return self.fail(begin, "Unicode code point out of range");
            return @intCast(value);
        }
        if (kind == 'x') {
            // One or two hexadecimal digits (at least one is required).
            var value: u32 = 0;
            var i: usize = 0;
            while (i < 2) : (i += 1) {
                const c = self.peek() orelse break;
                const digit = digitValue(c) orelse {
                    if (i == 0) return self.fail(self.pos, "invalid numeric escape digit");
                    break;
                };
                value = value * 16 + digit;
                self.pos += 1;
            }
            return @intCast(value);
        }
        const count: usize = switch (kind) {
            'u' => 4,
            'U' => 8,
            'o' => 3,
            else => unreachable,
        };
        var value: u32 = 0;
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const c = self.peek() orelse return self.fail(start, "incomplete numeric escape");
            const digit = digitValue(c) orelse return self.fail(self.pos, "invalid numeric escape digit");
            const base: u32 = if (kind == 'o') 8 else 16;
            if (digit >= base) return self.fail(self.pos, "invalid numeric escape digit");
            value = value * base + digit;
            self.pos += 1;
        }
        if (value > 0x10FFFF) return self.fail(start, "Unicode code point out of range");
        return @intCast(value);
    }

    /// Up to `max` octal digits; at least one must be present (except in
    /// character classes, where the caller checks).
    fn parseOctal(self: *Parser, max: usize, start: usize) Error!u32 {
        var value: u32 = 0;
        var count: usize = 0;
        while (count < max) : (count += 1) {
            const c = self.peek() orelse break;
            if (c < '0' or c > '7') break;
            self.pos += 1;
            value = value * 8 + (c - '0');
        }
        if (count == 0) return self.fail(start, "octal escape requires at least one digit");
        if (value > 0xFF) return self.fail(start, "octal escape is larger than one byte");
        return value;
    }

    // ------------------------------------------------------------------
    // Character classes
    // ------------------------------------------------------------------

    const ClassItem = union(enum) {
        ranges: []const ast.Range,
        literal: u32,
    };

    fn classNode(
        self: *Parser,
        ranges: []const ast.Range,
        negated: bool,
        case_insensitive: bool,
    ) Error!u32 {
        const span = try self.arena.addRanges(ranges);
        var node_flags: u8 = 0;
        if (negated) node_flags |= ast.flag_negated;
        if (case_insensitive) node_flags |= ast.flag_icase;
        const index = try self.arena.newNode(ast.tag_class, node_flags);
        const node = &self.arena.nodes.items[index];
        node.p0 = span.start;
        node.p1 = span.len;
        return index;
    }

    fn parseClass(self: *Parser, flags: options_mod.Flags) Error!u32 {
        const class_start = self.pos;
        self.pos += 1;
        var negated = false;
        if (self.eat('^')) negated = true;

        var ranges: std.ArrayList(ast.Range) = .empty;
        defer ranges.deinit(self.arena.allocator);
        var first = true;
        while (true) {
            if (self.pos >= self.pattern.len) {
                return self.fail(class_start, "unclosed character class");
            }
            const c = self.pattern[self.pos];
            if (c == ']' and !first) {
                self.pos += 1;
                break;
            }
            // `[:<:]` / `[:>:]`: BSD start/end of word, equivalent to
            // `\b(?=\w)` / `\b(?<=\w)`.  PCRE2 recognizes only these
            // whole-class forms; consume the full `[[:<:]]` and return
            // the assertion sequence in place of a class.
            if (c == '[' and self.pos == class_start + 1 and !negated and
                self.peekAt(1) == ':' and
                (self.peekAt(2) == '<' or self.peekAt(2) == '>') and
                self.peekAt(3) == ':' and self.peekAt(4) == ']' and
                self.peekAt(5) == ']')
            {
                const is_start = self.peekAt(2).? == '<';
                self.pos += 6;
                var items: std.ArrayList(u32) = .empty;
                defer items.deinit(self.arena.allocator);
                try items.append(self.arena.allocator, try self.anchorNode(.word_boundary));
                try items.append(self.arena.allocator, try self.wordPeekNode(is_start));
                return self.arena.list(ast.tag_concat, items.items);
            }
            if (flags.extended_more and (c == ' ' or c == '\t')) {
                self.pos += 1;
                continue;
            }
            first = false;

            const item = try self.parseClassItem(class_start, flags);
            switch (item) {
                .literal => |lo| {
                    if (self.peek() == '-' and self.peekAt(1) != null and self.peekAt(1).? != ']') {
                        self.pos += 1;
                        const hi_item = try self.parseClassItem(class_start, flags);
                        switch (hi_item) {
                            .literal => |hi| {
                                if (lo > hi) {
                                    return self.fail(class_start, "character class range is reversed");
                                }
                                try self.addRange(&ranges, lo, hi, class_start);
                            },
                            .ranges => return self.fail(class_start, "character class range endpoint cannot be a class"),
                        }
                    } else {
                        try self.addRange(&ranges, lo, lo, class_start);
                    }
                },
                .ranges => |rs| {
                    for (rs) |r| try self.addRange(&ranges, r.lo, r.hi, class_start);
                },
            }
        }

        const count = normalizeRanges(ranges.items);
        return self.classNode(ranges.items[0..count], negated, flags.case_insensitive);
    }

    /// The lookahead `\b(?=\w)` / `\b(?<=\w)` half of the BSD word
    /// boundary compat sequences.  The referenced class node is shared.
    fn wordPeekNode(self: *Parser, start_of_word: bool) Error!u32 {
        const ranges = [_]ast.Range{
            .{ .lo = '0', .hi = '9' },
            .{ .lo = 'A', .hi = 'Z' },
            .{ .lo = '_', .hi = '_' },
            .{ .lo = 'a', .hi = 'z' },
        };
        const class_idx = try self.classNode(&ranges, false, false);
        return self.lookNode(class_idx, true, start_of_word, self.pos, false);
    }

    fn parseClassItem(self: *Parser, class_start: usize, flags: options_mod.Flags) Error!ClassItem {
        const c = self.pattern[self.pos];
        if (c == '\\') {
            return self.parseClassEscape(class_start, flags);
        }
        if (c == '[' and self.peekAt(1) == ':') {
            return self.parsePosixClass();
        }
        if (c == '[' and self.peekAt(1) == '.') {
            return self.fail(self.pos, "POSIX collating elements are not supported");
        }
        if (c == '[' and self.peekAt(1) == '=') {
            return self.fail(self.pos, "POSIX equivalence classes are not supported");
        }
        if (flags.utf and c >= 0x80) {
            const decoded = program_mod.decodeAt(self.pattern, self.pos, true) orelse
                return self.fail(self.pos, "invalid UTF-8 sequence in pattern");
            self.pos += decoded.len;
            return .{ .literal = decoded.cp };
        }
        self.pos += 1;
        return .{ .literal = c };
    }

    fn parsePosixClass(self: *Parser) Error!ClassItem {
        const start = self.pos;
        self.pos += 2;
        var negate = false;
        if (self.eat('^')) negate = true;
        const name_start = self.pos;
        while (self.pos + 1 < self.pattern.len) {
            if (self.pattern[self.pos] == ':' and self.pattern[self.pos + 1] == ']') break;
            self.pos += 1;
        }
        if (self.pos + 1 >= self.pattern.len) {
            return self.fail(start, "unclosed POSIX character class");
        }
        const name = self.pattern[name_start..self.pos];
        self.pos += 2;
        var ranges: std.ArrayList(ast.Range) = .empty;
        defer ranges.deinit(self.arena.allocator);
        if (!try addPosixRanges(self.arena.allocator, &ranges, name, negate)) {
            return self.fail(name_start, "unknown POSIX character class");
        }
        const count = normalizeRanges(ranges.items);
        return .{ .ranges = try self.arena.allocator.dupe(ast.Range, ranges.items[0..count]) };
    }

    fn parseClassEscape(self: *Parser, class_start: usize, flags: options_mod.Flags) Error!ClassItem {
        _ = flags;
        const escape_start = self.pos;
        self.pos += 1;
        const c = self.peek() orelse return self.fail(escape_start, "trailing backslash in character class");
        switch (c) {
            'd', 'D', 'w', 'W', 's', 'S', 'h', 'H', 'v', 'V' => {
                self.pos += 1;
                var ranges: std.ArrayList(ast.Range) = .empty;
                defer ranges.deinit(self.arena.allocator);
                try self.addShorthandClass(&ranges, c);
                const count = normalizeRanges(ranges.items);
                return .{ .ranges = try self.arena.allocator.dupe(ast.Range, ranges.items[0..count]) };
            },
            'b' => {
                self.pos += 1;
                return .{ .literal = 0x08 };
            },
            'B' => {
                self.pos += 1;
                return .{ .literal = 'B' };
            },
            'Q' => {
                // Quoted literal run; everything up to \E (or an error at
                // end of pattern) is literal, including backslashes.
                self.pos += 1;
                var ranges: std.ArrayList(ast.Range) = .empty;
                defer ranges.deinit(self.arena.allocator);
                while (self.pos < self.pattern.len) {
                    if (self.pattern[self.pos] == '\\' and
                        self.pos + 1 < self.pattern.len and
                        self.pattern[self.pos + 1] == 'E')
                    {
                        self.pos += 2;
                        const count = normalizeRanges(ranges.items);
                        return .{ .ranges = try self.arena.allocator.dupe(ast.Range, ranges.items[0..count]) };
                    }
                    try self.addRange(&ranges, self.pattern[self.pos], self.pattern[self.pos], class_start);
                    self.pos += 1;
                }
                return self.fail(class_start, "character class not terminated by \\E after \\Q");
            },
            'E' => {
                self.pos += 1;
                return .{ .ranges = &.{} };
            },
            '0'...'7' => {
                const value = try self.parseOctal(3, escape_start);
                return .{ .literal = @intCast(value) };
            },
            '8', '9' => {
                self.pos += 1;
                return .{ .literal = c };
            },
            'x' => {
                self.pos += 1;
                const codepoint = try self.parseCodepoint(c, escape_start);
                if (codepoint > 0xFF and !self.flags.utf) {
                    return self.fail(escape_start, "code point escape is larger than one byte in non-UTF mode");
                }
                return .{ .literal = codepoint };
            },
            'o' => {
                self.pos += 1;
                const codepoint = try self.parseCodepoint(c, escape_start);
                if (codepoint > 0xFF and !self.flags.utf) {
                    return self.fail(escape_start, "code point escape is larger than one byte in non-UTF mode");
                }
                return .{ .literal = codepoint };
            },
            'u', 'U' => {
                return self.fail(escape_start, "unknown escape sequence in character class");
            },
            'c' => {
                self.pos += 1;
                const next = self.peek() orelse return self.fail(escape_start, "incomplete control escape");
                const code = std.ascii.toUpper(next);
                if (code < 32 or code > 126) {
                    return self.fail(escape_start, "\\c must be followed by an ASCII character in the range 32-126");
                }
                self.pos += 1;
                return .{ .literal = @intCast(code ^ 0x40) };
            },
            'a' => {
                self.pos += 1;
                return .{ .literal = 0x07 };
            },
            'e' => {
                self.pos += 1;
                return .{ .literal = 0x1B };
            },
            'f' => {
                self.pos += 1;
                return .{ .literal = 0x0C };
            },
            'n' => {
                self.pos += 1;
                return .{ .literal = '\n' };
            },
            'r' => {
                self.pos += 1;
                return .{ .literal = '\r' };
            },
            't' => {
                self.pos += 1;
                return .{ .literal = '\t' };
            },
            'p', 'P' => {
                const prop = try self.parseProperty(escape_start);
                const ranges = try self.classPropertyRanges(prop.prop, prop.negated);
                return .{ .ranges = ranges };
            },
            else => {
                self.pos += 1;
                if (std.ascii.isAlphanumeric(c)) {
                    return self.fail(escape_start, "unknown escape sequence in character class");
                }
                return .{ .literal = c };
            },
        }
    }

    fn addRange(
        self: *Parser,
        ranges: *std.ArrayList(ast.Range),
        lo: u32,
        hi: u32,
        offset: usize,
    ) Error!void {
        if (ranges.items.len >= max_class_ranges) return self.tooComplex(offset);
        try ranges.append(self.arena.allocator, .{ .lo = lo, .hi = hi });
    }

    fn addShorthandClass(
        self: *Parser,
        ranges: *std.ArrayList(ast.Range),
        escape: u8,
    ) Error!void {
        const negated = std.ascii.isUpper(escape);
        const lower = std.ascii.toLower(escape);
        if (self.flags.ucp) {
            const prop: ?unicode.Property = switch (lower) {
                'd' => .{ .category = .{ .exact = .Nd } },
                'w' => .{ .binary = .xwd },
                's' => .{ .binary = .xps },
                else => null,
            };
            if (prop) |p| {
                try self.addPropertyToClass(ranges, p, negated);
                return;
            }
        }
        switch (lower) {
            'd' => {
                if (negated) {
                    try self.addRange(ranges, 0, '0' - 1, self.pos);
                    try self.addRange(ranges, '9' + 1, 0xFF, self.pos);
                } else {
                    try self.addRange(ranges, '0', '9', self.pos);
                }
            },
            'w' => {
                if (negated) {
                    try self.addRange(ranges, 0, '0' - 1, self.pos);
                    try self.addRange(ranges, '9' + 1, 'A' - 1, self.pos);
                    try self.addRange(ranges, 'Z' + 1, '_' - 1, self.pos);
                    try self.addRange(ranges, '_' + 1, 'a' - 1, self.pos);
                    try self.addRange(ranges, 'z' + 1, 0xFF, self.pos);
                } else {
                    try self.addRange(ranges, '0', '9', self.pos);
                    try self.addRange(ranges, 'A', 'Z', self.pos);
                    try self.addRange(ranges, '_', '_', self.pos);
                    try self.addRange(ranges, 'a', 'z', self.pos);
                }
            },
            's' => {
                if (negated) {
                    try self.addRange(ranges, 0, 0x08, self.pos);
                    try self.addRange(ranges, 0x0E, 0x1F, self.pos);
                    try self.addRange(ranges, 0x21, 0xFF, self.pos);
                } else {
                    try self.addRange(ranges, 0x09, 0x0D, self.pos);
                    try self.addRange(ranges, ' ', ' ', self.pos);
                }
            },
            'h' => {
                if (negated) {
                    try self.addRange(ranges, 0, 0x08, self.pos);
                    try self.addRange(ranges, 0x0B, 0x1F, self.pos);
                    try self.addRange(ranges, 0x21, 0x9F, self.pos);
                    try self.addRange(ranges, 0xA1, 0xFF, self.pos);
                } else {
                    try self.addRange(ranges, '\t', '\t', self.pos);
                    try self.addRange(ranges, ' ', ' ', self.pos);
                    try self.addRange(ranges, 0xA0, 0xA0, self.pos);
                }
            },
            'v' => {
                if (negated) {
                    try self.addRange(ranges, 0, 0x09, self.pos);
                    try self.addRange(ranges, 0x0E, 0x84, self.pos);
                    try self.addRange(ranges, 0x86, 0xFF, self.pos);
                } else {
                    try self.addRange(ranges, 0x0A, 0x0D, self.pos);
                    try self.addRange(ranges, 0x85, 0x85, self.pos);
                }
            },
            else => unreachable,
        }
    }

    // ------------------------------------------------------------------
    // Special start-of-pattern items
    // ------------------------------------------------------------------

    /// `(*CR)`, `(*BSR_ANYCRLF)`, `(*NOTEMPTY)`, `(*NO_START_OPT)` and
    /// friends.  They are only recognized together at the very start of
    /// the pattern and the last one of each kind wins.
    fn parseLeadingItems(self: *Parser) Error!void {
        while (true) {
            if (!(self.peekAt(0) == '(' and self.peekAt(1) == '*')) break;
            const item_start = self.pos;
            self.pos += 2;
            const begin = self.pos;
            while (self.peek()) |c| {
                if (c == ')' or c == '=' or c == ':') break;
                self.pos += 1;
            }
            const word = self.pattern[begin..self.pos];
            // A ':' means this is a verb/assertion form, not a leading
            // option item; rewind for the normal parser.
            if (self.peek() == ':') {
                self.pos = item_start;
                break;
            }
            var value: ?u64 = null;
            if (self.eat('=')) {
                value = self.parseDecimal() orelse
                    return self.fail(item_start, "invalid (*LIMIT...) value");
            }
            try self.expect(')', "unclosed start-of-pattern item");

            if (std.mem.eql(u8, word, "CR")) {
                self.newline = .cr;
            } else if (std.mem.eql(u8, word, "LF")) {
                self.newline = .lf;
            } else if (std.mem.eql(u8, word, "CRLF")) {
                self.newline = .crlf;
            } else if (std.mem.eql(u8, word, "ANYCRLF")) {
                self.newline = .anycrlf;
            } else if (std.mem.eql(u8, word, "ANY")) {
                self.newline = .any;
            } else if (std.mem.eql(u8, word, "NUL")) {
                self.newline = .nul;
            } else if (std.mem.eql(u8, word, "BSR_ANYCRLF")) {
                self.bsr_anycrlf = true;
            } else if (std.mem.eql(u8, word, "BSR_UNICODE")) {
                self.bsr_anycrlf = false;
            } else if (std.mem.eql(u8, word, "NOTEMPTY")) {
                self.notempty = true;
            } else if (std.mem.eql(u8, word, "NOTEMPTY_ATSTART")) {
                self.notempty_atstart = true;
            } else if (std.mem.eql(u8, word, "NO_AUTO_POSSESS") or
                std.mem.eql(u8, word, "NO_START_OPT") or
                std.mem.eql(u8, word, "NO_DOTSTAR_ANCHOR") or
                std.mem.eql(u8, word, "NO_JIT") or
                std.mem.eql(u8, word, "CASELESS_RESTRICT") or
                std.mem.eql(u8, word, "TURKISH_CASING"))
            {
                // Accepted for compatibility; zcre's optimizations differ.
            } else if (std.mem.eql(u8, word, "LIMIT_MATCH") or
                std.mem.eql(u8, word, "LIMIT_DEPTH") or
                std.mem.eql(u8, word, "LIMIT_HEAP") or
                std.mem.eql(u8, word, "LIMIT_RECURSION"))
            {
                if (value == null) return self.fail(item_start, "(*LIMIT...) requires a value");
            } else if (std.mem.eql(u8, word, "UTF")) {
                self.flags.utf = true;
            } else if (std.mem.eql(u8, word, "UCP")) {
                self.flags.ucp = true;
            } else {
                // Not a start-of-pattern item; rewind and continue with
                // the ordinary pattern (the item may be a control verb).
                self.pos = item_start;
                break;
            }
        }
    }

    // ------------------------------------------------------------------
    // Top level
    // ------------------------------------------------------------------

    pub fn parse(
        allocator: std.mem.Allocator,
        pattern: []const u8,
        opts: options_mod.Options,
        diag: *Diagnostic,
    ) Error!ast.Parsed {
        var parser = Parser{
            .arena = ast.Arena.init(allocator),
            .pattern = pattern,
            .diag = diag,
            .flags = options_mod.Flags.fromOptions(opts),
            .instruction_budget = if (opts.max_instructions == 0)
                1_000_000
            else
                opts.max_instructions,
            .newline = opts.newline,
            .bsr_anycrlf = opts.bsr_anycrlf,
        };
        try parser.parseLeadingItems();
        const root = try parser.parseAlternation(&parser.flags);
        parser.skipIgnored();
        if (parser.pos < pattern.len) {
            if (pattern[parser.pos] == ')') {
                return parser.fail(parser.pos, "unmatched closing parenthesis");
            }
            return parser.fail(parser.pos, "unexpected character");
        }
        var result = try parser.arena.finish(root, parser.group_count);
        result.newline = @intFromEnum(parser.newline);
        result.bsr_anycrlf = @intFromBool(parser.bsr_anycrlf);
        result.notempty = @intFromBool(parser.notempty);
        result.notempty_atstart = @intFromBool(parser.notempty_atstart);
        result.utf = @intFromBool(parser.flags.utf);
        result.ucp = @intFromBool(parser.flags.ucp);
        return result;
    }
};

pub fn parse(
    allocator: std.mem.Allocator,
    pattern: []const u8,
    opts: options_mod.Options,
    diag: *Diagnostic,
) Error!ast.Parsed {
    return Parser.parse(allocator, pattern, opts, diag);
}

fn isPatternSpace(c: u8) bool {
    return switch (c) {
        ' ', '\t', '\n', '\r', 0x0B, 0x0C => true,
        else => false,
    };
}

fn newlineLenAt(pattern: []const u8, pos: usize, convention: options_mod.Newline) usize {
    if (pos >= pattern.len) return 0;
    const c = pattern[pos];
    return switch (convention) {
        .cr => if (c == '\r') 1 else 0,
        .lf => if (c == '\n') 1 else 0,
        .crlf => if (c == '\r' and pos + 1 < pattern.len and pattern[pos + 1] == '\n') 2 else 0,
        .anycrlf => if (c == '\r' and pos + 1 < pattern.len and pattern[pos + 1] == '\n')
            2
        else if (c == '\r' or c == '\n') 1 else 0,
        .any => if (c == '\r' and pos + 1 < pattern.len and pattern[pos + 1] == '\n')
            2
        else if (c == '\n' or c == '\r' or c == 0x0B or c == 0x0C or c == 0x85) 1 else 0,
        .nul => if (c == 0) 1 else 0,
    };
}

fn isValidGroupName(name: []const u8) bool {
    if (name.len == 0) return false;
    if (!(std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return false;
    for (name[1..]) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    }
    return true;
}

fn allDigits(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

fn digitValue(c: u8) ?u32 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}

/// Sorts/merges ranges in place and returns the used length.
fn normalizeRanges(ranges: []ast.Range) usize {
    var i: usize = 1;
    while (i < ranges.len) : (i += 1) {
        const item = ranges[i];
        var j = i;
        while (j > 0 and ranges[j - 1].lo > item.lo) : (j -= 1) {
            ranges[j] = ranges[j - 1];
        }
        ranges[j] = item;
    }
    var out: usize = 0;
    for (ranges) |r| {
        if (out == 0 or r.lo > ranges[out - 1].hi + 1) {
            ranges[out] = r;
            out += 1;
        } else if (r.hi > ranges[out - 1].hi) {
            ranges[out - 1].hi = r.hi;
        }
    }
    return out;
}

const PosixInfo = struct {
    name: []const u8,
    ranges: []const ast.Range,
};

const posix_table = [_]PosixInfo{
    .{ .name = "alnum", .ranges = &.{
        .{ .lo = '0', .hi = '9' },
        .{ .lo = 'A', .hi = 'Z' },
        .{ .lo = 'a', .hi = 'z' },
    } },
    .{ .name = "alpha", .ranges = &.{
        .{ .lo = 'A', .hi = 'Z' },
        .{ .lo = 'a', .hi = 'z' },
    } },
    .{ .name = "ascii", .ranges = &.{.{ .lo = 0, .hi = 0x7F }} },
    .{ .name = "blank", .ranges = &.{
        .{ .lo = '\t', .hi = '\t' },
        .{ .lo = ' ', .hi = ' ' },
    } },
    .{ .name = "cntrl", .ranges = &.{
        .{ .lo = 0, .hi = 0x1F },
        .{ .lo = 0x7F, .hi = 0x7F },
    } },
    .{ .name = "digit", .ranges = &.{.{ .lo = '0', .hi = '9' }} },
    .{ .name = "graph", .ranges = &.{.{ .lo = 0x21, .hi = 0x7E }} },
    .{ .name = "lower", .ranges = &.{.{ .lo = 'a', .hi = 'z' }} },
    .{ .name = "print", .ranges = &.{.{ .lo = 0x20, .hi = 0x7E }} },
    .{ .name = "punct", .ranges = &.{
        .{ .lo = 0x21, .hi = 0x2F },
        .{ .lo = 0x3A, .hi = 0x40 },
        .{ .lo = 0x5B, .hi = 0x60 },
        .{ .lo = 0x7B, .hi = 0x7E },
    } },
    .{ .name = "space", .ranges = &.{.{ .lo = 0x09, .hi = 0x0D }, .{ .lo = ' ', .hi = ' ' }} },
    .{ .name = "upper", .ranges = &.{.{ .lo = 'A', .hi = 'Z' }} },
    .{ .name = "word", .ranges = &.{
        .{ .lo = '0', .hi = '9' },
        .{ .lo = 'A', .hi = 'Z' },
        .{ .lo = '_', .hi = '_' },
        .{ .lo = 'a', .hi = 'z' },
    } },
    .{ .name = "xdigit", .ranges = &.{
        .{ .lo = '0', .hi = '9' },
        .{ .lo = 'A', .hi = 'F' },
        .{ .lo = 'a', .hi = 'f' },
    } },
};

fn addPosixRanges(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(ast.Range),
    name: []const u8,
    negate: bool,
) !bool {
    var found: ?[]const ast.Range = null;
    for (posix_table) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            found = entry.ranges;
            break;
        }
    }
    const ranges = found orelse return false;
    if (!negate) {
        for (ranges) |r| try out.append(allocator, .{ .lo = r.lo, .hi = r.hi });
        return true;
    }
    var cursor: u32 = 0;
    for (ranges) |r| {
        if (r.lo > cursor) {
            try out.append(allocator, .{ .lo = cursor, .hi = r.lo - 1 });
        }
        cursor = @max(cursor, r.hi + 1);
    }
    if (cursor <= 0xFF) try out.append(allocator, .{ .lo = cursor, .hi = 0xFF });
    return true;
}

test "parser smoke test" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var diag = Diagnostic.init();
    const result = try parse(arena_state.allocator(), "(?<y>\\d{4})-(\\d+)", .{}, &diag);
    try std.testing.expectEqual(@as(u32, 2), result.group_count);
    try std.testing.expectEqual(@as(usize, 1), result.names.len);
}

test "parser reports unclosed class" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var diag = Diagnostic.init();
    try std.testing.expectError(
        error.InvalidPattern,
        parse(arena_state.allocator(), "[abc", .{}, &diag),
    );
    try std.testing.expectEqualStrings("unclosed character class", diag.message);
}
