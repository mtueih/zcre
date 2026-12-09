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
  - Python 3 (for `tests/differential-tests/differential.py` and `tests/benchmark-tests/bench_compare.py`)
  - PCRE2 development files (`libpcre2-dev`, or a local build) for the
    differential-test oracle

## Building and testing

```text
zig build test          # run the full test suite
zig build               # build the library
zig build dump          # build the capture dumper for the differential test
zig build -Doptimize=ReleaseFast bench   # build the benchmark binary
```

The test suite (the `tests/functional-tests/*.zig` roots, wired into `build.zig`) covers
parser, compiler, Pike VM, and
backtracking-engine behaviour, comptime/runtime parity, capture regressions,
and PCRE2-parity cases for nullable-loop captures.

Please run `zig fmt` on anything you touch, and keep new code covered by
tests (add them to the matching `tests/functional-tests/*.zig` root, or create a new root
wired into the same `zig build test` step).

### Differential tests

Run the differential tests against a PCRE2 reference dumper:

```text
python tests/differential-tests/differential.py tests/differential-tests/zcre-dump tests/differential-tests/pcre2_dump
```

It generates a deterministic corpus (fixed seed) of patterns — including
look-around, back-references, atomic groups, and nullable repeats — runs each
`(pattern, input, mode)` combination through both engines, and compares every
capture group.

### Benchmark tests

Run the benchmark comparison (zcre vs CTRE):

```text
zig build -Doptimize=ReleaseFast -Dcpu=native bench
cmake -S tests/benchmark-tests -B tests/benchmark-tests/ctre-build -DCMAKE_BUILD_TYPE=Release
cmake --build tests/benchmark-tests/ctre-build --config Release

python tests/benchmark-tests/bench_compare.py --zcre tests/benchmark-tests/zcre-bench \
    --ctre tests/benchmark-tests/ctre-build/ctre-bench --rounds 5 --repeats 3
```

## Where help is most useful

- **Benchmarking**: the CTRE side of the benchmark harness is a CMake project;
  improving it (or adding a new engine to the comparison) is a good contribution.
- **Differential corpus**: the fixed-seed corpus covers common edge cases, but
  a broader fuzzing harness would catch more.
- **Docs**: if a PCRE2 feature is missing or ambiguous, a short write-up
  with a test case is very welcome.
