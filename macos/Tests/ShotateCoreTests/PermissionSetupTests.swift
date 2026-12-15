import XCTest
import ShotateCore

final class PermissionSetupTests: XCTestCase {
    func testEachPaneNeedsItsOwnApproval() {
        var flow = PermissionSetup(granted: [])
        flow.skip()
        XCTAssertEqual(flow.current, .screen)
        XCTAssertFalse(flow.showDragIcon(settingsVisible: true))
        flow.approve()
        XCTAssertFalse(flow.showDragIcon(settingsVisible: false))
        XCTAssertTrue(flow.showDragIcon(settingsVisible: true))
        flow.refresh([])
        XCTAssertEqual(flow.current, .screen)
        flow.refresh([.screen])
        XCTAssertEqual(flow.current, .accessibility)
        XCTAssertFalse(flow.showDragIcon(settingsVisible: true))
        flow.approve()
        XCTAssertTrue(flow.showDragIcon(settingsVisible: true))
        flow.refresh([.screen, .accessibility])
        XCTAssertEqual(flow.current, .microphone)
        flow.approve()
        XCTAssertFalse(flow.showDragIcon(settingsVisible: true))
        flow.refresh(Set(PermissionSetup.Step.allCases))
        XCTAssertNil(flow.current)
        XCTAssertNil(flow.approving)
    }

    func testCancelAndSkipDoNotInventGrants() {
        var flow = PermissionSetup(granted: [.screen])
        flow.approve()
        flow.cancel()
        XCTAssertFalse(flow.showDragIcon(settingsVisible: true))
        XCTAssertEqual(flow.current, .accessibility)
        flow.skip()
        XCTAssertEqual(flow.current, .microphone)
        flow.skip()
        XCTAssertEqual(flow.current, .camera)
        flow.approve()
        XCTAssertFalse(flow.showDragIcon(settingsVisible: true))
        flow.cancel()
        flow.skip()
        XCTAssertNil(flow.current)
        XCTAssertEqual(flow.granted, [.screen])
    }

    func testRelaunchAndRevocationRecheckRealGrants() {
        var flow = PermissionSetup(granted: [.screen, .microphone])
        XCTAssertEqual(flow.current, .accessibility)
        flow.approve()
        flow.refresh([.microphone])
        XCTAssertEqual(flow.current, .screen)
        XCTAssertNil(flow.approving)
        flow.refresh(Set(PermissionSetup.Step.allCases))
        XCTAssertNil(flow.current)
    }

    func testBackThenExplicitRelaunchResumesEvenAfterOnboarding() {
        var flow = PermissionSetup(granted: [])
        flow.approve()
        flow.cancel()
        XCTAssertTrue(PermissionSetup.shouldPresent(onboarded: true, arguments: ["--wait-for", "42", "--welcome"],
                                                    resumedGrant: false))
        XCTAssertFalse(PermissionSetup.shouldPresent(onboarded: true, arguments: [], resumedGrant: false))
        XCTAssertTrue(PermissionSetup.shouldPresent(onboarded: true, arguments: [], resumedGrant: true))
        XCTAssertEqual(PermissionSetup(granted: [.screen]).current, .accessibility)
    }

    func testAuthenticationOnlyReturnsToTheCurrentSettingsVisit() {
        var flow = PermissionSetup(granted: [])
        flow.approve()
        flow.focusChanged(settings: true, authenticating: false)
        flow.focusChanged(settings: false, authenticating: true)
        XCTAssertFalse(flow.showDragIcon(settingsVisible: false))
        flow.focusChanged(settings: true, authenticating: false)
        XCTAssertTrue(flow.showDragIcon(settingsVisible: true))
        flow.focusChanged(settings: false, authenticating: true)
        flow.focusChanged(settings: false, authenticating: false)
        flow.focusChanged(settings: true, authenticating: false)
        XCTAssertFalse(flow.showDragIcon(settingsVisible: true))
    }
}
