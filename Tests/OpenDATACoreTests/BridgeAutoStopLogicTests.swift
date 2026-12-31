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

    func testNonPumpHoldKeepsWeightAcrossSwitchGapAndResetsAfter8Seconds() {
        let it = AutoStopWeightIntegrator()
        _ = it.update(nowS: 0.0, inPumpState: true, hasFreshScale: true, rawScaleG: 50.0)
        _ = it.update(nowS: 0.5, inPumpState: true, hasFreshScale: true, rawScaleG: 51.5)
        // 非泵态 <8s（含切维度停泵重启 3.5s 间隙）保持已萃液重不清零
        XCTAssertEqual(it.update(nowS: 1.0, inPumpState: false, hasFreshScale: true, rawScaleG: 51.5), 1.5, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 2.2, inPumpState: false, hasFreshScale: true, rawScaleG: 51.8), 1.8, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 4.0, inPumpState: false, hasFreshScale: true, rawScaleG: 52.0), 2.0, accuracy: 1e-6)
        // 恢复泵态继续累加，不吞间隙中滴落的液重
        XCTAssertEqual(it.update(nowS: 4.2, inPumpState: true, hasFreshScale: true, rawScaleG: 52.0), 2.0, accuracy: 1e-6)
        XCTAssertEqual(it.update(nowS: 4.7, inPumpState: true, hasFreshScale: true, rawScaleG: 53.5), 3.5, accuracy: 1e-6)
        // 真正停泵超 8s 后才归零准备下一杯
        _ = it.update(nowS: 5.0, inPumpState: false, hasFreshScale: true, rawScaleG: 53.5)
        XCTAssertEqual(it.update(nowS: 13.2, inPumpState: false, hasFreshScale: true, rawScaleG: 53.5), 0.0, accuracy: 1e-6)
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

    func testSlowBluetoothAndBridgeScalePushStillReachAutoStopTarget() {
        // 模拟真实 BLE 直连秤 / 机身桥接秤：0.8s 才推送一次新重量，App 每 0.2s 轮询（旧版在此场景 100% 自停失效）
        for pushInterval in [0.4, 0.8, 1.2] {
            let it = AutoStopWeightIntegrator()
            var rawW = 0.0
            var lastOut = 0.0
            var reachedAt: Double? = nil
            for k in 0..<400 {
                let t = Double(k) * 0.2
                // 真实出液速率 3.6 g/s，每 0.05s 出 0.18g
                if t > 0 { rawW += 3.6 * 0.2 }
                let pushedRaw = (rawW / (3.6 * pushInterval)).rounded(.down) * (3.6 * pushInterval)
                lastOut = it.update(nowS: t, inPumpState: true, hasFreshScale: true, rawScaleG: pushedRaw)
                if lastOut >= 36.0 && reachedAt == nil { reachedAt = t }
            }
            XCTAssertNotNil(reachedAt, "秤推送间隔 \(pushInterval)s 时必须能到达 36g 自停目标")
            // 到目标时刻应紧贴真实出液 36g，不应因吞重导致严重超萃（最多晚一个推送周期多出的液量）
            if let rt = reachedAt {
                XCTAssertLessThanOrEqual(rt, 36.0 / 3.6 + pushInterval + 0.5, "秤推送间隔 \(pushInterval)s 时不应过度晚停")
            }
            XCTAssertLessThanOrEqual(abs(lastOut - (rawW - rawW.truncatingRemainder(dividingBy: 3.6 * pushInterval))), 2.0)
        }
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


    func testCurveLevelTotalWaterMlCodableCompatibilityAndValidation() throws {
        let base = BrewProfile(name: "W", brewTempC: 93, finishKind: .weight, finishValue: 36,
                               stages: [BrewStage(label: "萃", duration: 28, priority: .pressure, pressure: 9.0, flow: 0, waitAfter: 0)])
        XCTAssertNil(base.totalWaterMl)
        XCTAssertTrue(ProfileCompiler.validationErrors(base).isEmpty)

        var onCurve = base
        onCurve.totalWaterMl = 65
        XCTAssertTrue(ProfileCompiler.validationErrors(onCurve).isEmpty)
        let data = try JSONEncoder().encode(onCurve)
        let decoded = try JSONDecoder().decode(BrewProfile.self, from: data)
        XCTAssertEqual(decoded.totalWaterMl ?? 0, 65, accuracy: 1e-6)

        // 老版本 JSON 不含 totalWaterMl 字段，必须向后兼容解出 nil
        let legacy = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var legacyMut = legacy
        legacyMut.removeValue(forKey: "totalWaterMl")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyMut)
        let legacyDecoded = try JSONDecoder().decode(BrewProfile.self, from: legacyData)
        XCTAssertNil(legacyDecoded.totalWaterMl)

        var bad = base
        bad.totalWaterMl = 5
        XCTAssertFalse(ProfileCompiler.validationErrors(bad).isEmpty)
    }
}
