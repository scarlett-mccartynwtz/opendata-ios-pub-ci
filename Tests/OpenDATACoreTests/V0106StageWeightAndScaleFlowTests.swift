import XCTest
@testable import OpenDATACore

final class V0106StageWeightAndScaleFlowTests: XCTestCase {

    // MARK: - Codable 向后兼容

    func testStageWeightCodableBackwardCompatible() throws {
        let oldJSON = #"{"id":"11111111-1111-1111-1111-111111111111","label":"预浸","duration":8,"priority":"pressure","pressure":3.0,"flow":0,"waitAfter":0}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(BrewStage.self, from: oldJSON)
        XCTAssertNil(decoded.stageWeightG)
        XCTAssertNil(decoded.effectiveStageWeightG)
        XCTAssertNil(decoded.stageWeightBadgeText)

        let st = BrewStage(label: "一萃", duration: 20, priority: .flow, pressure: 8.0, flow: 4.0, waitAfter: 0, stageWeightG: 30)
        XCTAssertEqual(st.effectiveStageWeightG, 30)
        let roundTrip = try JSONDecoder().decode(BrewStage.self, from: JSONEncoder().encode(st))
        XCTAssertEqual(roundTrip.stageWeightG, 30)

        let p = BrewProfile(name: "两段液重", finishKind: .weight, finishValue: 40,
                            stages: [st, BrewStage(label: "二萃", duration: 20, priority: .flow, flow: 2.5, stageWeightG: 6)])
        XCTAssertTrue(p.hasStageWeightLimits)

        // AI/JSON 导入路径
        let aiData = #"{"name":"AI两段","finishKind":"weight","finishValue":40,"stages":[{"label":"A","duration":20,"priority":"flow","flow":4,"stageWeightG":30},{"label":"B","duration":20,"priority":"flow","flow":2.5,"stageWeight":6}]}"#.data(using: .utf8)!
        let aiProfile = try ProfileShareCodec.decode(aiData)
        XCTAssertEqual(aiProfile.stages[0].effectiveStageWeightG, 30)
        XCTAssertEqual(aiProfile.stages[1].effectiveStageWeightG, 6)
        XCTAssertTrue(aiProfile.hasStageWeightLimits)
    }

    // MARK: - 用户核心例子：第一段 30g，第二段 6g

    func testUserTwoStageThirtyPlusSixGramScenario() {
        let stages = [
            BrewStage(label: "一萃", duration: 30, priority: .flow, pressure: 0, flow: 4.0, waitAfter: 0, stageWeightG: 30),
            BrewStage(label: "二萃", duration: 30, priority: .flow, pressure: 0, flow: 2.5, waitAfter: 0, stageWeightG: 6)
        ]
        // 整杯 finishValue 设 45g（高于 30+6=36g），验证“末段到本段液重即停泵”而非一直空等整杯目标
        var stepper = StageWeightStepper(stages: stages, primaryMode: .flow, wallTimeoutS: 120)

        // 真实出液速率约 2 ml/s
        var netW = 0.0
        var t = 0.0
        let dt = 0.1
        var sawStage1Before30 = false
        var transitionToStage2AtWeight: Double? = nil
        var stage2TargetVerified = false
        var stoppedTotalWeight: Double? = nil

        while t < 60 {
            t += dt
            netW += 2.0 * dt
            let d = stepper.step(dt: dt, netWeightG: netW, scaleFresh: true, netPumpedMl: netW * 1.2,
                                 finishKind: .weight, finishValue: 45, preDripG: 0, wallElapsedS: t)
            if d.stageIndex == 0 && !d.isSoak {
                XCTAssertEqual(d.mainTarget, 4.0, accuracy: 0.001, "第一段变流目标应为 4.0 ml/s")
                XCTAssertFalse(d.shouldStopBrew)
                if netW >= 20 { sawStage1Before30 = true }
                XCTAssertLessThan(netW, 31.0, "超过 30g 后不应还停留在第 1 段参数")
            }
            if d.advancedThisTick && d.stageIndex == 1 && transitionToStage2AtWeight == nil {
                transitionToStage2AtWeight = netW
                XCTAssertEqual(d.mainTarget, 2.5, accuracy: 0.001, "跳段当拍必须立即给出第二段流量目标")
                XCTAssertEqual(d.stageYieldG, 0, accuracy: 0.001, "新段起始液重基准必须清零重算")
                XCTAssertFalse(d.isSoak)
            }
            if d.stageIndex == 1 && !d.isSoak && !d.finished {
                stage2TargetVerified = true
                XCTAssertEqual(d.mainTarget, 2.5, accuracy: 0.001)
            }
            if d.shouldStopBrew {
                stoppedTotalWeight = netW
                XCTAssertTrue(d.finished)
                XCTAssertEqual(d.mainTarget, 0, "停机时输出目标必须为 0")
                XCTAssertTrue(d.finishReason.contains("末段"))
                break
            }
        }

        XCTAssertTrue(sawStage1Before30)
        XCTAssertNotNil(transitionToStage2AtWeight)
        XCTAssertEqual(transitionToStage2AtWeight ?? 0, 30.0, accuracy: 0.25, "第一段应在 30g 左右立即切第二段")
        XCTAssertTrue(stage2TargetVerified)
        XCTAssertNotNil(stoppedTotalWeight, "最后一段达到 6g（累计约 36g）后必须停机")
        XCTAssertEqual(stoppedTotalWeight ?? 0, 36.0, accuracy: 0.3, "第 2 段再出 6g 后整杯应在约 36g 停止")
    }

