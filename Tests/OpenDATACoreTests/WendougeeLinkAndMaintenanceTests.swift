import XCTest
@testable import OpenDATACore

final class WendougeeLinkAndMaintenanceTests: XCTestCase {
    func testDiscoveryRecognizesWDGAndWendougeeAndRejectsScales() {
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: "WDG_Data_004706"))
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: "wdg_data_a1b2c3"))
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: "Wendougee_AABBCCDDEEFF"))
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: "LITA_BA_010203040506"))
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: nil, advertisedServices: [WDG.serviceUUID]))

        XCTAssertFalse(WendougeeDiscovery.isCandidate(name: "BOOKOO_SCALE_01"))
        XCTAssertFalse(WendougeeDiscovery.isCandidate(name: "BGM_Grinder_01"))
        XCTAssertFalse(WendougeeDiscovery.isCandidate(name: "Milo_M1"))
        XCTAssertFalse(WendougeeDiscovery.isCandidate(name: "My Headphones"))
        XCTAssertFalse(WendougeeDiscovery.isCandidate(name: ""))
        XCTAssertFalse(WendougeeDiscovery.isCandidate(name: nil))

        XCTAssertEqual(WendougeeDiscovery.macSuffix("Wendougee_AABBCCDDEEFF"), "AA:BB:CC:DD:EE:FF")
        XCTAssertNil(WendougeeDiscovery.macSuffix("WDG_Data_Short"))
        XCTAssertEqual(WendougeeDiscovery.modelLabel("LITA_BA_ABCDEF012345"), "LITA BA")
        XCTAssertEqual(WendougeeDiscovery.modelLabel("WDG_Data_004706"), "DATA-S")
    }

    func testTelemetryMatchAccepts20And22WordsButRejectsWrongLength() throws {
        let req20 = try ModbusCodec.readHolding(address: WDG.telemetryBase, count: 20)
        // 20 words -> 40 byte payload
        var body20: [UInt8] = [1, 0x03, 40]
        body20 += Array(repeating: 0, count: 40)
        let f20 = ModbusCodec.appendCRC(body20)
        XCTAssertTrue(ModbusCodec.matchesResponse(f20, request: req20, expectedFC: 0x03))

        // Even when asking 20, firmware may return extended 22 words (44 bytes)
        var body22: [UInt8] = [1, 0x03, 44]
        body22 += Array(repeating: 0, count: 44)
        let f22 = ModbusCodec.appendCRC(body22)
        XCTAssertTrue(ModbusCodec.matchesResponse(f22, request: req20, expectedFC: 0x03))

        // Wrong unrelated byte count should not match
        var bodyBad: [UInt8] = [1, 0x03, 10]
        bodyBad += Array(repeating: 0, count: 10)
        let fBad = ModbusCodec.appendCRC(bodyBad)
        XCTAssertFalse(ModbusCodec.matchesResponse(fBad, request: req20, expectedFC: 0x03))

        // Config read should still strictly match requested count
        let reqCfg = try ModbusCodec.readHolding(address: 0, count: 37)
        XCTAssertTrue(ModbusCodec.matchesResponse(try makeRegResp(37), request: reqCfg, expectedFC: 0x03))
        XCTAssertFalse(ModbusCodec.matchesResponse(f20, request: reqCfg, expectedFC: 0x03))
    }

    func testModbusExceptionFrameIsMatchedAndThrown() throws {
        let req = try ModbusCodec.writeRegisters(address: 396, values: [0])
        let exc = ModbusCodec.appendCRC([1, 0x90, 0x01]) // 0x10 | 0x80 = 0x90, exception 1
        XCTAssertTrue(ModbusCodec.matchesResponse(exc, request: req, expectedFC: 0x10))
        XCTAssertThrowsError(try ModbusCodec.validateFrame(exc)) { err in
            XCTAssertEqual(err as? ModbusProtocolError, .modbusException(1))
        }
        // FC10 write single register frame is 11 bytes (count=1, byteCount=2)
        XCTAssertEqual(req.count, 11)
        XCTAssertEqual([UInt8](req)[1], 0x10)
        let regs = try ModbusCodec.parseRegisters(try makeRegResp(1), expectedCount: 1)
        XCTAssertEqual(regs, [0])
    }

    func testCleaningRegisterEncodingAndValidation() {
        XCTAssertEqual(CleaningProgramLogic.registerValues(timeS: 4.0, standbyS: 0.0, count: 1), [40, 0, 1])
        XCTAssertEqual(CleaningProgramLogic.registerValues(timeS: 10.0, standbyS: 10.0, count: 5), [100, 100, 5])
        XCTAssertNil(CleaningProgramLogic.validationMessage(timeS: 5, standbyS: 0, count: 3))
        XCTAssertNotNil(CleaningProgramLogic.validationMessage(timeS: 0, standbyS: 0, count: 3))
        XCTAssertNotNil(CleaningProgramLogic.validationMessage(timeS: 5, standbyS: -1, count: 3))
        XCTAssertNotNil(CleaningProgramLogic.validationMessage(timeS: 5, standbyS: 5, count: 11))
    }

    func testMaintenanceReminderRulesMatchGeeFlow() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 10))!
        let tenDaysAgo = cal.date(byAdding: .day, value: -10, to: now)!

        // Never cleaned -> not due immediately
        XCTAssertEqual(MaintenanceReminderLogic.daysRemaining(lastDone: nil, intervalDays: 30, now: now, calendar: cal), 30)

        // 10 days ago with 10-day interval -> due today (0)
        XCTAssertEqual(MaintenanceReminderLogic.daysRemaining(lastDone: tenDaysAgo, intervalDays: 10, now: now, calendar: cal), 0)
        // 10 days ago with 7-day interval -> overdue 3 days (-3)
        XCTAssertEqual(MaintenanceReminderLogic.daysRemaining(lastDone: tenDaysAgo, intervalDays: 7, now: now, calendar: cal), -3)

        // Deep cleaning reschedules BOTH daily and deep; daily only reschedules daily
        let both = MaintenanceReminderLogic.applyCleaning(kind: "deep", lastDaily: tenDaysAgo, lastDeep: tenDaysAgo, now: now)
        XCTAssertEqual(both.daily, now)
        XCTAssertEqual(both.deep, now)

        let dailyOnly = MaintenanceReminderLogic.applyCleaning(kind: "daily", lastDaily: tenDaysAgo, lastDeep: tenDaysAgo, now: now)
        XCTAssertEqual(dailyOnly.daily, now)
        XCTAssertEqual(dailyOnly.deep, tenDaysAgo)
    }

    func testMaintenanceLogEntryCodableRoundTrip() throws {
        let e = MaintenanceLogEntry(kind: "deep", timeS: 10, standbyS: 10, count: 5, note: "盲碗+清洁粉")
        let d = try JSONEncoder().encode(e)
        let dec = try JSONDecoder().decode(MaintenanceLogEntry.self, from: d)
        XCTAssertEqual(e, dec)
        XCTAssertEqual(dec.kindLabel, "深度清洁（反冲洗）")
    }

    private func makeRegResp(_ count: Int) throws -> Data {
        var b: [UInt8] = [1, 0x03, UInt8(count * 2)]
        b += Array(repeating: 0, count: count * 2)
        return ModbusCodec.appendCRC(b)
    }
}
