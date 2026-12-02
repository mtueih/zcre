from __future__ import annotations

from dataclasses import dataclass

PCRE2_VERSION = "10.49"

PRIMARY_SOURCES = {
    "pcre2pattern": {
        "title": "PCRE2 pattern syntax and semantics",
        "url": "https://www.pcre.org/current/doc/html/pcre2pattern.html",
    },
    "pcre2syntax": {
        "title": "PCRE2 syntax quick reference",
        "url": "https://www.pcre.org/current/doc/html/pcre2syntax.html",
    },
    "changelog": {
        "title": "PCRE2 ChangeLog",
        "url": "https://github.com/PCRE2Project/pcre2/blob/main/ChangeLog",
    },
}


@dataclass(frozen=True)
class Scenario:
    id: str
    pattern: str
    input: str
    mode: str = "search"
    note: str = ""


@dataclass(frozen=True)
class Feature:
    id: str
    title: str
    category: str
    status: str
    semantic_status: str
    source_refs: tuple[str, ...]
    note: str = ""
    cases: tuple[Scenario, ...] = ()
    placeholder_examples: tuple[str, ...] = ()


FEATURES: tuple[Feature, ...] = (
    Feature(
        id="core-literals-classes-anchors",
        title="Literals, classes, anchors, and boundaries",
        category="core",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2syntax", "pcre2pattern"),
        cases=(
            Scenario("literal-dot", "a.c", "abc", "full"),
            Scenario("posix-class", "[[:digit:]]+", "12345", "full"),
            Scenario("anchors", "\\Aabc\\z", "abc", "full"),
            Scenario("word-boundary", "\\bfoo\\b", "a foo b", "search"),
        ),
    ),
    Feature(
        id="core-escapes",
        title="Core escapes and literal quoting",
        category="core",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2syntax", "pcre2pattern"),
        cases=(
            Scenario("quoted-escape", "\\Qa.b\\E", "a.b", "full"),
            Scenario("hex-escape", "\\x41\\x42", "AB", "full"),
            Scenario("control-escape", "\\cA", "\x01", "full"),
        ),
    ),
    Feature(
        id="core-quantifiers-alternation",
        title="Quantifiers and alternation",
        category="core",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2syntax", "pcre2pattern"),
        cases=(
            Scenario("lazy-quantifier", "a+?", "aaa", "search"),
            Scenario("greedy-quantifier", "a+", "aaa", "search"),
            Scenario("counted-quantifier", "a{2,4}", "aaaa", "full"),
            Scenario("leftmost-first", "foo|foobar", "foobar", "search"),
        ),
    ),
    Feature(
        id="captures-basic",
        title="Captures and named captures",
        category="groups",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("optional-capture", "(a)(b)?", "a", "search"),
            Scenario("named-captures", "(?<year>\\d{4})-(?<month>\\d{2})", "released 2026-11", "search"),
            Scenario("repeated-capture", "(a)+", "aaa", "full"),
        ),
    ),
    Feature(
        id="groups-subroutines-recursion",
        title="Recursion and subroutine calls",
        category="groups",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("whole-pattern-recursion", "\\(([^()]|(?R))*\\)", "((a)b)", "full"),
            Scenario(
                "named-subroutine",
                "(?(DEFINE)(?<byte>2[0-4]\\d|25[0-5]|1\\d\\d|[1-9]?\\d))\\b(?&byte)(\\.(?&byte)){3}\\b",
                "192.168.23.245",
                "search",
            ),
            Scenario("relative-subroutine", "(abc)\\g<-1>", "abcabc", "full"),
        ),
    ),
    Feature(
        id="groups-conditional",
        title="Conditional groups",
        category="groups",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("group-condition", "(?x) ( \\( )? [^()]+ (?(1) \\) )", "(abc)", "search"),
            Scenario("name-condition", "(?<open>\\()? ?a (?(open)b|c)", "a c", "search"),
            Scenario("version-condition", "(?(VERSION>=10.49)yes|no)", "yes", "full", "Pinned-oracle sanity check."),
        ),
    ),
    Feature(
        id="groups-branch-reset-duplicate-names",
        title="Branch reset groups and duplicate names",
        category="groups",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("branch-reset", "(?|(Sat)ur|(Sun))day", "Saturday", "full"),
            Scenario("duplicate-names", "(?J)(?:(?<n>foo)|(?<n>bar))\\k<n>", "barbar", "full"),
        ),
    ),
    Feature(
        id="lookaround-basic",
        title="Look-ahead and look-behind",
        category="lookaround",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("positive-lookahead", "foo(?=bar)", "foobar", "search"),
            Scenario("negative-lookahead", "foo(?!bar)", "foobaz", "search"),
            Scenario("positive-lookbehind", "(?<=foo)bar", "foobar", "search"),
            Scenario("negative-lookbehind", "(?<!foo)bar", "bazbar", "search"),
        ),
    ),
    Feature(
        id="lookaround-advanced",
        title="Variable-width look-behind and non-atomic look-ahead",
        category="lookaround",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("variable-lookbehind", "(?<=colou?r)x", "colourx", "search"),
            Scenario(
                "nonatomic-lookahead",
                "^(?x)(*napla: .* \\b(\\w++)) (?> .*? \\b\\1\\b ){2}",
                "word1 word2 word3 word2 word3 word4",
                "search",
            ),
        ),
    ),
    Feature(
        id="backrefs-atomic-possessive",
        title="Back-references, atomic groups, and possessive quantifiers",
        category="control",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("numbered-backref", "(a|b)\\1", "xxbbyy", "search"),
            Scenario("named-backref", "(?<x>a|b)\\k<x>", "aa", "full"),
            Scenario("atomic-group", "(?>a+)a", "aaa", "full"),
            Scenario("possessive", "a++b", "aaab", "full"),
        ),
    ),
    Feature(
        id="verbs-and-start-items",
        title="Backtracking verbs and start-of-pattern items",
        category="control",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("commit", "a+(*COMMIT)b", "xxaab", "search"),
            Scenario("skip", "a+(*SKIP)b", "aaab", "search"),
            Scenario("accept", "x(*ACCEPT)y", "x", "search"),
            Scenario("fail", "(*F)", "anything", "search"),
            Scenario("no-start-opt", "(*NO_START_OPT)abc", "abc", "search"),
            Scenario("notempty", "(*NOTEMPTY)a", "a", "search"),
        ),
    ),
    Feature(
        id="newline-conventions",
        title="Newline conventions and BSR modes",
        category="control",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("crlf-dot", "(*CRLF)a.b", "a\rb", "search"),
            Scenario("anycrlf-r", "(*BSR_ANYCRLF)\\R", "\r\n", "search"),
            Scenario("multiline-crlf", "(*CRLF)(?m)^b", "a\r\nb", "search"),
        ),
    ),
    Feature(
        id="flags-and-extended",
        title="Inline flags, ungreedy mode, and no-auto-capture",
        category="flags",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("scoped-casefold", "(?i:abc)def", "AbCdef", "full"),
            Scenario("extended-mode", "(?x) a b c # comment", "abc", "full"),
            Scenario("ungreedy", "(?U)a+?b", "aaab", "full"),
            Scenario("no-auto-capture", "(?n)(abc)", "abc", "full"),
        ),
    ),
    Feature(
        id="unicode-utf",
        title="UTF mode, literals, and escapes",
        category="unicode",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("utf-literal", "(*UTF)é", "é", "full"),
            Scenario("utf-escape", "(*UTF)\\x{1F600}", "😀", "full"),
            Scenario("byte-escape", "(*UTF)\\C\\C", "é", "full"),
        ),
    ),
    Feature(
        id="unicode-properties-graphemes",
        title="UCP, Unicode properties, and grapheme clusters",
        category="unicode",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("ucp-word", "(*UTF)(*UCP)\\w+", "héllo", "search"),
            Scenario("script-extensions", "(*UTF)\\p{scx:Greek}", "\u0342", "full"),
            Scenario("grapheme-cluster", "(*UTF)\\X", "e\u0301", "full"),
            # Guards for the pinned UCD version: these scripts were added in
            # Unicode 16.0 / 17.0, so they only resolve when zcre's tables
            # match the oracle's (PCRE2 10.49 ships Unicode 17.0).
            Scenario("script-ucd16", "(*UTF)\\p{Todhri}", "\U000105C0", "full"),
            Scenario("script-ucd17", "(*UTF)\\p{Sidetic}", "\U00010940", "full"),
        ),
    ),
    Feature(
        id="bsd-word-boundaries-quoted-classes",
        title="BSD word boundaries and quoted literals inside classes",
        category="compatibility",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        cases=(
            Scenario("bsd-boundary", "[[:<:]]foo[[:>:]]", " foo ", "search"),
            Scenario("quoted-class", "[\\Q]\\E]", "]", "full"),
        ),
    ),
    Feature(
        id="nullable-loop-captures",
        title="Nullable-loop capture semantics",
        category="semantics",
        status="supported",
        semantic_status="aligned",
        source_refs=("pcre2pattern",),
        note="These cases pin PCRE2's final-iteration capture behaviour.",
        cases=(
            Scenario("bounded-lazy", "(.+?){0,2}?", "1c", "full"),
            Scenario("unbounded-empty-wins", "(a?)*", "a\nb", "search"),
            Scenario("mixed-nullable", "(1??|(?:c{1,3})?(b)?)*", "b", "full"),
        ),
    ),
    Feature(
        id="supplemental-generated",
        title="Supplemental generated corpus",
        category="supplemental",
        status="supplemental",
        semantic_status="aligned",
        source_refs=("pcre2pattern", "pcre2syntax"),
        note="A deterministic generated corpus augments the curated syntax matrix. It is a supplement, not the primary statement of PCRE2 support.",
    ),
    Feature(
        id="callouts",
        title="Callouts",
        category="unsupported",
        status="unsupported",
        semantic_status="unsupported",
        source_refs=("pcre2pattern",),
        note="zcre does not yet expose the callback API required for callouts. Keep placeholders in the differential report rather than silently omitting the syntax family.",
        placeholder_examples=("(?C1)a", "(?C42)", "a(?C)test"),
    ),
    Feature(
        id="collating-elements",
        title="POSIX collating elements",
        category="unsupported",
        status="unsupported",
        semantic_status="unsupported",
        source_refs=("pcre2pattern", "pcre2syntax"),
        note="The parser currently rejects collating elements explicitly.",
        placeholder_examples=("[[.ch.]]",),
    ),
    Feature(
        id="equivalence-classes",
        title="POSIX equivalence classes",
        category="unsupported",
        status="unsupported",
        semantic_status="unsupported",
        source_refs=("pcre2pattern", "pcre2syntax"),
        note="The parser currently rejects equivalence classes explicitly.",
        placeholder_examples=("[[=a=]]",),
    ),
    Feature(
        id="unsupported-group-extensions",
        title="Unsupported group extensions",
        category="unsupported",
        status="unsupported",
        semantic_status="unsupported",
        source_refs=("pcre2pattern", "pcre2syntax"),
        note="Reserved for PCRE2 10.49 group syntaxes that remain intentionally unimplemented or partially implemented in zcre; kept visible in reports instead of disappearing from coverage.",
        placeholder_examples=("(?P>name)",),
    ),
)


