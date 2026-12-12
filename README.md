<div align="right">

**English** | [简体中文](README.zh-CN.md)

</div>

# zcre

[![Functional Test](https://github.com/mtueih/zcre/actions/workflows/functional-test.yml/badge.svg)](https://github.com/mtueih/zcre/actions/workflows/functional-test.yml)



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
  (`tests/differential-test/`) compiles every pattern of a hand-written syntax
  catalog as its own compilation unit and compares zcre against the PCRE2
  oracle on each input. The latest results are in
  [Differential results](#differential-results) below.
- **Matched against CTRE.** Paired benchmarks (`tests/benchmark-test/`) run identical
  workloads in both engines on the same machine and verify that both agree on
  match counts and checksums before comparing times.
  [CTRE](https://github.com/hanickadot/compile-time-regular-expressions) is a
  header-only C++20 compile-time regex library; the harness pins v3.11.0 (the
  latest release) so results stay comparable.

### Design goals

- **PCRE2 is the compatibility reference.** zcre follows PCRE2 semantics for
  a deliberately screened subset of its syntax: historical-compatibility
  baggage and engine-tuning knobs are excluded by design, and everything in
  the supported set behaves like PCRE2 or fails loudly (a compile error with
  an offset) — never silently divergent. The
  [syntax reference](https://zcre.pages.dev/syntax/) documents the screening
  policy; the differential suite keeps it honest.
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
  [syntax reference](https://zcre.pages.dev/syntax/) documents the supported
  set category by category, and the
  [compatibility page](https://zcre.pages.dev/compatibility/) lists the
  compile-time vs runtime API differences.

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

## Differential results

Every pattern of the hand-written catalog — organized by the 18 syntax
categories of the [Syntax Overview](https://zcre.pages.dev/syntax-overview/) —
is compiled through both engines and compared against a pinned PCRE2 release
on each input. The summary below is refreshed by `zig build result-publish` after
each run (CI or dev machine); the full per-category report with every input of
every failing pattern lives on the
[Differential results page](https://zcre.pages.dev/differential-result/).

<!-- differential-result:start -->
## Differential test results

Every pattern of the hand-written catalog is compiled through both zcre and PCRE2 and compared on each input. Categories follow the [Syntax Overview](https://zcre.pages.dev/syntax-overview/).

---

Run: 2026-12-12T13:31:39Z · windows/x86_64 · zig 0.17.1 · PCRE2 10.49 2026-09-28

### Summary by category

| Category | Patterns | Passed | Failed |
| --- | ---: | ---: | ---: |
| Literals and escapes | 21 | 19 | 2 |
| Character types | 12 | 12 | 0 |
| Unicode properties and graphemes | 10 | 10 | 0 |
| Character classes | 36 | 30 | 6 |
| Anchors and boundaries | 9 | 8 | 1 |
| Dot and newline handling | 9 | 7 | 2 |
| Groups and capturing | 12 | 12 | 0 |
| Quantifiers and atomic groups | 22 | 22 | 0 |
| Back-references | 8 | 7 | 1 |
| Assertions | 19 | 19 | 0 |
| Recursion and subroutine calls | 10 | 10 | 0 |
| Conditional groups | 13 | 12 | 1 |
| Comments and extended mode | 3 | 3 | 0 |
| Inline options | 16 | 14 | 2 |
| Backtracking control verbs | 17 | 17 | 0 |
| Callouts | 10 | 3 | 7 |
| Script runs and substring scanning | 6 | 0 | 6 |
| Start-of-pattern settings | 9 | 6 | 3 |
| **Total** | 242 | 211 | 31 |

### Failures by category

Only categories with failing patterns are listed; every input of each failing pattern is shown.

#### Literals and escapes

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>a\Q\E+</code></td><td rowspan="1">empty \Q\E keeps quantifiability</td><td><code>aaa</code></td><td>full</td><td>mismatch</td><td><code>OK 0 3</code></td><td><code>NO</code></td></tr>
<tr><td rowspan="1"><code>a\0b</code></td><td rowspan="1">\0 octal requires digits</td><td><code>a\x00b</code></td><td>search</td><td>compile error</td><td><code>OK 0 3</code></td><td><code>at byte 1: octal escape requires at least one digit</code></td></tr>
</tbody>
</table>

#### Character classes

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?[[a-z]|[0-9]])+</code></td><td rowspan="2">(?[...]) union</td><td><code>abc123</code></td><td>search</td><td>compile error</td><td><code>OK 0 6</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code> </code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>(?[[a-z]&amp;[aeiou]])+</code></td><td rowspan="2">(?[...]) intersection</td><td><code>aeiou</code></td><td>search</td><td>compile error</td><td><code>OK 0 5</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code>bcd</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>(?[[a-z]-[aeiou]])+</code></td><td rowspan="2">(?[...]) subtraction</td><td><code>bcdfg</code></td><td>search</td><td>compile error</td><td><code>OK 0 5</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code>aeiou</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>(?[![a-z]])+</code></td><td rowspan="2">(?[...]) complement</td><td><code>123</code></td><td>search</td><td>compile error</td><td><code>OK 0 3</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code>abc</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>[\k]+</code></td><td rowspan="2">\k inside class (PCRE2 accepts)</td><td><code>kk</code></td><td>search</td><td>compile error</td><td><code>OK 0 2</code></td><td><code>at byte 1: unknown escape sequence in character class</code></td></tr>
<tr><td><code>a</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 1: unknown escape sequence in character class</code></td></tr>
<tr><td rowspan="2"><code>[\B]</code></td><td rowspan="2">\B inside class (PCRE2 rejects)</td><td><code>B</code></td><td>search</td><td>PCRE2 error</td><td><code>ERR</code></td><td><code>OK 0 1</code></td></tr>
<tr><td><code>a</code></td><td>search</td><td>PCRE2 error</td><td><code>ERR</code></td><td><code>NO</code></td></tr>
</tbody>
</table>

#### Anchors and boundaries

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>\Gabc</code></td><td rowspan="2">\G first matching position</td><td><code>abc</code></td><td>search</td><td>consistent</td><td><code>OK 0 3</code></td><td><code>OK 0 3</code></td></tr>
<tr><td><code>xabc</code></td><td>search</td><td>mismatch</td><td><code>NO</code></td><td><code>OK 1 4</code></td></tr>
</tbody>
</table>

#### Dot and newline handling

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(*CRLF)a.b</code></td><td rowspan="2">(*CRLF) newline convention</td><td><code>a\rb</code></td><td>search</td><td>consistent</td><td><code>OK 0 3</code></td><td><code>OK 0 3</code></td></tr>
<tr><td><code>a\nb</code></td><td>search</td><td>mismatch</td><td><code>OK 0 3</code></td><td><code>NO</code></td></tr>
<tr><td rowspan="3"><code>(*BSR_UNICODE)(*UTF)\R</code></td><td rowspan="3">(*BSR_UNICODE) \R Unicode breaks</td><td><code>\r\n</code></td><td>search</td><td>consistent</td><td><code>OK 0 2</code></td><td><code>OK 0 2</code></td></tr>
<tr><td><code>\n</code></td><td>search</td><td>consistent</td><td><code>OK 0 1</code></td><td><code>OK 0 1</code></td></tr>
<tr><td><code>\u{2028}</code></td><td>search</td><td>mismatch</td><td><code>OK 0 3</code></td><td><code>NO</code></td></tr>
</tbody>
</table>

#### Back-references

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?&lt;x&gt;a|b)\g{x}</code></td><td rowspan="2">\g{name} named backref</td><td><code>aa</code></td><td>full</td><td>compile error</td><td><code>OK 0 2 0 1</code></td><td><code>at byte 9: missing number in \g back-reference</code></td></tr>
<tr><td><code>ab</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 9: missing number in \g back-reference</code></td></tr>
</tbody>
</table>

#### Conditional groups

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?(?C1)(?=x)yes|no)</code></td><td rowspan="2">(?(?Cn)...) callout condition</td><td><code>xyes</code></td><td>full</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 2: invalid assertion condition</code></td></tr>
<tr><td><code>no</code></td><td>full</td><td>compile error</td><td><code>OK 0 2</code></td><td><code>at byte 2: invalid assertion condition</code></td></tr>
</tbody>
</table>

#### Inline options

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(*UTF)(*UCP)(?aD)\d+</code></td><td rowspan="2">(?aD) ASCII-restrict \d</td><td><code>123</code></td><td>search</td><td>consistent</td><td><code>OK 0 3</code></td><td><code>OK 0 3</code></td></tr>
<tr><td><code>١</code></td><td>search</td><td>mismatch</td><td><code>NO</code></td><td><code>OK 0 2</code></td></tr>
<tr><td rowspan="2"><code>(*UTF)(*UCP)(?aS)\s+</code></td><td rowspan="2">(?aS) ASCII-restrict \s</td><td><code> \t</code></td><td>search</td><td>consistent</td><td><code>OK 0 2</code></td><td><code>OK 0 2</code></td></tr>
<tr><td><code> </code></td><td>search</td><td>mismatch</td><td><code>NO</code></td><td><code>OK 0 2</code></td></tr>
</tbody>
</table>

#### Callouts

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>(?C'hello')a</code></td><td rowspan="1">(?C'string') callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C`hello`)a</code></td><td rowspan="1">(?C`string`) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C^hello^)a</code></td><td rowspan="1">(?C^string^) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C%hello%)a</code></td><td rowspan="1">(?C%string%) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C#hello#)a</code></td><td rowspan="1">(?C#string#) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C$hello$)a</code></td><td rowspan="1">(?C$string$) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C{hello})a</code></td><td rowspan="1">(?C{string}) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
</tbody>
</table>

#### Script runs and substring scanning

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>(*UTF)(*sr:\w+)</code></td><td rowspan="1">(*sr:...) script run</td><td><code>abc123</code></td><td>search</td><td>compile error</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(*UTF)(*asr:\w+)</code></td><td rowspan="1">(*asr:...) atomic script run</td><td><code>abc123</code></td><td>search</td><td>compile error</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(*UTF)(*script_run:\w+)</code></td><td rowspan="1">(*script_run:...) long form</td><td><code>abc123</code></td><td>search</td><td>compile error</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(*UTF)(*atomic_script_run:\w+)</code></td><td rowspan="1">(*atomic_script_run:...) long form</td><td><code>abc123</code></td><td>search</td><td>compile error</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(a)(*scs:(1)b)</code></td><td rowspan="1">(*scs:...) scan substring</td><td><code>ab</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 5: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(a)(*scan_substring:(1)b)</code></td><td rowspan="1">(*scan_substring:...) long form</td><td><code>ab</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 5: unsupported (*...) construct</code></td></tr>
</tbody>
</table>

#### Start-of-pattern settings

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>(*UTF8)é</code></td><td rowspan="1">(*UTF8) alias</td><td><code>é</code></td><td>full</td><td>compile error</td><td><code>OK 0 2</code></td><td><code>at byte 2: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="2"><code>(*NOTEMPTY)a*</code></td><td rowspan="2">(*NOTEMPTY) forbid empty match</td><td><code>a</code></td><td>search</td><td>consistent</td><td><code>OK 0 1</code></td><td><code>OK 0 1</code></td></tr>
<tr><td><em>(empty)</em></td><td>search</td><td>mismatch</td><td><code>NO</code></td><td><code>OK 0 0</code></td></tr>
<tr><td rowspan="2"><code>(*UTF)(*TURKISH_CASING)(?i)i</code></td><td rowspan="2">(*TURKISH_CASING) dotted/dotless i</td><td><code>İ</code></td><td>search</td><td>mismatch</td><td><code>OK 0 2</code></td><td><code>NO</code></td></tr>
<tr><td><code>I</code></td><td>search</td><td>mismatch</td><td><code>NO</code></td><td><code>OK 0 1</code></td></tr>
</tbody>
</table>


Rendered report with styling: [Differential results](https://zcre.pages.dev/differential-result/).

<!-- differential-result:end -->

## Benchmarks

Performance is tracked as a **live, CI-measured comparison against CTRE**:
the [Benchmark Test workflow](.github/workflows/benchmark-test.yml) re-measures the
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
differential suite and can be reproduced locally with `zig build diff` in
`tests/differential-test/`.

## Website

The project site is built with [Astro](https://astro.build) +
[Starlight](https://starlight.astro.build) from `website/` and deployed to
**Cloudflare Pages** at **[zcre.pages.dev](https://zcre.pages.dev)** through
Cloudflare's Git integration — there is no deployment workflow; Cloudflare
rebuilds the site on every push to `main`.
It mirrors this documentation in English and Simplified Chinese, and its
Benchmarks page renders the live CI tables from
`website/data/benchmark-results.md`, so it refreshes automatically whenever the
Benchmark Test workflow publishes fresh numbers.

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

The supported set follows PCRE2 semantics for a deliberately screened subset
of its syntax, organized into 18 categories — literals and escapes, character
types, Unicode properties, character classes, anchors, dot/newline handling,
groups and captures, quantifiers, back-references, assertions, recursion,
conditionals, comments/extended mode, inline options, backtracking verbs,
callouts, literal runs, and pattern-start settings. The authoritative,
category-by-category reference — including what is excluded by design and why
— lives on the website:

- [Syntax Overview](https://zcre.pages.dev/syntax-overview/) — the 18-category map
- [Syntax Reference](https://zcre.pages.dev/syntax/) — full per-construct detail and screening policy

By default, matching is byte-oriented: `.` and classes consume one byte at a
time, and `\w`, `\b`, and case folding use ASCII semantics. `(*UTF)` switches
to code-point mode; `(*UCP)` adds Unicode property semantics to the shorthand
classes. Unsupported constructs fail loudly with a compile error and offset —
never with silently divergent behavior.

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
| `tests/differential-test/` | PCRE2 differential suite: hand-written pattern catalog, per-pattern probe runner, in-process PCRE2 oracle |
| `tests/benchmark-test/` | paired zcre / CTRE benchmark binaries and reporting scripts |

## Development

```text
zig build test                                   # run the test suite
zig build -Doptimize=ReleaseFast bench           # build the zcre benchmark binary
cd tests/differential-test && zig build diff   # run the PCRE2 differential suite (PCRE2 is built from source automatically)
python tests/benchmark-test/bench_compare.py --zcre ... --ctre ... --rounds 5
```

See [CONTRIBUTING.md](.github/CONTRIBUTING.md) for environment setup, the
differential-testing workflow, benchmark protocol, and good first issues.

## Contributing

Contributions are welcome — bug reports, new syntax, engine optimizations,
documentation, and platform testing all help. Start with
[CONTRIBUTING.md](.github/CONTRIBUTING.md) ([简体中文](.github/CONTRIBUTING.zh-CN.md)).

## License

zcre is distributed under the MIT License. See [LICENSE](LICENSE).