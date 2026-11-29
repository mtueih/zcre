//! Bytecode program representation shared by compile-time and runtime
//! compiled regular expressions.

const std = @import("std");

pub const Op = enum(u8) {
    /// Match one literal byte.  `x` is the byte; `y & 1` is ASCII case fold.
    literal,
    /// Match one byte from a character class.  `x` is the class index;
    /// `y & 1` is ASCII case fold.
    class,
    /// Match any byte.  `y & 1` means dot-all (include `\n`).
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
    lo: u8,
    hi: u8,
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
};

pub const Sub = extern struct {
    start: u32,
    end: u32,
    kind: SubKind,
    /// Fixed byte width for look-behind; zero for the other kinds.
    width: u32,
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
    /// A byte set guaranteed to occur in every non-empty match, when a small
    /// enough set can be derived statically.
    required_bytes: [4]u64 = .{ 0, 0, 0, 0 },
    required_byte_filter: bool = false,
    required_byte_single: bool = false,
    required_byte: u8 = 0,
    /// Possible first consuming bytes, when a small complete set is known.
    first_bytes: [4]u64 = .{ 0, 0, 0, 0 },
    first_byte_filter: bool = false,
};

/// A borrowed view of a compiled program.
pub const View = struct {
    insts: []const Inst,
    classes: []const Class,
    ranges: []const Range,
    subs: []const Sub,
    fast_repeats: []const FastRepeat,
    names: []const Name,
    names_blob: []const u8,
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
    fast_repeats: []FastRepeat,
    names: []Name,
    names_blob: []u8,
    prefix: []u8,
    meta: Meta,

    pub fn view(self: *const Program) View {
        return .{
            .insts = self.insts,
            .classes = self.classes,
            .ranges = self.ranges,
            .subs = self.subs,
            .fast_repeats = self.fast_repeats,
            .names = self.names,
            .names_blob = self.names_blob,
            .prefix = self.prefix,
            .meta = self.meta,
        };
    }

    pub fn deinit(self: *Program, allocator: std.mem.Allocator) void {
        allocator.free(self.insts);
        allocator.free(self.classes);
        allocator.free(self.ranges);
        allocator.free(self.subs);
        allocator.free(self.fast_repeats);
        allocator.free(self.names);
        allocator.free(self.names_blob);
        allocator.free(self.prefix);
        self.* = undefined;
    }
};

pub fn isWordByte(byte: u8) bool {
    if (byte >= 0x80) return false;
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}
