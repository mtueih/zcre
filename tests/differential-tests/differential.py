#!/usr/bin/env python3
"""Structured differential test: zcre vs PCRE2 10.49.

This runner treats PCRE2 10.49 as the pinned oracle for two distinct questions:

1. Which syntax families exist in the pinned PCRE2 release.
2. For syntax that zcre supports, whether zcre and PCRE2 agree on match and
   capture spans for representative scenarios.

The suite therefore has two layers:

- a hand-curated feature catalog (`catalog.py`) that records syntax families,
  their status in zcre (`supported`, `unsupported`, or `supplemental`), and a
  compact set of representative scenarios for each supported family;
- a deterministic generated corpus that supplements the curated matrix with a
  wider combination space.

Unsupported PCRE2 syntax is kept visible in the results as explicit skipped
placeholder families instead of silently disappearing from coverage.

Usage:
    python tests/differential-tests/differential.py <zcre-dump> <pcre2-dump>

Build the two dumpers with the pinned oracle version:
    zig build dump -Doptimize=ReleaseSafe     # -> tests/differential-tests/zcre-dump
    cmake -S pcre2-10.49 -B pcre2-build -DPCRE2_BUILD_PCRE2_8=ON -DPCRE2_BUILD_PCRE2_16=OFF -DPCRE2_BUILD_PCRE2_32=OFF -DPCRE2_BUILD_TESTS=OFF
    gcc -O2 -Ipcre2-10.49/src -Ipcre2-build -o tests/differential-tests/pcre2_dump tests/differential-tests/pcre2_dump.c -Lpcre2-build -lpcre2-8

Note: Python's `re` module is only used as a cheap validity filter for the
supplemental generated corpus; it is NOT the oracle.
"""

from __future__ import annotations

import argparse
import collections
import json
import os
import random
import re
import subprocess
import sys
from dataclasses import asdict
from typing import Iterable

from catalog import (
    FEATURES,
    GENERATED_SEEDED_INPUTS,
    GENERATED_SEEDED_PATTERNS,
    PCRE2_VERSION,
    PRIMARY_SOURCES,
    Feature,
    Scenario,
)

MAX_MISMATCHES = 100
GENERATED_SEED = 12345


def run(exe: str, mode: str, pat: str, s: str):
    proc = subprocess.run([exe, mode, pat, s], capture_output=True, text=True)
    if proc.returncode != 0:
        return ("CRASH", proc.stderr.strip())
    out = (proc.stderr + proc.stdout).strip()
    if out == "NO":
        return None
    if out == "ERR":
        return ("ERR",)
    if out.startswith("OK"):
        return list(map(int, out.split()[1:]))
    return ("BAD", out)


atoms = [
    "a", "b", "c", "1", ".", "[ab]", "[^a]", "\\d", "\\w", "\\s",
    "(a)", "(b)", "(?:ab)", "(a|b)",
]
quants = ["", "*", "+", "?", "*?", "+?", "??", "{2}", "{1,3}", "{0,2}?"]


def gen(depth: int = 0) -> str:
    if depth > 2 or random.random() < 0.45:
        a = random.choice(atoms)
        if random.random() < 0.15:
            a = "(?=" + gen(depth + 1) + ")" + a
        if random.random() < 0.1:
            a = "(?<=" + random.choice(["a", "ab", "[ab]"]) + ")" + a
        return a + random.choice(quants)
    k = random.random()
    if k < 0.4:
        return gen(depth + 1) + gen(depth + 1)
    if k < 0.7:
        return "(" + gen(depth + 1) + "|" + gen(depth + 1) + ")" + random.choice(quants)
    if k < 0.85:
        return "(" + gen(depth + 1) + ")" + random.choice(quants)
    return "(?:" + gen(depth + 1) + ")" + random.choice(quants)


class ResultBook:
    def __init__(self) -> None:
        self.total_comparisons = 0
        self.total_mismatches = 0
        self.total_skipped = 0
        self.mismatches = []
        self.feature_results = []

    def note_mismatch(self, payload: dict) -> None:
        self.total_mismatches += 1
        if len(self.mismatches) < MAX_MISMATCHES:
            self.mismatches.append(payload)


