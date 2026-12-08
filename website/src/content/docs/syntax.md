---
title: Syntax Reference
description: Complete reference of the PCRE-flavoured syntax zcre supports — atoms, quantifiers, groups, back-references, recursion, conditionals, look-around, anchors, flags, newline conventions, and escapes.
---

zcre implements a practical PCRE/Perl subset. Ordinary patterns run on a Pike
VM with leftmost-first (Perl) priority; back-references, atomic groups,
possessive quantifiers, and nullable unbounded repeats use the bounded
backtracking engine with PCRE capture semantics.

## Atoms

| Syntax | Meaning | Notes |
|---|---|---|
| `abc` | Literal bytes | Case-sensitive by default |
| `.` | Any byte except `\n` (or any code point in UTF mode) | With `s` flag, also matches `\n` |
| `[abc]` | One of the listed bytes/code points | |
| `[a-z]` | One byte/code point in the range | Ranges are inclusive |
| `[^abc]` | Any byte/code point not listed | Negation applies to the whole class |
| `[[:digit:]]` | POSIX class | `alpha`, `alnum`, `digit`, `xdigit`, `space`, `punct`, `word`, `upper`, `lower`, `graph`, `print`, `cntrl`, `blank` |
| `[[:<:]]` `[[:>:]]` | BSD word boundaries | Equivalent to `\b` at word start/end |
| `\d` `\w` `\s` `\h` `\v` | Digit, word, space, horizontal space, vertical space | ASCII semantics by default; Unicode semantics with `(*UCP)` |
| `\D` `\W` `\S` `\H` `\V` | Negated shorthand classes | |
| `\p{L}` `\p{Greek}` etc. | Unicode property (UTF mode only) | General categories (`Lu`, `Ll`, …), scripts (`sc:`), script extensions (`scx:`), binary properties, Bidi class |
| `\P{L}` | Negated Unicode property | |
| `\X` | Grapheme cluster (UTF mode only) | Base character plus combining marks, ZWJ sequences, regional-indicator pairs |
| `\C` | Single byte | UTF mode only; matches one raw byte inside a code point |
| `\Q...\E` | Quoted literal | Everything between `\Q` and `\E` is literal, including inside `[...]` |
| `\xHH` | Hex byte escape | `\x41` matches `A` |
| `\x{hhhh}` | Code point escape (UTF mode) | `\x{E9}` matches `é` |
| `\N{U+hhhh}` | Code point by value (UTF mode) | |
| `\0` `\0OO` `\o{OOO}` | Octal byte escape | |
| `\cX` | Control character escape | `\cA` matches `Ctrl-A` |
| `\R` | Generic newline | `\r\n`, `\r`, `\n`, or any Unicode newline (see `(*BSR_ANYCRLF)`) |
| `\K` | Match start reset | Resets the start of the reported match to the current position |

## Quantifiers

| Syntax | Meaning | Greedy? |
|---|---|---|
| `*` | Zero or more | Greedy |
| `+` | One or more | Greedy |
| `?` | Zero or one | Greedy |
| `{m}` | Exactly `m` | Greedy |
| `{m,n}` | Between `m` and `n` | Greedy |
| `{m,}` | At least `m` | Greedy |
| `*?` `+?` `??` `{...}?` | Lazy variants | Lazy |
| `*+` `++` `?+` `{...}+` | Possessive variants | Possessive — no backtracking into the quantified atom |

## Groups and alternation

| Syntax | Meaning | Captures? |
|---|---|---|
| `(...)` | Capturing group | Yes — numbered left to right; suppressed by `(?n)` |
| `(?:...)` | Non-capturing group | No |
| `(?<name>...)` | Named capture group | Yes — also assigns a group number |
| `(?P<name>...)` | Alternative named syntax | Yes |
| `(?J)` or `(?J:...)` | Allow duplicate capture names | — |
| `a|b` | Alternation | First-match (leftmost-first) priority, not longest |
| `(?>...)` | Atomic group | No backtracking into the group after it matches |
| `(?|...)` | Branch reset group | Branches share one set of group numbers |

## Back-references

| Syntax | Meaning |
|---|---|
| `\1` ... `\9` | Numbered back-reference |
| `\g{1}` `\g<1>` `\g'1'` | Explicit numbered back-reference |
| `\g{-1}` `\g{+1}` | Relative back-reference (resolved against the current group count) |
| `\k<name>` | Named back-reference |
| `\g{name}` `\g<name>` `\g'name'` | Alternative named syntax |
| `(?P=name)` | Alternative named syntax |

Back-references compare the **previously captured text** for the referenced
group. If the group has not participated in the match, the back-reference
fails. Patterns containing back-references run on the backtracking engine.

## Look-around

| Syntax | Meaning |
|---|---|
| `(?=...)` | Positive look-ahead — the sub-pattern must match here |
| `(?!...)` | Negative look-ahead — the sub-pattern must not match here |
| `(?<=...)` | Positive look-behind — must have matched just before this position |
| `(?<!...)` | Negative look-behind — must not have matched just before |

Look-ahead can contain any supported sub-pattern. Look-behind can be
fixed- or variable-width; **unbounded** look-behind (`(?<=a*)`) is still
rejected.

## Subroutines and recursion

| Syntax | Meaning |
|---|---|
| `(?R)` `(?0)` | Recurse the whole pattern |
| `(?n)` `(?+n)` `(?-n)` | Recurse or call group `n` / relative group `n` |
| `(?&name)` `(?P>name)` `\g<name>` `\g'name'` | Named subroutine call |
| `(?(DEFINE)(?<name>...))` | Define a named subroutine without matching |

