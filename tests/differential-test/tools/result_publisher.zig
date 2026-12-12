//! Result publisher for the differential suite. Turns result/differential-result.json
//! (machine-only) into ONE presentation shape used uniformly everywhere:
//!
//!   report — a category summary table first (how many patterns passed /
//!            failed per syntax category), then, for each category with
//!            failures, a detailed HTML table listing every input of every
//!            failing pattern (rowspan cells keep pattern + syntax point on
//!            one row per pattern). Written whole to
//!            website/data/differential-result.md (+ .zh-CN.md).
//!
//! The README marker blocks and the comparison-page marker blocks receive the
//! SAME report body (one presentation shape everywhere) plus a link to the
//! rendered report page; the site index pages get refreshed stats/card blocks
//! derived from the same numbers.
//!
//! Presentation is template-driven: all human-readable strings live in the
//! `Strings` tables below (en + zh), and the markdown skeletons are plain
//! format templates filled with computed data. Category names and per-case
//! syntax-point labels come from the presentation layer, data/labels.zig /
//! data/labels.zh-CN.zig — index-aligned with the catalog, checked at comptime.
//!
//! Publishing is open to any origin — dev machine or CI. The run's provenance
//! line carries only when/where/what (generated, os/arch, zig, pcre2); an
//! optional --signature string (e.g. "CI · GitHub Actions") is appended so
//! automated runs can mark themselves.
//!
//! Usage (cwd = tests/differential-test, which `zig build result-publish` sets):
//!   zig build result-publish -- [--results result/differential-result.json]
//!     [--signature <text>]
//!     [--readme <path>] [--readme-zh <path>]
//!     [--comparison <path>] [--comparison-zh <path>]
//!     [--index <path>] [--index-zh <path>]
//!     [--report-out <path>] [--report-out-zh <path>]
//!
//! Exit code is 1 when a marker block is missing or a file cannot be written.

const std = @import("std");
const data = @import("data");
const labels_en = data.labels_en;
const labels_zh = data.labels_zh;

const Result = enum { consistent, mismatch, compile_error, pcre2_error, zcre_error };

const Row = struct {
    index: usize,
    category: usize,
    /// Position of the case inside its category; with `category` it addresses
    /// the label tables.
    case_index: usize,
    pattern: []const u8,
    input: []const u8,
    mode: []const u8,
    result: Result,
    pcre2_output: []const u8 = "",
    zcre_output: []const u8 = "",
    compile_error_msg: []const u8 = "",
};

/// Run provenance, exactly as recorded by main.zig. Deliberately minimal:
/// when, on what kind of machine, against which oracle. Origin is not
/// recorded — the optional signature line distinguishes CI from dev runs.
const Meta = struct {
    os: []const u8 = "",
    arch: []const u8 = "",
    zig: []const u8 = "",
    pcre2: []const u8 = "",
    generated: []const u8 = "",
};

const n_categories = labels_en.category_names.len;

/// Per-category pattern counts. A pattern passes iff every one of its rows
/// is consistent.
const CatStats = struct {
    total: usize = 0,
    failed: usize = 0,

    fn passed(self: CatStats) usize {
        return self.total - self.failed;
    }
};

const Stats = struct {
    cats: [n_categories]CatStats = @splat(.{}),
    patterns: usize = 0,
    failed_patterns: usize = 0,
    rows: usize = 0,

    fn compute(rows: []const Row) Stats {
        var s: Stats = .{ .rows = rows.len };
        var cur: ?usize = null;
        var cur_cat: usize = 0;
        var all_ok = true;
        for (rows) |r| {
            if (cur != r.index) {
                if (cur != null) {
                    s.patterns += 1;
                    s.cats[cur_cat].total += 1;
                    if (!all_ok) {
                        s.failed_patterns += 1;
                        s.cats[cur_cat].failed += 1;
                    }
                }
                cur = r.index;
                cur_cat = r.category;
                all_ok = true;
            }
            if (r.result != .consistent) all_ok = false;
        }
        if (cur != null) {
            s.patterns += 1;
            s.cats[cur_cat].total += 1;
            if (!all_ok) {
                s.failed_patterns += 1;
                s.cats[cur_cat].failed += 1;
            }
        }
        return s;
    }

    fn passedPatterns(self: Stats) usize {
        return self.patterns - self.failed_patterns;
    }
};

