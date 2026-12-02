//! Unicode property lookup and UTF-8 helpers used by the pattern parser and
//! the matching engines.  The data tables live in `unicode_tables.zig` and
//! are generated from the Unicode Character Database (version 17.0.0).

const std = @import("std");
const t = @import("unicode_tables.zig");

pub const Category = t.Category;
pub const Script = t.Script;
pub const BidiClass = t.BidiClass;
pub const GraphemeBreak = t.GraphemeBreak;
pub const BinaryProperty = t.BinaryProperty;

pub const Range = extern struct { lo: u32, hi: u32 };

/// The resolved meaning of a `\p{...}` specification.
pub const Property = union(enum) {
    category: CategorySpec,
    script: ScriptSpec,
    binary: BinaryProperty,
    bidi: BidiClass,
};

pub const CategorySpec = union(enum) {
    exact: Category,
    /// A one-letter group such as `L`, `N`, `Z`.
    group: u8,
    /// `Lc` / `L&`: Lu, Ll or Lt.
    cased_letter,
};

pub const ScriptSpec = struct {
    script: Script,
    /// `scx:` / a bare script name (the default since PCRE2 10.40).
    extensions: bool,
};

/// Lower-case a property name and drop spaces, hyphens and underscores, as
/// required by Unicode "loose matching".
pub fn normalize(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
    var out = try allocator.alloc(u8, name.len);
    var n: usize = 0;
    for (name) |c| {
        if (c == ' ' or c == '\t' or c == '_' or c == '-') continue;
        out[n] = std.ascii.toLower(c);
        n += 1;
    }
    return out[0..n];
}

fn findCategory(name: []const u8) ?Category {
    for (t.general_category_names) |entry| {
        if (std.mem.eql(u8, entry.name, name)) return entry.cat;
    }
    return null;
}

fn findScript(name: []const u8) ?Script {
    for (t.script_names) |entry| {
        if (std.mem.eql(u8, entry.name, name)) return entry.script;
    }
    return null;
}

fn findBidi(name: []const u8) ?BidiClass {
    for (t.bidi_names) |entry| {
        if (std.mem.eql(u8, entry.name, name)) return entry.bidi;
    }
    return null;
}

fn findBinary(name: []const u8) ?BinaryProperty {
    for (t.binary_names) |entry| {
        if (std.mem.eql(u8, entry.name, name)) return entry.prop;
    }
    return null;
}

/// Resolve a `\p{...}` body (already stripped of the braces) into a
/// property, or null when the name is unknown.
pub fn resolveProperty(allocator: std.mem.Allocator, raw: []const u8) !?Property {
    const name = try normalize(allocator, raw);
    // Optional `type=value` / `type:value` prefix.
    var key: []const u8 = name;
    var value: []const u8 = name;
    if (std.mem.indexOfAny(u8, name, "=:")) |sep| {
        key = name[0..sep];
        value = name[sep + 1 ..];
    }
    if (std.mem.eql(u8, key, "gc") or std.mem.eql(u8, key, "generalcategory")) {
        if (try resolveCategory(value)) |cat| return .{ .category = cat };
        return null;
    }
    if (std.mem.eql(u8, key, "sc") or std.mem.eql(u8, key, "script")) {
        if (findScript(value)) |script| return .{ .script = .{ .script = script, .extensions = false } };
        return null;
    }
    if (std.mem.eql(u8, key, "scx") or std.mem.eql(u8, key, "scriptextensions")) {
        if (findScript(value)) |script| return .{ .script = .{ .script = script, .extensions = true } };
        return null;
    }
    if (std.mem.eql(u8, key, "bc") or std.mem.eql(u8, key, "bidiclass")) {
        if (findBidi(value)) |bidi| return .{ .bidi = bidi };
        return null;
    }
    // A bare value: general category, binary property, or script.
    if (try resolveCategory(name)) |cat| return .{ .category = cat };
    if (findBinary(name)) |prop| return .{ .binary = prop };
    if (findScript(name)) |script| return .{ .script = .{ .script = script, .extensions = true } };
    return null;
}

fn resolveCategory(name: []const u8) !?CategorySpec {
    if (std.mem.eql(u8, name, "lc") or std.mem.eql(u8, name, "l&")) {
        return .{ .cased_letter = {} };
    }
    if (name.len == 1) {
        const c = std.ascii.toUpper(name[0]);
        if (c == 'C' or c == 'L' or c == 'M' or c == 'N' or c == 'P' or c == 'S' or c == 'Z') {
            return .{ .group = c };
        }
        return null;
    }
    if (findCategory(name)) |cat| return .{ .exact = cat };
    return null;
}

fn categoryGroupLetter(cat: Category) u8 {
    return switch (cat) {
        .Cc, .Cf, .Cn, .Co, .Cs => 'C',
        .Ll, .Lm, .Lo, .Lt, .Lu => 'L',
        .Mc, .Me, .Mn => 'M',
        .Nd, .Nl, .No => 'N',
        .Pc, .Pd, .Pe, .Pf, .Pi, .Po, .Ps => 'P',
        .Sc, .Sk, .Sm, .So => 'S',
        .Zl, .Zp, .Zs => 'Z',
    };
}

