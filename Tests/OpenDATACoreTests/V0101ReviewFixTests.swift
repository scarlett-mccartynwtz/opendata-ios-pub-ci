import XCTest
@testable import OpenDATACore

final class V0101ReviewFixTests: XCTestCase {

    private func baseSnapshot(boilerOn: Bool = true, tempC: Double = 45.0, targetTempC: Int = 93, status: MachineRunStatus = .idle) -> SafetySnapshot {
        SafetySnapshot(isConnected: true, isReady: true, status: status, errorCode: 0,
                       brewTempC: tempC, targetBrewTempC: targetTempC, brewBoilerEnabled: boilerOn, pressureBar: 0.0,
                       telemetryAgeS: 0.2, hasFreshScale: true, scaleAgeS: 0.2, scaleWeightG: 0.0,
                       profileUploaded: true, readbackVerified: true)
    }

    // MARK: 坑1：自动设温不得绕过锅炉关闭或真实升温

    func testAutoSetTempNeverBypassesBoilerOff() {
        let p = BrewProfile.presets[0]
        let snap = baseSnapshot(boilerOn: false, tempC: 92.9, targetTempC: p.brewTempC)
        let checks = SafetyGate.evaluate(snapshot: snap, profile: p, autonomy: .l2SemiAuto,
                                         requireReadback: false, maxPressureCap: 12.0, brewTempToleranceC: 2.5)
        let blockers = BrewSafetyPolicy.blockingIssues(from: checks, autoSetTemp: true, boilerEnabled: false,
                                                       machineTargetTempC: p.brewTempC, profileTempC: p.brewTempC,
                                                       actualTempC: 92.9, toleranceC: 2.5)
        XCTAssertTrue(blockers.contains(where: { $0.id == "boilerEnabled" }), "锅炉关闭即使自动设温开启也必须阻断")
        let decision = BrewSafetyPolicy.preheatDecision(autoSetTemp: true, boilerEnabled: false,
                                                        machineTargetTempC: p.brewTempC, curveTempC: p.brewTempC,
                                                        actualTempC: 92.9, toleranceC: 2.5)
        XCTAssertEqual(decision, .blockBoilerOff)
    }

    func testSameTargetSetpointButColdWaterStillWaitsForHeat() {
        let p = BrewProfile.presets[0]
        let d = BrewSafetyPolicy.preheatDecision(autoSetTemp: true, boilerEnabled: true,
                                                 machineTargetTempC: p.brewTempC, curveTempC: p.brewTempC,
                                                 actualTempC: 50.0, toleranceC: 2.5)
        XCTAssertEqual(d, .writeTargetAndWait, "设定值相同但实测水温冷时必须进入升温等待，不可直接开泵")
        XCTAssertEqual(BrewSafetyPolicy.preheatDecision(autoSetTemp: true, boilerEnabled: true,
                                                        machineTargetTempC: p.brewTempC, curveTempC: p.brewTempC,
                                                        actualTempC: Double(p.brewTempC) + 1.0, toleranceC: 2.5), .proceed)
    }

    func testManualTempModeBlocksUntilCurveTempReachedAndFresh() {
        let d = BrewSafetyPolicy.preheatDecision(autoSetTemp: false, boilerEnabled: true,
                                                 machineTargetTempC: 90, curveTempC: 95,
                                                 actualTempC: 90.0, toleranceC: 2.0)
        XCTAssertEqual(d, .blockTempNotReady(current: 90.0))
        XCTAssertTrue(BrewSafetyPolicy.isReadyAndFresh(telemetryTempC: 93.2, targetTempC: 93, toleranceC: 2.5, telemetryAgeSec: 1.5))
        XCTAssertFalse(BrewSafetyPolicy.isReadyAndFresh(telemetryTempC: 93.0, targetTempC: 93, toleranceC: 2.5, telemetryAgeSec: 30.0))
    }

    func testOtherHardSafetyBlockersPreservedUnderAutoSetTemp() {
        let p = BrewProfile.presets[0]
        var snap = baseSnapshot(boilerOn: true, tempC: 50.0, targetTempC: p.brewTempC)
        snap.errorCode = 2
        snap.status = .profile
        let checks = SafetyGate.evaluate(snapshot: snap, profile: p, autonomy: .l2SemiAuto,
                                         requireReadback: false, maxPressureCap: 12.0, brewTempToleranceC: 2.5)
        let blockers = BrewSafetyPolicy.blockingIssues(from: checks, autoSetTemp: true, boilerEnabled: true,
                                                       machineTargetTempC: p.brewTempC, profileTempC: p.brewTempC,
                                                       actualTempC: 50.0, toleranceC: 2.5)
        let ids = Set(blockers.map { $0.id })
        XCTAssertTrue(ids.contains("alarm"))
        XCTAssertTrue(ids.contains("idle"))
        XCTAssertFalse(ids.contains("boilerEnabled"))
        XCTAssertTrue(checks.filter { !$0.passed && $0.blocking && $0.id != "boiler" }.allSatisfy { ids.contains($0.id) })
    }

    // MARK: 坑6：流量限幅上限全链路一致

    func testUnifiedFlowCapAcceptedAcrossCompilerSanitizerAndSafetyGate() {
        let flowCap = ProfileCompiler.defaultMaxFlowMlS
        XCTAssertEqual(flowCap, 10.0, accuracy: 0.001)
        var stages = [BrewStage(label: "流量段", duration: 10, priority: .flow, pressure: 0, flow: 9.6, waitAfter: 0)]
        var p = BrewProfile(name: "高流量上限验证", brewTempC: 92, finishKind: .volume, finishValue: 60, stages: stages)
        XCTAssertTrue(ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: ProfileCompiler.defaultMaxFlowMlS).isEmpty)
        let cleaned = ProfileSanitizer.sanitize(p, maxPressure: 12).profile
        XCTAssertEqual(cleaned.stages[0].flow, 9.6, accuracy: 0.001)

