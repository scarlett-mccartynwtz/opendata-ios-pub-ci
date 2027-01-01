import XCTest
@testable import OpenDATACore

final class AdvancedCurveSpecTests: XCTestCase {
    func testCompileClassicTemplateIsHostReady() {
        guard let tpl = AdvancedCurveSpec.templates.first else { return XCTFail("missing templates") }
        var p = BrewProfile(name: "高级测试", stages: [])
        tpl.spec.apply(to: &p)
        p.brewTempC = tpl.temperatureC
        XCTAssertTrue(p.isAdvancedCurve)
        XCTAssertEqual(p.stages.count, 4)
        XCTAssertEqual(p.finishKind, .weight)
        XCTAssertEqual(p.finishValue, 36.0, accuracy: 0.001)
        // 累计出液重折算为每段增量
        XCTAssertEqual(p.stages[0].stageWeightG ?? 0, 1.5, accuracy: 0.001)
        XCTAssertEqual(p.stages[1].stageWeightG ?? 0, 23.5, accuracy: 0.001)
        XCTAssertEqual(p.stages[2].stageWeightG ?? 0, 7.0, accuracy: 0.001)
        XCTAssertEqual(p.stages[3].stageWeightG ?? 0, 4.0, accuracy: 0.001)
        // 阶段主控方向统一为压力，托管可执行
        XCTAssertEqual(Set(p.stages.map { $0.priority }), [.pressure])
        XCTAssertTrue(p.requiresStageWeightStepper)
        let errs = ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: 10)
        XCTAssertEqual(errs, [], "高级模板应通过编译校验：\(errs)")
        if case .hostLimited(let primary) = DualCurveRouter.plan(for: p) {
            XCTAssertEqual(primary, .pressure)
        } else {
            XCTFail("高级模板应走 App 托管")
        }
    }

    func testAllTemplatesValidateAndCompile() {
        for tpl in AdvancedCurveSpec.templates {
            XCTAssertEqual(tpl.spec.validationErrors(), [], "模板 \(tpl.name) 校验失败")
            var p = BrewProfile(name: tpl.name, roastTag: tpl.category, brewTempC: tpl.temperatureC, stages: [])
            tpl.spec.apply(to: &p)
            let errs = ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: 10)
            XCTAssertEqual(errs, [], "模板 \(tpl.name) 编译校验失败：\(errs)")
        }
    }

    func testMixedPressureAndFlowRejected() {
        let spec = AdvancedCurveSpec(stages: [
            AdvCurveStage(name: "预浸", action: .pressureConst, targetTenths: 20, exitType: .weight, exitValue: 150),
            AdvCurveStage(name: "收尾", action: .flow, targetTenths: 15, exitType: .weight, exitValue: 3600),
        ])
        let errs = spec.validationErrors()
        XCTAssertTrue(errs.contains(where: { $0.contains("混搭") }), "应提示混搭不支持：\(errs)")
        var p = BrewProfile(name: "混搭", stages: [])
        spec.apply(to: &p)
        XCTAssertTrue(ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: 10).contains(where: { $0.contains("主控方向需统一") }))
    }

    func testMonotonicNormalizeAndFirstDrop() {
        let spec = AdvancedCurveSpec(stages: [
            AdvCurveStage(name: "a", action: .pressureConst, targetTenths: 90, exitType: .weight, exitValue: 3000),
            AdvCurveStage(name: "b", action: .pressureConst, targetTenths: 90, exitType: .weight, exitValue: 1000),
        ])
        let fixed = spec.normalized()
        XCTAssertEqual(fixed.stages[1].exitValue, 3050)
        XCTAssertTrue(fixed.stages[0].isFirstDropWeight == false)
        XCTAssertEqual(AdvancedCurveSpec(stages: [
            AdvCurveStage(name: "预浸", action: .pressureConst, targetTenths: 20, exitType: .weight, exitValue: 150)
        ]).stages[0].isFirstDropWeight, true)
    }

    func testSafetyPolicyMirrorsOpenHOYI() {
        let spec = AdvancedCurveSpec(stages: [
            AdvCurveStage(name: "预浸", action: .pressureConst, targetTenths: 20, exitType: .weight, exitValue: 150),
            AdvCurveStage(name: "主萃", action: .pressureConst, targetTenths: 90, exitType: .weight, exitValue: 2500),
            AdvCurveStage(name: "闷蒸", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 18),
            AdvCurveStage(name: "收尾", action: .flow, targetTenths: 15, exitType: .water, exitValue: 200),
        ])
        XCTAssertEqual(spec.effectiveSafetyTimeoutS(index: 0), 18)
        XCTAssertEqual(spec.effectiveSafetyTimeoutS(index: 1), 43) // 23.5g*1.3+12=42.55→43
        XCTAssertEqual(spec.effectiveSafetyTimeoutS(index: 2), 26)
        XCTAssertEqual(spec.effectiveSafetyTimeoutS(index: 3), 34) // 20ml/1.5*1.8+10=34
        XCTAssertEqual(spec.effectiveSafetyWaterMl(index: 2), 15)
        XCTAssertEqual(spec.effectiveSafetyWaterMl(index: 3), 35)
    }

    func testFollowActionCompilesToPressureRamp() {
        let spec = AdvancedCurveSpec(stages: [
            AdvCurveStage(name: "恒压", action: .pressureConst, targetTenths: 60, exitType: .weight, exitValue: 500),
            AdvCurveStage(name: "跟随", action: .pressureFollow, targetTenths: 90, exitType: .weight, exitValue: 2500),
        ])
        XCTAssertEqual(spec.validationErrors(), [])
        let stages = spec.compiledStages()
        XCTAssertEqual(stages[1].priority, .pressure)
        XCTAssertEqual(stages[1].pressure, 9.0, accuracy: 0.001)
        XCTAssertEqual(stages[1].pressureRampEnabled, true)
        XCTAssertEqual(stages[1].pressureRampStartBar ?? 0, 6.0, accuracy: 0.001)
    }

    func testBloomCompilesToZeroTargetInFlowPrimary() {
        let spec = AdvancedCurveSpec(stages: [
            AdvCurveStage(name: "润粉", action: .flow, targetTenths: 30, exitType: .water, exitValue: 200),
            AdvCurveStage(name: "闷蒸", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 18),
            AdvCurveStage(name: "主萃", action: .flow, targetTenths: 22, exitType: .weight, exitValue: 3600),
        ])
        XCTAssertEqual(spec.validationErrors(), [])
        let stages = spec.compiledStages()
        XCTAssertEqual(stages[1].priority, .flow)
        XCTAssertEqual(stages[1].flow, 0.0, accuracy: 0.0001)
        XCTAssertEqual(stages[1].duration, 18)
        XCTAssertNil(stages[1].stageWeightG)
        var p = BrewProfile(name: "bloom", stages: [])
        spec.apply(to: &p)
        XCTAssertEqual(ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: 10), [])
    }

    func testTimeFinalCompilesToSentinelFinish() {
        let spec = AdvancedCurveSpec(stages: [
            AdvCurveStage(name: "only", action: .pressureConst, targetTenths: 90, exitType: .time, exitValue: 25),
        ])
        var p = BrewProfile(name: "time-only", stages: [])
        spec.apply(to: &p)
        XCTAssertEqual(p.finishKind, .weight)
        XCTAssertEqual(p.finishValue, AdvancedCurveSpec.noWeightTargetSentinelG, accuracy: 0.001)
        XCTAssertNil(p.stages[0].stageWeightG)
        XCTAssertEqual(ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: 10), [])
    }

    func testFromTraditionalRoundTrip() {
        let traditional = BrewProfile(name: "传统", stages: [
            BrewStage(label: "预浸", duration: 6, priority: .pressure, pressure: 3.0),
            BrewStage(label: "主萃", duration: 20, priority: .pressure, pressure: 9.0),
        ])
        let spec = AdvancedCurveSpec.fromTraditional(traditional)
        XCTAssertEqual(spec.stages.count, 2)
        XCTAssertEqual(spec.stages[0].exitType, .time)
        XCTAssertEqual(spec.stages[0].exitValue, 6)
        XCTAssertEqual(spec.stages[0].targetTenths, 30)
    }

    func testCodableBackwardCompatibility() throws {
        let legacy = BrewProfile(name: "legacy", stages: [BrewStage(label: "s", duration: 10, priority: .pressure, pressure: 8)])
        let data = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(BrewProfile.self, from: data)
        XCTAssertNil(decoded.advanced)
        XCTAssertFalse(decoded.isAdvancedCurve)

        var adv = legacy
        AdvancedCurveSpec.defaultDraft().apply(to: &adv)
        let advData = try JSONEncoder().encode(adv)
        let advDecoded = try JSONDecoder().decode(BrewProfile.self, from: advData)
        XCTAssertEqual(advDecoded.advanced, adv.advanced)
        XCTAssertTrue(advDecoded.isAdvancedCurve)
    }

    func testSinglePumpPolicyRewritesFlowAdvanced() {
        let spec = AdvancedCurveSpec(stages: [
            AdvCurveStage(name: "填粉", action: .flow, targetTenths: 25, exitType: .time, exitValue: 8),
            AdvCurveStage(name: "主萃", action: .flow, targetTenths: 30, exitType: .weight, exitValue: 3600),
        ])
        var p = BrewProfile(name: "flow adv", stages: [])
        spec.apply(to: &p)
        let converted = SinglePumpVisibilityPolicy.pressureOnlyDraft(p)
        XCTAssertTrue(converted.stages.allSatisfy { $0.priority == .pressure })
        XCTAssertTrue(converted.advanced?.stages.allSatisfy { $0.action == .pressureConst } ?? false)
        XCTAssertEqual(ProfileCompiler.validationErrors(converted, maxPressure: 12, maxFlow: 10), [])
    }
}