    // MARK: - 时间兜底、浸泡、全局目标优先与秤掉线保护

    func testTimeLimitFallbackWhenScaleWeightNotReached() {
        let stages = [
            BrewStage(label: "慢出", duration: 5, priority: .pressure, pressure: 6.0, flow: 0, stageWeightG: 30),
            BrewStage(label: "末段", duration: 4, priority: .pressure, pressure: 4.0, flow: 0, stageWeightG: 20)
        ]
        var s = StageWeightStepper(stages: stages, primaryMode: .pressure, wallTimeoutS: 60)
        var sawStage2 = false
        var stopped = false
        for i in 1...200 {
            let t = Double(i) * 0.1
            let d = s.step(dt: 0.1, netWeightG: 2.0, scaleFresh: true, netPumpedMl: t * 3,
                           finishKind: .weight, finishValue: 100, preDripG: 0, wallElapsedS: t)
            if d.stageIndex == 1 { sawStage2 = true }
            if d.shouldStopBrew { stopped = true; break }
        }
        XCTAssertTrue(sawStage2, "第一段液重没到 30g 但运行满 5s 必须按时间进入第二段")
        XCTAssertTrue(stopped, "末段液重没到且时间满 4s 也必须结束停机")
    }

    func testSoakAfterWeightReachedExcludesDripsFromNextStageBaseline() {
        let stages = [
            BrewStage(label: "预浸", duration: 15, priority: .pressure, pressure: 3, flow: 0, waitAfter: 4, stageWeightG: 10),
            BrewStage(label: "萃取", duration: 30, priority: .pressure, pressure: 9, flow: 0, waitAfter: 0, stageWeightG: 20)
        ]
        var s = StageWeightStepper(stages: stages, primaryMode: .pressure, wallTimeoutS: 120)

        // 第 1 段在第 3 秒提前达到 10g
        let r1 = s.step(dt: 3.0, netWeightG: 10.0, scaleFresh: true, netPumpedMl: 12,
                        finishKind: .weight, finishValue: 80, preDripG: 0, wallElapsedS: 3.0)
        XCTAssertTrue(r1.isSoak)
        XCTAssertEqual(r1.mainTarget, 0, accuracy: 0.001, "本段提前达液重进入浸泡时必须先归 0 停水")

        // 浸泡 4 秒期间滴漏又增重 1.5g（10 -> 11.5g）
        var soakedSteps = 0
        for i in 1...8 {
            let r = s.step(dt: 0.5, netWeightG: 10.0 + Double(i) * (1.5 / 8.0), scaleFresh: true, netPumpedMl: 12,
                           finishKind: .weight, finishValue: 80, preDripG: 0, wallElapsedS: 3.0 + Double(i) * 0.5)
            if r.isSoak {
                soakedSteps += 1
                XCTAssertEqual(r.mainTarget, 0, accuracy: 0.001)
            } else {
                XCTAssertEqual(r.stageIndex, 1)
                XCTAssertEqual(r.mainTarget, 9.0, accuracy: 0.001)
                break
            }
        }
        XCTAssertGreaterThan(soakedSteps, 0)

        // 浸泡结束后基准应为 11.5g：只涨 19.8g 不够 20g 不跳段，涨到 ≥20g 增量才完成末段
        let notYet = s.step(dt: 0.2, netWeightG: 11.5 + 19.8, scaleFresh: true, netPumpedMl: 40,
                            finishKind: .weight, finishValue: 80, preDripG: 0, wallElapsedS: 8.0)
        XCTAssertFalse(notYet.shouldStopBrew, "浸泡滴漏的 1.5g 不能计入下一段液重")
        let nowDone = s.step(dt: 0.2, netWeightG: 11.5 + 20.05, scaleFresh: true, netPumpedMl: 42,
                             finishKind: .weight, finishValue: 80, preDripG: 0, wallElapsedS: 8.2)
        XCTAssertTrue(nowDone.shouldStopBrew)
    }