SUPPORTED_STATUSES = {"supported", "supplemental"}
STATUS_GROUPS = {
    "supported": "supported",
    "documented_difference": "supported",
    "ambiguous": "supported",
    "unsupported": "unsupported",
    "supplemental": "supplemental",
}


def classify_difference(expected, got) -> str:
    if isinstance(expected, tuple) and expected and expected[0] == "ERR":
        return "oracle_error"
    if isinstance(expected, tuple) and expected and expected[0] == "CRASH":
        return "oracle_crash"
    if isinstance(expected, tuple) and expected and expected[0] == "BAD":
        return "oracle_bad_output"
    if isinstance(got, tuple) and got and got[0] == "ERR":
        return "zcre_rejected"
    if isinstance(got, tuple) and got and got[0] == "CRASH":
        return "zcre_crash"
    if isinstance(got, tuple) and got and got[0] == "BAD":
        return "zcre_bad_output"
    if expected is None and got is not None:
        return "unexpected_match"
    if expected is not None and got is None:
        return "missed_match"
    return "capture_or_span_mismatch"



def execute_case(zcre_exe: str, pcre_exe: str, feature: Feature, case: Scenario) -> dict:
    expected = run(pcre_exe, case.mode, case.pattern, case.input)
    got = run(zcre_exe, case.mode, case.pattern, case.input)
    same = expected == got
    result = {
        "case_id": case.id,
        "mode": case.mode,
        "pattern": case.pattern,
        "input": case.input,
        "note": case.note,
        "expected": expected,
        "got": got,
        "ok": same,
    }
    if not same:
        result["mismatch_kind"] = classify_difference(expected, got)
    return result


def execute_feature(book: ResultBook, zcre_exe: str, pcre_exe: str, feature: Feature) -> None:
    payload = {
        "id": feature.id,
        "title": feature.title,
        "category": feature.category,
        "status": feature.status,
        "semantic_status": feature.semantic_status,
        "group": STATUS_GROUPS.get(feature.status, feature.status),
        "note": feature.note,
        "sources": [dict(id=ref, **PRIMARY_SOURCES[ref]) for ref in feature.source_refs],
        "comparisons": 0,
        "mismatches": 0,
        "skipped": 0,
        "cases": [],
        "placeholder_examples": list(feature.placeholder_examples),
    }

    if feature.status not in SUPPORTED_STATUSES:
        payload["skipped"] = len(feature.placeholder_examples) or 1
        payload["skip_reason"] = "zcre_not_yet_supported"
        book.total_skipped += payload["skipped"]
        book.feature_results.append(payload)
        return

    for case in feature.cases:
        result = execute_case(zcre_exe, pcre_exe, feature, case)
        payload["cases"].append(result)
        payload["comparisons"] += 1
        book.total_comparisons += 1
        if not result["ok"]:
            payload["mismatches"] += 1
            book.note_mismatch(
                {
                    "feature_id": feature.id,
                    "feature_title": feature.title,
                    **result,
                }
            )
            print(
                f"MISMATCH {feature.id} {case.mode} {case.pattern!r} {case.input!r}",
                file=sys.stderr,
            )
            print(f"  pcre = {result['expected']}", file=sys.stderr)
            print(f"  zcre = {result['got']}", file=sys.stderr)
    book.feature_results.append(payload)


def build_generated_feature() -> Feature:
    patterns = list(GENERATED_SEEDED_PATTERNS)
    inputs = list(GENERATED_SEEDED_INPUTS)

    random.seed(GENERATED_SEED)
    for _ in range(400):
        p = gen()
        try:
            re.compile(p)
        except Exception:
            continue
        patterns.append(p)
    for _ in range(250):
        patterns.append(gen(0))
        inputs.append("".join(random.choice("abc1 \n") for _ in range(random.randint(0, 6))))

    seen = set()
    cases = []
    for pat in patterns:
        if pat in seen:
            continue
        seen.add(pat)
        for i, s in enumerate(random.sample(inputs, min(len(inputs), 8))):
            for mode in ("search", "full"):
                cases.append(
                    Scenario(
                        id=f"generated-{len(cases):04d}",
                        pattern=pat,
                        input=s,
                        mode=mode,
                        note="deterministic generated corpus",
                    )
                )
    base = next(f for f in FEATURES if f.id == "supplemental-generated")
    return Feature(
        id=base.id,
        title=base.title,
        category=base.category,
        status=base.status,
        semantic_status=base.semantic_status,
        source_refs=base.source_refs,
        note=base.note,
        cases=tuple(cases),
        placeholder_examples=base.placeholder_examples,
    )


