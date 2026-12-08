import CoreGraphics
import Foundation
import XCTest
@testable import ShotateCore

final class PermissionGuideTests: XCTestCase {
    func testFindsMainSystemSettingsWindowAndIgnoresSmallHelpers() {
        let entries = [
            WindowEntry(owner: "Finder", layer: 0, frame: CGRect(x: 0, y: 0, width: 1440, height: 900)),
            WindowEntry(owner: "System Settings", layer: 0, frame: CGRect(x: 20, y: 20, width: 100, height: 40)),
            WindowEntry(owner: "System Settings", layer: 0, frame: CGRect(x: 420, y: 120, width: 720, height: 640)),
        ]
        let snap = PermissionGuide.analyzeWindows(entries)
        XCTAssertEqual(snap.settingsFrame, CGRect(x: 420, y: 120, width: 720, height: 640))
        XCTAssertFalse(snap.modalOpen)
    }

    func testDetectsTouchIDAndPasswordSheetsAsModal() {
        let settings = WindowEntry(owner: "System Settings", layer: 0, frame: CGRect(x: 420, y: 120, width: 720, height: 640))

        for owner in ["SecurityAgent", "LocalAuthenticationUIAgent", "CoreServicesUIAgent", "UniversalAccessAuthWarn"] {
            let prompt = WindowEntry(owner: owner, layer: 0, frame: CGRect(x: 560, y: 300, width: 320, height: 180))
            let snap = PermissionGuide.analyzeWindows([settings, prompt])
            XCTAssertTrue(snap.modalOpen, "Expected \(owner) to trigger modalOpen")
        }

        // A second layer-0 System Settings sheet/dialog also marks modalOpen.
        let sheet = WindowEntry(owner: "System Settings", layer: 0, frame: CGRect(x: 500, y: 200, width: 420, height: 340))
        XCTAssertTrue(PermissionGuide.analyzeWindows([settings, sheet]).modalOpen)
    }

    func testAppKitRectConversionFlipsY() {
        let cg = CGRect(x: 400, y: 100, width: 700, height: 600)
        let appKit = PermissionGuide.appKitRect(fromCG: cg, primaryHeight: 900)
        XCTAssertEqual(appKit, CGRect(x: 400, y: 200, width: 700, height: 600))
    }

    func testPlacesLeftOfSettingsWhenRoomExists() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let settings = CGRect(x: 460, y: 180, width: 720, height: 640)
        let size = CGSize(width: 264, height: 210)
        let frame = PermissionGuide.panelFrame(beside: settings, screens: [screen], size: size, gap: 14)

        XCTAssertEqual(frame.maxX, settings.minX - 14)
        XCTAssertTrue(screen.contains(frame))
        XCTAssertFalse(frame.intersects(settings))
    }

    func testFallsBackToRightOfSettingsWhenPinnedLeft() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let settings = CGRect(x: 40, y: 180, width: 720, height: 640)
        let size = CGSize(width: 264, height: 210)
        let frame = PermissionGuide.panelFrame(beside: settings, screens: [screen], size: size, gap: 14)

        XCTAssertEqual(frame.minX, settings.maxX + 14)
        XCTAssertTrue(screen.contains(frame))
        XCTAssertFalse(frame.intersects(settings))
    }

    func testProtectedModeSitsCenteredAboveSettings() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let settings = CGRect(x: 400, y: 120, width: 720, height: 520)
        let size = CGSize(width: 264, height: 180)
        let frame = PermissionGuide.panelFrame(beside: settings, screens: [screen], size: size, gap: 14, protectedMode: true)

        XCTAssertEqual(frame.minY, settings.maxY + 14)
        XCTAssertEqual(frame.midX, settings.midX, accuracy: 0.5)
        XCTAssertTrue(screen.contains(frame))
    }

    func testMacOSVersionListNamesAndProtectedMode() {
        XCTAssertFalse(PermissionGuide.isProtectedMode(major: 15, minor: 4))
        XCTAssertFalse(PermissionGuide.isProtectedMode(major: 27, minor: 2))
        XCTAssertTrue(PermissionGuide.isProtectedMode(major: 27, minor: 3))
        XCTAssertTrue(PermissionGuide.isProtectedMode(major: 28, minor: 0))

        XCTAssertEqual(PermissionGuide.listName(for: .accessibility, major: 15, minor: 4), "Accessibility")
        XCTAssertEqual(PermissionGuide.listName(for: .accessibility, major: 27, minor: 1), "Device Control and Data Access")
        XCTAssertEqual(PermissionGuide.listName(for: .accessibility, major: 27, minor: 3), "System & App Protection Override")
        XCTAssertEqual(PermissionGuide.listName(for: .screenRecording, major: 15, minor: 0), "Screen & System Audio Recording")
        XCTAssertEqual(PermissionGuide.listName(for: .screenRecording, major: 14, minor: 6), "Screen Recording")
    }

    func testDragBundleURLRequiresAppExtension() {
        XCTAssertEqual(
            PermissionGuide.dragBundleURL(URL(fileURLWithPath: "/Applications/Yapshot.app"))?.path,
            "/Applications/Yapshot.app"
        )
        XCTAssertNil(PermissionGuide.dragBundleURL(URL(fileURLWithPath: "/tmp/Yapshot")))
    }

    func testPhaseTransitions() {
        XCTAssertEqual(
            PermissionGuide.nextPhase(current: .waiting, granted: false, hasSettings: true, modalOpen: false, dismissed: false),
            .showing
        )
        XCTAssertEqual(
            PermissionGuide.nextPhase(current: .showing, granted: false, hasSettings: true, modalOpen: true, dismissed: false),
            .waiting
        )
        XCTAssertEqual(
            PermissionGuide.nextPhase(current: .showing, granted: true, hasSettings: true, modalOpen: false, dismissed: false),
            .done
        )
        XCTAssertEqual(
            PermissionGuide.nextPhase(current: .showing, granted: false, hasSettings: true, modalOpen: false, dismissed: true),
            .closed
        )
    }
}
