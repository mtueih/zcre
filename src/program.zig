//! Bytecode program representation shared by compile-time and runtime
//! compiled regular expressions.

const std = @import("std");
const options = @import("options.zig");
const unicode = @import("unicode.zig");

pub const Op = enum(u8) {
    /// Match one literal byte.  `x` is the byte; `y & 1` is ASCII case fold.
    literal,
    /// Match one byte from a character class.  `x` is the class index;
    /// `y & 1` is ASCII case fold.
    class,
    /// Match any byte except a line ending (`y & 1` means dot-all).
    any,
    /// Try `x`, then `y`, in that priority order.
    split,
    /// Unconditional jump to `x`.
    jmp,
    /// Save the current position into capture slot `x`.
    save,
    /// Store the current position into hidden progress slot `x`.
    setmark,
    /// If the input position still equals hidden progress slot `x` (the loop
    /// body matched empty), jump to `y`; otherwise fall through.
    progress,
    /// Zero-width assertion; `x` is an `Assert` value.
    assert,
    /// Run sub-program `x` as a look-around.  `y & 1` means negated.
    look,
    /// Match the text previously captured by group `x`.  `y & 1` means
    /// ASCII case-insensitive comparison.
    backref,
    /// Run sub-program `x` once and commit to its first match.
    atomic,
    /// Match the first currently-set group whose name is `x` packed as
    /// `(offset << 8) | len` into `names_blob`.  `y & 1` means icase.
    backref_multi,
    /// Backtracking control verb; `x` is an `ast.Verb` value, `y` is the
    /// verb name packed as `(offset << 8) | len` into `verb_names`.
    verb,
    /// Call capture group / whole pattern as a subroutine (recursion);
    /// `x` is a sub-program index with kind `call`.
    call,
    /// Return from a subroutine call; restores captures to the state at
    /// call entry.
    ret,
    /// Conditional group; `x` is a `Cond` index, `y` the yes-branch pc.
    /// When the condition is false execution falls into the following
    /// `jmp`, whose target is the no-branch (or the join point).
    cond,
    /// Conditional group with an assertion condition; `x` is a sub-program
    /// index (kind `cond_assert`), `y` the yes-branch pc.
    cond_assert,
    /// Restore the input position from hidden slot `x` (used to reset the
    /// position after a non-atomic look-ahead).
    setpos,
    /// Match exactly one byte, ignoring UTF mode (`\C`).
    any_byte,
    /// Match one extended grapheme cluster (`\X`).
    grapheme,
    /// Fire a callout at this position.  `x` is the callout number;
    /// `y` is a packed name `(offset << 8) | len` into `verb_names`
    /// (all zeros when the callout has no name).  The Pike VM and
    /// expanded engine treat this as a no-op; the backtrack engine
    /// invokes the user callback if one is installed.
    callout,
    /// Successful end of a program.
    match,
};

pub const Assert = enum(u8) {
    begin_text,
    end_text,
    end_text_optional,
    begin_line,
    end_line,
    word_boundary,
    not_word_boundary,
    start_of_match,
};

pub const Inst = extern struct {
    op: Op,
    x: u32,
    y: u32,
};

pub const Range = extern struct {
    lo: u32,
    hi: u32,
};

pub const Class = extern struct {
    first: u32,
    count: u32,
    negated: u8,
};

pub const Name = extern struct {
    offset: u32,
    len: u32,
    group: u32,
};

pub const SubKind = enum(u8) {
    look_ahead,
    look_behind,
    atomic,
    /// Capture group body called as a subroutine (possibly recursively).
    call,
    /// Look-around assertion used as a conditional-group condition.
    cond_assert,
};

pub const Sub = extern struct {
    start: u32,
    end: u32,
    kind: SubKind,
    /// Fixed byte width for look-behind; minimum width for variable
    /// look-behind; zero for the other kinds.
    width: u32,
    /// Maximum byte width for look-behind (equal to `width` when fixed,
    /// zero for the other kinds).
    max_width: u32 = 0,
    /// Capture group called by a `call` sub-program (0 = whole pattern).
    group: u32 = 0,
    /// Negated flag for `cond_assert` sub-programs.
    neg: u8 = 0,
};

