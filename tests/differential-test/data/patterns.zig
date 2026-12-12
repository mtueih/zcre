//! Hand-written pattern + input catalog for differential testing against PCRE2.
//!
//! Organisation mirrors the website's Syntax Overview page: eighteen
//! categories, each a separate sub-array. A pattern belongs to exactly ONE
//! category — the one whose syntax it exercises; patterns mixing constructs
//! from several categories are simplified or dropped rather than duplicated.
//!
//! Pure data: no support status, no expected outcome, no prose. The runner
//! compiles every pattern through both engines and reports what happens.
//! Human-readable text — the category names and the per-case syntax-point
//! labels — lives in the presentation layer, `labels.zig` (en) /
//! `labels.zh-CN.zig`, index-aligned with `groups` and with each sub-array.
//!
//! A Case is a pattern string and its inputs. Every option needed by these
//! cases has an inline spelling (`(*UTF)`, `(?i)`, …), so no external
//! compile-option field exists. Inputs carry text plus a match mode.

pub const Mode = enum { search, full };

pub const Input = struct {
    text: []const u8,
    mode: Mode = .search,
};

pub const Case = struct {
    pattern: []const u8,
    inputs: []const Input,
};

// ---------------------------------------------------------------------
// 1. Literals and escapes
// ---------------------------------------------------------------------
pub const literals_and_escapes = [_]Case{
    .{ .pattern = "abc", .inputs = &.{
        .{ .text = "abc", .mode = .full },
        .{ .text = "xabcy" },
        .{ .text = "abd" },
    } },
    .{ .pattern = "\\.\\*\\+\\?", .inputs = &.{
        .{ .text = ".*+?", .mode = .full },
        .{ .text = "abc" },
    } },
    .{ .pattern = "\\Qa.b\\E", .inputs = &.{
        .{ .text = "a.b", .mode = .full },
        .{ .text = "axb" },
    } },
    .{ .pattern = "a\\Q\\E+", .inputs = &.{
        .{ .text = "aaa", .mode = .full },
    } },
    .{ .pattern = "\\a", .inputs = &.{.{ .text = "\x07" }} },
    .{ .pattern = "\\e", .inputs = &.{.{ .text = "\x1b" }} },
    .{ .pattern = "\\f", .inputs = &.{.{ .text = "\x0c" }} },
    .{ .pattern = "a\\nb", .inputs = &.{.{ .text = "a\nb" }} },
    .{ .pattern = "a\\rb", .inputs = &.{.{ .text = "a\rb" }} },
    .{ .pattern = "a\\tb", .inputs = &.{.{ .text = "a\tb" }} },
    .{ .pattern = "\\cA", .inputs = &.{.{ .text = "\x01" }} },
    .{ .pattern = "\\x41\\x42", .inputs = &.{
        .{ .text = "AB", .mode = .full },
        .{ .text = "CD" },
    } },
    .{ .pattern = "(*UTF)\\x{1F600}", .inputs = &.{.{ .text = "\u{1F600}" }} },
    .{ .pattern = "\\o{101}\\o{102}", .inputs = &.{
        .{ .text = "AB", .mode = .full },
    } },
    .{ .pattern = "(*UTF)\\N{U+0041}", .inputs = &.{
        .{ .text = "A", .mode = .full },
        .{ .text = "B" },
    } },
    .{ .pattern = "a\\0b", .inputs = &.{.{ .text = "a\x00b" }} },
    // Rejected by PCRE2 too — parity error cases.
    .{ .pattern = "\\F", .inputs = &.{.{ .text = "F" }} },
    .{ .pattern = "\\l", .inputs = &.{.{ .text = "l" }} },
    .{ .pattern = "\\L", .inputs = &.{.{ .text = "L" }} },
    .{ .pattern = "\\u0041", .inputs = &.{.{ .text = "A" }} },
    .{ .pattern = "\\U", .inputs = &.{.{ .text = "U" }} },
};

// ---------------------------------------------------------------------
// 2. Character types
// ---------------------------------------------------------------------
pub const character_types = [_]Case{
    .{ .pattern = "\\d+", .inputs = &.{ .{ .text = "123" }, .{ .text = "abc" } } },
    .{ .pattern = "\\D+", .inputs = &.{ .{ .text = "abc" }, .{ .text = "123" } } },
    .{ .pattern = "\\s+", .inputs = &.{ .{ .text = " \t\n" }, .{ .text = "abc" } } },
    .{ .pattern = "\\S+", .inputs = &.{ .{ .text = "abc" }, .{ .text = " " } } },
    .{ .pattern = "\\w+", .inputs = &.{ .{ .text = "foo_bar1" }, .{ .text = " " } } },
    .{ .pattern = "\\W+", .inputs = &.{ .{ .text = " !@#" }, .{ .text = "abc" } } },
    .{ .pattern = "\\h+", .inputs = &.{ .{ .text = " \t" }, .{ .text = "a\nb" } } },
    .{ .pattern = "\\H+", .inputs = &.{ .{ .text = "ab" }, .{ .text = " " } } },
    .{ .pattern = "\\v+", .inputs = &.{ .{ .text = "\n\r" }, .{ .text = "ab" } } },
    .{ .pattern = "\\V+", .inputs = &.{ .{ .text = "ab" }, .{ .text = "\n" } } },
    .{ .pattern = "a\\Rb", .inputs = &.{
        .{ .text = "a\nb" },
        .{ .text = "a\r\nb" },
        .{ .text = "axb" },
    } },
    .{ .pattern = "a\\Nc", .inputs = &.{ .{ .text = "abc" }, .{ .text = "a\nc" } } },
};

