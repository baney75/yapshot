import AppKit
import XCTest
@testable import Shotate
import ShotateCore

final class ShortcutChangeTests: XCTestCase {
    @MainActor func testEditingAndResettingCheckOwnershipBeforeSaving() async throws {
        var s = Settings()
        s.shortcuts["phonePhoto"] = "cmd+ctrl+k"
        s.shortcuts["captureWindow"] = "command+control+y"
        s.commandHotkeys = ["option+cmd+n": "example"]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        s.shortcuts["phoneVideo"] = ""
        try s.save(to: url)
        let saved = try Settings.load(from: url)
        XCTAssertEqual(saved.shortcut("phonePhoto"), Shortcut("cmd+ctrl+k"))
        XCTAssertNil(saved.shortcut("phoneVideo"))
        func conflict(_ value: String) -> String? {
            ShortcutsPane.conflict(value, for: "phonePhoto", settings: saved) { _ in
                XCTFail("Existing assignments and disabled bindings should skip the system probe")
                return false
            }
        }
        XCTAssertNotNil(ShortcutsPane.conflict("ctrl+cmd+k", for: nil, settings: saved) { _ in true })
        var legacy = saved
        legacy.commandHotkeys["cmd+option+n"] = "other"
        let rows = legacy.commandHotkeys.map { ($0.key, $0.value, $0.key) }
        XCTAssertNotNil(CommandsPane.conflict(in: rows, settings: legacy) { _ in true })
        for row in rows {
            XCTAssertNil(CommandsPane.conflict(in: [row], settings: legacy) { _ in false })
            XCTAssertNil(CommandsPane.conflict(in: [row, ("", "example", "")], settings: legacy) { _ in false })
        }
        XCTAssertNil(ShortcutsPane.conflict("cmd+option+n", for: nil, settings: saved, previousCommand: "option+cmd+n") { _ in false })
        XCTAssertNotNil(ShortcutsPane.conflict("cmd+ctrl+j", for: nil, settings: saved) { _ in false })
        XCTAssertNil(conflict("ctrl+cmd+k"))
        XCTAssertNil(conflict(""))
        XCTAssertTrue(try XCTUnwrap(conflict(Settings.defaultShortcuts["phonePhoto"]!)).contains("Capture Window"))
        XCTAssertTrue(try XCTUnwrap(conflict("cmd+option+n")).contains("Commands"))
        XCTAssertNotNil(ShortcutsPane.conflict("cmd+ctrl+j", for: "phonePhoto", settings: saved) { _ in false })
        XCTAssertNil(ShortcutsPane.conflict("cmd+ctrl+j", for: "phonePhoto", settings: saved) { _ in true })
    }
}
