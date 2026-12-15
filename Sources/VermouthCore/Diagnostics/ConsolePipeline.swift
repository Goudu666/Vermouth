import Foundation

/// 固定容量的日志尾部，按写入顺序读取。覆盖最旧行时不搬动整块数组。
public struct LogTail<Element: Sendable>: RandomAccessCollection, Sendable {
    private let capacity: Int
    private var storage: [Element] = []
    private var head = 0

    public init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { storage.count }

    public subscript(position: Int) -> Element {
        precondition(position >= 0 && position < endIndex)
        return storage[(head + position) % capacity]
    }

    public mutating func append(contentsOf batch: Self) {
        if batch.capacity == capacity && batch.count == capacity {
            self = batch
        } else {
            for element in batch { append(element) }
        }
    }

    public mutating func append(_ element: Element) {
        if storage.count < capacity {
            storage.append(element)
        } else {
            storage[head] = element
            head = (head + 1) % capacity
        }
    }
}

/// 同一行只分类一次，筛选、计数和渲染共享结果。
public struct ConsoleEntry: Identifiable, Sendable {
    public let line: LogLine
    public let classification: WineLogClassification
    public var id: UUID { line.id }

    public init(_ line: LogLine) {
        self.line = line
        classification = line.stream == .system
            ? WineLogClassification(level: .info, channel: nil, message: line.text)
            : WineLogClassifier.classify(line.text)
    }
}

/// 每个会话独立处理日志。完整输出由 WineRunner 写盘，展示窗口截断不影响诊断。
public actor ConsolePipeline {
    public struct Update: Sendable {
        public fileprivate(set) var entries = LogTail<ConsoleEntry>(capacity: 2000)
        public fileprivate(set) var findings: [DiagnosticFinding] = []
        fileprivate var ids: Set<String> = []
    }

    private let publish: @MainActor @Sendable (Update) -> Void
    private let diagnoser = CrashDiagnoser()
    private var pending = Update()
    private var nextFlush = ContinuousClock.now
    private var timer: Task<Void, Never>?

    public init(publish: @escaping @MainActor @Sendable (Update) -> Void) {
        self.publish = publish
    }

    /// 首批和退出立即发送。持续输出时合并约 50 ms，稀疏输出也不会等到下一行才出现。
    public func consume(_ batches: AsyncThrowingStream<[LogLine], Error>) async throws -> Int32? {
        var exitCode: Int32?
        do {
            for try await batch in batches {
                try Task.checkCancellation()
                for line in batch {
                    pending.entries.append(ConsoleEntry(line))
                    if let code = line.exitCode { exitCode = code }
                    guard line.stream != .system else { continue }
                    for finding in diagnoser.diagnoseLine(line.text) where pending.ids.insert(finding.id).inserted {
                        pending.findings.append(finding)
                    }
                }
                if ContinuousClock.now >= nextFlush || exitCode != nil {
                    await flush()
                } else if timer == nil {
                    timer = Task { [nextFlush] in
                        do { try await Task.sleep(until: nextFlush, clock: .continuous) }
                        catch { return }
                        await self.flush()
                    }
                }
            }
        } catch {
            await flush()
            throw error
        }
        await flush()
        return exitCode
    }

    private func flush() async {
        timer?.cancel()
        timer = nil
        guard !pending.entries.isEmpty else { return }
        let update = pending
        pending = Update()
        nextFlush = .now + .milliseconds(50)
        await publish(update)
    }
}