    func testGlobalWeightGoalPreemptsStageAdvance() {
        let stages = [BrewStage(label: "一", duration: 30, priority: .flow, flow: 5, stageWeightG: 30)]
        var s = StageWeightStepper(stages: stages, primaryMode: .flow, wallTimeoutS: 120)
        let d = s.step(dt: 0.1, netWeightG: 35.2, scaleFresh: true, netPumpedMl: 45,
                       finishKind: .weight, finishValue: 36, preDripG: 1.0, wallElapsedS: 20)
        XCTAssertTrue(d.shouldStopBrew, "整杯目标 36g 扣 1g 预滴补偿=35g，达到 35.2g 应立即停泵")
        XCTAssertTrue(d.finishReason.contains("整杯目标液重"))
    }

    func testScaleNotFreshNeverTriggersWeightJump() {
        let stages = [
            BrewStage(label: "一", duration: 10, priority: .flow, flow: 4, stageWeightG: 5),
            BrewStage(label: "二", duration: 10, priority: .flow, flow: 2, stageWeightG: 5)
        ]
        var s = StageWeightStepper(stages: stages, primaryMode: .flow, wallTimeoutS: 120)
        for i in 1...20 {
            let d = s.step(dt: 0.2, netWeightG: 500.0, scaleFresh: false, netPumpedMl: 50,
                           finishKind: .volume, finishValue: 500, preDripG: 0, wallElapsedS: Double(i) * 0.2)
            XCTAssertEqual(d.stageIndex, 0, "秤不新鲜时即便传入重量很大也绝不能按液重跳段")
            XCTAssertFalse(d.isSoak)
            XCTAssertTrue(d.statusNote.contains("秤数据不新鲜"))
        }
    }

    func testValidationAndRouterForStageWeights() {
        let mixed = BrewProfile(name: "混排", finishKind: .weight, finishValue: 36, stages: [
            BrewStage(label: "一", duration: 10, priority: .flow, flow: 4, stageWeightG: 30),
            BrewStage(label: "二", duration: 10, priority: .pressure, pressure: 9, stageWeightG: 6)
        ])
        let errs = ProfileCompiler.validationErrors(mixed)
        XCTAssertTrue(errs.contains(where: { $0.contains("主控方向") }))
        if case .nativeMixedLimitsIgnored = DualCurveRouter.plan(for: mixed) {} else {
            XCTFail("混排主控方向不得进入单维度托管，避免错用非主控维度")
        }

        let flowStages = BrewProfile(name: "全变流液重", finishKind: .weight, finishValue: 36, stages: [
            BrewStage(label: "一", duration: 30, priority: .flow, flow: 4, stageWeightG: 30),
            BrewStage(label: "二", duration: 30, priority: .flow, flow: 2.5, stageWeightG: 6)
        ])
        XCTAssertTrue(ProfileCompiler.validationErrors(flowStages).isEmpty)
        if case .hostLimited(let p) = DualCurveRouter.plan(for: flowStages, supportsFlowControl: true, supportsLiveFreeSession: true) {
            XCTAssertEqual(p, .flow)
        } else {
            XCTFail("DATA-S 全流量 + 阶段液重必须走 App 托管跳段")
        }
        // LITA / 单泵不开放实时 1419 托管或变流时必须回落，不可强行 host
        if case .nativeMixedLimitsIgnored = DualCurveRouter.plan(for: flowStages, supportsFlowControl: true, supportsLiveFreeSession: false) {} else {
            XCTFail("LITA 未开放实时托管外环时不得强行 host")
        }
        if case .nativeMixedLimitsIgnored = DualCurveRouter.plan(for: flowStages, supportsFlowControl: false, supportsLiveFreeSession: true) {} else {
            XCTFail("单泵不支持流量主控时不得强行 flow 托管")
        }

        let badW = BrewProfile(name: "超界", finishKind: .weight, finishValue: 36, stages: [
            BrewStage(label: "一", duration: 10, priority: .pressure, pressure: 6, stageWeightG: 250)
        ])
        XCTAssertTrue(ProfileCompiler.validationErrors(badW).contains(where: { $0.contains("本段液重目标") }))
    }

