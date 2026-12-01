---
title: 兼容性
description: zcre 与 PCRE2 的兼容性策略——语法支持矩阵、当前面向字节的行为，以及编译期与运行期 API 的差异。
---

zcre 有两条独立衡量的兼容轴线：

- **语法与功能以 PCRE2 为基准。** 目标是完整支持 PCRE2 的模式语法以及
  同等的功能集——匹配、捕获、迭代、替换等等。**没有任何语法被设计性
  排除**：凡是 zcre 尚未支持的 PCRE2 构造，都会响亮地失败（返回带字节
  偏移量的编译错误）而不是产生不同的行为，该构造只是下方矩阵中尚未完成
  的工作。差分测试套件（`tests/differential-tests/differential.py`）在
  每次 CI 推送时用数千个自动生成的模式将 zcre 与 PCRE2 直接对比，为此
  提供保障。
- **API 设计同样以 PCRE2 为参考。** zcre 提供的方法集合对应 PCRE2 的
  能力——搜索、全匹配、捕获提取、迭代、替换。PCRE2 是*有哪些能力、
  行为如何*的参考；而具体的签名与命名则站在 Zig 语言的角度选择最合适的
  方案：Zig 没有函数重载，因此相近的变体使用不同的名字（`findFrom` /
  `findAt`）；显式分配器与调用者提供的捕获缓冲区取代 PCRE2 的 context
  与 match-data 对象。PCRE2 告诉 zcre 要提供什么，Zig 决定每个签名
  长什么样。

## PCRE2 语法支持矩阵

一份矩阵同时覆盖编译期与运行期两条路径。这是结构性事实，不是巧合：
两条路径调用同一个解析器和同一个编译器（`src/parser.zig` →
`src/compiler.zig`），并按模式分派给同一对引擎（Pike VM / 有界回溯）。
因此两条路径的语法支持今天完全一致，并预计随新语法落地继续保持一致——
一个构造实现一次，两条路径同时获得支持。唯一可能的分裂情形是某个构造
本质上需要运行期信息（预计只有需要回调的 callout）；若真的发生，会
记录在下方的 API 差异表中。

### 已支持

[语法参考](/zh-cn/syntax/)页面上列出的全部内容，特别是：

- 字面量、`.`、字符类、区间、否定、POSIX 类 `[[:digit:]]`
- 贪婪、懒惰与占有量词 `*`、`+`、`?`、`{m,n}`
- 编号、非捕获与命名分组（`(?<name>...)`、`(?P<name>...)`）
- 按左优先（Perl）语义的交替
- 编号与命名反向引用（`\1`、`\g{1}`、`\g<1>`、`\g'1'`、`\k<name>`、
  `\g{name}`、`(?P=name)`）
- 正/负向前行环视，定宽的正/负向后行环视
- 原子组 `(?>...)`
- 内联旗标 `i` `m` `s` `x`，全局或作用域形式（`(?i:...)`）
- 锚点 `^` `$` `\A` `\z` `\Z` `\G`，词边界 `\b` / `\B`
- `\d` `\w` `\s` `\h` `\v` 及其否定，`\Q...\E`，`\x` `\u` `\U` `\o{}`，
  `\cX`，`\0`，`\R`，`\N`

### 尚未支持

解析器目前以明确错误拒绝的构造。这是通往完整 PCRE2 语法支持路上的
**剩余工作清单，不是设计排除清单**：

| 构造 | 说明 |
|---|---|
| `\p{...}`、`\P{...}` | Unicode 属性——除下文面向字节的匹配外，还需引入 Unicode 表 |
| `\X`、`\C` | 字素簇；单码元匹配 |
| `(*UTF)`、`(*UCP)` | UTF/UCP 模式 |
| `\g{-1}`、`\g{-n}` | 相对反向引用 |
| `\N{U+hhhh}` | 另一种码点转义 |
| 类内 `\Q...\E` | 目前仅在 `[...]` 内被拒绝 |
| `(?|...)` | 分支重置组 |
| `(?J)` | 允许重复的捕获组名 |
| `\K` | 匹配重置——仅回溯引擎 |
| `(?R)`、`(?0)`、`(?1)`、`(?&name)`、`(?P>name)` | 递归与子程序调用——仅回溯引擎 |
| `(?(n)...)`、`(?(<name>)...)`、`(?(R)...)` | 条件表达式——仅回溯引擎 |
| `(*ACCEPT)` `(*FAIL)` `(*COMMIT)` `(*PRUNE)` `(*SKIP)` `(*THEN)` `(*MARK:name)` | 回溯控制动词——仅回溯引擎 |
| `(*CR)` `(*LF)` `(*CRLF)` `(*ANY)` `(*ANYCRLF)` `(*BSR_ANYCRLF)` | 换行约定 |
| `(?xx)` | 扩展自由格式旗标 |
| `(?C...)` | Callout——需要回调 API，预计为仅运行期，是唯一可能让编译期路径落后的构造 |