Subroutines run with the backtracking engine and are not atomic: the called
group can backtrack into its own body when the surrounding pattern demands it.

## Conditional groups

| Syntax | Meaning |
|---|---|
| `(?(n)yes\|no)` | Test whether group `n` participated |
| `(?(-n)yes\|no)` `(?(+n)yes\|no)` | Relative group condition |
| `(?(<name>)yes\|no)` `(?(name)yes\|no)` | Named group condition |
| `(?(R)yes\|no)` `(?(Rn)yes\|no)` | Recursion condition |
| `(?(assertion)yes\|no)` | Look-around as a condition |
| `(?(VERSION>=x.y)yes\|no)` | PCRE2 version condition |
| `(?(DEFINE)...)` | No-match definition block |

## Backtracking control verbs

| Syntax | Meaning |
|---|---|
| `(*ACCEPT)` | End the match immediately at the current position |
| `(*FAIL)` / `(*F)` | Force backtracking; the pattern cannot match |
| `(*COMMIT)` | Fail without retrying at another position |
| `(*PRUNE)` `(*PRUNE:name)` | Cut the backtracking tree |
| `(*SKIP)` `(*SKIP:name)` | Skip to the most recent `(*MARK:name)` on failure |
| `(*THEN)` | Backtrack to the alternation level |
| `(*MARK:name)` / `(*:name)` | Tag the current position |

Verbs cannot be quantified.

## Non-atomic look-ahead

| Syntax | Meaning |
|---|---|
| `(?*...)` | Non-atomic positive look-ahead |
| `(*napla:...)` | Alternative long-form spelling |
| `(*naplb:...)` `(*nlb:...)` | Non-atomic look-behind (also written `(*naplb:...)`) |

Non-atomic look-aheads allow the main pattern to backtrack into the
look-ahead's match, which fixed look-aheads do not.

## Anchors and boundaries

| Syntax | Meaning |
|---|---|
| `^` | Start of text (or start of line with `m`) |
| `$` | End of text, before a final `\n` (or end of line with `m`) |
| `\A` | Start of text — never affected by `m` |
| `\z` | Absolute end of text |
| `\Z` | End of text, before an optional final `\n` |
| `\G` | Start of the current match attempt |
| `\b` | ASCII word boundary |
| `\B` | Not a word boundary |

## Inline flags

| Flag | Meaning | Scoped form |
|---|---|---|
| `i` | ASCII case-insensitive matching (Unicode-aware with `(*UTF)(*UCP)`) | `(?i:...)` |
| `m` | `^` and `$` match at line boundaries | `(?m:...)` |
| `s` | `.` also matches `\n` | `(?s:...)` |
| `x` | Ignore unescaped whitespace and `#` comments | `(?x:...)` |
| `xx` | Like `x`, plus ignore spaces and tabs inside character classes | `(?xx:...)` |
| `U` | Quantifiers are lazy by default; `?` makes them greedy | `(?U:...)` |
| `n` | Plain `(...)` groups do not capture | `(?n:...)` |
| `J` | Allow duplicate capture group names | `(?J)` / `(?J:...)` |

Inline flags can be toggled globally (`(?i)`), scoped to a sub-expression
(`(?i:...)`), or reset with `(?^)` (which unsets `i`, `m`, `s`, `x`, `U`,
and `n`, but not `J`). The same flags are available as `Options` fields for
the whole pattern.

## Newline conventions and start-of-pattern items

| Item | Meaning |
|---|---|
| `(*CR)` | CR is the only newline |
| `(*LF)` | LF is the only newline (default) |
| `(*CRLF)` | CRLF is the only newline |
| `(*ANYCRLF)` | CR, LF, or CRLF |
| `(*ANY)` | Any Unicode newline |
| `(*NUL)` | NUL (`\x00`) is the only newline |
| `(*BSR_ANYCRLF)` | Restrict `\R` to CR, LF, and CRLF |
| `(*BSR_UNICODE)` | `\R` matches any Unicode newline (default) |
| `(*UTF)` | Pattern and subject are UTF-8 |
| `(*UCP)` | `\d`/`\w`/`\s`/`\b` use Unicode properties |
| `(*NOTEMPTY)` | Reject zero-length matches |
| `(*NO_AUTO_POSSESS)` `(*NO_START_OPT)` | Recognized; zcre's optimizer renders them no-ops |
| `(*LIMIT_MATCH=n)` `(*LIMIT_DEPTH=n)` etc. | Recognized; limit values are accepted but ignored |

## Engine dispatch

Most patterns run on the **Pike VM** — linear time, leftmost-first priority.
The bounded backtracking engine is used only when the pattern contains:

- back-references (numbered or named)
- atomic groups (`(?>...)`) or possessive quantifiers (`*+`, `++`, `?+`)
- unbounded repeats whose body can match empty (e.g. `(a?)*`)
- recursion or subroutine calls
- conditional groups or backtracking control verbs

This is transparent to the caller; the engine choice only affects worst-case
complexity, not results.

## Semantics notes

- In **byte mode** (the default), classes and shorthand classes operate on
  bytes; `\w` and `\b` use ASCII word characters. Add `(*UTF)` to match
  code points, and `(*UCP)` to give `\w`, `\d`, `\s` Unicode semantics.
- Look-behind can be variable-width, but not unbounded (`(?<=a*)` is an
  error).
- Recursion, subroutine calls, and backtracking control verbs run on the
  backtracking engine, not the Pike VM.
- Callouts (`(?C...)`) are supported in the runtime path via
  `RuntimeRegex.setCallout`; the comptime path silently ignores them.
- `Options.max_instructions` limits parser/compiler expansion; zero selects
  the default limit.
