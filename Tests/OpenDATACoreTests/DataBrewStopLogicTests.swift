import XCTest
@testable import OpenDATACore

final class DataBrewStopLogicTests: XCTestCase {

    func testInitialPlanMapsExactCoilsAndPriorities() {
        // profile 各子位（含拨杆 coil 183 = 0x02）统一走 150
        for b0 in [0x01, 0x02, 0x04, 0x08, 0x0F] {
            XCTAssertEqual(DataBrewStopLogic.initialPlan(status: .profile, b0: b0, b1: 0), .pulseProfile, "b0=\(b0)")
        }
        XCTAssertEqual(DataBrewStopLogic.pulseCoil(for: .pulseProfile), 150)
        // 纯 manual 位才走 154；profile+manual 同时亮优先 profile
        XCTAssertEqual(DataBrewStopLogic.initialPlan(status: .manual, b0: 0x10, b1: 0), .pulseManual)
        XCTAssertEqual(DataBrewStopLogic.pulseCoil(for: .pulseManual), 154)
        XCTAssertEqual(DataBrewStopLogic.initialPlan(status: .profile, b0: 0x12, b1: 0), .pulseProfile)
        // cleaning 走 155
        XCTAssertEqual(DataBrewStopLogic.initialPlan(status: .cleaning, b0: 0x20, b1: 0), .pulseCleaning)
        XCTAssertEqual(DataBrewStopLogic.pulseCoil(for: .pulseCleaning), 155)
        // 铁律：waterFlow(0x40) 绝不能映射到 155 清洁
        XCTAssertEqual(DataBrewStopLogic.initialPlan(status: .waterFlow, b0: 0x40, b1: 0), .waterFlowNoToggle)
        XCTAssertNil(DataBrewStopLogic.pulseCoil(for: .waterFlowNoToggle))
        // 自由会话优先：先写 1419 清零再按 157
        XCTAssertEqual(DataBrewStopLogic.initialPlan(status: .freeVariable, b0: 0x01, b1: 0x08), .zeroAndPulseFree)
        XCTAssertEqual(DataBrewStopLogic.pulseCoil(for: .zeroAndPulseFree), 157)
        // idle 绝不发任何 toggle
        XCTAssertEqual(DataBrewStopLogic.initialPlan(status: .idle, b0: 0x00, b1: 0x00), .idleNoop)
        XCTAssertNil(DataBrewStopLogic.pulseCoil(for: .idleNoop))
    }

    func testIsPushingWaterResistsResidualPressure() {
        // 8.9bar 残压但水量已停 → 未推水（HA 实测停泵后残压维持约 1 秒）
        XCTAssertFalse(DataBrewStopLogic.isPushingWater(pressureBar: 8.9, volumeDeltaMl: 0.0))
        // 真实萃取推水
        XCTAssertTrue(DataBrewStopLogic.isPushingWater(pressureBar: 9.0, volumeDeltaMl: 2.0))
        XCTAssertTrue(DataBrewStopLogic.isPushingWater(pressureBar: 8.5, volumeDeltaMl: 0.8))
        // 流量在走即便压力低也说明在出水
        XCTAssertTrue(DataBrewStopLogic.isPushingWater(pressureBar: 1.2, volumeDeltaMl: 2.0))
        // 水量缺失时保守高压阈值
        XCTAssertTrue(DataBrewStopLogic.isPushingWater(pressureBar: 8.5, volumeDeltaMl: nil))
        XCTAssertFalse(DataBrewStopLogic.isPushingWater(pressureBar: 1.0, volumeDeltaMl: nil))
        XCTAssertTrue(DataBrewStopLogic.isPushingWater(pressureBar: nil, volumeDeltaMl: nil))
    }

    func testObserverNormalProfileStopConfirmsIdleWithoutSecondToggle() {
        var obs = DataBrewStopObserver()
        XCTAssertEqual(obs.record(status: .profile, b0: 0x01, b1: 0, pressureBar: 9.0, volumeDeltaMl: 2.0), .observing)
        XCTAssertEqual(obs.record(status: .idle, b0: 0x00, b1: 0, pressureBar: 8.9, volumeDeltaMl: 1.0), .observing)
        XCTAssertEqual(obs.record(status: .idle, b0: 0x00, b1: 0, pressureBar: 8.9, volumeDeltaMl: 0.5), .confirmedIdle)
    }

    func testObserverPaddlePauseResidualProfileBitStopsOnPhysicalQuiescence() {
        // 核心用户场景：拨杆暂停后 b0=0x02 拨杆程序位仍亮，但物理出水已停
        var obs = DataBrewStopObserver()
        XCTAssertEqual(obs.record(status: .profile, b0: 0x02, b1: 0, pressureBar: 8.9, volumeDeltaMl: 1.2), .observing)
        XCTAssertEqual(obs.record(status: .profile, b0: 0x02, b1: 0, pressureBar: 4.2, volumeDeltaMl: 0.2), .observing)
        XCTAssertEqual(obs.record(status: .profile, b0: 0x02, b1: 0, pressureBar: 1.1, volumeDeltaMl: 0.0), .observing)
        XCTAssertEqual(obs.record(status: .profile, b0: 0x02, b1: 0, pressureBar: 0.4, volumeDeltaMl: 0.0), .physicallyStopped)
    }

