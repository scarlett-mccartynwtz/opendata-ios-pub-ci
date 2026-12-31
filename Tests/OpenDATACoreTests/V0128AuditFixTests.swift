import XCTest
@testable import OpenDATACore

final class V0128AuditFixTests: XCTestCase {

    private func v128RegFrame(_ words: [Int]) -> Data {
        var body: [UInt8] = [1, 3, UInt8(words.count * 2)]
        for w in words { body.append(UInt8((w >> 8) & 0xFF)); body.append(UInt8(w & 0xFF)) }
        return ModbusCodec.appendCRC(body)
    }

    func testBridgeScaleSignedRegisters1412And1415() throws {
        var w = [Int](repeating: 0, count: 20)
        w[8] = 0xFFFF   // -0.1g 补码，旧版会算成 6553.5g 触发秒停
        w[11] = 0xFF9C  // -10.0g 补码
        let t = try ModbusCodec.parseTelemetry(v128RegFrame(w))
        XCTAssertEqual(t.weight1412G, -0.1, accuracy: 0.001)
        XCTAssertEqual(t.weight1415G, -10.0, accuracy: 0.001)

        w[8] = 358
        w[11] = 0
        let t2 = try ModbusCodec.parseTelemetry(v128RegFrame(w))
        XCTAssertEqual(t2.weight1412G, 35.8, accuracy: 0.001)
        XCTAssertEqual(t2.weight1415G, 0.0, accuracy: 0.001)
    }

    func testNonPumpIntegratorIgnoresPlacingHeavyCup() {
        let it = AutoStopWeightIntegrator()
        it.update(nowS: 0.0, inPumpState: true, hasFreshScale: true, rawScaleG: 200.0)
        it.update(nowS: 10.0, inPumpState: true, hasFreshScale: true, rawScaleG: 235.0)
        XCTAssertEqual(it.currentNetG(), 35.0, accuracy: 0.001)
        it.update(nowS: 10.5, inPumpState: false, hasFreshScale: true, rawScaleG: 235.0)
        let afterCup = it.update(nowS: 11.0, inPumpState: false, hasFreshScale: true, rawScaleG: 385.0)
        XCTAssertEqual(afterCup, 35.0, accuracy: 0.01, "放新杯不得把皮重算进液重")
        let afterDrip = it.update(nowS: 11.5, inPumpState: false, hasFreshScale: true, rawScaleG: 388.0)
        XCTAssertEqual(afterDrip, 38.0, accuracy: 0.01)
        let afterIdle = it.update(nowS: 20.0, inPumpState: false, hasFreshScale: true, rawScaleG: 388.0)
        XCTAssertEqual(afterIdle, 0.0, accuracy: 0.001)
    }

    func testFlowLimitDeadbandHoldKeepsFlowSteady() {
        for (mt, gBase, gSlope) in [(9.0, 1.15, 0.15), (10.0, 1.25, 0.15), (8.0, 1.10, 0.10)] {
            var ctl = DualLimitController(mode: .pressure, maxPressureBar: 12.0, maxFlowMlS: 10.0)
            ctl.reset(initialCap: 0)
            var est = PumpFlowEstimator(windowSec: 1.2)
            var pressure = 0.0, vol = 0.0, pCmd = 0.0
            var delayed: [(TimeInterval, Double)] = []
            var lastSent = -99.0, nextTel = 0.0
            var tailFlows: [Double] = [], tailCmds: [Double] = []
            let dt = 0.01
            let steps = Int(25.0 / dt)
            for s in 0..<steps {
                let t = Double(s) * dt
                while !delayed.isEmpty && delayed[0].0 <= t { pCmd = delayed.removeFirst().1 }
                pressure += (pCmd - pressure) / 0.45 * dt
                let g = gBase + gSlope * min(1.0, t / 6.0)
                let q = g * pow(max(0.0, pressure), 0.92)
                vol += q * dt
                if t >= nextTel - 1e-9 { est.addSample(time: t, rawVolumeMl: floor(vol)); nextTel += 0.11 }
                if s % 12 == 0 {
                    let cmd = ctl.tick(mainTarget: mt, limitTarget: 7.0, measuredPressureBar: pressure, measuredFlowMlS: est.latestEstimateMlS, at: t)
                    if t > 12.0 { tailCmds.append(cmd) }
                    if abs(cmd - lastSent) >= 0.099 { delayed.append((t + 0.08, cmd)); lastSent = cmd }
                }
                if t > 12.0 { tailFlows.append(q) }
            }
            let avgQ = tailFlows.reduce(0, +) / Double(tailFlows.count)
            let span = (tailFlows.max() ?? 0) - (tailFlows.min() ?? 0)
            XCTAssertTrue(avgQ > 6.8 && avgQ < 7.3, "mt=\(mt) avgQ=\(avgQ)")
            XCTAssertLessThan(span, 0.3, "mt=\(mt) 死区积分保持后流量波动应 < 0.3，实得 \(span)")
            XCTAssertGreaterThan(tailCmds.min() ?? 0, 3.5)
        }
    }
}