// ---------------------------------------------------------------------
// 3. Unicode properties and graphemes
// ---------------------------------------------------------------------
pub const unicode_properties = [_]Case{
    .{ .pattern = "(*UTF)\\p{L}+", .inputs = &.{ .{ .text = "héllo" }, .{ .text = "123" } } },
    .{ .pattern = "(*UTF)\\P{L}+", .inputs = &.{ .{ .text = "123 " }, .{ .text = "abc" } } },
    .{ .pattern = "(*UTF)\\p{^L}+", .inputs = &.{ .{ .text = "123" }, .{ .text = "abc" } } },
    .{ .pattern = "(*UTF)\\pL+", .inputs = &.{ .{ .text = "héllo" }, .{ .text = "123" } } },
    .{ .pattern = "(*UTF)\\p{Lu}+", .inputs = &.{ .{ .text = "ABC" }, .{ .text = "abc" } } },
    .{ .pattern = "(*UTF)\\p{scx:Greek}", .inputs = &.{ .{ .text = "α" }, .{ .text = "a" } } },
    .{ .pattern = "(*UTF)\\p{sc=Greek}", .inputs = &.{ .{ .text = "α" }, .{ .text = "a" } } },
    .{ .pattern = "(*UTF)\\p{sc=Ahom}", .inputs = &.{ .{ .text = "\u{11700}" }, .{ .text = "a" } } },
    .{ .pattern = "(*UTF)\\X", .inputs = &.{.{ .text = "e\u{0301}" }} },
    .{ .pattern = "(*UTF)\\C\\C", .inputs = &.{.{ .text = "é" }} },
};

// ---------------------------------------------------------------------
// 4. Character classes
// ---------------------------------------------------------------------
pub const character_classes = [_]Case{
    .{ .pattern = "[abc]+", .inputs = &.{
        .{ .text = "abcba", .mode = .full },
        .{ .text = "d", .mode = .full },
    } },
    .{ .pattern = "[^abc]+", .inputs = &.{ .{ .text = "def" }, .{ .text = "abc" } } },
    .{ .pattern = "[a-c]+", .inputs = &.{
        .{ .text = "abcba", .mode = .full },
        .{ .text = "d" },
    } },
    .{ .pattern = "[\\d]+", .inputs = &.{ .{ .text = "123" }, .{ .text = "abc" } } },
    .{ .pattern = "[\\da-z]", .inputs = &.{ .{ .text = "b" }, .{ .text = "5" } } },
    .{ .pattern = "[\\b]", .inputs = &.{.{ .text = "\x08" }} },
    .{ .pattern = "[\\Q]\\E]", .inputs = &.{.{ .text = "]", .mode = .full }} },
    .{ .pattern = "[\\x41]+", .inputs = &.{ .{ .text = "A" }, .{ .text = "B" } } },
    .{ .pattern = "[a\\E]+", .inputs = &.{ .{ .text = "a" }, .{ .text = "b" } } },
    .{ .pattern = "[[:alpha:]]+", .inputs = &.{ .{ .text = "abc" }, .{ .text = "123" } } },
    .{ .pattern = "[[:^alpha:]]+", .inputs = &.{ .{ .text = "123" }, .{ .text = "abc" } } },
    .{ .pattern = "[[:alnum:]]+", .inputs = &.{ .{ .text = "abc123" }, .{ .text = " " } } },
    .{ .pattern = "[[:ascii:]]+", .inputs = &.{ .{ .text = "abc" }, .{ .text = "é" } } },
    .{ .pattern = "[[:blank:]]+", .inputs = &.{ .{ .text = " \t" }, .{ .text = "a" } } },
    .{ .pattern = "[[:cntrl:]]+", .inputs = &.{ .{ .text = "\x01\x02" }, .{ .text = "a" } } },
    .{ .pattern = "[[:digit:]]+", .inputs = &.{.{ .text = "12345" }} },
    .{ .pattern = "[[:graph:]]+", .inputs = &.{ .{ .text = "abc!@#" }, .{ .text = " " } } },
    .{ .pattern = "[[:lower:]]+", .inputs = &.{ .{ .text = "abc" }, .{ .text = "ABC" } } },
    .{ .pattern = "[[:print:]]+", .inputs = &.{.{ .text = "abc 123" }} },
    .{ .pattern = "[[:punct:]]+", .inputs = &.{ .{ .text = "!@#$" }, .{ .text = "abc" } } },
    .{ .pattern = "[[:space:]]+", .inputs = &.{.{ .text = " \t\n" }} },
    .{ .pattern = "[[:upper:]]+", .inputs = &.{ .{ .text = "ABC" }, .{ .text = "abc" } } },
    .{ .pattern = "[[:word:]]+", .inputs = &.{.{ .text = "foo_bar1" }} },
    .{ .pattern = "[[:xdigit:]]+", .inputs = &.{ .{ .text = "aB09" }, .{ .text = "g" } } },
    .{ .pattern = "[[:<:]]foo", .inputs = &.{ .{ .text = "a foo b" }, .{ .text = "afoo" } } },
    .{ .pattern = "foo[[:>:]]", .inputs = &.{ .{ .text = "a foo b" }, .{ .text = "foob" } } },
    .{ .pattern = "(?[[a-z]|[0-9]])+", .inputs = &.{ .{ .text = "abc123" }, .{ .text = " " } } },
    .{ .pattern = "(?[[a-z]&[aeiou]])+", .inputs = &.{ .{ .text = "aeiou" }, .{ .text = "bcd" } } },
    .{ .pattern = "(?[[a-z]-[aeiou]])+", .inputs = &.{ .{ .text = "bcdfg" }, .{ .text = "aeiou" } } },
    .{ .pattern = "(?[![a-z]])+", .inputs = &.{ .{ .text = "123" }, .{ .text = "abc" } } },
    // Rejected by PCRE2 too — parity error cases. [\B] is deliberately NOT a
    // parity case: PCRE2 rejects it but zcre silently accepts it as a literal,
    // so the report must show that divergence.
    .{ .pattern = "[[.a.]]", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "[[=a=]]", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "[\\N]", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "[\\A]", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "[\\k]+", .inputs = &.{ .{ .text = "kk" }, .{ .text = "a" } } },
    .{ .pattern = "[\\B]", .inputs = &.{ .{ .text = "B" }, .{ .text = "a" } } },
};

