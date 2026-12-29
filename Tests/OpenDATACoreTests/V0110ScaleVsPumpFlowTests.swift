import XCTest
@testable import OpenDATACore

final class V0110ScaleVsPumpFlowTests: XCTestCase {

    private func bridgeResolve(trackerPresent: Bool, fresh: Bool = true, rateG: Double = 0, derived: Double = 0, pump: Double = 5.5) -> (flowMlS: Double, isScaleFlow: Bool) {
        ScaleFlowReference.resolve(
            directConnected: false,
            directFresh: false,
            directScaleFlowMlS: 0,
            bridgeScalePresent: trackerPresent,
            bridgeTelemetryFresh: fresh,
            bridgeWeightRateG: rateG,
            weightDerivedFlowMlS: derived,
            machinePumpFallbackFlowMlS: pump
        )
    }

    // 回归用户指控「是不是把秤的流量和机器的流量弄混了」：秤在线且出液 3.2 ml/s、泵流量 5.5 ml/s 时必须返回秤的 3.2
    func testScaleFlowWinsOverMachinePumpFlowWhenBridgeScalePresent() {
        let r = bridgeResolve(trackerPresent: true, rateG: 3.2, derived: 2.9, pump: 5.5)
        XCTAssertTrue(r.isScaleFlow)
        XCTAssertEqual(r.flowMlS, 3.2, accuracy: 0.001)

        // 1423 速率暂时为 0 但秤重在变化（差分估算 2.6 ml/s）时仍用秤差分，不用泵 5.5
        let r2 = bridgeResolve(trackerPresent: true, rateG: 0, derived: 2.6, pump: 5.5)
        XCTAssertTrue(r2.isScaleFlow)
        XCTAssertEqual(r2.flowMlS, 2.6, accuracy: 0.001)
    }

    // 桥接秤已连接但刚去皮归零（weightG=0、1423=0，尚未出液）：流速应为秤的 0，绝不跳成机器泵流量
    func testTaredBridgeScaleDoesNotFallBackToPumpFlow() {
        var tracker = BridgeScalePresenceTracker(latchHoldSeconds: 15)
        let present = tracker.update(connectedScaleName: "BOOKOO-ESP", telemetryFresh: true, weightG: 0, weightRateG: 0, now: 100)
        XCTAssertTrue(present)
        let r = bridgeResolve(trackerPresent: present, rateG: 0, derived: 0, pump: 5.5)
        XCTAssertTrue(r.isScaleFlow)
        XCTAssertEqual(r.flowMlS, 0, accuracy: 0.001)
    }

    // v0.10.8 回归场景：connectedScaleName 因冷启动漏发 0x8B 而为 nil，但 1423 秤流速在走或秤上有杯重 -> 仍判有秤
    func testBridgeScaleDetectedWithoutScaleNameVia1423OrCupWeight() {
        var t1 = BridgeScalePresenceTracker(latchHoldSeconds: 15)
        let p1 = t1.update(connectedScaleName: nil, telemetryFresh: true, weightG: 0, weightRateG: 2.8, now: 10)
        XCTAssertTrue(p1, "1423 秤重量速率 >0.08 即证明秤在线，无需 connectedScaleName")

        var t2 = BridgeScalePresenceTracker(latchHoldSeconds: 15)
        let p2 = t2.update(connectedScaleName: nil, telemetryFresh: true, weightG: 182.4, weightRateG: 0, now: 10)
        XCTAssertTrue(p2, "秤上有 >5g 杯重即证明秤在线，不被当成 0.1g 残漂")
    }

