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
}
