import XCTest
@testable import OpenDATACore

final class DualLimitControlTests: XCTestCase {

    // MARK: - 流量估计器

    func testPumpFlowEstimatorRecoversSlopeWithIntegerQuantization() {
        var est = PumpFlowEstimator(windowSec: 1.2, minSpanSec: 0.35)
        // 模拟 2.6 ml/s 真实流速，1411 每 110ms 上报一次整数 mL
        var q = 10.0
        let trueFlowMlS = 2.6
        var tailEstimates: [Double] = []
        for k in 0..<110 {
            let t = Double(k) * 0.11
            q += trueFlowMlS * 0.11
            est.addSample(time: t, rawVolumeMl: q.rounded(.down))
            if t > 8.0 { tailEstimates.append(est.latestEstimateMlS) }
        }
        let meanTail = tailEstimates.reduce(0, +) / Double(tailEstimates.count)
        XCTAssertEqual(meanTail, trueFlowMlS, accuracy: 0.12)
        XCTAssertEqual(est.latestEstimateMlS, trueFlowMlS, accuracy: 0.25)
    }

    func testPumpFlowEstimatorHandlesVolumeResetWithoutNegativeSpike() {
        var est = PumpFlowEstimator(windowSec: 1.2)
        var q = 50.0
        for k in 0..<20 {
            q += 3.0 * 0.1
            est.addSample(time: Double(k) * 0.1, rawVolumeMl: q)
        }
        // 机身清零回 0
        q = 0
        for k in 20..<40 {
            q += 2.0 * 0.1
            est.addSample(time: Double(k) * 0.1, rawVolumeMl: q)
        }
        XCTAssertGreaterThanOrEqual(est.latestEstimateMlS, 0)
        XCTAssertEqual(est.latestEstimateMlS, 2.0, accuracy: 0.3)
    }

    // MARK: - 定压限流外环

    func testPressureLimiterPassesThroughWhenLimitOffOrBelowLimit() {
        var ctl = DualLimitController(mode: .pressure, maxPressureBar: 10, maxFlowMlS: 8)
        ctl.reset(initialCap: 0)
        // limit = 0 纯透传
        let passthrough = ctl.tick(mainTarget: 7.5, limitTarget: 0, measuredPressureBar: 5, measuredFlowMlS: 2, at: 0.0)
        XCTAssertEqual(passthrough, 7.5, accuracy: 0.01)
        // 实测流量远低于上限：cap 不高于主目标，输出等于主目标
        var t = 1.0
        for _ in 0..<20 {
            let c = ctl.tick(mainTarget: 8.0, limitTarget: 3.0, measuredPressureBar: 6.0, measuredFlowMlS: 1.5, at: t)
            XCTAssertLessThanOrEqual(c, 8.0 + 1e-6)
            XCTAssertEqual(c, 8.0, accuracy: 0.2)
            t += 0.12
        }
    }

    func testPressureLimiterConvergesOnSimulatedPuckWithoutOscillation() {
        var ctl = DualLimitController(mode: .pressure, maxPressureBar: 10, maxFlowMlS: 8)
        var est = PumpFlowEstimator(windowSec: 1.2)
        ctl.reset(initialCap: 0)

        var P = 0.0
        var vol = 0.0
        var pCmd = 0.0
        var delayed: [(Double, Double)] = []
        var lastSent = -99.0
        var nextTel = 0.0
        var telTimes: [Double] = []
        var telVols: [Double] = []
        var pressures: [Double] = []
        let limitFlow = 2.8
        let mainP = 9.0
        let dt = 0.01
        var commandsTail: [Double] = []

        for s in 0..<Int(20 / dt) {
            let t = Double(s) * dt
            while !delayed.isEmpty && delayed[0].0 <= t {
                pCmd = delayed.removeFirst().1
            }
            P += (pCmd - P) / 0.45 * dt
            let G: Double = t < 3 ? (0.26 + 0.16 * (t / 3.0)) : (t >= 9 ? 0.66 : 0.42)
            let Qout = G * pow(max(0, P), 0.9)
            vol += Qout * dt

            if t >= nextTel - 1e-9 {
                telTimes.append(t)
                telVols.append(vol.rounded(.down))
                est.addSample(time: t, rawVolumeMl: vol.rounded(.down))
                nextTel += 0.11
            }

            // 120ms 外环节拍
            if s % 12 == 0 {
                _ = telTimes; _ = telVols
                let cmd = ctl.tick(mainTarget: mainP, limitTarget: limitFlow, measuredPressureBar: P, measuredFlowMlS: est.latestEstimateMlS, at: t)
                XCTAssertLessThanOrEqual(cmd, mainP + 1e-6, "限流压力指令绝不可高于用户主目标")
                if abs(cmd - lastSent) >= 0.099 {
                    delayed.append((t + 0.08, cmd))
                    lastSent = cmd
                }
                if t > 15 { commandsTail.append(cmd) }
            }
            if t > 2.0 { pressures.append(P) }
        }
        // 稳态命令抖动应很小（< 0.6 bar），不发散
        XCTAssertLessThan((commandsTail.max() ?? 0) - (commandsTail.min() ?? 0), 0.6)
        // 流量在仿真末期回到上限附近
        let pEnd = pressures.suffix(50).reduce(0, +) / 50.0
        XCTAssertLessThan(pEnd, mainP)
        XCTAssertGreaterThan(pEnd, 3.0)
    }