// ---------------------------------------------------------------- locales

/// Presentation strings for one locale. Everything human-readable lives here
/// or in the label modules — the rendering code below is locale-free.
const Strings = struct {
    // report
    report_title: []const u8,
    report_intro: []const u8,
    summary_heading: []const u8,
    col_category: []const u8,
    col_patterns: []const u8,
    col_passed: []const u8,
    col_failed: []const u8,
    total_row: []const u8,
    details_heading: []const u8,
    details_intro: []const u8,
    all_pass_note: []const u8,
    col_pattern: []const u8,
    col_syntax: []const u8,
    col_input: []const u8,
    col_mode: []const u8,
    col_result: []const u8,
    col_pcre2: []const u8,
    col_zcre: []const u8,
    result_names: [5][]const u8,
    empty_input: []const u8,
    provenance_label: []const u8,
    signature_label: []const u8,
    // readme / comparison marker blocks (same report body + link to the page)
    brief_link_prefix: []const u8,
    brief_link_suffix: []const u8,
    // index blocks
    stat_comparisons: []const u8,
    stat_failed: []const u8,
    stat_platforms: []const u8,
    card_title: []const u8,
    // Card body assembled from runtime numbers; no comptime format strings.
    card_body_a: []const u8,
    card_body_b: []const u8,
    card_body_c: []const u8,
};

const en = Strings{
    .report_title = "# Differential test results",
    .report_intro = "Every pattern of the hand-written catalog is compiled through both zcre and PCRE2 and compared on each input. Categories follow the [Syntax Overview](/syntax-overview/).",
    .summary_heading = "## Summary by category",
    .col_category = "Category",
    .col_patterns = "Patterns",
    .col_passed = "Passed",
    .col_failed = "Failed",
    .total_row = "**Total**",
    .details_heading = "## Failures by category",
    .details_intro = "Only categories with failing patterns are listed; every input of each failing pattern is shown.",
    .all_pass_note = "All patterns pass on every input.",
    .col_pattern = "Pattern",
    .col_syntax = "Syntax point",
    .col_input = "Input",
    .col_mode = "Mode",
    .col_result = "Result",
    .col_pcre2 = "PCRE2",
    .col_zcre = "zcre",
    .result_names = .{ "consistent", "mismatch", "compile error", "PCRE2 error", "zcre error" },
    .empty_input = "(empty)",
    .provenance_label = "Run",
    .signature_label = "Published by",
    .brief_link_prefix = "Rendered report with styling: [Differential results](",
    .brief_link_suffix = ").",
    .stat_comparisons = "Differential comparisons vs PCRE2",
    .stat_failed = "Patterns with failures",
    .stat_platforms = "Benchmark platforms",
    .card_title = "Verified against PCRE2",
    .card_body_a = "A hand-written catalog of ",
    .card_body_b = " patterns across 18 syntax categories runs ",
    .card_body_c = " differential comparisons; failures are reported as data, never hidden.",
};

