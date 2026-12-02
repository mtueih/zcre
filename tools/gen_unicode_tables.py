#!/usr/bin/env python3
"""Generate `src/unicode_tables.zig` from the Unicode Character Database.

The tables target Unicode 17.0.0, the version built into PCRE2 10.48+ (the
differential-suite oracle for zcre is pinned to PCRE2 10.49).  The data files
are read from a cache directory (default: tools/.ucd) and downloaded from
unicode.org when absent.  The cache is keyed by file name only: when bumping
UNICODE_VERSION, delete the cache first or stale data will be reused.

Run from the repository root:

    python tools/gen_unicode_tables.py
"""

import os
import sys
import urllib.request

UNICODE_VERSION = "17.0.0"
BASE = f"https://www.unicode.org/Public/{UNICODE_VERSION}/ucd"
FILES = [
    "UnicodeData.txt",
    "Scripts.txt",
    "ScriptExtensions.txt",
    "PropList.txt",
    "DerivedCoreProperties.txt",
    "extracted/DerivedBidiClass.txt",
    "auxiliary/GraphemeBreakProperty.txt",
    "emoji/emoji-data.txt",
    "CaseFolding.txt",
    "PropertyValueAliases.txt",
]

CACHE = os.path.join(os.path.dirname(__file__), ".ucd")
OUT = os.path.join(os.path.dirname(__file__), "..", "src", "unicode_tables.zig")


def fetch(name):
    path = os.path.join(CACHE, name)
    if os.path.exists(path):
        return path
    os.makedirs(os.path.dirname(path), exist_ok=True)
    url = f"{BASE}/{name}"
    print(f"downloading {url}")
    urllib.request.urlretrieve(url, path)
    return path


def parse_properties(name):
    """Return {property_name: [(lo, hi), ...]} from a UCD property file."""
    result = {}
    with open(fetch(name), encoding="utf-8") as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            fields = [x.strip() for x in line.split(";")]
            if len(fields) < 2:
                continue
            cps, prop = fields[0], fields[1]
            if ".." in cps:
                lo, hi = cps.split("..")
            else:
                lo = hi = cps
            result.setdefault(prop, []).append((int(lo, 16), int(hi, 16)))
    return result


def merge(ranges):
    ranges = sorted(ranges)
    out = []
    for lo, hi in ranges:
        if out and lo <= out[-1][1] + 1:
            out[-1] = (out[-1][0], max(out[-1][1], hi))
        else:
            out.append((lo, hi))
    return out


def hexint(value):
    return int(value, 16) if value.strip() else 0


def parse_unicode_data():
    """Return {cp: (category, simple_upper, simple_lower)}."""
    cats = {}
    prev = None
    with open(fetch("UnicodeData.txt"), encoding="utf-8") as f:
        for line in f:
            fields = line.split(";")
            if len(fields) < 15:
                continue
            cp = int(fields[0], 16)
            cat = fields[2]
            if cat.endswith(", First>"):
                prev = (cp, cat[:-8])
                continue
            if cat.endswith(", Last>") and prev:
                start, first_cat = prev
                for c in range(start, cp + 1):
                    cats[c] = (first_cat, 0, 0)
                prev = None
                continue
            if cat != "Cn":
                cats[cp] = (cat, hexint(fields[12]), hexint(fields[13]))
    return cats


def parse_script_aliases():
    """Map 4-letter script aliases to their long names."""
    aliases = {}
    for line in open(fetch("PropertyValueAliases.txt"), encoding="utf-8"):
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        fields = [x.strip() for x in line.split(";")]
        if len(fields) >= 3 and fields[0] == "sc":
            aliases[fields[1]] = fields[2]
    return aliases


def cat_ranges(cats):
    """Build sorted (lo, hi, category) ranges; gaps are Cn."""
    entries = sorted(cats.items())
    out = []
    for cp, (cat, _, _) in entries:
        if out and out[-1][2] == cat and cp == out[-1][1] + 1:
            out[-1] = (out[-1][0], cp, cat)
        else:
            out.append((cp, cp, cat))
    return out


