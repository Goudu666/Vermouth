import Foundation

/// 一次扫描的结果与路径索引。界面可用程序 ID 查询规范路径，不必在每次重绘时重新解析符号链接。
public struct ExecutableIndex: Equatable, Sendable {
    public let executables: [DiscoveredExecutable]
    public let canonicalPaths: [String: String]

    public init(executables: [DiscoveredExecutable] = [], canonicalPaths: [String: String] = [:]) {
        self.executables = executables
        self.canonicalPaths = canonicalPaths
    }
}

/// 容器内可执行程序与快捷方式扫描器：
/// - Pass 1：解析开始菜单与桌面 `.lnk` 快捷方式（最高保真度，保留参数与工作目录）
/// - Pass 2：有限深度扫描 `Program Files` 与 `Program Files (x86)` 中的 `.exe`
/// - 自动过滤卸载器、崩溃上报器、运行库安装包与 Wine 内置程序，按规范路径去重并确定性排序
public final class ExecutableScanner: ExecutableScanning, Sendable {
    private static let maxShortcutScanDepth = 6
    private static let maxProgramFilesScanDepth = 4

    private static let skippedProgramFilesDirectories: Set<String> = [
        "common files",
        "internet explorer",
        "windows media player",
        "windows nt",
        "windows defender",
        "windows mail",
        "windows photo viewer",
        "windows powershell",
        "windowsapps",
        "modifiablewindowsapps",
        "reference assemblies",
        "msbuild",
        "dotnet",
        "uninstall information",
    ]

    public init() {}

    public func scan(prefixPath: String) throws -> [DiscoveredExecutable] {
        try scanIndex(prefixPath: prefixPath).executables
    }

    public func scanIndex(prefixPath: String) throws -> ExecutableIndex {
        try Task.checkCancellation()
        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
        guard isDirectory(atPath: prefixURL.path) else {
            throw VermouthError.invalidPrefixPath(
                path: prefixPath,
                reason: "WINEPREFIX 目录不存在或不是有效目录"
            )
        }

        let driveCURL = prefixURL.appendingPathComponent("drive_c", isDirectory: true)
        guard isDirectory(atPath: driveCURL.path) else {
            return ExecutableIndex()
        }

        let driveRoot = canonicalKey(for: driveCURL.path)
        let windowsPrefix = driveRoot.hasSuffix("/") ? "\(driveRoot)windows/" : "\(driveRoot)/windows/"
        var discoveredByCanonicalPath: [String: DiscoveredExecutable] = [:]

        // 同一目标优先保留开始菜单的参数和工作目录，同级按目录遍历顺序选第一项。
        let shortcutRoots = try collectShortcutDirectories(driveCURL: driveCURL)
        for (directoryURL, source) in shortcutRoots {
            let lnkFiles = try collectFiles(
                in: directoryURL,
                matchingExtension: "lnk",
                maxDepth: Self.maxShortcutScanDepth,
                skipDirectory: { _ in false }
            )
            for lnkURL in lnkFiles {
                try Task.checkCancellation()
                guard let executable = parseShortcutExecutable(
                    lnkURL: lnkURL,
                    source: source,
                    prefixURL: prefixURL
                ) else { continue }
                let key = canonicalKey(for: executable.executablePath)
                guard !key.hasPrefix(windowsPrefix) else { continue }
                if let existing = discoveredByCanonicalPath[key],
                   priorityRank(existing.source) <= priorityRank(source) {
                    continue
                }
                discoveredByCanonicalPath[key] = executable
            }
        }

        // Program Files 只补充还没有快捷方式的程序。
        let programFilesRoots = [
            driveCURL.appendingPathComponent("Program Files", isDirectory: true),
            driveCURL.appendingPathComponent("Program Files (x86)", isDirectory: true),
        ]

        for rootURL in programFilesRoots where isDirectory(atPath: rootURL.path) {
            let exeFiles = try collectFiles(
                in: rootURL,
                matchingExtension: "exe",
                maxDepth: Self.maxProgramFilesScanDepth,
                skipDirectory: { dirName in
                    let lower = dirName.lowercased()
                    return Self.skippedProgramFilesDirectories.contains(lower)
                        || lower.hasPrefix("windows ")
                        || lower.hasPrefix("uninstall")
                }
            )

            for exeURL in exeFiles {
                try Task.checkCancellation()
                let fileName = exeURL.lastPathComponent
                guard !Self.isNoiseExecutable(fileName: fileName) else {
                    continue
                }

                let canonical = canonicalKey(for: exeURL.path)
                if canonical.hasPrefix(windowsPrefix) || discoveredByCanonicalPath[canonical] != nil {
                    continue
                }

                let displayName = exeURL.deletingPathExtension().lastPathComponent
                let workingDir = exeURL.deletingLastPathComponent().standardizedFileURL.path

                discoveredByCanonicalPath[canonical] = DiscoveredExecutable(
                    name: displayName,
                    executablePath: exeURL.standardizedFileURL.path,
                    arguments: [],
                    workingDirectory: workingDir,
                    source: .programFilesScan
                )
            }
        }

        // 去重后再读 PE 头，同一游戏有多个启动入口也只读一次。
        var executables: [DiscoveredExecutable] = []
        var canonicalPaths: [String: String] = [:]
        executables.reserveCapacity(discoveredByCanonicalPath.count)
        canonicalPaths.reserveCapacity(discoveredByCanonicalPath.count)
        for (path, candidate) in discoveredByCanonicalPath {
            try Task.checkCancellation()
            var entry = candidate
            entry.architecture = (try? PEInspector.inspect(fileAtPath: entry.executablePath))?.architecture ?? .unknown
            canonicalPaths[entry.id] = path
            executables.append(entry)
        }
        executables.sort { lhs, rhs in
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.executablePath.lowercased() < rhs.executablePath.lowercased()
        }
        try Task.checkCancellation()
        return ExecutableIndex(executables: executables, canonicalPaths: canonicalPaths)
    }

