#!/usr/bin/env python3
"""Refresh the differential-suite figures in the docs from a CI run.

Reads the JSON emitted by `differential.py --emit-results` and rewrites the
block between the

    <!-- differential-results:start -->
    ...
    <!-- differential-results:end -->

markers in both README files and both website Comparison pages with the
actual totals, so the published "N comparisons with M mismatches" claim is
always the latest CI-measured one rather than a hand-maintained number.

Usage (from the publish job):
    python tests/differential-tests/publish_differential.py \
        --results differential-results.json \
        --generated 2026-11-30T03:00Z --commit <sha>
"""

import argparse
import json
import pathlib
import re
import sys

MARKERS_MD = re.compile(
    r"<!-- differential-results:start -->.*?<!-- differential-results:end -->",
    re.S,
)
# MDX does not accept HTML comments; it needs JSX-style `{/* ... */}`.
MARKERS_MDX = re.compile(
    r"\{/\* differential-results:start \*/\}.*?\{/\* differential-results:end \*/\}",
    re.S,
)


def format_number(n):
    return f"{n:,}"


def english_block(total, fails):
    return (
        "  <!-- differential-results:start -->\n"
        f"  The current suite runs **{format_number(total)} comparisons with "
        f"{fails} mismatches**, and runs on every CI push.\n"
        "  <!-- differential-results:end -->"
    )


def chinese_block(total, fails):
    return (
        "  <!-- differential-results:start -->\n"
        f"  当前套件共 **{format_number(total)} 次对比，{fails} 次不一致**，"
        "并且每次 CI 推送都会重新运行。\n"
        "  <!-- differential-results:end -->"
    )


def website_english_block(total, fails):
    return (
        "{/* differential-results:start */}\n"
        f"{format_number(total)} generated comparisons across `search` and "
        "`full` modes, including look-around, back-references, and nullable-loop "
        "captures. It runs in CI on every push and can be reproduced locally. "
        f"Currently **{fails} mismatches** against the pinned PCRE2 oracle.\n"
        "{/* differential-results:end */}"
    )


def website_chinese_block(total, fails):
    return (
        "{/* differential-results:start */}\n"
        f"{format_number(total)} 组自动生成的对比，覆盖 `search` 与 `full` "
        "两种模式，包含环视、反向引用与可空循环捕获。CI 每次推送都会运行，"
        f"本地也可复现。目前与锚定版 PCRE2 基准为 **{fails} 次不一致**。\n"
        "{/* differential-results:end */}"
    )


def refresh(path, block):
    file = pathlib.Path(path)
    text = file.read_text(encoding="utf-8")
    markers = MARKERS_MDX if file.suffix == ".mdx" else MARKERS_MD
    if not markers.search(text):
        print(f"warning: no differential markers in {path}", file=sys.stderr)
        return False
    file.write_text(markers.sub(lambda _: block, text), encoding="utf-8")
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--results", required=True,
                        help="JSON file written by differential.py --emit-results")
    parser.add_argument("--readme", default="README.md")
    parser.add_argument("--readme-zh", default="README.zh-CN.md")
    parser.add_argument("--comparison",
                        default="website/src/content/docs/comparison.mdx")
    parser.add_argument("--comparison-zh",
                        default="website/src/content/docs/zh-cn/comparison.mdx")
    parser.add_argument("--generated", default="")
    parser.add_argument("--commit", default="unknown")
    args = parser.parse_args()

    data = json.loads(pathlib.Path(args.results).read_text(encoding="utf-8"))
    total, fails = data["total"], data["fails"]
    print(f"differential: {total} comparisons, {fails} mismatches "
          f"(generated {args.generated}, commit {args.commit[:8]})")

    ok = True
    ok &= refresh(args.readme, english_block(total, fails))
    ok &= refresh(args.readme_zh, chinese_block(total, fails))
    ok &= refresh(args.comparison, website_english_block(total, fails))
    ok &= refresh(args.comparison_zh, website_chinese_block(total, fails))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