/// Runtime kinds of `(?(condition)` tests.  Values mirror the relevant
/// `ast.CondKind` members.
pub const CondKind = enum(u8) {
    group,
    r_any,
    r_group,
    r_name,
    name,
    define,
    version_eq,
    version_ge,
};

/// A `(?(condition)` condition, resolved at compile time.
pub const Cond = extern struct {
    kind: u8,
    group: u32,
    name_off: u32,
    name_len: u32,

    pub fn name(self: Cond, blob: []const u8) []const u8 {
        return blob[self.name_off..][0..self.name_len];
    }
};

pub const RepeatAtomKind = enum(u8) {
    literal,
    class,
    any,
};

/// A compact description of simple atom repeats. The Pike VM continues to use
/// the expanded bytecode; the bounded backtracking fast path can consume these
/// repeats with a tight byte loop.
pub const FastRepeat = extern struct {
    start: u32,
    end: u32,
    atom_x: u32,
    atom_y: u32,
    min: u32,
    max_plus1: u32,
    atom_kind: RepeatAtomKind,
    greedy: u8,
};

pub const Meta = struct {
    group_count: u32,
    min_width: usize,
    max_width: ?usize,
    prefix_icase: bool,
    anchored_start: bool,
    literal_only: bool,
    look_depth: u16,
    has_backrefs: bool,
    has_atomic: bool,
    /// True when the pattern must run on the bounded backtracking engine:
    /// back-references, atomic groups / possessive quantifiers, or
    /// unbounded repeats whose body can match empty (whose PCRE capture
    /// semantics the Pike VM cannot reproduce).
    complex: bool,
    /// Number of hidden progress-check slots used by nullable loops.
    mark_count: u32,
    /// End of the main program (sub-program instructions follow it).
    main_end: u32,
    /// Line-ending convention (`options.Newline` value) for `^`, `$`, `.`.
    newline: u8 = @intFromEnum(options.Newline.lf),
    /// `\R` matches only CR/LF/CRLF (the `(*BSR_ANYCRLF)` setting).
    bsr_anycrlf: u8 = 0,
    /// `(*NOTEMPTY)` / `(*NOTEMPTY_ATSTART)` match options.
    notempty: u8 = 0,
    notempty_atstart: u8 = 0,
    /// Pattern and subject are UTF-8 (`(*UTF)` / the `utf` option).
    utf: u8 = 0,
    /// `\d`, `\w`, `\s`, `\b` use Unicode properties (`(*UCP)`).
    ucp: u8 = 0,
    /// A byte set guaranteed to occur in every non-empty match, when a small
    /// enough set can be derived statically.
    required_bytes: [4]u64 = .{ 0, 0, 0, 0 },
    required_byte_filter: bool = false,
    required_byte_single: bool = false,
    required_byte: u8 = 0,
    /// Possible first consuming bytes, when a small complete set is known.
    first_bytes: [4]u64 = .{ 0, 0, 0, 0 },
    first_byte_filter: bool = false,

    pub fn newlineConvention(self: Meta) options.Newline {
        return @enumFromInt(self.newline);
    }
};

/// Length of the newline sequence at `pos`, or 0 when there is none.
/// For the CRLF convention a CR only counts when it is followed by LF
/// (the two-character sequence is preferred over its parts).
pub fn newlineLenAt(input: []const u8, pos: usize, convention: options.Newline) usize {
    if (pos >= input.len) return 0;
    const c = input[pos];
    return switch (convention) {
        .cr => if (c == '\r') 1 else 0,
        .lf => if (c == '\n') 1 else 0,
        .crlf => if (c == '\r' and pos + 1 < input.len and input[pos + 1] == '\n') 2 else 0,
        .anycrlf => if (c == '\r' and pos + 1 < input.len and input[pos + 1] == '\n')
            2
        else if (c == '\r' or c == '\n') 1 else 0,
        .any => if (c == '\r' and pos + 1 < input.len and input[pos + 1] == '\n')
            2
        else if (c == '\n' or c == '\r' or c == 0x0B or c == 0x0C or c == 0x85) 1 else 0,
        .nul => if (c == 0) 1 else 0,
    };
}

