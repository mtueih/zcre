---
title: Syntax Reference
description: Complete reference of the PCRE-flavoured syntax zcre supports — atoms, quantifiers, groups, back-references, look-around, anchors, and escapes.
---

zcre implements a practical PCRE/Perl subset. Ordinary patterns run on a Pike
VM with leftmost-first (Perl) priority; back-references, atomic groups,
possessive quantifiers, and nullable unbounded repeats use the bounded
backtracking engine with PCRE capture semantics.

## Atoms

| Syntax | Meaning | Notes |
|---|---|---|
| `abc` | Literal bytes | Case-sensitive by default |
| `.` | Any byte except `\n` | With `s` flag, also matches `\n` |
| `[abc]` | One of the listed bytes | |
| `[a-z]` | One byte in the range | Ranges are inclusive |
| `[^abc]` | Any byte not listed | Negation applies to the whole class |
| `[[:digit:]]` | POSIX class | `alpha`, `alnum`, `digit`, `xdigit`, `space`, `punct`, `word`, `upper`, `lower`, `graph`, `print`, `cntrl`, `blank` |
| `\d` `\w` `\s` `\h` `\v` | Digit, word, space, horizontal space, vertical space | ASCII semantics |
| `\D` `\W` `\S` `\H` `\V` | Negated shorthand classes | |
| `\Q...\E` | Quoted literal | Everything between `\Q` and `\E` is literal |
| `\xHH` | Hex byte escape | `\x41` matches `A` |
| `\0` `\0OO` `\o{OOO}` | Octal byte escape | |
| `\cX` | Control character escape | `\cA` matches `Ctrl-A` |
| `\R` | Generic newline | `\r\n`, `\r`, or `\n` |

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
| `(...)` | Capturing group | Yes — numbered left to right |
| `(?:...)` | Non-capturing group | No |
| `(?<name>...)` | Named capture group | Yes — also assigns a group number |
| `(?P<name>...)` | Alternative named syntax | Yes |
| `a|b` | Alternation | First-match (leftmost-first) priority, not longest |
| `(?>...)` | Atomic group | No backtracking into the group after it matches |

## Back-references

| Syntax | Meaning |
|---|---|
| `\1` ... `\9` | Numbered back-reference |
| `\g{1}` | Explicit numbered back-reference |
| `\k<name>` | Named back-reference |
| `\g{name}` | Alternative named syntax |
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

Look-ahead can contain any supported sub-pattern. **Look-behind must be
fixed-width** (e.g. `(?<=a)` or `(?<=ab)`, but not `(?<=a*)`).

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
| `i` | ASCII case-insensitive matching | `(?i:...)` |
| `m` | `^` and `$` match at line boundaries | `(?m:...)` |
| `s` | `.` also matches `\n` | `(?s:...)` |
| `x` | Ignore unescaped whitespace and `#` comments | `(?x:...)` |

Inline flags can be toggled globally (`(?i)`) or scoped to a sub-expression
(`(?i:...)`). Scoped flags restore the previous state when the group exits.
The same flags are available as `Options` fields for the whole pattern.

## Engine dispatch

Most patterns run on the **Pike VM** — linear time, leftmost-first priority.
The bounded backtracking engine is used only when the pattern contains:

- back-references (numbered or named)
- atomic groups (`(?>...)`) or possessive quantifiers (`*+`, `++`, `?+`)
- unbounded repeats whose body can match empty (e.g. `(a?)*`)

This is transparent to the caller; the engine choice only affects worst-case
complexity, not results.

## Semantics notes

- Character classes and shorthand classes operate on **bytes**; `\w` and `\b`
  use ASCII word characters.
- UTF-8 text can be searched, but `.` and classes consume one byte at a time;
  Unicode properties and grapheme clusters are not available.
- Look-behind must have a fixed byte width.
- Recursion, subroutine calls, conditionals, callouts, and backtracking
  control verbs are unsupported and produce a compile error; the
  [compatibility page](/compatibility/) tracks the status of every PCRE2
  construct.
- `Options.max_instructions` limits parser/compiler expansion; zero selects
  the default limit.
