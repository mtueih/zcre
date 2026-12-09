<div align="right">

[English](CONTRIBUTING.md) | **简体中文**

</div>

# 为 zcre 做贡献

感谢你有兴趣改进 zcre！本文档说明如何搭建开发环境、本项目如何验证正确性与
性能，以及当前最需要人手的方向。

## 环境要求

- Zig 0.17.0 或更新版本。CI 固定使用项目的 `minimum_zig_version`（`0.17.0`，见 `build.zig.zon`）；本地开发可以使用更新版本（例如 0.17.1），只要满足该最低版本即可。
- 保持仓库根目录整洁：将 Zig 缓存指向单一目录，使 `.zig-cache/` 文件夹只有一个（其余虽被 gitignore，但在编辑器中仍可见）：

  ```powershell
  # PowerShell
  $env:ZIG_GLOBAL_CACHE_DIR = "$PWD\.zig-cache\global"
  $env:ZIG_LOCAL_CACHE_DIR  = "$PWD\.zig-cache\local"

  # bash / zsh
  export ZIG_GLOBAL_CACHE_DIR="$PWD/.zig-cache/global"
  export ZIG_LOCAL_CACHE_DIR="$PWD/.zig-cache/local"
  ```
- Linux、macOS、Windows 均可；zcre 是平台无关的 Zig 代码
- 可选（用于完整验证工具链）：
  - C++20 编译器（用于 CTRE 侧基准）与 CMake ≥ 3.16
  - Python 3（用于 `tests/differential-tests/differential.py` 与 `tests/benchmark-tests/bench_compare.py`）
  - PCRE2 开发文件（`libpcre2-dev` 或本地构建），用作差分测试基准引擎

## 构建与测试

```text
zig build test          # 运行完整测试套件
zig build               # 构建库
zig build dump          # 构建差分测试使用的捕获导出器
zig build -Doptimize=ReleaseFast bench   # 构建基准程序
```

测试套件（`tests/functional-tests/*.zig` 各个根文件，接入 `build.zig`）覆盖解析器、
编译器、Pike VM、回溯引擎行为、
comptime/运行期一致性、捕获回归，以及针对可空循环捕获的 PCRE2 一致性用例。

请对修改过的文件运行 `zig fmt`，并为新代码补充测试（写入对应的
`tests/functional-tests/*.zig` 根文件，或新建根文件并接入 `build.zig`）。

## 正确性：PCRE2 差分测试

本仓库最强的正确性信号是差分测试：

1. 构建两个导出器：

   ```text
   zig build dump -Doptimize=ReleaseSafe
   gcc -O2 -o tests/differential-tests/pcre2_dump tests/differential-tests/pcre2_dump.c
   ```

   （Windows 下在 MSYS2/UCRT64 环境中加 `-l pcre2-8` 也可编译。导出器输出到
   `tests/differential-tests/` 目录，保持仓库根目录整洁。）

2. 运行差分测试：

   ```text
   python tests/differential-tests/differential.py tests/differential-tests/zcre-dump ./tests/differential-tests/pcre2_dump
   ```

它以固定种子生成确定性语料——包含环视、反向引用、原子组、可空循环等模式
族——对每个 `(模式, 输入, 模式)` 组合分别在两个引擎上运行，并逐项比较每个
捕获区间。当前套件共 **9,104 次对比、0 次不一致**；CI 在每次推送时都会重新
运行。如果你的改动导致某个用例不一致，脚本会打印模式、输入、模式以及双方
引擎的捕获结果。

语义基准：PCRE2 是 zcre 所支持全部构造的参照。当 zcre 与 PCRE2 不一致时，
要么是 zcre 的缺陷，要么该构造属于文档声明的“不支持”类别（递归、callout、
回溯控制动词等）——后者必须以编译错误失败，而不是悄悄给出不一致的结果。

## 性能：成对基准协议

本仓库中的性能结论必须是同机、同工作负载、与 CTRE 成对比较的结果。
`tests/benchmark-tests/` 中的成对基准程序保证了这一点：两个引擎运行完全相同的语料、模式与
校验和统计；若双方命中数或校验和不一致，`tests/benchmark-tests/bench_compare.py` 会拒绝
输出对比表。