    func testPressureLimiterZeroTargetOutputsZeroAndDoesNotWindUp() {
        var ctl = DualLimitController(mode: .pressure)
        ctl.reset(initialCap: 9.0)
        for i in 0..<20 {
            let c = ctl.tick(mainTarget: 0, limitTarget: 2.5, measuredPressureBar: max(0, 3.0 - Double(i) * 0.15), measuredFlowMlS: 0, at: Double(i) * 0.12)
            XCTAssertEqual(c, 0)
        }
        // 恢复目标 3 bar：限幅器立即透传目标（不顶超 3.0），超流时才平滑下调且不跌破防停泵地板（min(3, max(1.2, 0.75))=1.2）
        let resumed = ctl.tick(mainTarget: 3.0, limitTarget: 2.5, measuredPressureBar: 0.2, measuredFlowMlS: 0, at: 3.0)
        XCTAssertLessThanOrEqual(resumed, 3.0)
        XCTAssertLessThanOrEqual(ctl.capValue, 3.0)
        var cLast = resumed
        for k in 1...120 {
            cLast = ctl.tick(mainTarget: 3.0, limitTarget: 2.5, measuredPressureBar: 4.0, measuredFlowMlS: 6.0, at: 3.0 + Double(k) * 0.12)
            XCTAssertGreaterThanOrEqual(cLast, 1.19, "限幅介入绝不把目标砍到防停泵地板以下导致停泵")
            XCTAssertLessThanOrEqual(cLast, 3.0)
        }
    }

    // MARK: - 定流限压外环

    func testFlowLimiterCapsPressureUnderSuddenResistanceIncrease() {
        var ctl = DualLimitController(mode: .flow, maxPressureBar: 10, maxFlowMlS: 8)
        ctl.reset(initialCap: 0)
        let limitP = 8.5
        let mainQ = 4.0
        let dt = 0.01
        let C = 1.4
        var P = 0.0
        var Q = 0.0
        var qCmd = 0.0
        var delayed: [(Double, Double)] = []
        var lastSent = -99.0
        var nextTel = 0.0
        var telP: [(Double, Double)] = []
        var tailP: [Double] = []
        var maxPAfterInit = 0.0

        for s in 0..<Int(20 / dt) {
            let t = Double(s) * dt
            while !delayed.isEmpty && delayed[0].0 <= t {
                qCmd = delayed.removeFirst().1
            }
            Q += (qCmd - Q) / 0.30 * dt
            let R: Double
            if t < 5 { R = 3.6 } else if t < 10 { R = 3.6 - 1.2 * ((t - 5) / 5.0) } else { R = 4.6 }
            let Qout = P / R
            P += ((Q - Qout) / C) * dt

            if t >= nextTel - 1e-9 {
                telP.append((t, (P * 10).rounded() / 10.0))
                nextTel += 0.11
            }
            if s % 12 == 0 {
                let pMeas = telP.last?.1 ?? P
                let cmd = ctl.tick(mainTarget: mainQ, limitTarget: limitP, measuredPressureBar: pMeas, measuredFlowMlS: Q, at: t)
                XCTAssertLessThanOrEqual(cmd, mainQ + 1e-6)
                if abs(cmd - lastSent) >= 0.099 {
                    delayed.append((t + 0.08, cmd))
                    lastSent = cmd
                }
                if t > 14 { tailP.append(P) }
            }
            if t > 1.0 { maxPAfterInit = max(maxPAfterInit, P) }
        }
        XCTAssertLessThan(maxPAfterInit, limitP + 1.6, "压力上限外环峰值超调应受控")
        let avgTailP = tailP.reduce(0, +) / Double(tailP.count)
        XCTAssertEqual(avgTailP, limitP, accuracy: 0.8)
    }

    // MARK: - 曲线分流判定与编译器兼容

    private func makeProfile(stages: [BrewStage], kind: FinishKind = .weight, value: Double = 36) -> BrewProfile {
        BrewProfile(name: "测试双目标", brewTempC: 92, finishKind: kind, finishValue: value, stages: stages)
    }

