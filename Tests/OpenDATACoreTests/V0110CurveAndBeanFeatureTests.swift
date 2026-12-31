import XCTest
@testable import OpenDATACore

final class V0110CurveAndBeanFeatureTests: XCTestCase {
    func testOneEuroSmoothingPreservesPrefixAndPeakPosition() {
        let raw: [Double] = (0..<80).map { 3.0 + 3.0 * sin(Double($0) * 0.18) }
        let ts: [Double] = (0..<80).map { Double($0) * 0.2 }
        let p1 = CurveDisplaySmoother.smoothLivePressure(Array(raw.prefix(40)), timestamps: Array(ts.prefix(40)))
        let fullP = CurveDisplaySmoother.smoothLivePressure(raw, timestamps: ts)
        XCTAssertEqual(p1.count, 40)
        for i in 0..<40 { XCTAssertEqual(p1[i], fullP[i], accuracy: 1e-9) }

        var spike = [Double](repeating: 0, count: 61)
        spike[30] = 9.0; spike[28] = 2.0; spike[29] = 2.0; spike[31] = 2.0; spike[32] = 2.0
        let sm = CurveDisplaySmoother.smoothStatic(spike, sigmaSamples: 1.4)
        let maxIdx = sm.indices.max(by: { sm[$0] < sm[$1] }) ?? -1
        XCTAssertLessThanOrEqual(abs(maxIdx - 30), 1)
        XCTAssertEqual(sm.first, spike.first)
        XCTAssertEqual(sm.last, spike.last)
    }

    func testBridgeDoesNotExtendRealStopTail() {
        let b = CurveDisplaySmoother.bridgeBriefDrops([3.0, 2.8, 0, 0, 2.5, 2.4, 0, 0, 0], maxGapSamples: 3)
        XCTAssertGreaterThan(b[2], 1.0)
        XCTAssertEqual(b.last, 0)
        XCTAssertEqual(b[b.count - 2], 0)
    }

    func testCupEstimatePrioritiesAndLessThanOne() {
        let e1 = BeanCupEstimateCalculator.compute(remainingGrams: 100, initialGrams: 200, beanDoseG: 20, isPourOverStyle: false, lastBrewDoseG: 18, lastLedgerConsumeG: 19)
        XCTAssertEqual(e1.referenceDoseG, 20)
        XCTAssertEqual(e1.doseBasis, .beanDefault)
        XCTAssertEqual(e1.remainingCups, 5)
        XCTAssertEqual(e1.totalCups, 10)

        let e2 = BeanCupEstimateCalculator.compute(remainingGrams: 45, initialGrams: 200, beanDoseG: 0, isPourOverStyle: false, lastBrewDoseG: 22, lastLedgerConsumeG: 19)
        XCTAssertEqual(e2.doseBasis, .lastBrew)
        XCTAssertEqual(e2.remainingCups, 2)

        let e4 = BeanCupEstimateCalculator.compute(remainingGrams: 10, initialGrams: 200, beanDoseG: 0, isPourOverStyle: false, lastBrewDoseG: nil, lastLedgerConsumeG: nil)
        XCTAssertEqual(e4.doseBasis, .fallbackEspresso)
        XCTAssertEqual(e4.formattedRemainingCups, "<1")
        XCTAssertFalse(e4.canBrewAtLeastOneCup)

        let e5 = BeanCupEstimateCalculator.compute(remainingGrams: 30, initialGrams: 100, beanDoseG: 0, isPourOverStyle: true, lastBrewDoseG: nil, lastLedgerConsumeG: nil)
        XCTAssertEqual(e5.referenceDoseG, 15)
        XCTAssertEqual(e5.doseBasis, .fallbackPourOver)
    }

    func testDialInNoteNeverReturnsPlaceholder() {
        XCTAssertNil(BeanDialInNote.from(doseG: 18, yieldG: 36, yieldIsVolumeEstimate: false, durationS: 28, rating: 4, grindNote: nil, nextAdjustment: "  "))
        let n = BeanDialInNote.from(doseG: 18, yieldG: 36, yieldIsVolumeEstimate: false, durationS: 28.4, rating: 5, grindNote: "刻度 24", nextAdjustment: "预浸 +2s")!
        XCTAssertTrue(n.fullDetailText.contains("刻度 24"))
        XCTAssertTrue(n.fullDetailText.contains("预浸 +2s"))
        XCTAssertFalse(n.fullDetailText.contains("下次调整：0"))
    }