// ---------------------------------------------------------------------
// 5. Anchors and boundaries
// ---------------------------------------------------------------------
pub const anchors_and_boundaries = [_]Case{
    .{ .pattern = "^abc", .inputs = &.{ .{ .text = "abcdef" }, .{ .text = "xabc" } } },
    .{ .pattern = "abc$", .inputs = &.{ .{ .text = "xabc" }, .{ .text = "abcx" } } },
    .{ .pattern = "\\Aabc", .inputs = &.{ .{ .text = "abc" }, .{ .text = "xabc" } } },
    .{ .pattern = "abc\\z", .inputs = &.{ .{ .text = "abc" }, .{ .text = "abcx" } } },
    .{ .pattern = "abc\\Z", .inputs = &.{
        .{ .text = "abc" },
        .{ .text = "abc\n" },
        .{ .text = "abcx" },
    } },
    .{ .pattern = "\\Gabc", .inputs = &.{ .{ .text = "abc" }, .{ .text = "xabc" } } },
    .{ .pattern = "\\bfoo\\b", .inputs = &.{
        .{ .text = "a foo b" },
        .{ .text = "afoob" },
        .{ .text = "foo" },
    } },
    .{ .pattern = "\\Bfoo\\B", .inputs = &.{ .{ .text = "xfooy" }, .{ .text = " foo " } } },
    .{ .pattern = "foo\\Kbar", .inputs = &.{ .{ .text = "foobar" }, .{ .text = "foobaz" } } },
};

// ---------------------------------------------------------------------
// 6. Dot and newline handling
// ---------------------------------------------------------------------
pub const dot_and_newline = [_]Case{
    .{ .pattern = "a.c", .inputs = &.{
        .{ .text = "abc", .mode = .full },
        .{ .text = "a\nc" },
    } },
    .{ .pattern = "(*CR)a.b", .inputs = &.{ .{ .text = "a\rb" }, .{ .text = "a\nb" } } },
    .{ .pattern = "(*LF)a.b", .inputs = &.{ .{ .text = "a\nb" }, .{ .text = "a\rb" } } },
    .{ .pattern = "(*CRLF)a.b", .inputs = &.{ .{ .text = "a\rb" }, .{ .text = "a\nb" } } },
    .{ .pattern = "(*ANYCRLF)a.b", .inputs = &.{ .{ .text = "a\rb" }, .{ .text = "a\nb" } } },
    .{ .pattern = "(*ANY)a.b", .inputs = &.{ .{ .text = "a\u{0085}b" }, .{ .text = "a\nb" } } },
    .{ .pattern = "(*NUL)a.b", .inputs = &.{ .{ .text = "a\x00b" }, .{ .text = "a\nb" } } },
    .{ .pattern = "(*BSR_ANYCRLF)\\R", .inputs = &.{
        .{ .text = "\r\n" },
        .{ .text = "\r" },
        .{ .text = "\n" },
        .{ .text = "\u{0085}" },
    } },
    .{ .pattern = "(*BSR_UNICODE)(*UTF)\\R", .inputs = &.{
        .{ .text = "\r\n" },
        .{ .text = "\n" },
        .{ .text = "\u{2028}" },
    } },
};