const zh = Strings{
    .report_title = "# 差分测试结果",
    .report_intro = "手工模式库中的每个模式都经 zcre 与 PCRE2 双方编译，并在每条输入上对比。分类与[语法概览](/zh-cn/syntax-overview/)一致。",
    .summary_heading = "## 按类别汇总",
    .col_category = "类别",
    .col_patterns = "模式数",
    .col_passed = "通过",
    .col_failed = "未通过",
    .total_row = "**合计**",
    .details_heading = "## 各类别失败明细",
    .details_intro = "只列出存在未通过模式的类别；每个未通过模式的全部输入都会展示。",
    .all_pass_note = "所有模式在全部输入上均通过。",
    .col_pattern = "模式",
    .col_syntax = "语法点",
    .col_input = "输入",
    .col_mode = "匹配模式",
    .col_result = "结果",
    .col_pcre2 = "PCRE2",
    .col_zcre = "zcre",
    .result_names = .{ "一致", "失配", "编译失败", "PCRE2 错误", "zcre 错误" },
    .empty_input = "（空）",
    .provenance_label = "运行",
    .signature_label = "发布者",
    .brief_link_prefix = "带样式的完整报告见[差分测试结果](",
    .brief_link_suffix = ")。",
    .stat_comparisons = "与 PCRE2 的差分对比数",
    .stat_failed = "存在失败的模式数",
    .stat_platforms = "基准平台",
    .card_title = "经 PCRE2 差分验证",
    .card_body_a = "手工编写的模式库共 ",
    .card_body_b = " 个模式、覆盖 18 个语法类别，执行 ",
    .card_body_c = " 组差分对比；失败作为数据如实报告，绝不隐藏。",
};

// ---------------------------------------------------------------- rendering

fn escapeHtml(alloc: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |ch| {
        switch (ch) {
            '&' => try out.appendSlice(alloc, "&amp;"),
            '<' => try out.appendSlice(alloc, "&lt;"),
            '>' => try out.appendSlice(alloc, "&gt;"),
            '"' => try out.appendSlice(alloc, "&quot;"),
            else => try out.append(alloc, ch),
        }
    }
    return out.items;
}

/// Render a subject/input for a table cell: visible escapes for control and
/// invisible characters, HTML-escaped, wrapped in <code>. Empty input gets a
/// label. U+0085/U+2028/U+2029 are escaped too — they render as blank space
/// otherwise and make failure rows unreadable.
fn renderInput(alloc: std.mem.Allocator, s: []const u8, s_empty: []const u8) ![]const u8 {
    if (s.len == 0) return std.fmt.allocPrint(alloc, "<em>{s}</em>", .{s_empty});
    var buf: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const ch = s[i];
        switch (ch) {
            '\n' => {
                try buf.appendSlice(alloc, "\\n");
                i += 1;
            },
            '\r' => {
                try buf.appendSlice(alloc, "\\r");
                i += 1;
            },
            '\t' => {
                try buf.appendSlice(alloc, "\\t");
                i += 1;
            },
            0...8, 11, 12, 14...31 => {
                try buf.print(alloc, "\\x{x:0>2}", .{ch});
                i += 1;
            },
            0xC2 => {
                if (i + 1 < s.len and s[i + 1] == 0x85) {
                    try buf.appendSlice(alloc, "\\u{0085}");
                    i += 2;
                } else {
                    try buf.append(alloc, ch);
                    i += 1;
                }
            },
            0xE2 => {
                if (i + 2 < s.len and s[i + 1] == 0x80 and s[i + 2] == 0xA8) {
                    try buf.appendSlice(alloc, "\\u{2028}");
                    i += 3;
                } else if (i + 2 < s.len and s[i + 1] == 0x80 and s[i + 2] == 0xA9) {
                    try buf.appendSlice(alloc, "\\u{2029}");
                    i += 3;
                } else {
                    try buf.append(alloc, ch);
                    i += 1;
                }
            },
            else => {
                try buf.append(alloc, ch);
                i += 1;
            },
        }
    }
    const esc = try escapeHtml(alloc, buf.items);
    return std.fmt.allocPrint(alloc, "<code>{s}</code>", .{esc});
}

fn renderOutput(alloc: std.mem.Allocator, s: []const u8) ![]const u8 {
    if (s.len == 0) return "—";
    const esc = try escapeHtml(alloc, s);
    return std.fmt.allocPrint(alloc, "<code>{s}</code>", .{esc});
}

