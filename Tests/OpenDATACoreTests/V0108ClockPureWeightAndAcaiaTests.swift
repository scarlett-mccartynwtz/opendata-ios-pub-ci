import XCTest
import Foundation
@testable import OpenDATACore

final class V0108ClockPureWeightAndAcaiaTests: XCTestCase {

    // MARK: - 1. 统一萃取计时策略

    func testClockDoesNotResetOnBriefNonBrewPauseAndFreezesAtChartEnd() {
        // 会话已开始且 trackerActive：状态位短暂掉出 inBrewMode（forceFreshStart=false）绝不另起新会话
        XCTAssertFalse(BrewSessionClockPolicy.shouldStartNewSession(inBrewMode: true, trackerActive: true, forceFreshStart: false))
        XCTAssertTrue(BrewSessionClockPolicy.shouldStartNewSession(inBrewMode: true, trackerActive: false, forceFreshStart: false))
        XCTAssertTrue(BrewSessionClockPolicy.shouldStartNewSession(inBrewMode: true, trackerActive: true, forceFreshStart: true))
        XCTAssertFalse(BrewSessionClockPolicy.shouldStartNewSession(inBrewMode: false, trackerActive: false, forceFreshStart: true))

        // 过渡态不累计待机拍数；宽限未满 25 拍（5s）不归档，满 25 拍归档
        XCTAssertEqual(BrewSessionClockPolicy.nextNonBrewTicks(current: 12, isTransitioning: true), 0)
        XCTAssertEqual(BrewSessionClockPolicy.nextNonBrewTicks(current: 12, isTransitioning: false), 13)
        XCTAssertFalse(BrewSessionClockPolicy.shouldArchiveOnNonBrew(nonBrewTicks: 24, isTransitioning: false))
        XCTAssertTrue(BrewSessionClockPolicy.shouldArchiveOnNonBrew(nonBrewTicks: 25, isTransitioning: false))
        XCTAssertFalse(BrewSessionClockPolicy.shouldArchiveOnNonBrew(nonBrewTicks: 30, isTransitioning: true))

        // 图 1 场景复现：曲线最后点 41.7s，机身寄存器 shotTimeS 21s —— 停止后必须停在 41.7 绝不跳回 21
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let now = start.addingTimeInterval(42.1)
        let running = BrewSessionClockPolicy.displayElapsed(now: now, sessionStart: start, lastSampleTime: 41.7, isLive: true, fallback: 21)
        XCTAssertEqual(running, 42.1, accuracy: 0.001)
        let stopped = BrewSessionClockPolicy.displayElapsed(now: now, sessionStart: start, lastSampleTime: 41.7, isLive: false, fallback: 21)
        XCTAssertEqual(stopped, 41.7, accuracy: 0.001, "停止后计时必须冻结在曲线右端 lastSampleTime，而非回跳机身 shotTimeS")
        // 无样本且已结束时回退到 lastFinishedDuration
        let noSamples = BrewSessionClockPolicy.displayElapsed(now: now, sessionStart: nil, lastSampleTime: 0, isLive: false, fallback: 36.5)
        XCTAssertEqual(noSamples, 36.5, accuracy: 0.001)
    }

    // MARK: - 2. 纯液重模式（duration == 0 关闭时间上限）