/// True when `pos` is immediately after a newline sequence.  For the CRLF
/// convention the whole sequence must precede `pos` (CR-LF is preferred
/// over the individual characters).
pub fn afterNewlineAt(input: []const u8, pos: usize, convention: options.Newline) bool {
    if (pos == 0 or pos > input.len) return false;
    const c = input[pos - 1];
    switch (convention) {
        .cr => return c == '\r',
        .lf => return c == '\n',
        .crlf => return pos >= 2 and input[pos - 2] == '\r' and c == '\n',
        .anycrlf => {
            if (pos >= 2 and input[pos - 2] == '\r' and c == '\n') return true;
            return c == '\r' or c == '\n';
        },
        .any => {
            if (pos >= 2 and input[pos - 2] == '\r' and c == '\n') return true;
            return c == '\n' or c == '\r' or c == 0x0B or c == 0x0C or c == 0x85;
        },
        .nul => return c == 0,
    }
}

/// True when the `.` / `\N` metacharacter must not match the character at
/// `pos`.  For the CRLF convention a CR still matches unless a LF follows
/// ("otherwise it matches all characters, including isolated CRs and LFs").
pub fn dotExcludes(input: []const u8, pos: usize, convention: options.Newline) bool {
    if (pos >= input.len) return false;
    const c = input[pos];
    return switch (convention) {
        .cr => c == '\r',
        .lf => c == '\n',
        .crlf => c == '\n' or (c == '\r' and pos + 1 < input.len and input[pos + 1] == '\n'),
        .anycrlf => c == '\r' or c == '\n',
        .any => c == '\n' or c == '\r' or c == 0x0B or c == 0x0C or c == 0x85,
        .nul => c == 0,
    };
}

/// Bytes that `.` can never match under a convention.  Conservative for
/// the CRLF convention (CR is listed as possibly matchable), which keeps
/// byte-set prefilters correct.
pub fn dotExcludedByteSet(convention: options.Newline) [4]u64 {
    var bits: [4]u64 = .{ 0, 0, 0, 0 };
    const addByte = struct {
        fn f(target: *[4]u64, byte: u8) void {
            target[byte / 64] |= @as(u64, 1) << @intCast(byte % 64);
        }
    }.f;
    switch (convention) {
        .cr => addByte(&bits, '\r'),
        .lf => addByte(&bits, '\n'),
        .crlf => addByte(&bits, '\n'), // CR only excluded before LF; keep it in
        .anycrlf => {
            addByte(&bits, '\r');
            addByte(&bits, '\n');
        },
        .any => {
            addByte(&bits, '\n');
            addByte(&bits, '\r');
            addByte(&bits, 0x0B);
            addByte(&bits, 0x0C);
            addByte(&bits, 0x85);
        },
        .nul => addByte(&bits, 0),
    }
    return bits;
}

/// Length of the `\R` match at `pos` under the pattern's BSR setting:
/// `(?>\r\n|\n|\x0b|\f|\r|\x85)` by default, `(?>\r\n|\n|\r)` with
/// `(*BSR_ANYCRLF)`.
pub fn backslashRLength(input: []const u8, pos: usize, bsr_anycrlf: bool) usize {
    if (pos >= input.len) return 0;
    const c = input[pos];
    if (c == '\r') {
        if (pos + 1 < input.len and input[pos + 1] == '\n') return 2;
        return 1;
    }
    if (bsr_anycrlf) return 0;
    if (c == '\n' or c == 0x0B or c == 0x0C or c == 0x85) return 1;
    return 0;
}

