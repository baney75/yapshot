import AppKit
import AVFoundation
import XCTest
@testable import Shotate
import ShotateCore

final class PhoneCaptureTests: XCTestCase {
    func testNewShortcutsYieldToExistingActionsAndCommands() throws {
        XCTAssertEqual(Settings().shortcut("phonePhoto")?.displayString, "⇧⌘1")
        XCTAssertEqual(Settings().shortcut("phoneVideo")?.displayString, "⇧⌘2")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"shortcuts":{"captureWindow":"shift+cmd+1"},"commands":{"command+shift+2":"open ."}}"#.utf8).write(to: url)
        let settings = try Settings.load(from: url)
        XCTAssertNil(settings.shortcut("phonePhoto"))
        XCTAssertNil(settings.shortcut("phoneVideo"))
        XCTAssertEqual(settings.shortcut("captureWindow"), Shortcut("cmd+shift+1"))
    }

    @MainActor func testCancelledAndFailedCapturesCannotOverwriteClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("keep", forType: .string)
        var messages: [String?] = []
        let first = PhoneCapture(video: true, clipboard: board) { messages.append($0) }
        first.stop()
        let next = PhoneCapture(video: true, clipboard: board) { messages.append($0) }
        let url = URL(fileURLWithPath: "/tmp/incomplete.mov")
        first.finish(.movie(url))
        next.finish(.movie(url), error: "Disconnected")
        XCTAssertEqual(messages, [nil, "Disconnected"])
        XCTAssertEqual(board.string(forType: .string), "keep")
    }

    @MainActor func testFirstFrameIsImmediatelyPasteableAndMovieCopiesAsFile() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var pixels: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pixels), kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixels)
        let photo = PhoneCapture(video: false, clipboard: board) { XCTAssertNil($0) }
        let start = DispatchTime.now().uptimeNanoseconds
        photo.finish(.photo(try XCTUnwrap(PhoneFrame.tiff(buffer))))
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        print("1080p frame to private clipboard: \(Double(elapsed) / 1e6) ms")
        XCTAssertLessThan(elapsed, 250_000_000)
        XCTAssertEqual(NSImage(pasteboard: board)?.size, NSSize(width: 1920, height: 1080))
        let movie = PhoneCapture(video: true, clipboard: board) { XCTAssertNil($0) }
        let url = Settings().newPhoneVideoURL()
        movie.finish(.movie(url))
        photo.finish(.photo(Data()))
        XCTAssertEqual(board.string(forType: .fileURL), url.absoluteString)
    }
}
