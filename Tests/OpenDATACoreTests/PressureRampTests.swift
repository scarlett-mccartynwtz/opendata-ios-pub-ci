import XCTest
@testable import OpenDATACore

final class PressureRampTests: XCTestCase {
    private func makeProfile(_ stages: [BrewStage]) -> BrewProfile {
        BrewProfile(name: "斜坡测试", brewTempC: 93, finishKind: .weight, finishValue: 36, stages: stages)
    }

    func testRampDefaultsOffAndBackwardJSONDecode() throws {
        let s = BrewStage(label: "萃取", duration: 10, priority: .pressure, pressure: 9)
        XCTAssertFalse(s.effectivePressureRampEnabled)
        XCTAssertEqual(s.pressureAt(elapsedS: 0), 9.0, accuracy: 0.001)
        XCTAssertEqual(s.pressureAt(elapsedS: 5), 9.0, accuracy: 0.001)

        // 旧曲线 JSON 不含 pressureRampEnabled 字段也能解码为关闭
        let json = """
        {"id":"10000000-0000-0000-0000-0000000000aa","label":"主萃","duration":20,"priority":"pressure","pressure":9.0,"flow":0,"waitAfter":0}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(BrewStage.self, from: json)
        XCTAssertNil(decoded.pressureRampEnabled)
        XCTAssertFalse(decoded.effectivePressureRampEnabled)

        var r = s
        r.pressureRampEnabled = true
        r.pressureRampStartBar = 1.0
        let roundTrip = try JSONDecoder().decode(BrewStage.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(roundTrip.pressureRampEnabled, true)
        XCTAssertEqual(roundTrip.pressureRampStartBar, 1.0)
        XCTAssertTrue(roundTrip.effectivePressureRampEnabled)
    }

    func testLinearUpAndDownInterpolation() {
        var up = BrewStage(label: "升压", duration: 5, priority: .pressure, pressure: 9.0, pressureRampEnabled: true, pressureRampStartBar: 1.0)
        XCTAssertEqual(up.effectivePressureRampStartBar, 1.0, accuracy: 0.001)
        XCTAssertEqual(up.pressureAt(elapsedS: 0), 1.0, accuracy: 0.05)
        XCTAssertEqual(up.pressureAt(elapsedS: 2.5), 5.0, accuracy: 0.05)
        XCTAssertEqual(up.pressureAt(elapsedS: 5), 9.0, accuracy: 0.001)
        XCTAssertEqual(up.pressureAt(elapsedS: 12), 9.0, accuracy: 0.001)
        XCTAssertEqual(up.pressureRampSummaryText, "1.0→9.0 bar · 5s")

        up.pressure = 4.0
        up.pressureRampStartBar = 9.0
        up.duration = 10
        XCTAssertEqual(up.pressureAt(elapsedS: 0), 9.0, accuracy: 0.05)
        XCTAssertEqual(up.pressureAt(elapsedS: 5), 6.5, accuracy: 0.05)
        XCTAssertEqual(up.pressureAt(elapsedS: 10), 4.0, accuracy: 0.05)
        XCTAssertEqual(up.pressureRampDirectionText, "缓慢降压")
    }

    func testRampIgnoredForFlowOrZeroDuration() {
        let flow = BrewStage(label: "流量", duration: 5, priority: .flow, flow: 3, pressureRampEnabled: true, pressureRampStartBar: 1)
        XCTAssertFalse(flow.effectivePressureRampEnabled)
        let zeroDur = BrewStage(label: "纯液重", duration: 0, priority: .pressure, pressure: 9, stageWeightG: 36, pressureRampEnabled: true, pressureRampStartBar: 1)
        XCTAssertFalse(zeroDur.effectivePressureRampEnabled)
    }

    func testExpandedNativeNonLastStageStartsAtOnePerSecond() {
        let s1 = BrewStage(label: "预浸", duration: 4, priority: .pressure, pressure: 0, flow: 3, waitAfter: 2)
        var s2 = BrewStage(label: "缓升", duration: 5, priority: .pressure, pressure: 9, flow: 3, waitAfter: 3, pressureRampEnabled: true, pressureRampStartBar: 1)
        s2.flow = 3
        let s3 = BrewStage(label: "恒压", duration: 10, priority: .pressure, pressure: 9)
        let expanded = expandedNativeProfileStages(for: makeProfile([s1, s2, s3]))
        // 1 (预浸) + 5 (5 个 1s 微段) + 1 (恒压) = 7 段
        XCTAssertEqual(expanded.count, 7)
        XCTAssertEqual(expanded[0].pressure, 0)
        XCTAssertEqual(expanded[0].waitAfter, 2)
        let micro = Array(expanded[1..<6])
        XCTAssertTrue(micro.allSatisfy { $0.duration == 1 })
        XCTAssertEqual(micro.map { $0.pressure }, [1.0, 2.6, 4.2, 5.8, 9.0])
        XCTAssertEqual(micro.dropLast().map { $0.waitAfter }, [0, 0, 0, 0])
        XCTAssertEqual(micro.last?.waitAfter, 3) // 段后浸泡只挂在斜坡最后一个微段末尾
        XCTAssertEqual(expanded[6].pressure, 9.0)
        // 总泵水秒数不变
        XCTAssertEqual(expanded.map { $0.duration }.reduce(0, +), 4 + 5 + 10)
    }

    func testExpandedNativeLastStageEndsAndHoldsTarget() {
        let s1 = BrewStage(label: "预浸", duration: 6, priority: .pressure, pressure: 2)
        let s2 = BrewStage(label: "缓升", duration: 5, priority: .pressure, pressure: 9, waitAfter: 0, pressureRampEnabled: true, pressureRampStartBar: 1)
        let expanded = expandedNativeProfileStages(for: makeProfile([s1, s2]))
        XCTAssertEqual(expanded.count, 6)
        XCTAssertEqual(expanded.last?.pressure, 9.0) // 末段最后一微段直接到 9 bar 并保持
        XCTAssertEqual(expanded.dropLast().last?.pressure, 5.8)
        XCTAssertEqual(expanded[1].pressure, 1.0)
    }

    func testExpandedNeverExceedsBudgetAndKeepsTotalDuration() {
        let stages = (0..<6).map { i in
            BrewStage(label: "S\(i)", duration: 20, priority: .pressure, pressure: Double(2 + i), waitAfter: 2, pressureRampEnabled: true, pressureRampStartBar: 1)
        }
        let p = makeProfile(stages)
        let expanded = expandedNativeProfileStages(for: p)
        XCTAssertLessThanOrEqual(expanded.count, 12)
        XCTAssertTrue(expanded.allSatisfy { $0.duration >= 1 })
        XCTAssertEqual(expanded.map { $0.duration }.reduce(0, +), 120)
        XCTAssertEqual(expanded.map { $0.waitAfter }.reduce(0, +), 12) // 各段浸泡设置完整保留在各自末微段
        let plan = try? ProfileCompiler.buildPlan(profile: p, format: .legacy, isLita: true)
        XCTAssertNotNil(plan)
        let segWrites = plan!.writes.filter { $0.values.count == 6 }
        XCTAssertEqual(segWrites.count, expanded.count)
        XCTAssertEqual(segWrites.last?.values[4], 1)
        XCTAssertTrue(segWrites.dropLast().allSatisfy { $0.values[4] == 0 })
    }

    func testBuildPlanUnchangedWhenRampOff() throws {
        let p = makeProfile([
            BrewStage(label: "预浸", duration: 5, priority: .pressure, pressure: 2, waitAfter: 3),
            BrewStage(label: "萃取", duration: 20, priority: .pressure, pressure: 9)
        ])
        let plan = try ProfileCompiler.buildPlan(profile: p, format: .legacy, isLita: true)
        let segWrites = plan.writes.filter { $0.values.count == 6 }
        XCTAssertEqual(segWrites.count, 2)
        XCTAssertEqual(segWrites[0].values[0], 5)
        XCTAssertEqual(segWrites[0].values[1], 20)
        XCTAssertEqual(segWrites[0].values[3], 3)
        XCTAssertEqual(segWrites[1].values[0], 20)
        XCTAssertEqual(segWrites[1].values[4], 1)
    }

    func testTargetPointAndHostedTimelineFollowRamp() {
        let s1 = BrewStage(label: "预浸", duration: 5, priority: .pressure, pressure: 0, waitAfter: 2)
        let s2 = BrewStage(label: "升压", duration: 10, priority: .pressure, pressure: 9, pressureRampEnabled: true, pressureRampStartBar: 1)
        let p = makeProfile([s1, s2])
        // s2 起点在 5 + 2 = 7s；t = 7 时应为起始压力 1 bar，t = 12 时为半程 5 bar，t = 17 时到终点 9 bar
        XCTAssertEqual(p.targetPoint(at: 7).pressure, 1.0, accuracy: 0.05)
        XCTAssertEqual(p.targetPoint(at: 12).pressure, 5.0, accuracy: 0.05)
        XCTAssertEqual(p.targetPoint(at: 16.9).pressure, 8.9, accuracy: 0.15)
        let h = HostedCurveTimeline.point(at: 12, stages: p.stages, primaryMode: .pressure)
        XCTAssertEqual(h.mainTarget, 5.0, accuracy: 0.05)
        XCTAssertFalse(h.isSoak)
        // 浸泡期仍为 0 不泵水
        XCTAssertTrue(HostedCurveTimeline.point(at: 6, stages: p.stages, primaryMode: .pressure).isSoak)
    }

    func testStageWeightStepperUsesRampPressure() {
        let s = BrewStage(label: "斜坡", duration: 10, priority: .pressure, pressure: 9, pressureRampEnabled: true, pressureRampStartBar: 1, stageWeightG: 36)
        var stepper = StageWeightStepper(stages: [s], primaryMode: .pressure)
        let d0 = stepper.step(dt: 0.05, netWeightG: 0, scaleFresh: true, netPumpedMl: 0,
                              finishKind: .weight, finishValue: 60, preDripG: 0, wallElapsedS: 0.05)
        XCTAssertEqual(d0.mainTarget, 1.04, accuracy: 0.2)
        var d1 = d0
        for k in 1...100 {
            let tk = 0.05 + Double(k) * 0.05
            d1 = stepper.step(dt: 0.05, netWeightG: tk, scaleFresh: true, netPumpedMl: tk,
                              finishKind: .weight, finishValue: 60, preDripG: 0, wallElapsedS: tk)
        }
        XCTAssertEqual(d1.mainTarget, 5.04, accuracy: 0.2)
    }
}
