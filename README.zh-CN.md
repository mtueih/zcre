<div align="right">

[English](README.md) | **简体中文**

</div>

# zcre

[![功能测试](https://github.com/mtueih/zcre/actions/workflows/functional-tests.yml/badge.svg)](https://github.com/mtueih/zcre/actions/workflows/functional-tests.yml)
[![差分测试](https://github.com/mtueih/zcre/actions/workflows/differential-tests.yml/badge.svg)](https://github.com/mtueih/zcre/actions/workflows/differential-tests.yml)
[![基准测试](https://github.com/mtueih/zcre/actions/workflows/benchmark-tests.yml/badge.svg)](https://github.com/mtueih/zcre/actions/workflows/benchmark-tests.yml)



**zcre**（Zig Comptime Regular Expressions）是一个 PCRE 风格的
Zig 正则表达式库。传给 `zcre.regex` 的模式在 comptime 阶段完成解析与编译；
编译结果既可以在运行时使用，也可以在 comptime 求值中使用。对于只能在运行时
确定的模式，则提供 `RuntimeRegex`。默认按字节匹配；`(*UTF)` 模式追加码点匹配、
Unicode 属性转义与字素簇。



## 为什么选择 zcre

- **编译期编译，零运行时开销。** 静态模式是一个零大小类型的值，所有程序数据
  都保存在类型级常量中：不需要分配器、不需要构造、也不需要析构。
- **实用的 PCRE 语义。** 普通模式由 Pike VM 执行，保持 leftmost-first（Perl）
  优先级语义；线性引擎无法表达的结构——反向引用、原子组、占有量词、可匹配
  空串的无界循环——则回退到一个有界回溯引擎，并保持 PCRE 的捕获语义。
- **以 PCRE2 10.49 为基准做差分验证。** 差分测试套件（`tests/differential-tests/differential.py`）
  以手工整理的语法目录为中心，并以确定性的自动生成语料补充。
                  <!-- differential-results:start -->
  差分测试锚定 **PCRE2 10.49**。当前整理出的语法矩阵覆盖 **17 个已支持**语法族，并将 **4 个构造**保留为显式跳过占位。CI 目前实际执行 **9,162 次对比，0 次不一致**。
  <!-- differential-results:end -->
- **与 CTRE 成对基准测试。** `tests/benchmark-tests/` 中的成对基准让两个引擎在同一个进程布局
  下运行完全相同的工作负载，并先校验双方命中数与校验和一致，再比较耗时。
  [CTRE](https://github.com/hanickadot/compile-time-regular-expressions) 是
  一个仅头文件的 C++20 编译期正则库；基准工具链锚定 v3.11.0（最新发行版），
  保证结果跨运行可比。

### 设计目标

- **PCRE2 是兼容性基准。** zcre 的目标是完整支持 PCRE2 的模式语法以及同等的
  功能集——匹配、捕获、迭代、替换。任何不支持的构造都会响亮地失败（返回带
  偏移量的编译错误），绝不产生行为上悄然的分歧。差分测试套件为此提供保障。
- **API 设计同样以 PCRE2 为参考。** zcre 提供的方法集合对应 PCRE2 的能力
  ——搜索、全匹配、捕获提取、迭代、替换。PCRE2 是*有哪些能力、行为如何*
  的参考；具体的签名与命名则站在 Zig 语言的角度选择最合适的方案（例如
  Zig 没有重载，相近的变体就使用不同的名字；显式分配器与调用者提供的
  缓冲区取代 PCRE2 的 context 对象）。
- **编译期优先，运行期补全。** 编译期与运行期模式共用同一个解析器、同一个
  编译器和同一对引擎，因此两者支持的语法完全相同——这是结构性保证，而非
  约定。若某个构造在 comptime 中确实难以实现，可以让运行期路径先行支持；
  [兼容性页面](https://zcre.pages.dev/zh-cn/compatibility/)记录了每个
  PCRE2 构造的支持状态，并罗列了编译期与运行期 API 的差异。

### 与 CTRE 的功能对比

依据 CTRE v3.x 文档。✅ = 支持，⚠️ = 部分支持，❌ = 不支持。

| 功能 | zcre | CTRE |
|---|:---:|:---:|
| 编译期模式编译 | ✅ | ✅ |
| comptime 求值期间完成匹配 | ✅ | ✅ |
| 运行期模式编译 | ✅ | ❌ |
| 编号与命名捕获组 | ✅ | ✅ |
| 前向环视（正/负向） | ✅ | ✅ |
| 非原子前瞻 | ✅ | ❌ |
| 定宽后行环视（正/负向） | ✅ | ❌ |
| 变宽后行环视 | ✅ | ❌ |
| 反向引用（编号、命名、相对） | ✅ | ❌ |
| 递归与子程序调用 | ✅ | ❌ |
| 条件组 | ✅ | ❌ |
| 回溯控制动词 | ✅ | ❌ |
| 分支重置组 `(?|...)` | ✅ | ❌ |
| 原子组 `(?>...)` | ✅ | ✅ |
| 占有量词（`*+`、`++`、`?+`） | ✅ | ✅ |
| POSIX 字符类，如 `[[:digit:]]` | ✅ | ❌ |
| 内联旗标 `i` `m` `s` `x` `xx` `U` `n`，含作用域形式 `(?i:...)` | ✅ | ⚠️ |
| 换行约定 `(*CR)` `(*CRLF)` `(*ANY)` 等 | ✅ | ❌ |
| 使用 `$1` / `${name}` 模板的全量替换 | ✅ | ❌ |
| 遍历所有命中的迭代器 | ✅ | ❌ |
| Unicode 属性 `\p{...}` / `\P{...}` | ✅（UTF 模式） | ⚠️ |
| 字素簇 `\X` | ✅（UTF 模式） | ⚠️ |
| `(*UTF)` / `(*UCP)` Unicode 模式 | ✅ | ❌ |

## 性能基准

性能数据是**由 CI 实时实测、与 CTRE 成对比较**得到的：
[基准测试工作流](.github/workflows/benchmark-tests.yml)会在 Linux、macOS、
Windows 三种运行器上重新测量完整的场景矩阵——**平台 × 语料密度 × 结果
用法**——并在每次推送到 `main` 后自动刷新下表。该工作流是信息性的：耗时
没有通过/失败阈值，不会因为 zcre 比 CTRE 快或慢而判定失败；只有当基准
程序完全跑不出数据时才会失败。正确性由功能 CI（测试套件 + PCRE2 差分
测试）单独保证，与这里无关。

<!-- benchmark-results:start -->
| platform | scenario | zcre (ms) | CTRE (ms) | zcre / CTRE |
|---|---|---:|---:|---:|
| macos-latest | bool-dense | 55 | 57 | 0.96 |
| macos-latest | captures-dense | 58 | 65 | 0.89 |
| macos-latest | bool-sparse | 68 | 100 | 0.68 |
| macos-latest | captures-sparse | 76 | 114 | 0.67 |
| ubuntu-latest | bool-dense | 26 | 18 | 1.44 |
| ubuntu-latest | captures-dense | 31 | 27 | 1.15 |
| ubuntu-latest | bool-sparse | 42 | 31 | 1.35 |
| ubuntu-latest | captures-sparse | 40 | 48 | 0.83 |
| windows-latest | bool-dense | 27 | 24 | 1.12 |
| windows-latest | captures-dense | 32 | 135 | 0.24 |
| windows-latest | bool-sparse | 41 | 47 | 0.87 |
| windows-latest | captures-sparse | 42 | 276 | 0.15 |

_Generated 2026-12-08T03:48Z · commit `9fa363a6` · full report: [benchmark-results.md](website/data/benchmark-results.md)_
<!-- benchmark-results:end -->

每个场景扫描 150 万行短文本（30 万行 × 5 轮）；耗时取多次运行的最优值，
且两个引擎扫描的语料逐字节一致。方法论、场景矩阵与复现步骤见官网的
[性能基准](https://zcre.pages.dev/benchmarks/)页面，该页面同时渲染各平台
最近一次 CI 运行的完整表格。

与此相对，上文中的**功能对比表**是平台无关的静态内容：它反映 zcre 支持的
语法与 CTRE 文档声明的能力，只在任一方变化时手工更新。功能正确性不依赖
CI 运行——它由差分测试套件确立，可随时用 `tests/differential-tests/differential.py` 在本地
复现。

## 项目官网

官网基于 [Astro](https://astro.build) +
[Starlight](https://starlight.astro.build) 构建，源码在 `website/`，通过
Cloudflare 的 Git 集成部署到 **Cloudflare Pages**，地址为
**[zcre.pages.dev](https://zcre.pages.dev)**——没有部署工作流，
Cloudflare 会在每次推送到 `main` 后自动重建。官网以英文与简体中文镜像
本文档，其“性能基准”页面直接渲染 `website/data/benchmark-results.md` 中的实时
CI 表格，基准测试工作流发布新数据后站点会自动刷新。

仪表板配置（Workers & Pages → Create → Pages → Connect to Git）：

- 生产分支：`main`
- 框架预设：Astro（或留空，使用下面手动设置）
- 根目录：`website`
- 构建命令：`pnpm run build`（Cloudflare 会自动识别 `pnpm-lock.yaml`；
  如未识别，可设置 PNPM_VERSION 变量，如 `12`）
- 输出目录：`dist`
- 环境变量：`SITE` = 项目的 `*.pages.dev` 地址（Cloudflare Pages 在域名
  根路径下服务站点，无需设置 base path）
- Build watch paths（可选）：`website/**`，
  避免无关提交触发重建

本地开发：

```text
cd website
pnpm install
pnpm run dev
```

## 快速上手

环境要求：Zig 0.17.0 或更新版本（CI 固定使用 `minimum_zig_version` 0.17.0；
本地开发可用更新版本）。zcre 是平台无关的
Zig 代码；匹配面向字节。

在 `build.zig.zon` 中添加依赖：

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

### 编译期模式

```zig
const zcre = @import("zcre");

pub fn main() void {
    const date = zcre.regex("(?<year>\\d{4})-(?<month>\\d{2})-(?<day>\\d{2})");
    if (date.search("released 2026-11-28")) |m| {
        const year = m.named("year").?;
        const whole_date = m.slice();
        _ = year;
        _ = whole_date;
    }
}
```

`regex` 返回一个零大小类型，其模式在 comptime 编译。需要设置编译选项时使用
`regexWith(pattern, options)`。主要匹配方法：

- `isMatch(input)` —— 模式是否在输入中出现
- `search(input)` / `find(input)` —— 最左匹配与类型化捕获
- `match(input)` —— 全输入匹配并返回类型化捕获
- `findFrom(input, start)` / `findAt(input, start)` —— 从某字节偏移开始
  搜索，或在某偏移处匹配
- `findAll(input)` —— 迭代所有命中
- `replaceAll(allocator, input, replacement)` —— 按 `$0`…`$9`、`${name}`、
  `$$` 模板替换所有命中

捕获组可通过 `m.get(1)`、`m.named("year")` 或 `m.capture(index)` 访问；结果
还提供 `slice()`、`start()`、`end()` 与 `range()`。

### 运行期模式

```zig
var re = try zcre.compileRuntime(allocator, "(?<word>\\w+)", .{});
defer re.deinit();

if (re.find("hello world")) |range| {
    const text = range.slice("hello world");
    _ = text;
}
```

`RuntimeRegex` 在 arena 中持有编译数据，使用完必须 `deinit`。其 `match` 与
`find` 返回字节区间；`matchCaptures` / `findCaptures` 可以填充调用方提供的
`2 * (captureCount())` 大小的字节偏移数组；缓冲区装不下全部分组时返回
`error.CapturesBufferTooSmall`，与"无匹配"（`null`）相区别。把填好的槽位
交给 `re.captureView(input, caps)` 可获得支持具名分组、null 安全的视图；
用 `findAllCaptures` 可在遍历匹配的同时拿到捕获组；`replaceAll` 则与编译期
API 使用相同的 `$0`…`$9`、`${name}`、`$$` 替换模板。`compileRuntimeDiag`
在编译失败时还会给出诊断信息与模式内偏移。

## 支持的语法

- 字面量、`.`、字符类与区间、否定字符类，以及 `[[:digit:]]` 等 POSIX 字符类，
  还有 BSD 词边界 `[[:<:]]` / `[[:>:]]`
- 贪婪、懒惰与占有形式的 `*`、`+`、`?` 以及 `{m}`、`{m,n}`、`{m,}`
- 编号捕获、非捕获组、交替分支，以及 `(?<name>...)` / `(?P<name>...)` 命名捕获
- 分支重置组 `(?|...)`；`(?J)` 下允许重复的捕获组名
- 编号反向引用（`\1`、`\g{1}`）、命名引用（`\k<name>`、`\g{name}`、
  `(?P=name)`）与相对引用（`\g{-1}`、`\g{+1}`）
- 正/负向前行环视，含非原子前瞻（`(?*...)` / `(*napla:...)`）；正/负向
  后行环视（定宽或变宽，但不能无界）
- 原子组 `(?>...)`
- 递归 `(?R)` / `(?0)`、绝对与相对子程序调用，以及 `(?(DEFINE)...)` 子程序定义
- 条件组：组号、命名、递归、断言与 `VERSION` 条件
- 回溯控制动词：`(*ACCEPT)`、`(*FAIL)`、`(*COMMIT)`、`(*PRUNE)`、
  `(*SKIP)`、`(*THEN)`、`(*MARK:name)`
- `\K` 匹配起点重置
- 内联旗标 `i`、`m`、`s`、`x`、`xx`（扩展自由格式）、`U`（默认懒惰）、
  `n`（不自动捕获）、`J`（允许重名），含 `(?i:...)` 等作用域形式与 `(?^)` 重置形式
- 锚点 `^`、`$`、`\A`、`\z`、`\Z`、`\G`，词边界 `\b` / `\B`
- 简写类 `\d`、`\w`、`\s`、`\h`、`\v` 及其大写否定形式；`\Q...\E`（含字符类
  内部）；`\x{hhhh}`、`\N{U+hhhh}`（UTF 模式）；常用控制、十六进制、八进制与
  换行转义，包括 `\R`
- Unicode 属性转义 `\p{...}` / `\P{...}` 与字素簇 `\X`，在 `(*UTF)` 模式下
  可用；`(*UCP)` 模式下 `\w`、`\d`、`\s`、`\b` 与大小写不敏感匹配使用
  Unicode 语义
- Callout `(?C)` / `(?C123)` / `(?C"name")`——通过 `RuntimeRegex.setCallout`
  在运行期路径支持；编译期路径静默忽略
- 非原子后行 `(?*<=...)` / `(*naplb:...)`
- 换行约定：`(*CR)`、`(*LF)`、`(*CRLF)`、`(*ANYCRLF)`、`(*ANY)`、`(*NUL)`，
  以及 `\R` 的 `(*BSR_ANYCRLF)` / `(*BSR_UNICODE)`

默认情况下匹配面向字节：`.` 与字符类一次消费一个字节，`\w`、`\b` 与大小写折叠
使用 ASCII 语义。`(*UTF)` 切换到码点模式；`(*UCP)` 为简写类附加 Unicode 属性
语义。后行必须是有限宽（变宽可接受，无界则报错）。POSIX 核对元素
（`[[.name.]]`）与等价类（`[[=name=]]`）被拒绝，与 PCRE2 10.49 行为一致。
[兼容性页面](https://zcre.pages.dev/zh-cn/compatibility/)阐述了目标，逐条记录了每个
PCRE2 构造的支持状态，并罗列了编译期与运行期 API 的差异。

`Options.max_instructions` 限制解析/编译展开规模，零表示使用默认上限。

## 项目结构

| 路径 | 内容 |
|---|---|
| `src/parser.zig` | 模式解析器，产出 AST |
| `src/ast.zig` | AST arena 与节点定义 |
| `src/compiler.zig` | AST → 程序编译器，首字节/必需字节元数据 |
| `src/program.zig` | 程序表示（`View`、`FastRepeat`） |
| `src/matcher.zig` | Pike VM（捕获版与布尔版） |
| `src/backtrack.zig` | 有界回溯引擎 + 编译期展开快速路径 |
| `src/static.zig` | 静态正则调度（短输入探测、预过滤） |
| `src/runtime.zig` | 运行期编译的正则 |
| `src/match.zig` | 类型化匹配结果 |
| `src/unicode.zig` | Unicode 属性查找与 UTF-8 辅助函数 |
| `src/unicode_tables.zig` | 由 UCD 17.0.0 生成的 Unicode 数据表 |
| `src/root.zig` | 公共 API |
| `tests/*.zig` | 黑盒 API 测试套件，为控制编译内存而拆分 |
| `tests/differential-tests/` | PCRE2 差分测试套件：语料生成器与捕获导出器 |
| `tests/benchmark-tests/` | 成对的 zcre / CTRE 基准程序与报告脚本 |

## 开发

```text
zig build test                                   # 运行测试套件
zig build -Doptimize=ReleaseFast bench           # 构建 zcre 基准程序
zig build dump                                   # 构建差分测试导出器
python tests/differential-tests/differential.py <zcre-dump> <pcre2-dump>
python tests/benchmark-tests/bench_compare.py --zcre ... --ctre ... --rounds 5
```

环境配置、差分测试流程、基准协议与适合新人的议题见
[CONTRIBUTING.zh-CN.md](.github/CONTRIBUTING.zh-CN.md)。

## 参与贡献

欢迎各种形式的贡献——缺陷报告、新语法、引擎优化、文档与平台测试。
请从 [CONTRIBUTING.md](.github/CONTRIBUTING.md)
（[简体中文](.github/CONTRIBUTING.zh-CN.md)）开始。

## 许可证

zcre 以 MIT 许可证发布，详见 [LICENSE](LICENSE)。