/// The category summary table (markdown). Shared by the full report and the
/// brief blocks.
fn renderSummary(alloc: std.mem.Allocator, w: *std.Io.Writer, st: Stats, strs: Strings, cat_names: []const []const u8) !void {
    try w.print("| {s} | {s} | {s} | {s} |\n", .{ strs.col_category, strs.col_patterns, strs.col_passed, strs.col_failed });
    try w.writeAll("| --- | ---: | ---: | ---: |\n");
    for (cat_names, 0..) |name, c| {
        const cs = st.cats[c];
        try w.print("| {s} | {d} | {d} | {d} |\n", .{ name, cs.total, cs.passed(), cs.failed });
    }
    _ = alloc;
    try w.print("| {s} | {d} | {d} | {d} |\n", .{ strs.total_row, st.patterns, st.passedPatterns(), st.failed_patterns });
}

/// One category's failure table: HTML with rowspan so pattern + syntax point
/// appear once per pattern while every input row is listed.
fn renderCategoryFailures(
    alloc: std.mem.Allocator,
    w: *std.Io.Writer,
    rows: []const Row,
    cat: usize,
    cat_name: []const u8,
    strs: Strings,
    syntaxOf: *const fn (usize, usize) []const u8,
) !void {
    try w.print("\n### {s}\n\n", .{cat_name});
    try w.writeAll("<table>\n<thead>\n<tr>");
    for ([_][]const u8{ strs.col_pattern, strs.col_syntax, strs.col_input, strs.col_mode, strs.col_result, strs.col_pcre2, strs.col_zcre }) |h| {
        try w.print("<th>{s}</th>", .{h});
    }
    try w.writeAll("</tr>\n</thead>\n<tbody>\n");

    var i: usize = 0;
    while (i < rows.len) {
        const r0 = rows[i];
        if (r0.category != cat) {
            i += 1;
            continue;
        }
        // Collect this pattern's contiguous rows.
        var j = i + 1;
        while (j < rows.len and rows[j].index == r0.index) : (j += 1) {}
        const span = j - i;
        // Only failing patterns are listed.
        var any_fail = false;
        for (rows[i..j]) |r| {
            if (r.result != .consistent) any_fail = true;
        }
        if (any_fail) {
            const pat_esc = try escapeHtml(alloc, r0.pattern);
            const syn_esc = try escapeHtml(alloc, syntaxOf(r0.category, r0.case_index));
            for (rows[i..j], 0..) |r, k| {
                try w.writeAll("<tr>");
                if (k == 0) {
                    try w.print("<td rowspan=\"{d}\"><code>{s}</code></td>", .{ span, pat_esc });
                    try w.print("<td rowspan=\"{d}\">{s}</td>", .{ span, syn_esc });
                }
                const input_html = try renderInput(alloc, r.input, strs.empty_input);
                const result_name = strs.result_names[@backingInt(r.result)];
                const pcre2_html = try renderOutput(alloc, r.pcre2_output);
                const zcre_cell: []const u8 = if (r.result == .compile_error and r.zcre_output.len == 0)
                    try std.fmt.allocPrint(alloc, "<code>{s}</code>", .{try escapeHtml(alloc, r.compile_error_msg)})
                else
                    try renderOutput(alloc, r.zcre_output);
                try w.print("<td>{s}</td><td>{s}</td><td>{s}</td><td>{s}</td><td>{s}</td>", .{
                    input_html, r.mode, result_name, pcre2_html, zcre_cell,
                });
                try w.writeAll("</tr>\n");
            }
        }
        i = j;
    }
    try w.writeAll("</tbody>\n</table>\n");
}

fn renderProvenance(w: *std.Io.Writer, meta: Meta, signature: []const u8, strs: Strings) !void {
    try w.print("\n---\n\n{s}: {s} · {s}/{s} · zig {s} · PCRE2 {s}", .{
        strs.provenance_label, meta.generated, meta.os, meta.arch, meta.zig, meta.pcre2,
    });
    if (signature.len > 0) {
        try w.print(" · {s}: {s}", .{ strs.signature_label, signature });
    }
    try w.writeAll("\n");
}

