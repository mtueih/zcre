# 差分测试结果

手工模式库中的每个模式都经 zcre 与 PCRE2 双方编译，并在每条输入上对比。分类与[语法概览](/zh-cn/syntax-overview/)一致。

---

运行: 2026-12-12T13:31:39Z · windows/x86_64 · zig 0.17.1 · PCRE2 10.49 2026-09-28

## 按类别汇总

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

## 各类别失败明细

只列出存在未通过模式的类别；每个未通过模式的全部输入都会展示。

### 字面量与转义

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>a\Q\E+</code></td><td rowspan="1">空 \Q\E 保留可加量词性</td><td><code>aaa</code></td><td>full</td><td>失配</td><td><code>OK 0 3</code></td><td><code>NO</code></td></tr>
<tr><td rowspan="1"><code>a\0b</code></td><td rowspan="1">\0 八进制需要数字</td><td><code>a\x00b</code></td><td>search</td><td>编译失败</td><td><code>OK 0 3</code></td><td><code>at byte 1: octal escape requires at least one digit</code></td></tr>
</tbody>
</table>

### 字符类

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

### 锚点与边界

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>\Gabc</code></td><td rowspan="2">\G 首个匹配位置</td><td><code>abc</code></td><td>search</td><td>一致</td><td><code>OK 0 3</code></td><td><code>OK 0 3</code></td></tr>
<tr><td><code>xabc</code></td><td>search</td><td>失配</td><td><code>NO</code></td><td><code>OK 1 4</code></td></tr>
</tbody>
</table>

### 点号与换行处理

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

### 反向引用

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?&lt;x&gt;a|b)\g{x}</code></td><td rowspan="2">\g{name} 命名反向引用</td><td><code>aa</code></td><td>full</td><td>编译失败</td><td><code>OK 0 2 0 1</code></td><td><code>at byte 9: missing number in \g back-reference</code></td></tr>
<tr><td><code>ab</code></td><td>search</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 9: missing number in \g back-reference</code></td></tr>
</tbody>
</table>

### 条件组

<table>
<thead>
<tr><th>模式</th><th>语法点</th><th>输入</th><th>匹配模式</th><th>结果</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?(?C1)(?=x)yes|no)</code></td><td rowspan="2">(?(?Cn)...) callout 条件</td><td><code>xyes</code></td><td>full</td><td>编译失败</td><td><code>NO</code></td><td><code>at byte 2: invalid assertion condition</code></td></tr>
<tr><td><code>no</code></td><td>full</td><td>编译失败</td><td><code>OK 0 2</code></td><td><code>at byte 2: invalid assertion condition</code></td></tr>
</tbody>
</table>

### 内联选项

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

### Callout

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

### 文字运行与子串扫描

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

### 模式起始设置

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
