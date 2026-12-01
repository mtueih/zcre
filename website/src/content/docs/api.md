---
title: API Reference
description: Complete reference of the zcre public API — compile-time Regex, RuntimeRegex, Match, Options, and error handling.
---

zcre's public API lives in the `zcre` module (`src/root.zig`). It has two
sides that share one parser and compiler:

- **Compile-time** — `zcre.regex(...)` returns a value of a zero-sized type;
  the compiled program lives in type-level constants. This is the primary,
  allocation-free path.
- **Runtime** — `zcre.compileRuntime(...)` returns a `RuntimeRegex` that owns
  an arena; use it when the pattern is only known at runtime.

## Adding zcre to a project

```zig
// build.zig
const zcre = b.dependency("zcre", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zcre", zcre.module("zcre"));
```

```zig
const zcre = @import("zcre");
```

## Compile-time API

### Compiling patterns

| Function | Description |
|---|---|
| `zcre.regex(pattern)` | Compile `pattern` with default options; returns a zero-sized `Regex` value. |
| `zcre.regexWith(pattern, options)` | Same, with explicit `Options`. |
| `zcre.Regex(pattern, options)` | The underlying generic type, useful in function signatures. |

```zig
const re = zcre.regex("(?<year>\\d{4})-(?<month>\\d{2})");
const ci = zcre.regexWith("^ok$", .{ .case_insensitive = true });
```

A pattern that fails to compile is a **compile error** at the call site —
there is no error union on this path.

### One-shot free functions

Convenience wrappers for single matches:

| Function | Returns |
|---|---|
| `zcre.match(pattern, input)` | `bool` — full input must match. |
| `zcre.search(pattern, input)` | `bool` — match anywhere. |
| `zcre.isMatch(pattern, input)` | Alias of `search`. |
| `zcre.find(pattern, input)` | `?Match` — leftmost match with captures. |
| `zcre.matchWithCaptures(pattern, input)` | `?Match` — full match with captures. |
| `zcre.replaceAll(pattern, allocator, input, replacement)` | `![]u8` — replace every match. |
| `zcre.MatchType(pattern, options)` | The `Match` type produced by a pattern. |

```zig
if (zcre.match("\\d{4}-\\d{2}-\\d{2}", "2026-11-28")) { ... }
const flat = try zcre.replaceAll("\\s+", alloc, "a  b   c", " ");
```

### `Regex` methods

| Method | Description |
|---|---|
| `isMatch(input) bool` | True when the pattern matches anywhere. |
| `match(input) ?Match` | Full-input match with captures. |
| `search(input) ?Match` | Leftmost match with captures. |
| `find(input) ?Match` | Alias of `search`. |
| `findFrom(input, start) ?Match` | Leftmost match at or after `start`. |
| `findAt(input, start) ?Match` | Match exactly at `start` (no searching). |
| `captureIndex(name) ?usize` | Group number of a named group. |
| `captureName(group) ?[]const u8` | Name of a group, if any. |
| `findAll(input) Matches` | Iterator over all successive matches. |
| `replaceAll(allocator, input, replacement) ![]u8` | Replace every match; `$0`–`$9`, `${name}`, `$$` in the template. |

The type also exposes comptime constants: `pattern_bytes`, `group_count`,
`capture_count`, `capture_slot_count`, and `program` (the compiled bytecode
view).

```zig
const re = zcre.regex("\\d+");
var it = re.findAll("a1b22c333");
while (it.next()) |m| std.debug.print("{s}\n", .{m.slice()});
// 1, 22, 333
```

All of these also work during **comptime evaluation** — matching a pattern
in a `comptime` block costs nothing at runtime.

## `Match`

A typed match result; the group count is part of the type, so out-of-range
comptime indexes are compile errors.

| Method | Description |
|---|---|
| `slice() []const u8` | The whole match (group 0). |
| `start() usize` / `end() usize` | Byte offsets of the whole match. |
| `range() Range` | `{ start, end }` of the whole match. |
| `capture(index) ?[]const u8` | Group `index` (runtime bounds check; `null` for unset groups). |
| `get(index) ?[]const u8` | Group `index` with comptime bounds check. |
| `named(name) ?[]const u8` | Named group (comptime name). |
| `namedRuntime(name) ?[]const u8` | Named group (runtime name). |
| `captureCount() usize` | Number of groups including group 0. |
| `all() [group_count + 1]?[]const u8` | Every group as an array. |

An optional group that did not participate (e.g. group 2 in `(a)(b)?`
matching `"a"`) returns `null`, not an empty slice.

## Runtime API

### `RuntimeRegex`

```zig
var diag: zcre.Diagnostic = .init();
var re = try zcre.compileRuntimeDiag(allocator, pattern, .{}, &diag);
defer re.deinit();
```

