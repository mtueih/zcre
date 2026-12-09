<div align="right">

**English** | [简体中文](README.zh-CN.md)

</div>

# zcre

[![Functional Tests](https://github.com/mtueih/zcre/actions/workflows/functional-tests.yml/badge.svg)](https://github.com/mtueih/zcre/actions/workflows/functional-tests.yml)
[![Differential Tests](https://github.com/mtueih/zcre/actions/workflows/differential-tests.yml/badge.svg)](https://github.com/mtueih/zcre/actions/workflows/differential-tests.yml)
[![Benchmark Tests](https://github.com/mtueih/zcre/actions/workflows/benchmark-tests.yml/badge.svg)](https://github.com/mtueih/zcre/actions/workflows/benchmark-tests.yml)



**zcre** (Zig Comptime Regular Expressions) is a PCRE-flavoured
regular expression library for Zig. Patterns passed to `zcre.regex` are parsed and
compiled entirely at comptime; the resulting expressions can match at runtime or
during comptime evaluation. A `RuntimeRegex` is available for patterns that are
only known at runtime. Matching is byte-oriented by default; `(*UTF)` mode adds
code-point matching, Unicode property escapes, and grapheme clusters.



## Why zcre

- **Compile-time compiled, zero runtime setup.** A pattern is a value of a
  zero-sized type; all program data lives in type-level constants. No
  allocator, no construction, no teardown for static patterns.
- **Practical PCRE semantics.** Ordinary patterns run on a Pike VM with
  leftmost-first (Perl) priority. Constructs a linear-time engine cannot
  express — back-references, atomic groups, possessive quantifiers, nullable
  unbounded repeats — fall back to a bounded backtracking engine with PCRE
  capture semantics.
- **Verified against PCRE2 10.49.** A differential suite
  (`tests/differential-tests/differential.py`) combines a curated syntax catalog with a deterministic supplemental corpus.
                  <!-- differential-results:start -->
  Differential testing is pinned to **PCRE2 10.49**. The curated syntax matrix covers **17 supported** syntax families and keeps **4 constructs** visible as explicit skipped placeholders. CI currently runs **9,162 executed comparisons with 0 mismatches**.
  <!-- differential-results:end -->
- **Matched against CTRE.** Paired benchmarks (`tests/benchmark-tests/`) run identical
  workloads in both engines on the same machine and verify that both agree on
  match counts and checksums before comparing times.
  [CTRE](https://github.com/hanickadot/compile-time-regular-expressions) is a
  header-only C++20 compile-time regex library; the harness pins v3.11.0 (the
  latest release) so results stay comparable.

### Design goals

- **PCRE2 is the compatibility target.** zcre aims to support the full
  PCRE2 pattern syntax and the same set of capabilities — matching, capture,
  iteration, replacement. Anything outside the supported set fails loudly
  (a compile error with an offset), never with silently divergent behavior.
  The differential suite keeps this honest.
- **PCRE2 is the reference for the API surface as well.** The methods zcre
  offers mirror what PCRE2 provides — search, full match, capture
  extraction, iteration, replacement. PCRE2 stays the reference for *which*
  capabilities exist and how they behave; the concrete signatures and names
  are chosen to fit Zig itself (no overloading means related variants get
  distinct names; explicit allocators and caller-provided buffers replace
  PCRE2's context objects).
- **Compile-time first, runtime complete.** Compile-time and runtime
  patterns share one parser, one compiler, and one pair of engines, so both
  support exactly the same syntax — by construction, not by convention.
  If a construct ever proves impractical to compile at comptime, the
  runtime path may support it first; the
  [compatibility page](https://zcre.pages.dev/compatibility/) records the
  status of every PCRE2 construct and lists the compile-time vs runtime API
  differences.

### Feature comparison with CTRE

Based on the CTRE v3.x documentation. ✅ = supported, ⚠️ = partial,
❌ = not supported.

| Feature | zcre | CTRE |
|---|:---:|:---:|
| Compile-time pattern compilation | ✅ | ✅ |
| Matching during comptime evaluation | ✅ | ✅ |
| Runtime pattern compilation | ✅ | ❌ |
| Numbered and named captures | ✅ | ✅ |
| Look-ahead (positive/negative) | ✅ | ✅ |
| Non-atomic look-ahead | ✅ | ❌ |
| Fixed-width look-behind (positive/negative) | ✅ | ❌ |
| Variable-width look-behind | ✅ | ❌ |
| Back-references (numbered, named, relative) | ✅ | ❌ |
| Recursion and subroutine calls | ✅ | ❌ |
| Conditional groups | ✅ | ❌ |
| Backtracking control verbs | ✅ | ❌ |
| Branch reset groups `(?|...)` | ✅ | ❌ |
| Atomic groups `(?>...)` | ✅ | ✅ |
| Possessive quantifiers (`*+`, `++`, `?+`) | ✅ | ✅ |
| POSIX classes such as `[[:digit:]]` | ✅ | ❌ |
| Inline flags `i` `m` `s` `x` `xx` `U` `n`, incl. scoped `(?i:...)` | ✅ | ⚠️ |
| Newline conventions `(*CR)` `(*CRLF)` `(*ANY)` etc. | ✅ | ❌ |
| Replace-all with `$1` / `${name}` templates | ✅ | ❌ |
| Iterator over all matches | ✅ | ❌ |
| Unicode properties `\p{...}` / `\P{...}` | ✅ (UTF mode) | ⚠️ |
| Grapheme clusters `\X` | ✅ (UTF mode) | ⚠️ |
| `(*UTF)` / `(*UCP)` Unicode modes | ✅ | ❌ |

## Benchmarks

Performance is tracked as a **live, CI-measured comparison against CTRE**:
the [Benchmark tests workflow](.github/workflows/benchmark-tests.yml) re-measures the
full scenario matrix — **platform × corpus density × result usage** — on
Linux, macOS, and Windows runners, and rewrites the table below on every
push to `main`. The benchmark workflow is informational: timings have no
pass/fail threshold, and it never fails because zcre is slower or faster
than CTRE; it only fails if a benchmark binary cannot run at all.
Correctness is verified separately by the functional CI (test suite + PCRE2
differential test), not here.

<!-- benchmark-results:start -->
| platform | scenario | zcre (ms) | CTRE (ms) | zcre / CTRE |
|---|---|---:|---:|---:|
| macos-latest | bool-dense | 55 | 57 | 0.96 |
| macos-latest | captures-dense | 58 | 65 | 0.89 |
| macos-latest | bool-sparse | 68 | 100 | 0.68 |
| macos-latest | captures-sparse | 76 | 114 | 0.67 |
| ubuntu-latest | bool-dense | 26 | 18 | 1.44 |
| ubuntu-latest | captures-dense | 31 | 27 | 1.15 |
| ubuntu-latest | bool-sparse | 42 | 31 | 1.35 |
| ubuntu-latest | captures-sparse | 40 | 48 | 0.83 |
| windows-latest | bool-dense | 27 | 24 | 1.12 |
| windows-latest | captures-dense | 32 | 135 | 0.24 |
| windows-latest | bool-sparse | 41 | 47 | 0.87 |
| windows-latest | captures-sparse | 42 | 276 | 0.15 |

_Generated 2026-12-08T03:48Z · commit `9fa363a6` · full report: [benchmark-results.md](website/data/benchmark-results.md)_
<!-- benchmark-results:end -->


Each scenario scans 1.5 million short lines (300,000 lines × 5 rounds);
reported time is the best of repeated runs, and both engines must scan
identical corpora. Methodology, scenario matrix, and reproduction steps are
documented on the website's [Benchmarks](https://zcre.pages.dev/benchmarks/)
page, which also renders the full latest per-platform CI tables.

By contrast, the **feature comparison** above is platform-independent and
static: it reflects zcre's supported syntax and CTRE's documented
capabilities, and is updated by hand when either changes. Functional
correctness does not depend on CI runs — it is established by the
differential suite and can be reproduced locally with
`tests/differential-tests/differential.py`.

## Website

The project site is built with [Astro](https://astro.build) +
[Starlight](https://starlight.astro.build) from `website/` and deployed to
**Cloudflare Pages** at **[zcre.pages.dev](https://zcre.pages.dev)** through
Cloudflare's Git integration — there is no deployment workflow; Cloudflare
rebuilds the site on every push to `main`.
It mirrors this documentation in English and Simplified Chinese, and its
Benchmarks page renders the live CI tables from
`website/data/benchmark-results.md`, so it refreshes automatically whenever the
Benchmark tests workflow publishes fresh numbers.

Dashboard setup (Workers & Pages → Create → Pages → Connect to Git):

- Production branch: `main`
- Framework preset: Astro (or none, with the settings below)
- Root directory: `website`
- Build command: `pnpm run build` (Cloudflare detects `pnpm-lock.yaml`
  automatically; otherwise set the PNPM_VERSION variable, e.g. `12`)
- Build output directory: `dist`
- Environment variable: `SITE` = the project's `*.pages.dev` URL
  (Cloudflare Pages serves the site at the domain root, so no base path is
  needed)
- Build watch paths (optional): `website/**`
  to avoid rebuilding on unrelated commits

Local development:

```text
cd website
pnpm install
pnpm run dev
```

## Quick start

Requirements: Zig 0.17.0 or newer (CI pins the `minimum_zig_version` of
0.17.0; local development may use a newer release). zcre is
platform-independent Zig code; matching is byte-oriented.

Add zcre as a dependency in your `build.zig.zon`:

```zig
.dependencies = .{
    .zcre = .{ .path = "../zcre" },
},
```

Then import its module from your `build.zig`:

```zig
const zcre = b.dependency("zcre", .{
    .target = target,
    .optimize = optimize,
}).module("zcre");

exe.root_module.addImport("zcre", zcre);
```

Replace `../zcre` with the path to this checkout, or use a package URL and
hash for a published dependency.

### Compile-time patterns

```zig
const zcre = @import("zcre");

pub fn main() void {
    const date = zcre.regex("(?<year>\\d{4})-(?<month>\\d{2})-(?<day>\\d{2})");
    if (date.search("released 2026-11-28")) |m| {
        const year = m.named("year").?;
        const whole_date = m.slice();
        _ = year;
        _ = whole_date;
    }
}
```

`regex` returns a zero-sized type whose pattern is compiled at comptime. Use
`regexWith(pattern, options)` to set compile options. The main matching
methods are:

- `isMatch(input)` — whether the pattern occurs anywhere
- `search(input)` / `find(input)` — leftmost match and typed captures
- `match(input)` — match the whole input and return typed captures
- `findFrom(input, start)` / `findAt(input, start)` — search from or match at
  a byte offset
- `findAll(input)` — iterate over matches
- `replaceAll(allocator, input, replacement)` — replace matches using `$0`…`$9`,
  `${name}`, and `$$`

Capture groups are available with `m.get(1)`, `m.named("year")`, or
`m.capture(index)`. The result also provides `slice()`, `start()`, `end()`,
and `range()`.

### Runtime patterns

```zig
var re = try zcre.compileRuntime(allocator, "(?<word>\\w+)", .{});
defer re.deinit();

if (re.find("hello world")) |range| {
    const text = range.slice("hello world");
    _ = text;
}
```

`RuntimeRegex` owns compiled data in an arena and must be deinitialized. Its
`match` and `find` methods return byte ranges. Use `matchCaptures` or
`findCaptures` to fill a caller-provided array of `2 * (captureCount())` byte
offsets; they return `error.CapturesBufferTooSmall` when the buffer cannot
hold every group, which is distinct from "no match" (`null`). Pass the filled
slots to `re.captureView(input, caps)` for a null-safe view with named-group
lookup, iterate matches with `findAllCaptures`, or replace every match with
`replaceAll` (same `$0`…`$9`, `${name}`, `$$` template as the compile-time
API). `compileRuntimeDiag` also reports a diagnostic message and pattern
offset when compilation fails.

## Supported syntax

- Literals, `.`, character classes and ranges, negated classes, and POSIX
  classes such as `[[:digit:]]`, plus BSD word boundaries `[[:<:]]` / `[[:>:]]`
- Greedy, lazy, and possessive `*`, `+`, `?`, and `{m}`, `{m,n}`, `{m,}`
- Numbered captures, non-capturing groups, alternation, and named captures via
  `(?<name>...)` or `(?P<name>...)`
- Branch reset groups `(?|...)`; duplicate capture group names with `(?J)`
- Numbered back-references (`\1`, `\g{1}`), named references
  (`\k<name>`, `\g{name}`, `(?P=name)`), and relative references (`\g{-1}`, `\g{+1}`)
- Positive and negative look-ahead, including non-atomic look-aheads
  (`(?*...)` / `(*napla:...)`); positive and negative look-behind (fixed- or
  variable-width, but not unbounded)
- Atomic groups `(?>...)`
- Recursion `(?R)` / `(?0)`, absolute and relative subroutine calls, and
  `(?(DEFINE)...)` subroutine definitions
- Conditional groups: group-number, name, recursion, assertion, and
  `VERSION` conditions
- Backtracking control verbs: `(*ACCEPT)`, `(*FAIL)`, `(*COMMIT)`,
  `(*PRUNE)`, `(*SKIP)`, `(*THEN)`, `(*MARK:name)`
- Callouts `(?C)` / `(?C123)` / `(?C"name")` — runtime path via
  `RuntimeRegex.setCallout`; comptime path ignores them
- Non-atomic look-behinds `(?*<=...)` / `(*naplb:...)`
- Inline flags `i`, `m`, `s`, `x`, `xx` (extended-more), `U` (ungreedy),
  `n` (no auto-capture), and `J` (duplicate names), including scoped forms
  such as `(?i:...)` and the reset form `(?^)`
- Anchors `^`, `$`, `\A`, `\z`, `\Z`, `\G`, and word boundaries `\b` / `\B`
- Shorthand classes `\d`, `\w`, `\s`, `\h`, `\v` and their uppercase
  negations; `\Q...\E` including inside character classes; `\x{hhhh}`,
  `\N{U+hhhh}` (UTF mode); common control, hexadecimal, octal, and
  newline escapes including `\R`
- Unicode property escapes `\p{...}` / `\P{...}` and grapheme clusters `\X`,
  available with `(*UTF)` mode; `(*UCP)` mode for Unicode-aware `\w`, `\d`,
  `\s`, `\b`, and case-insensitive matching
- Newline conventions: `(*CR)`, `(*LF)`, `(*CRLF)`, `(*ANYCRLF)`, `(*ANY)`,
  `(*NUL)`, plus `(*BSR_ANYCRLF)` / `(*BSR_UNICODE)` for `\R`

By default, matching is byte-oriented: `.` and classes consume one byte at a
time, and `\w`, `\b`, and case folding use ASCII semantics. `(*UTF)` switches
to code-point mode; `(*UCP)` adds Unicode property semantics to the shorthand
classes. Look-behind must be finite (variable-width is accepted; unbounded is
an error). POSIX collating elements (`[[.name.]]`) and equivalence classes
(`[[=name=]]`) are rejected, matching PCRE2 10.49's behavior.

## Project layout

| path | contents |
|---|---|
| `src/parser.zig` | pattern parser producing an AST |
| `src/ast.zig` | AST arena and node definitions |
| `src/compiler.zig` | AST → program compiler, first-byte/required-byte metadata |
| `src/program.zig` | program representation (`View`, `FastRepeat`) |
| `src/matcher.zig` | Pike VM (captures and boolean variants) |
| `src/backtrack.zig` | bounded backtracking engine + compile-time expanded fast path |
| `src/static.zig` | static regex dispatch (short-input probes, prefilters) |
| `src/runtime.zig` | runtime-compiled regex |
| `src/match.zig` | typed match results |
| `src/unicode.zig` | Unicode property lookup and UTF-8 helpers |
| `src/unicode_tables.zig` | generated Unicode data tables (UCD 17.0.0) |
| `src/root.zig` | public API |
| `tests/*.zig` | black-box API test suite, split to bound compile memory |
| `tests/differential-tests/` | PCRE2 differential suite: corpus generator, capture dumpers |
| `tests/benchmark-tests/` | paired zcre / CTRE benchmark binaries and reporting scripts |

## Development

```text
zig build test                                   # run the test suite
zig build -Doptimize=ReleaseFast bench           # build the zcre benchmark binary
zig build dump                                   # build the differential-test dumper
python tests/differential-tests/differential.py <zcre-dump> <pcre2-dump>
python tests/benchmark-tests/bench_compare.py --zcre ... --ctre ... --rounds 5
```

See [CONTRIBUTING.md](.github/CONTRIBUTING.md) for environment setup, the
differential-testing workflow, benchmark protocol, and good first issues.

## Contributing

Contributions are welcome — bug reports, new syntax, engine optimizations,
documentation, and platform testing all help. Start with
[CONTRIBUTING.md](.github/CONTRIBUTING.md) ([简体中文](.github/CONTRIBUTING.zh-CN.md)).

## License

zcre is distributed under the MIT License. See [LICENSE](LICENSE).