pub fn isWordByte(byte: u8) bool {
    if (byte >= 0x80) return false;
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

pub const Decoded = struct { cp: u21, len: u8 };

/// Decode one character at `pos`.  In byte mode a character is one byte; in
/// UTF mode it is one UTF-8 sequence.  Invalid UTF-8 yields null.
pub fn decodeAt(input: []const u8, pos: usize, utf: bool) ?Decoded {
    if (pos >= input.len) return null;
    const b0 = input[pos];
    if (!utf or b0 < 0x80) return .{ .cp = b0, .len = 1 };
    const len: u8 = if (b0 < 0xC0) return null else if (b0 < 0xE0) 2 else if (b0 < 0xF0) 3 else if (b0 < 0xF8) 4 else return null;
    if (pos + len > input.len) return null;
    var cp: u21 = switch (len) {
        2 => b0 & 0x1F,
        3 => b0 & 0x0F,
        4 => b0 & 0x07,
        else => unreachable,
    };
    var i: usize = 1;
    while (i < len) : (i += 1) {
        const b = input[pos + i];
        if (b & 0xC0 != 0x80) return null;
        cp = (cp << 6) | (b & 0x3F);
    }
    // Reject overlong encodings, surrogates and out-of-range values.
    const minimum: u21 = switch (len) {
        2 => 0x80,
        3 => 0x800,
        4 => 0x10000,
        else => unreachable,
    };
    if (cp < minimum or cp > 0x10FFFF) return null;
    if (cp >= 0xD800 and cp <= 0xDFFF) return null;
    return .{ .cp = cp, .len = len };
}

/// Decode the character that ends at `pos`.
pub fn prevAt(input: []const u8, pos: usize, utf: bool) ?Decoded {
    if (pos == 0 or pos > input.len) return null;
    if (!utf) return .{ .cp = input[pos - 1], .len = 1 };
    var start = pos - 1;
    var steps: usize = 0;
    while (start > 0 and (input[start] & 0xC0) == 0x80 and steps < 3) : (steps += 1) {
        start -= 1;
    }
    const d = decodeAt(input, start, true) orelse return null;
    if (start + d.len != pos) return null;
    return d;
}

/// Step back `count` characters from `pos`.
pub fn stepBack(input: []const u8, pos: usize, count: usize, utf: bool) ?usize {
    var p = pos;
    var remaining = count;
    while (remaining > 0) : (remaining -= 1) {
        const d = prevAt(input, p, utf) orelse return null;
        p -= d.len;
    }
    return p;
}

/// Case-fold a single character.  Byte mode uses ASCII folding only; UTF or
/// UCP mode uses the Unicode simple case folding table.
pub fn foldCp(cp: u21, utf: bool, ucp: bool) u21 {
    if (!utf and !ucp) {
        if (cp < 0x80) return std.ascii.toLower(@intCast(cp));
        return cp;
    }
    return unicode.foldCase(cp);
}

/// True when `cp` is a `\w` character under the given UCP setting.
pub fn isWordCp(cp: u21, ucp: bool) bool {
    if (!ucp) {
        return cp < 0x80 and isWordByte(@intCast(cp));
    }
    return unicode.isWord(cp);
}

fn isAnyNewline(cp: u21) bool {
    return cp == '\n' or cp == '\r' or cp == 0x0B or cp == 0x0C or
        cp == 0x85 or cp == 0x2028 or cp == 0x2029;
}

/// Code-point-aware variant of `newlineLenAt`.
pub fn newlineLenAtCp(input: []const u8, pos: usize, convention: options.Newline, utf: bool) usize {
    const d = decodeAt(input, pos, utf) orelse return 0;
    const cp = d.cp;
    return switch (convention) {
        .cr => if (cp == '\r') d.len else 0,
        .lf => if (cp == '\n') d.len else 0,
        .crlf => if (cp == '\r') blk: {
            const next = decodeAt(input, pos + d.len, utf) orelse break :blk 0;
            break :blk if (next.cp == '\n') d.len + next.len else 0;
        } else 0,
        .anycrlf => if (cp == '\r') blk: {
            const next = decodeAt(input, pos + d.len, utf) orelse break :blk d.len;
            break :blk if (next.cp == '\n') d.len + next.len else d.len;
        } else if (cp == '\n') d.len else 0,
        .any => if (cp == '\r') blk: {
            const next = decodeAt(input, pos + d.len, utf) orelse break :blk d.len;
            break :blk if (next.cp == '\n') d.len + next.len else d.len;
        } else if (isAnyNewline(cp)) d.len else 0,
        .nul => if (cp == 0) d.len else 0,
    };
}

/// Code-point-aware variant of `afterNewlineAt`.
pub fn afterNewlineAtCp(input: []const u8, pos: usize, convention: options.Newline, utf: bool) bool {
    if (pos == 0 or pos > input.len) return false;
    const prev = prevAt(input, pos, utf) orelse return false;
    switch (convention) {
        .cr => return prev.cp == '\r',
        .lf => return prev.cp == '\n',
        .crlf => {
            if (prev.cp != '\n') return false;
            const before = prevAt(input, pos - prev.len, utf) orelse return false;
            return before.cp == '\r';
        },
        .anycrlf => {
            if (prev.cp == '\r' or prev.cp == '\n') return true;
            return false;
        },
        .any => return isAnyNewline(prev.cp),
        .nul => return prev.cp == 0,
    }
}

/// Code-point-aware variant of `dotExcludes`.
pub fn dotExcludesCp(input: []const u8, pos: usize, convention: options.Newline, utf: bool) bool {
    const d = decodeAt(input, pos, utf) orelse return false;
    return switch (convention) {
        .cr => d.cp == '\r',
        .lf => d.cp == '\n',
        .crlf => d.cp == '\n' or (d.cp == '\r' and blk: {
            const next = decodeAt(input, pos + d.len, utf) orelse break :blk false;
            break :blk next.cp == '\n';
        }),
        .anycrlf => d.cp == '\r' or d.cp == '\n',
        .any => isAnyNewline(d.cp),
        .nul => d.cp == 0,
    };
}

/// Length of an extended grapheme cluster at `pos` (UAX #29).  In byte mode
/// a cluster is a single byte.
pub fn graphemeLen(input: []const u8, pos: usize, utf: bool) usize {
    const first = decodeAt(input, pos, utf) orelse return 0;
    if (!utf) return first.len;
    var end = pos + first.len;
    var prev_cp = first.cp;
    var prev_prop = unicode.graphemeBreakOf(first.cp);
    var ri_run: usize = if (prev_prop == .Regional_Indicator) 1 else 0;
    // Track a leading Extended_Pictographic run (GB11): ExtPict Extend* ZWJ.
    var pictographic_run = unicode.binaryMatches(first.cp, .extended_pictographic);
    while (end < input.len) {
        const d = decodeAt(input, end, utf) orelse break;
        const prop = unicode.graphemeBreakOf(d.cp);
        const join = blk: {
            if (prev_cp == '\r' and d.cp == '\n') break :blk true;
            if (prev_prop == .Control or prev_prop == .CR or prev_prop == .LF) break :blk false;
            if (prop == .Control or prop == .CR or prop == .LF) break :blk false;
            if (prev_prop == .L and (prop == .L or prop == .V or prop == .LV or prop == .LVT)) break :blk true;
            if ((prev_prop == .LV or prev_prop == .V) and (prop == .V or prop == .T)) break :blk true;
            if ((prev_prop == .LVT or prev_prop == .T) and prop == .T) break :blk true;
            if (prop == .Extend or prop == .SpacingMark or prop == .ZWJ) break :blk true;
            if (prev_prop == .Prepend) break :blk true;
            if (prev_cp == 0x200D and pictographic_run and
                unicode.binaryMatches(d.cp, .extended_pictographic)) break :blk true;
            if (prev_prop == .Regional_Indicator and prop == .Regional_Indicator and ri_run % 2 == 1) break :blk true;
            break :blk false;
        };
        if (!join) break;
        // Update the GB11 / RI state.
        if (prop == .Regional_Indicator) {
            ri_run += 1;
        } else {
            ri_run = 0;
        }
        if (prop == .ZWJ) {
            // Keep pictographic_run: GB11 needs the ZWJ followed by ExtPict.
        } else if (prop == .Extend) {
            // Still inside ExtPict Extend*.
        } else {
            pictographic_run = unicode.binaryMatches(d.cp, .extended_pictographic);
        }
        prev_cp = d.cp;
        prev_prop = prop;
        end += d.len;
    }
    return end - pos;
}

/// A borrowed view of a compiled program.
pub const View = struct {
    insts: []const Inst,
    classes: []const Class,
    ranges: []const Range,
    subs: []const Sub,
    conds: []const Cond,
    fast_repeats: []const FastRepeat,
    names: []const Name,
    names_blob: []const u8,
    verb_names: []const u8,
    prefix: []const u8,
    meta: Meta,

    pub fn captureCount(self: View) usize {
        return @as(usize, self.meta.group_count) + 1;
    }

    pub fn captureSlotCount(self: View) usize {
        return self.captureCount() * 2;
    }

    pub fn totalSlotCount(self: View) usize {
        return self.captureSlotCount() + @as(usize, self.meta.mark_count);
    }

    pub fn captureName(self: View, group: u32) ?[]const u8 {
        for (self.names) |entry| {
            if (entry.group == group) {
                return self.names_blob[entry.offset..][0..entry.len];
            }
        }
        return null;
    }

    pub fn captureIndex(self: View, name: []const u8) ?u32 {
        for (self.names) |entry| {
            const candidate = self.names_blob[entry.offset..][0..entry.len];
            if (std.mem.eql(u8, candidate, name)) return entry.group;
        }
        return null;
    }

    pub fn classRanges(self: View, class_index: u32) []const Range {
        const class = self.classes[class_index];
        return self.ranges[class.first..][0..class.count];
    }

    pub fn fastRepeatAt(self: View, pc: u32) ?FastRepeat {
        for (self.fast_repeats) |repeat| {
            if (repeat.start == pc) return repeat;
        }
        return null;
    }

    pub fn hasRequiredByte(self: View, input: []const u8, start: usize) bool {
        if (!self.meta.required_byte_filter) return true;
        if (start > input.len) return false;
        if (self.meta.required_byte_single) {
            return std.mem.findScalarPos(u8, input, start, self.meta.required_byte) != null;
        }
        for (input[start..]) |byte| {
            const word = self.meta.required_bytes[byte / 64];
            const bit: u6 = @intCast(byte % 64);
            if (((word >> bit) & 1) != 0) return true;
        }
        return false;
    }

    pub fn canStartWith(self: View, byte: u8) bool {
        if (!self.meta.first_byte_filter) return true;
        const word = self.meta.first_bytes[byte / 64];
        const bit: u6 = @intCast(byte % 64);
        return ((word >> bit) & 1) != 0;
    }
};

/// An owned program.  Slices were allocated with the allocator passed to
/// `compiler.compile`; `deinit` releases them unless the program lives in an
/// arena (in which case the arena owns everything).
pub const Program = struct {
    insts: []Inst,
    classes: []Class,
    ranges: []Range,
    subs: []Sub,
    conds: []Cond,
    fast_repeats: []FastRepeat,
    names: []Name,
    names_blob: []u8,
    verb_names: []u8,
    prefix: []u8,
    meta: Meta,

    pub fn view(self: *const Program) View {
        return .{
            .insts = self.insts,
            .classes = self.classes,
            .ranges = self.ranges,
            .subs = self.subs,
            .conds = self.conds,
            .fast_repeats = self.fast_repeats,
            .names = self.names,
            .names_blob = self.names_blob,
            .verb_names = self.verb_names,
            .prefix = self.prefix,
            .meta = self.meta,
        };
    }

    pub fn deinit(self: *Program, allocator: std.mem.Allocator) void {
        allocator.free(self.insts);
        allocator.free(self.classes);
        allocator.free(self.ranges);
        allocator.free(self.subs);
        allocator.free(self.conds);
        allocator.free(self.fast_repeats);
        allocator.free(self.names);
        allocator.free(self.names_blob);
        allocator.free(self.verb_names);
        allocator.free(self.prefix);
        self.* = undefined;
    }
};

