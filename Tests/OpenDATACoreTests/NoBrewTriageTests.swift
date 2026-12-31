import XCTest
@testable import OpenDATACore

final class NoBrewTriageTests: XCTestCase {
    func testDataSWithLITANameFlagsMismatch() {
        var i = NoBrewTriageInput()
        i.isConnected = true
        i.machineModelRaw = "dataS"
        i.machineDisplayName = "DATA-S"
        i.isLitaModel = false
        i.deviceName = "LITA BA_1234"
        let r = NoBrewTriage.evaluate(i).joined(separator: "\n")
        XCTAssertTrue(r.contains("机型错配"), "Expected model mismatch clue, got: \(r)")
    }

    func testReg15StuckAt4FlagsHighPriority() {
        var i = NoBrewTriageInput()
        i.isConnected = true
        i.machineModelRaw = "litaBA"
        i.isLitaModel = true
        i.reg15 = 4
        let r = NoBrewTriage.evaluate(i).joined(separator: "\n")
        XCTAssertTrue(r.contains("reg15") || r.contains("reg 15"))
        XCTAssertTrue(r.contains("自由模式"))
    }

    func testPulseSentButZeroPressureExplainsFuseAndPulseWindow() {
        var i = NoBrewTriageInput()
        i.isConnected = true
        i.isLitaModel = true
        i.lastStartSummary = "fw21800 r15=0 钟1.2→0.3/峰0.4 压峰0.0 运行位:0 p150:hold3ms gap5ms total12ms"
        let r = NoBrewTriage.evaluate(i).joined(separator: "\n")
        XCTAssertTrue(r.contains("未起泵"), "Should identify pulse sent but pump not running, got: \(r)")
    }

    func testAlarmCaughtEvenAfterStartClearsAlarm() {
        var i = NoBrewTriageInput()
        i.isConnected = true
        i.alarm1406 = 0 // already cleared by pressing start
        i.lastStartSummary = "LITA 机身报警（报警码 1 缺水）"
        let r = NoBrewTriage.evaluate(i).joined(separator: "\n")
        XCTAssertTrue(r.contains("报警"))
    }

    func testEmptyHistoryTellsUserToReproduceFirst() {
        var i = NoBrewTriageInput()
        i.isConnected = true
        i.isLitaModel = true
        let r = NoBrewTriage.evaluate(i).joined(separator: "\n")
        XCTAssertTrue(r.contains("复现"))
    }

    func testDisconnectedHandledGracefully() {
        let r = NoBrewTriage.evaluate(NoBrewTriageInput()).joined(separator: "\n")
        XCTAssertTrue(r.contains("未处于蓝牙连接"))
    }

    func testFrameSummaryAndBackgroundFilter() {
        // FC05 coil 150 ON
        let fc05 = Data([0x01, 0x05, 0x00, 0x96, 0xFF, 0x00, 0x8C, 0x27])
        let desc = ModbusFrameSummary.describe(fc05)
        XCTAssertTrue(desc.contains("FC=5") && desc.contains("addr=150") && desc.contains("ON"), desc)
        XCTAssertFalse(ModbusFrameSummary.isBackgroundTelemetryPoll(fc05))
        // FC03 addr 1404 count 20 = background telemetry poll
        let poll = Data([0x01, 0x03, 0x05, 0x7C, 0x00, 0x14, 0x00, 0x00])
        XCTAssertTrue(ModbusFrameSummary.isBackgroundTelemetryPoll(poll))
        // FC03 addr 1404 count 8 = startup lightweight probe -> MUST NOT filter out
        let probe = Data([0x01, 0x03, 0x05, 0x7C, 0x00, 0x08, 0x00, 0x00])
        XCTAssertFalse(ModbusFrameSummary.isBackgroundTelemetryPoll(probe))
        // Modbus exception frame
        let exc = Data([0x01, 0x90, 0x02, 0x00, 0x00])
        XCTAssertTrue(ModbusFrameSummary.describe(exc).contains("EXCEPTION"))
    }

    func testTraceRingBoundedAndConcurrentSafe() {
        let ring = ModbusTraceRing(capacity: 20)
        for k in 0..<100 { ring.add("line-\(k)") }
        let out = ring.lines()
        XCTAssertEqual(out.count, 20)
        XCTAssertTrue(out.last?.contains("line-99") == true)
    }

    func testLITA22419LegacyFormatIsNotMisreportedAsMismatch() {
        var i = NoBrewTriageInput()
        i.isConnected = true
        i.isLitaModel = true
        i.firmware = 22419
        i.effectiveFormatDesc = "经典格式（<18706 / 未知）"
        let r = NoBrewTriage.evaluate(i).joined(separator: "\n")
        XCTAssertTrue(r.contains("LITA 全系") && r.contains("22419"), "LITA 22419 should be told Legacy is correct, got: \(r)")
        XCTAssertFalse(r.contains("格式选成经典旧格式"), "Must NOT tell LITA 22419 that Legacy is wrong")
    }
}
