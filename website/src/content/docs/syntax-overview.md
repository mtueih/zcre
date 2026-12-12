---
title: Syntax Overview
description: A compact map of the pattern syntax zcre supports — eighteen non-overlapping categories, each linking into the full reference.
---

zcre's pattern syntax is PCRE-flavoured; the authority is the PCRE2
[pcre2pattern](https://github.com/PCRE2Project/pcre2/blob/main/doc/pcre2pattern.adoc)
manual (`main` branch). This page is the compact map: **eighteen categories,
no overlap** — every construct belongs to exactly one. The same categories
organise the [full reference](/syntax/), the differential-test catalog, and
its report.

| # | Category | Representative syntax | What it covers |
|---|----------|----------------------|----------------|
| 1 | Literals and escapes | `abc` `\.` `\Q...\E` `\x41` `\o{101}` `\N{U+0041}` `\cA` | Literal text, metacharacter escaping, control and numeric character escapes |
| 2 | Character types | `\d` `\s` `\w` `\h` `\v` `\R` `\N` + negations | Shorthand single-character sets; ASCII vs Unicode scope |
| 3 | Unicode properties and graphemes | `\p{L}` `\p{Greek}` `\P{...}` `\X` `\C` | Property matching, scripts, grapheme clusters, code units |
| 4 | Character classes | `[a-z]` `[^...]` `[[:alpha:]]` `(?[...])` | Bracketed sets, ranges, POSIX classes, set algebra |
| 5 | Anchors and boundaries | `^` `$` `\A` `\Z` `\z` `\G` `\b` `\B` `\K` | Zero-width position assertions and match-start reset |
| 6 | Dot and newline handling | `.` `(*CR)` `(*ANY)` `(*BSR_UNICODE)` | What "any character" and "newline" mean |
| 7 | Groups and capturing | `(...)` `(?:...)` `(?<name>...)` `(?|...)` `\|` | Grouping, capture numbering/naming, alternation |
| 8 | Quantifiers and atomic groups | `*` `+` `?` `{n,m}` lazy `?` possessive `+` `(?>...)` | Repetition counts, greediness modes, atomicity |
| 9 | Back-references | `\1` `\g{1}` `\g{-1}` `\k<name>` `(?P=name)` | Matching previously captured text |
| 10 | Assertions | `(?=...)` `(?!...)` `(?<=...)` `(?<!...)` `(?*...)` `(*pla:...)` | Zero-width group tests; atomic and non-atomic forms |
| 11 | Recursion and subroutine calls | `(?R)` `(?1)` `(?&name)` `\g<name>` `(?(DEFINE)...)` | Re-matching a group's pattern |
| 12 | Conditional groups | `(?(1)...\|...)` `(?(R)...)` `(?(VERSION>=...)...)` | Branching on captures, recursion, version, assertions |
| 13 | Comments and extended mode | `(?#...)` `(?x)` `(?xx)` | In-pattern comments and whitespace rules |
| 14 | Inline options | `(?i)` `(?m)` `(?s)` `(?U)` `(?J)` `(?n)` `(?r)` `(?aD)` `(?^)` | Mid-pattern option changes and scoping |
| 15 | Backtracking control verbs | `(*ACCEPT)` `(*FAIL)` `(*COMMIT)` `(*PRUNE)` `(*SKIP)` `(*THEN)` `(*MARK:...)` | Steering the backtracking engine |
| 16 | Callouts | `(?C)` `(?C1)` `(?C'text')` | Application callback points |
| 17 | Script runs and substring scanning | `(*sr:...)` `(*asr:...)` `(*scs:(...)...)` | Same-script enforcement; matching inside captured substrings |
| 18 | Start-of-pattern settings | `(*UTF)` `(*UCP)` `(*NOTEMPTY)` `(*TURKISH_CASING)` | Per-pattern mode settings at the pattern head |

Pure API/engine items (`(*NO_JIT)`, `(*LIMIT_MATCH=d)`, optimisation
switches, …) are **excluded by design** — see
[Excluded constructs](/syntax/#excluded-constructs) for the full list and
reasons.
