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
  - Python 3（用于 `tests/benchmark-test/bench_compare.py`）

差分测试套件无需安装 PCRE2：其 `build.zig.zon` 以 hash 锁定拉取锚定版本的
PCRE2 源码，`build.zig` 用 Zig 自带的 C 编译器从源码构建。

## 构建与测试

```text
zig build test          # 运行完整测试套件
zig build               # 构建库
cd tests/differential-test && zig build diff   # 运行差分测试套件
zig build -Doptimize=ReleaseFast bench   # 构建基准程序
```

测试套件（`tests/functional-test/*.zig` 各个根文件，接入 `build.zig`）覆盖解析器、
编译器、Pike VM、回溯引擎行为、
comptime/运行期一致性、捕获回归，以及针对可空循环捕获的 PCRE2 一致性用例。

请对修改过的文件运行 `zig fmt`，并为新代码补充测试（写入对应的
`tests/functional-test/*.zig` 根文件，或新建根文件并接入 `build.zig`）。

## 正确性：PCRE2 差分测试

本仓库最强的正确性信号是差分测试：

1. 运行差分测试（锚定版本的 PCRE2 基准由套件自身的构建从源码编译，
   以进程内链接方式进入 diff 二进制，不再有独立的 `pcre2_dump` 导出器）：

   ```text
   cd tests/differential-test
   zig build diff
   ```

套件由 `data/patterns.zig` 驱动——一份按官网语法概览页的 18 个语法类别组织的
手工模式库。模式库本身不含任何说明文字：每个用例的 `.syntax` 标签放在
`data/labels.zig` 的相同下标处，两张表的对齐在 comptime 强制检查。每个模式都作为独立
编译单元编译（一次 comptime `zcre.regex()` 调用；编译拒绝会作为 `compile_error`
数据点如实报告，而非构建失败——若 PCRE2 同样拒绝则计为一致，即对等拒绝），
随后在其每个输入上与 PCRE2 基准逐项比较捕获区间。

2. 添加模式时：放入对应类别的子数组，并在 `data/labels.zig` 与
   `data/labels.zh-CN.zig` 的相同下标处补上英文与中文标签（完整性在 comptime
   强制检查）；然后用
   `zig build pattern-validate`（仅维护用的工具，链接同一份 PCRE2）重新验证
   每个模式仍能被锚定的 PCRE2 编译。如果你的改动导致某个用例不一致，runner
   会打印模式、输入以及双方引擎的捕获结果。

3. 运行结束后用 `zig build result-publish` 刷新两份 README、对比页与官网首页中的
   摘要区块，并生成 `website/data/differential-result.md`（及 `.zh-CN.md`）
   完整报告。发布不限来源；CI 通过 `--signature "CI · GitHub Actions"` 署名。

语义基准：PCRE2 是 zcre 受支持集合内全部构造的参照。当 zcre 与 PCRE2 不一致
时，要么是 zcre 的缺陷，要么该构造属于语法参考页声明的剔除/不支持类别——
后者必须以编译错误响亮失败，而不是悄悄给出不一致的结果。

## 性能：成对基准协议

本仓库中的性能结论必须是同机、同工作负载、与 CTRE 成对比较的结果。
`tests/benchmark-test/` 中的成对基准程序保证了这一点：两个引擎运行完全相同的语料、模式与
校验和统计；若双方命中数或校验和不一致，`tests/benchmark-test/bench_compare.py` 会拒绝
输出对比表。

场景矩阵：`{dense, sparse} × {bool, captures}`

- **dense** —— 每一行都命中；**sparse** —— 八分之一行命中
- **bool** —— 只调 `isMatch`；**captures** —— `search` + 读取第 1 组
- 每个场景每轮扫描 30 万行短文本，每次运行 5 轮

协议规则：

1. 两侧都用本机代码生成构建：

   ```text
   zig build -Doptimize=ReleaseFast -Dcpu=native bench
   cmake -S tests/benchmark-test -B tests/benchmark-test/ctre-build -DCMAKE_BUILD_TYPE=Release
   cmake --build tests/benchmark-test/ctre-build --config Release
   ```

2. 取 N 次运行的最优值（每场景 N ≥ 3，越多越好）：

   ```text
   python tests/benchmark-test/bench_compare.py --zcre tests/benchmark-test/zcre-bench \
       --ctre tests/benchmark-test/ctre-build/ctre-bench --rounds 5 --repeats 3
   ```

3. 提交优化时必须同时提交测量它的表格以及测量环境；不要混用不同机器或
   不同编译参数得到的数据。

如果改动让某个场景回退、另一个场景提升，请在 PR 里明确说明。

注意各工作流的职责划分：

- **功能测试工作流**（`functional-test.yml`）负责*功能性*门槛：三个平台的测试套件，
  必须通过。
- **差分测试工作流**（`differential-test.yml`）对照锚定版本 PCRE2 基准实现
  度量*语义漂移*：逐模式编译探针并在每个输入上比较捕获结果。zcre 的编译期
  拒绝（compile_error）是数据而非失败；真正的失配（mismatch）同样是数据——
  运行器的退出码只反映流程本身是否正确执行，失配会如实出现在报告与摘要中
  供审查。推送到 `main` 时，publish 任务用 `zig build result-publish` 重写两份
  README、官网对比页与官网首页（en/zh）中的差分摘要区块，并生成
  `website/data/differential-result*.md` 完整报告；发布不限来源，CI 通过
  `--signature "CI · GitHub Actions"` 为自己的运行署名。锚定的 PCRE2 版本需要
  在其专属 PR 中有意识地升级，因为上游版本会改变匹配行为。
- **基准测试工作流**（`benchmark-test.yml`）是*信息性*的性能集成测试：没有
  耗时阈值，不会因为 zcre 比 CTRE 快或慢而失败；只有当基准程序完全跑不出
  数据时才会失败。推送到 `main` 后，它还会刷新 `website/data/benchmark-results.md`
  与两份 README 中的基准表格，保证项目介绍中的性能数据始终是最新一次
  CI 实测结果。

官网没有专门的部署工作流：`website/` 下的 Astro/Starlight 站点通过
Cloudflare 的 Git 集成部署到 Cloudflare Pages，每次推送到 `main` 后自动
重建。开发站点：`cd website && pnpm install && pnpm run dev`。

## 适合新手的贡献方向

- **扩充差分覆盖。** 向 `tests/differential-test/data/patterns.zig` 中对应类别的
  子数组添加新模式（在 `data/labels.zig` 与 `data/labels.zh-CN.zig` 补上对应标签），并用
  `zig build pattern-validate` 重新验证。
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
