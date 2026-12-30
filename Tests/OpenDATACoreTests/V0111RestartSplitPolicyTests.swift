import XCTest
@testable import OpenDATACore

final class V0111RestartSplitPolicyTests: XCTestCase {
    func testShortStatusFlickerDoesNotSplitSession() {
        XCTAssertFalse(BrewSessionClockPolicy.shouldSplitForNonBrewGap(nonBrewTicks: 0, isTransitioning: false))
        XCTAssertFalse(BrewSessionClockPolicy.shouldSplitForNonBrewGap(nonBrewTicks: 7, isTransitioning: false))
    }

    func testNonTransitionRestartAfterGapSplitsSession() {
        XCTAssertTrue(BrewSessionClockPolicy.shouldSplitForNonBrewGap(nonBrewTicks: 8, isTransitioning: false))
        XCTAssertTrue(BrewSessionClockPolicy.shouldSplitForNonBrewGap(nonBrewTicks: 25, isTransitioning: false))
    }

    func testTransitionGraceNeverSplitsSession() {
        XCTAssertFalse(BrewSessionClockPolicy.shouldSplitForNonBrewGap(nonBrewTicks: 50, isTransitioning: true))
        XCTAssertFalse(BrewSessionClockPolicy.shouldArchiveOnNonBrew(nonBrewTicks: 50, isTransitioning: true))
    }

    func testExistingForcedStartContractUnchanged() {
        XCTAssertFalse(BrewSessionClockPolicy.shouldStartNewSession(inBrewMode: true, trackerActive: true, forceFreshStart: false))
        XCTAssertTrue(BrewSessionClockPolicy.shouldStartNewSession(inBrewMode: true, trackerActive: true, forceFreshStart: true))
        XCTAssertTrue(BrewSessionClockPolicy.shouldStartNewSession(inBrewMode: true, trackerActive: false, forceFreshStart: false))
    }
}
