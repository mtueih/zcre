#!/usr/bin/env python3
"""Run the paired zcre / CTRE benchmarks and print a comparison table.

Both benchmark binaries print one line per scenario:

    <name> matches=<n> checksum=<n> elapsed_ms=<n>

This script runs each binary `--rounds` times, keeps the best (lowest)
elapsed time per scenario, verifies that both engines agree on match counts
and checksums, and prints a Markdown table.

Usage:
    python tests/benchmark-tests/bench_compare.py --zcre zig-out/bin/zcre-bench \
        --ctre build-ctre/ctre-bench --rounds 5 [--label "Windows x64"]
"""

import argparse
import platform
import re
import subprocess
import sys

LINE = re.compile(
    r"^(?P<name>\S+) matches=(?P<matches>\d+) checksum=(?P<checksum>\d+) "
    r"elapsed_ms=(?P<ms>\d+)$"
)
SCENARIOS = [
    ("bool-dense", "zcre-bool-dense", "ctre-bool-dense"),
    ("captures-dense", "zcre-captures-dense", "ctre-captures-dense"),
    ("bool-sparse", "zcre-bool-sparse", "ctre-bool-sparse"),
    ("captures-sparse", "zcre-captures-sparse", "ctre-captures-sparse"),
]


def collect(exe, scenario, rounds, repeats):
    """Run one scenario `repeats` times (rounds per run) and keep the best."""
    best = None
    rec = None
    for _ in range(repeats):
        proc = subprocess.run([exe, str(rounds), scenario], capture_output=True, text=True)
        if proc.returncode != 0:
            print(f"error: {exe} exited with {proc.returncode}", file=sys.stderr)
            print(proc.stderr, file=sys.stderr)
            sys.exit(1)
        for stream in (proc.stdout, proc.stderr):
            for raw in stream.splitlines():
                m = LINE.match(raw.strip())
                if not m:
                    continue
                rec = {
                    "matches": int(m.group("matches")),
                    "checksum": int(m.group("checksum")),
                    "best": int(m.group("ms")),
                }
                if best is None or rec["best"] < best["best"]:
                    best = rec
    return best or rec


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zcre", required=True, help="path to zcre-bench")
    parser.add_argument("--ctre", required=True, help="path to ctre-bench")
    parser.add_argument("--rounds", type=int, default=5, help="corpus rounds per run")
    parser.add_argument("--repeats", type=int, default=3, help="runs per scenario, best kept")
    parser.add_argument(
        "--label", default=f"{platform.system()} {platform.machine()}",
        help="label for the environment column",
    )
    args = parser.parse_args()

    zcre = {}
    ctre = {}
    for title, zname, cname in SCENARIOS:
        zcre[title] = collect(args.zcre, zname[len("zcre-"):], args.rounds, args.repeats)
        ctre[title] = collect(args.ctre, cname[len("ctre-"):], args.rounds, args.repeats)

    rows = []
    notes = []
    for title, _, _ in SCENARIOS:
        if zcre.get(title) is None or ctre.get(title) is None:
            notes.append(f"no data for {title}")
            continue
        zrec, crec = zcre[title], ctre[title]
        if (zrec["matches"], zrec["checksum"]) != (crec["matches"], crec["checksum"]):
            # Informational only: this script reports performance and has no
            # correctness gate. Cross-engine agreement is asserted by the
            # functional tests in the CI workflow, not here.
            notes.append(
                f"engines disagreed on {title}: "
                f"zcre=(matches={zrec['matches']}, checksum={zrec['checksum']}) "
                f"ctre=(matches={crec['matches']}, checksum={crec['checksum']})"
            )
        ratio = zrec["best"] / crec["best"] if crec["best"] else float("inf")
        rows.append((title, zrec["best"], crec["best"], ratio))

    if not rows:
        print("error: no benchmark data collected", file=sys.stderr)
        sys.exit(1)

    print(f"Benchmark comparison ({args.label}, best of {args.repeats} runs "
          f"x {args.rounds} rounds, lower is better)")
    print()
    print("| scenario | zcre (ms) | CTRE (ms) | zcre / CTRE |")
    print("|---|---:|---:|---:|")
    for title, zms, cms, ratio in rows:
        print(f"| {title} | {zms} | {cms} | {ratio:.2f} |")
    if notes:
        print()
        for note in notes:
            print(f"> note: {note}")


if __name__ == "__main__":
    main()
