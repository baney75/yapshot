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
        let stale = NSMenuItem()
        stale.representedObject = first
        first.stop()
        let next = PhoneCapture(video: true, clipboard: board) { messages.append($0) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = AppDelegate()
        app.phone = next
        app.stopPhoneVideo(stale)
        first.finish(.movie(url))
        let failure = CocoaError(.fileWriteUnknown)
        next.movieFinished(url, error: failure)
        XCTAssertEqual(messages, [nil, failure.localizedDescription])
        XCTAssertEqual(board.string(forType: .string), "keep")
    }

    @MainActor func testStalledStartReleasesCaptureAndQuitRejectsLatePicker() async throws {
        let app = AppDelegate()
        var completed = 0
        let capture = PhoneCapture(video: true) { _ in completed += 1 }
        app.phone = capture
        capture.beginMovie {}
        XCTAssertEqual(app.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        capture.startupExpired()
        XCTAssertEqual(completed, 1)
        let screen = try XCTUnwrap(NSScreen.main)
        XCTAssertFalse(app.startRecording(.screen(screen), to: FileManager.default.temporaryDirectory, byAgent: true))
    }

    @MainActor func testStopDuringStartAndDelayedFinalization() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = folder.appendingPathComponent(".capture.mov")
        var completions = 0
        let first = PhoneCapture(video: true, clipboard: board) { _ in completions += 1 }
        first.beginMovie { XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data())) }
        first.stop()
        first.recording()
        XCTAssertEqual(completions, 0)
        first.movieFinished(file, error: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let next = PhoneCapture(video: true, clipboard: board) { _ in completions += 1 }
        next.beginMovie {}
        next.recording()
        next.stop()
        next.startupExpired()
        next.stop()
        XCTAssertEqual(completions, 1)
        try Data([1, 2, 3]).write(to: file)
        next.movieFinished(file, error: nil)
        XCTAssertEqual(completions, 2)
        let url = try XCTUnwrap(NSURL(from: board) as URL?)
        XCTAssertEqual(try Data(contentsOf: url), Data([1, 2, 3]))
        XCTAssertFalse(url.lastPathComponent.hasPrefix("."))
    }

    @MainActor func testFirstFrameIsImmediatelyPasteable() async throws {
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
    }
}
