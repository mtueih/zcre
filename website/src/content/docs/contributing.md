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
cd tests/differential-test && zig build diff   # run the differential suite (PCRE2 is built from source automatically)
zig build -Doptimize=ReleaseFast bench   # build the benchmark binary
```

Optional tooling for the full verification chain: a C++20 compiler + CMake
(the CTRE benchmark side), Python 3, and PCRE2 development files
(the differential oracle).

## How the project verifies itself

- **Functional Test CI** (`functional-test.yml`): the test suite on Linux/macOS/Windows in
  Debug and ReleaseFast. These must pass.
- **Differential Test workflow** (`differential-test.yml`): pinned to **PCRE2 10.49** and driven by a hand-written catalog (`tests/differential-test/data/patterns.zig`) organized by the 18 categories of the [Syntax Overview](../syntax-overview/). Every pattern is compiled as its own compilation unit (a comptime `regex()` call) and compared against an in-process PCRE2 oracle on each of its inputs. Patterns zcre rejects at compile time are reported as data, not hidden — when PCRE2 rejects them too, that counts as agreement (parity rejection); mismatches are data too. The runner's exit code only reflects whether the pipeline itself executed. After each run, `zig build result-publish` writes the full report to `website/data/differential-result.md` (+ `.zh-CN.md`) and refreshes the summary blocks in both READMEs, the comparison pages, and the site index pages. Publishing works from any machine — CI signs its runs with `--signature "CI · GitHub Actions"`.
- **Benchmark Test workflow** (`benchmark-test.yml`): an informational performance
  integration test. There is no timing threshold; it never fails because
  zcre is slower or faster than CTRE, only if a benchmark binary cannot
  run. On pushes to `main` it refreshes the live tables on this site.

## Good first contributions

- More differential coverage: add patterns to the matching category array in `tests/differential-test/data/patterns.zig` (labels live at the same index in `data/labels.zig` and `data/labels.zh-CN.zig`), then re-validate with `zig build pattern-validate`
- More benchmark scenarios (keep both engines' workloads identical)
- Documentation and translations
- Roadmap items: Unicode property classes, multi-byte-aware matching,
  more prefiltering, incremental matcher state
