---
title: 参与贡献
description: 如何搭建 zcre 开发环境，以及当前最需要人手的方向。
---

欢迎各种形式的贡献——缺陷报告、新语法、引擎优化、文档与平台测试。完整
指南见
[CONTRIBUTING.zh-CN.md](https://github.com/mtueih/zcre/blob/main/.github/CONTRIBUTING.zh-CN.md)
（[English](https://github.com/mtueih/zcre/blob/main/.github/CONTRIBUTING.md)）。

## 快速开始

```text
zig build test          # 运行测试套件
cd tests/differential-test && zig build diff   # 运行差分测试套件（PCRE2 会自动从源码构建）
zig build -Doptimize=ReleaseFast bench   # 构建基准程序
```

完整验证工具链的可选依赖：C++20 编译器 + CMake（CTRE 基准侧）、Python 3、
PCRE2 开发文件（差分测试基准引擎）。

## 项目如何自我验证

- **功能测试 CI**（`functional-test.yml`）：Linux/macOS/Windows 三平台的测试套件
  （Debug 与 ReleaseFast），必须通过。
- **差分测试工作流**（`differential-test.yml`）：锚定 **PCRE2 10.49**，由手工编写的
  模式库（`tests/differential-test/data/patterns.zig`）驱动，按[语法概览](../syntax-overview/)
  的 18 个类别组织。每个模式都作为独立编译单元（一次编译期 `regex()` 调用）编译，
  再对它的每条输入与进程内 PCRE2 基准对比。zcre 编译期拒绝的模式会作为数据如实
  报告，绝不隐藏——若 PCRE2 同样拒绝，则计为一致（对等拒绝）；失配同样是数据。
  运行器的退出码只反映流程本身是否正确执行。每次运行后由 `zig build result-publish`
  生成完整报告到 `website/data/differential-result.md`（及 `.zh-CN.md`），并刷新
  两份 README、对比页与官网首页中的摘要区块。发布不限来源——CI 通过
  `--signature "CI · GitHub Actions"` 为自己的运行署名。
- **基准测试工作流**（`benchmark-test.yml`）：信息性的性能集成测试。没有
  耗时阈值；不会因为 zcre 比 CTRE 快或慢而失败，只有跑不出数据才失败。
  推送到 `main` 后它会刷新本站的实时基准表格。

## 适合新手的贡献方向

- 扩充差分覆盖：向 `tests/differential-test/data/patterns.zig` 中对应类别的子数组添加模式（标签按相同下标放在 `data/labels.zig` 与 `data/labels.zh-CN.zig`），再用 `zig build pattern-validate` 重新验证
- 扩充基准场景（保持两侧引擎工作负载一致）
- 文档与翻译
- 路线图事项：Unicode 属性类、感知多字节的匹配、更多预过滤、增量匹配状态