    func testObserverResetsNoPushOnPressureAndFlowSpike() {
        var obs = DataBrewStopObserver()
        _ = obs.record(status: .profile, b0: 0x02, b1: 0, pressureBar: 1.0, volumeDeltaMl: 0.0)
        _ = obs.record(status: .profile, b0: 0x02, b1: 0, pressureBar: 0.8, volumeDeltaMl: 0.0)
        // 第 3 拍突然又推水，计数必须清零，绝不能误判停止
        XCTAssertEqual(obs.record(status: .profile, b0: 0x02, b1: 0, pressureBar: 9.0, volumeDeltaMl: 3.0), .observing)
        XCTAssertEqual(obs.noPushTicks, 0)
        // 持续正常萃取绝不误判停止
        for _ in 0..<10 {
            XCTAssertEqual(obs.record(status: .profile, b0: 0x01, b1: 0, pressureBar: 9.2, volumeDeltaMl: 2.4), .observing)
        }
    }

    func testStopStatusModesIncludeMode2AndPreferWorkingMode() {
        XCTAssertEqual(DataBrewStopLogic.statusReadModesForStop(preferred: 2), [2, 0, 1])
        XCTAssertEqual(DataBrewStopLogic.statusReadModesForStop(preferred: 1), [1, 0, 2])
        XCTAssertEqual(DataBrewStopLogic.statusReadModesForStop(preferred: 0), [0, 1, 2])
        XCTAssertEqual(DataBrewStopLogic.statusReadModesForStop(preferred: 99), [0, 1, 2])
    }

    func testPulseCooldownPreventsDoubleToggleRestart() {
        let t0 = Date()
        XCTAssertFalse(DataBrewStopLogic.shouldSkipDuplicatePulse(coil: 157, lastCoil: 0, lastPulseAt: nil, now: t0))
        // 1.8s 内同一停止通道重复触发必须跳过脉冲（防把刚停的机器点着重启）
        XCTAssertTrue(DataBrewStopLogic.shouldSkipDuplicatePulse(coil: 157, lastCoil: 157, lastPulseAt: t0, now: t0.addingTimeInterval(0.9)))
        XCTAssertTrue(DataBrewStopLogic.shouldSkipDuplicatePulse(coil: 157, lastCoil: 157, lastPulseAt: t0, now: t0.addingTimeInterval(1.79)))
        // 超过冷却窗口后允许新一轮核验
        XCTAssertFalse(DataBrewStopLogic.shouldSkipDuplicatePulse(coil: 157, lastCoil: 157, lastPulseAt: t0, now: t0.addingTimeInterval(2.0)))
        // 不同通道互不去重
        XCTAssertFalse(DataBrewStopLogic.shouldSkipDuplicatePulse(coil: 150, lastCoil: 157, lastPulseAt: t0, now: t0.addingTimeInterval(0.5)))
    }

    func testStopCoalescingCoversWholeStopBudget() {
        XCTAssertTrue(DataBrewStopLogic.shouldCoalesceActiveStop(activeAgeS: 0.0))
        XCTAssertTrue(DataBrewStopLogic.shouldCoalesceActiveStop(activeAgeS: 2.3))
        XCTAssertTrue(DataBrewStopLogic.shouldCoalesceActiveStop(activeAgeS: 5.49))
        XCTAssertFalse(DataBrewStopLogic.shouldCoalesceActiveStop(activeAgeS: 5.6))
        XCTAssertFalse(DataBrewStopLogic.shouldCoalesceActiveStop(activeAgeS: nil))
    }

    func testIdleCoilSnapshotWithActivePumpWaterIsDetected() {
        // 用户真机截图现场：10.5bar、3.6ml/s 下 200ms 水量增长 ~0.72mL，线圈却报 idle——必须识别为推水并回退 157
        XCTAssertTrue(DataBrewStopLogic.idleSnapshotConflictsWithPush(pressureBar: 10.5, volumeDeltaMl: 0.72))
        // 真停泵后残压 8.9bar 但水量不再增长——不算推水（不会向已停机器误发 toggle）
        XCTAssertFalse(DataBrewStopLogic.idleSnapshotConflictsWithPush(pressureBar: 8.9, volumeDeltaMl: 0.0))
        // 水量增量缺失时只有强推压（>=8.5bar）才保守判推水
        XCTAssertFalse(DataBrewStopLogic.idleSnapshotConflictsWithPush(pressureBar: 7.2, volumeDeltaMl: nil))
        XCTAssertTrue(DataBrewStopLogic.idleSnapshotConflictsWithPush(pressureBar: 10.5, volumeDeltaMl: nil))

        XCTAssertEqual(DataBrewStopLogic.pulseCoil(for: DataBrewStopLogic.resolveIdleNoopPhysicalFallback(pushingWater: true, recentChannelWasFree: true)), 157)
        XCTAssertEqual(DataBrewStopLogic.pulseCoil(for: DataBrewStopLogic.resolveIdleNoopPhysicalFallback(pushingWater: true, recentChannelWasFree: false, lastPumpCoil: 150)), 150)
        XCTAssertEqual(DataBrewStopLogic.pulseCoil(for: DataBrewStopLogic.resolveIdleNoopPhysicalFallback(pushingWater: true, recentChannelWasFree: false, lastPumpCoil: 154)), 154)
        XCTAssertNil(DataBrewStopLogic.pulseCoil(for: DataBrewStopLogic.resolveIdleNoopPhysicalFallback(pushingWater: false, recentChannelWasFree: true)))
    }
}
