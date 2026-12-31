import XCTest
@testable import OpenDATACore

final class BridgeAutoStopLogicTests: XCTestCase {

    func testBridgeAutoTareKeepsAccumulatedLiquidWeight() {
        let it = AutoStopWeightIntegrator()
        XCTAssertEqual(it.update(nowS: 0.0, inPumpState: true, hasFreshScale: true, rawScaleG: 180.0), 0.0, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 0.5, inPumpState: true, hasFreshScale: true, rawScaleG: 181.5), 1.5, accuracy: 1e-6)
        // 机身自动给桥接秤去皮：秤面从 181.5 跳回 0，已萃 1.5g 必须保留
        XCTAssertEqual(it.update(nowS: 1.0, inPumpState: true, hasFreshScale: true, rawScaleG: 0.0), 1.5, accuracy: 1e-6)
        var last = 0.0
        for k in 1...20 {
            last = it.update(nowS: 1.0 + Double(k) * 0.5, inPumpState: true, hasFreshScale: true, rawScaleG: Double(k) * 1.5)
        }
        XCTAssertEqual(last, 31.5, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(last, 30.0)
    }

    func testSpikeAndPersistentWeightDoNotTriggerFalseStop() {
        let it = AutoStopWeightIntegrator()
        _ = it.update(nowS: 0.0, inPumpState: true, hasFreshScale: true, rawScaleG: 0.0)
        var n = 0.0
        for k in 1...20 {
            n = it.update(nowS: Double(k) * 0.5, inPumpState: true, hasFreshScale: true, rawScaleG: Double(k) * 1.5)
        }
        XCTAssertEqual(n, 30.0, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 10.5, inPumpState: true, hasFreshScale: true, rawScaleG: 800.0), 30.0, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 11.0, inPumpState: true, hasFreshScale: true, rawScaleG: 30.5), 30.5, accuracy: 1e-6)
        // 持续放上重物第二拍吸收进基线，不虚增液重
        XCTAssertEqual(it.update(nowS: 11.5, inPumpState: true, hasFreshScale: true, rawScaleG: 80.0), 30.5, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 12.0, inPumpState: true, hasFreshScale: true, rawScaleG: 80.5), 30.5, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 12.5, inPumpState: true, hasFreshScale: true, rawScaleG: 81.5), 31.5, accuracy: 1e-6)

        let noise = AutoStopWeightIntegrator()
        _ = noise.update(nowS: 0.0, inPumpState: true, hasFreshScale: true, rawScaleG: 100.0)
        for i in 1..<100 {
            _ = noise.update(nowS: Double(i) * 0.2, inPumpState: true, hasFreshScale: true, rawScaleG: 100.0 + Double(i % 2) * 0.1)
        }
        XCTAssertLessThanOrEqual(noise.currentNetG(), 0.11)
    }

    func testNonPumpHoldAndResetAfterTwoSeconds() {
        let it = AutoStopWeightIntegrator()
        _ = it.update(nowS: 0.0, inPumpState: true, hasFreshScale: true, rawScaleG: 50.0)
        _ = it.update(nowS: 0.5, inPumpState: true, hasFreshScale: true, rawScaleG: 51.5)
        XCTAssertEqual(it.update(nowS: 1.0, inPumpState: false, hasFreshScale: true, rawScaleG: 51.5), 1.5, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 2.2, inPumpState: false, hasFreshScale: true, rawScaleG: 51.5), 1.5, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 3.5, inPumpState: false, hasFreshScale: true, rawScaleG: 51.5), 0.0, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 3.7, inPumpState: true, hasFreshScale: true, rawScaleG: 51.5), 0.0, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 4.2, inPumpState: true, hasFreshScale: true, rawScaleG: 53.0), 1.5, accuracy: 1e-6)
    }

    func testGapFreezeAndChannelResolver() {
        let it = AutoStopWeightIntegrator()
        _ = it.update(nowS: 0.0, inPumpState: true, hasFreshScale: true, rawScaleG: 0.0)
        _ = it.update(nowS: 0.5, inPumpState: true, hasFreshScale: true, rawScaleG: 1.5)
        XCTAssertEqual(it.update(nowS: 4.0, inPumpState: true, hasFreshScale: true, rawScaleG: 150.0), 1.5, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 4.5, inPumpState: true, hasFreshScale: true, rawScaleG: 151.5), 3.0, accuracy: 1e-6)

        let r = BridgeWeightResolver()
        XCTAssertEqual(r.resolve(modeRaw: "automatic", w1412: 180, w1415: 0, nowS: 0), 180, accuracy: 1e-6)
        XCTAssertEqual(r.resolve(modeRaw: "automatic", w1412: 0, w1415: 50, nowS: 0.5), 0, accuracy: 1e-6)
        XCTAssertEqual(r.resolve(modeRaw: "automatic", w1412: 0, w1415: 50, nowS: 3.0), 0, accuracy: 1e-6)
        XCTAssertEqual(r.resolve(modeRaw: "reg1412", w1412: 10, w1415: 50, nowS: 20), 10, accuracy: 1e-6)
        XCTAssertEqual(r.resolve(modeRaw: "reg1415", w1412: 10, w1415: 50, nowS: 20), 50, accuracy: 1e-6)
    }

    func testPumpPhysicallyPushingIgnoresProgramClock() {
        XCTAssertFalse(LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: 0.0, pressureBar: 0.0))
        XCTAssertFalse(LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: 0.2, pressureBar: 0.4))
        XCTAssertFalse(LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: 0.4, pressureBar: 1.5))
        XCTAssertTrue(LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: 3.0, pressureBar: 8.5))
        XCTAssertTrue(LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: 0.6, pressureBar: 6.0))
        XCTAssertFalse(LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: nil, pressureBar: 1.0))
        XCTAssertTrue(LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: nil, pressureBar: 8.0))
    }
}
