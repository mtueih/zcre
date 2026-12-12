<div align="right">

[English](README.md) | **简体中文**

</div>

# zcre

[![功能测试](https://github.com/mtueih/zcre/actions/workflows/functional-test.yml/badge.svg)](https://github.com/mtueih/zcre/actions/workflows/functional-test.yml)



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
- **以 PCRE2 10.49 为基准做差分验证。** 差分测试套件（`tests/differential-test/`）
  将手工编写的语法目录中的每个模式独立编译，并在每个输入上与 PCRE2 基准对比。
  最新结果见下文[差分测试结果](#差分测试结果)。
- **与 CTRE 成对基准测试。** `tests/benchmark-test/` 中的成对基准让两个引擎在同一个进程布局
  下运行完全相同的工作负载，并先校验双方命中数与校验和一致，再比较耗时。
  [CTRE](https://github.com/hanickadot/compile-time-regular-expressions) 是
  一个仅头文件的 C++20 编译期正则库；基准工具链锚定 v3.11.0（最新发行版），
  保证结果跨运行可比。

### 设计目标

- **PCRE2 是兼容性参考。** zcre 对经过刻意筛选的 PCRE2 语法子集遵循 PCRE2
  语义：历史兼容包袱与引擎调优开关按设计剔除；受支持集合内的构造要么行为与
  PCRE2 一致，要么响亮地失败（返回带偏移量的编译错误）——绝不悄然分歧。
  [语法参考](https://zcre.pages.dev/zh-cn/syntax/)记录了筛选原则；差分测试
  套件为此提供保障。
- **API 设计同样以 PCRE2 为参考。** zcre 提供的方法集合对应 PCRE2 的能力
  ——搜索、全匹配、捕获提取、迭代、替换。PCRE2 是*有哪些能力、行为如何*
  的参考；具体的签名与命名则站在 Zig 语言的角度选择最合适的方案（例如
  Zig 没有重载，相近的变体就使用不同的名字；显式分配器与调用者提供的
  缓冲区取代 PCRE2 的 context 对象）。
- **编译期优先，运行期补全。** 编译期与运行期模式共用同一个解析器、同一个
  编译器和同一对引擎，因此两者支持的语法完全相同——这是结构性保证，而非
  约定。若某个构造在 comptime 中确实难以实现，可以让运行期路径先行支持；
  [语法参考](https://zcre.pages.dev/zh-cn/syntax/)按类别记录受支持的语法集合，
  [兼容性页面](https://zcre.pages.dev/zh-cn/compatibility/)罗列了编译期与
  运行期 API 的差异。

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

## 差分测试

手工模式库按[语法概览](https://zcre.pages.dev/zh-cn/syntax-overview/)的 18 个
语法类别组织，每个模式都经两个引擎编译，并在每条输入上与锚定版本的 PCRE2
对比。下面的摘要由每次运行（CI 或开发机）后的 `zig build result-publish` 刷新；
完整的逐类别报告——含每个未通过模式的全部输入——见
[差分测试结果页](https://zcre.pages.dev/zh-cn/differential-result/)。

<!-- differential-result:start -->
## 差分测试结果

手工模式库中的每个模式都经 zcre 与 PCRE2 双方编译，并在每条输入上对比。分类与[语法概览](/zh-cn/syntax-overview/)一致。

---

运行: 2026-12-12T13:31:39Z · windows/x86_64 · zig 0.17.1 · PCRE2 10.49 2026-09-28

### 按类别汇总

| 类别 | 模式数 | 通过 | 未通过 |
| --- | ---: | ---: | ---: |
| 字面量与转义 | 21 | 19 | 2 |
| 字符类型 | 12 | 12 | 0 |
| Unicode 属性与字素簇 | 10 | 10 | 0 |
| 字符类 | 36 | 30 | 6 |
| 锚点与边界 | 9 | 8 | 1 |
| 点号与换行处理 | 9 | 7 | 2 |
| 分组与捕获 | 12 | 12 | 0 |
| 量词与原子组 | 22 | 22 | 0 |
| 反向引用 | 8 | 7 | 1 |
| 断言 | 19 | 19 | 0 |
| 递归与子程序调用 | 10 | 10 | 0 |
| 条件组 | 13 | 12 | 1 |
| 注释与扩展模式 | 3 | 3 | 0 |
| 内联选项 | 16 | 14 | 2 |
| 回溯控制动词 | 17 | 17 | 0 |
| Callout | 10 | 3 | 7 |
| 文字运行与子串扫描 | 6 | 0 | 6 |
| 模式起始设置 | 9 | 6 | 3 |
| **合计** | 242 | 211 | 31 |

### 各类别失败明细

只列出存在未通过模式的类别；每个未通过模式的全部输入都会展示。

#### 字面量与转义

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>a\Q\E+</code></td><td rowspan="1">空 \Q\E 保留可加量词性</td><td><code>aaa</code></td><td>full</td><td>失配</td><td><code>OK 0 3</code></td><td><code>NO</code></td></tr>
<tr><td rowspan="1"><code>a\0b</code></td><td rowspan="1">\0 八进制需要数字</td><td><code>a\x00b</code></td><td>search</td><td>编译失败</td><td><code>OK 0 3</code></td><td><code>at byte 1: octal escape requires at least one digit</code></td></tr>
</tbody>
</table>

#### 字符类

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?[[a-z]|[0-9]])+</code></td><td rowspan="2">(?[...]) 并集</td><td><code>abc123</code></td><td>search</td><td>编译失败</td><td><code>OK 0 6</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code> </code></td><td>search</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>(?[[a-z]&amp;[aeiou]])+</code></td><td rowspan="2">(?[...]) 交集</td><td><code>aeiou</code></td><td>search</td><td>编译失败</td><td><code>OK 0 5</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code>bcd</code></td><td>search</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>(?[[a-z]-[aeiou]])+</code></td><td rowspan="2">(?[...]) 差集</td><td><code>bcdfg</code></td><td>search</td><td>编译失败</td><td><code>OK 0 5</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code>aeiou</code></td><td>search</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>(?[![a-z]])+</code></td><td rowspan="2">(?[...]) 补集</td><td><code>123</code></td><td>search</td><td>编译失败</td><td><code>OK 0 3</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code>abc</code></td><td>search</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>[\k]+</code></td><td rowspan="2">类内 \k（PCRE2 接受）</td><td><code>kk</code></td><td>search</td><td>编译失败</td><td><code>OK 0 2</code></td><td><code>at byte 1: unknown escape sequence in character class</code></td></tr>
<tr><td><code>a</code></td><td>search</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 1: unknown escape sequence in character class</code></td></tr>
<tr><td rowspan="2"><code>[\B]</code></td><td rowspan="2">类内 \B（PCRE2 拒绝）</td><td><code>B</code></td><td>search</td><td>PCRE2 错误</td><td><code>ERR</code></td><td><code>OK 0 1</code></td></tr>
<tr><td><code>a</code></td><td>search</td><td>PCRE2 错误</td><td><code>ERR</code></td><td><code>NO</code></td></tr>
</tbody>
</table>

#### 锚点与边界

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>\Gabc</code></td><td rowspan="2">\G 首个匹配位置</td><td><code>abc</code></td><td>search</td><td>一致</td><td><code>OK 0 3</code></td><td><code>OK 0 3</code></td></tr>
<tr><td><code>xabc</code></td><td>search</td><td>失配</td><td><code>NO</code></td><td><code>OK 1 4</code></td></tr>
</tbody>
</table>

#### 点号与换行处理

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(*CRLF)a.b</code></td><td rowspan="2">(*CRLF) 换行约定</td><td><code>a\rb</code></td><td>search</td><td>一致</td><td><code>OK 0 3</code></td><td><code>OK 0 3</code></td></tr>
<tr><td><code>a\nb</code></td><td>search</td><td>失配</td><td><code>OK 0 3</code></td><td><code>NO</code></td></tr>
<tr><td rowspan="3"><code>(*BSR_UNICODE)(*UTF)\R</code></td><td rowspan="3">(*BSR_UNICODE) \R Unicode 换行</td><td><code>\r\n</code></td><td>search</td><td>一致</td><td><code>OK 0 2</code></td><td><code>OK 0 2</code></td></tr>
<tr><td><code>\n</code></td><td>search</td><td>一致</td><td><code>OK 0 1</code></td><td><code>OK 0 1</code></td></tr>
<tr><td><code>\u{2028}</code></td><td>search</td><td>失配</td><td><code>OK 0 3</code></td><td><code>NO</code></td></tr>
</tbody>
</table>

#### 反向引用

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?&lt;x&gt;a|b)\g{x}</code></td><td rowspan="2">\g{name} 命名反向引用</td><td><code>aa</code></td><td>full</td><td>编译失败</td><td><code>OK 0 2 0 1</code></td><td><code>at byte 9: missing number in \g back-reference</code></td></tr>
<tr><td><code>ab</code></td><td>search</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 9: missing number in \g back-reference</code></td></tr>
</tbody>
</table>

#### 条件组

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?(?C1)(?=x)yes|no)</code></td><td rowspan="2">(?(?Cn)...) callout 条件</td><td><code>xyes</code></td><td>full</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 2: invalid assertion condition</code></td></tr>
<tr><td><code>no</code></td><td>full</td><td>编译失败</td><td><code>OK 0 2</code></td><td><code>at byte 2: invalid assertion condition</code></td></tr>
</tbody>
</table>

#### 内联选项

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(*UTF)(*UCP)(?aD)\d+</code></td><td rowspan="2">(?aD) ASCII 限制 \d</td><td><code>123</code></td><td>search</td><td>一致</td><td><code>OK 0 3</code></td><td><code>OK 0 3</code></td></tr>
<tr><td><code>١</code></td><td>search</td><td>失配</td><td><code>NO</code></td><td><code>OK 0 2</code></td></tr>
<tr><td rowspan="2"><code>(*UTF)(*UCP)(?aS)\s+</code></td><td rowspan="2">(?aS) ASCII 限制 \s</td><td><code> \t</code></td><td>search</td><td>一致</td><td><code>OK 0 2</code></td><td><code>OK 0 2</code></td></tr>
<tr><td><code> </code></td><td>search</td><td>失配</td><td><code>NO</code></td><td><code>OK 0 2</code></td></tr>
</tbody>
</table>

#### Callout

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>(?C'hello')a</code></td><td rowspan="1">(?C'string') callout</td><td><code>a</code></td><td>search</td><td>编译失败</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C`hello`)a</code></td><td rowspan="1">(?C`string`) callout</td><td><code>a</code></td><td>search</td><td>编译失败</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C^hello^)a</code></td><td rowspan="1">(?C^string^) callout</td><td><code>a</code></td><td>search</td><td>编译失败</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C%hello%)a</code></td><td rowspan="1">(?C%string%) callout</td><td><code>a</code></td><td>search</td><td>编译失败</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C#hello#)a</code></td><td rowspan="1">(?C#string#) callout</td><td><code>a</code></td><td>search</td><td>编译失败</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C$hello$)a</code></td><td rowspan="1">(?C$string$) callout</td><td><code>a</code></td><td>search</td><td>编译失败</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C{hello})a</code></td><td rowspan="1">(?C{string}) callout</td><td><code>a</code></td><td>search</td><td>编译失败</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
</tbody>
</table>

#### 文字运行与子串扫描

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>(*UTF)(*sr:\w+)</code></td><td rowspan="1">(*sr:...) 文字运行</td><td><code>abc123</code></td><td>search</td><td>编译失败</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(*UTF)(*asr:\w+)</code></td><td rowspan="1">(*asr:...) 原子文字运行</td><td><code>abc123</code></td><td>search</td><td>编译失败</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(*UTF)(*script_run:\w+)</code></td><td rowspan="1">(*script_run:...) 长名形式</td><td><code>abc123</code></td><td>search</td><td>编译失败</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(*UTF)(*atomic_script_run:\w+)</code></td><td rowspan="1">(*atomic_script_run:...) 长名形式</td><td><code>abc123</code></td><td>search</td><td>编译失败</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(a)(*scs:(1)b)</code></td><td rowspan="1">(*scs:...) 子串扫描</td><td><code>ab</code></td><td>search</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 5: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(a)(*scan_substring:(1)b)</code></td><td rowspan="1">(*scan_substring:...) 长名形式</td><td><code>ab</code></td><td>search</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 5: unsupported (*...) construct</code></td></tr>
</tbody>
</table>

#### 模式起始设置

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>(*UTF8)é</code></td><td rowspan="1">(*UTF8) 别名</td><td><code>é</code></td><td>full</td><td>编译失败</td><td><code>OK 0 2</code></td><td><code>at byte 2: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="2"><code>(*NOTEMPTY)a*</code></td><td rowspan="2">(*NOTEMPTY) 禁止空匹配</td><td><code>a</code></td><td>search</td><td>一致</td><td><code>OK 0 1</code></td><td><code>OK 0 1</code></td></tr>
<tr><td><em>（空）</em></td><td>search</td><td>失配</td><td><code>NO</code></td><td><code>OK 0 0</code></td></tr>
<tr><td rowspan="2"><code>(*UTF)(*TURKISH_CASING)(?i)i</code></td><td rowspan="2">(*TURKISH_CASING) 带点/无点 i</td><td><code>İ</code></td><td>search</td><td>失配</td><td><code>OK 0 2</code></td><td><code>NO</code></td></tr>
<tr><td><code>I</code></td><td>search</td><td>失配</td><td><code>NO</code></td><td><code>OK 0 1</code></td></tr>
</tbody>
</table>


带样式的完整报告见[差分测试结果](https://zcre.pages.dev/zh-cn/differential-result/)。

<!-- differential-result:end -->

## 性能基准

性能数据是**由 CI 实时实测、与 CTRE 成对比较**得到的：
[基准测试工作流](.github/workflows/benchmark-test.yml)会在 Linux、macOS、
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
CI 运行——它由差分测试套件确立，可随时在 `tests/differential-test/` 中用 `zig build diff` 在本地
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

受支持的语法集合对经过刻意筛选的 PCRE2 语法子集遵循 PCRE2 语义，按 18 个类别
组织——字面量与转义、字符类型、Unicode 属性、字符类、锚点、点号与换行处理、
分组与捕获、量词、反向引用、断言、递归、条件组、注释与扩展模式、内联选项、
回溯控制动词、callout、文字运行、模式起始设置。权威的逐类别参考——包括按设计
剔除的构造及其理由——在官网：

- [语法概览](https://zcre.pages.dev/zh-cn/syntax-overview/)——18 类语法地图
- [语法参考](https://zcre.pages.dev/zh-cn/syntax/)——逐构造细节与筛选原则

默认情况下匹配面向字节：`.` 与字符类一次消费一个字节，`\w`、`\b` 与大小写折叠
使用 ASCII 语义。`(*UTF)` 切换到码点模式；`(*UCP)` 为简写类附加 Unicode 属性
语义。不支持的构造会响亮地失败——返回带偏移量的编译错误，绝不悄然分歧。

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
| `tests/differential-test/` | PCRE2 差分测试套件：手工编写的模式目录、按模式编译的探针运行器、进程内 PCRE2 基准 |
| `tests/benchmark-test/` | 成对的 zcre / CTRE 基准程序与报告脚本 |

## 开发

```text
zig build test                                   # 运行测试套件
zig build -Doptimize=ReleaseFast bench           # 构建 zcre 基准程序
cd tests/differential-test && zig build diff   # 运行 PCRE2 差分测试套件（PCRE2 会自动从源码构建）
python tests/benchmark-test/bench_compare.py --zcre ... --ctre ... --rounds 5
```

环境配置、差分测试流程、基准协议与适合新人的议题见
[CONTRIBUTING.zh-CN.md](.github/CONTRIBUTING.zh-CN.md)。

## 参与贡献

欢迎各种形式的贡献——缺陷报告、新语法、引擎优化、文档与平台测试。
请从 [CONTRIBUTING.md](.github/CONTRIBUTING.md)
（[简体中文](.github/CONTRIBUTING.zh-CN.md)）开始。

## 许可证

zcre 以 MIT 许可证发布，详见 [LICENSE](LICENSE)。