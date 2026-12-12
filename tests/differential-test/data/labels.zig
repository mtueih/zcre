//! English presentation layer for the differential catalog: the eighteen
//! category names and, for every case, the short syntax-point label the
//! report's failure tables show.
//!
//! Both tables are index-aligned with `patterns.zig` — same order, same
//! lengths — so the catalog itself carries no human-readable text at all.
//! The alignment is enforced at comptime below: a case added without a label
//! fails the build instead of rendering a blank cell.
//!
//! The Chinese counterpart, `labels.zh-CN.zig`, has exactly the same shape.

const std = @import("std");
const patterns = @import("patterns.zig");

/// Category names in overview-page order, index-aligned with `patterns.groups`.
pub const category_names = [patterns.groups.len][]const u8{
    "Literals and escapes",
    "Character types",
    "Unicode properties and graphemes",
    "Character classes",
    "Anchors and boundaries",
    "Dot and newline handling",
    "Groups and capturing",
    "Quantifiers and atomic groups",
    "Back-references",
    "Assertions",
    "Recursion and subroutine calls",
    "Conditional groups",
    "Comments and extended mode",
    "Inline options",
    "Backtracking control verbs",
    "Callouts",
    "Script runs and substring scanning",
    "Start-of-pattern settings",
};

/// Per-case syntax-point labels, index-aligned with each `patterns` sub-array.
pub const syntax = [patterns.groups.len][]const []const u8{
    // 1. Literals and escapes
    &.{
        "literal text",
        "escaped metacharacters",
        "\\Q...\\E literal quoting",
        "empty \\Q\\E keeps quantifiability",
        "\\a alarm (BEL)",
        "\\e escape (ESC)",
        "\\f form feed",
        "\\n newline",
        "\\r carriage return",
        "\\t tab",
        "\\cX control character",
        "\\xhh hex escape",
        "\\x{...} codepoint escape",
        "\\o{...} octal escape",
        "\\N{U+...} named codepoint",
        "\\0 octal requires digits",
        "\\F rejected by PCRE2",
        "\\l rejected by PCRE2",
        "\\L rejected by PCRE2",
        "\\u without ALT_BSUX rejected",
        "\\U without ALT_BSUX rejected",
    },
    // 2. Character types
    &.{
        "\\d digits",
        "\\D non-digits",
        "\\s whitespace",
        "\\S non-whitespace",
        "\\w word characters",
        "\\W non-word characters",
        "\\h horizontal whitespace",
        "\\H non-horizontal whitespace",
        "\\v vertical whitespace",
        "\\V non-vertical whitespace",
        "\\R any line break",
        "\\N not a newline",
    },
    // 3. Unicode properties and graphemes
    &.{
        "\\p{L} general category",
        "\\P{L} negated property",
        "\\p{^L} caret negation",
        "\\pL single-letter form",
        "\\p{Lu} subcategory",
        "\\p{scx:...} script extension",
        "\\p{sc=...} script equals form",
        "\\p{sc=Ahom} supplementary-plane script",
        "\\X grapheme cluster",
        "\\C single code unit",
    },
    // 4. Character classes
    &.{
        "character set",
        "negated set",
        "range",
        "escape inside class",
        "mixed escape and range",
        "\\b backspace inside class",
        "\\Q...\\E inside class",
        "hex escape inside class",
        "orphan \\E inside class",
        "POSIX alpha",
        "negated POSIX class",
        "POSIX alnum",
        "POSIX ascii",
        "POSIX blank",
        "POSIX cntrl",
        "POSIX digit",
        "POSIX graph",
        "POSIX lower",
        "POSIX print",
        "POSIX punct",
        "POSIX space",
        "POSIX upper",
        "POSIX word",
        "POSIX xdigit",
        "BSD word-start class",
        "BSD word-end class",
        "(?[...]) union",
        "(?[...]) intersection",
        "(?[...]) subtraction",
        "(?[...]) complement",
        "collating element rejected",
        "equivalence class rejected",
        "\\N inside class rejected",
        "\\A inside class rejected",
        "\\k inside class (PCRE2 accepts)",
        "\\B inside class (PCRE2 rejects)",
    },
    // 5. Anchors and boundaries
    &.{
        "^ start of subject/line",
        "$ end of subject/line",
        "\\A absolute start",
        "\\z absolute end",
        "\\Z end before final newline",
        "\\G first matching position",
        "\\b word boundary",
        "\\B non-boundary",
        "\\K resets match start",
    },
    // 6. Dot and newline handling
    &.{
        ". excludes newline",
        "(*CR) newline convention",
        "(*LF) newline convention",
        "(*CRLF) newline convention",
        "(*ANYCRLF) newline convention",
        "(*ANY) newline convention",
        "(*NUL) NUL-terminated subject",
        "(*BSR_ANYCRLF) \\R restriction",
        "(*BSR_UNICODE) \\R Unicode breaks",
    },
    // 7. Groups and capturing
    &.{
        "numbered captures",
        "optional capture unset",
        "repeated capture keeps last",
        "non-capturing group",
        "(?<name>...) named capture",
        "(?'name'...) named capture",
        "(?P<name>...) Python-style name",
        "(?|...) branch reset",
        "alternation",
        "leftmost-first branch order",
        "empty alternative",
        "nested captures",
    },
    // 8. Quantifiers and atomic groups
    &.{
        "* zero or more",
        "+ one or more",
        "? optional",
        "{n,m} bounded repeat",
        "{n} exact repeat",
        "{n,} open repeat",
        "{,m} upper-only repeat",
        "*? lazy star",
        "+? lazy plus",
        "?? lazy optional",
        "{n,m}? lazy bounded",
        "{,m}? lazy upper-only",
        "{,m}+ possessive upper-only",
        "*+ possessive star",
        "++ possessive plus",
        "?+ possessive optional",
        "{n,m}+ possessive bounded",
        "group repeat",
        "(?>...) atomic group",
        "(*atomic:...) verb form",
        "nullable loop terminates",
        "lazy nullable nested repeat",
    },
    // 9. Back-references
    &.{
        "\\1 numbered backref",
        "\\g{-1} relative backref",
        "\\g{+1} forward backref",
        "\\g{name} named backref",
        "\\k<name> named backref",
        "\\k{name} named backref",
        "\\k'name' named backref",
        "(?P=name) Python backref",
    },
    // 10. Assertions
    &.{
        "(?=...) lookahead",
        "(?!...) negative lookahead",
        "(?<=...) lookbehind",
        "(?<!...) negative lookbehind",
        "variable-width lookbehind",
        "(*pla:...) long lookahead",
        "(*nla:...) long negative lookahead",
        "(*plb:...) long lookbehind",
        "(*nlb:...) long negative lookbehind",
        "(*positive_lookahead:...) full name",
        "(*negative_lookahead:...) full name",
        "(*positive_lookbehind:...) full name",
        "(*negative_lookbehind:...) full name",
        "(*naplb:...) non-atomic lookbehind",
        "(?<*...) non-atomic lookbehind",
        "non-atomic lookahead full name",
        "non-atomic lookbehind full name",
        "non-atomic lookahead capture change",
        "(?*...) non-atomic lookahead",
    },
    // 11. Recursion and subroutine calls
    &.{
        "(?R) whole-pattern recursion",
        "(?1) group recursion",
        "(?+1) relative subroutine call",
        "(?-1) relative subroutine call",
        "(?&name) subroutine call",
        "(?P>name) subroutine call",
        "\\g<name> subroutine call",
        "\\g'name' subroutine call",
        "\\g<n> numbered subroutine",
        "optional recursion",
    },
    // 12. Conditional groups
    &.{
        "(?(n)...) number condition",
        "(?(name)...) name condition",
        "(?(<name>)...) angle-name condition",
        "(?('name')...) quote-name condition",
        "(?(-1)...) relative condition",
        "(?(R)...) recursion condition",
        "(?(Rn)...) specific recursion condition",
        "(?(R&name)...) named recursion condition",
        "(?(VERSION>=...)) version condition",
        "(?(VERSION=...)) version equality",
        "assertion condition",
        "lookbehind condition",
        "(?(?Cn)...) callout condition",
    },
    // 13. Comments and extended mode
    &.{
        "(?#...) comment",
        "(?x) extended mode",
        "(?xx) extra-extended mode",
    },
    // 14. Inline options
    &.{
        "(?i) caseless",
        "(?i:...) scoped flag",
        "(?m) multiline",
        "(?s) dotall",
        "(?U) ungreedy swap",
        "(?n) no auto-capture",
        "(?J) duplicate names",
        "(?-i:...) flag removal",
        "(?^) reset to defaults",
        "(?^:...) scoped reset",
        "(?aW) ASCII-restrict \\w",
        "(?r) caseless restrict",
        "(?aD) ASCII-restrict \\d",
        "(?aP) ASCII-restrict properties",
        "(?aS) ASCII-restrict \\s",
        "(?aT) ASCII-restrict POSIX",
    },
    // 15. Backtracking control verbs
    &.{
        "(*ACCEPT) early success",
        "(*ACCEPT:name) mark on accept",
        "(*F) fail shorthand",
        "(*FAIL:name) forced failure",
        "(*COMMIT) no restart",
        "(*COMMIT:name)",
        "(*PRUNE) prune at position",
        "(*PRUNE:name)",
        "(*SKIP) advance start",
        "(*SKIP:name)",
        "(*THEN) next alternative",
        "(*THEN:name)",
        "(*MARK:name) record mark",
        "(*:name) MARK shorthand",
        "\\Q\\E inside verb name",
        "literal backslash-n in verb name",
        "bare (*MARK) rejected",
    },
    // 16. Callouts
    &.{
        "(?Cn) numeric callout",
        "(?C) default callout",
        "(?C'string') callout",
        "(?C\"string\") callout",
        "(?C`string`) callout",
        "(?C^string^) callout",
        "(?C%string%) callout",
        "(?C#string#) callout",
        "(?C$string$) callout",
        "(?C{string}) callout",
    },
    // 17. Script runs and substring scanning
    &.{
        "(*sr:...) script run",
        "(*asr:...) atomic script run",
        "(*script_run:...) long form",
        "(*atomic_script_run:...) long form",
        "(*scs:...) scan substring",
        "(*scan_substring:...) long form",
    },
    // 18. Start-of-pattern settings
    &.{
        "(*UTF) UTF mode",
        "(*UTF8) alias",
        "(*UCP) Unicode \\w",
        "(*UCP) Unicode \\s",
        "(*UCP) Unicode POSIX",
        "(*NOTEMPTY) forbid empty match",
        "(*NOTEMPTY_ATSTART) forbid empty at start",
        "(*CASELESS_RESTRICT) restrict folding",
        "(*TURKISH_CASING) dotted/dotless i",
    },
};

pub fn categoryName(category: usize) []const u8 {
    return category_names[category];
}

/// What `patterns.groups[category][case]` exercises, in a few words.
pub fn syntaxOf(category: usize, case: usize) []const u8 {
    return syntax[category][case];
}

comptime {
    if (category_names.len != patterns.groups.len) {
        @compileError("labels.zig: category_names is not aligned with patterns.groups");
    }
    for (patterns.groups, syntax, 0..) |group, labels, category| {
        if (group.len != labels.len) @compileError(std.fmt.comptimePrint(
            "labels.zig: category {d} has {d} cases but {d} labels",
            .{ category, group.len, labels.len },
        ));
    }
}
