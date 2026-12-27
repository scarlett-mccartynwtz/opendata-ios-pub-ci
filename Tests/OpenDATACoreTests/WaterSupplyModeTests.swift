import XCTest
@testable import OpenDATACore

final class WaterSupplyModeTests: XCTestCase {
    func testSupplyModeTurnsOffWaterAlarmAndSuppressesWaterErrors() {
        XCTAssertTrue(WaterSupplyLogic.isSupplyMode("supply"))
        XCTAssertFalse(WaterSupplyLogic.waterAlarmSwitchValue(supplyModeRaw: "supply"))
        XCTAssertEqual(WaterSupplyLogic.effectiveErrorCode(1, supplyModeRaw: "supply"), 0)
        XCTAssertEqual(WaterSupplyLogic.effectiveErrorCode(8, supplyModeRaw: "supply"), 0)
    }

    func testSupplyModeKeepsNonWaterFaultsProtected() {
        for code in [2, 3, 4, 5, 6, 7, 9, 99] {
            XCTAssertEqual(WaterSupplyLogic.effectiveErrorCode(code, supplyModeRaw: "supply"), code)
        }
    }

    func testTankModeRestoresWaterAlarmAndAllFaults() {
        XCTAssertFalse(WaterSupplyLogic.isSupplyMode("tank"))
        XCTAssertTrue(WaterSupplyLogic.waterAlarmSwitchValue(supplyModeRaw: "tank"))
        XCTAssertEqual(WaterSupplyLogic.effectiveErrorCode(0, supplyModeRaw: "tank"), 0)
        XCTAssertEqual(WaterSupplyLogic.effectiveErrorCode(1, supplyModeRaw: "tank"), 1)
        XCTAssertEqual(WaterSupplyLogic.effectiveErrorCode(8, supplyModeRaw: "tank"), 8)
    }
}
