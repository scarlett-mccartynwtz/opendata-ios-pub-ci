import XCTest
@testable import OpenDATACore

final class V0102LITAManualPressureTests: XCTestCase {
    func testManualPresetRegistersMatchLitaLiteLiveConfigFixture() throws {
        // LitaLite 在 LITA-BA 实读 37 字配置块：reg17 = 100（10.0s）、reg19 = 90（9.0 bar）
        let preset = try XCTUnwrap(LITAControlPolicy.manualPresetRegisters(timeS: 10.0, pressureBar: 9.0))
        XCTAssertEqual(preset.timeRaw, 100)
        XCTAssertEqual(preset.pressureRaw, 90)

        let p2 = try XCTUnwrap(LITAControlPolicy.manualPresetRegisters(timeS: 30.0, pressureBar: 7.5))
        XCTAssertEqual(p2.timeRaw, 300)
        XCTAssertEqual(p2.pressureRaw, 75)

        XCTAssertNil(LITAControlPolicy.manualPresetRegisters(timeS: 0.5, pressureBar: 9.0))
        XCTAssertNil(LITAControlPolicy.manualPresetRegisters(timeS: 61.0, pressureBar: 9.0))
        XCTAssertNil(LITAControlPolicy.manualPresetRegisters(timeS: 20.0, pressureBar: 0.2))
        XCTAssertNil(LITAControlPolicy.manualPresetRegisters(timeS: 20.0, pressureBar: 12.5))
        XCTAssertNil(LITAControlPolicy.manualPresetRegisters(timeS: .nan, pressureBar: 9.0))
    }

    func testEquivalentVolumeMlBoundsAndMonotonicity() {
        XCTAssertEqual(LITAControlPolicy.equivalentVolumeMl(forWeightG: 36), 41) // ceil(40.32)
        XCTAssertEqual(LITAControlPolicy.equivalentVolumeMl(forWeightG: 40), 45.0)
        XCTAssertEqual(LITAControlPolicy.equivalentVolumeMl(forWeightG: 1), 20)
        XCTAssertEqual(LITAControlPolicy.equivalentVolumeMl(forWeightG: 500), 250)
        XCTAssertEqual(LITAControlPolicy.equivalentVolumeMl(forWeightG: 0), 60)
        XCTAssertEqual(LITAControlPolicy.equivalentVolumeMl(forWeightG: -3), 60)
        XCTAssertEqual(LITAControlPolicy.equivalentVolumeMl(forWeightG: .nan), 60)
        var prev = 0.0
        for g in stride(from: 10.0, through: 60.0, by: 1.0) {
            let v = LITAControlPolicy.equivalentVolumeMl(forWeightG: g)
            XCTAssertGreaterThanOrEqual(v, prev)
            prev = v
        }
    }

    func testLITACapabilitiesSeparateFreehandSliderFromHostLoop() {
        XCTAssertTrue(LITAControlPolicy.supportsFreehandSlider(isLita: true))
        XCTAssertTrue(LITAControlPolicy.supportsFreehandSlider(isLita: false))
        // 曲线托管限幅 / 自动变流手冲在 LITA 仍保持关闭（保护原生 Legacy 段表执行）
        XCTAssertFalse(LITAControlPolicy.supportsLiveFreeSession(isLita: true, isMock: false))
        XCTAssertTrue(LITAControlPolicy.supportsLiveFreeSession(isLita: false, isMock: false))
        XCTAssertEqual(LITAControlPolicy.stageRealMode(isWeight: true, isLita: true), 2)
        XCTAssertEqual(LITAControlPolicy.stageRealMode(isWeight: false, isLita: true), 2)
    }

    func testLITAStopSelectorMatrix() {
        // v0.10.12 安全红线：LITA 停止绝不返回 154 裸阀；M 档 .manual 也用 brew toggle 150 停，不走 154
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .manual, lastChannel: 154, freeLive: false), 150)
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .manual, lastChannel: 150, freeLive: false), 150)
        // 150 启动的曲线即便状态报 .freeVariable 也用本通道 150 停；157 启动的用 157 停
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .freeVariable, lastChannel: 150, freeLive: false), 150)
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .freeVariable, lastChannel: 157, freeLive: false), 157)
        // 157 启动但状态位报 .profile 且已确认 litaFreeSessionLive -> 首发仍用 157
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .profile, lastChannel: 157, freeLive: true), 157)
        // 154 启动但报 .profile -> 用 150 停，绝不点 154
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .profile, lastChannel: 154, freeLive: false), 150)
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .profile, lastChannel: 150, freeLive: false), 150)
        // 未握手成功时 lastChannel=157 也不盲发 157
        XCTAssertEqual(LITAStopSelector.primaryStopCoil(status: .profile, lastChannel: 157, freeLive: false), 150)

        // 补发坚持同通道：首发 157 后即使状态还报 .profile 也只补 157（旧逻辑补 150 会把刚停的机器重新开成曲线！）
        XCTAssertEqual(LITAStopSelector.followUpStopCoil(firstCoil: 157, afterStatus: .profile), 157)
        XCTAssertEqual(LITAStopSelector.followUpStopCoil(firstCoil: 150, afterStatus: .manual), 150)
        XCTAssertEqual(LITAStopSelector.followUpStopCoil(firstCoil: 150, afterStatus: .freeVariable), 157)
    }

    func testLITAWeightFinishOverrideAndBindingUseSafeVolumeHeader() throws {
        let p = BrewProfile(name: "Override", brewTempC: 93, finishKind: .volume, finishValue: 60,
                            stages: [BrewStage(label: "s", duration: 20, priority: .pressure, pressure: 8, flow: 0, waitAfter: 0)])
        let plan = try ProfileCompiler.buildPlan(profile: p, isBinding: true, format: .packed, finishOverride: (.weight, 40), isLita: true)
        let eq40 = Int(LITAControlPolicy.curveWeightFuseMl(forWeightG: 40, scaleAssisted: false).rounded())
        XCTAssertEqual(plan.writes.first?.values, [1, 1, 1, 1, eq40, 0, 0])
        XCTAssertEqual(plan.writes.last?.address, 87)
        XCTAssertEqual(plan.writes.last?.values, [2])
        XCTAssertNil(plan.bindExtraWrite)
        XCTAssertNil(plan.commitCoil)

        // 同曲线 DATA-S 不受影响
        let ds = try ProfileCompiler.buildPlan(profile: p, isBinding: false, format: .legacy, finishOverride: (.weight, 40), isLita: false)
        // DATA-S buildPlan 默认 finishKind=.volume 走 legacy 时 isWeight 跟随 finishOverride
        XCTAssertEqual(ds.writes.first?.values[0], 0)
        XCTAssertEqual(ds.writes.first?.values[5], 40)
    }
}