def summarize_features(feature_results: list[dict]) -> dict:
    counts = collections.Counter(fr["status"] for fr in feature_results)
    comparisons_by_status = collections.Counter()
    mismatches_by_status = collections.Counter()
    for fr in feature_results:
        comparisons_by_status[fr["status"]] += fr["comparisons"]
        mismatches_by_status[fr["status"]] += fr["mismatches"]
    return {
        "feature_count_by_status": dict(counts),
        "comparisons_by_status": dict(comparisons_by_status),
        "mismatches_by_status": dict(mismatches_by_status),
    }


def build_results(book: ResultBook) -> dict:
    feature_summary = summarize_features(book.feature_results)
    supported_features = [fr for fr in book.feature_results if fr["group"] == "supported"]
    unsupported_features = [fr for fr in book.feature_results if fr["group"] == "unsupported"]
    supplemental_features = [fr for fr in book.feature_results if fr["group"] == "supplemental"]
    grouped_features = {
        group: [fr for fr in book.feature_results if fr["group"] == group]
        for group in ("supported", "unsupported", "supplemental")
    }
    return {
        "metadata": {
            "oracle_name": "PCRE2",
            "oracle_version": PCRE2_VERSION,
            "generated_seed": GENERATED_SEED,
            "primary_sources": {
                key: value for key, value in PRIMARY_SOURCES.items()
            },
        },
        "overview": {
            "total_comparisons": book.total_comparisons,
            "total_mismatches": book.total_mismatches,
            "total_skipped_placeholders": book.total_skipped,
            "supported_feature_count": len(supported_features),
            "unsupported_feature_count": len(unsupported_features),
            "supplemental_feature_count": len(supplemental_features),
            **feature_summary,
        },
        "features": book.feature_results,
        "feature_groups": grouped_features,
        "mismatches": book.mismatches,
    }


def print_human_summary(results: dict) -> None:
    ov = results["overview"]
    print(
        "oracle=PCRE2 {version} features: supported={supported} unsupported={unsupported} supplemental={supplemental}".format(
            version=results["metadata"]["oracle_version"],
            supported=ov["supported_feature_count"],
            unsupported=ov["unsupported_feature_count"],
            supplemental=ov["supplemental_feature_count"],
        )
    )
    print(
        "comparisons={comparisons} mismatches={mismatches} skipped_placeholders={skipped}".format(
            comparisons=ov["total_comparisons"],
            mismatches=ov["total_mismatches"],
            skipped=ov["total_skipped_placeholders"],
        )
    )
    for feature in results["features"]:
        if feature["status"] == "unsupported":
            print(
                f"- {feature['id']}: unsupported placeholder family ({feature['skipped']} skipped)"
            )
        else:
            print(
                f"- {feature['id']} [{feature['status']}/{feature['semantic_status']}]: {feature['comparisons']} comparisons, {feature['mismatches']} mismatches"
            )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("zcre_dump")
    parser.add_argument("pcre2_dump")
    parser.add_argument("--emit-results", action="store_true")
    args = parser.parse_args()

    zcre_exe = os.path.abspath(args.zcre_dump)
    pcre_exe = os.path.abspath(args.pcre2_dump)
    for label, exe in (("zcre-dump", zcre_exe), ("pcre2_dump", pcre_exe)):
        if not os.path.isfile(exe):
            raise SystemExit(
                f"error: {label} not found at '{exe}'. Build it first — see "
                f"the build instructions at the top of this file."
            )

    book = ResultBook()
    generated_feature = build_generated_feature()

    for feature in FEATURES:
        if feature.id == "supplemental-generated":
            execute_feature(book, zcre_exe, pcre_exe, generated_feature)
        else:
            execute_feature(book, zcre_exe, pcre_exe, feature)

    results = build_results(book)
    if args.emit_results:
        print(json.dumps(results, ensure_ascii=False, indent=2))
    else:
        print_human_summary(results)

    return 1 if book.total_mismatches else 0


if __name__ == "__main__":
    raise SystemExit(main())
