<div align="right">**English** | [简体中文](CONTRIBUTING.zh-CN.md)</div>

# Contributing to zcre

Thanks for your interest in improving zcre! This document explains how to setup a development environment, how the project verifies correctness and
performance, and where help is most useful right now.

## Environment

- Zig 0.17.0 or newer.  CI pins the project's `minimum_zig_version`
  (`0.17.0`, see `build.zig.zon`); local development may use a newer release
  (e.g. 0.17.1) as long as it satisfies that minimum.
- Keep the repo root clean: point Zig's cache at a single directory so
  only one `.zig-cache/` folder appears (the rest are gitignored but still
  visible in the editor):
  ```powershell
  # PowerShell
  $env:ZIG_GLOBAL_CACHE_DIR = "$PWD\.zig-cache\global"
  $env:ZIG_LOCAL_CACHE_DIR  = "$PWD\.zig-cache\local"

  # bash / zsh
  export ZIG_GLOBAL_CACHE_DIR="$PWD/.zig-cache/global"
  export ZIG_LOCAL_CACHE_DIR="$PWD/.zig-cache/local"
  ```
- Any of Linux, macOS, or Windows; zcre is platform-independent Zig code
- Optional, for the full verification toolchain:
  - A C++20 compiler (for the CTRE benchmark side) and CMake ≥ 3.16
  - Python 3 (for `tests/benchmark-test/bench_compare.py`)

The differential suite needs no PCRE2 installation: its `build.zig.zon`
fetches the pinned PCRE2 release (hash-locked) and its `build.zig` compiles
it from source with Zig's bundled C compiler.

## Building and testing

```text
zig build test          # run the full test suite
zig build               # build the library
cd tests/differential-test && zig build diff   # run the differential suite
zig build -Doptimize=ReleaseFast bench   # build the benchmark binary
```

The test suite (the `tests/functional-test/*.zig` roots, wired into `build.zig`) covers
parser, compiler, Pike VM, and
backtracking-engine behaviour, comptime/runtime parity, capture regressions,
and PCRE2-parity cases for nullable-loop captures.

Please run `zig fmt` on anything you touch, and keep new code covered by
tests (add them to the matching `tests/functional-test/*.zig` root, or create a new root
wired into the same `zig build test` step).

### Differential tests

Run the suite (the pinned PCRE2 oracle is compiled from source by the
suite's build and linked into the diff binary in-process):

```text
cd tests/differential-test
zig build diff
```

The suite is driven by `data/patterns.zig`, a hand-written catalog organized by
the 18 syntax categories of the website's Syntax Overview page. The catalog
carries no prose: each case's `.syntax` label lives in `data/labels.zig`, in the
same position, and the two tables are checked for alignment at comptime. Every
pattern is
compiled as its own compilation unit (a comptime `zcre.regex()` call — a
rejection is reported as a `compile_error` data point, not a build failure,
and counts as agreement when PCRE2 rejects it too), then compared against the
PCRE2 oracle on each of its inputs. The runner's exit code reflects only
whether the pipeline itself ran: mismatches and engine errors are data in
the generated report.

After a run, `zig build result-publish` refreshes the summary blocks in both READMEs,
the comparison pages, and the site index pages, and writes the full report to
`website/data/differential-result.md` (+ `.zh-CN.md`). Publishing works from
any machine; CI signs its runs with `--signature "CI · GitHub Actions"`.

When adding patterns: put them in the matching category array, add the English
syntax-point label at the same position in `data/labels.zig` and the Chinese
one in `data/labels.zh-CN.zig` (completeness is enforced at comptime), and
re-validate that every pattern
still compiles under the pinned PCRE2 with `zig build pattern-validate`
(a maintenance-only tool linking the same PCRE2).

### Benchmark tests

Run the benchmark comparison (zcre vs CTRE):

```text
zig build -Doptimize=ReleaseFast -Dcpu=native bench
cmake -S tests/benchmark-test -B tests/benchmark-test/ctre-build -DCMAKE_BUILD_TYPE=Release
cmake --build tests/benchmark-test/ctre-build --config Release

python tests/benchmark-test/bench_compare.py --zcre tests/benchmark-test/zcre-bench \
    --ctre tests/benchmark-test/ctre-build/ctre-bench --rounds 5 --repeats 3
```

## Where help is most useful

- **Benchmarking**: the CTRE side of the benchmark harness is a CMake project;
  improving it (or adding a new engine to the comparison) is a good contribution.
- **Differential coverage**: add new patterns to the matching category array in
  `tests/differential-test/data/patterns.zig` (with matching labels in
  `data/labels.zig` and `data/labels.zh-CN.zig`, re-validated with
  `zig build pattern-validate`);
  a broader fuzzing harness would also catch more.
- **Docs**: if a PCRE2 feature is missing or ambiguous, a short write-up
  with a test case is very welcome.
