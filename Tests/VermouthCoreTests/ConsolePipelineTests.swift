import Foundation
import XCTest
@testable import VermouthCore

final class ConsolePipelineTests: XCTestCase {
    @MainActor
    func testBurstKeepsNewestLinesButDiagnosesEvenEvictedLinesBeforeExit() async throws {
        var updates: [ConsolePipeline.Update] = []
        let pipeline = ConsolePipeline { updates.append($0) }
        let stream = AsyncThrowingStream<[LogLine], Error> { output in
            output.yield([LogLine(stream: .stderr, text: "0024:warn:ole:first")])
            let error = LogLine(stream: .stderr, text: "0024:err:font:字体")
            output.yield([error, error] + (0..<2050).map { LogLine(stream: .stdout, text: "line-\($0)") })
            output.yield([LogLine(stream: .system, text: "exit", exitCode: 7)])
            output.finish()
        }
        let code = try await pipeline.consume(stream)
        XCTAssertEqual(code, 7)
        XCTAssertEqual(updates.first?.entries.first?.classification.level, .warning)
        XCTAssertEqual(updates.flatMap(\.findings).map(\.category), [.fontOrLocale])
        let last = try XCTUnwrap(updates.last?.entries.last)
        XCTAssertEqual(last.line.exitCode, 7)
        let burst = try XCTUnwrap(updates.first { $0.entries.count == 2000 })
        let start = burst.entries.last?.line.exitCode == nil ? 50 : 51
        XCTAssertEqual(burst.entries.first?.line.text, "line-\(start)")
    }

    @MainActor
    func testQuietChildPublishesPendingLinesBeforeEOF() async throws {
        let (stream, output) = AsyncThrowingStream<[LogLine], Error>.makeStream()
        let pipeline = ConsolePipeline { update in
            if update.entries.last?.line.text == "second" { output.finish() }
        }
        output.yield([LogLine(stream: .stdout, text: "first")])
        output.yield([LogLine(stream: .stdout, text: "second")])
        let timeout = Task {
            try await Task.sleep(for: .seconds(2))
            output.finish(throwing: CancellationError())
        }
        defer { timeout.cancel() }
        _ = try await pipeline.consume(stream)
    }
}