// ---------------------------------------------------------------------
// 7. Groups and capturing
// ---------------------------------------------------------------------
pub const groups_and_capturing = [_]Case{
    .{ .pattern = "(a)(b)", .inputs = &.{
        .{ .text = "ab", .mode = .full },
        .{ .text = "xab" },
    } },
    .{ .pattern = "(a)(b)?", .inputs = &.{ .{ .text = "ab" }, .{ .text = "a" } } },
    .{ .pattern = "(a)+", .inputs = &.{.{ .text = "aaa", .mode = .full }} },
    .{ .pattern = "(?:ab)+", .inputs = &.{.{ .text = "abab", .mode = .full }} },
    .{ .pattern = "(?<year>\\d{4})-(?<month>\\d{2})", .inputs = &.{
        .{ .text = "2026-11" },
        .{ .text = "abc" },
    } },
    .{ .pattern = "(?'word'\\w+)", .inputs = &.{.{ .text = "hello" }} },
    .{ .pattern = "(?P<word>\\w+)", .inputs = &.{.{ .text = "hello" }} },
    .{ .pattern = "(?|(Sat)ur|(Sun))day", .inputs = &.{
        .{ .text = "Saturday", .mode = .full },
        .{ .text = "Sunday", .mode = .full },
    } },
    .{ .pattern = "foo|bar", .inputs = &.{
        .{ .text = "foo", .mode = .full },
        .{ .text = "bar", .mode = .full },
        .{ .text = "baz" },
    } },
    .{ .pattern = "foo|foobar", .inputs = &.{.{ .text = "foobar" }} },
    .{ .pattern = "a|", .inputs = &.{ .{ .text = "a" }, .{ .text = "x" } } },
    .{ .pattern = "((a)(b|c))+", .inputs = &.{
        .{ .text = "abac", .mode = .full },
        .{ .text = "abc" },
    } },
};

// ---------------------------------------------------------------------
// 8. Quantifiers and atomic groups
// ---------------------------------------------------------------------
pub const quantifiers_and_atomic = [_]Case{
    .{ .pattern = "a*", .inputs = &.{ .{ .text = "aaa" }, .{ .text = "b" }, .{ .text = "" } } },
    .{ .pattern = "a+", .inputs = &.{ .{ .text = "aaa" }, .{ .text = "b" } } },
    .{ .pattern = "ab?c", .inputs = &.{
        .{ .text = "abc", .mode = .full },
        .{ .text = "ac", .mode = .full },
    } },
    .{ .pattern = "a{2,4}", .inputs = &.{
        .{ .text = "aaaa", .mode = .full },
        .{ .text = "a", .mode = .full },
        .{ .text = "aaaaa" },
    } },
    .{ .pattern = "a{3}", .inputs = &.{
        .{ .text = "aaa", .mode = .full },
        .{ .text = "aa", .mode = .full },
    } },
    .{ .pattern = "a{2,}", .inputs = &.{
        .{ .text = "aaaa", .mode = .full },
        .{ .text = "a", .mode = .full },
    } },
    .{ .pattern = "a{,5}", .inputs = &.{
        .{ .text = "aaa", .mode = .full },
        .{ .text = "aaaaaa" },
    } },
    .{ .pattern = "a*?", .inputs = &.{.{ .text = "aaa" }} },
    .{ .pattern = "a+?", .inputs = &.{.{ .text = "aaa" }} },
    .{ .pattern = "ab??c", .inputs = &.{ .{ .text = "abc" }, .{ .text = "ac" } } },
    .{ .pattern = "a{2,4}?b", .inputs = &.{ .{ .text = "aaaab" }, .{ .text = "aab" } } },
    .{ .pattern = "a{,5}?", .inputs = &.{.{ .text = "aaa" }} },
    .{ .pattern = "a{,5}+", .inputs = &.{
        .{ .text = "aaaaa", .mode = .full },
        .{ .text = "aaaaaa" },
    } },
    .{ .pattern = "a*+b", .inputs = &.{
        .{ .text = "aaab", .mode = .full },
        .{ .text = "aaa", .mode = .full },
    } },
    .{ .pattern = "a++b", .inputs = &.{
        .{ .text = "aaab", .mode = .full },
        .{ .text = "aaa", .mode = .full },
    } },
    .{ .pattern = "ab?+c", .inputs = &.{
        .{ .text = "abc", .mode = .full },
        .{ .text = "ac", .mode = .full },
    } },
    .{ .pattern = "a{2,4}+b", .inputs = &.{
        .{ .text = "aaaab", .mode = .full },
        .{ .text = "aaaa", .mode = .full },
    } },
    .{ .pattern = "(ab){2,3}", .inputs = &.{
        .{ .text = "abab", .mode = .full },
        .{ .text = "ababab", .mode = .full },
        .{ .text = "ab", .mode = .full },
    } },
    .{ .pattern = "(?>a+)a", .inputs = &.{
        .{ .text = "aaa", .mode = .full },
        .{ .text = "aa", .mode = .full },
    } },
    .{ .pattern = "(*atomic:a+)a", .inputs = &.{.{ .text = "aaa", .mode = .full }} },
    .{ .pattern = "(a?)*", .inputs = &.{ .{ .text = "aaa" }, .{ .text = "" } } },
    .{ .pattern = "(.+?){0,2}?", .inputs = &.{.{ .text = "1c", .mode = .full }} },
};

