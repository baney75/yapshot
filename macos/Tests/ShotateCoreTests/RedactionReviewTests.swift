import XCTest
import ImageIO
@testable import ShotateCore

final class RedactionReviewTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/synthetic/output.png")
    private let mask = Mark(tool: .redact, color: RGBA.palette[0], start: CGPoint(x: 4, y: 4), end: CGPoint(x: 12, y: 12))

    private func context() -> CGContext {
        CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private func sample(_ secret: CGFloat = 1) -> Document {
        let c = context()
        c.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        c.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        c.fill(CGRect(x: 12, y: 0, width: 4, height: 16))
        c.setFillColor(red: 0, green: 0, blue: secret, alpha: 1)
        c.fill(mask.rect)
        return Document(image: c.makeImage()!)
    }

    func testNoOutputWithoutACommittedVisibleMask() throws {
        let d = sample(), review = RedactionReview()
        func blocked(_ pending: Bool = false) throws {
            let result = try review.confirm(d, pending: pending, destination: url,
                write: { _, _, _ in XCTFail("unexpected write") }, copy: { _, _ in XCTFail("unexpected copy"); return false })
            guard case .blocked = result else { return XCTFail() }
        }
        try blocked()
        d.add(mask)
        try blocked(true)
        d.undo()
        try blocked()
        d.redo()
        d.setCrop(CGRect(x: 0, y: 0, width: 4, height: 16))
        try blocked()
        d.setCrop(nil)
        d.remove(id: mask.id)
        try blocked()
        d.add(mask)
        XCTAssertTrue(review.canConfirm(d))
        review.discard()
        try blocked()
    }

    func testOnlyTheFlattenedPixelsReachEitherOutput() throws {
        func exported(_ secret: CGFloat) throws -> [UInt8] {
            let d = sample(secret), review = RedactionReview()
            d.add(mask)
            var written: Data?
            let result = try review.confirm(d, pending: false, destination: url, write: { bytes, _, _ in
                XCTAssertNil(written)
                written = bytes
            }, copy: { bytes, path in
                XCTAssertEqual(path, self.url)
                XCTAssertEqual(bytes, written)
                return true
            })
            guard case .copied = result else { XCTFail(); return [] }
            XCTAssertFalse(review.canConfirm(d))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(try XCTUnwrap(written) as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual([image.width, image.height], [16, 16])
            let c = context()
            c.draw(image, in: d.bounds)
            return Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: 1024))
        }
        let pixels = try exported(0)
        XCTAssertEqual(pixels, try exported(1))
        XCTAssertEqual(Array(pixels.prefix(4)), [255, 0, 0, 255])
        XCTAssertEqual(Array(pixels.suffix(4)), [0, 255, 0, 255])
        XCTAssertEqual(Array(pixels[544..<548]), [28, 28, 31, 255])
    }

    func testCollisionThenCopyFailureKeepsOnlyOneRedactedFile() throws {
        let d = sample(), review = RedactionReview()
        d.add(mask)
        var files = [url: Data([42])], copies = 0
        func attempt(_ target: URL) throws -> RedactionReview.Result {
            try review.confirm(d, pending: false, destination: target, write: { png, destination, options in
                XCTAssertEqual(options, .withoutOverwriting)
                if options.contains(.withoutOverwriting), files[destination] != nil { throw CocoaError(.fileWriteFileExists) }
                files[destination] = png
            }, copy: { _, _ in copies += 1; return false })
        }
        XCTAssertThrowsError(try attempt(url))
        XCTAssertEqual(files, [url: Data([42])])
        XCTAssertEqual(copies, 0)
        XCTAssertTrue(review.canConfirm(d))
        let next = url.appendingPathExtension("2")
        let result = try attempt(next)
        guard case let .saved(saved, png) = result else { return XCTFail() }
        XCTAssertEqual(saved, next)
        XCTAssertEqual(files[next], png)
        for success in [false, true] {
            XCTAssertEqual(result.retryCopy { bytes, location in
                XCTAssertEqual(bytes, png)
                XCTAssertEqual(location, saved)
                copies += 1
                return success
            }, success)
        }
        XCTAssertEqual(files.count, 2)
        guard case .blocked = try attempt(next) else { return XCTFail() }
        XCTAssertEqual(copies, 3)
    }

    func testConfirmationTemporarilyReservesBothAppAndCommandHotkeys() throws {
        let keys = try ["return+command", "cmd+shift+return", "cmd+shift+s"].map { try XCTUnwrap(Shortcut($0)) }
        for reviewing in [false, true, true, false] {
            let allowed = keys.filter { RedactionReview.allowsGlobal($0, reviewing: reviewing) }
            XCTAssertEqual(allowed, reviewing ? Array(keys.dropFirst()) : keys)
        }
    }

    func testReviewIsOptInAndBypassesTheFileBackedRoute() throws {
        XCTAssertTrue(Settings().copyOnCapture)
        XCTAssertEqual(Settings().captureShortcut, Shortcut("cmd+shift+s"))
        XCTAssertNil(Settings().shortcut("captureRedact"))
        XCTAssertEqual(Settings.actions.first, "captureRedact")
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Shotate")
        let app = try String(contentsOf: dir.appendingPathComponent("AppDelegate.swift"))
        let route = try XCTUnwrap(app.components(separatedBy: "if redactFirst {").last?
            .components(separatedBy: "        Capture.run(mode)").first)
        XCTAssertTrue(route.contains("return NativeCapture.run(.area)") && route.contains("review: true"))
        XCTAssertFalse(route.contains("Output."))
        let editor = try String(contentsOf: dir.appendingPathComponent("EditorWindow.swift"))
        for method in ["saveCopy()", "saveEdits() -> URL?", "trashCapture()"] {
            let body = try XCTUnwrap(editor.components(separatedBy: "func \(method) {").dropFirst().first)
            XCTAssertTrue(body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("guard review == nil else"), method)
        }
        XCTAssertTrue(editor.contains("select(tool: review ? .redact : .select)"))
        XCTAssertTrue(editor.contains("try png.write(to: url, options: options)"))
    }
}
