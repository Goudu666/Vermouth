#if os(macOS)
import Foundation
import VermouthCore

/// 每次扫描只解析一次路径。排序、搜索、卡片重绘都只读内存。
struct ProgramDiscovery: Sendable {
    let bottleID: UUID
    let prefixPath: String
    let index: ExecutableIndex
    private var paths: [String] = []
    private var pinned: Set<String> = []

    init(scanner: ExecutableScanner, bottle: Bottle) throws {
        bottleID = bottle.id
        prefixPath = bottle.prefixPath
        index = try scanner.scanIndex(prefixPath: bottle.prefixPath)
        updatePins(from: bottle)
    }

    mutating func updatePins(from bottle: Bottle) {
        let newPaths = bottle.apps.filter(\.isPinned).map(\.executablePath)
        guard paths != newPaths else { return }
        paths = newPaths
        pinned = Set(paths.map { AppViewModel.canonicalExecutableKey($0, prefixPath: prefixPath) })
    }

    func isPinned(_ executable: DiscoveredExecutable) -> Bool {
        guard let key = index.canonicalPaths[executable.id] else { return false }
        return pinned.contains(key)
    }
}
#endif
