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
        XCTAssertEqual(mark.handles, [CGPoint(x: 30, y: 250), CGPoint(x: 320, y: 250), CGPoint(x: 175, y: 250)])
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

    func testLineBendPixelsAndBounds() throws {
        let data = Data(#"[{"tool":"line","from":[50,150],"to":[350,150],"bend":80,"color":"blue","size":"thick"}]"#.utf8)
        let m = try XCTUnwrap(MarkSpec.marks(from: data, imageHeight: 300).first)
        let doc = Document(image: solidImage(400, 300, gray: 1))
        doc.add(m)
        XCTAssertEqual(m.midpoint, CGPoint(x: 200, y: 230))
        let image = try XCTUnwrap(Renderer.flatten(doc))
        XCTAssertLessThan(pixel(image, 200, 230).0, 160)
        XCTAssertEqual(pixel(image, 200, 150).0, 255)
        XCTAssertEqual(doc.hitTest(CGPoint(x: 125, y: 210), tolerance: 1)?.id, m.id)
        XCTAssertNil(doc.hitTest(CGPoint(x: 200, y: 150), tolerance: 5))
        let outside = m.moving(handle: 2, to: CGPoint(x: 200, y: 370))
        doc.update(outside)
        XCTAssertGreaterThan(doc.canvas.maxY, 370)
        let expanded = try XCTUnwrap(Renderer.flatten(doc))
        XCTAssertGreaterThan(expanded.height, 370)
        if expanded.height > 370 { XCTAssertLessThan(pixel(expanded, 200, 370).0, 160) }
        let wide = Data(#"[{"tool":"line","from":[0,0],"to":[390,0],"bend":350}]"#.utf8)
        XCTAssertEqual(try MarkSpec.marks(from: wide, imageHeight: 300).first?.bend, 350)
        let large = Mark(tool: .line, color: m.color, size: .thin, start: .zero,
                         end: CGPoint(x: 8192, y: 0), bend: 8192)
        XCTAssertEqual(Geometry.distance(from: large.point(at: 31.0 / 64), to: large, imageWidth: 8192), 0)
        for value in ["1e80", "401", "true", "[10]"] {
            let invalid = Data(#"[{"tool":"line","from":[0,0],"to":[90,90],"bend":\#(value)}]"#.utf8)
            XCTAssertThrowsError(try MarkSpec.marks(from: invalid, imageHeight: 300, imageWidth: 400))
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
        XCTAssertEqual(first.handles, [a, b, CGPoint(x: 170, y: 90)])
        editor.select(tool: .select)
        XCTAssertEqual(canvas.selectedMark, first)
        editor.select(tool: line)
        for length: CGFloat in [4, 7, 8] {
            let end = CGPoint(x: b.x + length, y: b.y)
            drag(b, end)
            XCTAssertEqual(doc.marks.last?.handles.prefix(2), [b, end])
            XCTAssertEqual(doc.marks.count, 2)
            guard doc.marks.count == 2 else { return }
            let center = CGPoint(x: b.x + length / 2, y: b.y)
            drag(center, CGPoint(x: center.x, y: center.y + 18))
            XCTAssertEqual(doc.marks.last?.bend, 18)
            drag(CGPoint(x: center.x, y: center.y + 18), center)
            XCTAssertEqual(doc.marks.last?.bend, 0)
            let corner = CGPoint(x: end.x, y: end.y + 4)
            drag(end, corner)
            XCTAssertEqual(doc.marks.last?.handles.prefix(2), [end, corner])
            canvas.undo()
            editor.select(tool: .select)
            drag(end, end)
            let target = CGPoint(x: 350, y: 150)
            drag(end, target)
            XCTAssertEqual(doc.marks.last?.handles.prefix(2), [b, target])
            // Restore the first line before trying a different segment length.
            while doc.marks.count > 1 && doc.canUndo { canvas.undo() }
            XCTAssertEqual(doc.marks, [first])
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
        // Start with a fresh line to check bending in both Line and Select modes.
        editor.select(tool: line)
        drag(a, b, .command)
        let straight = try XCTUnwrap(doc.marks.last)
        let prior = Array(doc.marks.dropLast())
        let middle = CGPoint(x: 170, y: 90)
        XCTAssertEqual(straight.handles, [a, b, middle])
        drag(middle, middle)
        drag(CGPoint(x: 170, y: 95), CGPoint(x: 170, y: 96))
        XCTAssertEqual(canvas.selectedMark, straight)
        XCTAssertEqual(doc.marks, prior + [straight])
        let above = CGPoint(x: 170, y: 180)
        drag(middle, above)
        let curved = try XCTUnwrap(doc.marks.last)
        XCTAssertEqual(doc.marks.count, prior.count + 1)
        XCTAssertEqual(curved.handles, [a, b, above])
        canvas.undo()
        XCTAssertEqual(doc.marks, prior + [straight])
        canvas.redo()
        XCTAssertEqual(doc.marks, prior + [curved])
        editor.select(tool: .select)
        drag(middle, middle)
        XCTAssertNil(canvas.selectedID)
        let side = CGPoint(x: 120, y: 157.5)
        drag(side, side)
        XCTAssertEqual(canvas.selectedID, straight.id)
        let below = CGPoint(x: 170, y: 25)
        drag(above, below)
        XCTAssertEqual(doc.marks.last?.handles, [a, b, below])
        drag(below, CGPoint(x: 170, y: 93))
        XCTAssertEqual(doc.marks, prior + [straight])
        XCTAssertEqual(canvas.selectedMark, straight)
        editor.select(tool: .pen)
        drag(a, CGPoint(x: 110, y: 93), .shift)
        XCTAssertEqual(doc.marks.last?.tool, .pen)
        drag(a, b)
        XCTAssertEqual(doc.marks.last?.tool, .pen)
    }
}
