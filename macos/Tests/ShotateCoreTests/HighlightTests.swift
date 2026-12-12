import CoreGraphics
import ImageIO
import XCTest
@testable import ShotateCore

extension ShotateCoreTests {
    private func highlighter(_ size: StrokeSize = .medium, dpi: CGFloat = 72, scale: CGFloat = 1) -> Highlight {
        Highlight(start: CGPoint(x: 150, y: 100), color: RGBA.palette[1], size: size, dpi: dpi, pixelsPerPoint: scale, bounds: CGRect(x: 0, y: 0, width: 600, height: 400))
    }

    func testFractionalSweepThresholdIncludesExactlyThreeViewPoints() {
        for scale: CGFloat in [1.1, 0.7, 1.333] {
            let h = highlighter(scale: scale)
            for sign: CGFloat in [-1, 1] {
                for shift in [false, true] {
                    let y: CGFloat = shift ? 180 : 100
                    XCTAssertNil(h.drag(to: CGPoint(x: 150 + sign * 3 * scale, y: y), shift: shift))
                    XCTAssertNotNil(h.drag(to: CGPoint(x: 150 + sign * 3.005 * scale, y: y), shift: shift))
                }
                let diagonal = CGPoint(x: 150 + sign * 2.5 * scale, y: 100 + 2.5 * scale)
                XCTAssertNotNil(h.drag(to: diagonal, shift: false))
                XCTAssertNil(h.drag(to: diagonal, shift: true))
                XCTAssertNil(h.drag(to: CGPoint(x: 150 + sign * 1.8 * scale, y: 100 + 2.4 * scale), shift: false))

                let a = CGPoint(x: 12.75, y: 300.3)
                let vertical = Highlight(start: a, color: RGBA.palette[1], size: .medium, dpi: 72,
                                         pixelsPerPoint: scale, bounds: .infinite)
                XCTAssertNil(vertical.drag(to: CGPoint(x: a.x, y: a.y + sign * 3 * scale), shift: false))
                XCTAssertNotNil(vertical.drag(to: CGPoint(x: a.x, y: a.y + sign * 3.005 * scale), shift: false))
            }
        }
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
        let larger = box.axis.resized(box.mark, to: .thick, within: .infinite)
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
                mark = line.axis.resized(mark, to: size, within: .infinite)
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

    func testInsideHighlightsFitAllFourEdgesWithoutLosingInk() throws {
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        let cases: [(CGPoint, CGPoint, Bool, Bool, Bool)] = [
            (CGPoint(x: 20, y: 1), CGPoint(x: 160, y: 1), false, true, false),
            (CGPoint(x: 160, y: 399), CGPoint(x: 20, y: 397), false, true, true),
            (CGPoint(x: 1, y: 20), CGPoint(x: 2, y: 160), false, false, false),
            (CGPoint(x: 599, y: 160), CGPoint(x: 599, y: 20), false, false, true),
            (CGPoint(x: 0, y: 400), CGPoint(x: 140, y: 310), true, true, true)
        ]
        for (start, end, shift, horizontal, far) in cases {
            for dpi: CGFloat in [72, 144] {
                let doc = Document(image: solidImage(600, 400, gray: 1), dpi: dpi)
                let h = Highlight(start: start, color: RGBA.palette[1], size: .medium,
                                  dpi: dpi, pixelsPerPoint: 2, bounds: bounds)
                let band = try XCTUnwrap(h.drag(to: end, shift: shift))
                doc.add(band.mark)
                func verify(_ thickness: Int) throws {
                    let image = try exportedHighlight(doc)
                    XCTAssertEqual(image.width, 600)
                    XCTAssertEqual(image.height, 400)
                    let span = thickness * Int(dpi / 72)
                    let limit = horizontal ? 400 : 600
                    let range = far ? (limit - span)..<limit : 0..<span
                    let ctx = try XCTUnwrap(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8,
                        bytesPerRow: 2400, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    ctx.draw(image, in: bounds)
                    let pixels = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
                    let ink = (0..<limit).filter { i in
                        let x = horizontal ? 80 : i, y = horizontal ? i : 80
                        return pixels[((399 - y) * 600 + x) * 4 + 2] < 250
                    }
                    XCTAssertEqual(ink, Array(range))
                    XCTAssertEqual(doc.hitTest(start, tolerance: 0)?.id, band.mark.id)
                }
                try verify(20)
                doc.update(band.axis.resized(band.mark, to: .thick, within: bounds))
                try verify(28)
                doc.undo()
                try verify(20)
                doc.redo()
                try verify(28)
                doc.update(band.axis.resized(doc.marks[0], to: .thin, within: bounds))
                try verify(12)
            }
        }
    }

    func testHighlightsAtCornersOnTinyImagesAndOutsideTheSource() throws {
        let doc = Document(image: solidImage(64, 8, gray: 1))
        let h = Highlight(start: CGPoint(x: 0, y: 1), color: RGBA.palette[1], size: .medium,
                          dpi: 72, pixelsPerPoint: 1, bounds: doc.bounds)
        let band = try XCTUnwrap(h.drag(to: CGPoint(x: 64, y: 1), shift: false))
        XCTAssertEqual(band.mark.rect, doc.bounds)
        doc.add(band.mark)
        doc.update(band.axis.resized(band.mark, to: .thin, within: doc.bounds))
        XCTAssertEqual(doc.marks[0].rect, doc.bounds)
        XCTAssertEqual(doc.canvas, doc.bounds)
        let outside = try XCTUnwrap(h.drag(to: CGPoint(x: -20, y: 1), shift: false))
        doc.add(outside.mark)
        XCTAssertLessThan(doc.canvas.minX, -20)
        doc.undo()
        XCTAssertEqual(doc.canvas, doc.bounds)
    }

    func testSizeChangesKeepAnOutsideMoveEvenWhenThinFitsInside() throws {
        let doc = Document(image: solidImage(200, 80, gray: 1))
        let h = Highlight(start: CGPoint(x: 20, y: 8), color: RGBA.palette[1], size: .medium,
                          dpi: 72, pixelsPerPoint: 1, bounds: doc.bounds)
        let line = try XCTUnwrap(h.drag(to: CGPoint(x: 160, y: 8), shift: false))
        let moved = line.mark.offset(by: CGVector(dx: 0, dy: -2))
        let axis = line.axis.moved(to: moved)
        let thin = axis.resized(moved, to: .thin, within: doc.bounds)
        XCTAssertEqual(thin.rect.minY, 2)
        let restored = axis.resized(thin, to: .medium, within: doc.bounds)
        XCTAssertEqual(restored, moved)
        doc.add(restored)
        XCTAssertLessThan(doc.canvas.minY, 0)
    }

    func testFractionalScaleRoundsOnlyTransformNoiseAtTheBoundary() throws {
        let bounds = CGRect(x: 0, y: 0, width: 5000, height: 4000)
        let top: CGFloat = 440 * (1 / CGFloat(0.11))
        XCTAssertGreaterThan(top, bounds.maxY)
        func band(_ y: CGFloat, _ x: CGFloat) throws -> Mark {
            let h = Highlight(start: CGPoint(x: 500, y: y), color: RGBA.palette[1], size: .medium,
                              dpi: 72, pixelsPerPoint: 1 / 0.11, bounds: bounds)
            return try XCTUnwrap(h.drag(to: CGPoint(x: x, y: y), shift: false)).mark
        }
        let fitted = try band(top, bounds.maxX.nextUp)
        XCTAssertEqual(fitted.rect.maxX, bounds.maxX)
        XCTAssertEqual(fitted.rect.maxY, bounds.maxY)
        XCTAssertGreaterThan(try band(top + 0.01, 4200).rect.maxY, bounds.maxY)
    }

    func testMovingAFractionalShortLinePreservesItsDirection() throws {
        let h = Highlight(start: CGPoint(x: 12.75, y: 40), color: RGBA.palette[1], size: .medium,
                          dpi: 72, pixelsPerPoint: 1.1, bounds: .infinite)
        let line = try XCTUnwrap(h.drag(to: CGPoint(x: 17.15, y: 40), shift: false))
        let moved = line.mark.offset(by: CGVector(dx: 1.1, dy: 0))
        let large = line.axis.moved(to: moved).resized(moved, to: .thick, within: .infinite)
        XCTAssertEqual(large.rect.width, moved.rect.width)
        XCTAssertEqual(large.rect.height, 28)
    }

    func testMovedLineKeepsItsAnchorThroughStyleChangesAndHistory() throws {
        let doc = Document(image: solidImage(200, 80, gray: 1))
        let h = Highlight(start: CGPoint(x: 20, y: 1), color: RGBA.palette[1], size: .thin,
                          dpi: 72, pixelsPerPoint: 1, bounds: doc.bounds)
        let line = try XCTUnwrap(h.drag(to: CGPoint(x: 160, y: 1), shift: false))
        var anchors = Highlight.Anchors()
        anchors.active[line.mark.id] = line.axis
        doc.add(line.mark)
        anchors.changed(doc)
        let moved = line.mark.offset(by: CGVector(dx: 0, dy: 8))
        doc.update(moved)
        anchors.changed(doc, moved: moved)
        func resize(_ size: StrokeSize) throws {
            let axis = try XCTUnwrap(anchors.active[line.mark.id])
            doc.update(axis.resized(doc.marks[0], to: size, within: doc.bounds))
            anchors.changed(doc)
        }
        try resize(.thick)
        XCTAssertEqual(doc.marks[0].rect, CGRect(x: 20, y: 0, width: 140, height: 28))
        try resize(.thin)
        XCTAssertEqual(doc.marks[0], moved)
        for _ in 0..<3 { doc.undo(); anchors.restore(doc, undo: true) }
        XCTAssertEqual(doc.marks[0], line.mark)
        for _ in 0..<2 { doc.redo(); anchors.restore(doc, undo: false) }
        try resize(.thin)
        XCTAssertEqual(doc.marks[0], moved)
        for _ in 0..<3 { doc.undo(); anchors.restore(doc, undo: true) }
        try resize(.thick)
        try resize(.thin)
        XCTAssertEqual(doc.marks[0], line.mark)
    }

    func testAreaUsesTheLongSideAfterDraggingItsHandle() throws {
        let area = try XCTUnwrap(highlighter().drag(to: CGPoint(x: 270, y: 132), shift: false))
        var mark = area.mark.moving(handle: 1, to: CGPoint(x: 180, y: 220))
        XCTAssertEqual(mark.rect, CGRect(x: 150, y: 100, width: 30, height: 120))
        for (size, width) in [(StrokeSize.thick, 42.0), (.thin, 18.0), (.medium, 30.0)] {
            mark = area.axis.resized(mark, to: size, within: .infinite)
            XCTAssertEqual(mark.rect, CGRect(x: 165 - width / 2, y: 100, width: width, height: 120))
        }
        let square = area.mark.moving(handle: 1, to: CGPoint(x: 190, y: 140))
        let larger = area.axis.resized(square, to: .thick, within: .infinite)
        XCTAssertEqual(larger.rect, CGRect(x: 150, y: 92, width: 40, height: 56))
    }

    func testHighlightAreaAtTheEdgeOnlyChangesTheRequestedPixels() throws {
        let doc = Document(image: solidImage(100, 80, gray: 1))
        let h = Highlight(start: .zero, color: RGBA.palette[1], size: .medium,
                          dpi: 72, pixelsPerPoint: 1, bounds: doc.bounds)
        let area = try XCTUnwrap(h.drag(to: CGPoint(x: 70, y: 40), shift: false))
        XCTAssertEqual(Renderer.extent(of: area.mark, imageWidth: 100), area.mark.rect)
        doc.add(Mark(tool: .redact, color: RGBA.palette[0], start: .zero, end: CGPoint(x: 20, y: 12)))
        doc.add(area.mark)
        func verify(_ height: CGFloat) throws {
            XCTAssertEqual(doc.marks.last?.rect, CGRect(x: 0, y: 0, width: 70, height: height))
            let im = try exportedHighlight(doc)
            XCTAssertEqual(im.width, 100)
            XCTAssertEqual(im.height, 80)
            let other = Document(image: solidImage(100, 80, gray: 0))
            doc.marks.forEach(other.add)
            let mask = pixel(im, 0, 0), dark = pixel(try exportedHighlight(other), 0, 0)
            XCTAssertEqual([mask.0, mask.1, mask.2], [dark.0, dark.1, dark.2])
            XCTAssertLessThan(mask.2, 60)
            XCTAssertLessThan(pixel(im, 42, 0).2, 240)
            XCTAssertLessThan(pixel(im, 42, Int(height) - 1).2, 240)
            XCTAssertEqual(pixel(im, 42, Int(height)).2, 255)
            XCTAssertEqual(pixel(im, 78, 0).2, 255)
        }
        try verify(40)
        doc.update(area.axis.resized(area.mark, to: .thick, within: doc.bounds))
        try verify(56)
        doc.undo()
        try verify(40)
        doc.redo()
        try verify(56)
        doc.update(area.axis.resized(doc.marks[1], to: .medium, within: doc.bounds))
        try verify(40)
        doc.undo()
        try verify(56)
        doc.redo()
        try verify(40)
        var box = area.mark
        box.tool = .box
        let w = box.size.width(forImageWidth: 100)
        XCTAssertEqual(Renderer.extent(of: box, imageWidth: 100), box.rect.insetBy(dx: -w, dy: -w))
    }
}
