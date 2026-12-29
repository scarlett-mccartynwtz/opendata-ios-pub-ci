import XCTest
@testable import OpenDATACore

final class V0101LITAProtocolTests: XCTestCase {
    private func sampleWeightProfile() -> BrewProfile {
        BrewProfile(name: "称重变压测试", brewTempC: 93, finishKind: .weight, finishValue: 36,
                    stages: [
                        BrewStage(label: "预浸", duration: 5, priority: .pressure, pressure: 3.0, flow: 0, waitAfter: 0),
                        BrewStage(label: "变压", duration: 25, priority: .pressure, pressure: 9.0, flow: 4.5, waitAfter: 0)
                    ])
    }

    private func sampleVolumeProfile() -> BrewProfile {
        BrewProfile(name: "水量变压测试", brewTempC: 92, finishKind: .volume, finishValue: 60,
                    stages: [
                        BrewStage(label: "低压", duration: 6, priority: .flow, pressure: 4.0, flow: 2.5, waitAfter: 0),
                        BrewStage(label: "高压", duration: 22, priority: .pressure, pressure: 8.5, flow: 0, waitAfter: 0)
                    ])
    }

    func testLITAModeWordUsesVerifiedVolumeModeForSafetyWhileDataSStaysUnchanged() throws {
        // LITA 原生 1412/1415 克重计数恒 0：统一按官方 HCI 验证过的水量模式 header[0]=1 + reg87=2 下发，
        // 液重目标折算安全等效水量 mL 由机身 1411 停机；DATA-S 重量目标仍走原语义。
        let w = try ProfileCompiler.buildPlan(profile: sampleWeightProfile(), format: .legacy, isLita: true)
        let v = try ProfileCompiler.buildPlan(profile: sampleVolumeProfile(), format: .legacy, isLita: true)
        XCTAssertEqual(w.format, .legacy)
        XCTAssertEqual(w.writes.last?.address, WDG.profileModeRegister)
        XCTAssertEqual(w.writes.last?.values, [2])
        XCTAssertEqual(v.writes.last?.values, [2])
        XCTAssertEqual(w.writes[1].address, 2056)
        XCTAssertEqual(w.writes[2].address, 2065)
        XCTAssertEqual(w.writes[0].values[0], 1, "LITA 表头统一水量模式（callswitch=1）")
        XCTAssertEqual(w.writes[0].values[4], Int(LITAControlPolicy.curveWeightFuseMl(forWeightG: 36, scaleAssisted: false).rounded()))
        XCTAssertEqual(w.writes[0].values[5], 0, "LITA 不再写机身不会递减的称重目标字")

        let dsW = try ProfileCompiler.buildPlan(profile: sampleWeightProfile(), format: .legacy, isLita: false)
        XCTAssertEqual(dsW.writes.last?.values, [2])
        XCTAssertEqual(dsW.writes[0].values[0], 0, "DATA-S 原称重模式表头完全不变")
        XCTAssertEqual(dsW.writes[0].values[4], 0)
        XCTAssertEqual(dsW.writes[0].values[5], 36)
    }

    func testLITAForcesLegacyAndSkipsCommitPulseOnRecordingPlan() throws {
        var pts: [FreeCurvePoint] = []
        for i in 0..<20 {
            pts.append(FreeCurvePoint(tMs: i * 500, pressure: 3.0 + Double(i) * 0.2, flow: 3.0, volumeMl: Double(i) * 2, weightG: Double(i) * 1.5))
        }
        let rec = FreeCurveRecording(mode: .pressure, points: pts)
        let built = FreeCurveLosslessBuilder.build(recording: rec, brewTempC: 93, name: "无损轨迹", finishKind: .weight, finishValue: 36)
        XCTAssertNotNil(built)
        guard let p = built else { return }

        let litaPlan = try ProfileCompiler.buildPlan(profile: p, format: .packed, isLita: true)
        XCTAssertEqual(litaPlan.format, .legacy)
        XCTAssertFalse(litaPlan.usesRecordingTable, "LITA 录制轨迹转换为机身原生 Legacy 段表执行，不写未证实的 GeeFlow bank 表")
        XCTAssertNil(litaPlan.commitCoil, "LITA 不发 DATA-S 的提交线圈脉冲 158")
        let reg87 = litaPlan.writes.filter { $0.address == WDG.profileModeRegister }
        XCTAssertEqual(reg87.last?.values, [2], "LITA 统一 Legacy 流量变压模式字 2（含折算水量目标的液重曲线）")
        XCTAssertFalse(litaPlan.writes.contains(where: { $0.address == 356 || ($0.address >= 760 && $0.address < 1600) }))

        let dsPlan = try ProfileCompiler.buildPlan(profile: p, format: .packed, isLita: false)
        XCTAssertEqual(dsPlan.commitCoil, WDG.coilProfileCommitWorking)
    }