GENERATED_SEEDED_PATTERNS = [
    "a", "ab", "a*", "a+", "a?", "a*?", "a+?", "(a|b)*", "(a|ab)c", "(a*)(b*)",
    "(a+?)(a+)",
    "[a-c]+", "[^a]+", "[[:digit:]]+", "\\d+", "\\w+", "\\s+", "\\bfoo\\b",
    "^a", "a$",
    "(?i)ab", "(?i:a)b", "a{2,3}", "(ab)+", "(a|b)\\1", "(?<x>a|b)\\k<x>",
    "(?=ab)a", "(?!ab)a",
    "(?<=a)b", "(?<!a)b", "(a)?b", "(a)*b", "(a|b)+", "(?:a|b)*c", "((a)*)",
    "(a?)*", "a.*b", "a.*?b",
    "(?m)^a$", "(?s)a.b", "(?:ab|a)+", "(a|ab)+", "(a?)(b?)", "(a+)(a*)",
    "(a*)(a+)",
]

GENERATED_SEEDED_INPUTS = [
    "", "a", "b", "c", "ab", "ba", "aa", "bb", "abc", "aaa", "aaab", "abab",
    "1a", "a1", " ", "\n", "a\nb", "foo", "foobar", "xfooy", "a b", "123",
    "a1b2",
]
