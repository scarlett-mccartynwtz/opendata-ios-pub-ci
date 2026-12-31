import XCTest
@testable import OpenDATACore

final class LITAStartPreheatCurveGuardTests: XCTestCase {

    // MARK: - BrewPreheatGate 预热门控

    func testPreheatLowBandRejects92For94Curve() {
        // 92°C 原设定跑 94°C 曲线：旧逻辑 tol=2.5 时 92 >= 91.5 秒放行，新逻辑要求至少 92.5°C
        let r = BrewPreheatGate.evaluate(currentC: 92.0, targetC: 94, toleranceC: 2.5, highObserveElapsedS: 0)
        XCTAssertEqual(r, .waitLow)
        let ready = BrewPreheatGate.evaluate(currentC: 92.6, targetC: 94, toleranceC: 2.5, highObserveElapsedS: 0)
        XCTAssertEqual(ready, .ready)
        // 用户主动调小容差到 1.0 时尊重小容差
        XCTAssertEqual(BrewPreheatGate.evaluate(currentC: 93.2, targetC: 94, toleranceC: 1.0, highObserveElapsedS: 0), .ready)
        XCTAssertEqual(BrewPreheatGate.evaluate(currentC: 92.8, targetC: 94, toleranceC: 1.0, highObserveElapsedS: 0), .waitLow)
    }

    func testPreheatHighBandNeverInfiniteSpins() {
        // 94°C 跑 90°C：进入短时回落观察（observeHigh），但绝不超过 12s
        XCTAssertEqual(BrewPreheatGate.evaluate(currentC: 94.0, targetC: 90, toleranceC: 2.5, highObserveElapsedS: 0), .observeHigh)
        XCTAssertEqual(BrewPreheatGate.evaluate(currentC: 94.0, targetC: 90, toleranceC: 2.5, highObserveElapsedS: 11.9), .observeHigh)
        XCTAssertEqual(BrewPreheatGate.evaluate(currentC: 94.0, targetC: 90, toleranceC: 2.5, highObserveElapsedS: 12.0), .ready)
        // 略高于目标但在带宽内直接放行（靠出水换热控温）
        XCTAssertEqual(BrewPreheatGate.evaluate(currentC: 92.0, targetC: 90, toleranceC: 2.5, highObserveElapsedS: 0), .ready)
    }

    // MARK: - LITACurveStartConfirmer 启动确认状态机

    func testCurveStartImmediateConfirmOnPressureOrWater() {
        var c = LITACurveStartConfirmer()
        XCTAssertEqual(c.evaluate(status: .profile, nowClockRaw: 1, pressureBar: 1.2, nowVolumeMl: 0, baseVolumeMl: 0, now: 0.1), .confirmed)

        var c2 = LITACurveStartConfirmer()
        XCTAssertEqual(c2.evaluate(status: .profile, nowClockRaw: 1, pressureBar: 0.1, nowVolumeMl: 6, baseVolumeMl: 3, now: 0.1), .confirmed)
    }

    func testCurveStartRejectsMicroBumpFalsePositiveAndTriggersRetry() {
        // 复现长按点动落入 80-175ms 危险区：泵微动 ~0.2s 立即自停，1405 涨 2~3 tick 后冻结，运行线圈亮一下后熄灭
        var c = LITACurveStartConfirmer()
        // t=0.10: 线圈刚亮 + 时钟开始动（旧逻辑此刻就 return true！）
        XCTAssertEqual(c.evaluate(status: .profile, nowClockRaw: 101, pressureBar: 0.0, nowVolumeMl: 0, baseVolumeMl: 0, now: 0.10), .keepProbing)
        // t=0.22: 机身自停，线圈已回 idle，1405 停在 102
        XCTAssertEqual(c.evaluate(status: .idle, nowClockRaw: 102, pressureBar: 0.1, nowVolumeMl: 0, baseVolumeMl: 0, now: 0.22), .keepProbing)
        // t=0.35: 1410 仍 idle，冻结不足 0.4s，继续观察但绝不确认
        XCTAssertEqual(c.evaluate(status: .idle, nowClockRaw: 102, pressureBar: 0.0, nowVolumeMl: 0, baseVolumeMl: 0, now: 0.35), .keepProbing)
        // t=0.65: 线圈熄灭且计时冻结已超 0.4s → 提前判定本轮脉冲无效，进入 15ms 补试！
        XCTAssertEqual(c.evaluate(status: .idle, nowClockRaw: 102, pressureBar: 0.0, nowVolumeMl: 0, baseVolumeMl: 0, now: 0.65), .retryNextPulse)
    }

    func testCurveStartConfirmsSustainedLowPressurePreinfusion() {
        // 超低压慢预浸前 0.9s 压力不足 0.5bar、水量未达 3mL，但曲线线圈持续亮且计时持续走 → 0.85s 窗口满正常确认
        var c = LITACurveStartConfirmer()
        XCTAssertEqual(c.evaluate(status: .profile, nowClockRaw: 100, pressureBar: 0.2, nowVolumeMl: 0.5, baseVolumeMl: 0, now: 0.10), .keepProbing)
        XCTAssertEqual(c.evaluate(status: .profile, nowClockRaw: 103, pressureBar: 0.3, nowVolumeMl: 1.0, baseVolumeMl: 0, now: 0.40), .keepProbing)
        XCTAssertEqual(c.evaluate(status: .profile, nowClockRaw: 105, pressureBar: 0.4, nowVolumeMl: 1.6, baseVolumeMl: 0, now: 0.70), .keepProbing)
        XCTAssertEqual(c.evaluate(status: .profile, nowClockRaw: 108, pressureBar: 0.4, nowVolumeMl: 2.2, baseVolumeMl: 0, now: 0.98), .confirmed)
    }

    func testCurveStartSingleCoilBlinkDoesNotConfirm() {
        // 偶发单帧线圈误读随后全 idle 且时钟不动：绝不误判 confirmed
        var c = LITACurveStartConfirmer()
        XCTAssertEqual(c.evaluate(status: .profile, nowClockRaw: 50, pressureBar: 0, nowVolumeMl: 0, baseVolumeMl: 0, now: 0.05), .keepProbing)
        XCTAssertEqual(c.evaluate(status: .idle, nowClockRaw: 50, pressureBar: 0, nowVolumeMl: 0, baseVolumeMl: 0, now: 0.20), .keepProbing)
        XCTAssertEqual(c.evaluate(status: .idle, nowClockRaw: 50, pressureBar: 0, nowVolumeMl: 0, baseVolumeMl: 0, now: 0.50), .retryNextPulse)
    }

    func testPulseTimingRedLinesUnchanged() {
        // 铁律保护：本轮绝不修改 LITA 首轮/补试脉冲宽度与 DATA-S 100ms 脉冲
        XCTAssertEqual(LITAControlPolicy.litaFirstPulseHoldMs, 0)
        XCTAssertEqual(LITAControlPolicy.litaRetryPulseHoldMs, 15)
        XCTAssertEqual(LITAControlPolicy.litaThirdPulseHoldMs, 30)
        XCTAssertEqual(LITAControlPolicy.coilHoldMs(isLita: false, overrideMs: 0), 100)
    }
}
