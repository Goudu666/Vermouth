# HANDOFF · Vermouth 开发快照

```yaml
baton_holder: claude
next_holder: antigravity
main_dev_branch: claude/project-thread-wsp3r9
main_dev_commit: 6b9c421
review_branch: goudu/performance
last_known_commit: c0ef65a
last_ci_run: 49655779359
last_package_run: 49655779453
updated_at: 2026-12-16T07:04+09:00
updated_by: Goudu666
```

## 1. 当前状态

[草稿 PR #2](https://github.com/Goudu666/Vermouth/pull/2) 在独立分支整合了 [PR #1](https://github.com/Goudu666/Vermouth/pull/1) 的程序库和 `fix/steam-diagnostics-graphics-engine` 的兼容性修复。主开发分支与 `main` 均未写入，持棒者不变。代码为 `c0ef65a`，本次交接提交只更新文档。

- [CI](https://github.com/Goudu666/Vermouth/actions/runs/49655779359) Linux 通过，macOS 未取得 runner。[Release 打包](https://github.com/Goudu666/Vermouth/actions/runs/49655779453) 同样未取得 runner。上一个代码版本 `b50dc70` 的 [macOS 测试和打包](https://github.com/Goudu666/Vermouth/actions/runs/49655145406/job/152938334588) 与 [Release](https://github.com/Goudu666/Vermouth/actions/runs/49655145738) 通过，最新检查以 PR #2 为准。
- 程序库支持最近启动、按程序名或文件名搜索、唯一结果回车启动。同名程序显示环境，克隆后的卡片和会话按容器与程序联合定位。
- 引擎探测、目录扫描、日志分类和诊断已拆开处理。数据流见 [架构](ARCHITECTURE.md)，同机对照数据见 [实测](STATUS.md#性能实测)。
- 本地 Apple M5 已验证浅色程序库、真实图标、搜索、Wine 11.0 首次初始化、`cmd.exe` 输出及退出码。原目录中另有用户本地工作，公开 PR 只包含已公开的分支与本轮改动。

## 2. 下一步

| 优先级 | 工作 | 完成标准 |
|---|---|---|
| P0 | 做真实游戏的图形性能对照 | 同一存档、场景、分辨率和同步模式，分别记录 DX9 与 DXMT 适用程序的帧时间和兼容性 |
| P1 | 大量日志持续输入 | 测量高负载下常驻内存、待处理批次和首行延迟，区分写盘与诊断瓶颈 |
| P1 | 确认合并顺序 | #2 已含 #1 的现有提交，交由持棒者协调，是否合并由用户决定 |

## 3. 已知问题

- 同时只运行一个会话。界面只展示最近 2,000 行。持续输入快于消费者时，异步流仍可能积压。
- 尚未验证深色模式、安装器全流程、DX9 与 DXMT 游戏的实际帧率。启动器基准不能替代图形性能结果。
- Linux 上 HTTP 下载测试按 L-018 跳过。本机只有 Command Line Tools，SwiftPM 可以编译和打包，XCTest 依赖带 Xcode 的 macOS runner。

## 4. 续接提醒

切换容器时取消旧扫描，沿用 `ProgramDiscovery` 的内存查表。新增诊断分支时同步维护候选片段。所有 Wine 命令继续由 `EnvironmentBuilder` 生成计划，不在用户引擎目录写文件。合并前核实远端分支进展和 PR 实际检查状态。
