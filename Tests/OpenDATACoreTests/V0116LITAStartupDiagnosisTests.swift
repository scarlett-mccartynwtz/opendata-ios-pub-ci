import Foundation
import XCTest
@testable import OpenDATACore

final class V0116LITAStartupDiagnosisTests: XCTestCase {
    private func fc05Echo(coil: UInt16, on: Bool) -> Data {
        ModbusCodec.appendCRC([0x01, 0x05, UInt8(coil >> 8), UInt8(coil & 0xFF), on ? 0xFF : 0x00, 0x00])
    }

    private func telemetryFrame(words: [UInt16]) -> Data {
        var body: [UInt8] = [0x01, 0x03, UInt8(words.count * 2)]
        for w in words {
            body.append(UInt8(w >> 8))
            body.append(UInt8(w & 0xFF))
        }
        return ModbusCodec.appendCRC(body)
    }

    func testStaleHalfFrameNeverBlocksSubsequentFrames() {
        var stream = ModbusStreamReassembler()
        let t0 = Date(timeIntervalSince1970: 1000)
        var words = Array(repeating: UInt16(0), count: 20)
        words[1] = 93
        let big = telemetryFrame(words: words) // 45 bytes
        // 第一次只到前 23 字节，后 22 字节在链路上永远丢失
        XCTAssertTrue(stream.push(big.prefix(23), now: t0).isEmpty)
        // 200ms 后来了新响应（OFF echo），此时旧半帧还没超过 250ms，但后面已经躺着完整合法帧——必须立刻跳过重同步解析出来！
        let off = fc05Echo(coil: 150, on: false)
        let t1 = t0.addingTimeInterval(0.20)
        let f1 = stream.push(off, now: t1)
        XCTAssertEqual(f1, [off])

        // 再来一次超过 250ms 完全静默：残余垃圾直接清空，干净解析随后的 45 字节遥测帧
        var stream2 = ModbusStreamReassembler()
        XCTAssertTrue(stream2.push(big.prefix(17), now: t0).isEmpty)
        let t2 = t0.addingTimeInterval(0.30)
        let f2 = stream2.push(big + off, now: t2)
        XCTAssertEqual(f2.count, 2)
        XCTAssertEqual(f2[0], big)
        XCTAssertEqual(f2[1], off)
    }

    func testTelemetryMatchesResponseAllowsEightWordProbe() throws {
        let req8 = try ModbusCodec.readHolding(address: WDG.telemetryBase, count: 8)
        var w8 = Array(repeating: UInt16(0), count: 8)
        w8[1] = 12
        w8[6] = 90
        let resp8 = telemetryFrame(words: w8)
        XCTAssertTrue(ModbusCodec.matchesResponse(resp8, request: req8, expectedFC: 0x03))
        let parsed = try ModbusCodec.parseRegisters(resp8, expectedCount: 8)
        XCTAssertEqual(parsed[1], 12)
        XCTAssertEqual(parsed[6], 90)

        let req20 = try ModbusCodec.readHolding(address: WDG.telemetryBase, count: 20)
        XCTAssertTrue(ModbusCodec.matchesResponse(telemetryFrame(words: Array(repeating: 0, count: 22)), request: req20, expectedFC: 0x03))
        XCTAssertTrue(ModbusCodec.matchesResponse(telemetryFrame(words: Array(repeating: 0, count: 20)), request: req20, expectedFC: 0x03))
        XCTAssertFalse(ModbusCodec.matchesResponse(resp8, request: req20, expectedFC: 0x03))
    }

    func testClockResetFromHighBaseStillConfirmsMotion() {
        // 上杯冻结残值 14.8s（raw 148）；本杯清零重计，相邻两拍探针读到 raw 1 -> raw 2（即截图中的 0.9->0.1 类清零场景）：
        // 旧基准比较 now(0.1) < base(14.8) 必判 false；新相邻增量比较必须判 true！
        XCTAssertTrue(LITAControlPolicy.litaClockAdvancing(prevRaw: 1, nowRaw: 2))
        XCTAssertFalse(LITAControlPolicy.litaClockAdvancing(prevRaw: 9, nowRaw: 1)) // 刚清零那一拍先不确认，等下一拍递增确认
        XCTAssertTrue(LITAControlPolicy.litaProbeMotionConfirmed(
            status: .idle, prevClockRaw: 1, nowClockRaw: 2,
            pressureBar: 0.0, nowVolumeMl: 0, baseVolumeMl: 0, expectedFree: false
        ))
        // 0.1 秒点动后停住：raw 冻在 1 不变（相邻两拍 1 -> 1），压力水量全 0，绝不能误判运行
        XCTAssertFalse(LITAControlPolicy.litaProbeMotionConfirmed(
            status: .idle, prevClockRaw: 1, nowClockRaw: 1,
            pressureBar: 0.0, nowVolumeMl: 0, baseVolumeMl: 0, expectedFree: true
        ))
    }

    func testRetryIdleChecksCurrentStabilityNotSessionBase() {
        // 上一发让机器从冻结残值 9 跑到 14 后自停：相邻两拍 14 -> 14 已冻结、压力 1.2 bar（≤4）、水量没涨 -> 允许换脉宽补试
        XCTAssertTrue(LITAControlPolicy.litaProbeConfirmedIdle(
            status: .idle, prevClockRaw: 14, nowClockRaw: 14,
            prevVolumeMl: 0, nowVolumeMl: 0, pressureBar: 1.2, errorCode: 0
        ))
        // 若相邻两拍计时还在涨（14 -> 15），说明机器仍在运行，坚决不补发 toggle
        XCTAssertFalse(LITAControlPolicy.litaProbeConfirmedIdle(
            status: .idle, prevClockRaw: 14, nowClockRaw: 15,
            prevVolumeMl: 0, nowVolumeMl: 0, pressureBar: 0, errorCode: 0
        ))
        // 超硬残压 4.5 bar 或有报警则不允许补试
        XCTAssertFalse(LITAControlPolicy.litaProbeConfirmedIdle(
            status: .idle, prevClockRaw: 14, nowClockRaw: 14,
            prevVolumeMl: 0, nowVolumeMl: 0, pressureBar: 4.5, errorCode: 0
        ))
        XCTAssertFalse(LITAControlPolicy.litaProbeConfirmedIdle(
            status: .idle, prevClockRaw: 14, nowClockRaw: 14,
            prevVolumeMl: 0, nowVolumeMl: 0, pressureBar: 0, errorCode: 4
        ))
    }
}
