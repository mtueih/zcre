---
title: API 参考
description: zcre 公共 API 完整参考 —— 编译期 Regex、RuntimeRegex、Match、Options 与错误处理。
---

zcre 的公共 API 位于 `zcre` 模块（`src/root.zig`），分为共享同一套
解析器与编译器的两条路径：

- **编译期** —— `zcre.regex(...)` 返回零大小类型的值，编译后的程序
  存于类型级常量中。这是主要的、零分配的路径。
- **运行时** —— `zcre.compileRuntime(...)` 返回持有 arena 的
  `RuntimeRegex`，用于运行时才知晓的模式。

## 在项目中引入 zcre

```zig
// build.zig
const zcre = b.dependency("zcre", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zcre", zcre.module("zcre"));
```

```zig
const zcre = @import("zcre");
```

## 编译期 API

### 编译模式

| 函数 | 说明 |
|---|---|
| `zcre.regex(pattern)` | 以默认选项编译 `pattern`，返回零大小的 `Regex` 值。 |
| `zcre.regexWith(pattern, options)` | 同上，但指定 `Options`。 |
| `zcre.Regex(pattern, options)` | 底层泛型类型，可用于函数签名。 |

```zig
const re = zcre.regex("(?<year>\\d{4})-(?<month>\\d{2})");
const ci = zcre.regexWith("^ok$", .{ .case_insensitive = true });
```

模式编译失败是调用处的**编译错误**——这条路径上没有错误联合类型。

### 一次性便捷函数

用于单次匹配的便捷封装：

| 函数 | 返回 |
|---|---|
| `zcre.match(pattern, input)` | `bool` —— 整个输入必须匹配。 |
| `zcre.search(pattern, input)` | `bool` —— 在任意位置匹配。 |
| `zcre.isMatch(pattern, input)` | `search` 的别名。 |
| `zcre.find(pattern, input)` | `?Match` —— 最左匹配及其捕获。 |
| `zcre.matchWithCaptures(pattern, input)` | `?Match` —— 全串匹配及其捕获。 |
| `zcre.replaceAll(pattern, allocator, input, replacement)` | `![]u8` —— 替换所有匹配。 |
| `zcre.MatchType(pattern, options)` | 某模式产生的 `Match` 类型。 |

```zig
if (zcre.match("\\d{4}-\\d{2}-\\d{2}", "2026-11-28")) { ... }
const flat = try zcre.replaceAll("\\s+", alloc, "a  b   c", " ");
```

### `Regex` 方法

| 方法 | 说明 |
|---|---|
| `isMatch(input) bool` | 模式在输入任意位置匹配则为真。 |
| `match(input) ?Match` | 全串匹配，带捕获。 |
| `search(input) ?Match` | 最左匹配，带捕获。 |
| `find(input) ?Match` | `search` 的别名。 |
| `findFrom(input, start) ?Match` | 从 `start` 起的最左匹配。 |
| `findAt(input, start) ?Match` | 恰好在 `start` 处匹配（不搜索）。 |
| `captureIndex(name) ?usize` | 命名分组的组号。 |
| `captureName(group) ?[]const u8` | 分组的名称（若有）。 |
| `findAll(input) Matches` | 遍历所有连续匹配的迭代器。 |
| `replaceAll(allocator, input, replacement) ![]u8` | 替换所有匹配；模板支持 `$0`–`$9`、`${name}`、`$$`。 |

类型还暴露 comptime 常量：`pattern_bytes`、`group_count`、
`capture_count`、`capture_slot_count` 与 `program`（编译后的字节码
视图）。

```zig
const re = zcre.regex("\\d+");
var it = re.findAll("a1b22c333");
while (it.next()) |m| std.debug.print("{s}\n", .{m.slice()});
// 1, 22, 333
```

以上所有方法同样可以在 **comptime 求值**期间使用——在 `comptime`
块中匹配不会带来任何运行时开销。

## `Match`

带类型的匹配结果；分组数量是类型的一部分，因此越界的 comptime
下标会在编译期报错。

| 方法 | 说明 |
|---|---|
| `slice() []const u8` | 整个匹配（第 0 组）。 |
| `start() usize` / `end() usize` | 整个匹配的字节偏移。 |
| `range() Range` | 整个匹配的 `{ start, end }`。 |
| `capture(index) ?[]const u8` | 第 `index` 组（运行时边界检查；未参与的分组返回 `null`）。 |
| `get(index) ?[]const u8` | 第 `index` 组（comptime 边界检查）。 |
| `named(name) ?[]const u8` | 命名分组（comptime 名称）。 |
| `namedRuntime(name) ?[]const u8` | 命名分组（运行时名称）。 |
| `captureCount() usize` | 含第 0 组在内的分组总数。 |
| `all() [group_count + 1]?[]const u8` | 全部分组组成的数组。 |

未参与匹配的可选分组（例如 `(a)(b)?` 匹配 `"a"` 时的第 2 组）返回
`null`，而不是空切片。