// ---------------------------------------------------------------------
// 9. Back-references
// ---------------------------------------------------------------------
pub const back_references = [_]Case{
    .{ .pattern = "(a|b)\\1", .inputs = &.{
        .{ .text = "aa", .mode = .full },
        .{ .text = "bb", .mode = .full },
        .{ .text = "ab" },
    } },
    .{ .pattern = "(a)(b)\\g{-1}", .inputs = &.{
        .{ .text = "abb", .mode = .full },
        .{ .text = "aba" },
    } },
    .{ .pattern = "\\g{+1}(a)", .inputs = &.{.{ .text = "a", .mode = .full }} },
    .{ .pattern = "(?<x>a|b)\\g{x}", .inputs = &.{
        .{ .text = "aa", .mode = .full },
        .{ .text = "ab" },
    } },
    .{ .pattern = "(?<x>a|b)\\k<x>", .inputs = &.{.{ .text = "aa", .mode = .full }} },
    .{ .pattern = "(?<x>a|b)\\k{x}", .inputs = &.{.{ .text = "aa", .mode = .full }} },
    .{ .pattern = "(?<x>a|b)\\k'x'", .inputs = &.{.{ .text = "aa", .mode = .full }} },
    .{ .pattern = "(?P<x>a|b)(?P=x)", .inputs = &.{.{ .text = "aa", .mode = .full }} },
};

// ---------------------------------------------------------------------
// 10. Assertions
// ---------------------------------------------------------------------
pub const assertions = [_]Case{
    .{ .pattern = "foo(?=bar)", .inputs = &.{ .{ .text = "foobar" }, .{ .text = "foobaz" } } },
    .{ .pattern = "foo(?!bar)", .inputs = &.{ .{ .text = "foobaz" }, .{ .text = "foobar" } } },
    .{ .pattern = "(?<=foo)bar", .inputs = &.{ .{ .text = "foobar" }, .{ .text = "bazbar" } } },
    .{ .pattern = "(?<!foo)bar", .inputs = &.{ .{ .text = "bazbar" }, .{ .text = "foobar" } } },
    .{ .pattern = "(?<=colou?r)x", .inputs = &.{ .{ .text = "colourx" }, .{ .text = "colorx" } } },
    .{ .pattern = "(*pla:foo)bar", .inputs = &.{ .{ .text = "foobar" }, .{ .text = "foobaz" } } },
    .{ .pattern = "(*nla:foo)bar", .inputs = &.{ .{ .text = "foobar" }, .{ .text = "bazbar" } } },
    .{ .pattern = "(*plb:foo)bar", .inputs = &.{ .{ .text = "foobar" }, .{ .text = "bazbar" } } },
    .{ .pattern = "(*nlb:foo)bar", .inputs = &.{ .{ .text = "bazbar" }, .{ .text = "foobar" } } },
    .{ .pattern = "(*positive_lookahead:foo)bar", .inputs = &.{ .{ .text = "foobar" }, .{ .text = "foobaz" } } },
    .{ .pattern = "(*negative_lookahead:foo)bar", .inputs = &.{ .{ .text = "foobar" }, .{ .text = "bazbar" } } },
    .{ .pattern = "(*positive_lookbehind:foo)bar", .inputs = &.{ .{ .text = "foobar" }, .{ .text = "bazbar" } } },
    .{ .pattern = "(*negative_lookbehind:foo)bar", .inputs = &.{ .{ .text = "bazbar" }, .{ .text = "foobar" } } },
    .{ .pattern = "(*naplb:colou?r)x", .inputs = &.{ .{ .text = "colourx" }, .{ .text = "colorx" } } },
    .{ .pattern = "(?<*colou?r)x", .inputs = &.{ .{ .text = "colourx" }, .{ .text = "colorx" } } },
    .{ .pattern = "(*non_atomic_positive_lookahead:colou?r)x", .inputs = &.{ .{ .text = "colourx" }, .{ .text = "colorx" } } },
    .{ .pattern = "(*non_atomic_positive_lookbehind:colou?r)x", .inputs = &.{ .{ .text = "colourx" }, .{ .text = "colorx" } } },
    // Non-atomic lookahead whose captures change on backtrack (needs \1).
    .{ .pattern = "^(?x)(*napla: .* \\b(\\w++)) (?> .*? \\b\\1\\b ){2}", .inputs = &.{
        .{ .text = "word1 word2 word3 word2 word3 word4" },
    } },
    .{ .pattern = "^(?x)(?* .* \\b(\\w++)) (?> .*? \\b\\1\\b ){2}", .inputs = &.{
        .{ .text = "word1 word2 word3 word2 word3 word4" },
    } },
};

