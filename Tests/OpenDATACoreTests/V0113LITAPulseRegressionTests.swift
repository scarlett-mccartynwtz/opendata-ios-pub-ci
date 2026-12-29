import XCTest
@testable import OpenDATACore

/// v0.10.13 LITA 点动脉冲与机型识别回归测试：防回退到无回执定时盲写，并锁死 DATA-S 脉冲不变。
final class V0113LITAPulseRegressionTests: XCTestCase {
    func testPostEchoHoldLadderAndClamping() {
        XCTAssertEqual(LITAControlPolicy.litaFirstPulseHoldMs, 50)
        XCTAssertEqual(LITAControlPolicy.litaRetryPulseHoldMs, 85)
        XCTAssertEqual(LITAControlPolicy.litaThirdPulseHoldMs, 115)
        let ladder = [LITAControlPolicy.litaFirstPulseHoldMs, LITAControlPolicy.litaRetryPulseHoldMs, LITAControlPolicy.litaThirdPulseHoldMs]
        XCTAssertEqual(ladder, ladder.sorted())
        XCTAssertTrue(ladder.allSatisfy { (0...130).contains($0) })

        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: nil), 50)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: 0), 0)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: 70), 70)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: -5), 0)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: 300), 130)

        // DATA-S 红线：任何覆盖值一律 100ms
        for ov in [nil, 0, 35, 70, 1000] as [Int?] {
            XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: false, overrideMs: ov), 100)
        }
    }

    func testManualPressureProfileKeepsNonZeroFuseAndValidStage() {
        let p = LITAControlPolicy.manualPressureProfile(timeS: 15, pressureBar: 8.0, brewTempC: 93)
        XCTAssertEqual(p.stages.count, 1)
        XCTAssertEqual(p.finishKind, .volume)
        XCTAssertGreaterThan(p.finishValue, 0)
        XCTAssertTrue((1...65).contains(p.stages[0].duration))
        XCTAssertEqual(p.stages[0].pressure, 8.0, accuracy: 0.001)
    }

    func testFirmwareNumberNeverDecidesModelButLITANameDoes() {
        // LITA 五位数固件 22419 与 DATA-S 18706 同区间，机型只由名字/用户选择决定
        let litaGeneric = WendougeeMachineModel.suggested(peripheralID: "u1", name: "LITA_AABBCCDDEEFF", rememberedRaw: nil)
        XCTAssertEqual(litaGeneric.model, .litaBA)
        XCTAssertTrue(litaGeneric.isUncertain)
        let wdgGeneric = WendougeeMachineModel.suggested(peripheralID: "u2", name: "WDG_Data_AABBCCDDEEFF", rememberedRaw: nil)
        XCTAssertEqual(wdgGeneric.model, .dataS)
        XCTAssertTrue(wdgGeneric.isUncertain)
        let rememberedLITA = WendougeeMachineModel.suggested(peripheralID: "u2", name: "WDG_Data_AABBCCDDEEFF", rememberedRaw: WendougeeMachineModel.litaBR.rawValue)
        XCTAssertEqual(rememberedLITA.model, .litaBR)
        XCTAssertFalse(rememberedLITA.isUncertain)
    }
}
