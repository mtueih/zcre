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
- **Differential tests workflow** (`differential-tests.yml`): pinned to **PCRE2 10.49** and centered on a curated syntax catalog. It currently runs **9,160** executed comparisons plus explicit skipped placeholders for syntax zcre does not yet support, and publishes a generated report to `website/data/differential-results.md`.
- **Benchmark tests workflow** (`benchmark-tests.yml`): an informational performance
  integration test. There is no timing threshold; it never fails because
  zcre is slower or faster than CTRE, only if a benchmark binary cannot
  run. On pushes to `main` it refreshes the live tables on this site.

## Good first contributions

- More differential coverage (new syntax families in `tests/differential-tests/catalog.py`, plus new representative cases for the pinned PCRE2 10.49 catalog)
- More benchmark scenarios (keep both engines' workloads identical)
- Documentation and translations
- Roadmap items: Unicode property classes, multi-byte-aware matching,
  more prefiltering, incremental matcher state
