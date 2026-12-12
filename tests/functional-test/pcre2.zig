//! PCRE2-anchored syntax tests for the constructs added on the road to
//! full PCRE2 pattern support: relative references, recursion and
//! subroutines, conditional groups, backtracking control verbs, branch
//! reset groups, duplicate names, `\K`, newline conventions, variable
//! look-behinds, non-atomic look-aheads, and start-of-pattern items.
//!
//! Expected values follow PCRE2 10.49 semantics (the differential-suite
//! oracle).

const std = @import("std");
const z = @import("zcre");

fn expectSearch(comptime pattern: []const u8, input: []const u8, expected: bool) !void {
    const re = z.regex(pattern);
    try std.testing.expectEqual(expected, re.isMatch(input));
}

fn expectFull(comptime pattern: []const u8, input: []const u8, expected: bool) !void {
    const re = z.regex(pattern);
    try std.testing.expectEqual(expected, re.match(input) != null);
}

fn expectError(comptime pattern: []const u8) !void {
    // Comptime patterns report errors via @compileError; use the runtime
    // compiler to assert the rejection.
    var diag = z.Diagnostic.init();
    try std.testing.expectError(
        error.InvalidPattern,
        z.compileRuntimeDiag(std.testing.allocator, pattern, .{}, &diag),
    );
}

// ---------------------------------------------------------------------------
// Back-references
// ---------------------------------------------------------------------------

test "relative and forward back-references" {
    // \g{-1} refers to the group one less than the next group number.
    try expectFull("(abc(def)ghi)\\g{-1}", "abcdefghidef", true);
    try expectFull("(abc(def)ghi)\\g{-1}", "abcdefghiabc", false);
    // (A)(\g{-2}B): the enclosing group is included in the count, so
    // \g{-2} refers to group 1 and the pattern matches "AAB".
    try expectFull("(A)(\\g{-2}B)", "AAB", true);
    try expectFull("(A)(\\g{-2}B)", "AB", false);
    // \g{+1} refers to the next capture group to be opened.  A forward
    // reference fails until that group has been set in an earlier
    // iteration, so this pattern never matches.
    try expectFull("(?:(a)\\g{+1}(b)){2}", "abab", false);
    try expectFull("(?:(a)\\g{+1}(b)){2}", "abba", false);
    // A forward reference that is satisfied by an earlier repetition.
    try expectFull("(?:(a)|b\\g{1})+", "aba", true);
}
test "octal escapes versus back-references" {
    // Fewer than 40 groups exist, so \40 is the octal space character.
    try expectFull("\\40", " ", true);
    // \7 is always a back-reference and errors without 7 groups.
    try expectError("\\7");
    // \8 and \9 always start a back-reference.
    try expectError("\\8");
    // \0dd reads at most two further octal digits.
    try expectFull("\\0113", "\x093", true);
    // Inside a class, \8 and \9 are literal characters.
    try expectFull("[\\8]", "8", true);
    try expectFull("[\\12]", "\n", true);
}

// ---------------------------------------------------------------------------
// Recursion and subroutines
// ---------------------------------------------------------------------------

test "whole-pattern recursion" {
    const parens = "\\(([^()]|(?R))*\\)";
    try expectFull(parens, "(ab)", true);
    try expectFull(parens, "((a)b)", true);
    try expectFull(parens, "((a)(b))", true);
    try expectFull(parens, "(a", false);
    try expectFull(parens, "(a)b)", false);

    const palindromes = "^((.)(?1)\\2|.?)$";
    try expectFull(palindromes, "abba", true);
    try expectFull(palindromes, "abcba", true);
    try expectFull(palindromes, "ab", false);
    try expectFull(palindromes, "", true);
}

test "subroutine calls" {
    // The called group's captures revert after the call.
    try expectSearch("(sens|respons)e and (?1)ibility", "sense and sensibility", true);
    try expectSearch("(sens|respons)e and (?1)ibility", "sense and responsibility", true);
    // DEFINE + named subroutine calls.
    const ipv4 = "(?(DEFINE)(?<byte>2[0-4]\\d|25[0-5]|1\\d\\d|[1-9]?\\d))\\b(?&byte)(\\.(?&byte)){3}\\b";
    try expectSearch(ipv4, "192.168.23.245", true);
    try expectSearch(ipv4, "256.1.1.1", false);
    try expectSearch(ipv4, "1.2.3.4", true);
    // (?P>name) and Oniguruma \g<name> / \g'n' spellings.
    try expectFull("(?(DEFINE)(?<pn>ab))(?P>pn)c", "abc", true);
    try expectFull("(abc)\\g<1>", "abcabc", true);
    try expectFull("(abc)\\g'1'", "abcabc", true);
    try expectFull("(abc)\\g<-1>", "abcabc", true);
    // A subroutine is not atomic (PCRE2 10.30+): the palindrome needs
    // backtracking into the recursive call.
    try expectSearch("^((.)(?1)\\2|.?)$", "reviver", true);
}