| Function / method | Description |
|---|---|
| `zcre.compileRuntime(allocator, pattern, options)` | Compile at runtime; `CompileError!RuntimeRegex`. |
| `zcre.compileRuntimeDiag(allocator, pattern, options, diag)` | Same, recording a `Diagnostic` on failure. |
| `deinit()` | Free the owned arena. Call exactly once. |

Matching methods mirror the compile-time API but return untyped results:

| Method | Description |
|---|---|
| `isMatch(input) bool` | True when the pattern matches anywhere. |
| `match(input) ?Range` | Full-input match. |
| `search(input) ?Range` / `find(input) ?Range` | Leftmost match. |
| `findFrom(input, start) ?Range` | Leftmost match at or after `start`. |
| `findAt(input, start) ?Range` | Match exactly at `start`. |
| `findCaptures(input, caps) MatchError!?Range` | Leftmost match, writing all capture spans into `caps`. |
| `matchCaptures(input, caps) MatchError!?Range` | Full match with capture spans. |
| `findCapturesFrom(input, start, caps) MatchError!?Range` | Like `findCaptures`, from `start`. |
| `captureCount() usize` | Number of groups including group 0. |
| `captureIndex(name) ?usize` / `captureName(group) ?[]const u8` | Name/number mapping. |
| `findAll(input) Iter` | Iterator over successive matches (`?Range`). |
| `findAllCaptures(input, caps) MatchError!CapturesIter` | Iterator over successive matches with capture spans (`?CaptureView`). |
| `captureView(input, caps) CaptureView` | Null-safe view over capture slots (see below). |
| `replaceAll(allocator, input, replacement) ![]u8` | Replace every match; `$0`–`$9`, `${name}`, `$$` in the template. |

`caps` for the `*Captures` methods is a `[]usize` of
`2 * captureCount()` entries: `caps[2*i]` and `caps[2*i+1]` are the start
and end of group `i`. These methods return `error.CapturesBufferTooSmall`
when the buffer cannot hold every group — this is distinct from "no
match", which is reported as `null`.

### `CaptureView`

An untyped, null-safe view over capture slots — the runtime counterpart
of `Match`. Raw capture slots use an internal sentinel for groups that
did not participate in the match; `CaptureView` translates those to
`null` and resolves named groups:

| Method | Description |
|---|---|
| `slice() []const u8` / `range() Range` | The whole match (group 0). |
| `start() usize` / `end() usize` | Byte offsets of the whole match. |
| `capture(index) ?[]const u8` | Group `index`; `null` for unset or out-of-range groups. |
| `named(name) ?[]const u8` / `namedRuntime(name) ?[]const u8` | Named group. |
| `captureCount() usize` | Number of groups including group 0. |

```zig
var caps: [6]usize = undefined;
if (try re.findCaptures(input, &caps)) |range| {
    const view = re.captureView(input, &caps);
    const word = view.named("word").?;
    _ = range;
}
```

### `Range`

```zig
pub const Range = struct {
    start: usize,
    end: usize,
    pub fn len(self: Range) usize;
    pub fn slice(self: Range, input: []const u8) []const u8;
};
```

## `Options`

Passed to `regexWith` or `compileRuntime`:

```zig
pub const Options = struct {
    /// ASCII case-insensitive matching, like a leading `(?i)`.
    case_insensitive: bool = false,
    /// `^` and `$` match at line boundaries. Equivalent to `(?m)`.
    multiline: bool = false,
    /// `.` also matches `\n`. Equivalent to `(?s)`.
    dotall: bool = false,
    /// Ignore unescaped whitespace and `#` comments outside classes. `(?x)`.
    extended: bool = false,
    /// Reject patterns whose compiled program exceeds this many
    /// instructions; protects against hostile patterns such as
    /// `a{1000000000}`. Zero means the engine default.
    max_instructions: u32 = 0,
};
```

Every flag can also be toggled inline — globally `(?i)` or scoped
`(?i:...)` — and inline flags override the option for their scope.

## Errors and diagnostics

The compile-time path reports invalid patterns as compile errors. The
runtime path returns `zcre.CompileError`:

```zig
pub const CompileError = error{
    OutOfMemory,
    InvalidPattern,
    PatternTooComplex, // exceeded max_instructions / engine default budget
};
```

`compileRuntimeDiag` additionally fills a `Diagnostic`:

```zig
pub const Diagnostic = struct {
    offset: usize = 0,                    // byte offset into the pattern
    message: []const u8 = "invalid pattern",
};
```

## Constants

| Name | Value |
|---|---|
| `zcre.version` | `"0.1.0"` |
