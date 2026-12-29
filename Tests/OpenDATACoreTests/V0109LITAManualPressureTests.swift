import XCTest
@testable import OpenDATACore

/// v0.10.9 LITA 手动定压「M 键启动有响应但不出水」根因修复专项测试：
/// 1) 不再走 154 裸动作，改走用户真机验证过出水的 2048 单段恒压 Legacy + reg87=2 + coil 150；
/// 2) 恒压曲线末段到期机身进 hold 不自停，必须 App 按机内 1405（墙钟兜底）到点主动停泵；
/// 3) 预浸低压走时不误伤，线圈状态位亮但无压力/无走时/无水量增长识别为假运行并保护性停泵；
/// 4) 机身已自行回待机绝不再发 toggle 脉冲（防误重新开泵），机身报警码优先停泵。
final class V0109LITAManualPressureTests: XCTestCase {

    func testManualPressureProfileEncodesExactLegacyStageForCoil150() throws {
        let p = LITAControlPolicy.manualPressureProfile(timeS: 12, pressureBar: 8.8, brewTempC: 93)
        XCTAssertFalse(p.requiresStageWeightStepper)
        XCTAssertEqual(DualCurveRouter.plan(for: p, supportsFlowControl: true, supportsLiveFreeSession: false), .nativeSingle)
        XCTAssertTrue(ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: ProfileCompiler.defaultMaxFlowMlS).isEmpty)

        let plan = try ProfileCompiler.buildPlan(profile: p, isBinding: false, format: .packed, isLita: true)
        XCTAssertEqual(plan.format, .legacy, "LITA 强制 Legacy 段表")
        XCTAssertEqual(plan.base, 2048, "coil 150 启动的是 2048 工作槽")
        XCTAssertNil(plan.commitCoil)
        XCTAssertNil(plan.bindExtraWrite)
        XCTAssertNil(ProfileCompiler.litaOverflowStageNumber(in: plan))

        XCTAssertEqual(plan.writes[0].address, 2048)
        XCTAssertEqual(plan.writes[0].values.count, 7)
        XCTAssertEqual(plan.writes[0].values[0], 1, "LITA 水量模式表头 header[0]=1")
        XCTAssertGreaterThan(plan.writes[0].values[4], 0, "水量兜底目标必须非零，否则机身 brewTargetIsZero 不触发 150")
        XCTAssertEqual(plan.writes[0].values[4], Int(p.finishValue.rounded()))
        XCTAssertEqual(plan.writes[0].values[5], 0)
        XCTAssertEqual(plan.writes[0].values[6], p.autoLink ? 1 : 0)

        XCTAssertEqual(plan.writes[1].address, 2056)
        XCTAssertEqual(plan.writes[1].values, [12, 88, 0, 0, 1, 0],
                       "压力优先单段：时长12s、压力88(bar×10)、流量0、浸泡0、末段标记1、压力优先0")