/// The full report: summary table, then per-category failure tables.
fn renderReport(
    alloc: std.mem.Allocator,
    rows: []const Row,
    st: Stats,
    meta: Meta,
    signature: []const u8,
    strs: Strings,
    cat_names: []const []const u8,
    syntaxOf: *const fn (usize, usize) []const u8,
) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    const w = &out.writer;
    try w.print("{s}\n\n{s}\n", .{ strs.report_title, strs.report_intro });
    try renderProvenance(w, meta, signature, strs);
    try w.print("\n{s}\n\n", .{strs.summary_heading});
    try renderSummary(alloc, w, st, strs, cat_names);
    try w.print("\n{s}\n\n", .{strs.details_heading});
    if (st.failed_patterns == 0) {
        try w.print("{s}\n", .{strs.all_pass_note});
    } else {
        try w.print("{s}\n", .{strs.details_intro});
        for (cat_names, 0..) |name, c| {
            if (st.cats[c].failed > 0) {
                try renderCategoryFailures(alloc, w, rows, c, name, strs, syntaxOf);
            }
        }
    }
    return out.written();
}

/// The marker-block body for README / comparison pages: the SAME single-form
/// report as the website data file (provenance + summary table + failure
/// tables), followed by a link to the rendered report page. No second,
/// abbreviated presentation shape exists. `mdx` wraps raw HTML blocks in
/// <Fragment set:html> — MDX parses bare `<td>{...}</td>` braces as JS
/// expressions and would crash on escape sequences like \x01.
fn renderBrief(
    alloc: std.mem.Allocator,
    rows: []const Row,
    st: Stats,
    meta: Meta,
    signature: []const u8,
    strs: Strings,
    cat_names: []const []const u8,
    syntaxOf: *const fn (usize, usize) []const u8,
    report_url: []const u8,
    mdx: bool,
) ![]const u8 {
    const report = try renderReport(alloc, rows, st, meta, signature, strs, cat_names, syntaxOf);
    // Demote headings one level: the host document (README section / MDX page)
    // owns h1/h2; the embedded report starts at h3. Also make the Syntax
    // Overview link absolute — relative site paths break on GitHub.
    var demoted: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, report, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "#")) try demoted.append(alloc, '#');
        if (std.mem.indexOf(u8, line, "](/syntax-overview/)")) |_| {
            const rewritten = try std.mem.replaceOwned(u8, alloc, line, "](/syntax-overview/)", "](https://zcre.pages.dev/syntax-overview/)");
            try demoted.appendSlice(alloc, rewritten);
        } else {
            try demoted.appendSlice(alloc, line);
        }
        try demoted.append(alloc, '\n');
    }
    var body: []const u8 = demoted.items;
    if (mdx) {
        // The host page already has a "## Differential results" heading and
        // intro paragraph; drop the report's own title + intro (everything
        // before the first provenance rule).
        if (std.mem.indexOf(u8, body, "\n---\n")) |cut| {
            body = body[cut + 1 ..];
        }
        // Wrap each raw <table>…</table> block so MDX passes it through as
        // HTML instead of parsing its braces as JSX expressions. Inside the
        // template literal, backslashes must be doubled (\x01 would become a
        // control byte), backticks escaped, and ${ neutralised.
        var wrapped: std.ArrayList(u8) = .empty;
        var rest = body;
        while (std.mem.indexOf(u8, rest, "<table>")) |start| {
            const end = (std.mem.indexOfPos(u8, rest, start, "</table>") orelse unreachable) + "</table>".len;
            try wrapped.appendSlice(alloc, rest[0..start]);
            try wrapped.appendSlice(alloc, "<Fragment set:html={`");
            const block = rest[start..end];
            var k: usize = 0;
            while (k < block.len) : (k += 1) {
                switch (block[k]) {
                    '\\' => try wrapped.appendSlice(alloc, "\\\\"),
                    '`' => try wrapped.appendSlice(alloc, "\\`"),
                    '$' => {
                        if (k + 1 < block.len and block[k + 1] == '{') {
                            try wrapped.appendSlice(alloc, "\\$");
                            try wrapped.append(alloc, '{');
                            k += 1;
                        } else {
                            try wrapped.append(alloc, '$');
                        }
                    },
                    else => try wrapped.append(alloc, block[k]),
                }
            }
            try wrapped.appendSlice(alloc, "`} />");
            rest = rest[end..];
        }
        try wrapped.appendSlice(alloc, rest);
        body = wrapped.items;
    }
    var out: std.Io.Writer.Allocating = .init(alloc);
    const w = &out.writer;
    try w.print("{s}\n{s}{s}{s}\n", .{ body, strs.brief_link_prefix, report_url, strs.brief_link_suffix });
    return out.written();
}

