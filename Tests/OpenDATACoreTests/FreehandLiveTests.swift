import XCTest
@testable import OpenDATACore

final class FreehandLiveTests: XCTestCase {
    func testClampTargetRespectsCapsAndPrecision() {
        XCTAssertEqual(FreehandLiveLogic.clampTarget(mode: .pressure, value: 15.3, maxPressureBar: 9.5), 9.5)
        XCTAssertEqual(FreehandLiveLogic.clampTarget(mode: .pressure, value: -2.0), 0.0)
        XCTAssertEqual(FreehandLiveLogic.clampTarget(mode: .pressure, value: 8.84), 8.8)
        XCTAssertEqual(FreehandLiveLogic.clampTarget(mode: .flow, value: 20.0, maxFlowMlS: 12), 12.0)
        XCTAssertEqual(FreehandLiveLogic.clampTarget(mode: .flow, value: 4.26), 4.3)
    }

    func testRegisterValuesEncoding() {
        XCTAssertEqual(FreehandLiveLogic.registerValues(mode: .pressure, target: 8.8), [88, 0])
        XCTAssertEqual(FreehandLiveLogic.registerValues(mode: .flow, target: 3.5), [0, 35])
        XCTAssertEqual(FreehandLiveLogic.registerValues(mode: .pressure, target: 0), [0, 0])
    }

    func testShouldSendTargetThrottlingAndDedup() {
        XCTAssertTrue(FreehandLiveLogic.shouldSendTarget(newTarget: 6.2, lastSentTarget: 6.0, elapsedSinceLastSend: 0.12, immediate: false))
        XCTAssertFalse(FreehandLiveLogic.shouldSendTarget(newTarget: 6.2, lastSentTarget: 6.0, elapsedSinceLastSend: 0.03, immediate: false))
        // immediate always sends even if below interval (e.g. release finger final position or panic zero)
        XCTAssertTrue(FreehandLiveLogic.shouldSendTarget(newTarget: 0, lastSentTarget: 0, elapsedSinceLastSend: 0.01, immediate: true))
        // unchanged value should not re-send even after interval
        XCTAssertFalse(FreehandLiveLogic.shouldSendTarget(newTarget: 6.01, lastSentTarget: 6.0, elapsedSinceLastSend: 1.0, immediate: false))
    }

    func testVolumeCompensationHandlesMachineCounterReset() {
        var off = 0.0
        var c = FreehandLiveLogic.volumeCompensation(rawVolume: 30.0, previousRawVolume: 25.0, currentOffset: off)
        XCTAssertEqual(c.compensated, 30.0, accuracy: 0.001)
        off = c.offset
        // Machine restarts free session and resets volume from 48ml back to 2ml
        c = FreehandLiveLogic.volumeCompensation(rawVolume: 2.0, previousRawVolume: 48.0, currentOffset: off)
        XCTAssertEqual(c.compensated, 50.0, accuracy: 0.001)
        off = c.offset
        c = FreehandLiveLogic.volumeCompensation(rawVolume: 10.0, previousRawVolume: 2.0, currentOffset: off)
        XCTAssertEqual(c.compensated, 58.0, accuracy: 0.001)
    }

    func testAutoStopAndStartBlocker() {
        XCTAssertTrue(FreehandLiveLogic.isAutoStopReached(netWeightG: 36.2, targetWeightG: 36.0, enabled: true))
        XCTAssertFalse(FreehandLiveLogic.isAutoStopReached(netWeightG: 36.2, targetWeightG: 36.0, enabled: false))

        // Manual freehand WITHOUT scale is allowed
        let noScale = FreehandLiveLogic.startBlockerReason(isConnected: true, isMockMode: false, isReady: true,
                                                           status: .idle, effectiveErrorCode: 0, brewBoilerEnabled: true,
                                                           pressureBar: 0.1, autoStopEnabled: false, hasFreshScale: false)
        XCTAssertNil(noScale)
        // Auto-stop enabled without scale is blocked with clear reason
        let needScale = FreehandLiveLogic.startBlockerReason(isConnected: true, isMockMode: false, isReady: true,
                                                             status: .idle, effectiveErrorCode: 0, brewBoilerEnabled: true,
                                                             pressureBar: 0.1, autoStopEnabled: true, hasFreshScale: false)
        XCTAssertNotNil(needScale)
        // Water alarm blocks (unless effectiveErrorCode already masked by supply mode, tested via effectiveErrorCode=0)
        XCTAssertNotNil(FreehandLiveLogic.startBlockerReason(isConnected: true, isMockMode: false, isReady: true,
                                                             status: .idle, effectiveErrorCode: 2, brewBoilerEnabled: true,
                                                             pressureBar: 0, autoStopEnabled: false, hasFreshScale: true))
    }

    func testAutoStopLatchReset() {
        // Still brewing same cup, weight above target -> stays latched (no repeated stop)
        XCTAssertFalse(FreehandLiveLogic.shouldResetAutoStopLatch(
            latched: true, inPumpState: true, idleTicks: 0, idleTicksNeeded: 10, hasFreshScale: true, netWeightG: 36.5))
        // Non-pump briefly below threshold -> stays latched (no restart flicker retrigger)
        XCTAssertFalse(FreehandLiveLogic.shouldResetAutoStopLatch(
            latched: true, inPumpState: false, idleTicks: 5, idleTicksNeeded: 10, hasFreshScale: true, netWeightG: 36.5))
        // Non-pump reaches threshold -> resets for next cup without turning off user switch
        XCTAssertTrue(FreehandLiveLogic.shouldResetAutoStopLatch(
            latched: true, inPumpState: false, idleTicks: 10, idleTicksNeeded: 10, hasFreshScale: true, netWeightG: 36.5))
        // Pause-to-zero inside free session then tare/cup-change (weight drops < 3g) -> resets
        XCTAssertTrue(FreehandLiveLogic.shouldResetAutoStopLatch(
            latched: true, inPumpState: true, idleTicks: 0, idleTicksNeeded: 10, hasFreshScale: true, netWeightG: 0.4))
        // Stale scale reading at < 3g must NOT unlock via weight rule while still in pump state
        XCTAssertFalse(FreehandLiveLogic.shouldResetAutoStopLatch(
            latched: true, inPumpState: true, idleTicks: 0, idleTicksNeeded: 10, hasFreshScale: false, netWeightG: 0.0))
        // Unlatched always false
        XCTAssertFalse(FreehandLiveLogic.shouldResetAutoStopLatch(
            latched: false, inPumpState: false, idleTicks: 50, idleTicksNeeded: 10, hasFreshScale: true, netWeightG: 0.0))
    }
}
