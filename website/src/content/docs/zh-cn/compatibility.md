---
title: 兼容性
description: zcre 与 PCRE2 的兼容性政策——筛选原则、对齐范围、设计上剔除的内容，以及编译期与运行时 API 的差异。
---

zcre 分开跟踪两条兼容性轴：

- **语法以 PCRE2 这一事实标准为对标。** 参考文档是 PCRE2 `main` 分支的
  [pcre2pattern 手册](https://github.com/PCRE2Project/pcre2/blob/main/doc/pcre2pattern.adoc)
  （不锚定发布版本——`main` 是活的参考）。凡 PCRE2 与 Perl 有差异处，zcre
  遵循 PCRE2。完整契约——每个被接受的构造加上每条剔除及其理由——见
  [语法参考](/zh-cn/syntax/)；紧凑分类地图见[语法概览](/zh-cn/syntax-overview/)。
- **能力镜像 PCRE2；签名遵循 Zig。** 搜索、全匹配、捕获提取、迭代、替换——
  PCRE2 决定*有哪些*能力及其行为；Zig 决定每个签名的形状（显式 allocator、
  调用方提供的缓冲区、`findFrom` / `findAt` 这样的独立名字而非重载）。

## 筛选原则

模式语法分两类：

1. **内容与匹配逻辑**——描述主题长什么样、或控制匹配如何进行的语法（断言、
   回溯动词、递归、文字运行等）。zcre 全部向 PCRE2 对齐，并随上游新构造持续
   跟进。
2. **纯 API / 引擎实现项**——PCRE2 的 JIT、内部优化或资源预算开关
   （`(*NO_JIT)`、`(*NO_START_OPT)`、`(*NO_DOTSTAR_ANCHOR)`、
   `(*NO_AUTO_POSSESS)`、`(*LIMIT_MATCH=d)`、`(*LIMIT_DEPTH=d)`、
   `(*LIMIT_HEAP=d)`）。对 zcre 的架构没有意义，**设计上剔除**，不是待办。
   完整剔除清单与理由见[语法参考](/zh-cn/syntax/#剔除的构造)。

不支持但可识别的构造会响亮失败：带字节偏移的编译错误，绝不静默分歧。PCRE2
自身拒绝的构造（`[[.a.]]`、`\F`、裸 `(*MARK)` 等）zcre 同样拒绝——这种对齐
是契约的一部分。

## 验证

差分测试套件（`tests/differential-test/`）把人工编写的模式库——按
[语法概览](/zh-cn/syntax-overview/)同样的十八类组织——逐条经 zcre 与真实
PCRE2 构建编译，并在每个输入上比较行为。结果发布在
[差分测试结果](/zh-cn/differential-result/)页；README 承载摘要表。

## Unicode 与字节模式

模式默认面向字节。`(*UTF)` 把模式与主题切换为 UTF-8：`.`、字符类、大小写
不敏感匹配按码点运作，`\p{...}` / `\X` 随之可用。`(*UCP)` 使 `\d` `\s`
`\w` `\b` 与 POSIX 类采用 Unicode 语义。主题中的非法 UTF-8 令匹配失败而非
崩溃。

## 编译期 vs 运行时 API

两条路径共享同一解析器/编译器与同一引擎对，故上面的语法契约对两者完全一致。
差异只在结果类型与资源控制：

```zig
// 编译期：类型化结果，全程无 allocator。
const re = zcre.regex("(?<year>\\d{4})-(?<month>\\d{2})");
if (re.search("released 2026-11-28")) |m| {
    const year = m.named("year").?; // 编译期名字查找
    _ = year;
}

// 运行时：同名方法，无类型区间 + 调用方持有的捕获槽。
var rt = try zcre.compileRuntime(alloc, "(?<year>\\d{4})-(?<month>\\d{2})", .{});
defer rt.deinit();
var caps: [6]usize = undefined;
if (try rt.findCaptures("released 2026-11-28", &caps)) |_| {
    const view = rt.captureView("released 2026-11-28", &caps);
    const year = view.named("year").?; // 运行时安全，仍无分配
    _ = year;
}
```

唯一有意的行为差异：callout（`(?C...)`）在运行时路径调用已注册回调
（`setCallout`），在编译期路径静默通过——那里没有运行时可调。
