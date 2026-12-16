import AppKit
import XCTest
@testable import Shotate
import ShotateCore

extension ShotateCoreTests {
    func testLineKeyKeepsOlderBindings() throws {
        let settings = Settings()
        let line = try XCTUnwrap(settings.tool(forKey: "l"))
        XCTAssertEqual(line.title, "Line")
        var legacy = Settings(toolKeys: ["arrow": "l"])
        XCTAssertEqual(legacy.tool(forKey: "l"), .arrow)
        legacy.normalize()
        XCTAssertEqual(legacy.tool(forKey: legacy.key(for: line)), line)
        XCTAssertEqual(Settings(toolKeys: ["line": "q"]).tool(forKey: "q"), line)
    }

    func testLineSpecAndPixels() throws {
        let data = Data(#"[{"tool":"line","from":[30,50],"to":[320,50],"color":"blue","size":"thick"}]"#.utf8)
        let mark = try XCTUnwrap(MarkSpec.marks(from: data, imageHeight: 300).first)
        let doc = Document(image: solidImage(400, 300, gray: 1))
        doc.add(mark)
        XCTAssertEqual(mark.handles, [CGPoint(x: 30, y: 250), CGPoint(x: 320, y: 250)])
        let image = try XCTUnwrap(Renderer.flatten(doc))
        for x in [31, 170, 319] { XCTAssertLessThan(pixel(image, x, 250).0, 160) }
        XCTAssertEqual(pixel(image, 308, 258).0, 255, "No arrowhead")
        XCTAssertEqual(pixel(image, 170, 50).0, 255)
        XCTAssertEqual(doc.hitTest(CGPoint(x: 180, y: 250), tolerance: 1)?.id, mark.id)
        XCTAssertNil(doc.hitTest(CGPoint(x: 180, y: 120), tolerance: 1))
        for json in [#"[{"tool":"line","from":[2,5]}]"#, #"[{"tool":"line","from":[2,5],"to":[2,5]}]"#] {
            XCTAssertThrowsError(try MarkSpec.marks(from: Data(json.utf8), imageHeight: 300))
        }
    }

    @MainActor func testLineGesturesAndEndpointEditing() async throws {
        _ = NSApplication.shared
        let doc = Document(image: solidImage(800, 600, gray: 1))
        let editor = EditorWindowController(document: doc, fileURL: URL(fileURLWithPath: "/tmp/lines.png"),
                                            ownsFile: false, settings: Settings())
        let line = try XCTUnwrap(editor.settings.tool(forKey: "l"))
        XCTAssertNotNil(NSImage(systemSymbolName: line.symbol, accessibilityDescription: nil))
        let canvas = editor.canvas
        let window = try XCTUnwrap(editor.window)
        window.setContentSize(NSSize(width: window.minSize.width, height: 420))
        let root = try XCTUnwrap(window.contentView)
        root.layoutSubtreeIfNeeded()
        func toolbar(in view: NSView) -> ToolControl? {
            if let bar = view as? ToolControl { return bar }
            for child in view.subviews { if let bar = toolbar(in: child) { return bar } }
            return nil
        }
        let bar = try XCTUnwrap(toolbar(in: root))
        let index = try XCTUnwrap(Tool.allCases.firstIndex(of: line))
        XCTAssertEqual(bar.segmentCount, Tool.allCases.count)
        XCTAssertNotNil(bar.image(forSegment: index))
        XCTAssertTrue(root.bounds.contains(bar.convert(bar.bounds, to: root)))
        bar.selectedSegment = index
        XCTAssertTrue(bar.sendAction(bar.action, to: bar.target))
        XCTAssertEqual(canvas.tool, line)
        editor.select(tool: .select)
        canvas.removeFromSuperview()
        canvas.frame = CGRect(x: 0, y: 0, width: 912, height: 712)
        func event(_ type: NSEvent.EventType, _ p: CGPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.viewPoint(p), modifierFlags: flags,
                timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        func drag(_ a: CGPoint, _ b: CGPoint, _ flags: NSEvent.ModifierFlags = []) {
            canvas.mouseDown(with: event(.leftMouseDown, a, flags))
            canvas.mouseDragged(with: event(.leftMouseDragged, b, flags))
            canvas.mouseUp(with: event(.leftMouseUp, b, flags))
        }
        let a = CGPoint(x: 70, y: 90), b = CGPoint(x: 270, y: 90)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: 0, context: nil, characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37))
        XCTAssertTrue(editor.handleKey(key))
        XCTAssertEqual(canvas.tool, line)
        drag(a, a)
        XCTAssertTrue(doc.marks.isEmpty)
        drag(a, b)
        let first = try XCTUnwrap(doc.marks.first)
        XCTAssertEqual(first.handles, [a, b])
        editor.select(tool: .select)
        XCTAssertEqual(canvas.selectedMark, first)
        editor.select(tool: line)
        for length: CGFloat in [4, 7, 8] {
            let end = CGPoint(x: b.x + length, y: b.y)
            drag(b, end)
            XCTAssertEqual(doc.marks.last?.handles, [b, end])
            guard doc.marks.count == 2 else { continue }
            let corner = CGPoint(x: end.x, y: end.y + 4)
            drag(end, corner)
            XCTAssertEqual(doc.marks.last?.handles, [end, corner])
            canvas.undo()
            editor.select(tool: .select)
            drag(end, end)
            let target = CGPoint(x: 350, y: 150)
            drag(end, target)
            XCTAssertEqual(doc.marks.last?.handles, [b, target])
            canvas.undo()
            canvas.undo()
            editor.select(tool: line)
        }
        canvas.mouseDown(with: event(.leftMouseDown, b))
        canvas.mouseDragged(with: event(.leftMouseDragged, a))
        canvas.undo()
        canvas.mouseUp(with: event(.leftMouseUp, a))
        XCTAssertTrue(doc.marks.isEmpty)
        canvas.redo()
        XCTAssertEqual(doc.marks, [first])
        let near = CGPoint(x: 275, y: 89)
        drag(near, near, .shift)
        XCTAssertEqual(doc.marks, [first])
        drag(near, CGPoint(x: 180, y: 148), .command)
        XCTAssertEqual(doc.marks.last?.start, near)
        doc.undo()
        drag(CGPoint(x: 272, y: 89), CGPoint(x: 280, y: 235), .shift)
        XCTAssertEqual(doc.marks.count, 2)
        let second = try XCTUnwrap(doc.marks.last)
        XCTAssertEqual(second.start, b)
        XCTAssertEqual(second.end.x, b.x, accuracy: 0.001)
        doc.undo()
        XCTAssertEqual(doc.marks, [first])
        doc.redo()
        XCTAssertEqual(doc.marks, [first, second])
        editor.select(tool: .select)
        drag(a, a)
        drag(a, CGPoint(x: 160, y: 214), .shift)
        let edited = try XCTUnwrap(doc.marks.first)
        XCTAssertEqual(edited.end, b)
        XCTAssertEqual(b.x - edited.start.x, edited.start.y - b.y, accuracy: 0.001)
        XCTAssertNil(doc.hitTest(CGPoint(x: 155, y: 92), tolerance: 2))
        drag(b, CGPoint(x: 370, y: 265), .command)
        XCTAssertEqual(doc.marks.first?.start, edited.start)
        XCTAssertEqual(doc.marks.first?.end, CGPoint(x: 370, y: 265))
        editor.select(tool: .pen)
        drag(a, CGPoint(x: 110, y: 93), .shift)
        XCTAssertEqual(doc.marks.last?.tool, .pen)
        drag(a, b)
        XCTAssertEqual(doc.marks.last?.tool, .pen)
    }
}