// ---------------------------------------------------------------------
// 11. Recursion and subroutine calls
// ---------------------------------------------------------------------
pub const recursion_and_subroutines = [_]Case{
    .{ .pattern = "\\(([^()]|(?R))*\\)", .inputs = &.{
        .{ .text = "((a)b)", .mode = .full },
        .{ .text = "((a)", .mode = .full },
    } },
    .{ .pattern = "(a(?1)?b)", .inputs = &.{
        .{ .text = "ab", .mode = .full },
        .{ .text = "aabb", .mode = .full },
    } },
    .{ .pattern = "(?+1)(a|b)", .inputs = &.{
        .{ .text = "a", .mode = .full },
        .{ .text = "b", .mode = .full },
    } },
    .{ .pattern = "(abc)(?-1)", .inputs = &.{.{ .text = "abcabc", .mode = .full }} },
    .{ .pattern = "(?(DEFINE)(?<word>\\w+))(?&word)-(?&word)", .inputs = &.{
        .{ .text = "foo-bar", .mode = .full },
    } },
    .{ .pattern = "(?(DEFINE)(?P<word>\\w+))(?P>word)-(?P>word)", .inputs = &.{
        .{ .text = "foo-bar", .mode = .full },
    } },
    .{ .pattern = "(?(DEFINE)(?<word>\\w+))\\g<word>-\\g<word>", .inputs = &.{
        .{ .text = "foo-bar", .mode = .full },
    } },
    .{ .pattern = "(?(DEFINE)(?<word>\\w+))\\g'word'-\\g'word'", .inputs = &.{
        .{ .text = "foo-bar", .mode = .full },
    } },
    .{ .pattern = "(a(b)?)(\\g<1>)", .inputs = &.{.{ .text = "abab", .mode = .full }} },
    .{ .pattern = "a(?R)?b", .inputs = &.{
        .{ .text = "aab", .mode = .full },
        .{ .text = "ab", .mode = .full },
    } },
};

// ---------------------------------------------------------------------
// 12. Conditional groups
// ---------------------------------------------------------------------
pub const conditional_groups = [_]Case{
    .{ .pattern = "(?x) ( \\( )? [^()]+ (?(1) \\) )", .inputs = &.{
        .{ .text = "(abc)" },
        .{ .text = "abc" },
    } },
    .{ .pattern = "(?<open>\\()? ?a (?(open)b|c)", .inputs = &.{
        .{ .text = "(a b" },
        .{ .text = "a c" },
    } },
    .{ .pattern = "(?<open>\\()? ?a (?(<open>)b|c)", .inputs = &.{
        .{ .text = "(a b" },
        .{ .text = "a c" },
    } },
    .{ .pattern = "(?'open'\\()? ?a (?('open')b|c)", .inputs = &.{
        .{ .text = "(a b" },
        .{ .text = "a c" },
    } },
    .{ .pattern = "(a)(?(-1)b|c)", .inputs = &.{
        .{ .text = "ab", .mode = .full },
        .{ .text = "ac", .mode = .full },
    } },
    .{ .pattern = "\\( (?(R)[^()]*\\) | [^()]*\\) )", .inputs = &.{.{ .text = "(a)" }} },
    .{ .pattern = "(a)?(?(R1)b|c)", .inputs = &.{ .{ .text = "ab" }, .{ .text = "c" } } },
    .{ .pattern = "(?(DEFINE)(?<word>\\w+))(?(R&word)yes|no)", .inputs = &.{
        .{ .text = "no", .mode = .full },
    } },
    .{ .pattern = "(?(VERSION>=10.49)yes|no)", .inputs = &.{.{ .text = "yes", .mode = .full }} },
    .{ .pattern = "(?(VERSION=10.49)yes|no)", .inputs = &.{ .{ .text = "yes" }, .{ .text = "no" } } },
    .{ .pattern = "(?(?=\\d)\\d+|\\w+)", .inputs = &.{ .{ .text = "123" }, .{ .text = "abc" } } },
    .{ .pattern = "(?(?<=foo)bar|baz)", .inputs = &.{
        .{ .text = "foobar", .mode = .full },
        .{ .text = "xxbar", .mode = .full },
    } },
    .{ .pattern = "(?(?C1)(?=x)yes|no)", .inputs = &.{
        .{ .text = "xyes", .mode = .full },
        .{ .text = "no", .mode = .full },
    } },
};

