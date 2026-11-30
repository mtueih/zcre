---
title: Cookbook
description: Copy-ready zcre recipes for validation, extraction, iteration, replacement, flags, and runtime patterns.
---

These recipes use the public `zcre` API exactly as an application would.
For every available function and type, see the [API Reference](../api/);
for pattern syntax, see the [Syntax Reference](../syntax/).

## Validate a complete input

Use `match()` when an input must match the pattern from beginning to end.

```zig
const zcre = @import("zcre");

const is_date = zcre.match("\\d{4}-\\d{2}-\\d{2}", "2026-11-30");
// true

const is_date_with_prefix = zcre.match("\\d{4}-\\d{2}-\\d{2}", "date: 2026-11-30");
// false
```

Use `search()` or `isMatch()` instead when the pattern may occur anywhere in
the input.

## Extract named fields

Compile a reusable expression once, then read captures by name.

```zig
const zcre = @import("zcre");

const date = zcre.regex(
    "(?<year>\\d{4})-(?<month>\\d{2})-(?<day>\\d{2})",
);

if (date.search("released 2026-11-30")) |m| {
    const year = m.named("year").?;   // "2026"
    const month = m.named("month").?; // "11"
    const day = m.named("day").?;     // "30"
    _ = .{ year, month, day };
}
```

`m.get(1)` is the comptime-indexed alternative for numbered groups; optional
groups that did not participate return `null`.

## Iterate over every match

`findAll()` returns a small iterator. It safely advances after zero-width
matches, so it cannot loop forever.

```zig
const zcre = @import("zcre");

const number = zcre.regex("\\d+");
var matches = number.findAll("a1b22c333");

while (matches.next()) |m| {
    // m.slice() is "1", then "22", then "333".
    _ = m.slice();
}
```

## Replace with capture groups

`replaceAll()` understands `$0` through `$9`, `${name}`, and `$$`.

```zig
const std = @import("std");
const zcre = @import("zcre");

const allocator = std.heap.page_allocator;
const source = "2026-11-30";
const rewritten = try zcre.replaceAll(
    "(?<year>\\d{4})-(?<month>\\d{2})-(?<day>\\d{2})",
    allocator,
    source,
    "${day}/${month}/${year}",
);
defer allocator.free(rewritten);

// rewritten is "30/11/2026".
```

## Search line-oriented text

Enable multiline mode when `^` and `$` should apply to each line. Options are
known at comptime just like patterns.

```zig
const zcre = @import("zcre");

const error_line = zcre.regexWith(
    "^ERROR: (?<message>.*)$",
    .{ .multiline = true },
);

if (error_line.search("INFO: ready\nERROR: disk full\n")) |m| {
    const message = m.named("message").?; // "disk full"
    _ = message;
}
```

The equivalent inline form is `(?m)^ERROR: (?<message>.*)$`.

## Compile a user-supplied pattern

Use `compileRuntimeDiag()` when the pattern is not available at comptime.
`RuntimeRegex` owns its compiled program and must be deinitialized.

```zig
const std = @import("std");
const zcre = @import("zcre");

fn acceptsPattern(allocator: std.mem.Allocator, pattern: []const u8) !bool {
    var diagnostic: zcre.Diagnostic = .init();
    var re = try zcre.compileRuntimeDiag(allocator, pattern, .{}, &diagnostic);
    defer re.deinit();

    return re.isMatch("candidate input");
}
```

On an invalid pattern, the returned `CompileError` tells you compilation
failed; `diagnostic.offset` and `diagnostic.message` identify where and why.

## Choose the right entry point

| Need | Use |
|---|---|
| A true/false full-input check | `zcre.match(pattern, input)` |
| A true/false substring check | `zcre.search(pattern, input)` or `isMatch()` |
| One match and its captures | `zcre.regex(pattern).search(input)` |
| All matches | `regex.findAll(input)` |
| Rewriting text | `zcre.replaceAll(...)` or `regex.replaceAll(...)` |
| A pattern only known at runtime | `zcre.compileRuntime(...)` |

When the pattern is a string literal, prefer the compile-time API. It catches
invalid syntax during compilation and has no construction or teardown cost at
runtime.
