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
            let url = dir.appendingPathComponent("\(tool).png")
            let editor = EditorWindowController(document: doc, fileURL: url, ownsFile: true, settings: Settings(), clipboard: board)
            var closed = 0
            editor.onClose = { _ in closed += 1 }
            editor.select(tool: tool)
            doc.add(Mark(tool: .box, color: RGBA.palette[0], start: CGPoint(x: 50, y: 50), end: CGPoint(x: 100, y: 100)))
            if tool == .arrow {
                let shiftEscape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
                    timestamp: 1, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false, keyCode: 53))
                XCTAssertTrue(editor.handleKey(shiftEscape))
                XCTAssertEqual(editor.canvas.tool, .select)
                XCTAssertEqual(closed, 0)
                editor.select(tool: tool)
            }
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
            XCTAssertEqual(board.data(forType: .png), try Data(contentsOf: url))
            let count = board.changeCount
            _ = editor.handleKey(event)
            XCTAssertEqual(board.changeCount, count)
            XCTAssertEqual(closed, 1)
        }
    }

    @MainActor func testEscapeBelongsToTextFieldDuringTyping() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let editor = EditorWindowController(document: Document(image: solidImage()), fileURL: url, ownsFile: true,
                                            settings: Settings(), clipboard: board)
        editor.select(tool: .text)
        let canvas = editor.canvas
        editor.window?.contentView?.layoutSubtreeIfNeeded()
        let point = canvas.convert(canvas.viewPoint(CGPoint(x: 50, y: 75)), to: nil)
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try click(.leftMouseDown))
        canvas.mouseUp(with: try click(.leftMouseUp))
        XCTAssertTrue(canvas.isEditingText)
        editor.onClose = { _ in XCTFail("Escape reached the editor while typing") }
        editor.window?.cancelOperation(nil)
        XCTAssertTrue(canvas.isEditingText)
        XCTAssertNil(board.data(forType: .png))
    }
}