// ---------------------------------------------------------------------------
// Conditional groups
// ---------------------------------------------------------------------------

test "conditional groups" {
    // Group-number condition.
    const paren = "(?x) ( \\( )? [^()]+ (?(1) \\) )";
    try expectSearch(paren, "(abc)", true);
    try expectSearch(paren, "abc", true);
    // "(abc" has no closing paren, but the optional "(" is skipped, so
    // the pattern still matches the "abc" substring.
    try expectSearch(paren, "(abc", true);
    // Relative condition numbers.
    try expectSearch("(?x) ... ( \\( )? [^()]+ (?(-1) \\) )", "x(abc)", true);
    // Name conditions, delimited and bare.  The group is optional, so the
    // condition tests whether it participated in the match.
    try expectSearch("(?<open>\\()? ?a (?(<open>)b|c)", "( a b", true);
    try expectSearch("(?<open>\\()? ?a (?(open)b|c)", "a c", true);
    // Assertion conditions.  The date pattern takes the yes branch when a
    // letter follows the digits, the no branch otherwise.
    const date = "(?(?=[^a-z]*[a-z])\\d{2}-[a-z]{3}-\\d{2}|\\d{2}-\\d{2}-\\d{2})";
    try expectFull(date, "12-abc-34", true);
    try expectFull(date, "12-34-56", true);
    try expectFull(date, "12-ab-56", false);
    // Recursion conditions: nested angle brackets allow digits only in
    // recursive levels.  The full string "<a<b>c>" does not match: the
    // possessive "[^<>]*+" matches "a", then the empty iteration ends the
    // loop, and the trailing ">" cannot match "<".  An unanchored search
    // still finds the "<b>" substring.
    const angle = "(?x)< (?: (?(R) \\d++ | [^<>]*+) | (?R)) * >";
    try expectFull(angle, "<ab<12>>", true);
    try expectSearch(angle, "<a<b>c>", true);
    try expectFull(angle, "<a<b>c>", false);
    try expectFull(angle, "<ab>", true);
    // (?(Rn)) tests the most recent call target.
    try expectFull("((?(R1)a+|(?1)b))", "ab", true);
    // VERSION conditions resolve against the anchored PCRE2 release.
    try expectFull("(?(VERSION>=10.4)yes|no)", "yes", true);
    try expectFull("(?(VERSION>=10.4)yes|no)", "no", false);
    try expectFull("(?(VERSION=10.49)yes|no)", "yes", true);
    try expectFull("(?(VERSION=10.45)yes|no)", "no", true);
}

// ---------------------------------------------------------------------------
// Backtracking control verbs
// ---------------------------------------------------------------------------

test "commit verb" {
    try expectSearch("a+(*COMMIT)b", "xxaab", true);
    try expectSearch("a+(*COMMIT)b", "aacaab", false);
}

test "skip verb" {
    // After a failed attempt, (*SKIP) moves the next start to the verb.
    try expectSearch("a+(*SKIP)b", "aaab", true);
    try expectSearch("a+(*SKIP)b", "aaaac", false);
    // (*SKIP:NAME) jumps to the most recent (*MARK:NAME) on the path.
    try expectSearch("a(?:(*MARK:X))(*SKIP:X)(*F)|(.)", "abc", true);
}

test "accept and fail verbs" {
    // (*ACCEPT) ends the match immediately, skipping the rest.
    try expectSearch("x(*ACCEPT)y", "x", true);
    try expectSearch("A((?:A|B(*ACCEPT)|C)D)", "AB", true);
    try expectSearch("A((?:A|B(*ACCEPT)|C)D)", "ACD", true);
    // (*FAIL) forces a backtrack; the pattern can never match.
    try expectSearch("^(a|b)(*FAIL)$", "a", false);
    try expectSearch("(*F)", "anything", false);
    // Verb-only synonyms parse.
    try expectSearch("(*THEN)", "", true);
    try expectSearch("a(*PRUNE)b", "ab", true);
    // Verbs cannot be quantified.
    try expectError("a(*COMMIT)*b");
    try expectError("a(*FAIL)+b");
}

// ---------------------------------------------------------------------------
// Branch reset and duplicate names
// ---------------------------------------------------------------------------

