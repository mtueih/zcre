---
title: Compatibility
description: zcre's compatibility policy with PCRE2 — the selection principle, what is aligned, what is excluded by design, and the differences between the compile-time and runtime APIs.
---

zcre tracks two compatibility axes separately:

- **Syntax targets PCRE2 as the de-facto standard.** The reference document
  is the [pcre2pattern manual](https://github.com/PCRE2Project/pcre2/blob/main/doc/pcre2pattern.adoc)
  on PCRE2's `main` branch (no pinned release — `main` is the living
  reference). Where PCRE2 differs from Perl, zcre follows PCRE2. The full
  contract — every accepted construct plus every exclusion with its reason —
  lives in the [Syntax Reference](/syntax/); the compact category map is the
  [Syntax Overview](/syntax-overview/).
- **Capabilities mirror PCRE2; signatures follow Zig.** Search, full match,
  capture extraction, iteration, replacement — PCRE2 decides *which*
  capabilities exist and how they behave; Zig decides the shape of every
  signature (explicit allocators, caller-provided buffers, distinct names
  like `findFrom` / `findAt` instead of overloads).

## Selection principle

Pattern syntax splits into two kinds:

1. **Content and matching logic** — syntax describing what the subject looks
   like, or controlling how matching proceeds (assertions, backtracking
   verbs, recursion, script runs, …). zcre aligns with PCRE2 on all of it and
   keeps following new constructs as they land upstream.
2. **Pure API / engine-implementation items** — switches for PCRE2's JIT,
   internal optimisations, or resource budgets (`(*NO_JIT)`,
   `(*NO_START_OPT)`, `(*NO_DOTSTAR_ANCHOR)`, `(*NO_AUTO_POSSESS)`,
   `(*LIMIT_MATCH=d)`, `(*LIMIT_DEPTH=d)`, `(*LIMIT_HEAP=d)`). These are
   meaningless for zcre's architecture and are **excluded by design**, not
   pending work. The complete exclusion list with reasons is in the
   [Syntax Reference](/syntax/#excluded-constructs).

Unsupported-but-recognised constructs fail loudly: a compile error with a
byte offset, never silent divergence. Constructs PCRE2 itself rejects
(`[[.a.]]`, `\F`, bare `(*MARK)`, …) are rejected by zcre too — that parity
is part of the contract.

## Verification

The differential suite (`tests/differential-test/`) compiles every pattern
of a hand-written catalog — organised by the same eighteen categories as the
[Syntax Overview](/syntax-overview/) — through both zcre and a real PCRE2
build, and compares behaviour on every input. Results are published to the
[Differential results](/differential-result/) page; the README carries the
summary table.

## Unicode and byte mode

Patterns are byte-oriented by default. `(*UTF)` switches pattern and subject
to UTF-8: `.`, classes, and caseless matching operate on code points, and
`\p{...}` / `\X` become available. `(*UCP)` gives `\d` `\s` `\w` `\b` and
POSIX classes Unicode semantics. Invalid UTF-8 in the subject fails the
match rather than crashing.

## Compile-time vs runtime API

Both paths share one parser/compiler and one engine pair, so the syntax
contract above holds identically for both. They differ only in result types
and resource control:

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

The one intentional behavioural difference: callouts (`(?C...)`) invoke a
registered callback on the runtime path (`setCallout`) and pass silently on
the compile-time path, where no runtime exists to call into.
