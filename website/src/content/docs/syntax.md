---
title: Supported Syntax
description: The PCRE-flavoured syntax subset zcre compiles at comptime.
---

zcre follows a practical PCRE/Perl subset. Ordinary patterns run on a Pike
VM with leftmost-first priority; back-references, atomic groups, possessive
quantifiers, and nullable unbounded repeats use the bounded backtracking
engine.

## Supported constructs

- Literals, `.`, character classes and ranges, negated classes, and POSIX
  classes such as `[[:digit:]]`
- Greedy, lazy, and possessive `*`, `+`, `?`, and `{m}`, `{m,n}`, `{m,}`
- Numbered captures, non-capturing groups, alternation, and named captures
  via `(?<name>...)` or `(?P<name>...)`
- Numbered back-references (`\1`, `\g{1}`) and named references (`\k<name>`,
  `\g{name}`, `(?P=name)`)
- Positive and negative look-ahead; positive and negative fixed-width
  look-behind
- Atomic groups `(?>...)`
- Inline flags `i`, `m`, `s`, `x`, including scoped forms such as `(?i:...)`;
  `Options` provides the same flags
- Anchors `^`, `$`, `\A`, `\z`, `\Z`, `\G`, and word boundaries `\b` / `\B`
- Shorthand classes `\d`, `\w`, `\s`, `\h`, `\v` and their uppercase
  negations; quoted literals `\Q...\E`; control, hexadecimal, Unicode, octal,
  and newline escapes including `\R`

## Semantics notes

- Character classes and shorthand classes operate on **bytes**; `\w` and
  `\b` use ASCII word characters.
- UTF-8 text can be searched, but a dot or class consumes one byte at a
  time; Unicode properties and grapheme clusters are not available.
- Look-behind must have a fixed byte width.
- Recursion, subroutine calls, conditionals, callouts, and backtracking
  control verbs are unsupported and produce a compile error.
- `Options.max_instructions` limits parser/compiler expansion; zero selects
  the default limit.
