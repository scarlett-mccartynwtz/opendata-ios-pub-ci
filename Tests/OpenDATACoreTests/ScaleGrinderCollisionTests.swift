import XCTest
@testable import OpenDATACore

final class ScaleGrinderCollisionTests: XCTestCase {
    func testBookooMotto80NeverClassifiedAsScale() {
        XCTAssertNil(DirectScaleClassifier.classify(name: "BOOKOO MT80 1A2B3C4D", serviceUUIDs: ["FFFF"], manufacturerData: nil))
        XCTAssertNil(DirectScaleClassifier.classify(name: "BOOKOO MT80 1A2B3C4D", serviceUUIDs: [], manufacturerData: nil))
        XCTAssertNil(DirectScaleClassifier.classify(name: "bookoo mt80 aabbccdd", serviceUUIDs: ["0xFFFF"], manufacturerData: nil))
        XCTAssertNil(DirectScaleClassifier.classify(name: "MT80-TEST", serviceUUIDs: [], manufacturerData: nil))
        XCTAssertNil(DirectScaleClassifier.classify(name: "BOOKOO Motto80 XXXX", serviceUUIDs: [], manufacturerData: nil))
        XCTAssertNil(DirectScaleClassifier.classify(name: "BGM_001", serviceUUIDs: [], manufacturerData: nil))
        XCTAssertNil(DirectScaleClassifier.classify(name: "Milo-G1", serviceUUIDs: [], manufacturerData: nil))
    }

    func testRealBookooScalesStillRecognized() {
        XCTAssertEqual(DirectScaleClassifier.classify(name: "BOOKOO_SC 294761", serviceUUIDs: ["0FFE"], manufacturerData: nil), .bookoo)
        XCTAssertEqual(DirectScaleClassifier.classify(name: "BOOKOO-MINI", serviceUUIDs: [], manufacturerData: nil), .bookoo)
        XCTAssertEqual(DirectScaleClassifier.classify(name: "BOOKOO", serviceUUIDs: [], manufacturerData: nil), .bookoo)
        XCTAssertEqual(DirectScaleClassifier.classify(name: "OON_SCALE", serviceUUIDs: ["0FFE"], manufacturerData: nil), .bookoo)
        XCTAssertEqual(DirectScaleClassifier.classify(name: "BOOKOO-SCALE-MT80", serviceUUIDs: ["0FFE"], manufacturerData: nil), .bookoo)
    }

    func testFF55BridgeScaleFilterExcludesMT80() {
        XCTAssertFalse(FF55Codec.isScaleName("BOOKOO MT80 1A2B3C4D"))
        XCTAssertFalse(FF55Codec.isScaleName("bookoo mt80 aabbccdd"))
        XCTAssertTrue(FF55Codec.isScaleName("BOOKOO_SC 01"))
        XCTAssertTrue(FF55Codec.isScaleName("TFY_SCALE_9"))
        XCTAssertTrue(FF55Codec.isMotto80GrinderName("BOOKOO MT80 ABCD"))
        XCTAssertFalse(FF55Codec.isMotto80GrinderName("BOOKOO_SC 01"))
    }

    func testFF55BridgeEventsDoNotEmitScaleForMT80() {
        let mt80Frame = FF55Codec.build(cmd: 0x81, payload: Array("BOOKOO MT80 1A2B3C4D".utf8))
        let ev1 = FF55Codec.parseEvent(mt80Frame)
        if case .scaleFound? = ev1 { XCTFail("MT80 emitted as scaleFound!") }
        XCTAssertNil(ev1)

        let scaleFrame = FF55Codec.build(cmd: 0x81, payload: Array("BOOKOO_SC 1234".utf8))
        let ev2 = FF55Codec.parseEvent(scaleFrame)
        guard case .scaleFound(let n)? = ev2 else {
            return XCTFail("Expected scaleFound for real BOOKOO scale, got \(String(describing: ev2))")
        }
        XCTAssertEqual(n, "BOOKOO_SC 1234")
    }


    func testBridgeScaleExpandedWhitelistAndExplicitQueryFrames() {
        XCTAssertTrue(FF55Codec.isScaleName("Acaia Lunar 2025"))
        XCTAssertTrue(FF55Codec.isScaleName("Lunar-1234"))
        XCTAssertTrue(FF55Codec.isScaleName("Timemore-Scale-01"))
        XCTAssertFalse(FF55Codec.isScaleName("BOOKOO MT80 1A2B3C4D"))
        XCTAssertFalse(FF55Codec.isScaleName("BGM_01"))
        XCTAssertFalse(FF55Codec.isScaleName("Milo-Pro"))

        let s1 = [UInt8](FF55Codec.scaleOnlyStatusRequest)
        XCTAssertEqual(s1[4], 0x8B)
        XCTAssertEqual(s1[7], 2)
        let s2 = [UInt8](FF55Codec.scaleOnlyListRequest)
        XCTAssertEqual(s2[4], 0x8C)
        XCTAssertEqual(s2[7], 1)
        // 原 [0] 查询帧字节保持不变
        XCTAssertEqual(FF55Codec.scaleStatusRequest.hexString, "ff55ffff8b000100df")
        XCTAssertEqual(FF55Codec.scaleListRequest.hexString, "ff55ffff8c000100e0")

        // 0x8B [type, connected, name] 解析：type=2 且名字不在旧白名单但属于扩充白名单也能识别
        let nameBytes = Array("Acaia Lunar".utf8)
        let frame = FF55Codec.build(cmd: 0x8B, payload: [2, 1] + nameBytes)
        guard case .scaleStatus(let nm)? = FF55Codec.parseEvent(frame) else {
            return XCTFail("Expected scaleStatus for Acaia Lunar")
        }
        XCTAssertEqual(nm, "Acaia Lunar")
    }
}