test "branch reset groups" {
    try expectFull("(?|(Sat)ur|(Sun))day", "Saturday", true);
    try expectFull("(?|(Sat)ur|(Sun))day", "Sunday", true);
    try expectFull("(?|(Sat)ur|(Sun))day", "Sundur", false);
    // Backreferences use the most recent value of the shared number.
    try expectFull("(?|(abc)|(def))\\1", "abcabc", true);
    try expectFull("(?|(abc)|(def))\\1", "defdef", true);
    try expectFull("(?|(abc)|(def))\\1", "abcdef", false);
    // Numbering continues after the highest number used in any branch.
    try expectFull("(a)(?|x(y)z|(p(q)r))(z)", "apqrz", true);
    // One name may serve all branches; two names for one number may not.
    try expectError("(?|(?<AA>aa)|(?<BB>bb))");
    try expectFull("(?|(?<AA>aa)|(bb))", "bb", true);
}

test "duplicate group names" {
    try expectError("(?:(?<n>foo)|(?<n>bar))\\k<n>");
    try expectFull("(?J)(?:(?<n>foo)|(?<n>bar))\\k<n>", "foofoo", true);
    try expectFull("(?J)(?:(?<n>foo)|(?<n>bar))\\k<n>", "barbar", true);
    try expectFull("(?J)(?:(?<n>foo)|(?<n>bar))\\k<n>", "foobar", false);
    // (?J) may also scope to a group.
    try expectSearch("(?J:(?<n>x)|(?<n>y))", "xy", true);}

// ---------------------------------------------------------------------------
// \K
// ---------------------------------------------------------------------------

test "match start reset" {
    const re = z.regex("foo\\Kbar");
    const m = re.search("foobar").?;
    try std.testing.expectEqualStrings("bar", m.slice());
    try std.testing.expectEqual(@as(usize, 3), m.start());
    const re2 = z.regex("(foo)\\Kbar");
    const m2 = re2.search("foobar").?;
    try std.testing.expectEqualStrings("foo", m2.get(1).?);
    try std.testing.expectEqualStrings("bar", m2.slice());
    try expectFull("^foo\\Kbar", "foobar", true);
}

// ---------------------------------------------------------------------------
// Newline conventions
// ---------------------------------------------------------------------------

test "newline conventions" {
    // (*CR): LF is no longer a newline, so a dot matches it.
    try expectSearch("(*CR)a.b", "a\nb", true);
    try expectSearch("a.b", "a\nb", false);
    // (*CRLF): dot excludes CR before LF, but matches isolated CR.
    try expectSearch("(*CRLF)a.b", "a\r\nb", false);
    try expectSearch("(*CRLF)a.b", "a\rb", true);
    try expectSearch("(*CRLF)a.b", "a\nb", false);
    // (*ANYCRLF) excludes CR and LF entirely.
    try expectSearch("(*ANYCRLF)a.b", "a\rb", false);
    try expectSearch("(*ANYCRLF)a.b", "a\nb", false);
    // (*ANY) covers all Unicode line endings.
    try expectSearch("(*ANY)a.b", "a\x85b", false);
    try expectSearch("(*ANY)a.b", "a\x0cb", false);
    try expectSearch("(*ANY)a.b", "a\x09b", true);
    // (*NUL) only NUL ends lines.
    try expectSearch("(*NUL)a.b", "a\x00b", false);
    try expectSearch("(*NUL)a.b", "a\nb", true);
    // Multiline circumflex honors the convention; CRLF is preferred.
    try expectSearch("(*CRLF)(?m)^b", "a\r\nb", true);
    try expectSearch("(?m)^b", "a\rb", false);
    // Dollar matches before the convention's final newline.
    try expectSearch("(*CRLF)a$", "a\r\n", true);
    try expectSearch("(*CR)a$", "a\n", false);
    // \R is unaffected by the newline convention, but BSR_ANYCRLF
    // restricts it to CR, LF and CRLF.
    try expectSearch("\\R", "\x0b", true);
    try expectSearch("(*BSR_ANYCRLF)\\R", "\x0b", false);
    try expectSearch("(*BSR_ANYCRLF)\\R", "\r\n", true);
    try expectSearch("(*BSR_UNICODE)\\R", "\x0b", true);
}

// ---------------------------------------------------------------------------
// Inline flag extensions
// ---------------------------------------------------------------------------

