import AppKit
import XCTest
@testable import Shotate
import ShotateCore

extension ShotateCoreTests {
    @MainActor func testOneEscapeCopiesAndClosesWithToolOrSelection() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: dir) }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        for tool in [Tool.arrow, .highlight, .select] {
            let doc = Document(image: solidImage())
            let url = dir.appendingPathComponent("sample.png")
            let editor = EditorWindowController(document: doc, fileURL: url, ownsFile: true, settings: Settings(), clipboard: board)
            var closed = 0
            editor.onClose = { _ in closed += 1 }
            editor.select(tool: tool)
            doc.add(Mark(tool: .box, color: RGBA.palette[0], start: CGPoint(x: 50, y: 50), end: CGPoint(x: 100, y: 100)))
            if tool == .select {
                let canvas = editor.canvas
                editor.window?.contentView?.layoutSubtreeIfNeeded()
                let point = canvas.convert(canvas.viewPoint(CGPoint(x: 50, y: 75)), to: nil)
                canvas.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
                XCTAssertTrue(canvas.hasSelection)
            }
            board.clearContents()
            if tool == .highlight { editor.window?.cancelOperation(nil) }
            else { editor.window?.keyDown(with: event) }
            XCTAssertEqual(closed, 1)
            XCTAssertNotNil(board.data(forType: .png))
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            let count = board.changeCount
            _ = editor.handleKey(event)
            XCTAssertEqual(board.changeCount, count)
            XCTAssertEqual(closed, 1)
        }
    }
}