        let snap = baseSnapshot(boilerOn: true, tempC: Double(p.brewTempC), targetTempC: p.brewTempC)
        let gateChecks = SafetyGate.evaluate(snapshot: snap, profile: p, autonomy: .l2SemiAuto,
                                             requireReadback: false, maxPressureCap: 12.0, brewTempToleranceC: 2.5)
        let cb = gateChecks.first(where: { $0.id == "curveBounds" })
        XCTAssertEqual(cb?.passed, true)

        stages[0].flow = flowCap + 1.0
        p.stages = stages
        XCTAssertFalse(ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: ProfileCompiler.defaultMaxFlowMlS).isEmpty)
        let gateOver = SafetyGate.evaluate(snapshot: snap, profile: p, autonomy: .l2SemiAuto,
                                           requireReadback: false, maxPressureCap: 12.0, brewTempToleranceC: 2.5)
        XCTAssertEqual(gateOver.first(where: { $0.id == "curveBounds" })?.passed, false)
        XCTAssertFalse(gateOver.first(where: { $0.id == "curveBounds" })?.detail.contains("8 ml/s") ?? true)
    }

    // MARK: 坑7b：流量估计延迟下降

    func testDefaultFlowEstimatorHasLowerStepLagAndAccurateSteadySlope() {
        var fastEst = PumpFlowEstimator()
        func t63(useFast: Bool) -> Double {
            var e = PumpFlowEstimator(windowSec: useFast ? 0.7 : 1.2, minSpanSec: useFast ? 0.25 : 0.35)
            var vol = 0.0
            for k in 0..<60 {
                vol += 1.5 * 0.1
                e.addSample(time: Double(k) * 0.1, rawVolumeMl: vol.rounded(.down))
            }
            let t0 = 60 * 0.1
            for k in 60..<200 {
                let t = Double(k) * 0.1
                vol += 4.0 * 0.1
                e.addSample(time: t, rawVolumeMl: vol.rounded(.down))
                if (e.latestEstimateMlS - 1.5) / 2.5 >= 0.63 { return t - t0 }
            }
            return 99
        }
        let fastT63 = t63(useFast: true)
        let legacyT63 = t63(useFast: false)
        XCTAssertLessThan(fastT63, 0.55, "新默认窗口 t63 阶跃响应应小于 0.55s，实测 \(fastT63)")
        XCTAssertLessThan(fastT63, legacyT63 * 0.65, "新默认窗口延迟应比旧 1.2s 窗口缩短 35% 以上")

        var q = 0.0
        var tail: [Double] = []
        for k in 0..<150 {
            let t = Double(k) * 0.11
            q += 3.0 * 0.11
            fastEst.addSample(time: t, rawVolumeMl: q.rounded(.down))
            if t > 10 { tail.append(fastEst.latestEstimateMlS) }
        }
        let mean = tail.reduce(0, +) / Double(tail.count)
        XCTAssertEqual(mean, 3.0, accuracy: 0.15)
    }

    // MARK: SEQ 路由判定与差值模型

    func testPourOverSEQLaunchRoutingAndRoundTrip() {
        let spec = [
            PourOverStepSpec(label: "闷蒸", volumeMl: 45, temperatureC: 92, flowMlS: 4.0, restAfterSeconds: 20),
            PourOverStepSpec(label: "第2段", volumeMl: 75, temperatureC: 91, flowMlS: 4.2, restAfterSeconds: 12),
            PourOverStepSpec(label: "第3段", volumeMl: 90, temperatureC: 89, flowMlS: 4.5, restAfterSeconds: 0)
        ]
        let seqProfile = PourOverSEQLogic.buildProfile(name: "肯尼亚三段", doseG: 15, mode: "machine", steps: spec)
        XCTAssertTrue(BrewSafetyPolicy.shouldRouteToPourOverSEQ(seqProfile))
        XCTAssertFalse(BrewSafetyPolicy.shouldRouteToPourOverSEQ(BrewProfile.presets[0]))

        let decodedSteps = PourOverSEQLogic.steps(from: seqProfile)
        XCTAssertEqual(decodedSteps.count, 3)
        XCTAssertEqual(decodedSteps.map { $0.volumeMl }, [45, 75, 90])
        XCTAssertEqual(decodedSteps.map { $0.temperatureC }, [92, 91, 89])
        XCTAssertEqual(seqProfile.brewTempC, 92)
    }

    func testShotDeltaSummary() {
        let a = ShotRecord(startedAt: Date(timeIntervalSince1970: 1000), endedAt: Date(timeIntervalSince1970: 1028),
                           profileId: UUID(), profileName: "A", profileSnapshot: BrewProfile.presets[0],
                           beanName: "", doseG: 18, targetYieldG: 36, measuredYieldG: 36, durationS: 28,
                           peakPressure: 9.0, avgPressure: 7.2, peakFlow: 2.5, samples: [])
        var b = a
        b.measuredYieldG = 38; b.durationS = 31; b.peakPressure = 9.5; b.avgPressure = 6.8
        let d = ShotDeltaSummary.between(a, b)
        XCTAssertEqual(d.deltaYieldG, 2.0, accuracy: 0.001)
        XCTAssertEqual(d.deltaDurationS, 3.0, accuracy: 0.001)
        XCTAssertEqual(d.deltaPeakPressure, 0.5, accuracy: 0.001)
        XCTAssertEqual(d.deltaAvgPressure, -0.4, accuracy: 0.001)
    }
}