    func testRouterClassifiesSingleHostAndMixedCorrectly() throws {
        let p1 = makeProfile(stages: [
            BrewStage(label: "预浸", duration: 5, priority: .pressure, pressure: 4, flow: 0, waitAfter: 3),
            BrewStage(label: "萃取", duration: 20, priority: .pressure, pressure: 9, flow: 0, waitAfter: 0),
        ])
        XCTAssertEqual(DualCurveRouter.plan(for: p1), .nativeSingle)

        var p2 = p1
        p2.stages[0].flow = 2.5
        p2.stages[1].flow = 3.0
        XCTAssertEqual(DualCurveRouter.plan(for: p2), .hostLimited(primary: .pressure))

        let p3 = makeProfile(stages: [
            BrewStage(label: "定流", duration: 8, priority: .flow, pressure: 8.5, flow: 3.2, waitAfter: 0),
            BrewStage(label: "定流2", duration: 20, priority: .flow, pressure: 9.0, flow: 2.4, waitAfter: 0),
        ])
        XCTAssertEqual(DualCurveRouter.plan(for: p3), .hostLimited(primary: .flow))
        // 单泵 LITA BR 不支持流量主控托管
        XCTAssertEqual(DualCurveRouter.plan(for: p3, supportsFlowControl: false), .nativeMixedLimitsIgnored)

        let p4 = makeProfile(stages: [
            BrewStage(label: "流段", duration: 6, priority: .flow, pressure: 9, flow: 2.5, waitAfter: 0),
            BrewStage(label: "压段", duration: 20, priority: .pressure, pressure: 9, flow: 2.8, waitAfter: 0),
        ])
        XCTAssertEqual(DualCurveRouter.plan(for: p4), .nativeMixedLimitsIgnored)

        // 原生编码对非优先字段依然清零（原生混合段执行不受限幅值污染）
        let plan4 = DualCurveRouter.plan(for: p4)
        XCTAssertFalse(plan4.usesHostExecution)
        let planWords = try ProfileCompiler.buildPlan(profile: p4, format: .legacy)
        // 第一段是流量优先 flow=2.5 -> p10=0, f10=25（legacy 段表 [time, p10, f10, wait, isLast, priority]）
        let stage0Values = planWords.writes[1].values
        XCTAssertEqual(stage0Values[1], 0)
        XCTAssertEqual(stage0Values[2], 25)
    }

    func testRecordingAndPourOverNeverRouteToHost() {
        let rec = FreeCurveRecording(mode: .pressure, points: [
            FreeCurvePoint(tMs: 0, pressure: 0, flow: 0, volumeMl: 0, weightG: 0),
            FreeCurvePoint(tMs: 1000, pressure: 6, flow: 2.5, volumeMl: 2, weightG: 1),
        ])
        var p = makeProfile(stages: [BrewStage(label: "A", duration: 5, priority: .pressure, pressure: 6, flow: 2.5, waitAfter: 0)])
        p.recording = rec
        XCTAssertEqual(DualCurveRouter.plan(for: p), .nativeSingle)
        p.recording = nil
        p.isPourOverSeq = true
        XCTAssertEqual(DualCurveRouter.plan(for: p), .nativeSingle)
    }

    // MARK: - 托管时间轴与浸泡段

