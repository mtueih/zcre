<div align="right">

**English** | [简体中文](CONTRIBUTING.zh-CN.md)

</div>

# Contributing to zcre

Thanks for your interest in improving zcre! This document explains how to set
up a development environment, how the project verifies correctness and
performance, and where help is most useful right now.

## Environment

- Zig 0.17.0 or newer (the project is tested with 0.17.1)
- Any of Linux, macOS, or Windows; zcre is platform-independent Zig code
- Optional, for the full verification toolchain:
  - A C++20 compiler (for the CTRE benchmark side) and CMake ≥ 3.16
  - Python 3 (for `tests/differential-tests/differential.py` and `tests/benchmark-tests/bench_compare.py`)
  - PCRE2 development files (`libpcre2-dev`, or a local build) for the
    differential-test oracle

## Building and testing

```text
zig build test          # run the full test suite
zig build               # build the library (also runs the test suite)
zig build dump          # build the capture dumper for the differential test
zig build -Doptimize=ReleaseFast bench   # build the benchmark binary
```

The test suite (the `tests/functional-tests/*.zig` roots, wired into `build.zig`) covers
parser, compiler, Pike VM, and
backtracking-engine behaviour, comptime/runtime parity, capture regressions,
and PCRE2-parity cases for nullable-loop captures.

Please run `zig fmt` on anything you touch, and keep new code covered by
tests (add them to the matching `tests/functional-tests/*.zig` root, or create a new root
wired into `build.zig`).

## Correctness: the PCRE2 differential test

The strongest correctness signal in this repo is the differential harness:

1. Build both dumpers:

   ```text
   zig build dump -Doptimize=ReleaseSafe
   gcc -O2 -o pcre2_dump tests/differential-tests/pcre2_dump.c
   ```

   (On Windows, `-l pcre2-8` from an MSYS2/UCRT64 environment also works.)

2. Run the harness:

   ```text
   python tests/differential-tests/differential.py zig-out/bin/zcre-dump ./pcre2_dump
   ```

It generates a deterministic corpus (fixed seed) of patterns — including
look-around, back-references, atomic groups, and nullable repeats — runs each
`(pattern, input, mode)` combination through both engines, and compares every
capture span. The current suite is **9,104 comparisons, 0 mismatches**; CI
runs it on every push. If your change makes a case disagree, the harness
prints the pattern, input, mode, and both engines' captures.

Semantics intent: PCRE2 is the reference for everything zcre supports. When
zcre and PCRE2 disagree, either zcre has a bug, or the construct falls into a
documented unsupported category (recursion, callouts, backtracking verbs, …),
which must fail with a compile error rather than silently mismatch.

## Performance: the paired benchmark protocol

Performance claims in this repository must be same-machine, same-workload
comparisons against CTRE. The paired binaries in `tests/benchmark-tests/` enforce this: both
engines run identical corpora, patterns, and checksum accounting, and
`tests/benchmark-tests/bench_compare.py` refuses to report a table if the two engines
disagree on match counts or checksums.

Scenario matrix: `{dense, sparse} × {bool, captures}`

- **dense** — every line matches; **sparse** — one line in eight matches
- **bool** — `isMatch` only; **captures** — `search` + read group 1
- each scenario scans 300,000 short lines per round, 5 rounds per run

Protocol rules:

1. Build both sides with native codegen:

   ```text
   zig build -Doptimize=ReleaseFast -Dcpu=native bench
   cmake -S tests/benchmark-tests -B build-ctre -DCMAKE_BUILD_TYPE=Release
   cmake --build build-ctre --config Release
   ```

2. Compare best-of-N (N ≥ 3 runs per scenario; more is better):

   ```text
   python tests/benchmark-tests/bench_compare.py --zcre zig-out/bin/zcre-bench \
       --ctre build-ctre/ctre-bench --rounds 5 --repeats 3
   ```

3. Report optimizations together with the table they were measured with, on
   the machine they were measured on. Do not mix numbers from different
   machines or build flags.

If your change regresses one scenario but improves another, say so explicitly
in the PR.

Note the split of responsibilities between the workflows:

- **Functional tests workflow** (`functional-tests.yml`) owns *functional* gating: the test suite on all
  three platforms. It must pass.
- **Differential tests workflow** (`differential-tests.yml`) measures *semantic drift*
  against a pinned PCRE2 oracle on a large generated corpus. It is a
  calibration signal rather than a hard gate: some constructs are genuinely
  ambiguous across engines, and a mismatch there is a prompt to review,
  not an automatic verdict. The pinned PCRE2 version is bumped deliberately
  in its own PR, since upstream releases change matching behaviour.
- **Benchmark tests workflow** (`benchmark-tests.yml`) is an *informational* performance
  integration test: there is no timing threshold, and it never fails because
  zcre is slower or faster than CTRE. It only fails if a benchmark binary
  cannot run at all. On pushes to `main` it also refreshes
  `website/data/benchmark-results.md` and the benchmark tables in both README files,
  so published performance data is always the latest CI-measured one.

There is no website deployment workflow: the Astro/Starlight site in
`website/` is deployed to Cloudflare Pages through Cloudflare's Git
integration, which rebuilds on every push to `main`. To work on the site:
`cd website && pnpm install && pnpm run dev`.

## Good first contributions

- **More differential coverage.** Add pattern families to `tests/differential-tests/differential.py`
  (possessive/atomic edge cases, `\G`, `\R`, extended mode `(?x)`, …).
- **More benchmark scenarios.** The matrix is intentionally small; useful
  additions include long-line corpora, non-ASCII byte content, anchored
  patterns, and alternation-heavy patterns (keep both engines' workloads
  identical).
- **Documentation.** Translating new docs, expanding syntax examples, or
  adding a cookbook section are all valuable.
- **Roadmap items** (larger, best taken after discussing in an issue):
  Unicode property classes, multi-byte-aware matching modes, more
  prefiltering (memchr acceleration for required bytes), and incremental
  matcher state.

## Pull requests

- Keep PRs focused; one logical change per PR.
- Run `zig build test` and, for engine changes, the differential test before
  pushing.
- For performance changes, include the benchmark table (see protocol above).
- CI must pass: tests on all three platforms in Debug and ReleaseSafe.
- For engine changes, review the differential run and explain any new
  mismatch in the PR (semantic drift is acceptable when intentional).

## Reporting bugs

Please include:

- the pattern and a minimal failing input
- what zcre returned and what PCRE2 returns for the same input (the
  differential harness output is ideal)
- Zig version and OS
