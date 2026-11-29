# Benchmark results

> Refreshed automatically by the Benchmark tests workflow on every push to `main`.
> Pre-seeded below from the development machine baseline (Windows x64)
> until the first CI run. Do not edit by hand.

Generated: 2026-11-29 (local dev machine baseline) · commit: `pre-seed`

## windows-x64 (dev machine)

Best of 5 runs x 5 rounds per scenario; lower is better.

| scenario | zcre (ms) | CTRE (ms) | zcre / CTRE |
|---|---:|---:|---:|
| bool-dense | 50 | 38 | 1.32 |
| captures-dense | 57 | 44 | 1.30 |
| bool-sparse | 69 | 65 | 1.06 |
| captures-sparse | 70 | 71 | 0.99 |
