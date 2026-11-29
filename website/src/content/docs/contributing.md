---
title: Contributing
description: How to set up zcre for development and where help is most useful.
---

Contributions are welcome — bug reports, new syntax, engine optimizations,
documentation, and platform testing all help. The full guide lives in
[CONTRIBUTING.md](https://github.com/mtueih/zcre/blob/main/.github/CONTRIBUTING.md)
([简体中文](https://github.com/mtueih/zcre/blob/main/.github/CONTRIBUTING.zh-CN.md)).

## Quick setup

```text
zig build test          # run the test suite
zig build dump          # build the differential-test dumper
zig build -Doptimize=ReleaseFast bench   # build the benchmark binary
```

Optional tooling for the full verification chain: a C++20 compiler + CMake
(the CTRE benchmark side), Python 3, and PCRE2 development files
(the differential oracle).

## How the project verifies itself

- **Functional tests CI** (`functional-tests.yml`): the test suite on Linux/macOS/Windows in
  Debug and ReleaseFast. These must pass.
- **Differential tests workflow** (`differential-tests.yml`): 9,104 generated
  comparisons against a pinned PCRE2 oracle, currently 0 mismatches. It
  measures semantic drift from the reference implementation and is a
  calibration signal, not a hard gate — ambiguous constructs may
  legitimately differ across engines.
- **Benchmark tests workflow** (`benchmark-tests.yml`): an informational performance
  integration test. There is no timing threshold; it never fails because
  zcre is slower or faster than CTRE, only if a benchmark binary cannot
  run. On pushes to `main` it refreshes the live tables on this site.

## Good first contributions

- More differential coverage (pattern families for `tests/differential-tests/differential.py`)
- More benchmark scenarios (keep both engines' workloads identical)
- Documentation and translations
- Roadmap items: Unicode property classes, multi-byte-aware matching,
  more prefiltering, incremental matcher state