// ---------------------------------------------------------------------
// 13. Comments and extended mode
// ---------------------------------------------------------------------
pub const comments_and_extended = [_]Case{
    .{ .pattern = "a(?#comment)b", .inputs = &.{.{ .text = "ab", .mode = .full }} },
    .{ .pattern = "(?x) a b c # comment", .inputs = &.{.{ .text = "abc", .mode = .full }} },
    .{ .pattern = "(?xx) [ a b c ]", .inputs = &.{.{ .text = "b" }} },
};

// ---------------------------------------------------------------------
// 14. Inline options
// ---------------------------------------------------------------------
pub const inline_options = [_]Case{
    .{ .pattern = "(?i)abc", .inputs = &.{.{ .text = "AbC", .mode = .full }} },
    .{ .pattern = "(?i:abc)def", .inputs = &.{
        .{ .text = "AbCdef", .mode = .full },
        .{ .text = "AbCDef", .mode = .full },
    } },
    .{ .pattern = "(?m)^b$", .inputs = &.{ .{ .text = "a\nb\nc" }, .{ .text = "abc" } } },
    .{ .pattern = "(?s)a.b", .inputs = &.{.{ .text = "a\nb", .mode = .full }} },
    .{ .pattern = "(?U)a+?b", .inputs = &.{.{ .text = "aaab" }} },
    .{ .pattern = "(?n)(abc)", .inputs = &.{.{ .text = "abc", .mode = .full }} },
    .{ .pattern = "(?J)(?:(?<n>foo)|(?<n>bar))\\k<n>", .inputs = &.{
        .{ .text = "foofoo", .mode = .full },
        .{ .text = "barbar", .mode = .full },
        .{ .text = "foobar" },
    } },
    .{ .pattern = "(?i)(?-i:a)b", .inputs = &.{
        .{ .text = "ab", .mode = .full },
        .{ .text = "Ab", .mode = .full },
    } },
    .{ .pattern = "(?i)abc(?^)def", .inputs = &.{
        .{ .text = "ABCdef", .mode = .full },
        .{ .text = "ABCDEF" },
    } },
    .{ .pattern = "(?i)(?^:abc)def", .inputs = &.{
        .{ .text = "abcdef", .mode = .full },
        .{ .text = "ABCdef" },
    } },
    .{ .pattern = "(*UTF)(?aW)\\w+", .inputs = &.{ .{ .text = "héllo" }, .{ .text = "hello" } } },
    .{ .pattern = "(*UTF)(*UCP)(?r)é", .inputs = &.{ .{ .text = "É" }, .{ .text = "é" } } },
    .{ .pattern = "(*UTF)(*UCP)(?aD)\\d+", .inputs = &.{ .{ .text = "123" }, .{ .text = "\u{0661}" } } },
    .{ .pattern = "(*UTF)(*UCP)(?aP)\\d+", .inputs = &.{ .{ .text = "123" }, .{ .text = "\u{0661}" } } },
    .{ .pattern = "(*UTF)(*UCP)(?aS)\\s+", .inputs = &.{ .{ .text = " \t" }, .{ .text = "\u{00A0}" } } },
    .{ .pattern = "(*UTF)(*UCP)(?aT)[[:digit:]]+", .inputs = &.{ .{ .text = "123" }, .{ .text = "\u{0661}" } } },
};

// ---------------------------------------------------------------------
// 15. Backtracking control verbs
// ---------------------------------------------------------------------
pub const backtracking_verbs = [_]Case{
    .{ .pattern = "x(*ACCEPT)y", .inputs = &.{ .{ .text = "x" }, .{ .text = "xy" } } },
    .{ .pattern = "x(*ACCEPT:OK)y", .inputs = &.{.{ .text = "x" }} },
    .{ .pattern = "(*F)", .inputs = &.{.{ .text = "anything" }} },
    .{ .pattern = "(*FAIL:OOPS)", .inputs = &.{.{ .text = "x" }} },
    .{ .pattern = "a+(*COMMIT)b", .inputs = &.{ .{ .text = "xxaab" }, .{ .text = "xxaa" } } },
    .{ .pattern = "a+(*COMMIT:GO)b", .inputs = &.{.{ .text = "xxaab" }} },
    .{ .pattern = "a+(*PRUNE)b", .inputs = &.{ .{ .text = "aaab" }, .{ .text = "aaac" } } },
    .{ .pattern = "a+(*PRUNE:SKIP)b", .inputs = &.{.{ .text = "aaab" }} },
    .{ .pattern = "a+(*SKIP)b", .inputs = &.{.{ .text = "aaab" }} },
    .{ .pattern = "a+(*SKIP:GO)b", .inputs = &.{.{ .text = "aaab" }} },
    .{ .pattern = "a+(*THEN)b", .inputs = &.{.{ .text = "aaab" }} },
    .{ .pattern = "a+(*THEN:GO)b", .inputs = &.{.{ .text = "aaab" }} },
    .{ .pattern = "a(*MARK:M)b", .inputs = &.{.{ .text = "ab", .mode = .full }} },
    .{ .pattern = "a(*:M)b", .inputs = &.{.{ .text = "ab", .mode = .full }} },
    .{ .pattern = "a(*MARK:na\\Qme\\E)b", .inputs = &.{.{ .text = "ab", .mode = .full }} },
    .{ .pattern = "a(*:x\\ny)b", .inputs = &.{ .{ .text = "axnyb", .mode = .full }, .{ .text = "ab", .mode = .full } } },
    // (*MARK) without a name is rejected by PCRE2 — parity error case.
    .{ .pattern = "(*MARK)", .inputs = &.{.{ .text = "a" }} },
};

