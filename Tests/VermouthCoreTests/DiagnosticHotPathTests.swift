import XCTest
@testable import VermouthCore

final class DiagnosticHotPathTests: XCTestCase {
    private let diagnoser = CrashDiagnoser()

    func testAlternativeTriggersAndCaseInsensitiveMatching() {
        let examples = [
            (#"err:module:LdrInitializeThunk "Mod.dll" failed to initialize"#, "missing-dll-mod.dll"),
            ("/opt/bin/Mod.dll: cannot open shared object file", "missing-dll-mod.dll"),
            ("cannot open shared object file: /tmp/Render.dll", "missing-dll-render.dll"),
            ("code signature invalid", "quarantine-blocked"),
            ("Library Validation", "quarantine-blocked"),
            ("Operation not permitted: wine", "quarantine-blocked"),
            ("rosetta error: translation", "rosetta-missing"),
            ("err:module:process_init cannot start 32-bit", "architecture-mismatch"),
            ("wrong architecture", "architecture-mismatch"),
            ("fatal: winemetal", "graphics-init-failed"),
            ("vkCreateInstance failed", "graphics-init-failed"),
            ("Failed to initialize DXVK", "graphics-init-failed"),
            ("err:d3d:wined3d_adapter_init", "graphics-init-failed"),
            ("esync_init failed", "sync-mismatch"),
            ("version mismatch in wineserver", "sync-mismatch"),
            ("cannot find font", "font-or-locale"),
        ]
        for (line, expectedID) in examples {
            XCTAssertEqual(diagnoser.diagnoseLine(line.uppercased()).map(\.id), [expectedID], line)
        }
    }

    func testMixedSeparatorsAndMultipleFindingsPreserveOriginalOrder() {
        let combined = "err:font: failed to initialize DXVK, Adapter is not a DXVK adapter, msync_init"
        let dll = "err:module:import_dll Library 语言包.dll not found"
        let logs = "trace:module:clean\r\n  \(combined) \r\(dll)\u{2028}err:font:duplicate\nrosetta error:"
        let results = diagnoser.diagnose(logs: [logs])
        XCTAssertEqual(results.map(\.id), [
            "dxvk-adapter-mismatch", "sync-mismatch", "font-or-locale", "missing-dll-语言包.dll", "rosetta-missing",
        ])
        XCTAssertEqual(results.first?.matchedLine, combined)
        XCTAssertEqual(results.first { $0.category == .missingDLL }?.matchedLine, dll)
    }

    func testLongTokenDoesNotHideFollowingDLLAndPrefixHitsAloneAreInsufficient() {
        let token = String(repeating: "x", count: 65_536)
        let line = "cannot open shared object file: \(token)/Game.dll"
        XCTAssertEqual(diagnoser.diagnoseLine(line).first?.missingDLLName, "game.dll")
        XCTAssertTrue(diagnoser.diagnoseLine("trace:font: loading Metal font adapter, Object \(token)").isEmpty)
    }

    func testClassifierPreservesEntireMessageWithColons() {
        let message = #"C:\中文\游戏.exe::01:02:"#
        let parsed = WineLogClassifier.classify("trace:模块_1:" + message)
        XCTAssertEqual(parsed, WineLogClassification(level: .trace, channel: "模块_1", message: message))
    }
}