    // MARK: - 秤流速参考与流速估算

    func testScaleWeightFlowEstimatorSlopeAndTareReset() {
        var est = ScaleWeightFlowEstimator(windowSeconds: 0.8)
        var t = 1000.0
        for _ in 0..<20 {
            t += 0.1
            est.addSample(time: t, weightG: (t - 1000.0) * 2.5) // 2.5 g/s
        }
        XCTAssertEqual(est.latestFlowMlS, 2.5, accuracy: 0.08)

        // 突然停水，重量保持在停水瞬间值不再涨 -> 斜率回落到接近 0
        let holdW = (t - 1000.0) * 2.5
        for _ in 0..<15 {
            t += 0.1
            est.addSample(time: t, weightG: holdW)
        }
        XCTAssertEqual(est.latestFlowMlS, 0, accuracy: 0.05)

        // 去皮大跳变 -> 不输出负尖峰
        t += 0.1
        est.addSample(time: t, weightG: 10)
        XCTAssertGreaterThanOrEqual(est.latestFlowMlS, 0)
    }

    func testScaleFlowReferencePolicy() {
        // 直连秤新鲜：用秤流速
        let r1 = ScaleFlowReference.resolve(directConnected: true, directFresh: true, directScaleFlowMlS: 2.8,
                                            bridgeScalePresent: false, bridgeTelemetryFresh: false, bridgeWeightRateG: 0,
                                            weightDerivedFlowMlS: 0, machinePumpFallbackFlowMlS: 7.5)
        XCTAssertTrue(r1.isScaleFlow)
        XCTAssertEqual(r1.flowMlS, 2.8, accuracy: 0.001)

        // 直连秤连着但数据过期：返回 0，绝不拿机器 7.5 冒充
        let r2 = ScaleFlowReference.resolve(directConnected: true, directFresh: false, directScaleFlowMlS: 2.8,
                                            bridgeScalePresent: false, bridgeTelemetryFresh: true, bridgeWeightRateG: 0,
                                            weightDerivedFlowMlS: 0, machinePumpFallbackFlowMlS: 7.5)
        XCTAssertEqual(r2.flowMlS, 0)

        // 桥接秤：用寄存器重量速率（秤流速）
        let r3 = ScaleFlowReference.resolve(directConnected: false, directFresh: false, directScaleFlowMlS: 0,
                                            bridgeScalePresent: true, bridgeTelemetryFresh: true, bridgeWeightRateG: 3.3,
                                            weightDerivedFlowMlS: 2.0, machinePumpFallbackFlowMlS: 8.0)
        XCTAssertTrue(r3.isScaleFlow)
        XCTAssertEqual(r3.flowMlS, 3.3, accuracy: 0.001)

        // 完全无秤：保留机器泵流量兜底供无秤用户画曲线
        let r4 = ScaleFlowReference.resolve(directConnected: false, directFresh: false, directScaleFlowMlS: 0,
                                            bridgeScalePresent: false, bridgeTelemetryFresh: true, bridgeWeightRateG: 0,
                                            weightDerivedFlowMlS: 0, machinePumpFallbackFlowMlS: 4.2)
        XCTAssertFalse(r4.isScaleFlow)
        XCTAssertEqual(r4.flowMlS, 4.2, accuracy: 0.001)
    }

    // MARK: - 机身停机工作台收尾策略（回归 freeSessionLocked 死锁与残压复活 bug）