    // 活动锁存：萃取中确认过有秤后，单拍重量归零/秤名丢失且在 15s 窗口内绝不掉回泵流量；超过窗口才释放
    func testBridgeScaleActivityLatchPreventsMidShotSwitchToPumpFlow() {
        var t = BridgeScalePresenceTracker(latchHoldSeconds: 15)
        _ = t.update(connectedScaleName: nil, telemetryFresh: true, weightG: 40, weightRateG: 3.0, now: 100)
        // 第 110 秒突然一帧秤名为 nil、重量 0、速率 0（秤通信毛刺）——仍在锁存内，保持秤流速语义
        let pStill = t.update(connectedScaleName: nil, telemetryFresh: true, weightG: 0, weightRateG: 0, now: 110)
        XCTAssertTrue(pStill)
        let r = bridgeResolve(trackerPresent: pStill, rateG: 0, derived: 0, pump: 6.0)
        XCTAssertTrue(r.isScaleFlow, "毛刺帧绝不能回退成机器泵流量 6.0")
        XCTAssertEqual(r.flowMlS, 0)

        // 持续 15s 以上再无任何秤活动，且秤名为 nil -> 锁存释放，回到无秤泵流量兜底
        let pExpired = t.update(connectedScaleName: nil, telemetryFresh: true, weightG: 0, weightRateG: 0, now: 126)
        XCTAssertFalse(pExpired)
    }

    // 动态重量变化识别：从 0g 逐渐增加液重 -> 确认秤在线
    func testDynamicWeightRiseDetectsBridgeScale() {
        var t = BridgeScalePresenceTracker(latchHoldSeconds: 15)
        _ = t.update(connectedScaleName: nil, telemetryFresh: true, weightG: 0.0, weightRateG: 0, now: 10)
        // 第一帧从 0 起增加 0.2g（小于 0.3 阈值不误判），下一帧累计 +0.5g 达到阈值
        _ = t.update(connectedScaleName: nil, telemetryFresh: true, weightG: 0.2, weightRateG: 0, now: 10.2)
        let p = t.update(connectedScaleName: nil, telemetryFresh: true, weightG: 0.7, weightRateG: 0, now: 10.4)
        XCTAssertTrue(p)
    }

    // 无秤静态残漂 0.1g（v0.10.8 原本想修的问题）依然不判为有秤：走泵流量兜底，既不会卡 0.1g 假秤重也不把流量画成 0
    func testStaticZeroPointResidualDoesNotFakeScalePresence() {
        var t = BridgeScalePresenceTracker(latchHoldSeconds: 15)
        var present = false
        for i in 0..<40 {
            present = t.update(connectedScaleName: nil, telemetryFresh: true, weightG: 0.1, weightRateG: 0, now: 100 + Double(i) * 0.2)
        }
        XCTAssertFalse(present)
        let r = bridgeResolve(trackerPresent: present, rateG: 0, derived: 0, pump: 4.2)
        XCTAssertFalse(r.isScaleFlow)
        XCTAssertEqual(r.flowMlS, 4.2, accuracy: 0.001)
    }

    // 直连秤存在但数据过期 -> 返回 0 且 isScaleFlow=true，绝不拿机器泵流量顶替（保留 v0.10.6 铁律）
    func testStaleDirectScaleNeverSubstitutesMachinePumpFlow() {
        let r = ScaleFlowReference.resolve(
            directConnected: true, directFresh: false, directScaleFlowMlS: 3.4,
            bridgeScalePresent: true, bridgeTelemetryFresh: true, bridgeWeightRateG: 3.3,
            weightDerivedFlowMlS: 0, machinePumpFallbackFlowMlS: 7.5
        )
        XCTAssertTrue(r.isScaleFlow)
        XCTAssertEqual(r.flowMlS, 0)
    }

    // 遥测断流（bridgeTelemetryFresh=false）时即便秤名在也返回 0，不用陈旧泵流量估算冒充
    func testStaleBridgeTelemetryNeverSubstitutesPumpFlow() {
        let r = bridgeResolve(trackerPresent: true, fresh: false, rateG: 3.3, derived: 3.1, pump: 6.5)
        XCTAssertTrue(r.isScaleFlow)
        XCTAssertEqual(r.flowMlS, 0)
    }
}