    // MARK: - Shortcut Discovery & Parsing

    private func collectShortcutDirectories(
        driveCURL: URL
    ) throws -> [(URL, DiscoveredExecutable.DiscoverySource)] {
        var directories: [(URL, DiscoveredExecutable.DiscoverySource)] = []
        var seenCanonicalDirs = Set<String>()

        func appendIfExists(_ url: URL, source: DiscoveredExecutable.DiscoverySource) {
            guard isDirectory(atPath: url.path) else { return }
            let key = canonicalKey(for: url.path)
            if seenCanonicalDirs.insert(key).inserted {
                directories.append((url, source))
            }
        }

        // All-users Start Menu
        appendIfExists(
            driveCURL.appendingPathComponent("ProgramData/Microsoft/Windows/Start Menu", isDirectory: true),
            source: .startMenuShortcut
        )

        // Per-user Start Menu & Desktop (including Public)
        let usersDir = driveCURL.appendingPathComponent("users", isDirectory: true)
        if isDirectory(atPath: usersDir.path),
           let userEntries = try? FileManager.default.contentsOfDirectory(
               at: usersDir,
               includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
               options: [.skipsHiddenFiles]
           )
        {
            for userDir in userEntries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                try Task.checkCancellation()
                let values = try? userDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else {
                    continue
                }
                appendIfExists(
                    userDir.appendingPathComponent("AppData/Roaming/Microsoft/Windows/Start Menu", isDirectory: true),
                    source: .startMenuShortcut
                )
                appendIfExists(
                    userDir.appendingPathComponent("Desktop", isDirectory: true),
                    source: .desktopShortcut
                )
            }
        }

        // Explicit fallback for Public Desktop in case of unusual casing
        appendIfExists(
            driveCURL.appendingPathComponent("users/Public/Desktop", isDirectory: true),
            source: .desktopShortcut
        )

