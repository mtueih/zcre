---
title: Getting Started
description: Install zcre, compile your first pattern, and pick the right matching API.
---

zcre requires **Zig 0.17.0 or newer**.  CI pins the project's
`minimum_zig_version` (`0.17.0`); local development may use a newer release
(e.g. 0.17.1).  zcre is platform-independent Zig code. Matching is
byte-oriented by default;
`(*UTF)` mode adds code-point matching.

## Add the dependency

In your `build.zig.zon`:

```zig
.dependencies = .{
    .zcre = .{ .path = "../zcre" },
},
```

Then import its module from your `build.zig`:

```zig
const zcre = b.dependency("zcre", .{
    .target = target,
    .optimize = optimize,
}).module("zcre");

exe.root_module.addImport("zcre", zcre);
```

Replace `../zcre` with the path to your checkout, or a package URL and hash
for a published dependency.

## Compile-time patterns

```zig
const zcre = @import("zcre");

pub fn main() void {
    const date = zcre.regex("(?<year>\\d{4})-(?<month>\\d{2})-(?<day>\\d{2})");
    if (date.search("released 2026-11-28")) |m| {
        const year = m.named("year").?;
        const whole = m.slice();
        _ = year;
        _ = whole;
    }
}
```

`regex` returns a zero-sized type whose pattern is compiled at comptime;
`regexWith(pattern, options)` sets compile options. The main methods:

| method | behaviour |
|---|---|
| `isMatch(input)` | whether the pattern occurs anywhere |
| `search(input)` / `find(input)` | leftmost match with typed captures |
| `match(input)` | whole-input match with typed captures |
| `findFrom(input, start)` / `findAt(input, start)` | search from / match at a byte offset |
| `findAll(input)` | iterate over all matches |
| `replaceAll(allocator, input, replacement)` | replace using `$0`…`$9`, `${name}`, `$$` |

Captures are available via `m.get(1)`, `m.named("year")`, or
`m.capture(index)`; results also expose `slice()`, `start()`, `end()`, and
`range()`.

## Runtime patterns

```zig
var re = try zcre.compileRuntime(allocator, "(?<word>\\w+)", .{});
defer re.deinit();

if (re.find("hello world")) |range| {
    const text = range.slice("hello world");
    _ = text;
}
```

`RuntimeRegex` owns compiled data in an arena and must be deinitialized.
`compileRuntimeDiag` reports a diagnostic message and pattern offset when
compilation fails.

For copy-ready common tasks, see the [Cookbook](../cookbook/).

For the complete list of functions, methods, and types, see the
[API Reference](../api/).