    func testPureWeightZeroTimeNeverAdvancesByTimeAndStopsAtLastStageWeight() {
        let stages = [
            BrewStage(label: "一萃", duration: 0, priority: .flow, pressure: 0, flow: 4.0, waitAfter: 0, stageWeightG: 30),
            BrewStage(label: "二萃", duration: 0, priority: .flow, pressure: 0, flow: 2.5, waitAfter: 0, stageWeightG: 6)
        ]
        var s = StageWeightStepper(stages: stages, primaryMode: .flow, wallTimeoutS: 250)
        var netW = 0.0
        var wall = 0.0
        var advancedToTwoAtW: Double? = nil

        // 慢流速 0.3 g/s：30g 需要约 100 秒（远超任何名义时间预览估算，纯液重模式绝不能按时间跳段）
        for _ in 0..<1500 where advancedToTwoAtW == nil {
            wall += 0.1
            netW += 0.03
            let d = s.step(dt: 0.1, netWeightG: netW, scaleFresh: true, netPumpedMl: netW * 1.1,
                           finishKind: .weight, finishValue: 100, preDripG: 0, wallElapsedS: wall)
            if d.stageIndex == 0 {
                XCTAssertFalse(d.shouldStopBrew)
                XCTAssertEqual(d.mainTarget, 4.0, accuracy: 0.001)
                XCTAssertLessThan(netW, 30.6, "纯液重段超过 30g 也不允许继续停留第 1 段")
            }
            if d.advancedThisTick && d.stageIndex == 1 {
                advancedToTwoAtW = netW
                XCTAssertEqual(d.mainTarget, 2.5, accuracy: 0.001)
                XCTAssertEqual(d.stageYieldG, 0, accuracy: 0.001)
            }
        }
        XCTAssertNotNil(advancedToTwoAtW)
        XCTAssertGreaterThan(wall, 90, "第一段应当真实跑到约 100s/30g 才跳段，而不是按时间提前跳")
        XCTAssertEqual(advancedToTwoAtW ?? 0, 30.0, accuracy: 0.3)

        // 第二段再慢速出 6g 到约 36g 停机
        var stoppedTotal: Double? = nil
        for _ in 0..<1500 where stoppedTotal == nil {
            wall += 0.1
            netW += 0.02
            let d = s.step(dt: 0.1, netWeightG: netW, scaleFresh: true, netPumpedMl: netW * 1.1,
                           finishKind: .weight, finishValue: 100, preDripG: 0, wallElapsedS: wall)
            if !d.shouldStopBrew {
                XCTAssertEqual(d.stageIndex, 1)
                XCTAssertEqual(d.mainTarget, 2.5, accuracy: 0.001)
            } else {
                stoppedTotal = netW
            }
        }
        XCTAssertNotNil(stoppedTotal)
        XCTAssertEqual(stoppedTotal ?? 0, 36.0, accuracy: 0.3, "第二段必须净增 6g 才停，不因时间超了而提前停")
    }

    func testPureWeightScaleLossHoldsWithoutTimeAdvanceThenSafetyStopsAt15s() {
        let stages = [
            BrewStage(label: "纯液重1", duration: 0, priority: .pressure, pressure: 8, flow: 0, stageWeightG: 30),
            BrewStage(label: "纯液重2", duration: 0, priority: .pressure, pressure: 5, flow: 0, stageWeightG: 10)
        ]
        var s = StageWeightStepper(stages: stages, primaryMode: .pressure, wallTimeoutS: 150)
        var d = s.step(dt: 0.5, netWeightG: 2.0, scaleFresh: true, netPumpedMl: 5, finishKind: .weight, finishValue: 60, preDripG: 0, wallElapsedS: 0.5)
        XCTAssertFalse(d.shouldStopBrew)

        // 秤失联 14 秒（netPumpedMl 还在涨以模拟失水）：绝不跳段、不停泵，保持第 1 段目标
        var wall = 0.5
        for _ in 0..<28 {
            wall += 0.5
            d = s.step(dt: 0.5, netWeightG: 2.0, scaleFresh: false, netPumpedMl: 50, finishKind: .weight, finishValue: 60, preDripG: 0, wallElapsedS: wall)
            XCTAssertFalse(d.shouldStopBrew)
            XCTAssertEqual(d.stageIndex, 0)
            XCTAssertEqual(d.mainTarget, 8.0, accuracy: 0.001)
            XCTAssertTrue(d.statusNote.contains("不按时间跳段"))
        }
        // 超过 15 秒：触发安全停泵保护，且绝不跳到第 2 段
        for _ in 0..<4 {
            wall += 0.5
            d = s.step(dt: 0.5, netWeightG: 2.0, scaleFresh: false, netPumpedMl: 60, finishKind: .weight, finishValue: 60, preDripG: 0, wallElapsedS: wall)
            if d.shouldStopBrew {
                XCTAssertTrue(d.finished)
                XCTAssertEqual(d.stageIndex, 0)
                XCTAssertTrue(d.finishReason.contains("失联"))
                XCTAssertEqual(d.mainTarget, 0)
                return
            }
        }
        XCTFail("纯液重段秤失联满 15 秒必须安全停泵")
    }

