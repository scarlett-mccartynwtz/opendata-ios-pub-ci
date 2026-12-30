import XCTest
@testable import OpenDATACore

/// v0.10.21（build 60）LITA 13 mini（fw22419）实机故障修复回归测试：
/// 1) 150/157 短按脉冲梯度恢复 [0, 15, 30]（ON echo 后保持），杜绝 50/85/115ms 落入长按点动窗口导致 OFF 即停；
/// 2) DATA-S 脉冲恒 100ms 零回归；
/// 3) LITA Legacy 曲线段表与 header 保持官方 HCI 抓包格式，末帧为 FC06 写 reg87=2 紧贴 150 启动；
/// 4) LITA 原生曲线不使用 DATA-S 提交线圈（commitCoil == nil）。
final class V0121LITA13MiniFixTests: XCTestCase {

    func testLITAShortPressHoldLadderStaysBelowLongPressWindow() {
        let ladder = [
            LITAControlPolicy.litaFirstPulseHoldMs,
            LITAControlPolicy.litaRetryPulseHoldMs,
            LITAControlPolicy.litaThirdPulseHoldMs
        ]
        XCTAssertEqual(ladder, [0, 15, 30])
        XCTAssertEqual(ladder, ladder.sorted())
        XCTAssertTrue(ladder.allSatisfy { (0...30).contains($0) }, "所有档位必须远小于 100ms 长按点动阈值")
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: nil), 0)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: 0), 0)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: -20), 0)
    }

    func testDataSPulseRemainsFixed100ms() {
        XCTAssertEqual(LITAControlPolicy.dataCoilHoldMs, 100)
        for ov in [nil, 0, 15, 30, 100, 500] as [Int?] {
            XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: false, overrideMs: ov), 100)
        }
    }

    func testLITAClassicProfilePlanEndsWithReg87AndMatchesOfficialFormat() throws {
        // 复刻 13 mini 图 A 的「经典变压浓缩」结构（预浸 6s 3.0bar 停 6s → 8.8bar → 6.2bar，总水量停机 72mL）
        let profile = BrewProfile(
            name: "经典变压浓缩",
            brewTempC: 92,
            finishKind: .volume,
            finishValue: 72,
            stages: [
                BrewStage(label: "预浸", duration: 6, priority: .pressure, pressure: 3.0, flow: 0, waitAfter: 6),
                BrewStage(label: "萃取", duration: 24, priority: .pressure, pressure: 8.8, flow: 0, waitAfter: 0),
                BrewStage(label: "降压", duration: 12.4, priority: .pressure, pressure: 6.2, flow: 0, waitAfter: 0)
            ]
        )
        let plan = try ProfileCompiler.buildPlan(
            profile: profile, isBinding: false, format: .legacy,
            isLita: true, litaScaleAssisted: false, litaDoseG: 18
        )

        XCTAssertEqual(plan.base, WDG.profileWorkingBase)
        XCTAssertEqual(plan.base, 2048)
        XCTAssertNil(plan.commitCoil, "LITA 曲线无 DATA-S 提交线圈，写完直接 150")
        XCTAssertNil(plan.bindExtraWrite)

        // 首帧 header：[brewByWeight=1?0:1, 1, 1, 1, mL, 0, autoLink]
        let header = plan.writes.first
        XCTAssertEqual(header?.address, 2048)
        XCTAssertEqual(header?.values, [1, 1, 1, 1, 72, 0, profile.autoLink ? 1 : 0])
        XCTAssertEqual(header?.usesSingleFunction, false)

        // 第 1 段（base + 8）6 字段：[time, p10, f10, wait, end, flowPriority]
        let stage1 = plan.writes[1]
        XCTAssertEqual(stage1.address, 2048 + 8)
        XCTAssertEqual(stage1.values, [6, 30, 0, 6, 0, 0])

        // 最后一笔必须是 FC06 写 reg87 = 2（官方槽位显示模式值 / NATIVE_STAGE_MODE），紧跟 150
        let last = plan.writes.last
        XCTAssertEqual(last?.address, WDG.profileModeRegister)
        XCTAssertEqual(last?.address, 87)
        XCTAssertEqual(last?.values, [2])
        XCTAssertEqual(last?.usesSingleFunction, true)
    }
}
