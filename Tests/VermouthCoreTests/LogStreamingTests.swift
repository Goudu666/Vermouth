import Foundation
import XCTest
@testable import VermouthCore

final class LogStreamingTests: XCTestCase {
    func testBatchLaunchPersistsBeforeDeliveryAndFlushesBothPipes() async throws {
        let root = try createTempDirectory(prefix: "vermouth-log-batches")
        defer { removeTempDirectory(root) }
        let longLine = String(repeating: "x", count: 16_383) + "中文"
        let capped = String(repeating: "y", count: 1_048_576)
        try Data("\(longLine)\r\n\(capped)尾行".utf8).write(to: root.appendingPathComponent("payload"))
        let engine = WineEngine(
            id: "test", name: "test", rootPath: "/", wineBinaryPath: "/bin/sh",
            wineserverPath: "/bin/false", version: "test", source: .custom, capabilities: .init()
        )
        let runner = WineRunner(
            paths: VermouthPaths(baseDirectory: root),
            commandRunner: LiveCommandRunner(),
            systemProber: MockSystemProber()
        )
        let plan = LaunchPlan(
            bottleID: UUID(), engine: engine, executablePath: "/bin/sh",
            arguments: ["-c", "printf 'first\\n\\nsecond\\r\\n'; sleep 2; /bin/cat payload; printf '错误' >&2; exit 13"],
            workingDirectory: root.path, logFilePath: root.appendingPathComponent("output.log").path,
            shellCommandPreview: "test"
        )

        let start = Date()
        var lines: [LogLine] = []
        for try await batch in runner.launchBatches(plan) {
            XCTAssertFalse(batch.isEmpty)
            if lines.isEmpty {
                XCTAssertLessThan(Date().timeIntervalSince(start), 1, "首行必须在子进程休眠期间到达")
                let file = try String(contentsOfFile: plan.logFilePath, encoding: .utf8)
                XCTAssertTrue(file.contains("[stdout] first\n"))
            }
            lines.append(contentsOf: batch)
        }

        XCTAssertEqual(lines.filter { $0.stream == .stdout }.map(\.text), [
            "first", "", "second", longLine, capped, "尾行",
        ])
        XCTAssertEqual(lines.filter { $0.stream == .stderr }.map(\.text), ["错误"])
        XCTAssertEqual(lines.last?.exitCode, 13)
        let file = try String(contentsOfFile: plan.logFilePath, encoding: .utf8)
        XCTAssertTrue(file.hasSuffix(lines.map { "[\($0.stream.rawValue)] \($0.text)\n" }.joined()))
    }
}
