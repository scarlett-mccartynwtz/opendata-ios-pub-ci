import XCTest
@testable import OpenDATACore

final class PressureRampTests: XCTestCase {
    func testDefaultIsOneToNineInFiveSecondsRising() {
        let c = PressureRampConfig()
        XCTAssertEqual(c.startBar, 1.0, accuracy: 0.0001)
        XCTAssertEqual(c.targetBar, 9.0, accuracy: 0.0001)
        XCTAssertEqual(c.durationSec, 5.0, accuracy: 0.0001)
        XCTAssertTrue(c.isRising)
        XCTAssertEqual(c.directionLabel, "升压")
    }

    func testLinearRisingInterpolationAndHoldAfterDuration() {
        let c = PressureRampConfig(startBar: 1, targetBar: 9, durationSec: 5)
        XCTAssertEqual(c.targetBar(at: -1), 1.0, accuracy: 0.0001)
        XCTAssertEqual(c.targetBar(at: 0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(c.targetBar(at: 2.5), 5.0, accuracy: 0.0001)
        XCTAssertEqual(c.targetBar(at: 5), 9.0, accuracy: 0.0001)
        XCTAssertEqual(c.targetBar(at: 30), 9.0, accuracy: 0.0001)
    }

    func testLinearFallingRamp() {
        let c = PressureRampConfig(startBar: 9, targetBar: 4, durationSec: 10)
        XCTAssertFalse(c.isRising)
        XCTAssertEqual(c.directionLabel, "降压")
        XCTAssertEqual(c.targetBar(at: 5), 6.5, accuracy: 0.0001)
        XCTAssertEqual(c.targetBar(at: 10), 4.0, accuracy: 0.0001)
    }

    func testTenSecondPresetReachesNineAtTen() {
        let c = PressureRampConfig.preset10s
        XCTAssertEqual(c.targetBar(at: 5), 5.0, accuracy: 0.0001)
        XCTAssertEqual(c.targetBar(at: 10), 9.0, accuracy: 0.0001)
    }

    func testNormalizationClampsDurationAndMaxPressure() {
        let tooLong = PressureRampConfig(startBar: -2, targetBar: 15, durationSec: 200).normalized(maxPressureBar: 9)
        XCTAssertEqual(tooLong.startBar, 0.0, accuracy: 0.0001)
        XCTAssertEqual(tooLong.targetBar, 9.0, accuracy: 0.0001)
        XCTAssertEqual(tooLong.durationSec, 50.0, accuracy: 0.0001)
        let tooShort = PressureRampConfig(startBar: 2, targetBar: 6, durationSec: 0.2).normalized(maxPressureBar: 12)
        XCTAssertEqual(tooShort.durationSec, 1.0, accuracy: 0.0001)
    }

    func testNormalizationRoundsHalfSecondsAndTenthsBar() {
        let c = PressureRampConfig(startBar: 1.24, targetBar: 8.76, durationSec: 5.26).normalized(maxPressureBar: 12)
        XCTAssertEqual(c.startBar, 1.2, accuracy: 0.0001)
        XCTAssertEqual(c.targetBar, 8.8, accuracy: 0.0001)
        XCTAssertEqual(c.durationSec, 5.5, accuracy: 0.0001)
    }

    func testSummaryTextFormatsCleanly() {
        XCTAssertTrue(PressureRampConfig(startBar: 1, targetBar: 9, durationSec: 5).summaryText.contains("1.0→9.0 bar · 5秒"))
        XCTAssertTrue(PressureRampConfig(startBar: 1, targetBar: 9, durationSec: 5.5).summaryText.contains("5.5秒"))
        XCTAssertEqual(PressureRampConfig(startBar: 1, targetBar: 9, durationSec: 5).shortSummaryText, "1.0→9.0 · 5s")
    }

    func testPhaseActiveFlags() {
        XCTAssertFalse(PressureRampPhase.off.isActive)
        XCTAssertFalse(PressureRampPhase.armed.isActive)
        XCTAssertTrue(PressureRampPhase.ramping.isActive)
        XCTAssertTrue(PressureRampPhase.holding.isActive)
    }
}
