#!/usr/bin/env python3
"""Refresh differential-suite figures and reports from a CI run.

Reads the JSON emitted by `differential.py --emit-results`, writes a detailed
Markdown report to `website/data/differential-results.md`, and rewrites the
blocks between the

    <!-- differential-results:start -->
    ...
    <!-- differential-results:end -->

markers in both README files and both website Comparison pages.

Usage (from the publish job):
    python tests/differential-tests/publish_differential.py \
        --results differential-results.json \
        --report-out website/data/differential-results.md \
        --generated 2026-12-02T03:00Z --commit <sha>
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

MARKERS_MD = re.compile(
    r"<!-- differential-results:start -->.*?<!-- differential-results:end -->",
    re.S,
)
MARKERS_MDX = re.compile(
    r"\{/\* differential-results:start \*/\}.*?\{/\* differential-results:end \*/\}",
    re.S,
)


def format_number(n: int) -> str:
    return f"{n:,}"


def english_block(overview: dict, metadata: dict) -> str:
    return (
        "  <!-- differential-results:start -->\n"
        f"  Differential testing is pinned to **PCRE2 {metadata['oracle_version']}**. "
        f"The curated syntax matrix covers **{overview['supported_feature_count']} supported** "
        f"syntax families and keeps **{overview['unsupported_feature_count']} unsupported** "
        f"families visible as placeholders. CI currently runs **{format_number(overview['total_comparisons'])} "
        f"executed comparisons with {overview['total_mismatches']} mismatches**, plus "
        f"**{overview['total_skipped_placeholders']} explicit skipped placeholders** for syntax that zcre does not yet support.\n"
        "  <!-- differential-results:end -->"
    )


def chinese_block(overview: dict, metadata: dict) -> str:
    return (
        "  <!-- differential-results:start -->\n"
        f"  差分测试锚定 **PCRE2 {metadata['oracle_version']}**。当前整理出的语法矩阵覆盖 "
        f"**{overview['supported_feature_count']} 个已支持**语法族，并将 **{overview['unsupported_feature_count']} 个未支持**语法族保留为可见占位。"
        f"CI 目前实际执行 **{format_number(overview['total_comparisons'])} 次对比，{overview['total_mismatches']} 次不一致**，"
        f"另有 **{overview['total_skipped_placeholders']} 个显式跳过的未支持占位项**。\n"
        "  <!-- differential-results:end -->"
    )


def website_english_block(overview: dict, metadata: dict) -> str:
    return (
        "{/* differential-results:start */}\n"
        f"Pinned to **PCRE2 {metadata['oracle_version']}**. The differential suite is now centered on a curated syntax catalog: "
        f"**{overview['supported_feature_count']} supported** syntax families are executed directly, "
        f"**{overview['unsupported_feature_count']} unsupported** families remain visible as skipped placeholders, "
        f"and a deterministic generated corpus supplements them. The latest CI run executed "
        f"**{format_number(overview['total_comparisons'])} comparisons with {overview['total_mismatches']} mismatches**, plus "
        f"**{overview['total_skipped_placeholders']} skipped placeholders**. See the full generated report in `website/data/differential-results.md`.\n"
        "{/* differential-results:end */}"
    )


def website_chinese_block(overview: dict, metadata: dict) -> str:
    return (
        "{/* differential-results:start */}\n"
        f"锚定 **PCRE2 {metadata['oracle_version']}**。差分测试现在以整理好的语法目录为中心："
        f"**{overview['supported_feature_count']} 个已支持**语法族会被直接执行，"
        f"**{overview['unsupported_feature_count']} 个未支持**语法族会作为跳过占位保留在结果中，"
        f"并辅以确定性的自动生成语料。最新 CI 共执行 **{format_number(overview['total_comparisons'])} 次对比，{overview['total_mismatches']} 次不一致**，"
        f"另有 **{overview['total_skipped_placeholders']} 个跳过占位项**。完整报告见 `website/data/differential-results.md`。\n"
        "{/* differential-results:end */}"
    )


STATUS_GROUP_ORDER = ("supported", "unsupported", "supplemental")
STATUS_GROUP_LABELS = {
    "supported": "Supported syntax (compared against the oracle)",
    "unsupported": "Unsupported syntax (kept as explicit placeholders, not executed)",
    "supplemental": "Supplemental generated corpus",
}
SEMANTIC_LABELS = {
    "aligned": "semantics aligned",
    "documented_difference": "documented semantic difference",
    "ambiguous": "oracle semantics ambiguous; difference permitted",
    "unsupported": "not supported",
}
# Mismatch kinds that are attributable to the oracle rather than to zcre.
ORACLE_FAULT_KINDS = {"oracle_error", "oracle_crash", "oracle_bad_output"}


def _group_features(data: dict) -> dict[str, list[dict]]:
    groups = data.get("feature_groups")
    if groups:
        return groups
    # Older result files: rebuild the groups from the flat feature list.
    groups = {group: [] for group in STATUS_GROUP_ORDER}
    for feature in data["features"]:
        groups.setdefault(feature.get("group", feature["status"]), []).append(feature)
    return groups


def _mismatch_kinds(feature: dict) -> list[str]:
    kinds = []
    for case in feature.get("cases", []):
        if not case.get("ok") and case.get("mismatch_kind"):
            kinds.append(case["mismatch_kind"])
    return sorted(set(kinds))


def build_report(data: dict, generated: str, commit: str) -> str:
    metadata = data["metadata"]
    overview = data["overview"]
    groups = _group_features(data)
    lines = [
        "# Differential results",
        "",
        "> Auto-generated by the Differential Tests workflow on every push to `main`.",
        "> Do not edit by hand.",
        "",
        f"Generated: {generated} · commit: `{commit}`",
        "",
        f"Pinned oracle: **{metadata['oracle_name']} {metadata['oracle_version']}**",
        "",
        "## Overview",
        "",
        "| status group | syntax families | comparisons | mismatches | skipped placeholders |",
        "|---|---:|---:|---:|---:|",
    ]
    for group in STATUS_GROUP_ORDER:
        features = groups.get(group, [])
        lines.append(
            "| {} | {} | {} | {} | {} |".format(
                STATUS_GROUP_LABELS[group],
                len(features),
                format_number(sum(f["comparisons"] for f in features)),
                sum(f["mismatches"] for f in features),
                sum(f["skipped"] for f in features),
            )
        )
    lines += [
        "",
        f"- Executed comparisons: **{format_number(overview['total_comparisons'])}**",
        f"- Mismatches: **{overview['total_mismatches']}**",
        f"- Explicit skipped placeholders: **{overview['total_skipped_placeholders']}**",
        "",
    ]

    for group in STATUS_GROUP_ORDER:
        features = groups.get(group, [])
        if not features:
            continue
        lines += ["", f"## {STATUS_GROUP_LABELS[group]}", ""]
        if group == "supported":
            lines += [
                "| syntax family | semantics | comparisons | mismatches | note |",
                "|---|---|---:|---:|---|",
            ]
            for feature in features:
                note = (feature.get("note") or "").replace("|", "\\|")
                lines.append(
                    "| {} | {} | {} | {} | {} |".format(
                        feature["title"],
                        SEMANTIC_LABELS.get(feature.get("semantic_status", "aligned"), feature.get("semantic_status")),
                        feature["comparisons"],
                        feature["mismatches"],
                        note,
                    )
                )
        elif group == "unsupported":
            lines += [
                "| syntax family | placeholder examples | note |",
                "|---|---|---|",
            ]
            for feature in features:
                note = (feature.get("note") or "").replace("|", "\\|")
                examples = ", ".join(f"`{example}`" for example in feature.get("placeholder_examples", []))
                lines.append(f"| {feature['title']} | {examples} | {note} |")
        else:
            for feature in features:
                lines.append(
                    f"- **{feature['title']}**: {format_number(feature['comparisons'])} comparisons, "
                    f"{feature['mismatches']} mismatches"
                )

    lines += ["", "## Primary sources", ""]
    for key, source in metadata["primary_sources"].items():
        lines.append(f"- `{key}` — [{source['title']}]({source['url']})")

    if data.get("mismatches"):
        by_feature: dict[str, list[dict]] = {}
        semantic_by_feature = {f["id"]: f.get("semantic_status", "aligned") for f in data["features"]}
        for mismatch in data["mismatches"]:
            by_feature.setdefault(mismatch["feature_title"], []).append(mismatch)
        lines += ["", "## Recorded mismatches", ""]
        for feature_title, items in by_feature.items():
            kinds = sorted({item.get("mismatch_kind", "") for item in items})
            semantic_status = semantic_by_feature.get(items[0]["feature_id"], "aligned")
            if semantic_status == "ambiguous":
                attribution = (
                    f"the {data['metadata']['oracle_name']} semantics for this syntax family are "
                    "ambiguous; a difference here is permitted and is not a zcre defect"
                )
            elif semantic_status == "documented_difference":
                attribution = "documented semantic difference; zcre intentionally differs here"
            elif all(kind in ORACLE_FAULT_KINDS for kind in kinds):
                attribution = f"attributable to the oracle ({data['metadata']['oracle_name']}), not to zcre"
            else:
                attribution = "needs review: zcre differs from the oracle on a syntax family whose semantics are unambiguous"
            lines += [
                f"### {feature_title}",
                "",
                f"- Count: {len(items)}",
                f"- Kinds: {', '.join(f'`{kind}`' for kind in kinds)}",
                f"- Attribution: {attribution}",
                "",
            ]
            for mismatch in items:
                lines.append(
                    "- `{mode}` `{pattern}` on `{input}` — oracle `{expected}`, zcre `{got}`".format(
                        mode=mismatch["mode"],
                        pattern=mismatch["pattern"].replace("`", "'"),
                        input=mismatch["input"].replace("`", "'").replace("\n", "\\n").replace("\r", "\\r"),
                        expected=mismatch["expected"],
                        got=mismatch["got"],
                    )
                )
            lines.append("")
    else:
        lines += ["", "## Recorded mismatches", "", "None in the latest run.", ""]

    return "\n".join(lines)



def refresh(path: str, block: str) -> bool:
    file = pathlib.Path(path)
    text = file.read_text(encoding="utf-8")
    markers = MARKERS_MDX if file.suffix == ".mdx" else MARKERS_MD
    if not markers.search(text):
        print(f"warning: no differential markers in {path}", file=sys.stderr)
        return False
    file.write_text(markers.sub(lambda _: block, text), encoding="utf-8")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--results", required=True)
    parser.add_argument("--report-out", default="website/data/differential-results.md")
    parser.add_argument("--readme", default="README.md")
    parser.add_argument("--readme-zh", default="README.zh-CN.md")
    parser.add_argument("--comparison", default="website/src/content/docs/comparison.mdx")
    parser.add_argument("--comparison-zh", default="website/src/content/docs/zh-cn/comparison.mdx")
    parser.add_argument("--generated", default="")
    parser.add_argument("--commit", default="unknown")
    args = parser.parse_args()

    data = json.loads(pathlib.Path(args.results).read_text(encoding="utf-8"))
    overview = data["overview"]
    metadata = data["metadata"]

    out = pathlib.Path(args.report_out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(build_report(data, args.generated, args.commit), encoding="utf-8")

    ok = True
    ok &= refresh(args.readme, english_block(overview, metadata))
    ok &= refresh(args.readme_zh, chinese_block(overview, metadata))
    ok &= refresh(args.comparison, website_english_block(overview, metadata))
    ok &= refresh(args.comparison_zh, website_chinese_block(overview, metadata))

    print(
        f"differential: oracle=PCRE2 {metadata['oracle_version']}, comparisons={overview['total_comparisons']}, mismatches={overview['total_mismatches']}, skipped={overview['total_skipped_placeholders']}"
    )
    print(f"wrote {out}")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
