# STATUS：项目现状（2026-12-16）

> 「做到哪了、靠不靠谱」的一页纸总览。代码层面的细节以 `docs/ARCHITECTURE.md` / `docs/INTERFACES.md` 为准；
> 正在进行的工作与接力信息看 `docs/HANDOFF.md`。每完成一个里程碑更新一次本文件。

## 1. 一句话现状

程序库支持按名称或文件名搜索，只有一个匹配项时可按回车启动。按 ⇧⌘A 切换到高级模式。已在 Apple M5 上用独立容器跑通 Wine 11.0 命令行程序，尚未测量 DX9 或 DXMT 游戏的帧率。

### 性能实测

Apple M5，macOS 26.5.1，Swift 6.3.3，arm64 Release。基线 `aa15fc2` 已经包含程序库及 Steam 兼容性修复，对照版本为 `b50dc70`。同机、同一份输入各运行一次，未清空系统缓存。CLI 计时包含进程启动，数值用于定位启动器开销，不能外推到 Windows 游戏帧率。

| 操作 | 优化前 | 优化后 | 耗时比（前 / 后） |
|---|---:|---:|---:|
| `vermouth engine list`，本机 Wine Stable 11.0 | 1,821.6 ms | 525.0 ms | 3.47× |
| `vermouth diagnose … --json`，20,000 行合成日志 | 2,227.6 ms | 12.34 ms | 180× |
| `vermouth scan … --json`，384 个程序与 10,240 个资源文件 | 240.5 ms | 87.55 ms | 2.75× |
| 扫描后判断 384 个程序中哪些已固定，含生成固定路径集合 | 379.04 ms | 1.66 ms | 228× |
| `vermouth bottle list --json`，一个容器含 192 条启动时间 | 36.62 ms | 9.47 ms | 3.87× |

- 引擎列表文本及三项 JSON 输出分别与基线一致。引擎首次调用可能受 Rosetta 和系统缓存影响。
- 日志由 `fixme:d3d` 和 `trace:loaddll` 交替组成，每 200 行中插入 5 条缺 DLL、字体、图形、Steam 可选组件和同步相关输出。两版都返回四项诊断，均忽略已知无害的 Steam 报错。
- 扫描样本位于独立 `VERMOUTH_HOME`，32 个目录各含 12 份最小 PE 头和 320 个空资源文件。固定项测量使用单独编译的 Swift 循环，前后均找到 192 项。新版本的集合构建约 1.54 ms，全部查表约 0.12 ms，均不含 SwiftUI 绘制。
- 本机使用同一套启动代码的本地集成版，搜索 `cmd.exe` 后按回车，首次初始化测试前缀并执行 Wine 内置命令提示符。日志含 `Vermouth-M5-OK` 和退出码 0。

## 2. PRD v0.1 模块完成度

| PRD 模块 | 代码位置 | 实现 | 单测 | 真机验证 |
|---|---|---|---|---|
| A 环境预检与引擎管理 | `Engines/EngineManager`、`Platform/LiveSystemProber` | ✅ 新 WoW64 单 `wine` / 双二进制 / 多来源扫描、能力探测 | ✅ | ✅ Wine Stable 11.0 |
| B 容器全生命周期 | `Bottles/BottleStore`、`Bottles/RegistryPatcher` | ✅ 新建/重命名/克隆/导入/删除、Win 版本、同步模式、DPI、虚拟桌面、Metal HUD、中文补全 | ✅ | ⏳ |
| C 图形转译层（核心） | `Graphics/GraphicsStackManager` | ✅ WineD3D / DXVK-macOS / DXMT，GitHub Releases 拉取 + 本地导入，`WINEDLLPATH_PREPEND` 零拷贝与 DLL 备份覆盖双模式 | ✅ | ⏳ 最关键的待验项 |
| D 安装、启动、发现、配方 | `Runner/*`、`Discovery/ExecutableScanner`、`Recipes/RecipeEngine` | ✅ `.exe`/`.msi`、`.lnk` 解析、Program Files 扫描、2 个内置配方、脱敏导出 | ✅ | ⏳ |
| E 实时日志与崩溃诊断 | `Platform/LiveCommandRunner`、`Diagnostics/CrashDiagnoser`、`Diagnostics/WineLogClassifier` | ✅ 真·实时流式（`read(2)`，L-017）、日志级别/通道识别、诊断卡片一键装运行库 | ✅ 含 <1s 首行延迟测试 | ⏳ |
| F 高级覆写与快照 | `Runner/DllOverrideFormatter`、`Snapshots/SnapshotManager` | ✅ 可视化 DLL Override + Mod 预设、SHA-256 原子快照回滚 | ✅ | ⏳ |
| 原生界面 | `Sources/VermouthApp/*` | ✅ NavigationSplitView + 4 个分区 + 预检/引擎/快照弹窗；品牌色板、程序卡片墙、转译链路、彩色日志、三步引导 | macOS CI 编译通过 | 已查看浅色程序库和高级模式入口 |
| 程序图标（新增） | `Inspection/PEIconExtractor`、`Inspection/ProgramIconCache` | ✅ Clean-Room 解析 `RT_GROUP_ICON` → 重建 `.ico`，按路径+大小+mtime 磁盘缓存；`vermouth icon` | ✅ 10 个 | ⏳ |
| 普通模式（程序库） | `App/LibraryView`、`App/ProgramDetailSheet`、`App/EnvironmentSetupView`、`Engines/EnvironmentSetupPlanner`、`Discovery/ProgramFileClassifier`、`Diagnostics/LaunchOutcome` | ✅ 拖入即添加、自动默认环境、一键准备环境、问题助手 | ✅ 模型单测 | 已验证搜索、回车启动、中文时间 |
| 运行库安装器（M3 提前） | `Runner/Winetricks`、`App/RuntimeInstallerSheet` | ✅ 19 个常用 verb 分类卡片、推荐预设、命令预览，经 `LaunchPlan` 执行（L-003） | ✅ | ⏳ |
| CLI | `Sources/VermouthCLI/*` | ✅ preflight / engine / bottle / graphics / run / scan / diagnose / snapshot / recipe / icon | 由 CI 冒烟覆盖 | ✅ Linux 冒烟通过 |
| 打包 | `Scripts/bundle-app.sh` | ✅ 无 Xcode 打包 + ad-hoc 签名 + App 图标（`Branding/AppIcon.icns`） | CI 校验图标存在 | ✅ Release 签名与启动 |

