import XCTest
@testable import OpenDATACore

/// v0.10.4 LITA 真机启动修复专项测试：短脉冲参数、1405 计时器走时判活、0 bar 自由手滑判活、
/// 二次受控补试门禁、65s 防 16 位溢出与回读容错策略；并严格断言 DATA-S 行为参数零变化。
final class V0104LITAStartupFixTests: XCTestCase {

    func testCoilHoldTimingLITAShortAndDATASUnchanged() {
        // DATA-S 无论外部传什么覆盖值，一律固定 100ms（红线：DATA-S 脉冲行为完全不变）
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: false, overrideMs: nil), 100)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: false, overrideMs: 0), 100)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: false, overrideMs: 35), 100)
        XCTAssertEqual(LITAControlPolicy.dataCoilHoldMs, 100)

        // LITA v0.10.13 恢复回执同步原子点动（ON 等 FC05 echo 后额外保持）：首发 0ms、二次 35ms、三次 70ms；override 夹紧 0...80ms
        XCTAssertEqual(LITAControlPolicy.litaFirstPulseHoldMs, 50)
        XCTAssertEqual(LITAControlPolicy.litaRetryPulseHoldMs, 85)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: nil), 50)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: 35), 35)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: -10), 0)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: 500), 130)
    }

    func testShotClockAdvancedRequiresFiniteIncrease() {
        XCTAssertFalse(LITAControlPolicy.shotClockAdvanced(elapsedNow: nil, baseElapsed: 12.0))
        XCTAssertFalse(LITAControlPolicy.shotClockAdvanced(elapsedNow: 12.5, baseElapsed: nil))
        XCTAssertFalse(LITAControlPolicy.shotClockAdvanced(elapsedNow: 12.0, baseElapsed: 12.0))
        XCTAssertFalse(LITAControlPolicy.shotClockAdvanced(elapsedNow: 11.0, baseElapsed: 12.0))
        XCTAssertFalse(LITAControlPolicy.shotClockAdvanced(elapsedNow: 12.1, baseElapsed: 12.0))
        XCTAssertTrue(LITAControlPolicy.shotClockAdvanced(elapsedNow: 12.2, baseElapsed: 12.0, minDelta: 0.15))
        XCTAssertFalse(LITAControlPolicy.shotClockAdvanced(elapsedNow: .nan, baseElapsed: 12.0))
    }

    func testLITAFreeRunConfirmedAtZeroBarViaCoilOrClock() {
        XCTAssertTrue(LITAControlPolicy.litaFreeRunConfirmed(
            status: .freeVariable, elapsedNow: 10.0, baseElapsed: 10.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0))
        XCTAssertTrue(LITAControlPolicy.litaFreeRunConfirmed(
            status: .profile, elapsedNow: 10.0, baseElapsed: 10.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0))
        // 线圈位缺失报 idle，但 1405 走时推进（0 bar 起步铁证）→ 确认！
        XCTAssertTrue(LITAControlPolicy.litaFreeRunConfirmed(
            status: .idle, elapsedNow: 10.3, baseElapsed: 10.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0))
        // 线圈位 idle、计时器冻结、压力 0、水量不变 → 确实未启动
        XCTAssertFalse(LITAControlPolicy.litaFreeRunConfirmed(
            status: .idle, elapsedNow: 10.0, baseElapsed: 10.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0))
        XCTAssertFalse(LITAControlPolicy.litaFreeRunConfirmed(
            status: .cleaning, elapsedNow: 10.5, baseElapsed: 10.0,
            pressureBar: 0.0, volumeMl: 5.0, baseVolumeMl: 0.0))
        XCTAssertFalse(LITAControlPolicy.litaFreeRunConfirmed(
            status: .waterFlow, elapsedNow: 10.5, baseElapsed: 10.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0))
    }

    func testLITAProfileRunConfirmedIncludesPreinfusionDwell() {
        XCTAssertTrue(LITAControlPolicy.litaProfileRunConfirmed(
            status: .profile, elapsedNow: 20.0, baseElapsed: 20.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0))
        XCTAssertTrue(LITAControlPolicy.litaProfileRunConfirmed(
            status: .idle, elapsedNow: 21.0, baseElapsed: 20.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0))
        XCTAssertFalse(LITAControlPolicy.litaProfileRunConfirmed(
            status: .idle, elapsedNow: 20.0, baseElapsed: 20.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0))
    }

    func testLITARetryOnlyWhenVerifiedStillIdle() {
        XCTAssertTrue(LITAControlPolicy.litaMachineConfirmedStillIdle(
            status: .idle, elapsedNow: 30.0, baseElapsed: 30.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0, errorCode: 0))

        XCTAssertFalse(LITAControlPolicy.litaMachineConfirmedStillIdle(
            status: .profile, elapsedNow: 30.0, baseElapsed: 30.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0, errorCode: 0))
        XCTAssertFalse(LITAControlPolicy.litaMachineConfirmedStillIdle(
            status: .freeVariable, elapsedNow: 30.0, baseElapsed: 30.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0, errorCode: 0))
        XCTAssertFalse(LITAControlPolicy.litaMachineConfirmedStillIdle(
            status: .idle, elapsedNow: 31.0, baseElapsed: 30.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0, errorCode: 0))
        // v0.10.15：0.4–4.0 bar 热膨胀待机残压允许补试；超过 4.0 bar 硬上限或 NaN 阻断
        XCTAssertTrue(LITAControlPolicy.litaMachineConfirmedStillIdle(
            status: .idle, elapsedNow: 30.0, baseElapsed: 30.0,
            pressureBar: 0.8, volumeMl: 0.0, baseVolumeMl: 0.0, errorCode: 0))
        XCTAssertTrue(LITAControlPolicy.litaMachineConfirmedStillIdle(
            status: .idle, elapsedNow: 30.0, baseElapsed: 30.0,
            pressureBar: 3.8, volumeMl: 0.0, baseVolumeMl: 0.0, errorCode: 0))
        XCTAssertFalse(LITAControlPolicy.litaMachineConfirmedStillIdle(
            status: .idle, elapsedNow: 30.0, baseElapsed: 30.0,
            pressureBar: 4.5, volumeMl: 0.0, baseVolumeMl: 0.0, errorCode: 0))
        XCTAssertFalse(LITAControlPolicy.litaMachineConfirmedStillIdle(
            status: .idle, elapsedNow: 30.0, baseElapsed: 30.0,
            pressureBar: Double.nan, volumeMl: 0.0, baseVolumeMl: 0.0, errorCode: 0))
        XCTAssertFalse(LITAControlPolicy.litaMachineConfirmedStillIdle(
            status: .idle, elapsedNow: 30.0, baseElapsed: 30.0,
            pressureBar: 0.0, volumeMl: 5.0, baseVolumeMl: 0.0, errorCode: 0))
        XCTAssertFalse(LITAControlPolicy.litaMachineConfirmedStillIdle(
            status: .idle, elapsedNow: 30.0, baseElapsed: 30.0,
            pressureBar: 0.0, volumeMl: 0.0, baseVolumeMl: 0.0, errorCode: 4))
    }

    func testLITAReadbackMismatchDoesNotBlockStartPolicy() {
        XCTAssertFalse(LITAControlPolicy.litaBlocksOnReadbackMismatch)
        XCTAssertEqual(LITAControlPolicy.litaMaxStageSeconds, 65)
        XCTAssertGreaterThan(LITAControlPolicy.litaFreeStartGraceSeconds, 0)
    }

    private func profileWithDurations(dur: Int, wait: Int) -> BrewProfile {
        let s1 = BrewStage(label: "s1", duration: dur, priority: .pressure, pressure: 8.0, flow: 0, waitAfter: wait)
        let s2 = BrewStage(label: "s2", duration: 10, priority: .pressure, pressure: 8.5, flow: 0, waitAfter: 0)
        return BrewProfile(name: "溢出测试", brewTempC: 93, finishKind: .volume, finishValue: 120, stages: [s1, s2])
    }

    func testLITAStage65sOverflowGuardWhileDATASAllows120s() throws {
        let longP = profileWithDurations(dur: 85, wait: 80) // 整杯 175s 在 5–180s 内，单段 85s > 65s 验证 DATA-S 不受 LITA 65s 限制
        let dsIssues = ProfileCompiler.validationErrors(longP, maxPressure: 12, maxFlow: ProfileCompiler.defaultMaxFlowMlS)
        XCTAssertTrue(dsIssues.isEmpty, "DATA-S 120s 上限不应被 LITA 65s 限制影响：\(dsIssues)")
        let dsPlan = try ProfileCompiler.buildPlan(profile: longP, format: .packed, isLita: false)
        XCTAssertEqual(dsPlan.format, .packed)
        XCTAssertEqual(longP.stages[0].duration, 85)

        let litaPlan = try ProfileCompiler.buildPlan(profile: longP, format: .packed, isLita: true)
        XCTAssertEqual(litaPlan.format, .legacy)
        XCTAssertEqual(ProfileCompiler.litaOverflowStageNumber(in: litaPlan), 1)

        let exact65 = profileWithDurations(dur: 65, wait: 65)
        let plan65 = try ProfileCompiler.buildPlan(profile: exact65, format: .packed, isLita: true)
        XCTAssertNil(ProfileCompiler.litaOverflowStageNumber(in: plan65))
        let overWait = profileWithDurations(dur: 10, wait: 66)
        let planOverWait = try ProfileCompiler.buildPlan(profile: overWait, format: .packed, isLita: true)
        XCTAssertEqual(ProfileCompiler.litaOverflowStageNumber(in: planOverWait), 1)
    }

    func testLITAHelpersClampStageDurationsTo65s() throws {
        let mp = LITAControlPolicy.manualPressureProfile(timeS: 110, pressureBar: 9.0, brewTempC: 93)
        XCTAssertEqual(mp.stages.first?.duration, 65)
        XCTAssertTrue(ProfileCompiler.validationErrors(mp, maxPressure: 12, maxFlow: ProfileCompiler.defaultMaxFlowMlS).isEmpty)
        let mpPlan = try ProfileCompiler.buildPlan(profile: mp, format: .packed, isLita: true)
        XCTAssertNil(ProfileCompiler.litaOverflowStageNumber(in: mpPlan))

        var pts: [FreeCurvePoint] = []
        for i in 0..<161 {
            let t = i * 1000
            let isPause = (i >= 50 && i < 70)
            pts.append(FreeCurvePoint(tMs: t, pressure: isPause ? 0.0 : 9.0, flow: isPause ? 0.0 : 4.0,
                                      volumeMl: Double(i) * 2, weightG: Double(i) * 2))
        }
        let stages = LITAControlPolicy.legacyStages(from: FreeCurveRecording(mode: .pressure, points: pts))
        XCTAssertFalse(stages.isEmpty)
        XCTAssertTrue(stages.allSatisfy { $0.duration >= 1 && $0.duration <= 65 && $0.waitAfter >= 0 && $0.waitAfter <= 65 })
    }

    func testLITABRSinglePumpPolicyStillBlocksFlow() {
        XCTAssertTrue(WendougeeMachineModel.litaBR.isSinglePump && WendougeeMachineModel.litaBR.isLita)
        XCTAssertFalse(WendougeeModelCapabilities(model: .litaBR, firmwareVersion: 220).supportsFlowControl)
        XCTAssertTrue(WendougeeModelCapabilities(model: .litaBA, firmwareVersion: 220).supportsFlowControl)
        XCTAssertTrue(WendougeeModelCapabilities(model: .dataS, firmwareVersion: 18706).supportsFlowControl)
        let visibleBR = SinglePumpVisibilityPolicy.visibleProfiles(BrewProfile.presets, supportsFlowControl: false)
        XCTAssertFalse(visibleBR.contains(where: { !SinglePumpVisibilityPolicy.isPressureOnlyProfile($0) }))
    }
}