fn categoryMatches(cat: Category, spec: CategorySpec) bool {
    return switch (spec) {
        .exact => |want| cat == want,
        .group => |letter| categoryGroupLetter(cat) == letter,
        .cased_letter => cat == .Lu or cat == .Ll or cat == .Lt,
    };
}

/// Tagged, non-expanded Unicode property member.  A class range with
/// `lo >= encoded_property_base` does not denote a code point span: it encodes
/// a `\p{...}` test directly, so large properties never have to be expanded
/// into hundreds of code point ranges (which exhausts Zig's comptime
/// interpreter for `z.regex(...)`).
///
/// Layout of `lo` (all real code points are <= 0x10FFFF):
///   bit 20        marker (always 1)
///   bit 19        negation (`\P` / `\p{^...}`)
///   bits 16..18   kind (see EncodedKind)
///   bits 0..15    kind-specific value
pub const encoded_property_base: u32 = 0x100000;

pub const EncodedKind = enum(u3) {
    binary,
    bidi,
    category_exact,
    category_group,
    category_cased,
    script,
    script_extensions,
};

pub fn encodeProperty(prop: Property, negated: bool) u32 {
    var kind: EncodedKind = undefined;
    var value: u16 = 0;
    switch (prop) {
        .binary => |p| {
            kind = .binary;
            value = @intFromEnum(p);
        },
        .bidi => |b| {
            kind = .bidi;
            value = @intFromEnum(b);
        },
        .category => |spec| switch (spec) {
            .exact => |cat| {
                kind = .category_exact;
                value = @intFromEnum(cat);
            },
            .group => |letter| {
                kind = .category_group;
                value = letter;
            },
            .cased_letter => kind = .category_cased,
        },
        .script => |spec| {
            kind = if (spec.extensions) .script_extensions else .script;
            value = @intFromEnum(spec.script);
        },
    }
    return encoded_property_base |
        (@as(u32, @intFromBool(negated)) << 19) |
        (@as(u32, @intFromEnum(kind)) << 16) |
        value;
}

pub fn isEncodedProperty(cp: u32) bool {
    return (cp & encoded_property_base) != 0;
}

/// Test a code point against a tagged property member (`lo` of a synthetic
/// range).  `icase` applies PCRE2 10.45's cased-letter rule: under caseless
/// matching, Lu/Ll/Lt/Lc property tests all match any cased letter.
pub fn encodedPropertyMatches(cp: u21, encoded: u32, icase: bool) bool {
    const negated = (encoded & (1 << 19)) != 0;
    const kind: EncodedKind = @enumFromInt(@as(u3, @truncate(encoded >> 16)));
    const value: u16 = @truncate(encoded);
    const hit = switch (kind) {
        .binary => binaryMatches(cp, @enumFromInt(value)),
        .bidi => bidiOf(cp) == @as(BidiClass, @enumFromInt(value)),
        .category_exact => blk: {
            const cat = @as(Category, @enumFromInt(value));
            if (icase and (cat == .Lu or cat == .Ll or cat == .Lt))
                break :blk casedLetter(categoryOf(cp));
            break :blk categoryOf(cp) == cat;
        },
        .category_group => categoryGroupLetter(categoryOf(cp)) == @as(u8, @truncate(value)),
        .category_cased => casedLetter(categoryOf(cp)),
        .script => scriptMatches(cp, @enumFromInt(value), false),
        .script_extensions => scriptMatches(cp, @enumFromInt(value), true),
    };
    // PCRE2 10.45: caseless matching expands only Lu/Ll/Lt/Lc property tests
    // to "any cased letter".  Other properties (scripts, binary properties)
    // are tested against the subject code point itself, with negation applied
    // after the expansion (verified against pcre2test).
    return if (negated) !hit else hit;
}

fn casedLetter(cat: Category) bool {
    return cat == .Lu or cat == .Ll or cat == .Lt;
}

/// Look up the general category of `cp`; unassigned code points are `Cn`.
pub fn categoryOf(cp: u21) Category {
    var lo: usize = 0;
    var hi: usize = t.cat_table.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const entry = t.cat_table[mid];
        if (cp < entry.lo) {
            hi = mid;
        } else if (cp > entry.hi) {
            lo = mid + 1;
        } else {
            return entry.cat;
        }
    }
    return .Cn;
}

pub fn scriptOf(cp: u21) Script {
    var lo: usize = 0;
    var hi: usize = t.script_table.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const entry = t.script_table[mid];
        if (cp < entry.lo) {
            hi = mid;
        } else if (cp > entry.hi) {
            lo = mid + 1;
        } else {
            return entry.script;
        }
    }
    // Code points absent from the script table have Script=Common (Zyyy)
    // in UCD; no Script value named `Unknown` exists in the generated enum.
    return .Common;
}