// ---------------------------------------------------------------------
// 16. Callouts
// ---------------------------------------------------------------------
pub const callouts = [_]Case{
    .{ .pattern = "(?C1)a", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "a(?C)test", .inputs = &.{.{ .text = "atest" }} },
    .{ .pattern = "(?C'hello')a", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "(?C\"hello\")a", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "(?C`hello`)a", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "(?C^hello^)a", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "(?C%hello%)a", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "(?C#hello#)a", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "(?C$hello$)a", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "(?C{hello})a", .inputs = &.{.{ .text = "a" }} },
};

// ---------------------------------------------------------------------
// 17. Script runs and substring scanning
// ---------------------------------------------------------------------
pub const script_runs_and_scanning = [_]Case{
    .{ .pattern = "(*UTF)(*sr:\\w+)", .inputs = &.{.{ .text = "abc123" }} },
    .{ .pattern = "(*UTF)(*asr:\\w+)", .inputs = &.{.{ .text = "abc123" }} },
    .{ .pattern = "(*UTF)(*script_run:\\w+)", .inputs = &.{.{ .text = "abc123" }} },
    .{ .pattern = "(*UTF)(*atomic_script_run:\\w+)", .inputs = &.{.{ .text = "abc123" }} },
    .{ .pattern = "(a)(*scs:(1)b)", .inputs = &.{.{ .text = "ab" }} },
    .{ .pattern = "(a)(*scan_substring:(1)b)", .inputs = &.{.{ .text = "ab" }} },
};

// ---------------------------------------------------------------------
// 18. Start-of-pattern settings
// ---------------------------------------------------------------------
pub const start_of_pattern = [_]Case{
    .{ .pattern = "(*UTF)é", .inputs = &.{.{ .text = "é", .mode = .full }} },
    .{ .pattern = "(*UTF8)é", .inputs = &.{.{ .text = "é", .mode = .full }} },
    .{ .pattern = "(*UTF)(*UCP)\\w+", .inputs = &.{.{ .text = "héllo" }} },
    .{ .pattern = "(*UTF)(*UCP)\\s+", .inputs = &.{ .{ .text = " " }, .{ .text = "a" } } },
    .{ .pattern = "(*UTF)(*UCP)[[:alpha:]]+", .inputs = &.{ .{ .text = "abc" }, .{ .text = "123" } } },
    .{ .pattern = "(*NOTEMPTY)a*", .inputs = &.{ .{ .text = "a" }, .{ .text = "" } } },
    .{ .pattern = "(*NOTEMPTY_ATSTART)a*", .inputs = &.{.{ .text = "a" }} },
    .{ .pattern = "(*UTF)(*CASELESS_RESTRICT)(?i)é", .inputs = &.{ .{ .text = "É" }, .{ .text = "é" } } },
    .{ .pattern = "(*UTF)(*TURKISH_CASING)(?i)i", .inputs = &.{ .{ .text = "\u{0130}" }, .{ .text = "I" } } },
};

/// All category sub-arrays, in overview-page order. Index-aligned with the
/// category-name and label tables in labels.zig / labels.zh-CN.zig.
pub const groups = [_][]const Case{
    &literals_and_escapes,
    &character_types,
    &unicode_properties,
    &character_classes,
    &anchors_and_boundaries,
    &dot_and_newline,
    &groups_and_capturing,
    &quantifiers_and_atomic,
    &back_references,
    &assertions,
    &recursion_and_subroutines,
    &conditional_groups,
    &comments_and_extended,
    &inline_options,
    &backtracking_verbs,
    &callouts,
    &script_runs_and_scanning,
    &start_of_pattern,
};

/// Total number of cases across all categories.
pub const total = blk: {
    var n: usize = 0;
    for (groups) |g| n += g.len;
    break :blk n;
};
