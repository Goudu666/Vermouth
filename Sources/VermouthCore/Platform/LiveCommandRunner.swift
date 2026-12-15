import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// 支持一次交付同一轮管道读取中的完整行。自定义调度器仍可只实现逐行接口。
protocol BatchedCommandRunning: CommandRunning {
    func streamBatches(_ request: CommandRequest) -> AsyncThrowingStream<[ProcessStreamChunk], Error>
}

/// 生产环境子进程调度器（严格遵循 L-009）：
/// - 并发排空 `stdout` 与 `stderr` 双管道，杜绝 64KB 管道缓冲死锁
/// - 按 `0x0A` (`\n`) 字节边界缓冲并容错解码 UTF-8（兼容 GBK/Shift-JIS 与跨块多字节字符）
/// - 通过 `DispatchGroup` 同步双管道 EOF 与进程退出，确保 `.exited` 绝不早于最后一行日志发出
/// - 绑定 `AsyncThrowingStream` 取消回调至 `process.terminate()`
public final class LiveCommandRunner: BatchedCommandRunning, Sendable {
    private static let readChunkSize = 16_384
    private static let maximumSingleLineBytes = 1_048_576

    public init() {}

    public func run(_ request: CommandRequest) async throws -> CommandResult {
        var stdoutLines: [String] = []
        var stderrLines: [String] = []
        var exitCode: Int32 = -1

        for try await batch in streamBatches(request) {
            for chunk in batch {
                switch chunk {
                case let .stdout(line):
                    stdoutLines.append(line)
                case let .stderr(line):
                    stderrLines.append(line)
                case let .exited(code):
                    exitCode = code
                }
            }
        }

        return CommandResult(
            exitCode: exitCode,
            stdout: stdoutLines.joined(separator: "\n"),
            stderr: stderrLines.joined(separator: "\n")
        )
    }

    public func stream(_ request: CommandRequest) -> AsyncThrowingStream<ProcessStreamChunk, Error> {
        streamBatches(request).unbatched()
    }

    func streamBatches(_ request: CommandRequest) -> AsyncThrowingStream<[ProcessStreamChunk], Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: request.executablePath)
            process.arguments = request.arguments
            process.standardInput = FileHandle.nullDevice

            if let workingDirectory = request.workingDirectory, !workingDirectory.isEmpty {
                process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory, isDirectory: true)
            }

            if request.inheritEnvironment {
                var merged = ProcessInfo.processInfo.environment
                for (key, value) in request.environment {
                    merged[key] = value
                }
                process.environment = merged
            } else {
                process.environment = request.environment
            }

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdoutReadBox = FileHandleBox(stdoutPipe.fileHandleForReading)
            let stderrReadBox = FileHandleBox(stderrPipe.fileHandleForReading)
            let controller = ProcessController(process: process)

            let completionGroup = DispatchGroup()
            completionGroup.enter() // process termination
            completionGroup.enter() // stdout EOF
            completionGroup.enter() // stderr EOF

            process.terminationHandler = { terminatedProcess in
                if controller.recordTermination(status: terminatedProcess.terminationStatus) {
                    completionGroup.leave()
                }
            }

            continuation.onTermination = { termination in
                if case .cancelled = termination {
                    controller.cancelAndTerminate()
                }
            }

            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                if controller.recordTermination(status: -1) {
                    completionGroup.leave()
                }
                completionGroup.leave() // stdout reader never started
                completionGroup.leave() // stderr reader never started
                stdoutReadBox.close()
                stderrReadBox.close()
                continuation.finish(
                    throwing: VermouthError.ioError(
                        operation: "spawnProcess",
                        path: request.executablePath,
                        underlyingDescription: error.localizedDescription
                    )
                )
                return
            }

            controller.markLaunched()

            let stdoutQueue = DispatchQueue(
                label: "io.github.goudu666.vermouth.process.stdout.\(UUID().uuidString)",
                qos: .userInitiated
            )
            let stderrQueue = DispatchQueue(
                label: "io.github.goudu666.vermouth.process.stderr.\(UUID().uuidString)",
                qos: .userInitiated
            )
            let finishQueue = DispatchQueue(
                label: "io.github.goudu666.vermouth.process.finish.\(UUID().uuidString)",
                qos: .userInitiated
            )

            stdoutQueue.async {
                defer {
                    stdoutReadBox.close()
                    completionGroup.leave()
                }
                Self.drainPipe(
                    handleBox: stdoutReadBox,
                    controller: controller,
                    isStdErr: false,
                    continuation: continuation
                )
            }

            stderrQueue.async {
                defer {
                    stderrReadBox.close()
                    completionGroup.leave()
                }
                Self.drainPipe(
                    handleBox: stderrReadBox,
                    controller: controller,
                    isStdErr: true,
                    continuation: continuation
                )
            }

            completionGroup.notify(queue: finishQueue) {
                if let exitCode = controller.markFinishedAndGetExitCode() {
                    continuation.yield([.exited(exitCode)])
                }
                continuation.finish()
            }
        }
    }

    // MARK: - Concurrent Pipe Draining & Line Buffering

    private static func drainPipe(
        handleBox: FileHandleBox,
        controller: ProcessController,
        isStdErr: Bool,
        continuation: AsyncThrowingStream<[ProcessStreamChunk], Error>.Continuation
    ) {
        var buffer = [UInt8](repeating: 0, count: readChunkSize)
        var partial: [UInt8] = []

        func event(_ bytes: ArraySlice<UInt8>) -> ProcessStreamChunk {
            let trimmed = bytes.last == 0x0D ? bytes.dropLast() : bytes
            let decoded = String(decoding: trimmed, as: UTF8.self)
            return isStdErr ? .stderr(decoded) : .stdout(decoded)
        }

        while true {
            let count = handleBox.readChunk(into: &buffer)
            guard count > 0 else { break }
            guard !controller.isCancelled else { continue }

            var batch: [ProcessStreamChunk] = []
            var start = 0
            while start < count {
                let limit = min(count, start + maximumSingleLineBytes - partial.count)
                let newline = buffer[start..<limit].firstIndex(of: 0x0A)
                let end = newline ?? limit
                let segment = buffer[start..<end]
                if partial.isEmpty, newline != nil {
                    // 整行直接从读取缓冲区解码，只有跨块的行才复制暂存。
                    batch.append(event(segment))
                } else {
                    partial.append(contentsOf: segment)
                    if newline != nil || partial.count == maximumSingleLineBytes {
                        batch.append(event(partial[...]))
                        partial.removeAll(keepingCapacity: true)
                    }
                }
                start = newline == nil ? end : end + 1
            }
            // 只合并已到达的数据，不阻塞等下一行（L-017）。
            if !batch.isEmpty { continuation.yield(batch) }
        }

        if !partial.isEmpty, !controller.isCancelled {
            continuation.yield([event(partial[...])])
        }
    }
}

