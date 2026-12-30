import XCTest
@testable import OpenDATACore

final class V01022LITAStopAndDisconnectTests: XCTestCase {

    func testFreeSessionAlwaysStopsWith157EvenWhenStatusReportedProfileOrIdle() {
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .freeVariable, lastChannel: 157, freeLive: true, freeRunCoilOn: true), 157)
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .profile, lastChannel: 157, freeLive: true, freeRunCoilOn: false), 157)
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .profile, lastChannel: 150, freeLive: true, freeRunCoilOn: false), 157)
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .idle, lastChannel: 157, freeLive: true, freeRunCoilOn: nil), 157)
    }

    func testReconnectFreeRunDetectedByStatusOrCoil193() {
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .freeVariable, lastChannel: 150, freeLive: false, freeRunCoilOn: nil), 157)
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .idle, lastChannel: 150, freeLive: false, freeRunCoilOn: true), 157)
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .profile, lastChannel: 157, freeLive: false, freeRunCoilOn: nil), 157)
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .profile, lastChannel: 157, freeLive: false, freeRunCoilOn: true), 157)
    }

    func testAppCurveSessionStopsWith150NotFooledByStale193() {
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .profile, lastChannel: 150, freeLive: false, freeRunCoilOn: false), 150)
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .profile, lastChannel: 150, freeLive: false, freeRunCoilOn: true), 150)
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .manual, lastChannel: 150, freeLive: false, freeRunCoilOn: false), 150)
        XCTAssertEqual(LITAStopSelector.resolveInitialStopCoil(status: .profile, lastChannel: 157, freeLive: false, freeRunCoilOn: false), 150)
    }

    func testRetryCoilSwitchesTo157IfFreeRunStillDetected() {
        XCTAssertEqual(LITAStopSelector.resolveRetryStopCoil(firstCoil: 150, freeRunCoilOn: true, freeLive: false), 157)
        XCTAssertEqual(LITAStopSelector.resolveRetryStopCoil(firstCoil: 150, freeRunCoilOn: false, freeLive: true), 157)
        XCTAssertEqual(LITAStopSelector.resolveRetryStopCoil(firstCoil: 150, freeRunCoilOn: false, freeLive: false), 150)
        XCTAssertEqual(LITAStopSelector.resolveRetryStopCoil(firstCoil: 150, freeRunCoilOn: nil, freeLive: false), 150)
        XCTAssertEqual(LITAStopSelector.resolveRetryStopCoil(firstCoil: 157, freeRunCoilOn: false, freeLive: false), 157)
    }

    func testStopPulseConstantsRespectLandingWindowAndStartupConstantsUntouched() {
        XCTAssertEqual(LITAControlPolicy.litaStopFirstHoldMs, 30)
        XCTAssertEqual(LITAControlPolicy.litaStopRetryHoldMs, 45)
        XCTAssertEqual(LITAControlPolicy.litaStopLandingMs, 1_250_000_000)
        XCTAssertEqual(LITAControlPolicy.litaStopMinPulseGapMs, 1.5, accuracy: 0.001)
        // 启动短脉冲常量绝不改动（防 LITA 启动落入长按点动窗）
        XCTAssertEqual(LITAControlPolicy.litaFirstPulseHoldMs, 0)
        XCTAssertEqual(LITAControlPolicy.litaRetryPulseHoldMs, 15)
        XCTAssertEqual(LITAControlPolicy.litaThirdPulseHoldMs, 30)
    }
}