## 运行时 API

### `RuntimeRegex`

```zig
var diag: zcre.Diagnostic = .init();
var re = try zcre.compileRuntimeDiag(allocator, pattern, .{}, &diag);
defer re.deinit();
```

| 函数 / 方法 | 说明 |
|---|---|
| `zcre.compileRuntime(allocator, pattern, options)` | 运行时编译；返回 `CompileError!RuntimeRegex`。 |
| `zcre.compileRuntimeDiag(allocator, pattern, options, diag)` | 同上，失败时记录 `Diagnostic`。 |
| `deinit()` | 释放持有的 arena。恰好调用一次。 |

匹配方法与编译期 API 对应，但返回无类型的结果：

| 方法 | 说明 |
|---|---|
| `isMatch(input) bool` | 模式在输入任意位置匹配则为真。 |
| `match(input) ?Range` | 全串匹配。 |
| `search(input) ?Range` / `find(input) ?Range` | 最左匹配。 |
| `findFrom(input, start) ?Range` | 从 `start` 起的最左匹配。 |
| `findAt(input, start) ?Range` | 恰好在 `start` 处匹配。 |
| `findCaptures(input, caps) MatchError!?Range` | 最左匹配，把全部捕获区间写入 `caps`。 |
| `matchCaptures(input, caps) MatchError!?Range` | 全串匹配，并写入捕获区间。 |
| `findCapturesFrom(input, start, caps) MatchError!?Range` | 同 `findCaptures`，但从 `start` 开始。 |
| `captureCount() usize` | 含第 0 组在内的分组总数。 |
| `captureIndex(name) ?usize` / `captureName(group) ?[]const u8` | 名称与组号互查。 |
| `findAll(input) Iter` | 遍历连续匹配的迭代器（`?Range`）。 |
| `findAllCaptures(input, caps) MatchError!CapturesIter` | 带捕获区间遍历连续匹配的迭代器（`?CaptureView`）。 |
| `captureView(input, caps) CaptureView` | 捕获槽位的 null 安全视图（见下）。 |
| `replaceAll(allocator, input, replacement) ![]u8` | 替换全部匹配；模板支持 `$0`–`$9`、`${name}`、`$$`。 |

`*Captures` 系列方法的 `caps` 是长度为 `2 * captureCount()` 的
`[]usize`：`caps[2*i]` 与 `caps[2*i+1]` 分别是第 `i` 组的起点与
终点。当缓冲区装不下全部分组时，这些方法返回
`error.CapturesBufferTooSmall`——它与"无匹配"（返回 `null`）是
两种不同的结果。

### `CaptureView`

捕获槽位的无类型、null 安全视图——运行期版本的 `Match`。原始
捕获槽位用内部哨兵值表示未参与匹配的分组；`CaptureView` 会把它们
翻译成 `null`，并支持按名称查分组：

| 方法 | 说明 |
|---|---|
| `slice() []const u8` / `range() Range` | 整个匹配（第 0 组）。 |
| `start() usize` / `end() usize` | 整个匹配的字节偏移。 |
| `capture(index) ?[]const u8` | 第 `index` 组；未匹配或越界时为 `null`。 |
| `named(name) ?[]const u8` / `namedRuntime(name) ?[]const u8` | 具名分组。 |
| `captureCount() usize` | 含第 0 组在内的分组总数。 |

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

传给 `regexWith` 或 `compileRuntime`：

```zig
pub const Options = struct {
    /// ASCII 大小写不敏感匹配，相当于前置 `(?i)`。
    case_insensitive: bool = false,
    /// `^` 与 `$` 匹配行边界。相当于 `(?m)`。
    multiline: bool = false,
    /// `.` 也匹配 `\n`。相当于 `(?s)`。
    dotall: bool = false,
    /// 忽略字符类之外未转义的空白与 `#` 注释。相当于 `(?x)`。
    extended: bool = false,
    /// 编译后程序指令数超过此值则拒绝该模式；可防御
    /// `a{1000000000}` 之类的恶意模式。0 表示使用引擎默认值。
    max_instructions: u32 = 0,
};
```

每个标志也都可以在模式内联切换——全局 `(?i)` 或局部 `(?i:...)`，
内联标志在其作用域内覆盖选项。

## 错误与诊断

编译期路径将非法模式报告为编译错误。运行时路径返回
`zcre.CompileError`：

```zig
pub const CompileError = error{
    OutOfMemory,
    InvalidPattern,
    PatternTooComplex, // 超过 max_instructions / 引擎默认预算
};
```

`compileRuntimeDiag` 还会填充一个 `Diagnostic`：

```zig
pub const Diagnostic = struct {
    offset: usize = 0,                    // 模式中的字节偏移
    message: []const u8 = "invalid pattern",
};
```

## 常量

| 名称 | 值 |
|---|---|
| `zcre.version` | `"0.1.0"` |
