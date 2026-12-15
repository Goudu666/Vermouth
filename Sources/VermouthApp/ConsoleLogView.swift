#if os(macOS)
import SwiftUI
import VermouthCore

struct ConsoleLogView: View {
    @Bindable var viewModel: AppViewModel
    let bottle: Bottle

    @State private var searchText: String = ""
    @State private var selectedStreamFilter: StreamFilter = .all
    @State private var autoScroll: Bool = true
    @State private var isShowingCustomDebugPopover: Bool = false
    @State private var customDebugDraft: String = ""
    @State private var levelFilter: LevelFilter = .hideNoise

    /// 按 Wine 日志级别筛选（`fixme` / `trace` 在多数游戏里会刷屏，默认隐藏）。
    private enum LevelFilter: String, CaseIterable, Identifiable {
        case all = "全部级别"
        case hideNoise = "隐藏 fixme/trace"
        case warningsAndErrors = "仅警告与错误"
        case errorsOnly = "仅错误"

        var id: Self { self }

        func accepts(_ level: WineLogLevel) -> Bool {
            switch self {
            case .all: true
            case .hideNoise: level != .fixme && level != .trace
            case .warningsAndErrors: level == .error || level == .warning
            case .errorsOnly: level == .error
            }
        }
    }

    private enum StreamFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case stderr = "stderr"
        case stdout = "stdout"
        case system = "系统"