        let modeW = try XCTUnwrap(plan.writes.last)
        XCTAssertEqual(modeW.address, 87)
        XCTAssertEqual(modeW.values, [2])
        XCTAssertTrue(modeW.usesSingleFunction, "reg 87 必须 FC06 单写，与官方 01 06 00 57 一致")

        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .profile, lastChannel: 150, freeLive: false), WDG.coilProfileToggle,
                       "经 150 启动的定压会话停止时必须回选 150")
    }

    func testManualPressureProfileHonorsShortDurationsAndVolumeBackstopBounds() {
        for sec in [1.0, 2.0, 4.0, 30.0, 60.0] {
            let p = LITAControlPolicy.manualPressureProfile(timeS: sec, pressureBar: 9.0, brewTempC: 92)
            XCTAssertEqual(p.stages.count, 1)
            XCTAssertEqual(p.stages[0].duration, max(5, Int(sec.rounded())))
            XCTAssertEqual(p.stages[0].waitAfter, 0)
            XCTAssertEqual(p.stages[0].priority, .pressure)
            XCTAssertEqual(p.stages[0].flow, 0)
            XCTAssertTrue(p.finishValue >= 110 && p.finishValue <= 240, "水量保险丝夹在 110...240mL（过小会在升压/预浸前被机身误杀自停）：\(p.finishValue)")
            if sec <= 4 { XCTAssertGreaterThanOrEqual(p.finishValue, 110, "短定时保险丝不得过小（旧 24mL 导致 1405 0.1->0.2s 即停）") }
            XCTAssertTrue(ProfileCompiler.validationErrors(p).isEmpty, "\(sec)s 短定时也必须能过 uploadProfile 校验：\(ProfileCompiler.validationErrors(p))")
            XCTAssertNoThrow(try ProfileCompiler.buildPlan(profile: p, format: .packed, isLita: true))
        }
        let clamped = LITAControlPolicy.manualPressureProfile(timeS: 110, pressureBar: 15, brewTempC: 93)
        XCTAssertEqual(clamped.stages.first?.duration, 65)
        XCTAssertEqual(clamped.stages.first?.pressure ?? 0, 12.0, accuracy: 0.001)
    }

    func testManualTimerDoesNotFalseTriggerNoWaterDuringPreinfusionWithClockRunning() {
        var t = LITAManualTimerState()
        var elapsed = 10.0
        for step in 0...24 {
            let wall = Double(step) * 0.2
            elapsed = 10.0 + wall
            // 预浸压力仅 0.2 bar、水量未涨，但 1405 在走时 —— 绝不能误判为不出水！
            let a = t.tick(status: .profile, elapsedNow: elapsed, pressureBar: 0.2,
                           volumeMl: 0, baseVolumeMl: 0, errorCode: 0,
                           wallElapsedS: wall, targetSeconds: 10)
            XCTAssertEqual(a, .keepWaiting, "预浸机内钟在走时不可误判空跑（wall=\(wall)）")
        }
        // 升压后接近 10s 时机内钟到点停机
        for step in 25...49 {
            let wall = Double(step) * 0.2
            let a = t.tick(status: .profile, elapsedNow: 10.0 + wall, pressureBar: 8.8,
                           volumeMl: wall * 3, baseVolumeMl: 0, errorCode: 0,
                           wallElapsedS: wall, targetSeconds: 10)
            if wall < 9.9 {
                XCTAssertEqual(a, .keepWaiting)
            } else {
                XCTAssertEqual(a, .stopForTimeElapsed)
            }
        }
    }

    func testManualTimerDetectsStatusLitButNoWaterForBothProfileAndManualCoils() {
        for st in [MachineRunStatus.profile, MachineRunStatus.manual] {
            var t = LITAManualTimerState()
            XCTAssertEqual(t.tick(status: st, elapsedNow: 5.0, pressureBar: 0.0, volumeMl: 40, baseVolumeMl: 40,
                                  errorCode: 0, wallElapsedS: 1.0, targetSeconds: 15), .keepWaiting)
            XCTAssertEqual(t.tick(status: st, elapsedNow: 5.0, pressureBar: 0.1, volumeMl: 40, baseVolumeMl: 40,
                                  errorCode: 0, wallElapsedS: 3.8, targetSeconds: 15), .keepWaiting)
            XCTAssertEqual(t.tick(status: st, elapsedNow: 5.0, pressureBar: 0.0, volumeMl: 40, baseVolumeMl: 40,
                                  errorCode: 0, wallElapsedS: 4.1, targetSeconds: 15), .stopForNoWater,
                           "状态位 \(st) 亮但压力/1405/水量 4 秒全不动，必须判空跑停泵")
        }
    }

    func testManualTimerHandlesShotClockZeroResetCorrectly() {
        var t = LITAManualTimerState()
        // 上杯残留 41.7s，第一拍读到旧值
        XCTAssertEqual(t.tick(status: .profile, elapsedNow: 41.7, pressureBar: 0.1, volumeMl: 0, baseVolumeMl: 0,
                              errorCode: 0, wallElapsedS: 0.1, targetSeconds: 8), .keepWaiting)
        // 机身新杯清零：41.7 -> 0.2，起点必须重置，绝不能算出负增量或误触发
        XCTAssertEqual(t.tick(status: .profile, elapsedNow: 0.2, pressureBar: 0.1, volumeMl: 0, baseVolumeMl: 0,
                              errorCode: 0, wallElapsedS: 0.3, targetSeconds: 8), .keepWaiting)
        XCTAssertEqual(t.machineElapsedS, 0, accuracy: 0.001)

        for i in 1...45 {
            let delta = Double(i) * 0.2
            let wall = 0.3 + delta
            let a = t.tick(status: .profile, elapsedNow: 0.2 + delta, pressureBar: 0.2, volumeMl: 0, baseVolumeMl: 0,
                           errorCode: 0, wallElapsedS: wall, targetSeconds: 8)
            if wall < 8.0 {
                XCTAssertEqual(a, .keepWaiting)
            } else {
                XCTAssertEqual(a, .stopForTimeElapsed)
            }
            if i == 10 {
                XCTAssertEqual(t.machineElapsedS, 2.0, accuracy: 0.05, "归零后机内累计运行秒数应从新的起点正常累加")
            }
        }
    }

    func testManualTimerWallClockBackstopWhenShotClockFrozen() {
        var t = LITAManualTimerState()
        // 1405 冻结在 25.0s 不动，但压力已建到 8.6 bar（真实在泵水）→ 4s 宽限后不能误报空跑
        XCTAssertEqual(t.tick(status: .profile, elapsedNow: 25.0, pressureBar: 8.6, volumeMl: 10, baseVolumeMl: 0,
                              errorCode: 0, wallElapsedS: 4.5, targetSeconds: 5), .keepWaiting)
        // 但墙钟到达设定 5 秒时必须兜底停泵，绝不让泵无限转
        XCTAssertEqual(t.tick(status: .profile, elapsedNow: 25.0, pressureBar: 8.6, volumeMl: 12, baseVolumeMl: 0,
                              errorCode: 0, wallElapsedS: 5.05, targetSeconds: 5), .stopForTimeElapsed)
    }

    func testManualTimerFaultPriorityAndIdleNoPulseRule() {
        var t = LITAManualTimerState()
        XCTAssertEqual(t.tick(status: .profile, elapsedNow: 1.0, pressureBar: 0, volumeMl: 0, baseVolumeMl: 0,
                              errorCode: 1, wallElapsedS: 0.2, targetSeconds: 20), .stopForFault(1),
                       "缺水等报警优先报故障停泵（报警 1 机身本就禁止启动）")

        var t2 = LITAManualTimerState()
        _ = t2.tick(status: .profile, elapsedNow: 0.2, pressureBar: 9, volumeMl: 5, baseVolumeMl: 0,
                    errorCode: 0, wallElapsedS: 0.2, targetSeconds: 20)
        XCTAssertEqual(t2.tick(status: .idle, elapsedNow: 3.5, pressureBar: 0, volumeMl: 25, baseVolumeMl: 0,
                               errorCode: 0, wallElapsedS: 3.5, targetSeconds: 20), .endedByMachine,
                       "机身已自行回待机必须返回 endedByMachine，调用方不得发送 toggle 脉冲")
    }

    func testExistingPulsePoliciesRemainUnchangedForCurvesAndDataS() {
        XCTAssertEqual(LITAControlPolicy.litaFirstPulseHoldMs, 50)
        XCTAssertEqual(LITAControlPolicy.litaRetryPulseHoldMs, 85)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: false, overrideMs: 35), 100)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: LITAControlPolicy.litaRetryPulseHoldMs), 85)
    }
}