    func testMultiShapeCoilReadsDecodeIdenticalRunStatus() throws {
        let cases: [(Int, Int, MachineRunStatus)] = [
            (1, 0, .profile), (0x10, 0, .manual), (0, 0x08, .freeVariable), (0, 0, .idle), (0x40, 0, .waterFlow)
        ]
        for (b0, b1, expected) in cases {
            let f24 = ModbusCodec.appendCRC([1, 0x01, 3, UInt8(b0), UInt8(b1), 0])
            let f16 = ModbusCodec.appendCRC([1, 0x01, 2, UInt8(b0), UInt8(b1)])
            XCTAssertEqual(try ModbusCodec.parseRunStatus(f24), expected)
            let b16 = try ModbusCodec.coilBytes(f16)
            XCTAssertEqual(ModbusCodec.parseRunStatusBytes(b0: Int(b16[0]), b1: Int(b16[1])), expected)

            let f7 = ModbusCodec.appendCRC([1, 0x01, 1, UInt8(b0)])
            let coil193Byte = (b1 & 0x08 != 0) ? 1 : 0
            let f193 = ModbusCodec.appendCRC([1, 0x01, 1, UInt8(coil193Byte)])
            let c7 = try ModbusCodec.coilBytes(f7)
            let c193 = try ModbusCodec.coilBytes(f193)
            let mergedB1 = (Int(c193[0]) & 0x01) << 3
            XCTAssertEqual(ModbusCodec.parseRunStatusBytes(b0: Int(c7[0]), b1: mergedB1), expected)
        }
    }

    func testLITADoesNotRouteToHostLimitLoopAndBlocksLiveSessionPolicy() {
        var p = sampleWeightProfile()
        p.stages[1].flow = 4.5
        let dsPlan = DualCurveRouter.plan(for: p, supportsFlowControl: true, supportsLiveFreeSession: true)
        XCTAssertEqual(dsPlan, .hostLimited(primary: .pressure))
        let litaPlan = DualCurveRouter.plan(for: p, supportsFlowControl: true, supportsLiveFreeSession: false)
        XCTAssertEqual(litaPlan, .nativeMixedLimitsIgnored)
        XCTAssertFalse(litaPlan.usesHostExecution)
        XCTAssertNil(DualCurveRouter.executionBadge(litaPlan, supportsLiveFreeSession: false))
        XCTAssertFalse(LITAControlPolicy.supportsLiveFreeSession(isLita: true, isMock: false))
        XCTAssertTrue(LITAControlPolicy.supportsLiveFreeSession(isLita: true, isMock: true))
        XCTAssertTrue(LITAControlPolicy.supportsLiveFreeSession(isLita: false, isMock: false))
    }

    func testLITAManualPressureProfileIsValidSingleStageCurve() throws {
        let p = LITAControlPolicy.manualPressureProfile(timeS: 30, pressureBar: 7.5, brewTempC: 93)
        XCTAssertTrue(ProfileCompiler.validationErrors(p, maxPressure: 12, maxFlow: ProfileCompiler.defaultMaxFlowMlS).isEmpty)
        let plan = try ProfileCompiler.buildPlan(profile: p, format: .legacy, isLita: true)
        XCTAssertEqual(plan.writes[1].values[1], 75)
        XCTAssertEqual(plan.writes[1].values[5], 0)
        XCTAssertEqual(plan.writes.last?.values, [2])
    }