    func testBrewSessionSyncStopsOnMachineIdleEvenWithFreeLock() {
        // 模拟手滑中机身自停：自由锁 sawRunningOrLocked 仍为 true，残压不参与参数，机身 runStatus 变 idle
        XCTAssertTrue(BrewSessionSyncPolicy.isLiveRunning(
            stopping: false, userStopRequested: false, stopUnconfirmed: false, finished: false,
            isStarting: false, isTransitioning: false, isBodyRunning: false,
            bodyIdleTicks: 0, sawRunningOrLocked: true, startupElapsedS: nil))
        XCTAssertTrue(BrewSessionSyncPolicy.isLiveRunning(
            stopping: false, userStopRequested: false, stopUnconfirmed: false, finished: false,
            isStarting: false, isTransitioning: false, isBodyRunning: false,
            bodyIdleTicks: 1, sawRunningOrLocked: true, startupElapsedS: nil))
        XCTAssertFalse(BrewSessionSyncPolicy.isLiveRunning(
            stopping: false, userStopRequested: false, stopUnconfirmed: false, finished: false,
            isStarting: false, isTransitioning: false, isBodyRunning: false,
            bodyIdleTicks: 2, sawRunningOrLocked: true, startupElapsedS: nil),
            "连续 2 拍机身 idle 后必须退出运行态，即使自由锁还没清")

        // App 切维度过渡期间即便机身短暂 idle 也必须保持运行态（不闪屏）
        XCTAssertTrue(BrewSessionSyncPolicy.isLiveRunning(
            stopping: false, userStopRequested: false, stopUnconfirmed: false, finished: false,
            isStarting: false, isTransitioning: true, isBodyRunning: false,
            bodyIdleTicks: 10, sawRunningOrLocked: true, startupElapsedS: nil))

        // 用户主动停萃：立即退出运行态
        XCTAssertFalse(BrewSessionSyncPolicy.isLiveRunning(
            stopping: true, userStopRequested: true, stopUnconfirmed: false, finished: false,
            isStarting: false, isTransitioning: true, isBodyRunning: true,
            bodyIdleTicks: 0, sawRunningOrLocked: true, startupElapsedS: nil))

        // 启动宽限 2.5s 内可短暂等待机身翻位，超时必须退出
        XCTAssertTrue(BrewSessionSyncPolicy.isLiveRunning(
            stopping: false, userStopRequested: false, stopUnconfirmed: false, finished: false,
            isStarting: false, isTransitioning: false, isBodyRunning: false,
            bodyIdleTicks: 0, sawRunningOrLocked: false, startupElapsedS: 1.2))
        XCTAssertFalse(BrewSessionSyncPolicy.isLiveRunning(
            stopping: false, userStopRequested: false, stopUnconfirmed: false, finished: false,
            isStarting: false, isTransitioning: false, isBodyRunning: false,
            bodyIdleTicks: 0, sawRunningOrLocked: false, startupElapsedS: 3.0))

        // cleaning/waterFlow 不算萃取运行中
        XCTAssertFalse(BrewSessionSyncPolicy.isBodyRunning(runStatus: .cleaning, isHostCurveActive: false))
        XCTAssertFalse(BrewSessionSyncPolicy.isBodyRunning(runStatus: .waterFlow, isHostCurveActive: false))
        XCTAssertTrue(BrewSessionSyncPolicy.isBodyRunning(runStatus: .freeVariable, isHostCurveActive: false))
    }
}


final class V0106ResidualPressureTests: XCTestCase {
    private func goodSnapshot(pressureBar: Double) -> SafetySnapshot {
        SafetySnapshot(isConnected: true, isReady: true, status: .idle, errorCode: 0,
                       brewTempC: 93.0, targetBrewTempC: 93, brewBoilerEnabled: true, pressureBar: pressureBar,
                       telemetryAgeS: 0.2, hasFreshScale: true, scaleAgeS: 0.3, scaleWeightG: 0.0,
                       profileUploaded: true, readbackVerified: true)
    }

    func testIdleThermalResidualPressure18BarNeverTriggersRunningOrBlocksStart() {
        // 1. 残压 1.8 bar 但机身 idle：不算正在萃取（工作台/HomeView 绝不因此自动跳进萃取运行卡）
        XCTAssertFalse(BrewSessionSyncPolicy.isBodyRunning(runStatus: .idle, isHostCurveActive: false))
        XCTAssertFalse(BrewSessionSyncPolicy.isLiveRunning(
            stopping: false, userStopRequested: false, stopUnconfirmed: false, finished: false,
            isStarting: false, isTransitioning: false, isBodyRunning: false,
            bodyIdleTicks: 2, sawRunningOrLocked: true, startupElapsedS: nil))

        // 2. 手滑启动门禁：1.8 bar 热膨胀残压直接放行，不再弹「机身残压偏高请稍候泄压」
        let b18 = FreehandLiveLogic.startBlockerReason(
            isConnected: true, isMockMode: false, isReady: true, status: .idle, effectiveErrorCode: 0,
            brewBoilerEnabled: true, pressureBar: 1.8, autoStopEnabled: false, hasFreshScale: false)
        XCTAssertNil(b18)
        XCTAssertNil(FreehandLiveLogic.startBlockerReason(
            isConnected: true, isMockMode: false, isReady: true, status: .idle, effectiveErrorCode: 0,
            brewBoilerEnabled: true, pressureBar: 3.8, autoStopEnabled: false, hasFreshScale: false))

        // 3. 曲线启动门禁 pressureZero：1.8 bar 同样放行
        let checks = SafetyGate.evaluate(snapshot: goodSnapshot(pressureBar: 1.8), profile: BrewProfile.presets[0], autonomy: .l2SemiAuto)
        XCTAssertEqual(checks.first(where: { $0.id == "pressureZero" })?.passed, true)
        XCTAssertTrue(SafetyGate.canStart(checks))
    }