        var id: Self { self }
    }

    private var isLoadDllEnabled: Bool {
        bottle.config.wineDebugChannels.localizedCaseInsensitiveContains("+loaddll")
    }

    private var filteredLines: [ConsoleEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return viewModel.liveLogLines.filter { entry in
            let line = entry.line
            switch selectedStreamFilter {
            case .all:
                break
            case .stderr:
                if line.stream != .stderr { return false }
            case .stdout:
                if line.stream != .stdout { return false }
            case .system:
                if line.stream != .system { return false }
            }
            if line.stream != .system && !levelFilter.accepts(entry.classification.level) {
                return false
            }
            if query.isEmpty {
                return true
            }
            return line.text.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        let lines = filteredLines
        VStack(spacing: 0) {
            consoleToolbar(lines)
            Divider()

            if !viewModel.diagnosticFindings.isEmpty {
                diagnosticsBannerList
                Divider()
            }

            if viewModel.liveLogLines.isEmpty {
                ContentUnavailableView {
                    Label("暂无实时运行日志", systemImage: "terminal")
                } description: {
                    Text(
                        "在「程序」页面启动应用、运行安装包或拉起 winecfg 后，子进程的 stdout / stderr 将在此流式呈现，并自动匹配常见闪退原因。"
                    )
                } actions: {
                    Button {
                        viewModel.openBottleLogsDirectory(for: bottle)
                    } label: {
                        Label("在 Finder 中查看历史日志文件", systemImage: "folder")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lines.isEmpty {
                ContentUnavailableView("当前筛选没有匹配的日志", systemImage: "line.3.horizontal.decrease.circle")
            } else {
                logStreamList(lines)
            }
        }
        .onAppear {
            customDebugDraft = bottle.config.wineDebugChannels
        }
        .onChange(of: bottle.config.wineDebugChannels) { _, newValue in
            customDebugDraft = newValue
        }
    }

    // MARK: - Toolbar

    private func consoleToolbar(_ lines: [ConsoleEntry]) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                if viewModel.isRunningProcess {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("运行中")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.12), in: Capsule())
                } else {
                    PillBadge(text: "空闲", systemImage: "pause.circle", tint: .secondary)
                }

                Menu {
                    Button {
                        setDebugChannels("-all,err+all")
                    } label: {
                        if bottle.config.wineDebugChannels == "-all,err+all" {
                            Label("精简错误通道 (-all,err+all)", systemImage: "checkmark")
                        } else {
                            Text("精简错误通道 (-all,err+all)")
                        }
                    }

                    Button {
                        setDebugChannels("-all,err+all,+loaddll")
                    } label: {
                        if bottle.config.wineDebugChannels == "-all,err+all,+loaddll" {
                            Label("DLL 加载追踪 (-all,err+all,+loaddll)", systemImage: "checkmark")
                        } else {
                            Text("DLL 加载追踪 (-all,err+all,+loaddll)")
                        }
                    }

                    Button {
                        setDebugChannels("warn+all,err+all")
                    } label: {
                        if bottle.config.wineDebugChannels == "warn+all,err+all" {
                            Label("警告与错误 (warn+all,err+all)", systemImage: "checkmark")
                        } else {
                            Text("警告与错误 (warn+all,err+all)")
                        }
                    }

                    Divider()

                    Button("自定义 WINEDEBUG…") {
                        customDebugDraft = bottle.config.wineDebugChannels
                        isShowingCustomDebugPopover = true
                    }
                } label: {
                    Label(
                        isLoadDllEnabled ? "DLL 追踪" : "调试通道",
                        systemImage: "slider.horizontal.below.rectangle"
                    )
                }
                .controlSize(.small)
                .popover(isPresented: $isShowingCustomDebugPopover) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("自定义容器 WINEDEBUG 通道")
                            .font(.subheadline.weight(.semibold))
                        TextField("-all,err+all", text: $customDebugDraft)
                            .font(.caption.monospaced())
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                        HStack {
                            Spacer()
                            Button("应用") {
                                setDebugChannels(customDebugDraft)
                                isShowingCustomDebugPopover = false
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(12)
                }

                levelCounters
                Spacer()

                Button {
                    let joined = lines.map { entry in
                        let line = entry.line
                        return "[\(VermouthFormatters.formatConsoleTime(line.timestamp))] [\(line.stream.rawValue)] \(line.text)"
                    }.joined(separator: "\n")
                    viewModel.copyToClipboard(joined, label: "运行日志")
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .disabled(lines.isEmpty)

                Button {
                    viewModel.openBottleLogsDirectory(for: bottle)
                } label: {
                    Label("日志目录", systemImage: "folder")
                }
                .controlSize(.small)

                Button {
                    viewModel.clearConsoleLogs()
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .controlSize(.small)
                .disabled(viewModel.liveLogLines.isEmpty && viewModel.diagnosticFindings.isEmpty)

                if viewModel.isRunningProcess {
                    Button(role: .destructive) {
                        viewModel.stopActiveProcess()
                    } label: {
                        Label("停止进程", systemImage: "xmark.circle.fill")
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button(role: .destructive) {
                        Task {
                            await viewModel.killWineServer(for: bottle, force: false)
                        }
                    } label: {
                        Label("wineserver -k", systemImage: "stop.circle")
                    }
                    .controlSize(.small)
                }
            }
            HStack(spacing: 10) {
                Picker("通道", selection: $selectedStreamFilter) {
                    ForEach(StreamFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 210)
                .labelsHidden()

                Picker("级别", selection: $levelFilter) {
                    ForEach(LevelFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
                .help("按 Wine 日志级别筛选")

                TextField("过滤日志关键字…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 100, maxWidth: .infinity)

                Toggle("自动滚动", isOn: $autoScroll)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Diagnostic Cards

    private var diagnosticsBannerList: some View {
        ScrollView(.vertical) {
            VStack(spacing: 8) {
                ForEach(viewModel.diagnosticFindings) { finding in
                    DiagnosticFindingCard(
                        finding: finding,
                        onQuickFix: { fix in
                            Task {
                                await viewModel.performQuickFix(fix, findingID: finding.id)
                            }
                        },
                        onDismiss: {
                            viewModel.dismissDiagnosticFinding(id: finding.id)
                        },
                        onInstallRuntime: { verb in
                            viewModel.openRuntimeInstaller(preselecting: [verb])
                        }
                    )
                }
            }
            .padding(12)
        }
        .frame(maxHeight: 230)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Streaming Monospaced Log View

    private func logStreamList(_ lines: [ConsoleEntry]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(lines) { line in
                        logLineRow(line)
                            .id(line.id)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: lines.last?.id, initial: true) { _, lastID in
                guard autoScroll, let lastID else { return }
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private var levelCounters: some View {
        let counts = viewModel.liveLogLines.reduce(into: (errors: 0, warnings: 0)) { partial, line in
            switch line.classification.level {
            case .error: partial.errors += 1
            case .warning: partial.warnings += 1
            default: break
            }
        }
        if counts.errors > 0 {
            PillBadge(text: "\(counts.errors)", systemImage: "xmark.octagon.fill", tint: .red)
                .help("错误行数")
        }
        if counts.warnings > 0 {
            PillBadge(text: "\(counts.warnings)", systemImage: "exclamationmark.triangle.fill", tint: .orange)
                .help("警告行数")
        }
    }

    private func logLineRow(_ entry: ConsoleEntry) -> some View {
        let line = entry.line
        let classification = entry.classification
        let level = classification.level

        let (badgeLabel, badgeTint): (String, Color) = {
            switch line.stream {
            case .system:
                return ("SYS", .blue)
            case .stdout, .stderr:
                if level == .info {
                    return (line.stream == .stderr ? "ERR" : "OUT", .secondary)
                }
                return (level.badge, level.tint)
            }
        }()

        let textColor: Color = {
            if line.stream == .system { return Color.accentColor }
            return level == .info ? .primary : level.tint
        }()

        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(VermouthFormatters.formatConsoleTime(line.timestamp))
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)

            Text(badgeLabel)
                .font(.caption2.monospaced().weight(.bold))
                .foregroundStyle(badgeTint)
                .frame(width: 40, alignment: .leading)

            if let channel = classification.channel {
                Text(channel)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 4))
            }

            Text(classification.channel == nil ? line.text : classification.message)
                .font(.caption.monospaced())
                .fontWeight(level == .error ? .semibold : .regular)
                .foregroundStyle(textColor)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, level == .error ? 2 : 0)
        .padding(.horizontal, level == .error ? 4 : 0)
        .background(level == .error ? Color.red.opacity(0.08) : Color.clear, in: .rect(cornerRadius: 4))
    }

    private func setDebugChannels(_ channels: String) {
        let trimmed = channels.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? "-all,err+all" : trimmed
        Task {
            await viewModel.updateBottleConfig(for: bottle) { config in
                config.wineDebugChannels = effective
            }
        }
    }
}
#endif
