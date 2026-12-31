import XCTest
@testable import OpenDATACore

final class V0127FeedbackFixTests: XCTestCase {

    /// 樾反馈：峰值/限流设 7.0 ml/s 时，流量一到 7 就掉很低（像停泵）再升回 7 振荡。
    /// 验证新 PI 控制器在高导通粉饼与 10bar 猛压下把流量稳定在 7 附近、压力命令不砸低停泵。
    func testFlowLimit7MlSStaysSmoothWithoutDropout() {
        for (mt, gBase, gSlope) in [(9.0, 1.15, 0.15), (10.0, 1.25, 0.15), (8.0, 1.10, 0.10)] {
            var ctl = DualLimitController(mode: .pressure, maxPressureBar: 12.0, maxFlowMlS: 10.0)
            ctl.reset(initialCap: 0)
            var est = PumpFlowEstimator(windowSec: 1.2)
            var pressure = 0.0
            var vol = 0.0
            var pCmd = 0.0
            var delayed: [(TimeInterval, Double)] = []
            var lastSent = -99.0
            var nextTel = 0.0
            var tailFlows: [Double] = []
            var tailCmds: [Double] = []
            let dt = 0.01
            let steps = Int(25.0 / dt)
            for s in 0..<steps {
                let t = Double(s) * dt
                while !delayed.isEmpty && delayed[0].0 <= t {
                    pCmd = delayed.removeFirst().1
                }
                pressure += (pCmd - pressure) / 0.45 * dt
                let G = gBase + gSlope * min(1.0, t / 6.0)
                let Q = G * pow(max(0.0, pressure), 0.92)
                vol += Q * dt
                if t >= nextTel - 1e-9 {
                    est.addSample(time: t, rawVolumeMl: floor(vol))
                    nextTel += 0.11
                }
                if s % 12 == 0 {
                    let cmd = ctl.tick(mainTarget: mt, limitTarget: 7.0, measuredPressureBar: pressure, measuredFlowMlS: est.latestEstimateMlS, at: t)
                    if t > 12.0 { tailCmds.append(cmd) }
                    if abs(cmd - lastSent) >= 0.099 {
                        delayed.append((t + 0.08, cmd))
                        lastSent = cmd
                    }
                }
                if t > 12.0 { tailFlows.append(Q) }
            }
            let avgQ = tailFlows.reduce(0, +) / Double(tailFlows.count)
            let maxQ = tailFlows.max() ?? 0
            let minQ = tailFlows.min() ?? 0
            let minCmd = tailCmds.min() ?? 0
            XCTAssertGreaterThan(avgQ, 6.9, "mt=\(mt) 平均流量应稳在 7 附近，实得 \(avgQ)")
            XCTAssertLessThan(maxQ - minQ, 0.7, "mt=\(mt) 流量波动应很小（不再 7→很低 方波），实得 \(minQ)~\(maxQ)")
            XCTAssertGreaterThan(minCmd, 3.5, "mt=\(mt) 下发压力命令绝不能砸到停泵低压，最低命令 \(minCmd)")
        }
    }

    /// 总线繁忙导致泵态断拍 3.5 秒但真实出了 10g 液重时，恢复后必须如实计入而非吞进基线。
    func testPumpStateTelemetryGapCountsRealLiquidWeight() {
        let it = AutoStopWeightIntegrator()
        _ = it.update(nowS: 0.0, inPumpState: true, hasFreshScale: true, rawScaleG: 0.0)
        _ = it.update(nowS: 0.5, inPumpState: true, hasFreshScale: true, rawScaleG: 1.5)
        // 4.0s 恢复读数（dt=3.5s），涨了 10g（属于浓缩物理出液范围 <19.25g）：应从 1.5g 累加到 11.5g
        XCTAssertEqual(it.update(nowS: 4.0, inPumpState: true, hasFreshScale: true, rawScaleG: 11.5), 11.5, accuracy: 1e-6)
        // 若断拍差 150g（外部放了壶/杯）仍吸收偏载不误触发自停
        XCTAssertEqual(it.update(nowS: 8.0, inPumpState: true, hasFreshScale: true, rawScaleG: 161.5), 11.5, accuracy: 1e-6)
    }

    /// 提前量与触发阈值口径：36g 目标在 3g/s 流速下于约 34.56g 提前触发，补偿 1.44g 停泵余液落到约 36g。
    func testWeightLead36gTargetCompensatesDrip() {
        let adv = WeightTargetLead.effectiveAdvanceG(flowGPerS: 3.0, autoEnabled: true, manualExtraG: 0)
        XCTAssertEqual(adv, 1.44, accuracy: 0.001)
        XCTAssertFalse(WeightTargetLead.isReached(netWeightG: 34.4, targetG: 36, preDripG: 0, advanceG: adv))
        XCTAssertTrue(WeightTargetLead.isReached(netWeightG: 34.56, targetG: 36, preDripG: 0, advanceG: adv))
    }
}