## 3. 测试与 CI

| 环境 | 结果 | 说明 |
|---|---|---|
| [macOS 与 Linux 检查](https://github.com/Goudu666/Vermouth/actions/runs/49655779359) | Linux 通过，macOS 未分配到 runner | 代码提交 `c0ef65a`，Linux 的 HTTP 下载用例按 L-018 跳过 |
| [Release 打包](https://github.com/Goudu666/Vermouth/actions/runs/49655779453) | macOS 未分配到 runner | 按 PR 生成构建产物 |
| [首轮 macOS](https://github.com/Goudu666/Vermouth/actions/runs/49655145406/job/152938334588) 和 [Release](https://github.com/Goudu666/Vermouth/actions/runs/49655145738) | ✅ 通过 | `b50dc70`，后续改动为 Linux 目录属性兼容和中文时间显示。最新状态见 [PR #2](https://github.com/Goudu666/Vermouth/pull/2) |
| 本地 Apple M5 | 已完成 | Release 构建、ad-hoc 签名、程序库实测与命令提示符冒烟。本机只有 Command Line Tools，XCTest 由 CI 运行 |

## 4. 质量亮点（值得在 README / 简历里讲的）

- **零依赖 Clean-Room**：自研 PE32/PE32+ 解析、Windows `.lnk` 解析、纯 Swift SHA-256、UTF-16LE 注册表生成，全部有单测。
- **透明可复现**：所有 Wine 进程都由同一个 `LaunchPlan` 生成，UI 里看到的命令就是实际执行的命令。
- **Clean-Room 图标提取**：不依赖 Wine 也不调用任何工具，直接从 `.exe` 资源段三级目录树里取出图标组并重建 `.ico`，程序库像游戏库一样有封面。
- **转译链路透明可视**：`64 位程序 → Rosetta 2 → Wine 11.0 → DXMT → Metal`，未就绪的环节以橙色警示。
- **教训驱动开发**：`LESSONS_LEARNED.md` 把实际问题沉淀为强制约束（如 APFS 大小写碰撞导致主程序被 CLI 覆盖、`ISO8601DateFormatter` 毫秒截断），每轮对抗审查。

## 5. 文档地图

| 文档 | 用途 | 维护方式 |
|---|---|---|
| `PRD.md` | 需求与边界 | 需求变化时改 |
| `docs/ARCHITECTURE.md` | 技术栈、分层、不变量 | 架构变化时改 |
| `docs/INTERFACES.md` | 协议、模型、JSON Schema、CLI 契约 | 接口变化时改 |
| `docs/LESSONS_LEARNED.md` | 生效约束 L-xxx + 每轮复盘 | 每轮追加 |
| `docs/STATUS.md` | 本文件：完成度与测试现状 | 里程碑时更新 |
| `docs/ROADMAP.md` | 接下来做什么 | 规划变化时改 |
| `docs/UI_PROPOSALS.md` | 界面与体验改进提案 | 提案 / 落地时改 |
| `docs/HANDOFF.md` | Agent 接力棒（快照） | 每次会话结束覆盖 |
| `docs/WORKLOG.md` | Agent 工作日志（历史） | 每次会话结束追加 |
| `AGENTS.md` → `CLAUDE.md` / `GEMINI.md` | Agent 共享规则 | 改 `AGENTS.md` 后运行同步脚本 |
