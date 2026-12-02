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
zig build dump          # 构建差分测试导出器
zig build -Doptimize=ReleaseFast bench   # 构建基准程序
```

完整验证工具链的可选依赖：C++20 编译器 + CMake（CTRE 基准侧）、Python 3、
PCRE2 开发文件（差分测试基准引擎）。

## 项目如何自我验证

- **功能测试 CI**（`functional-tests.yml`）：Linux/macOS/Windows 三平台的测试套件
  （Debug 与 ReleaseFast），必须通过。
- **差分测试工作流**（`differential-tests.yml`）：锚定 **PCRE2 10.49**，
  以手工整理的语法目录为中心，目前执行 **9,160** 组实际对比，并把 zcre
  尚未支持的语法族以显式占位保留在结果中。它会生成详细报告到
  `website/data/differential-results.md`。
- **基准测试工作流**（`benchmark-tests.yml`）：信息性的性能集成测试。没有
  耗时阈值；不会因为 zcre 比 CTRE 快或慢而失败，只有跑不出数据才失败。
  推送到 `main` 后它会刷新本站的实时基准表格。

## 适合新手的贡献方向

- 扩充差分覆盖（在 `tests/differential-tests/catalog.py` 中补充新的语法族与代表性用例）
- 扩充基准场景（保持两侧引擎工作负载一致）
- 文档与翻译
- 路线图事项：Unicode 属性类、感知多字节的匹配、更多预过滤、增量匹配状态
