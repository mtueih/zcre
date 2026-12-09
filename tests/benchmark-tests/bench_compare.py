#!/usr/bin/env python3
"""Run the paired zcre / CTRE benchmarks and print a comparison table.

Both benchmark binaries print one line per scenario:

    <name> matches=<n> checksum=<n> elapsed_ms=<n>

This script runs each binary `repeats` times, keeping the best (lowest)
elapsed time per scenario, verifies that both engines agree on match counts
and checksums, and prints a Markdown table.

By default each run executes the binary in `all` mode: one process handles
all four scenarios, which avoids rebuilding the 40 MB corpus per scenario
and removes per-scenario process-startup noise.  A warm-up run (default 1)
absorbs cold-cache effects before the timed runs.  Use `--per-scenario` to
fall back to one process per scenario for maximum isolation.

Usage:
    python tests/benchmark-tests/bench_compare.py --zcre tests/benchmark-tests/zcre-bench \
        --ctre tests/benchmark-tests/ctre-build/ctre-bench --rounds 5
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
# (report title, zcre line name, ctre line name, scenario argument)
SCENARIOS = [
    ("bool-dense", "zcre-bool-dense", "ctre-bool-dense", "bool-dense"),
    ("captures-dense", "zcre-captures-dense", "ctre-captures-dense", "captures-dense"),
    ("bool-sparse", "zcre-bool-sparse", "ctre-bool-sparse", "bool-sparse"),
    ("captures-sparse", "zcre-captures-sparse", "ctre-captures-sparse", "captures-sparse"),
]


def run_once(exe, scenario_arg, rounds):
    """Run the binary once and return a dict of output line name -> record."""
    proc = subprocess.run([exe, str(rounds), scenario_arg], capture_output=True, text=True)
    if proc.returncode != 0:
        print(f"error: {exe} exited with {proc.returncode}", file=sys.stderr)
        print(proc.stderr, file=sys.stderr)
        sys.exit(1)
    records = {}
    for stream in (proc.stdout, proc.stderr):
        for raw in stream.splitlines():
            m = LINE.match(raw.strip())
            if not m:
                continue
            records[m.group("name")] = {
                "matches": int(m.group("matches")),
                "checksum": int(m.group("checksum")),
                "best": int(m.group("ms")),
            }
    return records


# Map each output line name back to its report title.  Both engines share the
# same scenario names; only the engine prefix differs.
LINE_TO_TITLE = {}
for _title, _zname, _cname, _arg in SCENARIOS:
    LINE_TO_TITLE[_zname] = _title
    LINE_TO_TITLE[_cname] = _title


def best_all(exe, rounds, repeats, warmups):
    """One `all` process per iteration; keep the best record per scenario
    across the timed iterations.  The warm-up iterations are discarded so
    cold-cache effects do not pollute the measured runs.  The result is
    keyed by report title."""
    for _ in range(warmups):
        run_once(exe, "all", rounds)
    best = {}
    for _ in range(repeats):
        for name, rec in run_once(exe, "all", rounds).items():
            title = LINE_TO_TITLE.get(name)
            if title is None:
                continue
            if title not in best or rec["best"] < best[title]["best"]:
                best[title] = rec
    return best


def best_per_scenario(exe, rounds, repeats, warmups):
    """Fallback mode: one process per scenario, fully isolated from the
    other scenarios and from each other's corpus builds.  The result is
    keyed by report title."""
    best = {}
    for title, zname, cname, arg in SCENARIOS:
        for _ in range(warmups):
            run_once(exe, arg, rounds)
        for _ in range(repeats):
            recs = run_once(exe, arg, rounds)
            rec = recs.get(zname) or recs.get(cname)
            if rec is None:
                continue
            if title not in best or rec["best"] < best[title]["best"]:
                best[title] = rec
    return best


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zcre", required=True, help="path to zcre-bench")
    parser.add_argument("--ctre", required=True, help="path to ctre-bench")
    parser.add_argument("--rounds", type=int, default=5, help="corpus rounds per run")
    parser.add_argument("--repeats", type=int, default=3, help="timed runs, best kept")
    parser.add_argument("--warmups", type=int, default=1, help="discarded runs before the timed ones")
    parser.add_argument(
        "--per-scenario",
        action="store_true",
        help="run one process per scenario instead of one `all` process "
        "(maximum isolation; the fallback mode)",
    )
    parser.add_argument(
        "--label", default=f"{platform.system()} {platform.machine()}",
        help="label for the environment column",
    )
    args = parser.parse_args()

    collect = best_per_scenario if args.per_scenario else best_all
    zrecs = collect(args.zcre, args.rounds, args.repeats, args.warmups)
    crecs = collect(args.ctre, args.rounds, args.repeats, args.warmups)

    rows = []
    notes = []
    for title, _zname, _cname, _arg in SCENARIOS:
        # Both collectors are keyed by report title.
        zrec = zrecs.get(title)
        crec = crecs.get(title)
        if zrec is None or crec is None:
            notes.append(f"no data for {title}")
            continue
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

    mode = "per-scenario" if args.per_scenario else "all-in-one"
    print(
        f"Benchmark comparison ({args.label}, best of {args.repeats} runs "
        f"x {args.rounds} rounds, {args.warmups} warm-up, {mode} mode, lower is better)"
    )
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
