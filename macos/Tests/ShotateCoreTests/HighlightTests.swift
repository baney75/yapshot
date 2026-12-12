import CoreGraphics
import ImageIO
import XCTest
@testable import ShotateCore

extension ShotateCoreTests {
    private func highlighter(_ size: StrokeSize = .medium, dpi: CGFloat = 72, scale: CGFloat = 1) -> Highlight {
        Highlight(start: CGPoint(x: 150, y: 100), color: RGBA.palette[1], size: size, dpi: dpi, pixelsPerPoint: scale)
    }

    func testSweepThresholdAndShiftLockUseViewPoints() throws {
        for scale: CGFloat in [0.5, 1, 2, 4] {
            let h = highlighter(scale: scale)
            for dx: CGFloat in [0, 2.99, 3] {
                XCTAssertNil(h.drag(to: CGPoint(x: 150 + dx * scale, y: 100), shift: false))
                XCTAssertNil(h.drag(to: CGPoint(x: 150 + dx * scale, y: 180), shift: true))
            }
            let line = try XCTUnwrap(h.drag(to: CGPoint(x: 150 - 3.01 * scale, y: 180), shift: true))
            XCTAssertEqual(line.mark.rect.width, 3.01 * scale, accuracy: 0.001)
            XCTAssertEqual(line.mark.rect.midY, 100)
        }
    }

    func testHighlightFollowsTheOriginalLineInBothDirections() throws {
        let h = highlighter()
        for dx: CGFloat in [-120, 120] {
            let straight = try XCTUnwrap(h.drag(to: CGPoint(x: 150 + dx, y: 100), shift: false))
            for (dy, locked) in [(1.0, false), (-2.0, false), (80.0, true)] {
                let other = try XCTUnwrap(h.drag(to: CGPoint(x: 150 + dx, y: 100 + dy), shift: locked))
                XCTAssertEqual(other.mark, straight.mark)
            }
            XCTAssertEqual(straight.mark.rect.midY, 100)
            XCTAssertEqual(straight.mark.rect.width, 120)
            XCTAssertGreaterThan(straight.mark.rect.height, 12)
        }
        let box = try XCTUnwrap(h.drag(to: CGPoint(x: 270, y: 132), shift: false))
        XCTAssertEqual(box.mark.rect, CGRect(x: 150, y: 100, width: 120, height: 32))
        let larger = box.axis.resized(box.mark, to: .thick)
        XCTAssertEqual(larger.rect.width, 120)
        XCTAssertGreaterThan(larger.rect.height, 32)
        XCTAssertEqual(larger.rect.midY, 116)
    }

    func testShortSweepsKeepLengthAndCenterAcrossSizes() throws {
        for horizontal in [false, true] {
            let p = horizontal ? CGPoint(x: 154, y: 100) : CGPoint(x: 150, y: 96)
            let line = try XCTUnwrap(highlighter(.thick).drag(to: p, shift: false))
            var mark = line.mark
            for size in [StrokeSize.thin, .medium, .thick] {
                mark = line.axis.resized(mark, to: size)
                XCTAssertEqual(mark.rect, highlighter(size).drag(to: p, shift: false)?.mark.rect)
                XCTAssertEqual(horizontal ? mark.rect.width : mark.rect.height, 4)
            }
        }
        let vertical = try XCTUnwrap(highlighter().drag(to: CGPoint(x: 152, y: 220), shift: false))
        XCTAssertEqual(vertical.mark.rect.midX, 150)
        XCTAssertEqual(vertical.mark.rect.height, 120)
        XCTAssertGreaterThan(vertical.mark.rect.width, 12)
    }

    func testHighlightUndoHitTestAndCroppedRetinaPNG() throws {
        let doc = Document(image: solidImage(1200, 800, gray: 1), dpi: 144)
        let end = CGPoint(x: 360, y: 100)
        let band = try XCTUnwrap(highlighter(dpi: doc.dpi).drag(to: end, shift: false)).mark
        let ordinary = try XCTUnwrap(highlighter().drag(to: end, shift: false)).mark
        XCTAssertEqual(band.rect.height, 2 * ordinary.rect.height)
        doc.add(band)
        XCTAssertEqual(doc.hitTest(CGPoint(x: 260, y: 109), tolerance: 0)?.id, band.id)
        XCTAssertNil(doc.hitTest(CGPoint(x: 260, y: band.rect.maxY + 1), tolerance: 0))
        doc.undo()
        XCTAssertFalse(doc.canUndo)
        XCTAssertTrue(doc.marks.isEmpty)
        doc.redo()
        XCTAssertEqual(doc.marks, [band])
        doc.setCrop(CGRect(x: 100, y: 50, width: 300, height: 100))
        let marked = try exportedHighlight(doc)
        XCTAssertEqual(marked.width, 300)
        XCTAssertEqual(marked.height, 100)
        let ink = pixel(marked, 120, 50)
        XCTAssertGreaterThan(ink.0, ink.2)
        XCTAssertEqual(pixel(marked, 120, 10).2, 255)
    }

    func testHighlightCannotRevealRedactedPixels() throws {
        func covered(_ gray: CGFloat) throws -> [UInt8] {
            let doc = Document(image: solidImage(gray: gray))
            doc.add(Mark(tool: .redact, color: RGBA.palette[0], start: CGPoint(x: 140, y: 85), end: CGPoint(x: 290, y: 115)))
            doc.add(try XCTUnwrap(highlighter().drag(to: CGPoint(x: 300, y: 100), shift: false)).mark)
            let p = pixel(try exportedHighlight(doc), 200, 100)
            return [p.0, p.1, p.2]
        }
        XCTAssertEqual(try covered(0), try covered(1))
    }

    private func exportedHighlight(_ doc: Document) throws -> CGImage {
        let png = try XCTUnwrap(Renderer.pngData(try XCTUnwrap(Renderer.flatten(doc)), dpi: doc.dpi))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }
}
