import AppKit
import AVFoundation
import XCTest
@testable import Shotate
import ShotateCore

final class PhoneCaptureTests: XCTestCase {
    @MainActor func testPreviewButtonsWithoutCameraAccess() async throws {
        _ = NSApplication.shared
        for video in [false, true] {
            var requests = 0
            let capture = PhoneCapture(video: video) { _ in }
            let panel = capture.makePanel()
            defer { panel.close() }
            let buttons = try XCTUnwrap(panel.contentView).subviews.compactMap { $0 as? NSButton }
            let action = try XCTUnwrap(buttons.first { $0.title == (video ? "Record" : "Take Photo") })
            capture.attach(AVCaptureVideoPreviewLayer(session: AVCaptureSession()))
            XCTAssertFalse(action.isEnabled)
            capture.ready { requests += 1 }
            XCTAssertTrue(action.isEnabled)
            XCTAssertEqual(requests, 0)
            action.performClick(nil)
            XCTAssertEqual(requests, 1)
            if video {
                capture.recording()
                XCTAssertEqual(action.title, "Stop")
                action.performClick(nil)
                XCTAssertFalse(capture.isRecording)
            }
            capture.finish()
        }
    }

    @MainActor func testMissingFrameOrCancelWhileConnectingCannotArmCamera() async throws {
        _ = NSApplication.shared
        for cancel in [false, true] {
            var messages: [String?] = []
            let capture = PhoneCapture(video: true) { messages.append($0) }
            let panel = capture.makePanel()
            capture.attach(AVCaptureVideoPreviewLayer(session: AVCaptureSession()))
            let buttons = try XCTUnwrap(panel.contentView).subviews.compactMap { $0 as? NSButton }
            let record = try XCTUnwrap(buttons.first { $0.title == "Record" })
            XCTAssertFalse(record.isEnabled)
            if cancel { try XCTUnwrap(buttons.first { $0.title == "Cancel" }).performClick(nil) }
            capture.startupExpired()
            capture.ready { XCTFail("Late frame armed a closed preview") }
            capture.confirm()
            XCTAssertFalse(record.isEnabled)
            XCTAssertEqual(messages.count, 1)
            XCTAssertEqual(messages.first! == nil, cancel)
        }
    }

    func testNewShortcutsYieldToExistingActionsAndCommands() throws {
        XCTAssertEqual(Settings().shortcut("phonePhoto")?.displayString, "⌃⌘Y")
        XCTAssertEqual(Settings().shortcut("phoneVideo")?.displayString, "⌃⌘V")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"shortcuts":{"captureWindow":"ctrl+cmd+y"},"commands":{"command+control+v":"open ."}}"#.utf8).write(to: url)
        let settings = try Settings.load(from: url)
        XCTAssertNil(settings.shortcut("phonePhoto"))
        XCTAssertNil(settings.shortcut("phoneVideo"))
        XCTAssertEqual(settings.shortcut("captureWindow"), Shortcut("cmd+ctrl+y"))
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
        next.ready {}
        next.confirm()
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
        capture.ready {}
        capture.confirm()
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
        first.ready { XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data())) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        first.confirm()
        first.stop()
        first.recording()
        XCTAssertEqual(completions, 0)
        first.movieFinished(file, error: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let next = PhoneCapture(video: true, clipboard: board) { _ in completions += 1 }
        next.ready {}
        next.confirm()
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

    @MainActor func testPreviewRequiresExplicitActionAndRejectsLateCallbacks() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("unchanged", forType: .string)
        for video in [false, true] {
            var requests = 0
            let capture = PhoneCapture(video: video, clipboard: board) { _ in }
            capture.confirm()
            capture.ready { requests += 1 }
            capture.startupExpired()
            capture.photoTaken(Data([1]))
            XCTAssertEqual(requests, 0)
            capture.stop()
            capture.confirm()
            capture.ready { requests += 1 }
            capture.confirm()
            XCTAssertEqual(requests, 0)
            let second = PhoneCapture(video: video, clipboard: board) { _ in }
            second.ready { requests += 1 }
            second.confirm()
            second.confirm()
            XCTAssertEqual(requests, 1)
            second.startupExpired()
            second.photoTaken(Data([1]))
            XCTAssertEqual(board.string(forType: .string), "unchanged")
        }
    }

    @MainActor func testFirstFrameIsImmediatelyPasteable() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var pixels: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pixels), kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixels)
        let photo = PhoneCapture(video: false, clipboard: board) { XCTAssertNil($0) }
        photo.ready {}
        photo.confirm()
        let start = DispatchTime.now().uptimeNanoseconds
        photo.photoTaken(try XCTUnwrap(PhoneFrame.tiff(buffer)))
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        print("1080p frame to private clipboard: \(Double(elapsed) / 1e6) ms")
        XCTAssertLessThan(elapsed, 250_000_000)
        XCTAssertEqual(NSImage(pasteboard: board)?.size, NSSize(width: 1920, height: 1080))
    }
}
