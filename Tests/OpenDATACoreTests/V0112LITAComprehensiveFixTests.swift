import XCTest
@testable import OpenDATACore

/// v0.10.12 LITA 连接与使用全链路审计修复回归测试：
/// 覆盖脉冲宽度参数、同通道无 154 停止选择、泵活实据探针、新鲜遥测自停看门狗（防缓存时钟误清会话）、
/// 状态单帧优先顺序、固件型号识别、液重 1411 补偿保险丝、M 档兼容与 DATA-S 零回归。
final class V0112LITAComprehensiveFixTests: XCTestCase {

    private func makeWeightProfile(g: Double = 36) -> BrewProfile {
        BrewProfile(name: "LITA液重测试", brewTempC: 93, finishKind: .weight, finishValue: g,
                    stages: [BrewStage(label: "萃取", duration: 30, priority: .pressure, pressure: 8.5, flow: 0, waitAfter: 0)])
    }

    func testPulseHoldUsesOfficialWindowAndDataSUntouched() {
        XCTAssertEqual(LITAControlPolicy.litaFirstPulseHoldMs, 50)
        XCTAssertEqual(LITAControlPolicy.litaRetryPulseHoldMs, 85)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: nil), 50)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: 45), 45)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: 1000), 130)
        // DATA-S 硬边界：任何覆盖值都固定 100ms
        for ov in [nil, 0, 35, 45, 500] as [Int?] {
            XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: false, overrideMs: ov), 100)
        }
    }

    func testStopSelectorNeverUses154AndNeverCrossToggles() {
        let statuses: [MachineRunStatus] = [.idle, .profile, .manual, .freeVariable, .cleaning, .waterFlow, .unknown]
        for st in statuses {
            for ch in [150, 154, 157] {
                for live in [false, true] {
                    let c = LITAStopSelector.primaryStopCoil(status: st, lastChannel: ch, freeLive: live)
                    XCTAssertTrue(c == 150 || c == 157, "primaryStopCoil 返回非法线圈 \(c)（严禁 154）")
                }
            }
            for first in [150, 154, 157] {
                let f = LITAStopSelector.followUpStopCoil(firstCoil: first, afterStatus: st)
                XCTAssertTrue(f == 150 || f == 157, "followUpStopCoil 返回非法线圈 \(f)")
            }
            // 157 首发后任何状态都只允许 157 补停（绝不跨通道补 150 重开泵）
            XCTAssertEqual(LITAStopSelector.followUpStopCoil(firstCoil: 157, afterStatus: st), 157)
        }
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .profile, lastChannel: 157, freeLive: true), 157)
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .profile, lastChannel: 150, freeLive: false), 150)
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .manual, lastChannel: 154, freeLive: false), 150)
    }

    func testStopProbeUsesPumpEvidenceOverCoilBit() {
        // 线圈漏报 idle，但 1405/1411 还在走 → 泵仍在转，必须按同通道补停，绝不确认已停
        XCTAssertEqual(LITAStopProbe.evaluate(status: .idle, clockDelta: 0.2, volumeDelta: 0), .needPulseSameChannel)
        XCTAssertEqual(LITAStopProbe.evaluate(status: .idle, clockDelta: 0, volumeDelta: 2.0), .needPulseSameChannel)
        // 线圈仍报运行但 1405 与 1411 均不动 → 需再观察（绝不立刻补 toggle 重开泵）
        XCTAssertEqual(LITAStopProbe.evaluate(status: .profile, clockDelta: 0.0, volumeDelta: 0.0), .needMoreObservation)
        XCTAssertEqual(LITAStopProbe.evaluate(status: .manual, clockDelta: 0.05, volumeDelta: 0.4), .needMoreObservation)
        // 非运行状态且无推进 → 确认停止
        XCTAssertEqual(LITAStopProbe.evaluate(status: .idle, clockDelta: 0.0, volumeDelta: 0.0), .confirmedStopped)
        // 遥测拿不到时退回线圈保守判断
        XCTAssertEqual(LITAStopProbe.evaluate(status: .profile, clockDelta: nil, volumeDelta: nil), .needPulseSameChannel)
        XCTAssertEqual(LITAStopProbe.evaluate(status: .idle, clockDelta: nil, volumeDelta: nil), .confirmedStopped)
    }

    func testIdleWatchdogIgnoresStaleFastTicksAndConfirmsRealSelfStop() {
        var dog = LITAIdleWatchdog()
        // 旧 bug 场景：150ms 间隔连续读状态（不读新遥测），传入相同的旧缓存时钟 —— 旧代码第 2 拍就误清会话！
        XCTAssertFalse(dog.observe(nowWallS: 100.00, shotClockS: 12.0, volumeMl: 40.0))
        XCTAssertFalse(dog.observe(nowWallS: 100.15, shotClockS: 12.0, volumeMl: 40.0))
        XCTAssertFalse(dog.observe(nowWallS: 100.30, shotClockS: 12.0, volumeMl: 40.0))
        XCTAssertFalse(dog.observe(nowWallS: 100.44, shotClockS: 12.0, volumeMl: 40.0))

        // 间隔 ≥0.45s 后时钟恢复推进（证明刚才只是状态位抖动，泵一直在抽）→ 重新计数
        XCTAssertFalse(dog.observe(nowWallS: 100.60, shotClockS: 12.2, volumeMl: 40.5))
        XCTAssertFalse(dog.observe(nowWallS: 101.05, shotClockS: 12.6, volumeMl: 41.5))

        // 真正自停：连续 3 次间隔 ≥0.45s 的有效采样 1405 不走、1411 不涨 → 第 3 次确认自停（跨度 ≥0.9s）
        XCTAssertFalse(dog.observe(nowWallS: 102.00, shotClockS: 13.0, volumeMl: 45.0))
        XCTAssertFalse(dog.observe(nowWallS: 102.50, shotClockS: 13.0, volumeMl: 45.0))
        XCTAssertTrue(dog.observe(nowWallS: 103.00, shotClockS: 13.0, volumeMl: 45.0))

        // 仅水量还在流动（无压力回落段）也视为仍在运行
        dog.reset()
        _ = dog.observe(nowWallS: 200.0, shotClockS: 30.0, volumeMl: 80.0)
        _ = dog.observe(nowWallS: 200.5, shotClockS: 30.0, volumeMl: 80.0)
        XCTAssertFalse(dog.observe(nowWallS: 201.0, shotClockS: 30.0, volumeMl: 82.0))
        XCTAssertFalse(dog.observe(nowWallS: 201.5, shotClockS: 30.0, volumeMl: 82.0))
        XCTAssertTrue(dog.observe(nowWallS: 202.0, shotClockS: 30.0, volumeMl: 82.0))
    }

    func testStatusReadOrderAndFirmwareSignature() {
        XCTAssertEqual(LITAControlPolicy.statusReadModeOrder(preferred: 0), [0, 1, 2])
        XCTAssertEqual(LITAControlPolicy.statusReadModeOrder(preferred: 2), [2, 0, 1])
        XCTAssertEqual(LITAControlPolicy.statusReadModeOrder(preferred: 1), [1, 0, 2])
        XCTAssertEqual(LITAControlPolicy.statusReadModeOrder(preferred: 99), [0, 1, 2])

        // 机型只按广播名/用户选择判断，不再用固件号位数猜测（LITA 实测固件号可为五位数 22419，与 DATA-S 18706 同区间）
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "LITA_BA_001122334455"), .litaBA)
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "LITA_BR_AABBCCDDEEFF"), .litaBR)
        XCTAssertNil(WendougeeMachineModel.infer(explicitFrom: "LITA_AABBCCDDEEFF"))
        XCTAssertEqual(WendougeeMachineModel.suggested(peripheralID: "p1", name: "LITA_AABBCCDDEEFF").model, .litaBA)
        XCTAssertTrue(WendougeeMachineModel.suggested(peripheralID: "p1", name: "LITA_AABBCCDDEEFF").isUncertain)
        XCTAssertEqual(WendougeeMachineModel.suggested(peripheralID: "p1", name: "WDG_Data_AABBCC").model, .dataS)
        XCTAssertTrue(WendougeeMachineModel.suggested(peripheralID: "p1", name: "WDG_Data_AABBCC").isUncertain)
    }

    func testCurveWeightFuseCompensatesPuckAbsorptionAndKeepsMModeAndDATASIntact() throws {
        // 旧公式 36g 只给 41mL 泵水（粉饼吸水约 40mL，杯中仅出 ~10g 液就被机身切泵）
        XCTAssertEqual(LITAControlPolicy.equivalentVolumeMl(forWeightG: 36), 41)
        let fuseNoScale = LITAControlPolicy.curveWeightFuseMl(forWeightG: 36, scaleAssisted: false, doseG: 20)
        let fuseWithScale = LITAControlPolicy.curveWeightFuseMl(forWeightG: 36, scaleAssisted: true, doseG: 20)
        XCTAssertEqual(fuseNoScale, 76) // 36 + 2.0*20 = 76mL 泵端水（40mL 吸水 + 36g 出液）
        XCTAssertEqual(fuseWithScale, 92) // ceil((36 + 2.2*20)*1.15) = 92mL，且远小于杯中出液前就被切断的风险（有秤由 App 按 g 提前停）
        XCTAssertGreaterThan(fuseNoScale, LITAControlPolicy.equivalentVolumeMl(forWeightG: 36))

        // 曲线 buildPlan：LITA 无秤默认 litaScaleAssisted=false → 76mL 写入 values[4]，表头仍为水量模式 1 + reg87=2
        let p = makeWeightProfile(g: 36)
        let noScalePlan = try ProfileCompiler.buildPlan(profile: p, format: .legacy, isLita: true)
        XCTAssertEqual(noScalePlan.writes.first?.values, [1, 1, 1, 1, 76, 0, 0])
        XCTAssertEqual(noScalePlan.writes.last?.address, WDG.profileModeRegister)
        XCTAssertEqual(noScalePlan.writes.last?.values, [2])
        // Legacy 数据段写入与回读 1:1 同源；reg 87 按协议刻意不做 FC03 强回读校验（FC06 写回显已确认）
        for w in noScalePlan.writes where w.address != WDG.profileModeRegister {
            XCTAssertTrue(noScalePlan.readback.contains(where: { $0.address == w.address && $0.expected == w.values }), "数据写入块 \(w.address) 的回读校验值必须与写入值一致")
        }
        XCTAssertTrue(noScalePlan.readback.contains(where: { $0.address == noScalePlan.base && $0.expected == [1, 1, 1, 1, 76, 0, 0] }))

        // 有新鲜秤：保险丝加大到 92mL 让位给 App 按秤重提前停（35.6g 停），不再被 41mL 机身泵水抢先切泵
        let scalePlan = try ProfileCompiler.buildPlan(profile: p, format: .legacy, isLita: true, litaScaleAssisted: true, litaDoseG: 20)
        XCTAssertEqual(scalePlan.writes.first?.values[4], 92)
        // 无秤小杯量也不低于最小下限 40mL
        let tiny = LITAControlPolicy.curveWeightFuseMl(forWeightG: 10, scaleAssisted: false, doseG: 12)
        XCTAssertGreaterThanOrEqual(tiny, 40)

        // M 档（finishKind=.volume）泵水量保险丝夹紧在 110...240mL（v0.10.14 修复 24mL 预浸前秒杀），表头格式与启动方式不变
        let mp = LITAControlPolicy.manualPressureProfile(timeS: 15, pressureBar: 9.0, brewTempC: 93)
        let mpPlan = try ProfileCompiler.buildPlan(profile: mp, format: .legacy, isLita: true, litaScaleAssisted: true, litaDoseG: 20)
        XCTAssertEqual(mpPlan.writes[0].values[4], Int(mp.finishValue.rounded()))
        XCTAssertEqual(mpPlan.writes[0].values[0], 1)

        // DATA-S 原称重模式表头完全不变
        let dsPlan = try ProfileCompiler.buildPlan(profile: p, format: .legacy, isLita: false, litaScaleAssisted: true, litaDoseG: 20)
        XCTAssertEqual(dsPlan.writes.first?.values[0], 0)
        XCTAssertEqual(dsPlan.writes.first?.values[4], 0)
        XCTAssertEqual(dsPlan.writes.first?.values[5], 36)
    }

    func testDiscoveryDoesNotMislabelGenericWDGAsDataS() {
        XCTAssertEqual(WendougeeDiscovery.modelLabel("WDG_Data_004706"), "温豆季机型")
        XCTAssertEqual(WendougeeDiscovery.modelLabel("WDG_ABCDEF"), "温豆季机型")
        XCTAssertEqual(WendougeeDiscovery.modelLabel("Wendougee_7788"), "温豆季机型")
        // 明确含型号的广播名识别不变
        XCTAssertEqual(WendougeeDiscovery.modelLabel("LITA_BA_001122334455"), "LITA BA")
        XCTAssertEqual(WendougeeDiscovery.modelLabel("LITA_BR_001122334455"), "LITA BR")
        XCTAssertEqual(WendougeeDiscovery.modelLabel("Wendougee DATA-S"), "DATA-S")
        // 协议推断同样不猜通用 WDG 广播名（交回用户确认/固件核对）
        XCTAssertNil(WendougeeMachineModel.infer(explicitFrom: "WDG_Data_004706"))
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "LITA_BA_001122"), .litaBA)
    }
}