fn renderIndexStats(alloc: std.mem.Allocator, st: Stats, strs: Strings) ![]const u8 {
    _ = alloc;
    var out: std.Io.Writer.Allocating = .init(std.heap.page_allocator);
    const w = &out.writer;
    try w.writeAll("{/* Generated by `zig build result-publish`; do not edit by hand. */}\n");
    try w.writeAll("<table class=\"site-stats\">\n    <tbody>\n");
    try w.print("        <tr>\n            <td>{s}</td>\n            <td>{d}</td>\n        </tr>\n", .{ strs.stat_comparisons, st.rows });
    try w.print("        <tr>\n            <td>{s}</td>\n            <td>{d}</td>\n        </tr>\n", .{ strs.stat_failed, st.failed_patterns });
    try w.print("        <tr>\n            <td>{s}</td>\n            <td>3 (Linux · macOS · Windows)</td>\n        </tr>\n", .{strs.stat_platforms});
    try w.writeAll("    </tbody>\n</table>");
    return out.written();
}

fn renderIndexCard(alloc: std.mem.Allocator, st: Stats, strs: Strings) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    const w = &out.writer;
    try w.writeAll("{/* Generated by `zig build result-publish`; do not edit by hand. */}\n");
    try w.print("    <Card title=\"{s}\">\n", .{strs.card_title});
    try w.print("        {s}{d}{s}{d}{s}", .{ strs.card_body_a, st.patterns, strs.card_body_b, st.rows, strs.card_body_c });
    try w.writeAll("\n    </Card>");
    return out.written();
}

// ---------------------------------------------------------------- json input

fn parseMeta(root: std.json.Value) !Meta {
    const obj = root.object;
    var m: Meta = .{};
    inline for (@typeInfo(Meta).@"struct".field_names) |name| {
        if (obj.get(name)) |v| {
            if (v == .string) @field(m, name) = v.string;
        }
    }
    return m;
}

fn parseRows(alloc: std.mem.Allocator, root: std.json.Value) ![]Row {
    const arr = root.array;
    const rows = try alloc.alloc(Row, arr.items.len);
    for (arr.items, 0..) |item, i| {
        const o = item.object;
        var r: Row = .{
            .index = @intCast(o.get("index").?.integer),
            .category = @intCast(o.get("category").?.integer),
            .case_index = @intCast((o.get("case") orelse fatal(
                "results JSON has no \"case\" field — it was written by an older runner; rerun `zig build diff`",
                .{},
            )).integer),
            .pattern = o.get("pattern").?.string,
            .input = o.get("input").?.string,
            .mode = o.get("mode").?.string,
            .result = std.meta.stringToEnum(Result, o.get("result").?.string) orelse return error.BadResult,
        };
        if (o.get("pcre2_output")) |v| r.pcre2_output = v.string;
        if (o.get("zcre_output")) |v| r.zcre_output = v.string;
        if (o.get("compile_error_msg")) |v| r.compile_error_msg = v.string;
        rows[i] = r;
    }
    return rows;
}

