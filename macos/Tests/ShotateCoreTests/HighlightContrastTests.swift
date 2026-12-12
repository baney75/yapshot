import CoreGraphics
import CoreText
import ImageIO
import XCTest
@testable import ShotateCore

final class HighlightContrastTests: XCTestCase {
    private let width = 340, height = 64
    private let band = Mark(tool: .highlight, color: RGBA.palette[1], start: CGPoint(x: 8, y: 20), end: CGPoint(x: 332, y: 44))
    private var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    private func context() -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private func deadline(dark: Bool) -> CGImage {
        let ctx = context()
        ctx.setFillColor((dark ? RGBA(0.09, 0.10, 0.11) : RGBA(1, 1, 1)).cgColor)
        ctx.fill(bounds)
        let ink = dark ? RGBA(0.96, 0.96, 0.96) : RGBA(0.10, 0.10, 0.10)
        let attrs: [CFString: Any] = [kCTFontAttributeName: CTFontCreateWithName("Helvetica-Bold" as CFString, 16, nil),
                                     kCTForegroundColorAttributeName: ink.cgColor]
        let text = CFAttributedStringCreate(nil, "Pick them up by Friday at 5 PM." as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(text)
        ctx.textPosition = CGPoint(x: 15, y: 27)
        CTLineDraw(line, ctx)
        return ctx.makeImage()!
    }

    /// Decode the exported PNG into 8-bit sRGB before measuring contrast or opacity.
    private func pixels(_ image: CGImage, _ marks: [Mark]) throws -> [UInt8] {
        let doc = Document(image: image)
        for mark in marks { doc.add(mark) }
        let png = try XCTUnwrap(Renderer.pngData(try XCTUnwrap(Renderer.flatten(doc))))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let output = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(output.width, width)
        XCTAssertEqual(output.height, height)
        let ctx = context()
        ctx.draw(output, in: bounds)
        return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
    }

    private func luminance(_ bytes: [UInt8], _ i: Int) -> Double {
        func linear(_ byte: UInt8) -> Double {
            let c = Double(byte) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(bytes[i]) + 0.7152 * linear(bytes[i + 1]) + 0.0722 * linear(bytes[i + 2])
    }

    func testHighlightedDeadlineKeepsInkContrastAndVisibleTint() throws {
        for dark in [false, true] {
            let image = deadline(dark: dark)
            let source = try pixels(image, [])
            let background = (32 * width + 324) * 4
            // Pick a solid glyph interior in the original, never an antialiased fringe.
            let glyph = try XCTUnwrap(stride(from: 0, to: source.count, by: 4).first { i in
                dark ? source[i] >= 243 : source[i] <= 27
            })
            for (index, color) in RGBA.palette.enumerated() {
                var mark = band
                mark.color = color
                let out = try pixels(image, [mark])
                let a = luminance(out, glyph), b = luminance(out, background)
                let ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
                XCTAssertGreaterThanOrEqual(ratio, 7, "Color \(index), dark \(dark)")
                // White on white tints only the letters. Purple has the smallest range on white.
                let sample = !dark && color == RGBA(1, 1, 1) ? glyph : background
                let shift = (sample...sample + 2).map { abs(Int(out[$0]) - Int(source[$0])) }.max()!
                XCTAssertGreaterThanOrEqual(shift, !dark && index == 4 ? 32 : 40, "Color \(index), dark \(dark)")
                XCTAssertEqual(out.prefix(20 * width * 4), source.prefix(20 * width * 4))
                XCTAssertEqual(out.suffix(20 * width * 4), source.suffix(20 * width * 4))
            }
        }
    }

    func testOverlappingHighlightNeverRevealsTheSourceInEitherOrder() throws {
        let mask = Mark(tool: .redact, color: RGBA.palette[0], start: CGPoint(x: 20, y: 16), end: CGPoint(x: 220, y: 48))
        for marks in [[mask, band], [band, mask]] {
            let light = try pixels(deadline(dark: false), marks)
            let dark = try pixels(deadline(dark: true), marks)
            for y in 16..<48 {
                let row = ((y * width + 20) * 4)..<((y * width + 220) * 4)
                XCTAssertEqual(light[row], dark[row])
                XCTAssertTrue(stride(from: row.lowerBound + 3, to: row.upperBound, by: 4).allSatisfy { light[$0] == 255 })
            }
        }
    }
}