    func testPureWeightBriefStaleRecoveryAndMixedTimeStage() {
        let stages = [
            BrewStage(label: "纯液重", duration: 0, priority: .pressure, pressure: 6, flow: 0, stageWeightG: 10),
            BrewStage(label: "纯时间", duration: 8, priority: .pressure, pressure: 4, flow: 0, stageWeightG: nil)
        ]
        XCTAssertTrue(BrewProfile(name: "混合", finishKind: .weight, finishValue: 50, stages: stages).requiresStageWeightStepper)
        var s = StageWeightStepper(stages: stages, primaryMode: .pressure, wallTimeoutS: 120)
        // 第 1 段纯液重：20 秒只出 5g（若误用时间上限早跳了），必须仍在第 1 段
        var d = s.step(dt: 0.5, netWeightG: 5, scaleFresh: true, netPumpedMl: 8, finishKind: .weight, finishValue: 50, preDripG: 0, wallElapsedS: 20)
        XCTAssertEqual(d.stageIndex, 0)
        // 短暂失联 5s 后恢复（未达 15s 安全线）
        for i in 1...10 {
            d = s.step(dt: 0.5, netWeightG: 5, scaleFresh: false, netPumpedMl: 8, finishKind: .weight, finishValue: 50, preDripG: 0, wallElapsedS: 20 + Double(i) * 0.5)
            XCTAssertFalse(d.shouldStopBrew)
            XCTAssertEqual(d.stageIndex, 0)
        }
        // 秤恢复出到 10.1g -> 立即切到第 2 段（8s 时间上限段）
        d = s.step(dt: 0.2, netWeightG: 10.1, scaleFresh: true, netPumpedMl: 14, finishKind: .weight, finishValue: 50, preDripG: 0, wallElapsedS: 26)
        XCTAssertTrue(d.advancedThisTick)
        XCTAssertEqual(d.stageIndex, 1)
        XCTAssertEqual(d.mainTarget, 4.0, accuracy: 0.001)
        // 第 2 段 duration=8 时间上限段：秤不再出液，满 8s 仍按时间完成停机
        var wall = 26.0
        var stoppedByTime = false
        for _ in 0..<100 where !stoppedByTime {
            wall += 0.2
            d = s.step(dt: 0.2, netWeightG: 10.1, scaleFresh: true, netPumpedMl: 14, finishKind: .weight, finishValue: 50, preDripG: 0, wallElapsedS: wall)
            if d.shouldStopBrew { stoppedByTime = true }
        }
        XCTAssertTrue(stoppedByTime, "显式保留 duration > 0 的时间限制段仍按时间上限收尾")
    }

    func testZeroTimeAndNoWeightUses45sSafetyFallback() {
        let stages = [BrewStage(label: "双零段", duration: 0, priority: .pressure, pressure: 7, flow: 0, stageWeightG: nil)]
        var s = StageWeightStepper(stages: stages, primaryMode: .pressure, wallTimeoutS: 120)
        // 1s、20s、40s 都不允许提前跳（杜绝旧代码 max(1, duration) 的 1s 必跳），只在 45s 安全上限收尾
        var wall = 0.0
        var stoppedAt: Double? = nil
        for _ in 0..<120 where stoppedAt == nil {
            wall += 0.5
            let d = s.step(dt: 0.5, netWeightG: 0, scaleFresh: false, netPumpedMl: 5,
                           finishKind: .weight, finishValue: 100, preDripG: 0, wallElapsedS: wall)
            if wall <= 40 { XCTAssertFalse(d.shouldStopBrew, "第 \(wall)s 不应提前停泵") }
            if d.shouldStopBrew { stoppedAt = wall }
        }
        XCTAssertNotNil(stoppedAt)
        XCTAssertEqual(stoppedAt ?? 0, 45.0, accuracy: 0.6)
    }

    func testZeroDurationValidationRouterAndTimelinePreview() {
        let profile = BrewProfile(name: "纯液重两段", brewTempC: 92, finishKind: .weight, finishValue: 36, stages: [
            BrewStage(label: "前段", duration: 0, priority: .pressure, pressure: 8.0, flow: 0, waitAfter: 0, stageWeightG: 30),
            BrewStage(label: "后段", duration: 0, priority: .pressure, pressure: 6.2, flow: 0, waitAfter: 0, stageWeightG: 6)
        ])
        XCTAssertTrue(profile.requiresStageWeightStepper)
        XCTAssertTrue(profile.stages.allSatisfy { $0.timelineDurationS >= 10 && $0.timelineDurationS <= 35 })
        XCTAssertGreaterThanOrEqual(profile.plannedWallDuration, 20)

        let issues = ProfileCompiler.validationErrors(profile, maxPressure: 12, maxFlow: 10)
        XCTAssertTrue(issues.isEmpty, "时间设 0 + 本段液重目标必须校验通过：\(issues)")

        let plan = DualCurveRouter.plan(for: profile, supportsFlowControl: true, supportsLiveFreeSession: true)
        guard case .hostLimited(let mode) = plan else {
            return XCTFail("纯液重曲线必须路由到 App 托管执行")
        }
        XCTAssertEqual(mode, .pressure)

        // duration < 0 仍非法
        let bad = BrewProfile(name: "负时长", finishKind: .weight, finishValue: 36, stages: [
            BrewStage(label: "负", duration: -1, priority: .pressure, pressure: 8, stageWeightG: 30)
        ])
        XCTAssertFalse(ProfileCompiler.validationErrors(bad, maxPressure: 12, maxFlow: 10).isEmpty)

        // 纯液重安全墙钟预算比老 max(45, planned+25) 更宽裕，不会按名义秒数提前掐停
        let wall = StageWeightStepper.recommendedWallTimeoutS(for: profile)
        XCTAssertGreaterThanOrEqual(wall, 120)
    }