    func testDefaultBeanResolveAndGhostFilterAndLedgerSource() {
        let valid: Set<String> = ["b1", "b2"]
        let r1 = DefaultBeanPolicy.resolve(activeID: "b2", defaultID: "b1", skipDefaultNextShot: false, validIDs: valid)
        XCTAssertEqual(r1.beanID, "b2"); XCTAssertFalse(r1.fromDefault)
        let r2 = DefaultBeanPolicy.resolve(activeID: "", defaultID: "b1", skipDefaultNextShot: false, validIDs: valid)
        XCTAssertEqual(r2.beanID, "b1"); XCTAssertTrue(r2.fromDefault)
        let r3 = DefaultBeanPolicy.resolve(activeID: "", defaultID: "b1", skipDefaultNextShot: true, validIDs: valid)
        XCTAssertEqual(r3.beanID, "")
        XCTAssertFalse(DefaultBeanPolicy.afterShotCompleted(skipFlag: true))
        XCTAssertTrue(DefaultBeanPolicy.isGhostShot(durationS: 0, sampleCount: 0, netYieldG: 0))
        XCTAssertFalse(DefaultBeanPolicy.isGhostShot(durationS: 28, sampleCount: 140, netYieldG: 36))
        XCTAssertEqual(LedgerSource.from(raw: "defaultBean").label, "默认豆自动绑定")
    }

    func testSoftwareTareAndLinkSanitizerAndAcaiaUnit() {
        let off = SoftwareTarePolicy.makeOffset(currentRawWeightG: 182.5)
        XCTAssertEqual(SoftwareTarePolicy.netWeightG(currentRawWeightG: 182.5, offsetG: off), 0, accuracy: 1e-9)
        XCTAssertEqual(SoftwareTarePolicy.netWeightG(currentRawWeightG: 218.7, offsetG: off), 36.2, accuracy: 1e-9)

        let url = LinkPasteSanitizer.extractFirstURL("复制笔记 https://xbloom.app/s/abc123?x=1&y=2 （长按打开） 快来")
        XCTAssertEqual(url, "https://xbloom.app/s/abc123?x=1&y=2")
        XCTAssertEqual(LinkPasteSanitizer.extractFirstURL("https://a.com/curve,1。"), "https://a.com/curve,1")

        // Acaia PROCHBT 单位：0 = 克，1 = 盎司，未知值回退克
        XCTAssertEqual(AcaiaScaleCodec.unit(in: [0, 0, 0, 0], at: 3), AcaiaWeightUnit.grams)
        XCTAssertEqual(AcaiaScaleCodec.unit(in: [0, 0, 0, 1], at: 3), AcaiaWeightUnit.ounces)
        XCTAssertEqual(AcaiaScaleCodec.unit(in: [0, 0, 0, 3], at: 3), AcaiaWeightUnit.grams)
    }

    func testBrewSamplePumpFlowCodableBackwardCompatible() throws {
        let s = BrewSample(seq: 0, time: 1.0, machineTime: 1.0, pressure: 8.0, flow: 2.0, weight: 10, volume: 12, temp: 93, pumpFlow: 3.4)
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(BrewSample.self, from: data)
        XCTAssertEqual(back.pumpFlow, 3.4)

        let legacyJSON = #"{"seq":1,"time":2,"machineTime":2,"pressure":9,"flow":2.5,"weight":20,"volume":25,"temp":92}"#.data(using: .utf8)!
        let legacy = try JSONDecoder().decode(BrewSample.self, from: legacyJSON)
        XCTAssertNil(legacy.pumpFlow)
    }

    func testUserSelectableIncludesAllFiveModels() {
        XCTAssertEqual(WendougeeMachineModel.userSelectable, [.dataS, .litaBA, .litaBR, .litaLA, .litaLR])
    }
}
