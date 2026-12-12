# Differential test results

Every pattern of the hand-written catalog is compiled through both zcre and PCRE2 and compared on each input. Categories follow the [Syntax Overview](/syntax-overview/).

---

Run: 2026-12-12T13:31:39Z · windows/x86_64 · zig 0.17.1 · PCRE2 10.49 2026-09-28

## Summary by category

| Category | Patterns | Passed | Failed |
| --- | ---: | ---: | ---: |
| Literals and escapes | 21 | 19 | 2 |
| Character types | 12 | 12 | 0 |
| Unicode properties and graphemes | 10 | 10 | 0 |
| Character classes | 36 | 30 | 6 |
| Anchors and boundaries | 9 | 8 | 1 |
| Dot and newline handling | 9 | 7 | 2 |
| Groups and capturing | 12 | 12 | 0 |
| Quantifiers and atomic groups | 22 | 22 | 0 |
| Back-references | 8 | 7 | 1 |
| Assertions | 19 | 19 | 0 |
| Recursion and subroutine calls | 10 | 10 | 0 |
| Conditional groups | 13 | 12 | 1 |
| Comments and extended mode | 3 | 3 | 0 |
| Inline options | 16 | 14 | 2 |
| Backtracking control verbs | 17 | 17 | 0 |
| Callouts | 10 | 3 | 7 |
| Script runs and substring scanning | 6 | 0 | 6 |
| Start-of-pattern settings | 9 | 6 | 3 |
| **Total** | 242 | 211 | 31 |

## Failures by category

Only categories with failing patterns are listed; every input of each failing pattern is shown.

### Literals and escapes

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>a\Q\E+</code></td><td rowspan="1">empty \Q\E keeps quantifiability</td><td><code>aaa</code></td><td>full</td><td>mismatch</td><td><code>OK 0 3</code></td><td><code>NO</code></td></tr>
<tr><td rowspan="1"><code>a\0b</code></td><td rowspan="1">\0 octal requires digits</td><td><code>a\x00b</code></td><td>search</td><td>compile error</td><td><code>OK 0 3</code></td><td><code>at byte 1: octal escape requires at least one digit</code></td></tr>
</tbody>
</table>

### Character classes

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?[[a-z]|[0-9]])+</code></td><td rowspan="2">(?[...]) union</td><td><code>abc123</code></td><td>search</td><td>compile error</td><td><code>OK 0 6</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code> </code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>(?[[a-z]&amp;[aeiou]])+</code></td><td rowspan="2">(?[...]) intersection</td><td><code>aeiou</code></td><td>search</td><td>compile error</td><td><code>OK 0 5</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code>bcd</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>(?[[a-z]-[aeiou]])+</code></td><td rowspan="2">(?[...]) subtraction</td><td><code>bcdfg</code></td><td>search</td><td>compile error</td><td><code>OK 0 5</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code>aeiou</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>(?[![a-z]])+</code></td><td rowspan="2">(?[...]) complement</td><td><code>123</code></td><td>search</td><td>compile error</td><td><code>OK 0 3</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td><code>abc</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 2: unsupported group construct</code></td></tr>
<tr><td rowspan="2"><code>[\k]+</code></td><td rowspan="2">\k inside class (PCRE2 accepts)</td><td><code>kk</code></td><td>search</td><td>compile error</td><td><code>OK 0 2</code></td><td><code>at byte 1: unknown escape sequence in character class</code></td></tr>
<tr><td><code>a</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 1: unknown escape sequence in character class</code></td></tr>
<tr><td rowspan="2"><code>[\B]</code></td><td rowspan="2">\B inside class (PCRE2 rejects)</td><td><code>B</code></td><td>search</td><td>PCRE2 error</td><td><code>ERR</code></td><td><code>OK 0 1</code></td></tr>
<tr><td><code>a</code></td><td>search</td><td>PCRE2 error</td><td><code>ERR</code></td><td><code>NO</code></td></tr>
</tbody>
</table>

### Anchors and boundaries

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>\Gabc</code></td><td rowspan="2">\G first matching position</td><td><code>abc</code></td><td>search</td><td>consistent</td><td><code>OK 0 3</code></td><td><code>OK 0 3</code></td></tr>
<tr><td><code>xabc</code></td><td>search</td><td>mismatch</td><td><code>NO</code></td><td><code>OK 1 4</code></td></tr>
</tbody>
</table>

### Dot and newline handling

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(*CRLF)a.b</code></td><td rowspan="2">(*CRLF) newline convention</td><td><code>a\rb</code></td><td>search</td><td>consistent</td><td><code>OK 0 3</code></td><td><code>OK 0 3</code></td></tr>
<tr><td><code>a\nb</code></td><td>search</td><td>mismatch</td><td><code>OK 0 3</code></td><td><code>NO</code></td></tr>
<tr><td rowspan="3"><code>(*BSR_UNICODE)(*UTF)\R</code></td><td rowspan="3">(*BSR_UNICODE) \R Unicode breaks</td><td><code>\r\n</code></td><td>search</td><td>consistent</td><td><code>OK 0 2</code></td><td><code>OK 0 2</code></td></tr>
<tr><td><code>\n</code></td><td>search</td><td>consistent</td><td><code>OK 0 1</code></td><td><code>OK 0 1</code></td></tr>
<tr><td><code>\u{2028}</code></td><td>search</td><td>mismatch</td><td><code>OK 0 3</code></td><td><code>NO</code></td></tr>
</tbody>
</table>