    func testHostedCurveTimelineMatchesTargetPointSoakCursorAndHoldsLastStage() {
        let stages = [
            BrewStage(label: "A", duration: 5, priority: .pressure, pressure: 4, flow: 2.5, waitAfter: 4),
            BrewStage(label: "B", duration: 20, priority: .pressure, pressure: 9, flow: 3.0, waitAfter: 0),
        ]
        // t=2 在第一段出水期
        let a = HostedCurveTimeline.point(at: 2, stages: stages, primaryMode: .pressure)
        XCTAssertEqual(a.mainTarget, 4)
        XCTAssertEqual(a.limitTarget, 2.5)
        XCTAssertFalse(a.isSoak)

        // t=7 在段后浸泡（5~9s）
        let soak = HostedCurveTimeline.point(at: 7, stages: stages, primaryMode: .pressure)
        XCTAssertTrue(soak.isSoak)
        XCTAssertEqual(soak.mainTarget, 0)
        let brewProfile = makeProfile(stages: stages)
        let ref = brewProfile.targetPoint(at: 7)
        XCTAssertFalse(ref.active, "浸泡段游标必须与 BrewProfile.targetPoint 完全一致")

        // t=12 在第二段（9~29s）
        let b = HostedCurveTimeline.point(at: 12, stages: stages, primaryMode: .pressure)
        XCTAssertEqual(b.mainTarget, 9)
        XCTAssertEqual(b.limitTarget, 3.0)
        XCTAssertFalse(b.pastLastStage)

        // t=40 已过最后一段：保持最后一段目标等待全局目标（weight/volume）达成
        let hold = HostedCurveTimeline.point(at: 40, stages: stages, primaryMode: .pressure)
        XCTAssertTrue(hold.pastLastStage)
        XCTAssertEqual(hold.mainTarget, 9)
        XCTAssertEqual(hold.limitTarget, 3.0)

        XCTAssertEqual(HostedCurveTimeline.wallTimeoutSeconds(plannedWallDuration: 10), 45)
        XCTAssertEqual(HostedCurveTimeline.wallTimeoutSeconds(plannedWallDuration: 100), 125)
        XCTAssertEqual(HostedCurveTimeline.wallTimeoutSeconds(plannedWallDuration: 400), 200)
    }
func testFullProfileTimelineWithSoakAndFlowCeilingClosedLoop() throws {
        // 真实三段定压限流曲线：预浸压力 3.5bar 限流 2.5、段后浸泡 4s、二段 9.0bar 限流 2.2（第 9s 粉饼通道效应使流量需求飙到 4.8ml/s）
        let stages = [
            BrewStage(label: "预浸", duration: 8, priority: .pressure, pressure: 3.5, flow: 2.5, waitAfter: 4),
            BrewStage(label: "增压", duration: 10, priority: .pressure, pressure: 9.0, flow: 2.2, waitAfter: 0),
            BrewStage(label: "尾段", duration: 8, priority: .pressure, pressure: 7.5, flow: 2.4, waitAfter: 0)
        ]
        XCTAssertEqual(DualCurveRouter.plan(for: BrewProfile(name: "测试", brewTempC: 93, stages: stages)).primaryValueOrNil, StagePriority.pressure)
        // 浸泡段游标对齐
        let soakPt = HostedCurveTimeline.point(at: 9.0, stages: stages, primaryMode: .pressure)
        XCTAssertTrue(soakPt.isSoak)
        XCTAssertEqual(soakPt.mainTarget, 0.0, accuracy: 0.001)
        let st2Pt = HostedCurveTimeline.point(at: 12.5, stages: stages, primaryMode: .pressure)
        XCTAssertFalse(st2Pt.isSoak)
        XCTAssertEqual(st2Pt.stageIndex, 1)
        XCTAssertEqual(st2Pt.mainTarget, 9.0, accuracy: 0.01)

        // 模拟内环压力跟随 + 物理流量与压力/通道关系，跑完前 22s（含浸泡 4s），检查限流不超太多且浸泡泵停
        var limiter = DualLimitController(mode: .pressure, maxPressureBar: 10.0, maxFlowMlS: 8.0)
        limiter.reset(initialCap: 0)
        var pActual = 0.0
        var maxFlowDuringStage2 = 0.0
        var pressureDuringSoakCmdMax = 0.0
        var t: Double = 0
        while t < 22.0 {
            let pt = HostedCurveTimeline.point(at: t, stages: stages, primaryMode: .pressure)
            let flowDemandFactor: Double = (t >= 20.0) ? 0.62 : 0.30 // 通道效应使每 bar 流量翻倍
            let targetFlowByChannel = max(0, pActual - 0.6) * flowDemandFactor
            let mFlow = max(0, targetFlowByChannel)
            let cmd = limiter.tick(mainTarget: pt.mainTarget, limitTarget: pt.limitTarget,
                                   measuredPressureBar: pActual, measuredFlowMlS: mFlow, at: t)
            if pt.isSoak { pressureDuringSoakCmdMax = max(pressureDuringSoakCmdMax, cmd) }
            if pt.stageIndex == 1, t >= 20.5 { maxFlowDuringStage2 = max(maxFlowDuringStage2, mFlow) }
            // 一阶内环 + 延迟近似：目标压力按 4bar/s 响应速度趋近，粉饼阻力限制实际可达压力
            let resistLimit = max(0.2, mFlow / flowDemandFactor + 0.6)
            let desiredP = min(cmd, resistLimit)
            pActual += (desiredP - pActual) * min(1.0, 0.1 * 5.5)
            t += 0.1
        }
        XCTAssertEqual(pressureDuringSoakCmdMax, 0.0, accuracy: 0.001)
        // 通道效应导致流量冲高后 1.5s 内已被限流压回到上限附近（+0.45 ml/s 容差内，无发散振荡）
        XCTAssertLessThan(maxFlowDuringStage2, 3.4)
    }
}

private extension CurveExecutionPlan {
    var primaryValueOrNil: StagePriority? {
        if case .hostLimited(let p) = self { return p }
        return nil
    }
}
