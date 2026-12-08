---
title: Compatibility
description: zcre's compatibility policy with PCRE2 — the syntax support matrix, byte vs UTF mode, and the differences between the compile-time and runtime APIs.
---

zcre has two compatibility axes that are tracked separately:

- **Syntax and capabilities target PCRE2 10.49.** The goal is to support the full
  PCRE2 10.49 pattern syntax and the same set of capabilities — matching,
  capture, iteration, replacement, and so on. Nothing is excluded by design:
  where zcre does not yet support a PCRE2 construct, it fails loudly (a compile
  error with a byte offset) rather than behaving differently, and the
  construct is simply work remaining on the matrix below. The differential
  suite (`tests/differential-tests/differential.py`) now centers on a curated
  syntax catalog for the pinned release, keeps unsupported syntax families as
  explicit skipped placeholders, and supplements that matrix with a
  deterministic generated corpus.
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
  (including BSD `[[:<:]]` / `[[:>:]]` word boundaries)
- greedy, lazy, and possessive quantifiers `*`, `+`, `?`, `{m,n}`
- numbered, non-capturing, and named groups (`(?<name>...)`, `(?P<name>...)`)
- alternation with leftmost-first (Perl) priority
- numbered and named back-references (`\1`, `\g{1}`, `\g<1>`, `\g'1'`,
  `\k<name>`, `\g{name}`, `(?P=name)`), relative forms (`\g{-1}`, `\g{+1}`),
  and `\8`/`\9` octal-vs-reference rules
- positive/negative look-ahead and fixed- or variable-width look-behind
- atomic groups `(?>...)`, including non-atomic look-aheads (`(?*...)` /
  `(*napla:...)`)
- recursion `(?R)`, `(?0)`, `(?n)`, named subroutine calls `(?&name)`,
  `(?P>name)` and Oniguruma `\g<name>` / `\g'name'`, plus
  `(?(DEFINE)...)`-style subroutine definitions
- conditional groups: `(?(n)...)`, `(?(<name>)...)`, `(?(R)...)`,
  assertion conditions, and `VERSION` conditions
- backtracking control verbs: `(*ACCEPT)` `(*FAIL)` `(*COMMIT)` `(*PRUNE)`
  `(*SKIP)` `(*THEN)` and named `(*MARK:name)` / `(*SKIP:name)`
- branch reset groups `(?|...)`
- `\K` match start reset
- duplicate capture group names under `(?J)`
- inline flags `i` `m` `s` `x` `xx` `U` `n`, scoped or scoped-with-reset
  forms (`(?i:...)`, `(?^)`, `(?^:...)`)
- anchors `^` `$` `\A` `\z` `\Z` `\G`, word boundaries `\b` / `\B`
- `\d` `\w` `\s` `\h` `\v` and negations, `\Q...\E` (including inside
  character classes), `\x` `\u` `\U` `\o{}` `\N{U+hhhh}`, `\cX`, `\0`,
  `\R`, `\N`
- Unicode property escapes `\p{...}` / `\P{...}` (general category,
  script, script extensions `scx:`, binary properties, and Bidi class),
  and grapheme clusters `\X` — available in UTF mode (`(*UTF)` or
  `Options.utf`)
- Callouts `(?C)` / `(?C123)` / `(?C"name")` — supported in the runtime
  path via `RuntimeRegex.setCallout`; silently ignored in the comptime
  path (functions cannot be called at comptime)
- Non-atomic look-behinds `(?*<=...)` / `(*naplb:...)`
- `(*UTF)` / `(*UCP)` mode switches; Unicode-aware `\w`, `\d`, `\s`, `\b`
  and case-insensitive matching under `(*UCP)`
- Newline conventions: `(*CR)`, `(*LF)`, `(*CRLF)`, `(*ANYCRLF)`, `(*ANY)`,
  `(*NUL)`, plus `(*BSR_ANYCRLF)` / `(*BSR_UNICODE)` for `\R`
- Start-of-pattern items: `(*NOTEMPTY)`, `(*NO_START_OPT)`,
  `(*LIMIT_MATCH=...)` and related options

### Not yet supported

Constructs the parser currently rejects with an explicit error. This is a
record of work remaining toward full **PCRE2 10.49** syntax support, not a
list of design exclusions. The differential report keeps these syntax families
visible as explicit placeholders so they cannot silently disappear from the
coverage story:

| Construct | Note |
|---|---|
| `[[.name.]]` | POSIX collating elements — PCRE2 10.49 itself rejects these (error 113); zcre rejects them with a PCRE2-compatible error message |
| `[[=name=]]` | POSIX equivalence classes — PCRE2 10.49 itself rejects these (error 113); zcre rejects them with a PCRE2-compatible error message |

Everything else in the pinned PCRE2 syntax is either listed under [Supported](#supported)
above or accepted as a compatibility no-op (for example `(*NO_AUTO_POSSESS)`,
`(*NO_START_OPT)` and `(*LIMIT_...)` items are recognized at the start of a
pattern; zcre's optimizer makes most of them irrelevant, so they change no
behavior).

### Unicode and byte mode

zcre matches **bytes by default**. A pattern compiled without UTF mode
treats the subject and the pattern as byte streams, so some supported
constructs behave differently from PCRE2 on non-ASCII input:

- `\w`, `\b`, `\d`, and case-insensitive matching use ASCII semantics; on
  UTF-8 text, PCRE2 (with UTF mode) matches Unicode-aware equivalents.
- `.` and character classes consume one byte at a time: a class can match a
  single byte of a multi-byte character, which PCRE2 never does in UTF
  mode.

To opt into Unicode-aware matching, use `(*UTF)` at the start of the
pattern, or `Options.utf` (`z.regexWith(pattern, .{ .utf = true })` and
`z.compileRuntime(alloc, pattern, .{ .utf = true })`):

- `.` and character classes match **code points**; literals and class
  ranges are Unicode-aware.
- `\w`, `\d`, `\s`, `\b` and case-insensitive matching use the same ASCII
  semantics as byte mode, **unless** `(*UCP)` is also set, in which case
  they use Unicode properties.
- Unicode property escapes (`\p{...}`, `\P{...}`) and grapheme clusters
  (`\X`) are only available in UTF mode; they fail with a compile error in
  byte mode.
- `\X` is a grapheme cluster as defined by the Unicode
  [grapheme cluster rules](https://www.unicode.org/reports/tr29/): a base
  character plus combining marks, ZWJ emoji sequences, and regional
  indicator pairs all count as one.
- `\N{U+hhhh}` escapes a code point by value, and `\x{hhhh}` ranges above
  `0xFF` are accepted as code points.

The current default remains byte-oriented matching; as UTF/UCP usage
spreads, this section will keep shrinking.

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
| Replacement | `replaceAll(allocator, input, replacement)` — same `$0`…`$9`, `${name}`, `$$` template | `replaceAll(allocator, input, replacement)` — same template |
| One-shot helpers | `zcre.match` / `zcre.search` / `zcre.find` / `zcre.replaceAll` free functions | None — construct a `RuntimeRegex` first |
| Comptime matching | Supported | Not applicable |
| Memory while matching | None — static patterns need no allocator, even at runtime | Scratch memory is allocated per match from the stored allocator |
| Unicode options | `Options.utf`, `Options.ucp`, `Options.newline`, `Options.ungreedy`, `Options.no_auto_capture`, `Options.dup_names`, `Options.extended_more`, `Options.bsr_anycrlf` | Same fields; `Flags.fromOptions` resolves them into the parser's working flag set |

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