        return directories
    }

    private func parseShortcutExecutable(
        lnkURL: URL,
        source: DiscoveredExecutable.DiscoverySource,
        prefixURL: URL
    ) -> DiscoveredExecutable? {
        let shortcutStem = lnkURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerStem = shortcutStem.lowercased()
        if lowerStem.contains("uninstall") || lowerStem.contains("卸载") {
            return nil
        }

        guard let linkInfo = try? ShellLinkParser.parse(fileAtPath: lnkURL.path),
              let rawTarget = linkInfo.targetPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTarget.isEmpty
        else {
            return nil
        }

        guard let resolvedTargetPath = resolveShortcutTargetPath(
            rawTarget,
            relativeTo: lnkURL.deletingLastPathComponent(),
            prefixPath: prefixURL.path
        ) else {
            return nil
        }

        let targetURL = URL(fileURLWithPath: resolvedTargetPath).standardizedFileURL
        guard !Self.isNoiseExecutable(fileName: targetURL.lastPathComponent),
              isRegularFile(atPath: targetURL.path) else {
            return nil
        }

        let workingDirectory: String
        if let rawWorkingDir = linkInfo.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawWorkingDir.isEmpty,
           let resolvedWorkingDir = resolveShortcutTargetPath(
               rawWorkingDir,
               relativeTo: lnkURL.deletingLastPathComponent(),
               prefixPath: prefixURL.path
           ),
           isDirectory(atPath: resolvedWorkingDir)
        {
            workingDirectory = URL(fileURLWithPath: resolvedWorkingDir).standardizedFileURL.path
        } else {
            workingDirectory = targetURL.deletingLastPathComponent().standardizedFileURL.path
        }

        let parsedArgs = Self.parseWindowsArguments(linkInfo.arguments)
        let displayName = shortcutStem.isEmpty
            ? targetURL.deletingPathExtension().lastPathComponent
            : shortcutStem

        return DiscoveredExecutable(
            name: displayName,
            executablePath: targetURL.path,
            arguments: parsedArgs,
            workingDirectory: workingDirectory,
            source: source
        )
    }

    private func resolveShortcutTargetPath(
        _ rawPath: String,
        relativeTo baseDirectory: URL,
        prefixPath: String
    ) -> String? {
        if let unixFromDrive = ShellQuoting.toUnixPath(windowsPath: rawPath, prefixPath: prefixPath) {
            return unixFromDrive
        }
        if rawPath.hasPrefix("/") {
            return URL(fileURLWithPath: rawPath).standardizedFileURL.path
        }
        // Fallback for relative Windows paths from HasRelativePath
        let posixRelative = rawPath.replacingOccurrences(of: "\\", with: "/")
        return baseDirectory.appendingPathComponent(posixRelative).standardizedFileURL.path
    }

    // MARK: - Bounded Filesystem Walk

    private func collectFiles(
        in rootDirectory: URL,
        matchingExtension targetExtension: String,
        maxDepth: Int,
        skipDirectory: (String) -> Bool
    ) throws -> [URL] {
        var collected: [URL] = []
        let expectedExt = targetExtension.lowercased()
        #if os(macOS)
        let keys: [URLResourceKey] = [.fileResourceTypeKey]
        #else
        // swift-corelibs-foundation 的 fileResourceType 可能为空，沿用独立属性区分链接和文件。
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        #endif
        let requested = Set(keys)

        func walk(_ directory: URL, depth: Int) throws {
            try Task.checkCancellation()
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else {
                return
            }

            // 大型游戏目录中绝大多数都是资源文件。先过滤，再按文件名排序，保留原有深度优先顺序。
            var candidates: [(name: String, url: URL, directory: Bool)] = []
            for entry in entries {
                try Task.checkCancellation()
                guard let values = try? entry.resourceValues(forKeys: requested) else { continue }
                #if os(macOS)
                let isDirectory = values.fileResourceType == .directory
                let isFile = values.fileResourceType == .regular
                #else
                guard values.isSymbolicLink != true else { continue }
                let isDirectory = values.isDirectory == true
                let isFile = values.isRegularFile == true
                #endif
                if isDirectory, depth < maxDepth {
                    let name = entry.lastPathComponent
                    if !skipDirectory(name) {
                        candidates.append((name, entry, true))
                    }
                } else if isFile, entry.pathExtension.lowercased() == expectedExt {
                    candidates.append((entry.lastPathComponent, entry, false))
                }
                // .symbolicLink 不进入候选列表，避免递归越界和目录环。
            }
            candidates.sort { $0.name < $1.name }
            for candidate in candidates {
                if candidate.directory {
                    try walk(candidate.url, depth: depth + 1)
                } else {
                    collected.append(candidate.url)
                }
            }
        }

        try walk(rootDirectory, depth: 0)
        return collected
    }

    // MARK: - Filtering, Priority & Argument Helpers

    internal static func isNoiseExecutable(fileName: String) -> Bool {
        let lower = fileName.lowercased()
        guard lower.hasSuffix(".exe") else { return true }
        let stem = String(lower.dropLast(4))

        if stem.hasPrefix("unins") || stem.contains("uninstall") {
            return true
        }
        if stem.hasPrefix("vc_redist") || stem.hasPrefix("vcredist") {
            return true
        }
        if stem == "dxsetup" || stem == "dxwebsetup" {
            return true
        }
        if stem.hasPrefix("crashreport")
            || stem.hasPrefix("unitycrashhandler")
            || stem.hasPrefix("crashpad_handler")
            || stem.hasPrefix("cef_helper")
            || stem.hasPrefix("dotnet")
        {
            return true
        }
        return false
    }

    internal static func parseWindowsArguments(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var arguments: [String] = []
        var current = ""
        var inQuotes = false
        var hasToken = false

        for char in trimmed {
            if char == "\"" {
                inQuotes.toggle()
                hasToken = true
            } else if !inQuotes && char.isWhitespace {
                if hasToken {
                    arguments.append(current)
                    current.removeAll(keepingCapacity: true)
                    hasToken = false
                }
            } else {
                current.append(char)
                hasToken = true
            }
        }

        if hasToken {
            arguments.append(current)
        }
        return arguments
    }

    private func priorityRank(_ source: DiscoveredExecutable.DiscoverySource) -> Int {
        switch source {
        case .startMenuShortcut:
            return 0
        case .desktopShortcut:
            return 1
        case .programFilesScan:
            return 2
        }
    }

    private func canonicalKey(for path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }

    private func isRegularFile(atPath path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }

    private func isDirectory(atPath path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