// ---------------------------------------------------------------- file output

fn readFile(alloc: std.mem.Allocator, io: std.Io, path: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(64 << 20));
}

fn writeFile(io: std.Io, path: []const u8, bytes: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
}

/// Replace everything between start/end markers (markers kept). Returns the
/// number of failures (0 or 1).
fn splice(
    alloc: std.mem.Allocator,
    io: std.Io,
    stdout: *std.Io.Writer,
    path: []const u8,
    start_marker: []const u8,
    end_marker: []const u8,
    content: []const u8,
) !usize {
    const original = readFile(alloc, io, path) catch |err| {
        try stdout.print("FAILED  {s}: cannot read ({s})\n", .{ path, @errorName(err) });
        return 1;
    };
    const s = std.mem.indexOf(u8, original, start_marker) orelse {
        try stdout.print("FAILED  {s}: start marker not found\n", .{path});
        return 1;
    };
    const body_start = s + start_marker.len;
    const e = std.mem.indexOfPos(u8, original, body_start, end_marker) orelse {
        try stdout.print("FAILED  {s}: end marker not found\n", .{path});
        return 1;
    };
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(alloc, original[0..body_start]);
    try out.append(alloc, '\n');
    try out.appendSlice(alloc, content);
    try out.append(alloc, '\n');
    try out.appendSlice(alloc, original[e..]);
    writeFile(io, path, out.items) catch |err| {
        try stdout.print("FAILED  {s}: cannot write ({s})\n", .{ path, @errorName(err) });
        return 1;
    };
    try stdout.print("refreshed  {s}\n", .{path});
    return 0;
}

fn emit(io: std.Io, stdout: *std.Io.Writer, path: []const u8, content: []const u8) !usize {
    writeFile(io, path, content) catch |err| {
        try stdout.print("FAILED  {s}: cannot write ({s})\n", .{ path, @errorName(err) });
        return 1;
    };
    try stdout.print("written    {s}\n", .{path});
    return 0;
}

