---
title: Syntax Reference
description: The complete pattern syntax zcre supports — a PCRE-flavoured reference organised by syntax category, with the reference standard, the follow-up policy, and every excluded construct explained.
---

zcre is a **PCRE-style, PCRE-compatible** regular-expression library for Zig.
This page is the authoritative statement of which pattern syntax zcre accepts
and how each construct behaves.

## Reference standard and follow-up policy

- **Reference document.** The syntax described here follows the PCRE2 manual
  page [pcre2pattern](https://github.com/PCRE2Project/pcre2/blob/main/doc/pcre2pattern.adoc)
  on the `main` branch of the PCRE2 repository. That document — not any
  third-party tutorial or quick-reference summary — is the authority we check
  behaviour against. We deliberately do **not** pin a release version: `main`
  is the living reference, and this page tracks it.
- **Alignment target.** Where PCRE2 documents a difference between its own
  behaviour and Perl's, **zcre follows PCRE2**, not Perl. Perl compatibility
  claims in the PCRE2 manual describe PCRE2's intent; our contract is with
  PCRE2's actual behaviour.
- **Continuous follow-up.** PCRE syntax evolves (new constructs land on
  `main`). zcre intends to keep up: newly documented syntax is evaluated
  against the selection principle below and either adopted or explicitly
  listed as excluded. The differential suite
  (`tests/differential-test/`) continuously verifies accepted syntax against
  a real PCRE2 build.
- **Selection principle.** Pattern syntax falls into two kinds:
  1. syntax that describes *what the subject string looks like*, or that
     controls *how matching proceeds* — zcre aligns with PCRE2 on all of it;
  2. items that only toggle *engine-implementation or API concerns* of the
     PCRE2 C library (JIT compilation, internal optimisations, resource
     budgets) — these are meaningless for zcre's architecture and are
     **excluded by design**, with reasons given in
     [Excluded constructs](#excluded-constructs).
- **Terminology.** Terms on this page mirror the PCRE2 manual: zero-width
  tests are called **assertions** (not "lookaround"), `(*ACCEPT)`-style items
  are **backtracking control verbs**, group re-entry is **recursion /
  subroutine calls**.

The compact category overview lives on the [Syntax Overview](/syntax-overview/)
page; the same categories organise the differential-test catalog and its
report.

## Categories

Every construct belongs to exactly one category. The categories below are
ordered for learning: characters first, then structure, then control flow.

1. [Literals and escapes](#1-literals-and-escapes)
2. [Character types](#2-character-types)
3. [Unicode properties and graphemes](#3-unicode-properties-and-graphemes)
4. [Character classes](#4-character-classes)
5. [Anchors and boundaries](#5-anchors-and-boundaries)
6. [Dot and newline handling](#6-dot-and-newline-handling)
7. [Groups and capturing](#7-groups-and-capturing)
8. [Quantifiers and atomic groups](#8-quantifiers-and-atomic-groups)
9. [Back-references](#9-back-references)
10. [Assertions](#10-assertions)
11. [Recursion and subroutine calls](#11-recursion-and-subroutine-calls)
12. [Conditional groups](#12-conditional-groups)
13. [Comments and extended mode](#13-comments-and-extended-mode)
14. [Inline options](#14-inline-options)
15. [Backtracking control verbs](#15-backtracking-control-verbs)
16. [Callouts](#16-callouts)
17. [Script runs and substring scanning](#17-script-runs-and-substring-scanning)
18. [Start-of-pattern settings](#18-start-of-pattern-settings)

---

## 1. Literals and escapes

Most characters stand for themselves. Outside character classes the
metacharacters are `\ ^ $ . [ | ( ) * + ? {`; inside a class they are
`\ ^ - ]` (and `[` when it introduces a POSIX class). A backslash before any
non-alphanumeric character makes it literal.

| Syntax | Meaning |
|---|---|
| `abc` | Literal text, case-sensitive by default |
| `\.` `\*` `\\` … | Escaped metacharacter / literal backslash |
| `\Q...\E` | Everything between is literal — even under `x` mode. An isolated `\E` is ignored; a missing `\E` quotes to end of pattern |
| `\a` | Alarm (BEL, 0x07) |
| `\e` | Escape (0x1B) |
| `\f` `\n` `\r` `\t` | Form feed, line feed, carriage return, tab |
| `\cx` | Control character (`\cA` = 0x01) |
| `\xhh` | Character by two hex digits |
| `\x{hh..}` | Character by hex code point (UTF mode for values > 0xFF) |
| `\o{ddd..}` | Character by octal code point |
| `\0dd` | Character by octal value (leading zero required) |
| `\N{U+hh..}` | Character by Unicode code point (UTF mode) |

Notes, following PCRE2:

- `\x` not followed by `{` reads one or two hex digits; anything else is an
  error (Perl would produce NUL).
- Backslash followed by a non-zero digit is ambiguous between octal escape
  and back-reference; prefer `\o{}` for code points and `\g{}` for references.
  Inside a class, `\1`–`\9` are always octal-ish literals per PCRE2 rules.
- `\F`, `\l`, `\L`, `\u`, `\U` (Perl case-forcing escapes) are **rejected**,
  exactly as PCRE2 rejects them without `ALT_BSUX`.
- `\Q...\E` works inside classes too; PCRE2 does no `$`/`@` interpolation.

## 2. Character types

Shorthand single-character matches. Each pair partitions all characters.

| Syntax | Meaning | Default scope | With `(*UCP)` |
|---|---|---|---|
| `\d` / `\D` | Decimal digit / not | ASCII | `\p{Nd}` |
| `\s` / `\S` | Whitespace / not | HT LF VT FF CR space | `\p{Z}` + `\h` + `\v` |
| `\w` / `\W` | Word character / not | `[A-Za-z0-9_]` | L + N + Mn + Pc |
| `\h` / `\H` | Horizontal whitespace / not | Fixed Unicode list | unchanged |
| `\v` / `\V` | Vertical whitespace / not | LF VT FF CR NEL LS PS | unchanged |
| `\R` | Any newline sequence (atomic) | CR, LF, CRLF, VT, FF, NEL, LS, PS | see `(*BSR_*)` |
| `\N` | Any character except newline | Not affected by `s` flag | — |

- `\R` and `\N` are invalid inside character classes.
- `(?aD)`, `(?aS)`, `(?aW)` restrict individual types back to ASCII under
  UCP; see [Inline options](#14-inline-options).
- `\b`'s notion of "word" follows `\w`, so UCP changes word boundaries too.

## 3. Unicode properties and graphemes

Available in UTF mode (`(*UTF)`); property escapes also work in byte mode for
code points < 0x100.

| Syntax | Meaning |
|---|---|
| `\p{L}` `\p{Lu}` `\p{Nd}` … | General category (one- or two-letter forms; long names like `\p{Letter}` are not supported, matching PCRE2) |
| `\p{Greek}` `\p{Han}` … | Script — bare names mean script *extensions* (`scx`), as in PCRE2 ≥ 10.40 |
| `\p{sc=Greek}` `\p{scx:Greek}` | Explicit script / script-extensions forms (`=` and `:` both accepted) |
| `\p{Alphabetic}` `\p{White_Space}` … | Binary properties |
| `\p{Xan}` `\p{Xps}` `\p{Xwd}` … | PCRE2 extra properties (alnum, POSIX space, word) |
| `\P{...}` / `\p{^...}` | Negated property |
| `\X` | One extended grapheme cluster (base + combining marks, ZWJ sequences, regional-indicator pairs) |
| `\C` | One raw code unit (byte in UTF-8) — dangerous, may split a code point; forbidden in lookbehind assertions |

Caseless matching (`i`) uses full Unicode simple case folding in UTF mode.
`(*TURKISH_CASING)` selects Turkish/Azeri dotless-i rules;
`(*CASELESS_RESTRICT)` / `(?r)` suppresses cross-script equivalences such as
K ↔ Kelvin sign.

## 4. Character classes

| Syntax | Meaning |
|---|---|
| `[abc]` | One listed character |
| `[^abc]` | One character *not* listed (still consumes a character) |
| `[a-z]` | Inclusive range; `-` literal at start/end or escaped |
| `[\d\s]` | Type escapes add their sets to the class |
| `[\b]` | Backspace (inside a class `\b` is **not** a boundary) |
| `[[:alpha:]]` | POSIX class: `alnum alpha ascii blank cntrl digit graph lower print punct space upper word xdigit` |
| `[[:^alpha:]]` | Negated POSIX class |
| `[[:<:]]` `[[:>:]]` | BSD word-start / word-end boundaries |
| `(?[...])` | Perl extended class (PCRE2 ≥ 10.45): set algebra with `+`/space (union), `&` (intersection), `-` (difference), `!` (complement), nested ordinary classes |

- Under UCP, POSIX classes use Unicode definitions (`[[:alpha:]]` ≡ `\p{L}`
  etc.); `(?aP)` / `(?aT)` restrict them back to ASCII.
- `[[.a.]]` (collating elements) and `[[=a=]]` (equivalence classes) are
  recognised but **rejected** — PCRE2 rejects them too.
- Bare `\N`, `\B`, `\R`, `\X` inside a class are errors, as in PCRE2.
- UTS#18 set operators (`&&`, `--`, `~~`, `||`) inside ordinary `[...]`
  require PCRE2's `ALT_EXTENDED_CLASS` compile option; zcre expresses set
  algebra through `(?[...])` instead (see
  [Excluded constructs](#excluded-constructs)).

## 5. Anchors and boundaries

Zero-width **assertions** about position.

| Syntax | Asserts |
|---|---|
| `^` | Start of subject; after any newline under `m` |
| `$` | End of subject, or before a final newline; before any newline under `m` |
| `\A` | Absolute start of subject |
| `\z` | Absolute end of subject |
| `\Z` | End of subject, or before a final newline |
| `\G` | First matching position of the current match attempt |
| `\b` / `\B` | At / not at a word boundary |
| `\K` | Resets the reported match start — previously consumed text is excluded from the returned match (captures unaffected) |

PCRE2 has no `\b{start}`-style braced boundary forms; neither does zcre.

## 6. Dot and newline handling

| Item | Behaviour |
|---|---|
| `.` | Any character except newline; with `s` (DOTALL), any character including newline |
| `(*CR)` `(*LF)` `(*CRLF)` `(*ANYCRLF)` `(*ANY)` `(*NUL)` | Newline convention — what counts as "newline" for `.`, `^`, `$`, `\N` |
| `(*BSR_ANYCRLF)` | Restrict `\R` to CR, LF, CRLF |
| `(*BSR_UNICODE)` | `\R` matches any Unicode newline sequence (default) |

The newline convention does not affect `\R`; the `BSR` setting does not
affect `.`. Both can be combined: `(*ANY)(*BSR_ANYCRLF)...`.

## 7. Groups and capturing

| Syntax | Meaning |
|---|---|
| `(...)` | Capturing group, numbered by opening parenthesis (max 65535) |
| `(?:...)` | Non-capturing group |
| `(?<name>...)` | Named capture (Perl style) |
| `(?'name'...)` | Named capture (alternate Perl spelling) |
| `(?P<name>...)` | Named capture (Python style) |
| `(?|...|...)` | Branch reset: each alternative restarts group numbering |
| `a|b` | Alternation — leftmost-first (Perl) priority, empty branches allowed |
| `(?n)` | Disable automatic numbering of plain `(...)` groups |
| `(?J)` | Allow duplicate names (see [Inline options](#14-inline-options)) |

In UTF mode, names may contain Unicode letters and digits. A back-reference
to a duplicate name uses the first group of that name that participated in
the match.

## 8. Quantifiers and atomic groups

| Syntax | Repetition | Mode |
|---|---|---|
| `*` `+` `?` | 0+, 1+, 0-or-1 | Greedy |
| `{n}` `{n,m}` `{n,}` `{,m}` | Exact / bounded / open ranges (`{,m}` = `{0,m}`, PCRE2 ≥ 10.43) | Greedy |
| `*?` `+?` `??` `{n,m}?` | Same counts | Lazy (minimal) |
| `*+` `++` `?+` `{n,m}+` | Same counts | Possessive — never backtracks, always greedy regardless of `U` |
| `(?>...)` | Atomic group: once matched, internal backtracking points are discarded | — |
| `(*atomic:...)` | Spelling variant of `(?>...)` | — |

- Counts are limited to 65535; a `{` that does not form a valid quantifier is
  literal.
- `(?U)` inverts the default greediness (lazy becomes the default; possessive
  forms are unaffected).
- `{0}` removes the item but keeps group definitions available for subroutine
  calls.
- Nullable unbounded loops such as `(a?)*` are accepted; PCRE2 breaks the
  loop when an iteration matches empty.

## 9. Back-references

Match the text a group **actually captured**, not the group's pattern again.

| Syntax | Refers to |
|---|---|
| `\1` … `\9` | Group by number (forward references allowed) |
| `\g1` `\g{1}` | Unambiguous numeric form |
| `\g{-1}` `\g{+1}` | Relative group number |
| `\k<name>` `\k'name'` `\k{name}` | Group by name |
| `\g{name}` | Group by name (Oniguruma spelling) |
| `(?P=name)` | Group by name (Python spelling) |

- A reference to a group that did not participate fails by default.
- Caselessness follows the `i` state at the reference.
- Do not confuse `\g{name}` (back-reference) with `\g<name>` / `\g'name'`
  (subroutine call, [category 11](#11-recursion-and-subroutine-calls)).

## 10. Assertions

Zero-width tests written as groups. They do not consume characters; inner
capturing groups still count towards numbering. Traditional assertions are
**atomic**: once true, later failure never backtracks into them.

| Syntax | Assertion |
|---|---|
| `(?=...)` | Positive lookahead |
| `(?!...)` | Negative lookahead |
| `(?<=...)` | Positive lookbehind |
| `(?<!...)` | Negative lookbehind |
| `(*pla:...)` `(*positive_lookahead:...)` | Alphabetical spellings of `(?=...)` |
| `(*nla:...)` `(*negative_lookahead:...)` | Alphabetical spellings of `(?!...)` |
| `(*plb:...)` `(*positive_lookbehind:...)` | Alphabetical spellings of `(?<=...)` |
| `(*nlb:...)` `(*negative_lookbehind:...)` | Alphabetical spellings of `(?<!...)` |
| `(?*...)` `(*napla:...)` `(*non_atomic_positive_lookahead:...)` | **Non-atomic** positive lookahead — later failure may backtrack into it, changing captures |
| `(?<*...)` `(*naplb:...)` `(*non_atomic_positive_lookbehind:...)` | Non-atomic positive lookbehind |

Lookbehind branches must have a known maximum length; bounded variable
length is allowed (PCRE2 ≥ 10.43, default limit 255 characters). `\R`, `\X`
and `\C` are not permitted in lookbehind assertions.

## 11. Recursion and subroutine calls

Re-match a group's *pattern* at the current position — unlike a
back-reference, the captured text is irrelevant.

| Syntax | Calls |
|---|---|
| `(?R)` `(?0)` | The whole pattern, recursively |
| `(?1)` `(?-1)` `(?+1)` | Group by absolute / relative number — recursion inside the group, subroutine call outside |
| `(?&name)` | Group by name |
| `(?P>name)` | Group by name (PCRE1 spelling) |
| `\g<name>` `\g'name'` `\g<1>` `\g<-1>` | Oniguruma spellings |
| `(?(DEFINE)...)` | Define groups for later calls without matching them here (see [Conditional groups](#12-conditional-groups)) |

- Subroutine calls are non-atomic since PCRE2 10.30: alternatives inside the
  called group may be retried.
- Captures made inside a call revert when the call returns.
- Options are fixed where the group is *defined*, not where it is called.
- PCRE2 ≥ 10.47 allows returning selected captures:
  `(?&name(grouplist))`, `(?R(grouplist))`, `(?n(grouplist))` etc., where the
  list contains numbers and/or names in angle brackets or quotes.

## 12. Conditional groups

`(?(condition)yes-pattern)` or `(?(condition)yes-pattern|no-pattern)` —
at most two top-level alternatives. Five condition kinds:

| Condition | Tests |
|---|---|
| `(?(1))` `(?(-1))` `(?(+1))` | Whether group n (absolute/relative) participated |
| `(?(<name>))` `(?('name'))` `(?(name))` | Whether a named group participated |
| `(?(R))` `(?(R1))` `(?(R&name))` | Whether matching is inside recursion (overall / of group n / of named group) |
| `(?(DEFINE)...)` | Always false — the block only defines groups |
| `(?(VERSION>=10.4)...)` `(?(VERSION=10.49)...)` | PCRE2 version test |
| `(?(?=...))` `(?(?<=...))` … | An assertion as condition |

## 13. Comments and extended mode

| Syntax | Meaning |
|---|---|
| `(?#...)` | Comment to the next `)`; cannot nest |
| `(?x)` | Extended mode: whitespace outside classes ignored; `#` to a real newline is a comment |
| `(?xx)` | Extended-more: also ignores spaces/tabs *inside* classes |

Escaped whitespace (`\ `) and `\Q...\E` content stay significant under `x`.

## 14. Inline options

Letters between `(?` and `)` or `:` change options mid-pattern. Scope is
lexical: a setting applies to the rest of the enclosing group; group exit
restores the previous state; settings propagate across alternatives.

| Letter | Option |
|---|---|
| `i` | Caseless matching |
| `m` | Multiline `^`/`$` |
| `s` | DOTALL (`.` matches newline) |
| `x` / `xx` | Extended / extended-more whitespace rules |
| `n` | No auto-capture for plain `(...)` |
| `U` | Invert default greediness |
| `J` | Allow duplicate group names |
| `r` | Caseless restrict (no cross-script case equivalences) |
| `aD` `aS` `aW` | Force `\d` / `\s` / `\w` to ASCII under UCP |
| `aP` `aT` | Force POSIX classes / digit POSIX classes to ASCII under UCP |
| `a` | All of the ASCII restrictions |

Forms: `(?i)` set, `(?-i)` unset, `(?im-sx)` mixed, `(?i:...)` scoped to a
group, `(?^)` reset to defaults, `(?^i)` reset then set.

## 15. Backtracking control verbs

Items of the form `(*VERB)` or `(*VERB:NAME)` that steer the backtracking
engine. Names are opaque labels (max 255 bytes in the 8-bit library).

| Verb | Effect |
|---|---|
| `(*ACCEPT)` | End the match successfully right here (inside a subroutine call: end just that call). The only verb that may be quantified |
| `(*FAIL)` `(*F)` | Force failure and backtrack — equivalent to `(?!)` |
| `(*MARK:NAME)` `(*:NAME)` | Record a path label, returned with the match result |
| `(*COMMIT)` | On backtrack: whole match fails; no further start positions tried |
| `(*PRUNE)` | On backtrack: fail at this start position, but advance and retry |
| `(*SKIP)` | Like PRUNE, but the next attempt starts at this position; `(*SKIP:NAME)` jumps to the position of the matching `(*MARK:NAME)` |
| `(*THEN)` | On backtrack: skip to the next alternative of the innermost enclosing group |

Strength ordering: THEN < PRUNE < SKIP < COMMIT. `(*ACCEPT:NAME)` and
`(*FAIL:NAME)` act as `(*MARK:NAME)` followed by the bare verb.

## 16. Callouts

Points where the matcher invokes an application callback.

| Syntax | Meaning |
|---|---|
| `(?C)` | Callout with number 0 |
| `(?C1)` … `(?C255)` | Callout with explicit number |
| `(?C'text')` | String callout — delimiters may be `` ` ' " ^ % # $ { `` (closing `}` for `{`); doubled delimiter embeds itself |

In zcre's runtime API a callback is registered with `setCallout`; it may let
matching continue, force backtrack, or fail. Without a callback, callout
points pass silently — as in PCRE2. In compile-time patterns callouts are
accepted syntactically but have no observable effect (there is no runtime to
call into); this is the one place where the comptime and runtime paths
intentionally differ.

## 17. Script runs and substring scanning

Two PCRE2-specific matching constructs.

| Syntax | Meaning |
|---|---|
| `(*sr:...)` `(*script_run:...)` | Every character matched inside must belong to the same Unicode script (digits and common punctuation allowed) — anti-spoofing for mixed-script text |
| `(*asr:...)` `(*atomic_script_run:...)` | Atomic script run: `(*sr:(?>...))` |
| `(*scs:(list)...)` `(*scan_substring:(list)...)` | Match the subpattern anchored *within a previously captured substring*; the list holds group numbers (absolute/relative) and/or names, e.g. `(*scs:(1,'AB',-2)...)` |

Script runs require UTF mode and Unicode support. `(*ACCEPT)` inside a
script run bypasses the script check — avoid combining them, as PCRE2 warns.

## 18. Start-of-pattern settings

`(*NAME)` items recognised only at the very start of a pattern, in upper
case. These set per-pattern behaviour that PCRE2 would otherwise take as
compile/match options.

| Item | Effect |
|---|---|
| `(*UTF)` | Treat pattern and subject as UTF-8 |
| `(*UCP)` | Unicode semantics for `\d` `\s` `\w` `\b` and POSIX classes |
| `(*NOTEMPTY)` | Empty matches are not allowed |
| `(*NOTEMPTY_ATSTART)` | Empty match not allowed at the starting position |
| `(*CR)` `(*LF)` `(*CRLF)` `(*ANYCRLF)` `(*ANY)` `(*NUL)` | Newline convention ([category 6](#6-dot-and-newline-handling)) |
| `(*BSR_ANYCRLF)` `(*BSR_UNICODE)` | What `\R` matches |
| `(*CASELESS_RESTRICT)` | Same as `(?r)` |
| `(*TURKISH_CASING)` | Turkish/Azeri i-dottedness under `i` |

Several may be combined in any order: `(*UTF)(*UCP)(*ANY)...`.

---

## Excluded constructs

Everything below is **excluded by design**, not "work remaining". Each entry
states why, following the selection principle above. Anything PCRE2 itself
rejects is likewise rejected by zcre — those rejections are part of the
contract, verified by the differential suite.

### Pure API / engine-implementation items

These toggle internals of the PCRE2 C library. zcre's engines (a Pike VM and
a bounded backtracker, chosen per pattern at compile time) have no JIT, no
PCRE2-style start-up optimiser, and different resource accounting, so the
items would be no-ops at best and misleading at worst.

| Item | PCRE2 purpose | Why excluded |
|---|---|---|
| `(*NO_JIT)` | Disable JIT compilation | zcre has no JIT |
| `(*NO_START_OPT)` | Disable start-of-match optimisations | zcre's dispatch is not PCRE2's optimiser; nothing to disable |
| `(*NO_DOTSTAR_ANCHOR)` | Disable implicit anchoring of `.*` patterns | Implementation-specific optimisation switch |
| `(*NO_AUTO_POSSESS)` | Disable auto-possessification | Implementation-specific optimisation switch |
| `(*LIMIT_MATCH=d)` | Cap match-call budget | PCRE2-specific accounting unit; zcre exposes its own `Options.max_instructions` instead |
| `(*LIMIT_DEPTH=d)` / `(*LIMIT_RECURSION=d)` | Cap backtracking depth | Same: engine-specific budget, configured through the Zig API |
| `(*LIMIT_HEAP=d)` | Cap heap usage in KiB | zcre's allocation model is caller-controlled (explicit allocators), not a PCRE2 heap |

### Compile-option-only syntax

Reachable in PCRE2 only through C compile options that pattern text cannot
express; zcre has one canonical spelling instead.

| Item | PCRE2 gate | zcre stance |
|---|---|---|
| `\uhhhh` `\u{hh..}` `\U` | `ALT_BSUX` / `EXTRA_ALT_BSUX` | Rejected — use `\x{...}` / `\N{U+...}` |
| UTS#18 operators `&&` `--` `~~` `\|\|` in ordinary `[...]` | `ALT_EXTENDED_CLASS` | Use `(?[...])` set algebra instead |
| `\K` inside assertions | `EXTRA_ALLOW_LOOKAROUND_BSK` | Rejected, as PCRE2 does by default since 10.38 |

### Recognised-but-rejected (PCRE2 parity)

PCRE2 recognises these and errors; zcre errors too. Listed so nobody mistakes
them for gaps:

- `[[.a.]]` collating elements, `[[=a=]]` equivalence classes.
- `\F` `\l` `\L` (Perl case-forcing), `\u`/`\U` without ALT_BSUX.
- Bare `\N` `\B` `\R` `\X` `\A` inside character classes. (`\k` inside a
  class is *accepted* by PCRE2 as a literal `k`; zcre currently rejects it —
  a known divergence tracked in the differential report.)
- `(*MARK)` without a name (the name is mandatory).
- Perl code-execution constructs `(?{...})`, `(??{...})`, `(?p{...})` —
  PCRE2 does not implement them either.

### Not PCRE2 syntax at all

Sometimes mistaken for PCRE syntax; absent from the reference document:

- `\b{start}` `\b{end}` `\b{start-half}` … (Perl/Oniguruma braced boundaries).
- `(?~...)` absence operator (Oniguruma).
- `\p{Letter}`-style long property names and `Is`-prefixed scripts (Perl).

---

## Engine dispatch and semantics notes

Both API paths share one parser/compiler and dispatch per pattern:

- Patterns without back-references, atomic groups, possessive quantifiers or
  nullable unbounded repeats run on a **Pike VM** with leftmost-first (Perl)
  priority and linear-time guarantees.
- Patterns needing capture-memory semantics run on a **bounded backtracking
  engine** with PCRE2 capture rules; instruction budget via
  `Options.max_instructions`.

Semantics worth knowing (all verified against PCRE2 by the differential
suite):

- Alternation is ordered: `foo|foobar` prefers `foo`.
- A failed branch discards its captures; a successful negative assertion
  retains none.
- `\G` anchors to the search start position of the current attempt, which
  advances during global iteration.
- Quantified nullable groups terminate when an iteration consumes nothing.

See the [API reference](/api/) for the compile-time and runtime surfaces, and
the [compatibility policy](/compatibility/) for capability-level alignment.
