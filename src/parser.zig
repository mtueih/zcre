//! Recursive-descent parser for the supported PCRE/Perl subset.
//!
//! The parser is index-based (see `ast.zig`) so that the whole front end can
//! run in Zig's comptime interpreter.  Inline flags are resolved into node
//! flags while parsing; named captures and forward references are validated
//! by the compiler.

const std = @import("std");
const ast = @import("ast.zig");
const options_mod = @import("options.zig");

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

const Parser = struct {
    arena: ast.Arena,
    pattern: []const u8,
    pos: usize = 0,
    group_count: u32 = 0,
    diag: *Diagnostic,
    flags: options_mod.Flags,
    depth: u32 = 0,
    instruction_budget: u32,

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

    fn skipIgnored(self: *Parser) void {
        if (!self.flags.extended) return;
        while (self.pos < self.pattern.len) {
            const c = self.pattern[self.pos];
            if (isPatternSpace(c)) {
                self.pos += 1;
            } else if (c == '#') {
                while (self.pos < self.pattern.len and self.pattern[self.pos] != '\n') {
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

        if (self.peek() == '?') {
            self.pos += 1;
            quant.?.greedy = false;
        } else if (self.peek() == '+') {
            self.pos += 1;
            quant.?.possessive = true;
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
                return .{ .min = 0, .max = null, .greedy = true, .possessive = false };
            },
            '+' => {
                self.pos += 1;
                return .{ .min = 1, .max = null, .greedy = true, .possessive = false };
            },
            '?' => {
                self.pos += 1;
                return .{ .min = 0, .max = 1, .greedy = true, .possessive = false };
            },
            '{' => {
                self.pos += 1;
                const min = self.parseDecimal() orelse {
                    self.pos = start;
                    return null;
                };
                if (self.eat('}')) {
                    return .{ .min = min, .max = min, .greedy = true, .possessive = false };
                }
                if (!self.eat(',')) {
                    self.pos = start;
                    return null;
                }
                if (self.eat('}')) {
                    return .{ .min = min, .max = null, .greedy = true, .possessive = false };
                }
                const max = self.parseDecimal() orelse {
                    self.pos = start;
                    return null;
                };
                try self.expect('}', "unterminated counted quantifier");
                return .{ .min = min, .max = max, .greedy = true, .possessive = false };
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
                return self.anchorNode(if (flags.multiline) .end_line else .end_text);
            },
            '\\' => return self.parseEscape(flags.*),
            '*', '+', '?' => return self.fail(start, "nothing to repeat"),
            else => {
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

    fn parseGroup(self: *Parser, flags: *options_mod.Flags) Error!u32 {
        const group_start = self.pos;
        self.pos += 1;
        if (self.depth >= max_group_depth) {
            return self.fail(group_start, "groups are nested too deeply");
        }
        self.depth += 1;
        defer self.depth -= 1;

        if (!self.eat('?')) {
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
                const positive = c == '=';
                self.pos += 1;
                var local_flags = flags.*;
                const child = try self.parseAlternation(&local_flags);
                self.skipIgnored();
                try self.expect(')', "unclosed look-ahead");
                return self.lookNode(child, true, positive, group_start);
            },
            '<' => {
                self.pos += 1;
                if (self.eat('=') or self.eat('!')) {
                    const positive = self.pattern[self.pos - 1] == '=';
                    var local_flags = flags.*;
                    const child = try self.parseAlternation(&local_flags);
                    self.skipIgnored();
                    try self.expect(')', "unclosed look-behind");
                    return self.lookNode(child, false, positive, group_start);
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
                return self.fail(kind_pos, "unsupported (?P...) construct");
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
            'i', 'm', 's', 'x', '-' => {
                var new_flags = flags.*;
                var negate = false;
                var saw_flag = false;
                loop: while (self.peek()) |fc| {
                    switch (fc) {
                        'i' => {
                            new_flags.case_insensitive = !negate;
                            saw_flag = true;
                            self.pos += 1;
                        },
                        'm' => {
                            new_flags.multiline = !negate;
                            saw_flag = true;
                            self.pos += 1;
                        },
                        's' => {
                            new_flags.dotall = !negate;
                            saw_flag = true;
                            self.pos += 1;
                        },
                        'x' => {
                            new_flags.extended = !negate;
                            saw_flag = true;
                            self.pos += 1;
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
            },
            else => return self.fail(kind_pos, "unsupported group construct"),
        }
    }

    fn groupNode(self: *Parser, child: u32, capture: u32) !u32 {
        const index = try self.arena.newNode(ast.tag_group, 0);
        self.arena.nodes.items[index].p0 = child;
        self.arena.nodes.items[index].p1 = capture;
        return index;
    }

    fn lookNode(self: *Parser, child: u32, ahead: bool, positive: bool, offset: usize) !u32 {
        var node_flags: u8 = 0;
        if (ahead) node_flags |= ast.flag_ahead;
        if (positive) node_flags |= ast.flag_positive;
        const index = try self.arena.newNode(ast.tag_look, node_flags);
        self.arena.nodes.items[index].p0 = child;
        self.arena.nodes.items[index].p1 = @intCast(offset);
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
            if (std.mem.eql(u8, existing_text, candidate)) {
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
                if (self.peek() == '{') return self.fail(self.pos, "\\N{...} is not supported");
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
            'x', 'u', 'U', 'o' => {
                self.pos += 1;
                const codepoint = try self.parseCodepoint(c, escape_start);
                return self.literalFromCodepoint(codepoint, flags.case_insensitive, escape_start);
            },
            'c' => {
                self.pos += 1;
                const next = self.peek() orelse return self.fail(escape_start, "incomplete control escape");
                self.pos += 1;
                const byte: u8 = if (std.ascii.isAlphabetic(next))
                    std.ascii.toUpper(next) ^ 0x40
                else
                    next & 0x1F;
                return self.arena.literal(byte, flags.case_insensitive);
            },
            '0' => {
                self.pos += 1;
                const value = try self.parseOctal(escape_start);
                return self.arena.literal(@intCast(value & 0xff), flags.case_insensitive);
            },
            '1'...'9' => {
                const group = try self.parseBackrefNumber(escape_start);
                return self.numericBackref(group, flags.case_insensitive, escape_start);
            },
            'g' => {
                self.pos += 1;
                return self.parseGBackref(flags.case_insensitive, escape_start);
            },
            'k' => {
                self.pos += 1;
                return self.parseKBackref(flags.case_insensitive, escape_start);
            },
            'p', 'P' => {
                return self.fail(escape_start, "Unicode properties (\\p) are not supported; zcre is byte-oriented");
            },
            'K' => return self.fail(escape_start, "\\K (match reset) is not supported"),
            'C' => return self.fail(escape_start, "single-byte \\C is not supported"),
            'X' => return self.fail(escape_start, "grapheme cluster \\X is not supported"),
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
            else => {
                self.pos += 1;
                if (std.ascii.isAlphanumeric(c)) {
                    return self.fail(escape_start, "unknown escape sequence");
                }
                return self.arena.literal(c, flags.case_insensitive);
            },
        }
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

    fn parseGBackref(self: *Parser, case_insensitive: bool, start: usize) Error!u32 {
        if (self.peek()) |c| {
            if (std.ascii.isDigit(c) or c == '-') {
                if (c == '-') return self.fail(start, "relative back-references are not supported");
                const group = try self.parseBackrefNumber(start);
                return self.numericBackref(group, case_insensitive, start);
            }
        }
        const terminator: u8 = switch (self.peek() orelse return self.fail(start, "unterminated \\g back-reference")) {
            '{' => '}',
            '<' => '>',
            '\'' => '\'',
            else => return self.fail(start, "expected {, < or ' after \\g"),
        };
        self.pos += 1;
        const begin = self.pos;
        while (self.peek()) |c| {
            if (c == terminator) break;
            self.pos += 1;
        }
        if (self.peek() == null) return self.fail(start, "unterminated \\g back-reference");
        const content = self.pattern[begin..self.pos];
        self.pos += 1;
        if (content.len == 0) return self.fail(begin, "empty \\g back-reference");
        if (allDigits(content)) {
            const group = std.fmt.parseInt(u32, content, 10) catch
                return self.fail(begin, "back-reference number is too large");
            return self.numericBackref(group, case_insensitive, start);
        }
        if (!isValidGroupName(content)) return self.fail(begin, "invalid capture group name");
        return self.namedBackref(.{
            .offset = @intCast(begin),
            .len = @intCast(content.len),
        }, case_insensitive, start);
    }

    fn parseKBackref(self: *Parser, case_insensitive: bool, start: usize) Error!u32 {
        const terminator: u8 = switch (self.peek() orelse return self.fail(start, "unterminated \\k back-reference")) {
            '{' => '}',
            '<' => '>',
            '\'' => '\'',
            else => return self.fail(start, "expected {, < or ' after \\k"),
        };
        self.pos += 1;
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
        try branches.append(
            self.arena.allocator,
            try self.arena.list(ast.tag_concat, crlf.items),
        );

        const ranges = [_]ast.Range{
            .{ .lo = '\n', .hi = '\n' },
            .{ .lo = 0x0B, .hi = 0x0D },
            .{ .lo = 0x85, .hi = 0x85 },
        };
        try branches.append(
            self.arena.allocator,
            try self.classNode(&ranges, false, false),
        );
        return self.arena.list(ast.tag_alternation, branches.items);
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
        var buf: [4]u8 = undefined;
        const len = encodeUtf8(codepoint, &buf) catch {
            return self.fail(offset, "invalid Unicode code point");
        };
        if (len == 1) return self.arena.literal(buf[0], false);
        var items: std.ArrayList(u32) = .empty;
        defer items.deinit(self.arena.allocator);
        for (buf[0..len]) |b| {
            try items.append(self.arena.allocator, try self.arena.literal(b, false));
        }
        return self.arena.list(ast.tag_concat, items.items);
    }

    fn parseCodepoint(self: *Parser, kind: u8, start: usize) Error!u21 {
        if (self.eat('{')) {
            const begin = self.pos;
            while (self.peek()) |c| {
                if (c == '}') break;
                self.pos += 1;
            }
            if (self.peek() == null or self.pos == begin) {
                return self.fail(start, "invalid braced escape");
            }
            const digits = self.pattern[begin..self.pos];
            self.pos += 1;
            const base: u8 = if (kind == 'o') 8 else 16;
            const value = std.fmt.parseInt(u32, digits, base) catch
                return self.fail(begin, "invalid code point digits");
            if (value > 0x10FFFF) return self.fail(begin, "Unicode code point out of range");
            return @intCast(value);
        }
        const count: usize = switch (kind) {
            'x' => 2,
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

    fn parseOctal(self: *Parser, start: usize) Error!u32 {
        var value: u32 = 0;
        var count: usize = 0;
        while (count < 3) : (count += 1) {
            const c = self.peek() orelse break;
            if (c < '0' or c > '7') break;
            self.pos += 1;
            value = value * 8 + (c - '0');
        }
        if (value > 0xFF) return self.fail(start, "octal escape is larger than one byte");
        return value;
    }

    // ------------------------------------------------------------------
    // Character classes
    // ------------------------------------------------------------------

    const ClassItem = union(enum) {
        ranges: []const ast.Range,
        literal: u8,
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
            first = false;

            const item = try self.parseClassItem(class_start);
            switch (item) {
                .literal => |lo| {
                    if (self.peek() == '-' and self.peekAt(1) != null and self.peekAt(1).? != ']') {
                        self.pos += 1;
                        const hi_item = try self.parseClassItem(class_start);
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

    fn parseClassItem(self: *Parser, class_start: usize) Error!ClassItem {
        const c = self.pattern[self.pos];
        if (c == '\\') {
            return self.parseClassEscape(class_start);
        }
        if (c == '[' and self.peekAt(1) == ':') {
            return self.parsePosixClass();
        }
        if (c == '[' and self.peekAt(1) == '.') {
            return self.fail(self.pos, "collating elements are not supported");
        }
        if (c == '[' and self.peekAt(1) == '=') {
            return self.fail(self.pos, "character equivalence classes are not supported");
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

    fn parseClassEscape(self: *Parser, class_start: usize) Error!ClassItem {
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
            '0' => {
                self.pos += 1;
                const value = try self.parseOctal(escape_start);
                return .{ .literal = @intCast(value & 0xff) };
            },
            '1'...'9' => {
                return self.fail(escape_start, "back-references are not allowed in character classes");
            },
            'x', 'u', 'U', 'o' => {
                self.pos += 1;
                const codepoint = try self.parseCodepoint(c, escape_start);
                if (codepoint > 0xFF) {
                    return self.fail(escape_start, "multi-byte code point in a byte-oriented character class");
                }
                return .{ .literal = @intCast(codepoint) };
            },
            'c' => {
                self.pos += 1;
                const next = self.peek() orelse return self.fail(escape_start, "incomplete control escape");
                self.pos += 1;
                const byte: u8 = if (std.ascii.isAlphabetic(next))
                    std.ascii.toUpper(next) ^ 0x40
                else
                    next & 0x1F;
                return .{ .literal = byte };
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
            'Q' => return self.fail(escape_start, "\\Q is not allowed inside a character class"),
            'p', 'P' => return self.fail(escape_start, "Unicode properties are not supported"),
            else => {
                self.pos += 1;
                if (std.ascii.isAlphanumeric(c)) {
                    return self.fail(escape_start, "unknown escape sequence in character class");
                }
                _ = class_start;
                return .{ .literal = c };
            },
        }
    }

    fn addRange(
        self: *Parser,
        ranges: *std.ArrayList(ast.Range),
        lo: u8,
        hi: u8,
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
        };
        const root = try parser.parseAlternation(&parser.flags);
        parser.skipIgnored();
        if (parser.pos < pattern.len) {
            if (pattern[parser.pos] == ')') {
                return parser.fail(parser.pos, "unmatched closing parenthesis");
            }
            return parser.fail(parser.pos, "unexpected character");
        }
        return parser.arena.finish(root, parser.group_count);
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

fn encodeUtf8(cp: u21, buf: *[4]u8) !u3 {
    if (cp <= 0x7F) {
        buf[0] = @intCast(cp);
        return 1;
    } else if (cp <= 0x7FF) {
        buf[0] = @intCast(0xC0 | (cp >> 6));
        buf[1] = @intCast(0x80 | (cp & 0x3F));
        return 2;
    } else if (cp <= 0xFFFF) {
        if (cp >= 0xD800 and cp <= 0xDFFF) return error.InvalidCodePoint;
        buf[0] = @intCast(0xE0 | (cp >> 12));
        buf[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        buf[2] = @intCast(0x80 | (cp & 0x3F));
        return 3;
    } else {
        buf[0] = @intCast(0xF0 | (cp >> 18));
        buf[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
        buf[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        buf[3] = @intCast(0x80 | (cp & 0x3F));
        return 4;
    }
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
        if (out == 0 or @as(u16, r.lo) > @as(u16, ranges[out - 1].hi) + 1) {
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
    var cursor: u16 = 0;
    for (ranges) |r| {
        if (@as(u16, r.lo) > cursor) {
            try out.append(allocator, .{ .lo = @intCast(cursor), .hi = @intCast(r.lo - 1) });
        }
        cursor = @max(cursor, @as(u16, r.hi) + 1);
    }
    if (cursor <= 0xFF) try out.append(allocator, .{ .lo = @intCast(cursor), .hi = 0xFF });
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
