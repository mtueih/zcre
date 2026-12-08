---
title: 兼容性
description: zcre 与 PCRE2 的兼容性策略——语法支持矩阵、字节模式与 Unicode 模式，以及编译期与运行期 API 的差异。
---

zcre 有两条独立衡量的兼容轴线：

- **语法与功能以 PCRE2 10.49 为基准。** 目标是完整支持 PCRE2 10.49 的
  模式语法以及同等的功能集——匹配、捕获、迭代、替换等等。**没有任何语法
  被设计性排除**：凡是 zcre 尚未支持的 PCRE2 构造，都会响亮地失败（返回
  带字节偏移量的编译错误）而不是产生不同的行为，该构造只是下方矩阵中尚未
  完成的工作。差分测试套件（`tests/differential-tests/differential.py`）
  现在以锚定版本的手工语法目录为中心，保留未支持语法的显式跳过占位，并用
  确定性的自动生成语料补充覆盖。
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

- 字面量、`.`、字符类、区间、否定、POSIX 类 `[[:digit:]]`（含 BSD
  `[[:<:]]` / `[[:>:]]` 词边界）
- 贪婪、懒惰与占有量词 `*`、`+`、`?`、`{m,n}`
- 编号、非捕获与命名分组（`(?<name>...)`、`(?P<name>...)`）
- 按左优先（Perl）语义的交替
- 编号与命名反向引用（`\1`、`\g{1}`、`\g<1>`、`\g'1'`、`\k<name>`、
  `\g{name}`、`(?P=name)`），相对形式（`\g{-1}`、`\g{+1}`），以及
  `\8`/`\9` 的八进制/反向引用判定规则
- 正/负向前行环视；正/负向的定宽或变宽后行环视
- 原子组 `(?>...)`，含非原子前瞻（`(?*...)` / `(*napla:...)`）
- 递归 `(?R)`、`(?0)`、`(?n)`、命名子程序调用 `(?&name)`、`(?P>name)`
  与 Oniguruma 风格 `\g<name>` / `\g'name'`，以及 `(?(DEFINE)...)` 形式的
  子程序定义
- 条件组：`(?(n)...)`、`(?(<name>)...)`、`(?(R)...)`、断言条件与
  `VERSION` 条件
- 回溯控制动词：`(*ACCEPT)` `(*FAIL)` `(*COMMIT)` `(*PRUNE)` `(*SKIP)`
  `(*THEN)` 与带名称的 `(*MARK:name)` / `(*SKIP:name)`
- 分支重置组 `(?|...)`
- `\K` 匹配起点重置
- `(?J)` 下允许重复的捕获组名
- 内联旗标 `i` `m` `s` `x` `xx` `U` `n`，作用域或"重置后启用"形式
  （`(?i:...)`、`(?^)`、`(?^:...)`）
- 锚点 `^` `$` `\A` `\z` `\Z` `\G`，词边界 `\b` / `\B`
- `\d` `\w` `\s` `\h` `\v` 及其否定，`\Q...\E`（含字符类内部），`\x`
  `\u` `\U` `\o{}` `\N{U+hhhh}`，`\cX`，`\0`，`\R`，`\N`
- Unicode 属性转义 `\p{...}` / `\P{...}`（通用类别、文字系统、扩展
  文字系统 `scx:`、二元属性、Bidi 类别）与字素簇 `\X`——仅在 UTF 模式
  （`(*UTF)` 或 `Options.utf`）下可用
- `(*UTF)` / `(*UCP)` 模式开关；`(*UCP)` 下 `\w`、`\d`、`\s`、`\b` 与
  大小写不敏感匹配使用 Unicode 语义
- 换行约定：`(*CR)`、`(*LF)`、`(*CRLF)`、`(*ANYCRLF)`、`(*ANY)`、
  `(*NUL)`，以及 `\R` 的 `(*BSR_ANYCRLF)` / `(*BSR_UNICODE)`