    func testNativeStopGateDoesNotRequireExternalScaleButKeepsHardSafety() {
        let c1 = [SafetyCheck(id: "scale", title: "电子秤", detail: "无外部秤", passed: false, blocking: true),
                  SafetyCheck(id: "alarm", title: "报警", detail: "报警码1", passed: false, blocking: true),
                  SafetyCheck(id: "idle", title: "待机", detail: "萃取中", passed: false, blocking: true)]
        let litaIssues = BrewSafetyPolicy.blockingIssues(from: c1, autoSetTemp: true, boilerEnabled: false,
                                                         machineTargetTempC: 93, profileTempC: 93, actualTempC: 50,
                                                         toleranceC: 2.5, machineExecutesNativeStop: true)
        let ids = Set(litaIssues.map { $0.id })
        XCTAssertFalse(ids.contains("scale"), "LITA 机身原生停重不应因无外部 BLE 秤锁死启动")
        XCTAssertTrue(ids.contains("alarm") && ids.contains("idle"), "故障/非待机硬门禁必须保留")
        XCTAssertTrue(ids.contains("boilerEnabled"), "锅炉未开必须拦截")

        let dsIssues = BrewSafetyPolicy.blockingIssues(from: c1, autoSetTemp: true, boilerEnabled: true,
                                                       machineTargetTempC: 93, profileTempC: 93, actualTempC: 93,
                                                       toleranceC: 2.5, machineExecutesNativeStop: false)
        XCTAssertTrue(dsIssues.contains { $0.id == "scale" })
    }

    func testLITAStageEncodingMatchesOfficialTestyTByteForByte() throws {
        // 对照 LitaLite PROTOCOL.md §3「Full live-confirmed sequence」官方 HCI 抓包原文（LITA-BA 2026-05-26）
        var p = BrewProfile(name: "TestyT", brewTempC: 93, finishKind: .volume, finishValue: 68,
                            autoLink: false,
                            stages: [
                                BrewStage(label: "s1", duration: 7, priority: .pressure, pressure: 6.1, flow: 0, waitAfter: 8),
                                BrewStage(label: "s2", duration: 3, priority: .pressure, pressure: 2.3, flow: 0, waitAfter: 0),
                                BrewStage(label: "s3", duration: 20, priority: .flow, pressure: 0, flow: 1.7, waitAfter: 1),
                                BrewStage(label: "s4", duration: 4, priority: .pressure, pressure: 1.1, flow: 0, waitAfter: 0)
                            ])
        p.autoLink = false
        let plan = try ProfileCompiler.buildPlan(profile: p, isBinding: false, format: .packed, finishOverride: nil, isLita: true)
        XCTAssertEqual(plan.format, .legacy)
        XCTAssertEqual(plan.base, 2048)
        XCTAssertEqual(plan.writes.first?.address, 2048)
        XCTAssertEqual(plan.writes.first?.values, [1, 1, 1, 1, 68, 0, 0])
        XCTAssertEqual(plan.writes[1].address, 2056)
        XCTAssertEqual(plan.writes[1].values, [7, 61, 0, 8, 0, 0])
        XCTAssertEqual(plan.writes[2].address, 2065)
        XCTAssertEqual(plan.writes[2].values, [3, 23, 0, 0, 0, 0])
        XCTAssertEqual(plan.writes[3].address, 2074)
        XCTAssertEqual(plan.writes[3].values, [20, 0, 17, 1, 0, 1])
        XCTAssertEqual(plan.writes[4].address, 2083)
        XCTAssertEqual(plan.writes[4].values, [4, 11, 0, 0, 1, 0])
        let modeW = plan.writes.last!
        XCTAssertEqual(modeW.address, 87)
        XCTAssertEqual(modeW.values, [2])
        XCTAssertTrue(modeW.usesSingleFunction, "LITA reg 87 必须用 FC06 单寄存器写，与官方 01 06 00 57 一致")
        XCTAssertFalse(plan.readback.contains(where: { $0.address == 87 }))
        XCTAssertNil(plan.commitCoil)
        XCTAssertNil(plan.bindExtraWrite)

        // LITA 液重目标统一按水量模式安全下发（官方 HCI 模式 2 + 等效水量 mL）；绑定槽 base=2560 仍写 reg 87 且不写 reg 30
        var wp = p
        wp.finishKind = .weight
        wp.finishValue = 36
        let wplan = try ProfileCompiler.buildPlan(profile: wp, isBinding: true, format: .packed, finishOverride: nil, isLita: true)
        XCTAssertEqual(wplan.base, 2560)
        let eq36 = Int(LITAControlPolicy.curveWeightFuseMl(forWeightG: 36, scaleAssisted: false).rounded())
        XCTAssertEqual(wplan.writes.first?.values, [1, 1, 1, 1, eq36, 0, 0])
        XCTAssertEqual(wplan.writes.last?.address, 87)
        XCTAssertEqual(wplan.writes.last?.values, [2])
        XCTAssertNil(wplan.bindExtraWrite)
        XCTAssertFalse(wplan.writes.contains(where: { $0.address == 30 || $0.address == 88 || $0.address == 159 || $0.address == 158 }))
    }