/// True when `cp` belongs to `script`, either by its basic script or (when
/// `extensions` is set) by a Script_Extensions entry.
pub fn scriptMatches(cp: u21, script: Script, extensions: bool) bool {
    if (scriptOf(cp) == script) return true;
    if (!extensions) return false;
    // scx_table is sorted by code point; scan the entries that cover cp.
    var lo: usize = 0;
    var hi: usize = t.scx_table.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (cp < t.scx_table[mid].lo) {
            hi = mid;
        } else {
            lo = mid + 1;
        }
    }
    // Entries are sorted by `lo`; walk backwards over the run that ends at cp.
    var i = lo;
    while (i > 0) {
        i -= 1;
        const entry = t.scx_table[i];
        if (entry.hi < cp) break;
        if (entry.lo <= cp and entry.script == script) return true;
    }
    return false;
}

pub fn bidiOf(cp: u21) BidiClass {
    var lo: usize = 0;
    var hi: usize = t.bidi_table.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const entry = t.bidi_table[mid];
        if (cp < entry.lo) {
            hi = mid;
        } else if (cp > entry.hi) {
            lo = mid + 1;
        } else {
            return entry.bidi;
        }
    }
    return .L;
}

pub fn graphemeBreakOf(cp: u21) GraphemeBreak {
    var lo: usize = 0;
    var hi: usize = t.gcb_table.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const entry = t.gcb_table[mid];
        if (cp < entry.lo) {
            hi = mid;
        } else if (cp > entry.hi) {
            lo = mid + 1;
        } else {
            return entry.prop;
        }
    }
    return .Other;
}

fn rangeContains(ranges: []const t.Range, cp: u21) bool {
    var lo: usize = 0;
    var hi: usize = ranges.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const entry = ranges[mid];
        if (cp < entry.lo) {
            hi = mid;
        } else if (cp > entry.hi) {
            lo = mid + 1;
        } else {
            return true;
        }
    }
    return false;
}

pub fn binaryMatches(cp: u21, prop: BinaryProperty) bool {
    const index = t.binary_index[@intFromEnum(prop)];
    return rangeContains(t.binary_ranges[index.first..][0..index.count], cp);
}

pub fn propertyMatches(cp: u21, prop: Property) bool {
    return switch (prop) {
        .category => |spec| categoryMatches(categoryOf(cp), spec),
        .script => |spec| scriptMatches(cp, spec.script, spec.extensions),
        .binary => |binary| binaryMatches(cp, binary),
        .bidi => |bidi| bidiOf(cp) == bidi,
    };
}

/// Simple Unicode case folding: the canonical folded form of `cp`.
pub fn foldCase(cp: u21) u21 {
    var lo: usize = 0;
    var hi: usize = t.case_fold.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const entry = t.case_fold[mid];
        if (cp < entry.cp) {
            hi = mid;
        } else if (cp > entry.cp) {
            lo = mid + 1;
        } else {
            return entry.to;
        }
    }
    return cp;
}

/// All code points that are case-equivalent to `cp` (including `cp`), or
/// null when `cp` has no case variants.
pub fn caseGroup(cp: u21) ?[]const u21 {
    var lo: usize = 0;
    var hi: usize = t.case_group.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const entry = t.case_group[mid];
        if (cp < entry.cp) {
            hi = mid;
        } else if (cp > entry.cp) {
            lo = mid + 1;
        } else {
            return t.case_group_data[entry.first..][0..entry.count];
        }
    }
    return null;
}

/// PCRE2 `\w` under UCP: L, N, Mn or Pc.
pub fn isWord(cp: u21) bool {
    return switch (categoryOf(cp)) {
        .Ll, .Lm, .Lo, .Lt, .Lu => true,
        .Nd, .Nl, .No => true,
        .Mn, .Pc => true,
        else => false,
    };
}

/// Append the code point ranges covered by `prop` to `out`.
pub fn appendRanges(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(Range),
    prop: Property,
) !void {
    switch (prop) {
        .category => |spec| {
            for (t.cat_table) |entry| {
                if (categoryMatches(entry.cat, spec)) {
                    try out.append(allocator, .{ .lo = entry.lo, .hi = entry.hi });
                }
            }
        },
        .script => |spec| {
            for (t.script_table) |entry| {
                if (entry.script == spec.script) {
                    try out.append(allocator, .{ .lo = entry.lo, .hi = entry.hi });
                }
            }
            if (spec.extensions) {
                for (t.scx_table) |entry| {
                    if (entry.script == spec.script) {
                        try out.append(allocator, .{ .lo = entry.lo, .hi = entry.hi });
                    }
                }
            }
        },
        .binary => |binary| {
            const index = t.binary_index[@intFromEnum(binary)];
            for (t.binary_ranges[index.first..][0..index.count]) |entry| {
                try out.append(allocator, .{ .lo = entry.lo, .hi = entry.hi });
            }
        },
        .bidi => |bidi| {
            for (t.bidi_table) |entry| {
                if (entry.bidi == bidi) {
                    try out.append(allocator, .{ .lo = entry.lo, .hi = entry.hi });
                }
            }
        },
    }
}
