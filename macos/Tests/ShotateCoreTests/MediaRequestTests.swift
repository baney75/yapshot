import AppKit
import XCTest
@testable import Shotate
@testable import ShotateCore

final class MediaRequestTests: XCTestCase {
    func testInlineMarksKeepTopLeftCoordinatesAndLegacyShapes() throws {
        let input = #"""
        [{"tool":"highlight","points":[[2,10],[40,35],[100,10]]},
         {"tool":"text","at":[15,80],"text":"Here","plain":true},
         {"tool":"highlight","rect":[20,10,80,25]}]
        """#
        let marks = try MarkSpec.marks(from: Data(input.utf8), imageHeight: 200, imageWidth: 300)
        XCTAssertEqual(marks.map(\.tool), [.highlight, .text, .highlight])
        XCTAssertEqual(marks[0].points, [CGPoint(x: 2, y: 190), CGPoint(x: 40, y: 165), CGPoint(x: 100, y: 190)])
        XCTAssertEqual(marks[0].rect.minX, 0)
        XCTAssertTrue(marks[1].plainText)
        XCTAssertEqual(marks[1].start, CGPoint(x: 15, y: 120))
        XCTAssertEqual(marks[2].rect, CGRect(x: 20, y: 165, width: 80, height: 25))
        let empty = #"[{"tool":"highlight","points":[[10,10],[10,10]]}]"#
        XCTAssertThrowsError(try MarkSpec.marks(from: Data(empty.utf8), imageHeight: 200))
    }

    @MainActor func testInvitationRequiresExplicitActionAndRechecksAvailability() async throws {
        _ = NSApplication.shared
        XCTAssertNil(MediaRequest("record", message: ""))
        XCTAssertNotNil(MediaRequest("photo", message: String(repeating: "a", count: 500)))
        for separator in ["\u{2028}", "\u{2029}"] { XCTAssertNil(MediaRequest("audio", message: separator)) }
        XCTAssertNil(MediaRequest("video", message: "two\nlines"))
        XCTAssertNil(MediaRequest("audio", message: String(repeating: "a", count: 501)))
        let app = AppDelegate()
        app.settings.agentControl = false
        XCTAssertFalse(app.canInvite)
        app.settings.agentControl = true
        XCTAssertTrue(app.canInvite)
        for kind in ["photo", "video", "audio"] {
            let request = try XCTUnwrap(MediaRequest(kind, message: "Local test"))
            var accepted = 0
            func panel() -> MediaRequestPanel {
                MediaRequestPanel(request: request, isAllowed: { app.canInvite }, accept: { accepted += 1 })
            }
            let cancelled = panel()
            cancelled.close()
            cancelled.acceptRequest()
            XCTAssertEqual(accepted, 0)
            let busy = panel()
            app.phone = PhoneCapture(video: false) { _ in }
            XCTAssertFalse(app.canInvite)
            busy.acceptRequest()
            app.phone = nil
            XCTAssertEqual(accepted, 0)
            let revoked = panel()
            app.settings.agentControl = false
            revoked.acceptRequest()
            XCTAssertEqual(accepted, 0)
            app.settings.agentControl = true
            let permitted = panel()
            XCTAssertEqual(accepted, 0)
            permitted.acceptRequest()
            permitted.acceptRequest()
            XCTAssertEqual(accepted, 1)
        }
    }
}