test "ungreedy and no-capture flags" {
    // (?U): quantifiers are lazy; ? makes them greedy.
    const re = z.regex("(?U)a(b)?c");
    const m = re.search("abc").?;
    // The lazy (b)? first tries to skip the group, but then "c" cannot
    // match "b", so it backtracks and matches; the group is set.
    try std.testing.expectEqualStrings("b", m.get(1).?);
    try expectFull("(?U)a+?b", "aaab", true);
    // Possessive quantifiers are always greedy; (?U) does not affect them.
    try expectFull("(?U)a++b", "aaab", true);
    // (?n): plain groups do not capture.
    var re2 = try z.compileRuntime(std.testing.allocator, "(?n)(abc)", .{});
    defer re2.deinit();
    try std.testing.expectEqual(@as(usize, 1), re2.captureCount()); // whole match only
    try expectFull("(?n)(abc)", "abc", true);
}

test "extended more and caret reset" {
    try expectFull("(?xx)[a b]+", "ab", true);
    // Single (?x) keeps spaces significant inside classes.
    try expectFull("(?x)[a b]+", "a b", true);
    // (?^) resets the Perl flags but not J/U: "a" becomes case-sensitive.
    const re = z.regex("(?i)A(?^)a");
    try std.testing.expect(re.isMatch("Aa"));
    try std.testing.expect(!re.isMatch("AA"));
}

// ---------------------------------------------------------------------------
// Character class additions
// ---------------------------------------------------------------------------

test "quoted literals inside classes" {
    try expectFull("[\\Q]\\E]", "]", true);
    try expectFull("[\\Qa-c\\E]", "-", true);
    try expectFull("[\\Qa-c\\E]", "b", false);
}

test "BSD word boundary compat" {
    try expectSearch("[[:<:]]foo[[:>:]]", " foo ", true);
    try expectSearch("[[:<:]]foo[[:>:]]", "xfooy", false);
    // "foo" starts mid-word here, so there is no start-of-word boundary.
    try expectSearch("[[:<:]]foo[[:>:]]", "afoo", false);
}

// ---------------------------------------------------------------------------
// Quantifiers
// ---------------------------------------------------------------------------

test "counted quantifier forms" {
    try expectFull("a{,4}", "", true);
    try expectFull("a{,4}", "aaaa", true);
    try expectFull("a{,4}", "aaaaa", false);
    try expectFull("a{ 2 }", "aa", true);
    // A brace that is not a quantifier is a literal.
    try expectFull("a{,}", "a{,}", true);
    // Spaces inside back-reference braces.
    try expectFull("(a)\\g{ 1 }", "aa", true);
}

// ---------------------------------------------------------------------------
// Variable-length look-behind
// ---------------------------------------------------------------------------

test "variable look-behind" {
    try expectSearch("(?<=colou?r)x", "colourx", true);
    try expectSearch("(?<=colou?r)x", "colorx", true);
    try expectSearch("(?<=colou?r)x", "colr", false);
    try expectSearch("(?<!colou?r)x", "colorx", false);
    try expectSearch("(?<!colou?r)x", "colourx", false);
    try expectSearch("(?<!colou?r)x", "abdxx", true);
    // Back-references inside look-behinds.
    try expectSearch("\\b(\\w)\\w++(?<=\\1)", "aba", true);
    try expectSearch("\\b(\\w)\\w++(?<=\\1)", "abc", false);
    // Unbounded look-behind contents are still an error.
    try expectError("(?<=a*)b");
}

// ---------------------------------------------------------------------------
// Non-atomic look-ahead
// ---------------------------------------------------------------------------

test "non-atomic look-ahead" {
    // The right-most word that appears at least twice.
    const pattern = "^(?x)(*napla: .* \\b(\\w++)) (?> .*? \\b\\1\\b ){2}";
    const re = z.regex(pattern);
    const m = re.search("word1 word2 word3 word2 word3 word4").?;
    try std.testing.expectEqualStrings("word3", m.get(1).?);
    // (?* is the shorthand spelling; it must not swallow spaces.
    try expectSearch("^\\w(?*\\d)", "a1", true);
    try expectSearch("^\\w(?*\\d)", "ab", false);
}

// ---------------------------------------------------------------------------
// Start-of-pattern items
// ---------------------------------------------------------------------------

test "start-of-pattern items" {
    try expectSearch("(*NO_START_OPT)abc", "abc", true);
    try expectSearch("(*NO_AUTO_POSSESS)a+b", "aab", true);
    try expectSearch("(*LIMIT_MATCH=100)a", "a", true);
    try expectSearch("(*LIMIT_HEAP=1000)a", "a", true);
    try expectSearch("(*ANY)(*BSR_ANYCRLF)\\R", "\r\n", true);
    try expectSearch("(*CASELESS_RESTRICT)(?i)k", "k", true);
    try expectSearch("(*NOTEMPTY)a", "a", true);
}