    func testLITARecordingConvertsToLegacyAndNeverTouchesGeeFlowBanks() throws {
        var pts: [FreeCurvePoint] = []
        for i in 0..<40 {
            let t = Double(i) * 500
            let p: Double = (i >= 10 && i < 16) ? 0.0 : 9.0
            pts.append(FreeCurvePoint(tMs: Int(t), pressure: p, flow: p > 0 ? 4.0 : 0, volumeMl: Double(i) * 1.2, weightG: Double(i) * 1.2))
        }
        let rec = FreeCurveRecording(mode: .pressure, points: pts)
        let stages = LITAControlPolicy.legacyStages(from: rec)
        XCTAssertFalse(stages.isEmpty)
        XCTAssertLessThanOrEqual(stages.count, 12)
        XCTAssertTrue(stages.allSatisfy { $0.duration >= 1 && $0.duration <= 120 && $0.waitAfter >= 0 && $0.waitAfter <= 120 })

        var rp = BrewProfile(name: "录制", brewTempC: 92, finishKind: .volume, finishValue: 40, stages: [])
        rp.recording = rec
        let plan = try ProfileCompiler.buildPlan(profile: rp, isBinding: false, format: .packed, finishOverride: nil, isLita: true)
        XCTAssertEqual(plan.format, .legacy)
        XCTAssertFalse(plan.usesRecordingTable)
        XCTAssertNil(plan.commitCoil)
        let addrs = plan.writes.map { $0.address }
        for forbidden in [356, 358, 362, 366, 760, 824, 888, 952, 1016, 1080, 1500, 1564] {
            XCTAssertFalse(addrs.contains(forbidden), "LITA 禁止写未证实的 GeeFlow bank/寄存器 \(forbidden)")
        }
        XCTAssertTrue(addrs.contains(87))
    }

    func testLITAManualPressureProfileValidAndVolumeCapGenerous() {
        let mp = LITAControlPolicy.manualPressureProfile(timeS: 60, pressureBar: 8.5, brewTempC: 92)
        XCTAssertTrue(ProfileCompiler.validationErrors(mp).isEmpty, "manualPressureProfile 应通过原生曲线校验：\(ProfileCompiler.validationErrors(mp))")
        XCTAssertGreaterThanOrEqual(mp.finishValue, 40)
        XCTAssertEqual(mp.stages.first?.priority, .pressure)
        XCTAssertEqual(mp.stages.first?.pressure ?? 0, 8.5, accuracy: 0.01)
    }

}
