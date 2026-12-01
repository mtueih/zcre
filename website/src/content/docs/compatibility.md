---
title: Compatibility
description: zcre's compatibility policy with PCRE2 — the syntax support matrix, current byte-oriented behavior, and the differences between the compile-time and runtime APIs.
---

zcre has two compatibility axes that are tracked separately:

- **Syntax and capabilities target PCRE2.** The goal is to support the full
  PCRE2 pattern syntax and the same set of capabilities — matching, capture,
  iteration, replacement, and so on. Nothing is excluded by design: where
  zcre does not yet support a PCRE2 construct, it fails loudly (a compile
  error with a byte offset) rather than behaving differently, and the
  construct is simply work remaining on the matrix below. The differential
  suite (`tests/differential-tests/differential.py`) compares zcre against
  PCRE2 on thousands of generated patterns on every CI push and keeps this
  honest.
- **PCRE2 is the reference for the API surface as well.** The methods zcre
  offers mirror what PCRE2 provides — search, full match, capture
  extraction, iteration, replacement. PCRE2 stays the reference for *which*
  capabilities exist and how they behave; the concrete signatures and names
  are then chosen to fit Zig itself. The language has no overloading, so
  closely related variants get distinct names (`findFrom` / `findAt`);
  explicit allocators and caller-provided capture buffers replace PCRE2's
  context and match-data objects. PCRE2 informs the API; Zig decides the
  shape of every signature.

## PCRE2 syntax support matrix

One matrix serves both the compile-time and runtime paths. This is a
structural property, not a coincidence: both paths call the same parser and
the same compiler (`src/parser.zig` → `src/compiler.zig`), and both dispatch
to the same pair of engines (Pike VM / bounded backtracking) per pattern.
Syntax support is therefore identical today and is expected to remain so as
new syntax lands — a construct is added once and works on both paths. The
only plausible split is a construct that fundamentally needs a runtime value
(callouts requiring a callback being the expected case); if that ever
happens, it will be recorded in the API-differences table below.

### Supported

Everything listed on the [Syntax Reference](/syntax/) page, in particular:

- literals, `.`, classes, ranges, negation, POSIX classes `[[:digit:]]`
- greedy, lazy, and possessive quantifiers `*`, `+`, `?`, `{m,n}`
- numbered, non-capturing, and named groups (`(?<name>...)`, `(?P<name>...)`)
- alternation with leftmost-first (Perl) priority
- numbered and named back-references (`\1`, `\g{1}`, `\g<1>`, `\g'1'`,
  `\k<name>`, `\g{name}`, `(?P=name)`)
- positive/negative look-ahead and fixed-width positive/negative look-behind
- atomic groups `(?>...)`
- inline flags `i` `m` `s` `x`, globally or scoped (`(?i:...)`)
- anchors `^` `$` `\A` `\z` `\Z` `\G`, word boundaries `\b` / `\B`
- `\d` `\w` `\s` `\h` `\v` and negations, `\Q...\E`, `\x` `\u` `\U` `\o{}`,
  `\cX`, `\0`, `\R`, `\N`

### Not yet supported

Constructs the parser currently rejects with an explicit error. This is a
record of work remaining toward full PCRE2 syntax support, not a list of
design exclusions:

| Construct | Note |
|---|---|
| `\p{...}`, `\P{...}` | Unicode properties — requires Unicode tables, in addition to the byte-oriented matching below |
| `\X`, `\C` | Grapheme clusters; single code unit |
| `(*UTF)`, `(*UCP)` | UTF/UCP modes |
| `\g{-1}`, `\g{-n}` | Relative back-references |
| `\N{U+hhhh}` | Alternative code-point escape |
| `\Q...\E` inside classes | Currently rejected inside `[...]` only |
| `(?|...)` | Branch reset groups |
| `(?J)` | Duplicate capture group names |
| `\K` | Match reset — backtracking engine only |
| `(?R)`, `(?0)`, `(?1)`, `(?&name)`, `(?P>name)` | Recursion and subroutine calls — backtracking engine only |
| `(?(n)...)`, `(?(<name>)...)`, `(?(R)...)` | Conditionals — backtracking engine only |
| `(*ACCEPT)` `(*FAIL)` `(*COMMIT)` `(*PRUNE)` `(*SKIP)` `(*THEN)` `(*MARK:name)` | Backtracking control verbs — backtracking engine only |
| `(*CR)` `(*LF)` `(*CRLF)` `(*ANY)` `(*ANYCRLF)` `(*BSR_ANYCRLF)` | Newline conventions |
| `(?xx)` | Extra-extended (free-form) flag |
| `(?C...)` | Callouts — requires a callback API; expected to be runtime-only, the one construct where the compile-time path may trail |