fn fatal(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("result-publish: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const args = try init.minimal.args.toSlice(arena);

    var paths = struct {
        results: []const u8 = "result/differential-result.json",
        readme: []const u8 = "../../README.md",
        readme_zh: []const u8 = "../../README.zh-CN.md",
        comparison: []const u8 = "../../website/src/content/docs/comparison.mdx",
        comparison_zh: []const u8 = "../../website/src/content/docs/zh-cn/comparison.mdx",
        index: []const u8 = "../../website/src/content/docs/index.mdx",
        index_zh: []const u8 = "../../website/src/content/docs/zh-cn/index.mdx",
        report_out: []const u8 = "../../website/data/differential-result.md",
        report_out_zh: []const u8 = "../../website/data/differential-result.zh-CN.md",
    }{};
    var signature: []const u8 = "";

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const opt = struct {
            fn take(a: []const []const u8, idx: *usize, name: []const u8, out: *[]const u8) bool {
                if (!std.mem.eql(u8, a[idx.*], name)) return false;
                idx.* += 1;
                if (idx.* >= a.len) fatal("missing value for {s}", .{name});
                out.* = a[idx.*];
                return true;
            }
        }.take;
        if (opt(args, &i, "--results", &paths.results)) {} else if (opt(args, &i, "--signature", &signature)) {} else if (opt(args, &i, "--readme", &paths.readme)) {} else if (opt(args, &i, "--readme-zh", &paths.readme_zh)) {} else if (opt(args, &i, "--comparison", &paths.comparison)) {} else if (opt(args, &i, "--comparison-zh", &paths.comparison_zh)) {} else if (opt(args, &i, "--index", &paths.index)) {} else if (opt(args, &i, "--index-zh", &paths.index_zh)) {} else if (opt(args, &i, "--report-out", &paths.report_out)) {} else if (opt(args, &i, "--report-out-zh", &paths.report_out_zh)) {} else {
            fatal("unknown option: {s}", .{arg});
        }
    }

    var buf: [4096]u8 = undefined;
    var w = std.Io.File.stdout().writer(io, &buf);
    const stdout = &w.interface;

    // 1. Load results. Any origin may publish — no source gate.
    const root = (try std.json.parseFromSlice(std.json.Value, arena, try readFile(arena, io, paths.results), .{})).value;
    const meta = try parseMeta(root.object.get("meta") orelse fatal("results JSON has no \"meta\"", .{}));
    const rows = try parseRows(arena, root.object.get("results") orelse fatal("results JSON has no \"results\"", .{}));
    const st = Stats.compute(rows);

    // 2. Render both locales from the same data.
    const report_en = try renderReport(arena, rows, st, meta, signature, en, &labels_en.category_names, labels_en.syntaxOf);
    const report_zh = try renderReport(arena, rows, st, meta, signature, zh, &labels_zh.category_names, labels_zh.syntaxOf);
    const brief_en = try renderBrief(arena, rows, st, meta, signature, en, &labels_en.category_names, labels_en.syntaxOf, "https://zcre.pages.dev/differential-result/", false);
    const brief_zh = try renderBrief(arena, rows, st, meta, signature, zh, &labels_zh.category_names, labels_zh.syntaxOf, "https://zcre.pages.dev/zh-cn/differential-result/", false);
    const mdx_en = try renderBrief(arena, rows, st, meta, signature, en, &labels_en.category_names, labels_en.syntaxOf, "../differential-result/", true);
    const mdx_zh = try renderBrief(arena, rows, st, meta, signature, zh, &labels_zh.category_names, labels_zh.syntaxOf, "../differential-result/", true);
    const stats_en = try renderIndexStats(arena, st, en);
    const stats_zh = try renderIndexStats(arena, st, zh);
    const card_en = try renderIndexCard(arena, st, en);
    const card_zh = try renderIndexCard(arena, st, zh);

    // 3. Publish. Marker blocks replaced in full; report files written whole.
    const md_start = "<!-- differential-result:start -->";
    const md_end = "<!-- differential-result:end -->";
    const mdx_start = "{/* differential-result:start */}";
    const mdx_end = "{/* differential-result:end */}";
    const stats_start = "{/* site-stats:start */}";
    const stats_end = "{/* site-stats:end */}";
    const card_start = "{/* site-card:start */}";
    const card_end = "{/* site-card:end */}";

    var failures: usize = 0;
    failures += try splice(arena, io, stdout, paths.readme, md_start, md_end, brief_en);
    failures += try splice(arena, io, stdout, paths.readme_zh, md_start, md_end, brief_zh);
    failures += try splice(arena, io, stdout, paths.comparison, mdx_start, mdx_end, mdx_en);
    failures += try splice(arena, io, stdout, paths.comparison_zh, mdx_start, mdx_end, mdx_zh);
    failures += try splice(arena, io, stdout, paths.index, stats_start, stats_end, stats_en);
    failures += try splice(arena, io, stdout, paths.index, card_start, card_end, card_en);
    failures += try splice(arena, io, stdout, paths.index_zh, stats_start, stats_end, stats_zh);
    failures += try splice(arena, io, stdout, paths.index_zh, card_start, card_end, card_zh);
    failures += try emit(io, stdout, paths.report_out, report_en);
    failures += try emit(io, stdout, paths.report_out_zh, report_zh);

    try stdout.print("\n{d} patterns ({d} passed, {d} failed), {d} comparisons across {d} categories\n", .{
        st.patterns, st.passedPatterns(), st.failed_patterns, st.rows, n_categories,
    });
    try stdout.flush();
    if (failures > 0) {
        std.Io.File.stderr().writeStreamingAll(io, "result-publish: some targets failed\n") catch {};
        std.process.exit(1);
    }
}
