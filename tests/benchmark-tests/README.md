# tests/benchmark-tests/

Paired benchmark binaries for zcre and CTRE. Both programs run the same four
scenarios (dense/sparse corpus × boolean/capturing search) over the same
corpus and print one result line per scenario. `tests/benchmark-tests/bench_compare.py` runs
both binaries, verifies they agree on match counts and checksums, and prints a
comparison table.

See the website Benchmarks page (`website/src/content/docs/benchmarks.mdx`) for methodology and current results.

- `bench.zig` — zcre side, built with `zig build -Doptimize=ReleaseFast bench`
- `ctre_bench.cpp` + `CMakeLists.txt` — CTRE side; downloads CTRE v3.11.0 via
  FetchContent

```text
cmake -S bench -B build-ctre -DCMAKE_BUILD_TYPE=Release
cmake --build build-ctre --config Release
python tests/benchmark-tests/bench_compare.py --zcre zig-out/bin/zcre-bench \
    --ctre build-ctre/ctre-bench --rounds 5
```
