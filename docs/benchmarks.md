# Benchmarks

This document describes how zcre is measured against CTRE, why the protocol
looks the way it does, where the published numbers come from, and how to
reproduce them.

## What kind of data lives where

| data | kind | platform dimension | source of truth |
|---|---|---|---|
| Feature comparison (README) | static | none — syntax support is platform-independent | zcre's supported syntax vs CTRE v3.x documentation; updated by hand |
| Correctness (PCRE2 differential) | functional test | none — matching semantics are platform-independent | `tests/differential-tests/differential.py`, gated in the CI workflow |
| Performance tables | live measurements | **yes — one report per CI runner OS** | the Benchmark tests workflow; refreshed on every push to `main` |

Performance tables are never static project content: they are produced by
the [Benchmark tests workflow](../.github/workflows/benchmark-tests.yml), which commits
`docs/benchmark-results.md` and rewrites the `benchmark-results` marker
blocks in both README files. The only static numbers kept by hand are the
pre-seeded dev-machine baseline in the README markers, which is clearly
labeled and disappears after the first CI run.

## Goals

1. **Every performance claim is a same-machine, paired comparison.** zcre and
   CTRE are separate binaries that run byte-for-byte identical workloads on
   the same machine, in the same process layout.
2. **The matrix covers the interesting axes.** Platform (CI runner OS) ×
   corpus density (dense vs sparse) × result usage (boolean vs captures).
   Density changes which engine and prefilter paths dominate; result usage
   changes how much capture bookkeeping is on the hot path; platform catches
   codegen differences across compilers and CPUs.
3. **CI tracks the same protocol** on Linux, macOS, and Windows runners, so
   regressions show up as ratio changes against CTRE measured in the same
   job — shared-runner absolute times are noisy, ratios are much less so.

## Scenario matrix

| scenario | corpus | result usage |
|---|---|---|
| `bool-dense` | every line matches | `isMatch` only |
| `captures-dense` | every line matches | `search` + read group 1 |
| `bool-sparse` | 1 in 8 lines matches | `isMatch` only |
| `captures-sparse` | 1 in 8 lines matches | `search` + read group 1 |

- Corpus: 300,000 short lines (29 bytes + `\n`), pattern `([0-9]{4,16})?A`
- One run = 5 rounds over the corpus → 1.5 million line scans per scenario
  per run
- Timing covers the scanning loop only (corpus construction is outside the
  timed region)
- Each scenario runs in a fresh process, so scenario order cannot affect
  the measurement

## Protocol

1. Build both engines with native codegen:

   ```text
   zig build -Doptimize=ReleaseFast -Dcpu=native bench
   cmake -S tests/benchmark -B build-ctre -DCMAKE_BUILD_TYPE=Release
   cmake --build build-ctre --config Release
   ```

2. Run the comparison (best of N runs per scenario):

   ```text
   python tests/benchmark-tests/bench_compare.py --zcre zig-out/bin/zcre-bench \
       --ctre build-ctre/ctre-bench --rounds 5 --repeats 3 --label <env>
   ```

3. When reporting an optimization, include the table, the machine class, the
   OS, and the exact commands used.

## Pass/fail policy

The benchmark workflow is an **informational integration test**:

- There is no timing threshold and no pass/fail comparison against CTRE.
  Being slower or faster than CTRE never fails the job.
- Cross-engine agreement on match counts and checksums is asserted by the
  functional tests (CI workflow), not by the benchmark. If the benchmark
  script observes a disagreement it prints a note, but does not fail.
- The only failure condition is a benchmark binary that cannot run at all —
  i.e. no data could be produced.

## Reference numbers

Pre-seeded baseline from the development machine (Windows x64, 2026-11),
best of 5 runs × 5 rounds per scenario. After the first CI run on `main`,
these are superseded by `docs/benchmark-results.md`:

| scenario | zcre (ms) | CTRE (ms) | zcre / CTRE |
|---|---:|---:|---:|
| bool-dense | 50 | 38 | 1.32 |
| captures-dense | 57 | 44 | 1.30 |
| bool-sparse | 69 | 65 | 1.06 |
| captures-sparse | 70 | 71 | 0.99 |

Reading the table:

- **Sparse inputs are at parity with CTRE** (ratio ≈ 1.0). This is where the
  engine's first-byte candidate probing, required-byte prefilters, and the
  compile-time expanded fast path do most of their work.
- **Dense inputs are currently within ~1.3× of CTRE.** The remaining gap is
  concentrated in capture bookkeeping on the per-match hot path; run-to-run
  noise on the boolean side is roughly ±5%, so treat single-digit percent
  moves with suspicion and re-run before drawing conclusions.
- Absolute numbers vary between machines and between runs; the ratios against
  CTRE measured in the same session are the meaningful signal.

CTRE version used by the benchmark harness: v3.11.0 (pinned in
`tests/benchmark-tests/CMakeLists.txt`).

## CI runs

The Benchmark tests workflow runs on every push to `main`, on pull requests, and
weekly, on three runner platforms. Each job writes its report to the job
summary and uploads it as an artifact (`benchmark-<os>`); on `main` pushes a
publish job aggregates the artifacts into `docs/benchmark-results.md` and
refreshes the README tables (committed with `[skip ci]` to avoid loops).
Compare ratio changes across runs of the same workflow on the same runner
image; do not compare across runner generations.