Callout 行之上的构造只需要回溯引擎，而回溯引擎由两条路径共用——包含
它们的模式会像今天的反向引用一样自动绕过 Pike VM。

### 当前的面向字节行为

zcre 目前按字节匹配，因此部分已支持的构造在非 ASCII 输入上与 PCRE2
行为不同：

- `\w`、`\b`、`\d` 与大小写不敏感匹配使用 ASCII 语义；对 UTF-8 文本，
  PCRE2（UTF 模式下）匹配的是 Unicode 感知的等价物。
- `.` 与字符类一次只消费一个字节：字符类可以匹配多字节字符的单个字节，
  这在 PCRE2 的 UTF 模式下永远不会发生。
- 后行环视必须是定宽字节（PCRE2 允许变长）。
- `\h` 与 `\v` 覆盖字节区间，而非 PCRE2 UTF 模式下的完整 Unicode 范围。

这些反映的是实现当前到达的程度，不是永久取舍；随着 UTF 模式与 Unicode
属性落地，上述分歧将逐步收敛到零。

## 编译期与运行期 API 的差异

两条路径共用同一个解析器和同一对引擎，因此**语法支持完全一致**。差异
只在于模式*何时*编译以及结果*如何*返回：

| 方面 | 编译期（`zcre.regex`） | 运行期（`zcre.compileRuntime`） |
|---|---|---|
| 模式来源 | 必须在编译期确定 | 任意运行期字符串 |
| 编译失败 | 调用处直接编译错误——无错误联合 | 返回 `CompileError`；`compileRuntimeDiag` 额外填充 `Diagnostic`（偏移量 + 消息） |
| 正则值 | 零大小的值；所有数据都在类型级常量中 | 持有 arena 的 `RuntimeRegex`；用完后调用 `deinit()` |
| 匹配结果 | 类型化的 `Match`——组数量是类型的一部分，`get()` 在 comptime 做边界检查，`named()` 接受编译期名称 | `?Range` 加调用者提供的 `caps` 缓冲区；`captureView(input, caps)` 提供空安全的 `CaptureView` |
| 捕获存储 | 随匹配结果内联返回；零分配 | 调用者分配 `[]usize`，容量为 `2 * captureCount()`；缓冲区不足时返回 `error.CapturesBufferTooSmall`，而不是掩盖问题 |
| 迭代 | `findAll(input)` 产出 `Match` 值 | `findAll(input)` 产出 `?Range`；`findAllCaptures(input, caps)` 产出复用同一缓冲区的 `CaptureView` |
| 一次性便捷函数 | `zcre.match` / `zcre.search` / `zcre.find` / `zcre.replaceAll` 自由函数 | 无——需先构造 `RuntimeRegex` |
| comptime 求值中匹配 | 支持 | 不适用 |
| 匹配期间的内存 | 无——静态模式即使运行时也不需要分配器 | 每次匹配从保存的分配器获取临时内存 |

两侧的方法名刻意保持一致（`isMatch`、`match`、`search`/`find`、
`findFrom`、`findAt`、`findAll`、`replaceAll`、`captureIndex`、
`captureName`），代码可以在两条路径之间以最小改动迁移——差异只在结果
类型上。

```zig
// 编译期：类型化结果，全程无分配器。
const re = zcre.regex("(?<year>\\d{4})-(?<month>\\d{2})");
if (re.search("released 2026-11-28")) |m| {
    const year = m.named("year").?; // 编译期名称查找
    _ = year;
}

// 运行期：相同的方法，非类型化区间 + 调用者拥有的捕获槽位。
var rt = try zcre.compileRuntime(alloc, "(?<year>\\d{4})-(?<month>\\d{2})", .{});
defer rt.deinit();
var caps: [6]usize = undefined;
if (try rt.findCaptures("released 2026-11-28", &caps)) |_| {
    const view = rt.captureView("released 2026-11-28", &caps);
    const year = view.named("year").?; // 运行期安全，依然零分配
    _ = year;
}
```