- 模式起始项：`(*NOTEMPTY)`、`(*NO_START_OPT)`、`(*LIMIT_MATCH=...)`
  等相关选项
- Callout `(?C)` / `(?C123)` / `(?C"name")`——在运行期路径通过
  `RuntimeRegex.setCallout` 支持；编译期路径静默忽略（comptime 下无法
  调用用户函数）
- 非原子后行 `(?*<=...)` / `(*naplb:...)`

### 尚未支持

解析器目前以明确错误拒绝的构造。这是通往完整 **PCRE2 10.49** 语法支持路上的
**剩余工作清单，不是设计排除清单**：

| 构造 | 说明 |
|---|---|
| `[[.name.]]` | POSIX 核对元素——PCRE2 10.49 自身也拒绝（error 113），zcre 行为一致 |
| `[[=name=]]` | POSIX 等价类——PCRE2 10.49 自身也拒绝（error 113），zcre 行为一致 |

PCRE2 语法中的其余内容要么已列入上方[已支持](#已支持)，要么被作为
兼容性空操作接受（例如模式起始的 `(*NO_AUTO_POSSESS)`、`(*NO_START_OPT)`
与 `(*LIMIT_...)` 项均被识别；zcre 的优化器使其中大部分无关紧要，因此
它们不改变行为）。

## Unicode 与字节模式

zcre 默认按**字节**匹配。未开启 UTF 模式的模式将主体与模式都视为字节流，
因此部分已支持的构造在非 ASCII 输入上与 PCRE2 行为不同：

- `\w`、`\b`、`\d` 与大小写不敏感匹配使用 ASCII 语义；对 UTF-8 文本，
  PCRE2（UTF 模式下）匹配的是 Unicode 感知的等价物。
- `.` 与字符类一次只消费一个字节：字符类可以匹配多字节字符的单个字节，
  这在 PCRE2 的 UTF 模式下永远不会发生。

要启用 Unicode 感知匹配，在模式开头使用 `(*UTF)`，或设置 `Options.utf`
（`z.regexWith(pattern, .{ .utf = true })` 与
`z.compileRuntime(alloc, pattern, .{ .utf = true })`）：

- `.` 与字符类按**码点**匹配；字面量与类区间 Unicode 感知。
- `\w`、`\d`、`\s`、`\b` 与大小写不敏感匹配默认与字节模式相同的 ASCII
  语义；**同时**开启 `(*UCP)` 时改用 Unicode 属性。
- Unicode 属性转义（`\p{...}`、`\P{...}`）与字素簇（`\X`）仅在 UTF 模式
  下可用；字节模式下使用会产生编译错误。
- `\X` 是 Unicode[字素簇规则](https://www.unicode.org/reports/tr29/)
  定义的"字素簇"：基础字符加附加组合符、ZWJ 表情序列、区域指示符对
  都算一个。
- `\N{U+hhhh}` 按值转义码点；`0xFF` 以上的 `\x{hhhh}` 按码点接受。

当前默认仍是面向字节的匹配；随着 UTF/UCP 使用面扩大，这一节会持续缩小。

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
| 替换 | `replaceAll(allocator, input, replacement)`——与编译期相同的 `$0`…`$9`、`${name}`、`$$` 模板 | `replaceAll(allocator, input, replacement)`——同一模板 |
| 一次性便捷函数 | `zcre.match` / `zcre.search` / `zcre.find` / `zcre.replaceAll` 自由函数 | 无——需先构造 `RuntimeRegex` |
| comptime 求值中匹配 | 支持 | 不适用 |
| 匹配期间的内存 | 无——静态模式即使运行时也不需要分配器 | 每次匹配从保存的分配器获取临时内存 |
| Unicode 选项 | `Options.utf`、`Options.ucp`、`Options.newline`、`Options.ungreedy`、`Options.no_auto_capture`、`Options.dup_names`、`Options.extended_more`、`Options.bsr_anycrlf` | 相同字段；`Flags.fromOptions` 将其解析为解析器的工作旗标集 |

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
