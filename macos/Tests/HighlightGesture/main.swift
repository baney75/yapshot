import AppKit
import ImageIO
import ShotateCore

// Send synthetic events only to an unattached view. Never start the application or post input.
func check(_ condition: Bool, line: UInt = #line) {
    guard condition else {
        print("Highlight gesture failed at line \(line)")
        exit(1)
    }
}

let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
func context() -> CGContext {
    CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 2400,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func canvas() -> CanvasView {
    let source = context()
    source.setFillColor(CGColor(gray: 1, alpha: 1))
    source.fill(bounds)
    let view = CanvasView(document: Document(image: source.makeImage()!))
    view.frame = CGRect(x: 0, y: 0, width: 684, height: 484)
    view.tool = .highlight
    return view
}

func pixels(_ doc: Document) -> [UInt32] {
    let png = Renderer.pngData(Renderer.flatten(doc)!, dpi: doc.dpi)!
    let source = CGImageSourceCreateWithData(png as CFData, nil)!
    let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    check(decoded.width == 600 && decoded.height == 400)
    let ctx = context()
    ctx.draw(decoded, in: bounds)
    return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt32.self), count: 600 * 400))
}

func drag(_ view: CanvasView, from a: CGPoint, to b: CGPoint, flags: NSEvent.ModifierFlags = [],
          cancel: Bool = false) {
    check(view.window == nil)
    func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.viewPoint(p), modifierFlags: type == .leftMouseUp ? [] : flags,
                           timestamp: 1, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    view.mouseDown(with: event(.leftMouseDown, a))
    view.mouseDragged(with: event(.leftMouseDragged, b))
    if cancel { view.tool = .box }
    view.mouseUp(with: event(.leftMouseUp, b))
}

let start = CGPoint(x: 120, y: 140)
let end = CGPoint(x: 360, y: 152)
let line = canvas()
line.applyColorToSelection(RGBA.palette[1])
let original = pixels(line.doc)
drag(line, from: start, to: end, flags: .shift)
check(line.doc.revision == 1 && line.doc.marks.count == 1)
let band = line.doc.marks[0]
check(band.tool == .highlight && band.color == RGBA.palette[1])
check(line.selectedID == band.id && band.rect == CGRect(x: 120, y: 130, width: 240, height: 20))
let marked = pixels(line.doc)
for i in marked.indices {
    let inside = (120..<360).contains(i % 600) && (130..<150).contains(399 - i / 600)
    check((original[i] != marked[i]) == inside)
}
line.undo()
check(!line.doc.canUndo && line.doc.marks.isEmpty && pixels(line.doc) == original)
line.redo()
check(line.doc.marks == [band] && pixels(line.doc) == marked)
let cancelled = canvas()
drag(cancelled, from: start, to: end, cancel: true)
check(cancelled.doc.marks.isEmpty && !cancelled.doc.canUndo)

// The second layout puts a three-point movement just over the limit in image coordinates.
for (frame, startX, zoom) in [(CGSize(width: 684 / 1.1, height: 484 / 1.1), 150.0, 1.1),
                              (CGSize(width: 760, height: 508), 120.0, 484.0 / 508)] {
    for dx in [3.0, 3.005] {
        let zoomed = canvas()
        zoomed.frame.size = frame
        let a = CGPoint(x: startX, y: 100)
        let b = CGPoint(x: startX + dx * zoom, y: 100)
        check(abs(zoomed.viewPoint(b).x - zoomed.viewPoint(a).x - dx) < 1e-10)
        drag(zoomed, from: a, to: b)
        check(zoomed.doc.marks.count == (dx > 3 ? 1 : 0) && zoomed.doc.canUndo == (dx > 3))
    }
}

let area = canvas()
let corner = CGPoint(x: 240, y: 172)
drag(area, from: start, to: corner)
let id = area.selectedID
drag(area, from: corner, to: CGPoint(x: 150, y: 260), flags: .command)
let portrait = CGRect(x: 120, y: 140, width: 30, height: 120)
check(area.selectedID == id && area.selectedMark?.rect == portrait)
area.applySizeToSelection(.thick)
let thick = CGRect(x: 114, y: 140, width: 42, height: 120)
check(area.selectedID == id && area.selectedMark?.rect == thick)
area.undo()
check(area.doc.marks.first?.rect == portrait)
area.redo()
check(area.doc.marks.first?.rect == thick)
print("Highlight gestures passed with Shift release, selection, PNG pixels, cancellation, handle resize, undo and redo.")