// MARK: - Swift 6 Concurrency Helpers

/// 兼容逐行消费的 API，退出、错误和取消都沿用同一条管道。
extension AsyncThrowingStream where Failure == Error {
    func unbatched<Line: Sendable>() -> AsyncThrowingStream<Line, Error> where Element == [Line] {
        AsyncThrowingStream<Line, Error> { continuation in
            let task = Task {
                do {
                    for try await batch in self {
                        for line in batch { continuation.yield(line) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}

/// 封装单一队列独占读取的 `FileHandle`，隔离非 `Sendable` 类型以通过 Swift 6 严格并发检查。
private final class FileHandleBox: @unchecked Sendable {
    private let handle: FileHandle

    init(_ handle: FileHandle) {
        self.handle = handle
    }

    /// 单次 POSIX `read(2)`：管道里**有任何字节就立即返回**，保证日志逐行实时送达（L-017）。
    /// 注意：`FileHandle.read(upToCount:)` 对管道会一直阻塞到凑满 `maxBytes` 或 EOF，
    /// 导致 Wine 日志只能在进程退出时一次性出现，因此严禁在流式读取中使用。
    /// 复用每个管道独占的缓冲区，返回 0 表示 EOF 或不可恢复的读错误。
    func readChunk(into buffer: inout [UInt8]) -> Int {
        let fd = handle.fileDescriptor
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                read(fd, raw.baseAddress, raw.count)
            }
            if count >= 0 { return count }
            if errno != EINTR { return 0 }
        }
    }

    func close() {
        try? handle.close()
    }
}

/// 线程安全管理子进程启动、取消终止与退出码状态的同步控制器。
private final class ProcessController: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var launched = false
    private var cancelled = false
    private var didTerminate = false
    private var terminationRecorded = false
    private var finished = false
    private var exitCode: Int32 = -1

    init(process: Process) {
        self.process = process
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func markLaunched() {
        let shouldTerminate: Bool = lock.withLock {
            launched = true
            guard cancelled && !didTerminate else { return false }
            didTerminate = true
            return true
        }
        if shouldTerminate && process.isRunning {
            Self.terminate(process)
        }
    }

    func recordTermination(status: Int32) -> Bool {
        lock.withLock {
            guard !terminationRecorded else { return false }
            terminationRecorded = true
            exitCode = status
            return true
        }
    }

    func cancelAndTerminate() {
        let shouldTerminate: Bool = lock.withLock {
            cancelled = true
            guard launched && !didTerminate else { return false }
            didTerminate = true
            return true
        }
        if shouldTerminate && process.isRunning {
            Self.terminate(process)
        }
    }

    /// macOS：发送 SIGTERM（`Process.terminate()`），给 Wine 正常退出的机会。
    /// Linux：swift-corelibs-foundation 从 libdispatch 工作线程 `posix_spawn`，子进程继承了屏蔽 SIGTERM 的信号掩码，
    /// SIGTERM 永远不会送达（L-018），因此直接发送不可屏蔽的 SIGKILL。
    fileprivate static func terminate(_ process: Process) {
        #if os(Linux)
        _ = kill(process.processIdentifier, SIGKILL)
        #else
        process.terminate()
        #endif
    }

    func markFinishedAndGetExitCode() -> Int32? {
        lock.withLock {
            guard !finished else { return nil }
            finished = true
            guard !cancelled else { return nil }
            return exitCode
        }
    }
}