Constructs above the callouts row only need the backtracking engine, which
is shared by both paths — patterns containing them will simply skip the
Pike VM, the same way back-references do today.

### Current byte-oriented behavior

zcre matches bytes today, so some supported constructs behave differently
from PCRE2 on non-ASCII input:

- `\w`, `\b`, `\d`, and case-insensitive matching use ASCII semantics; on
  UTF-8 text, PCRE2 (with UTF mode) matches Unicode-aware equivalents.
- `.` and character classes consume one byte at a time: a class can match a
  single byte of a multi-byte character, which PCRE2 never does in UTF mode.
- Look-behind must have a fixed byte width (PCRE2 allows variable length).
- `\h` and `\v` cover byte ranges, not the full Unicode space PCRE2 uses
  in UTF mode.

These reflect how far the implementation currently reaches, not permanent
choices; as UTF mode and Unicode properties land, the divergences above
narrow toward zero.

## Compile-time vs runtime API

The two paths share one parser and one pair of engines, so **syntax support
is identical**. The differences are about *when* the pattern is compiled
and *how* results come back:

| Aspect | Compile-time (`zcre.regex`) | Runtime (`zcre.compileRuntime`) |
|---|---|---|
| Pattern source | Must be known at compile time | Any runtime string |
| Compilation failure | Compile error at the call site — no error union | `CompileError`; `compileRuntimeDiag` also fills a `Diagnostic` (offset + message) |
| Regex value | Zero-sized value; all data in type-level constants | `RuntimeRegex` owning an arena; call `deinit()` when done |
| Match result | Typed `Match` — group count is part of the type, `get()` bounds-checks at comptime, `named()` takes a comptime name | `?Range` plus a caller-provided `caps` buffer; `captureView(input, caps)` gives a null-safe `CaptureView` |
| Capture storage | Returned inline with the match; no allocation | Caller allocates `[]usize` with `2 * captureCount()` slots; methods return `error.CapturesBufferTooSmall` rather than hiding the problem |
| Iteration | `findAll(input)` yields `Match` values | `findAll(input)` yields `?Range`; `findAllCaptures(input, caps)` yields `CaptureView` values that reuse one buffer |
| One-shot helpers | `zcre.match` / `zcre.search` / `zcre.find` / `zcre.replaceAll` free functions | None — construct a `RuntimeRegex` first |
| Comptime matching | Supported | Not applicable |
| Memory while matching | None — static patterns need no allocator, even at runtime | Scratch memory is allocated per match from the stored allocator |

The method names are deliberately the same on both sides (`isMatch`,
`match`, `search`/`find`, `findFrom`, `findAt`, `findAll`, `replaceAll`,
`captureIndex`, `captureName`), so code can move between the paths with
minimal changes — only the result types differ.

```zig
// Compile-time: typed result, no allocator anywhere.
const re = zcre.regex("(?<year>\\d{4})-(?<month>\\d{2})");
if (re.search("released 2026-11-28")) |m| {
    const year = m.named("year").?; // comptime name lookup
    _ = year;
}

// Runtime: same methods, untyped ranges + caller-owned capture slots.
var rt = try zcre.compileRuntime(alloc, "(?<year>\\d{4})-(?<month>\\d{2})", .{});
defer rt.deinit();
var caps: [6]usize = undefined;
if (try rt.findCaptures("released 2026-11-28", &caps)) |_| {
    const view = rt.captureView("released 2026-11-28", &caps);
    const year = view.named("year").?; // runtime-safe, still no allocation
    _ = year;
}
```
