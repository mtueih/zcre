# tests/benchmark-test/

Paired benchmark binaries for zcre and CTRE. Both programs run the same four
scenarios (dense/sparse corpus × boolean/capturing search) over the same
corpus and print one result line per scenario. `tests/benchmark-test/bench_compare.py` runs
both binaries, verifies they agree on match counts and checksums, and prints a
comparison table.

See the website Benchmarks page (`website/src/content/docs/benchmarks.mdx`) for methodology and current results.

- `bench.zig` — zcre side, built with `zig build -Doptimize=ReleaseFast bench`
- `ctre_bench.cpp` + `CMakeLists.txt` — CTRE side; downloads CTRE v3.11.0 via
  FetchContent

```text
cmake -S . -B ctre-build -DCMAKE_BUILD_TYPE=Release
cmake --build ctre-build --config Release
python tests/benchmark-test/bench_compare.py --zcre tests/benchmark-test/zcre-bench \
    --ctre tests/benchmark-test/ctre-build/ctre-bench --rounds 5
```
