import AppKit
import ImageIO
import XCTest
@testable import Shotate
@testable import ShotateCore

extension ShotateCoreTests {
    func testMarkerExportsJustTheStrokeAtConstantOpacity() throws {
        let doc = Document(image: solidImage(gray: 1), dpi: 144)
        let h = Highlight(start: .zero, color: RGBA(1, 0, 0), size: .thick, dpi: doc.dpi,
                          pixelsPerPoint: 1, bounds: doc.bounds)
        var draft: Mark?
        h.trace(to: CGPoint(x: 1, y: 2), draft: &draft)
        XCTAssertNil(draft)
        for point in [CGPoint(x: 400, y: 300), CGPoint(x: 0, y: 300), CGPoint(x: 400, y: 0)] {
            h.trace(to: point, draft: &draft)
        }
        let mark = try XCTUnwrap(draft)
        doc.add(mark)
        XCTAssertEqual(mark.rect, doc.bounds)
        XCTAssertTrue(mark.handles.isEmpty)
        XCTAssertNil(doc.hitTest(CGPoint(x: 200, y: 50), tolerance: 0))
        XCTAssertEqual(doc.hitTest(CGPoint(x: 200, y: 175), tolerance: 0), mark)
        let data = try XCTUnwrap(Renderer.pngData(try XCTUnwrap(Renderer.flatten(doc)), dpi: doc.dpi))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 400)
        XCTAssertEqual(image.height, 300)
        let green = pixel(image, 100, 75).1
        XCTAssertTrue((180...210).contains(green))
        XCTAssertEqual(pixel(image, 200, 150).1, green)
        XCTAssertEqual(pixel(image, 200, 50).1, 255)
        for (x, y) in [(0, 0), (0, 299), (399, 299), (399, 0)] { XCTAssertEqual(pixel(image, x, y).1, green) }
        let copy = mark.duplicate(offset: 14)
        XCTAssertEqual(copy.rect, mark.rect.offsetBy(dx: 14, dy: -14))
        doc.update(mark.offset(by: CGVector(dx: 12, dy: 10)))
        doc.undo()
        XCTAssertEqual(doc.marks, [mark])
        doc.redo()
        XCTAssertEqual(doc.marks.first?.points.first, CGPoint(x: 12, y: 10))
    }

    func testShortAndReversedBoundArrows() {
        let doc = Document(image: solidImage())
        let box = Mark(tool: .box, color: RGBA.palette[1], start: .zero, end: CGPoint(x: 40, y: 40))
        doc.add(box)
        var a = Mark(tool: .arrow, color: box.color, start: .zero, end: .zero, text: "Look",
                     startBinding: Binding(id: box.id, anchor: .zero), bend: 7)
        for x in [0.0, 2, 39, 40, 41, 120] {
            a.end.x = x
            XCTAssertEqual(Renderer.arrowHead(a, width: 4), min(18, 0.45 * x))
        }
        doc.add(a)
        let reverse = a.reversedArrow()
        XCTAssertEqual(reverse.reversedArrow(), a)
        XCTAssertEqual(reverse.midpoint, a.midpoint)
        doc.update(reverse)
        doc.update(box.offset(by: CGVector(dx: 50, dy: 0)))
        XCTAssertEqual(doc.marks.last?.end.x, 50)
        XCTAssertEqual(doc.marks.last?.start, a.end)
        XCTAssertEqual(doc.marks.last?.text, "Look")
    }

    @MainActor func testEditorGesturesAndTextMenu() async throws {
        _ = NSApplication.shared
        let doc = Document(image: solidImage(1600, 1200, gray: 1))
        let controller = EditorWindowController(document: doc, fileURL: URL(fileURLWithPath: "/tmp/fixture.png"),
                                                ownsFile: false, settings: Settings())
        let canvas = controller.canvas
        canvas.removeFromSuperview()
        func key(_ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags) -> Bool {
            controller.handleKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 1,
                windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!)
        }
        canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.viewPoint(CGPoint(x: x, y: y)), modifierFlags: flags,
                               timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        canvas.tool = .highlight
        for flags: NSEvent.ModifierFlags in [[], .shift, .option] {
            canvas.mouseDown(with: mouse(.leftMouseDown, 100, 100, flags))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, 200, 300, flags))
            canvas.mouseUp(with: mouse(.leftMouseUp, 400, 200))
        }
        guard doc.marks.count == 3 else { return XCTFail("Expected three separate marks") }
        XCTAssertEqual(doc.marks[0].points.count, 3)
        XCTAssertEqual(doc.marks[1].rect.height, 20, accuracy: 0.01)
        XCTAssertEqual(doc.marks[2].rect.height, 200, accuracy: 0.01)
        let x = doc.marks[2].start.x
        XCTAssertTrue(key(124, "", .option))
        XCTAssertEqual(doc.marks[2].start.x, x + 1)
        func choose(_ title: String, _ x: Int, _ y: Int) throws {
            let menu = try XCTUnwrap(canvas.menu(for: mouse(.rightMouseDown, x, y)))
            let item = try XCTUnwrap(menu.item(withTitle: title))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        try choose("Add Text Here", 500, 800)
        let field = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.first)
        field.string = "Note"
        canvas.commitText()
        let filled = try XCTUnwrap(Renderer.flatten(doc))
        try choose("Use Plain Text", 505, 790)
        let plain = try XCTUnwrap(Renderer.flatten(doc))
        XCTAssertEqual(doc.marks.last?.text, "Note")
        XCTAssertTrue(try XCTUnwrap(doc.marks.last).duplicate(offset: 1).plainText)
        XCTAssertGreaterThan(pixel(plain, 505, 790).1, pixel(filled, 505, 790).1)
        canvas.undo()
        XCTAssertEqual(doc.marks.last?.plainText, false)
        let arrow = Mark(tool: .arrow, color: canvas.color, start: CGPoint(x: 500, y: 500), end: CGPoint(x: 800, y: 500))
        doc.add(arrow)
        try choose("Label Arrow", 650, 500)
        try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.first).string = "Here"
        canvas.commitText()
        XCTAssertTrue(key(15, "r", .option))
        XCTAssertEqual(doc.marks.last?.end, arrow.start)
        try choose("Edit Arrow Label", 650, 500)
        try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.first).string = ""
        canvas.commitText()
        XCTAssertEqual(doc.marks.last?.text, "")
        canvas.undo()
        XCTAssertEqual(doc.marks.last?.text, "Here")
        canvas.size = .thick
        canvas.mouseDown(with: mouse(.leftMouseDown, -9, 200))
        canvas.mouseUp(with: mouse(.leftMouseUp, -9, 700))
        canvas.applySizeToSelection(.thin)
        XCTAssertEqual(doc.marks.last?.size, .thick)
        XCTAssertFalse(try XCTUnwrap(doc.marks.last).rect.isEmpty)
    }
}