### Back-references

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?&lt;x&gt;a|b)\g{x}</code></td><td rowspan="2">\g{name} named backref</td><td><code>aa</code></td><td>full</td><td>compile error</td><td><code>OK 0 2 0 1</code></td><td><code>at byte 9: missing number in \g back-reference</code></td></tr>
<tr><td><code>ab</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 9: missing number in \g back-reference</code></td></tr>
</tbody>
</table>

### Conditional groups

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(?(?C1)(?=x)yes|no)</code></td><td rowspan="2">(?(?Cn)...) callout condition</td><td><code>xyes</code></td><td>full</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 2: invalid assertion condition</code></td></tr>
<tr><td><code>no</code></td><td>full</td><td>compile error</td><td><code>OK 0 2</code></td><td><code>at byte 2: invalid assertion condition</code></td></tr>
</tbody>
</table>

### Inline options

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="2"><code>(*UTF)(*UCP)(?aD)\d+</code></td><td rowspan="2">(?aD) ASCII-restrict \d</td><td><code>123</code></td><td>search</td><td>consistent</td><td><code>OK 0 3</code></td><td><code>OK 0 3</code></td></tr>
<tr><td><code>١</code></td><td>search</td><td>mismatch</td><td><code>NO</code></td><td><code>OK 0 2</code></td></tr>
<tr><td rowspan="2"><code>(*UTF)(*UCP)(?aS)\s+</code></td><td rowspan="2">(?aS) ASCII-restrict \s</td><td><code> \t</code></td><td>search</td><td>consistent</td><td><code>OK 0 2</code></td><td><code>OK 0 2</code></td></tr>
<tr><td><code> </code></td><td>search</td><td>mismatch</td><td><code>NO</code></td><td><code>OK 0 2</code></td></tr>
</tbody>
</table>

### Callouts

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>(?C'hello')a</code></td><td rowspan="1">(?C'string') callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C`hello`)a</code></td><td rowspan="1">(?C`string`) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C^hello^)a</code></td><td rowspan="1">(?C^string^) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C%hello%)a</code></td><td rowspan="1">(?C%string%) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C#hello#)a</code></td><td rowspan="1">(?C#string#) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C$hello$)a</code></td><td rowspan="1">(?C$string$) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
<tr><td rowspan="1"><code>(?C{hello})a</code></td><td rowspan="1">(?C{string}) callout</td><td><code>a</code></td><td>search</td><td>compile error</td><td><code>OK 0 1</code></td><td><code>at byte 2: invalid callout syntax</code></td></tr>
</tbody>
</table>

### Script runs and substring scanning

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>(*UTF)(*sr:\w+)</code></td><td rowspan="1">(*sr:...) script run</td><td><code>abc123</code></td><td>search</td><td>compile error</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(*UTF)(*asr:\w+)</code></td><td rowspan="1">(*asr:...) atomic script run</td><td><code>abc123</code></td><td>search</td><td>compile error</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(*UTF)(*script_run:\w+)</code></td><td rowspan="1">(*script_run:...) long form</td><td><code>abc123</code></td><td>search</td><td>compile error</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(*UTF)(*atomic_script_run:\w+)</code></td><td rowspan="1">(*atomic_script_run:...) long form</td><td><code>abc123</code></td><td>search</td><td>compile error</td><td><code>OK 0 6</code></td><td><code>at byte 8: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(a)(*scs:(1)b)</code></td><td rowspan="1">(*scs:...) scan substring</td><td><code>ab</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 5: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="1"><code>(a)(*scan_substring:(1)b)</code></td><td rowspan="1">(*scan_substring:...) long form</td><td><code>ab</code></td><td>search</td><td>compile error</td><td><code>NO</code></td><td><code>at byte 5: unsupported (*...) construct</code></td></tr>
</tbody>
</table>

### Start-of-pattern settings

<table>
<thead>
<tr><th>Pattern</th><th>Syntax point</th><th>Input</th><th>Mode</th><th>Result</th><th>PCRE2</th><th>zcre</th></tr>
</thead>
<tbody>
<tr><td rowspan="1"><code>(*UTF8)é</code></td><td rowspan="1">(*UTF8) alias</td><td><code>é</code></td><td>full</td><td>compile error</td><td><code>OK 0 2</code></td><td><code>at byte 2: unsupported (*...) construct</code></td></tr>
<tr><td rowspan="2"><code>(*NOTEMPTY)a*</code></td><td rowspan="2">(*NOTEMPTY) forbid empty match</td><td><code>a</code></td><td>search</td><td>consistent</td><td><code>OK 0 1</code></td><td><code>OK 0 1</code></td></tr>
<tr><td><em>(empty)</em></td><td>search</td><td>mismatch</td><td><code>NO</code></td><td><code>OK 0 0</code></td></tr>
<tr><td rowspan="2"><code>(*UTF)(*TURKISH_CASING)(?i)i</code></td><td rowspan="2">(*TURKISH_CASING) dotted/dotless i</td><td><code>İ</code></td><td>search</td><td>mismatch</td><td><code>OK 0 2</code></td><td><code>NO</code></td></tr>
<tr><td><code>I</code></td><td>search</td><td>mismatch</td><td><code>NO</code></td><td><code>OK 0 1</code></td></tr>
</tbody>
</table>