场景矩阵：`{dense, sparse} × {bool, captures}`

- **dense** —— 每一行都命中；**sparse** —— 八分之一行命中
- **bool** —— 只调 `isMatch`；**captures** —— `search` + 读取第 1 组
- 每个场景每轮扫描 30 万行短文本，每次运行 5 轮

协议规则：

1. 两侧都用本机代码生成构建：

   ```text
   zig build -Doptimize=ReleaseFast -Dcpu=native bench
   cmake -S tests/benchmark-tests -B tests/benchmark-tests/ctre-build -DCMAKE_BUILD_TYPE=Release
   cmake --build tests/benchmark-tests/ctre-build --config Release
   ```

2. 取 N 次运行的最优值（每场景 N ≥ 3，越多越好）：

   ```text
   python tests/benchmark-tests/bench_compare.py --zcre tests/benchmark-tests/zcre-bench \
       --ctre tests/benchmark-tests/ctre-build/ctre-bench --rounds 5 --repeats 3
   ```

3. 提交优化时必须同时提交测量它的表格以及测量环境；不要混用不同机器或
   不同编译参数得到的数据。

如果改动让某个场景回退、另一个场景提升，请在 PR 里明确说明。

注意各工作流的职责划分：

- **功能测试工作流**（`functional-tests.yml`）负责*功能性*门槛：三个平台的测试套件，
  必须通过。
- **差分测试工作流**（`differential-tests.yml`）在大型生成语料上度量与
  锚定版本 PCRE2 基准实现的*语义漂移*。它是校准信号而非硬性门槛：部分
  语法结构在各引擎间本来就存在歧义，此处的失配是提醒审查的信号，而非
  自动的裁决。锚定的 PCRE2 版本需要在其专属 PR 中有意识地升级，因为
  上游版本会改变匹配行为。
- **基准测试工作流**（`benchmark-tests.yml`）是*信息性*的性能集成测试：没有
  耗时阈值，不会因为 zcre 比 CTRE 快或慢而失败；只有当基准程序完全跑不出
  数据时才会失败。推送到 `main` 后，它还会刷新 `website/data/benchmark-results.md`
  与两份 README 中的基准表格，保证项目介绍中的性能数据始终是最新一次
  CI 实测结果。

官网没有专门的部署工作流：`website/` 下的 Astro/Starlight 站点通过
Cloudflare 的 Git 集成部署到 Cloudflare Pages，每次推送到 `main` 后自动
重建。开发站点：`cd website && pnpm install && pnpm run dev`。

## 适合新手的贡献方向

- **扩充差分覆盖。** 向 `tests/differential-tests/differential.py` 添加新的模式族（占有/原子
  边界情况、`\G`、`\R`、扩展模式 `(?x)` 等）。
- **扩充基准场景。** 当前矩阵刻意保持精简；有价值的补充包括长行语料、
  非 ASCII 字节内容、锚定模式、交替密集模式（注意保持两侧引擎工作负载
  一致）。
- **文档。** 翻译新文档、补充语法示例、编写 cookbook 章节都很有价值。
- **路线图事项**（较大，建议先在 issue 中讨论）：Unicode 属性类、感知多
  字节的匹配模式、更多预过滤（必需字节的 memchr 加速）、增量匹配状态等。

## 提交 Pull Request

- 保持 PR 聚焦，一个 PR 只做一个逻辑改动。
- 推送前运行 `zig build test`；引擎改动请一并检查差分结果。
- 性能改动必须附上基准表格（见上文协议）。
- CI 必须通过：三个平台的 Debug 与 ReleaseSafe 测试。
- 引擎改动请审查差分运行结果，并在 PR 中说明新增的失配（有意的
  语义漂移可以接受）。

## 报告缺陷

请附上：

- 模式与最小失败输入
- zcre 的返回结果，以及 PCRE2 对同一输入的结果（差分测试的输出最理想）
- Zig 版本与操作系统
