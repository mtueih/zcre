---
title: 实用示例
description: 可直接套用的 zcre 示例：验证、提取、遍历、替换、旗标与运行时模式。
---

这些示例只使用公开的 `zcre` API，与应用程序中的实际用法一致。完整函数与类型
清单见 [API 参考](../api/)；模式语法见 [语法参考](../syntax/)。

## 验证整个输入

输入必须从头到尾都匹配时，使用 `match()`。

```zig
const zcre = @import("zcre");

const is_date = zcre.match("\\d{4}-\\d{2}-\\d{2}", "2026-11-30");
// true

const is_date_with_prefix = zcre.match("\\d{4}-\\d{2}-\\d{2}", "date: 2026-11-30");
// false
```

模式只要在输入任意位置出现即可时，使用 `search()` 或 `isMatch()`。

## 提取命名字段

将可复用的表达式编译一次，再按名称读取捕获组。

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

`m.get(1)` 是按编号读取分组的 comptime 下标形式；未参与匹配的可选分组返回
`null`。

## 遍历所有匹配

`findAll()` 返回一个轻量迭代器。它会在零宽匹配后安全前进，不会无限循环。

```zig
const zcre = @import("zcre");

const number = zcre.regex("\\d+");
var matches = number.findAll("a1b22c333");

while (matches.next()) |m| {
    // m.slice() 依次是 "1"、"22"、"333"。
    _ = m.slice();
}
```

## 使用捕获组替换文本

`replaceAll()` 支持 `$0` 到 `$9`、`${name}` 与 `$$`。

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

// rewritten 为 "30/11/2026"。
```

## 搜索按行组织的文本

希望 `^` 与 `$` 分别匹配每一行的边界时，启用 multiline 模式。选项与模式一样，
都在 comptime 已知。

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

等价的内联写法是 `(?m)^ERROR: (?<message>.*)$`。

## 编译用户提供的模式

只有运行时才能得知模式时，使用 `compileRuntimeDiag()`。`RuntimeRegex`
拥有编译后的程序，使用后必须 `deinit`。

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

模式非法时，返回的 `CompileError` 表示编译失败；`diagnostic.offset` 与
`diagnostic.message` 给出出错位置和原因。

## 如何选择入口

| 需求 | 使用 |
|---|---|
| 判断整个输入是否匹配 | `zcre.match(pattern, input)` |
| 判断子串是否匹配 | `zcre.search(pattern, input)` 或 `isMatch()` |
| 获取一个匹配及其捕获 | `zcre.regex(pattern).search(input)` |
| 获取所有匹配 | `regex.findAll(input)` |
| 重写文本 | `zcre.replaceAll(...)` 或 `regex.replaceAll(...)` |
| 模式只在运行时才知道 | `zcre.compileRuntime(...)` |

模式是字符串字面量时，优先使用编译期 API：非法语法会在编译时暴露，运行时也不
需要构造或析构成本。