    func testAbnormalStaticOverpressureAbove4BarStillBlocksForSafety() {
        XCTAssertNotNil(BrewSafetyPolicy.residualPressureBlocker(pressureBar: 4.1, isMockMode: false))
        XCTAssertNil(BrewSafetyPolicy.residualPressureBlocker(pressureBar: 4.1, isMockMode: true))
        XCTAssertNil(BrewSafetyPolicy.residualPressureBlocker(pressureBar: 1.8, isMockMode: false))

        let fBlock = FreehandLiveLogic.startBlockerReason(
            isConnected: true, isMockMode: false, isReady: true, status: .idle, effectiveErrorCode: 0,
            brewBoilerEnabled: true, pressureBar: 5.2, autoStopEnabled: false, hasFreshScale: true)
        XCTAssertNotNil(fBlock)

        let checks = SafetyGate.evaluate(snapshot: goodSnapshot(pressureBar: 5.2), profile: BrewProfile.presets[0], autonomy: .l2SemiAuto)
        XCTAssertEqual(checks.first(where: { $0.id == "pressureZero" })?.passed, false)
        XCTAssertFalse(SafetyGate.canStart(checks))
    }

    func testStageWeightStepperScrubbingEndToEndMatchesUser30Plus6Example() {
        // 用户原话示例：第 1 段 30g 后切第 2 段，第 2 段再出 6g 到总量 36g 停泵
        var stages = [
            BrewStage(label: "第一段", duration: 40, priority: .flow, pressure: 0, flow: 4.0, waitAfter: 0, stageWeightG: 30),
            BrewStage(label: "第二段", duration: 40, priority: .flow, pressure: 0, flow: 2.5, waitAfter: 0, stageWeightG: 6)
        ]
        var p = BrewProfile(name: "30+6示例", brewTempC: 93, finishKind: .weight, finishValue: 45, stages: stages)
        XCTAssertTrue(p.hasStageWeightLimits)
        XCTAssertEqual(ProfileCompiler.validationErrors(p), [])
        var st = StageWeightStepper(stages: stages, primaryMode: .flow, wallTimeoutS: 100)

        // 模拟实际出液：前段 4ml/s 出液到秤显示 30g（真实秤有滞后，此处按稳定 3.5g/s 秤增量模拟到 30g）
        var w = 0.0
        var d = st.step(dt: 0.1, netWeightG: w, scaleFresh: true, netPumpedMl: 0, finishKind: .weight, finishValue: 45, preDripG: 0, wallElapsedS: 1)
        XCTAssertEqual(d.stageIndex, 0)
        XCTAssertEqual(d.mainTarget, 4.0, accuracy: 0.001)

        var reachedSecondAt: Double? = nil
        var t = 0.0
        for _ in 0..<1200 {
            t += 0.1
            // 秤端净增速率模拟：第一段快、第二段慢（体现切到低流量段后出液变慢）
            let rate = st.stageIndex == 0 ? 3.2 : 1.8
            w += rate * 0.1
            d = st.step(dt: 0.1, netWeightG: w, scaleFresh: true, netPumpedMl: w * 1.1, finishKind: .weight, finishValue: 45, preDripG: 0, wallElapsedS: t)
            if d.stageIndex == 1 && reachedSecondAt == nil {
                reachedSecondAt = w
                // 当拍立即下发第 2 段参数 2.5 ml/s，不多等一拍
                XCTAssertEqual(d.mainTarget, 2.5, accuracy: 0.001)
                XCTAssertFalse(d.shouldStopBrew)
            }
            if d.shouldStopBrew { break }
        }
        XCTAssertTrue(d.shouldStopBrew && d.finished)
        let wAtSwitch = try! XCTUnwrap(reachedSecondAt)
        XCTAssertEqual(wAtSwitch, 30.0, accuracy: 1.0, "第 1 段应在秤净重约 30g 时跳段")
        XCTAssertEqual(w, 36.0, accuracy: 1.2, "第 2 段再出约 6g 到 36g 即完成停泵，而不是等整杯 45g")
        _ = stages
    }
}