def main():
    cats = parse_unicode_data()
    cat_table = cat_ranges(cats)

    scripts = parse_properties("Scripts.txt")
    script_ranges = []
    for script, ranges in scripts.items():
        for lo, hi in merge(ranges):
            script_ranges.append((lo, hi, script))
    script_ranges.sort()

    scx = parse_properties("ScriptExtensions.txt")
    script_aliases = parse_script_aliases()
    scx_entries = []
    for names, ranges in scx.items():
        for alias in names.split():
            long_name = script_aliases.get(alias, alias)
            for lo, hi in merge(ranges):
                scx_entries.append((lo, hi, long_name))
    scx_entries.sort()

    bidi = parse_properties("extracted/DerivedBidiClass.txt")
    bidi_ranges = []
    for cls, ranges in bidi.items():
        for lo, hi in merge(ranges):
            bidi_ranges.append((lo, hi, cls))
    bidi_ranges.sort()

    # Binary properties: map a PCRE2 property to its UCD source.
    derived = parse_properties("DerivedCoreProperties.txt")
    proplist = parse_properties("PropList.txt")
    emoji = parse_properties("emoji/emoji-data.txt")

    def src(table, name):
        if name not in table:
            return []
        return merge(table[name])

    binary = {}
    for name in (
        "Alphabetic", "Cased", "Case_Ignorable", "Changes_When_Casefolded",
        "Changes_When_Casemapped", "Changes_When_Lowercased",
        "Changes_When_Titlecased", "Changes_When_Uppercased",
        "Default_Ignorable_Code_Point", "ID_Continue", "ID_Start",
        "Lowercase", "Uppercase", "XID_Continue", "XID_Start",
        "ID_Compat_Math_Start", "ID_Compat_Math_Continue",
        "Indic_Conjunct_Break",
    ):
        binary[name.lower()] = src(derived, name)
    for name in (
        "Bidi_Control", "Bidi_Mirrored", "Dash", "Deprecated", "Diacritic",
        "Extender", "Grapheme_Base", "Grapheme_Extend", "Grapheme_Link",
        "Hex_Digit", "ID_Compat_Math_Start", "ID_Compat_Math_Continue",
        "IDS_Binary_Operator", "IDS_Trinary_Operator", "IDS_Unary_Operator",
        "Ideographic", "Join_Control", "Logical_Order_Exception", "Math",
        "Modifier_Combining_Mark", "Noncharacter_Code_Point",
        "Pattern_Syntax", "Pattern_White_Space",
        "Prepended_Concatenation_Mark", "Quotation_Mark", "Radical",
        "Regional_Indicator", "Sentence_Terminal", "Soft_Dotted",
        "Terminal_Punctuation", "Unified_Ideograph", "Variation_Selector",
        "White_Space",
    ):
        key = name.lower()
        if key not in binary or not binary[key]:
            binary[key] = src(proplist, name)
    for name in (
        "Emoji", "Emoji_Component", "Emoji_Modifier", "Emoji_Modifier_Base",
        "Emoji_Presentation", "Extended_Pictographic",
    ):
        binary[name.lower()] = src(emoji, name)

    # PCRE2's own special properties.
    all_cps = merge([(0, 0x10FFFF)])
    binary["any"] = all_cps
    letters = merge([r for r in derived.get("Alphabetic", [])])
    nd = merge([(lo, hi) for lo, hi, c in cat_table if c == "Nd"])
    n_any = merge([(lo, hi) for lo, hi, c in cat_table if c.startswith("N")])
    binary["xan"] = merge(letters + n_any)
    ws = merge([(lo, hi) for lo, hi, c in cat_table if c.startswith("Z")])
    binary["xps"] = merge(ws + [(0x09, 0x0D)])
    binary["xsp"] = binary["xps"]
    mn = merge([(lo, hi) for lo, hi, c in cat_table if c == "Mn"])
    pc = merge([(lo, hi) for lo, hi, c in cat_table if c == "Pc"])
    binary["xwd"] = merge(binary["xan"] + mn + pc)
    binary["xuc"] = merge([(0x24, 0x24), (0x40, 0x40), (0x60, 0x60), (0xA0, 0xD7FF), (0xE000, 0x10FFFF)])
    binary["ascii"] = [(0, 0x7F)]
    binary["asciihexdigit"] = [(0x30, 0x39), (0x41, 0x46), (0x61, 0x66)]
    binary["xdigit"] = binary["asciihexdigit"]
    binary["digit"] = nd
    binary["space"] = binary.get("whitespace", binary["xps"])
    binary["word"] = binary["xwd"]
    binary["alnum"] = binary["xan"]
    binary["alpha"] = binary["alphabetic"]
    binary["lower"] = binary["lowercase"]
    binary["upper"] = binary["uppercase"]
    binary["punct"] = merge([(lo, hi) for lo, hi, c in cat_table if c.startswith("P")])
    binary["graph"] = merge(
        [(lo, hi) for lo, hi, c in cat_table if not (c in ("Zs", "Zl", "Zp", "Cc", "Cn", "Cs"))]
    )
    binary["print"] = merge(
        [(lo, hi) for lo, hi, c in cat_table if not (c in ("Zl", "Zp", "Cc", "Cn", "Cs"))]
    )
    binary["cntrl"] = merge([(lo, hi) for lo, hi, c in cat_table if c == "Cc"])
    binary["blank"] = merge(ws + [(0x09, 0x09)])

    # Case folding (simple: status C and S).
    fold = {}
    with open(fetch("CaseFolding.txt"), encoding="utf-8") as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            fields = [x.strip() for x in line.split(";")]
            if len(fields) < 3:
                continue
            cp = int(fields[0], 16)
            status = fields[1]
            if status in ("C", "S"):
                fold[cp] = int(fields[2], 16)
    # Reverse fold so uppercase and lowercase both map to a canonical form.
    reverse = {}
    for cp, target in fold.items():
        reverse.setdefault(target, []).append(cp)
    for target, cps in reverse.items():
        for cp in cps:
            if cp not in fold:
                fold[cp] = target
    fold_entries = sorted(fold.items())

    # Case-equivalence groups (connected components of the folding relation)
    # for case-insensitive class matching.
    parent = {}

    def find(x):
        parent.setdefault(x, x)
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a, b):
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[ra] = rb

    for cp, target in fold.items():
        union(cp, target)
    groups = {}
    for cp in list(parent):
        groups.setdefault(find(cp), []).append(cp)
    group_entries = []
    group_data = []
    for members in groups.values():
        members = sorted(members)
        if len(members) < 2:
            continue
        first = len(group_data)
        group_data.extend(members)
        for cp in members:
            group_entries.append((cp, first, len(members)))
    group_entries.sort()

    # Grapheme break properties.
    gcb = parse_properties("auxiliary/GraphemeBreakProperty.txt")
    gcb_ranges = []
    for prop, ranges in gcb.items():
        for lo, hi in merge(ranges):
            gcb_ranges.append((lo, hi, prop))
    gcb_ranges.sort()

    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        w = f.write
        w("//! Unicode tables for PCRE2-compatible property matching.\n")
        w("//! Generated by tools/gen_unicode_tables.py from Unicode ")
        w(UNICODE_VERSION)
        w(" data.  Do not edit by hand.\n\n")
        w("pub const Range = struct { lo: u21, hi: u21 };\n")
        w("pub const CatRange = struct { lo: u21, hi: u21, cat: Category };\n")
        w("pub const ScriptRange = struct { lo: u21, hi: u21, script: Script };\n")
        w("pub const ScxEntry = struct { lo: u21, hi: u21, script: Script };\n")
        w("pub const BidiRange = struct { lo: u21, hi: u21, bidi: BidiClass };\n")
        w("pub const GcbRange = struct { lo: u21, hi: u21, prop: GraphemeBreak };\n\n")

        cats_order = [
            "Cc", "Cf", "Cn", "Co", "Cs", "Ll", "Lm", "Lo", "Lt", "Lu",
            "Mc", "Me", "Mn", "Nd", "Nl", "No", "Pc", "Pd", "Pe", "Pf",
            "Pi", "Po", "Ps", "Sc", "Sk", "Sm", "So", "Zl", "Zp", "Zs",
        ]
        w("pub const Category = enum(u8) { " + ", ".join(cats_order) + " };\n\n")

        script_names = sorted(scripts.keys())
        w("pub const Script = enum(u8) { " + ", ".join(script_names) + " };\n\n")

        bidi_names = sorted(bidi.keys())
        w("pub const BidiClass = enum(u8) { " + ", ".join(bidi_names) + " };\n\n")

        gcb_names = ["Other"] + sorted(gcb.keys())
        w("pub const GraphemeBreak = enum(u8) { " + ", ".join(gcb_names) + " };\n\n")

        w("pub const cat_table = [_]CatRange{\n")
        for lo, hi, cat in cat_table:
            w(f"    .{{ .lo = 0x{lo:X}, .hi = 0x{hi:X}, .cat = .{cat} }},\n")
        w("};\n\n")

        w("pub const script_table = [_]ScriptRange{\n")
        for lo, hi, script in script_ranges:
            w(f"    .{{ .lo = 0x{lo:X}, .hi = 0x{hi:X}, .script = .{script} }},\n")
        w("};\n\n")

        w("pub const scx_table = [_]ScxEntry{\n")
        for lo, hi, alias in scx_entries:
            if alias not in scripts:
                continue
            w(f"    .{{ .lo = 0x{lo:X}, .hi = 0x{hi:X}, .script = .{alias} }},\n")
        w("};\n\n")

        w("pub const bidi_table = [_]BidiRange{\n")
        for lo, hi, cls in bidi_ranges:
            w(f"    .{{ .lo = 0x{lo:X}, .hi = 0x{hi:X}, .bidi = .{cls} }},\n")
        w("};\n\n")

        w("pub const gcb_table = [_]GcbRange{\n")
        for lo, hi, prop in gcb_ranges:
            w(f"    .{{ .lo = 0x{lo:X}, .hi = 0x{hi:X}, .prop = .{prop} }},\n")
        w("};\n\n")

        binary_names = sorted(binary.keys())
        w("pub const BinaryProperty = enum(u16) { " + ", ".join(binary_names) + " };\n\n")
        flat = []
        index = []
        for name in binary_names:
            ranges = merge(binary[name])
            first = len(flat)
            for lo, hi in ranges:
                flat.append((lo, hi))
            index.append((name, first, len(ranges)))
        w("pub const binary_ranges = [_]Range{\n")
        for lo, hi in flat:
            w(f"    .{{ .lo = 0x{lo:X}, .hi = 0x{hi:X} }},\n")
        w("};\n\n")
        w("pub const binary_index = [_]struct { first: u32, count: u32 }{\n")
        for _, first, count in index:
            w(f"    .{{ .first = {first}, .count = {count} }},\n")
        w("};\n\n")

        w("pub const case_fold = [_]struct { cp: u21, to: u21 }{\n")
        for cp, to in fold_entries:
            w(f"    .{{ .cp = 0x{cp:X}, .to = 0x{to:X} }},\n")
        w("};\n\n")

        w("pub const case_group_data = [_]u21{")
        for i, cp in enumerate(group_data):
            if i % 16 == 0:
                w("\n    ")
            w(f"0x{cp:X}, ")
        w("\n};\n\n")
        w("pub const case_group = [_]struct { cp: u21, first: u32, count: u32 }{\n")
        for cp, first, count in group_entries:
            w(f"    .{{ .cp = 0x{cp:X}, .first = {first}, .count = {count} }},\n")
        w("};\n\n")

        # Name tables, lower-cased and stripped for loose matching.
        def norm(s):
            return "".join(c for c in s.lower() if c not in " _-")

        w("pub const general_category_names = [_]struct { name: []const u8, cat: Category }{\n")
        for cat in cats_order:
            w(f'    .{{ .name = "{norm(cat)}", .cat = .{cat} }},\n')
        w("};\n\n")

        w("pub const script_names = [_]struct { name: []const u8, script: Script }{\n")
        for script in script_names:
            w(f'    .{{ .name = "{norm(script)}", .script = .{script} }},\n')
        alias_pairs = sorted(
            (alias, long_name)
            for alias, long_name in script_aliases.items()
            if long_name in script_names
        )
        for alias, long_name in alias_pairs:
            w(f'    .{{ .name = "{norm(alias)}", .script = .{long_name} }},\n')
        w("};\n\n")

        w("pub const bidi_names = [_]struct { name: []const u8, bidi: BidiClass }{\n")
        for cls in bidi_names:
            w(f'    .{{ .name = "{norm(cls)}", .bidi = .{cls} }},\n')
        w("};\n\n")

        w("pub const binary_names = [_]struct { name: []const u8, prop: BinaryProperty }{\n")
        for name in binary_names:
            w(f'    .{{ .name = "{norm(name)}", .prop = .{name} }},\n')
        w("};\n\n")

    print(f"wrote {OUT}")


if __name__ == "__main__":
    main()
