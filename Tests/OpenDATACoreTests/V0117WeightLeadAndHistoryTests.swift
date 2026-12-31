import XCTest
@testable import OpenDATACore

final class V0117WeightLeadAndHistoryTests: XCTestCase {

    func testWeightLeadAutoFeedForwardAndManualTrim() {
        // 显式 0.8s 窗口验证计算比例；默认窗口 0.48s 覆盖停泵判定/传输/余液滴落（3g/s 提前 1.44g）
        let auto = WeightTargetLead.autoLeadG(flowGPerS: 3.0, baseLeadSeconds: 0.8)
        XCTAssertEqual(auto, 2.4, accuracy: 0.001)
        let total = WeightTargetLead.effectiveAdvanceG(flowGPerS: 3.0, autoEnabled: true, manualExtraG: 0)
        XCTAssertEqual(total, 1.44, accuracy: 0.001)
        let thr = WeightTargetLead.triggerThreshold(targetG: 28, preDripG: 0, advanceG: total)
        XCTAssertEqual(thr, 28 - 1.44, accuracy: 0.001)
        let thr04 = WeightTargetLead.triggerThreshold(targetG: 28, preDripG: 0.4, advanceG: total)
        XCTAssertEqual(thr04, 28 - 0.4 - 1.44, accuracy: 0.001)
        XCTAssertFalse(WeightTargetLead.isReached(netWeightG: thr04 - 0.2, targetG: 28, preDripG: 0.4, advanceG: total))
        XCTAssertTrue(WeightTargetLead.isReached(netWeightG: thr04 + 0.01, targetG: 28, preDripG: 0.4, advanceG: total))

        // 手动额外 +1g 更提前；关自动后只用手动量；负数延后；夹紧范围生效
        XCTAssertEqual(WeightTargetLead.effectiveAdvanceG(flowGPerS: 3.0, autoEnabled: false, manualExtraG: 1.5), 1.5, accuracy: 0.001)
        XCTAssertEqual(WeightTargetLead.effectiveAdvanceG(flowGPerS: 3.0, autoEnabled: false, manualExtraG: -2.0), -2.0, accuracy: 0.001)
        XCTAssertEqual(WeightTargetLead.effectiveAdvanceG(flowGPerS: 3.0, autoEnabled: true, manualExtraG: 99), WeightTargetLead.autoLeadG(flowGPerS: 3.0) + 10.0, accuracy: 0.001)
        XCTAssertEqual(WeightTargetLead.effectiveAdvanceG(flowGPerS: 3.0, autoEnabled: false, manualExtraG: -99), -5.0, accuracy: 0.001)
        // 低流速提前量有下限保护，高流速上限封顶
        XCTAssertGreaterThanOrEqual(WeightTargetLead.autoLeadG(flowGPerS: 0.2), 0.3)
        XCTAssertLessThanOrEqual(WeightTargetLead.autoLeadG(flowGPerS: 20), 3.6)
    }

