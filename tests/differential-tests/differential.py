#!/usr/bin/env python3
"""Differential test: zcre vs PCRE2.

Generates a deterministic corpus of patterns and inputs (fixed seed), runs
each (pattern, input, mode) combination through the zcre dumper and the PCRE2
reference dumper, and reports any disagreement in match spans or capture
spans.

Usage:
    python tests/differential-tests/differential.py <zcre-dump> <pcre2-dump>

Build the two dumpers with a pinned PCRE2 release (CI pins 10.45 so
results stay comparable across runs):
    zig build dump -Doptimize=ReleaseSafe     # -> zig-out/bin/zcre-dump
    cmake -S pcre2-10.45 -B pcre2-build -DPCRE2_BUILD_PCRE2_8=ON -DPCRE2_BUILD_PCRE2_16=OFF -DPCRE2_BUILD_PCRE2_32=OFF -DPCRE2_BUILD_TESTS=OFF
    gcc -O2 -Ipcre2-10.45/src -Ipcre2-build -o pcre2_dump tests/differential-tests/pcre2_dump.c -Lpcre2-build -lpcre2-8

Note: Python's `re` module is only used as a cheap pattern-validity filter;
it is NOT the oracle. It disagrees with PCRE2 on deep nullable-loop capture
semantics and POSIX classes like [[:digit:]].
"""

import json
import os
import random
import re
import subprocess
import sys


def run(exe, mode, pat, s):
    r = subprocess.run([exe, mode, pat, s], capture_output=True, text=True)
    if r.returncode != 0:
        return ("CRASH", r.stderr)
    out = (r.stderr + r.stdout).strip()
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


def gen(depth=0):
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


patterns = [
    "a", "ab", "a*", "a+", "a?", "a*?", "a+?", "(a|b)*", "(a|ab)c", "(a*)(b*)",
    "(a+?)(a+)",
    "[a-c]+", "[^a]+", "[[:digit:]]+", "\\d+", "\\w+", "\\s+", "\\bfoo\\b",
    "^a", "a$",
    "(?i)ab", "(?i:a)b", "a{2,3}", "(ab)+", "(a|b)\\1", "(?<x>a|b)\\k<x>",
    "(?=ab)a", "(?!ab)a",
    "(?<=a)b", "(?<!a)b", "(a)?b", "(a)*b", "(a|b)+", "(?:a|b)*c", "((a)*)",
    "(a?)*", "a.*b", "a.*?b",
    "(?m)^a$", "(?s)a.b", "(?:ab|a)+", "(a|ab)+", "(a?)(b?)", "(a+)(a*)",
    "(a*)(a+)",
]
inputs = [
    "", "a", "b", "c", "ab", "ba", "aa", "bb", "abc", "aaa", "aaab", "abab",
    "1a", "a1", " ", "\n", "a\nb", "foo", "foobar", "xfooy", "a b", "123",
    "a1b2",
]


def main():
    args = sys.argv[1:]
    emit_results = "--emit-results" in args
    if emit_results:
        args.remove("--emit-results")
    if len(args) < 2:
        print(__doc__)
        sys.exit(2)
    zcre_exe = os.path.abspath(args[0])
    pcre_exe = os.path.abspath(args[1])

    random.seed(12345)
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

    fails = 0
    total = 0
    seen = set()
    for pat in patterns:
        if pat in seen:
            continue
        seen.add(pat)
        for s in random.sample(inputs, min(len(inputs), 8)):
            for mode in ["search", "full"]:
                expected = run(pcre_exe, mode, pat, s)
                if isinstance(expected, tuple) and expected[0] in ("ERR", "BAD", "CRASH"):
                    continue
                got = run(zcre_exe, mode, pat, s)
                total += 1
                if expected != got:
                    fails += 1
                    print("MISMATCH", mode, repr(pat), repr(s), file=sys.stderr)
                    print("  pcre =", expected, file=sys.stderr)
                    print("  zcre =", got, file=sys.stderr)
                    if fails >= 40:
                        print("stopping after 40 mismatches", file=sys.stderr)
                        break
            if fails >= 40:
                break
        if fails >= 40:
            break
    if emit_results:
        print(json.dumps({"total": total, "fails": fails}))
    else:
        print("total", total, "fails", fails)
    if fails:
        sys.exit(1)


if __name__ == "__main__":
    main()
