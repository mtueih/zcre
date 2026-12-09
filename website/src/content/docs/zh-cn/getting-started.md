---
title: 快速上手
description: 安装 zcre、编译第一个模式，并选择合适的匹配 API。
---

zcre 需要 **Zig 0.17.0 或更新版本**。CI 固定使用项目的 `minimum_zig_version`
（`0.17.0`）；本地开发可以使用更新版本（例如 0.17.1）。zcre 是平台无关的
Zig 代码。默认按字节匹配；`(*UTF)` 模式追加码点匹配。

## 添加依赖

在 `build.zig.zon` 中：

```zig
.dependencies = .{
    .zcre = .{ .path = "../zcre" },
},
```

然后在 `build.zig` 中引入模块：

```zig
const zcre = b.dependency("zcre", .{
    .target = target,
    .optimize = optimize,
}).module("zcre");

exe.root_module.addImport("zcre", zcre);
```

将 `../zcre` 替换为本地检出路径，或使用包 URL 与哈希值引用已发布的版本。

## 编译期模式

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

`regex` 返回一个零大小类型，其模式在 comptime 编译；`regexWith(pattern,
options)` 设置编译选项。主要方法：

| 方法 | 行为 |
|---|---|
| `isMatch(input)` | 模式是否在输入中出现 |
| `search(input)` / `find(input)` | 最左匹配与类型化捕获 |
| `match(input)` | 全输入匹配与类型化捕获 |
| `findFrom(input, start)` / `findAt(input, start)` | 从偏移开始搜索 / 在偏移处匹配 |
| `findAll(input)` | 迭代所有命中 |
| `replaceAll(allocator, input, replacement)` | 按 `$0`…`$9`、`${name}`、`$$` 替换 |

捕获组可通过 `m.get(1)`、`m.named("year")` 或 `m.capture(index)` 访问；
结果还提供 `slice()`、`start()`、`end()` 与 `range()`。

## 运行期模式

```zig
var re = try zcre.compileRuntime(allocator, "(?<word>\\w+)", .{});
defer re.deinit();

if (re.find("hello world")) |range| {
    const text = range.slice("hello world");
    _ = text;
}
```

`RuntimeRegex` 在 arena 中持有编译数据，使用完必须 `deinit`。
`compileRuntimeDiag` 在编译失败时给出诊断信息与模式内偏移。

常见任务的可直接套用写法见[实用示例](../cookbook/)。

完整的函数、方法与类型清单见 [API 参考](../api/)。