    func testStageWeightStepperLeadAdvancesStageAndFinish() {
        let stages = [
            BrewStage(label: "一萃", duration: 40, priority: .pressure, pressure: 9.0, flow: 0, waitAfter: 0, stageWeightG: 28),
            BrewStage(label: "二萃", duration: 30, priority: .pressure, pressure: 6.0, flow: 0, waitAfter: 0, stageWeightG: nil)
        ]

        // 默认无提前量：25.7g 仍在第一段
        var s0 = StageWeightStepper(stages: stages, primaryMode: .pressure)
        let d0 = s0.step(dt: 0.05, netWeightG: 25.7, scaleFresh: true, netPumpedMl: 30, finishKind: .weight, finishValue: 45, preDripG: 0, wallElapsedS: 8)
        XCTAssertEqual(d0.stageIndex, 0)
        XCTAssertFalse(d0.advancedThisTick)

        // 加 2.4g 提前量：25.7 + 2.4 = 28.1 >= 28 立即跳第 2 段
        var s1 = StageWeightStepper(stages: stages, primaryMode: .pressure)
        let d1 = s1.step(dt: 0.05, netWeightG: 25.7, scaleFresh: true, netPumpedMl: 30, finishKind: .weight, finishValue: 45, preDripG: 0, wallElapsedS: 8, weightAdvanceG: 2.4)
        XCTAssertTrue(d1.advancedThisTick)
        XCTAssertEqual(d1.stageIndex, 1)
        XCTAssertEqual(d1.mainTarget, 6.0, accuracy: 0.001)

        // 纯液重段（duration == 0）：LITA 托管依靠 weightAdvanceG 提前跳段
        let pureStages = [
            BrewStage(label: "纯液重前段", duration: 0, priority: .pressure, pressure: 8.0, flow: 0, waitAfter: 0, stageWeightG: 28),
            BrewStage(label: "收尾", duration: 10, priority: .pressure, pressure: 5.0, flow: 0, waitAfter: 0, stageWeightG: nil)
        ]
        var ps = StageWeightStepper(stages: pureStages, primaryMode: .pressure)
        let pd = ps.step(dt: 0.05, netWeightG: 25.7, scaleFresh: true, netPumpedMl: 30, finishKind: .volume, finishValue: 80, preDripG: 0, wallElapsedS: 8, weightAdvanceG: 2.4)
        XCTAssertEqual(pd.stageIndex, 1)
        XCTAssertTrue(pd.advancedThisTick)

        // 整杯定重到点提前停泵（末段单段场景）
        let single = [BrewStage(label: "定重萃", duration: 60, priority: .pressure, pressure: 9.0, flow: 0, waitAfter: 0, stageWeightG: 28)]
        var noLead = StageWeightStepper(stages: single, primaryMode: .pressure)
        let r0 = noLead.step(dt: 0.05, netWeightG: 25.7, scaleFresh: true, netPumpedMl: 30, finishKind: .weight, finishValue: 28, preDripG: 0.4, wallElapsedS: 8)
        XCTAssertFalse(r0.shouldStopBrew)
        var withLead = StageWeightStepper(stages: single, primaryMode: .pressure)
        let r1 = withLead.step(dt: 0.05, netWeightG: 25.7, scaleFresh: true, netPumpedMl: 30, finishKind: .weight, finishValue: 28, preDripG: 0.4, wallElapsedS: 8, weightAdvanceG: 2.4)
        XCTAssertTrue(r1.shouldStopBrew)
        XCTAssertTrue(r1.finished)
    }

    func testShotRecordNewFieldsBackwardCompatibleCodable() throws {
        let s = ShotRecord(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            endedAt: Date(timeIntervalSince1970: 1_700_000_030),
            profileId: UUID(), profileName: "测试", profileSnapshot: BrewProfile(name: "测试", finishKind: .weight, finishValue: 28, stages: [BrewStage(label: "萃", duration: 30, priority: .pressure, pressure: 9, flow: 0, waitAfter: 0)]),
            beanName: "花魁", doseG: 18, targetYieldG: 28, measuredYieldG: 28.2, durationS: 30,
            peakPressure: 9.1, avgPressure: 8.0, peakFlow: 2.5, samples: [],
            flowIsScaleMeasured: true, yieldIsPumpedEstimate: false
        )
        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(ShotRecord.self, from: data)
        XCTAssertEqual(decoded.flowIsScaleMeasured, true)
        XCTAssertEqual(decoded.yieldIsPumpedEstimate, false)

        // 模拟旧版 v0.10.16 无新字段 JSON：解码不应抛错，字段回退 nil
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj.removeValue(forKey: "flowIsScaleMeasured")
        obj.removeValue(forKey: "yieldIsPumpedEstimate")
        let legacyData = try JSONSerialization.data(withJSONObject: obj)
        let legacy = try JSONDecoder().decode(ShotRecord.self, from: legacyData)
        XCTAssertNil(legacy.flowIsScaleMeasured)
        XCTAssertNil(legacy.yieldIsPumpedEstimate)
        XCTAssertEqual(legacy.measuredYieldG, 28.2, accuracy: 0.001)
    }
}