    // MARK: - 3. Acaia 识别兜底、帧计数与非负流速

    func testAcaiaClassifier1820FallbackAndGrinderGuard() {
        XCTAssertEqual(DirectScaleClassifier.classify(name: "我的咖啡秤", serviceUUIDs: ["1820"], manufacturerData: nil), .acaia)
        XCTAssertEqual(DirectScaleClassifier.classify(name: "CustomScale", serviceUUIDs: ["00001820-0000-1000-8000-00805f9b34fb"], manufacturerData: nil), .acaia)
        XCTAssertEqual(DirectScaleClassifier.classify(name: "LUNAR-123456", serviceUUIDs: [], manufacturerData: nil), .acaia)
        XCTAssertEqual(DirectScaleClassifier.classify(name: "ACAIAS-P-9999", serviceUUIDs: [], manufacturerData: nil), .acaia)
        XCTAssertNil(DirectScaleClassifier.classify(name: "BOOKOO MT80 1A2B", serviceUUIDs: ["1820"], manufacturerData: nil))
        XCTAssertNil(DirectScaleClassifier.classify(name: "普通改名蓝牙设备", serviceUUIDs: ["49535343-FE7D-4AE5-8FA9-9FAFD205E455"], manufacturerData: nil), "ISSC 通用串口服务不单独作为 Acaia 识别依据，防误连")
    }

    func testAcaiaSessionValidFrameCounterAndNonNegativeFlow() {
        var session = AcaiaSessionCore(model: .pearlOrLunar, sendsHeartbeat: false)
        _ = session.start(nowMs: 0)
        XCTAssertEqual(session.receivedValidFrameCount, 0)

        let statusFrame = AcaiaScaleCodec.frame(type: 0x08, payload: [0x03, 0x5A, 0x02])
        let outs = session.receive(statusFrame, nowMs: 50)
        XCTAssertEqual(session.receivedValidFrameCount, 1)
        XCTAssertTrue(outs.contains(.battery(90)))

        // 坏校验和字节不计有效帧
        var bad = statusFrame
        bad[bad.count - 1] ^= 0xFF
        _ = session.receive(bad, nowMs: 100)
        XCTAssertEqual(session.receivedValidFrameCount, 1)

        var est = AcaiaFlowEstimator(windowSec: 0.8, minSpanSec: 0.2)
        var t = 0.0
        var w = 0.0
        for _ in 0..<10 {
            t += 0.1; w += 0.2
            _ = est.addSample(time: t, weightG: w)
        }
        XCTAssertGreaterThan(est.latestFlowMlS, 1.0)
        for _ in 0..<20 {
            t += 0.1; w -= 0.4
            let f = est.addSample(time: t, weightG: w)
            XCTAssertGreaterThanOrEqual(f, 0, "重量下降时 Acaia 估算流速不得输出负数")
        }
        XCTAssertGreaterThanOrEqual(est.latestFlowMlS, 0)
    }

    func testLargePureWeightPlannedDurationNotBlockedAndExecutionBadge() {
        // 6 段各 60g、流量主控 2 ml/s（名义每段 30s，估算总时长 180s；12 段估算 360s）不应被估算总时长上限拦截
        let stages = (0..<12).map { i in
            BrewStage(label: "液重段\(i+1)", duration: 0, priority: .flow, pressure: 0, flow: 2.0, waitAfter: 0, stageWeightG: 60)
        }
        let p = BrewProfile(name: "多段纯液重", finishKind: .weight, finishValue: 200, stages: stages)
        XCTAssertGreaterThan(p.plannedWallDuration, 180)
        let errs = ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: 10)
        XCTAssertTrue(errs.isEmpty, "纯液重估算总时长超 180s 不应拦截保存：\(errs)")

        let plan = DualCurveRouter.plan(for: p, supportsFlowControl: true, supportsLiveFreeSession: true)
        let badge = DualCurveRouter.executionBadge(plan, supportsLiveFreeSession: true, hasStageWeights: p.hasStageWeightLimits, hasZeroDurationStage: true)
        XCTAssertEqual(badge?.text, "App 托管 · 纯液重跳段")

        // 普通纯时间曲线不受影响
        let normal = BrewProfile(name: "普通计时", finishKind: .weight, finishValue: 36, stages: [
            BrewStage(label: "一", duration: 20, priority: .pressure, pressure: 8)
        ])
        XCTAssertFalse(normal.requiresStageWeightStepper)
        XCTAssertEqual(normal.stages[0].timelineDurationS, 20)
        XCTAssertNil(ProfileCompiler.validationErrors(normal).isEmpty ? nil : "unexpected")
    }
}
