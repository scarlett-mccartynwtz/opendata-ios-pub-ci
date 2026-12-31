import XCTest
@testable import OpenDATACore

final class WendougeeMachineModelTests: XCTestCase {
    func testUserSelectableIncludesDomesticAndHotWaterModels() {
        XCTAssertEqual(WendougeeMachineModel.userSelectable, [.dataS, .litaBA, .litaBR, .litaLA, .litaLR])
        XCTAssertTrue(WendougeeMachineModel.userSelectable.contains(.litaLA))
        XCTAssertTrue(WendougeeMachineModel.userSelectable.contains(.litaLR))
        XCTAssertEqual(WendougeeMachineModel.litaLA.pickerLabel, "LITA LA（双泵·带热水）")
        XCTAssertEqual(WendougeeMachineModel.litaLR.pickerLabel, "LITA LR（单泵·带热水）")
    }

    func testExplicitNameInferenceAndAmbiguousWDG() {
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "LITA_BA_54F300112233"), .litaBA)
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "LITA BA_L2K10999P0254_54FE"), .litaBA)
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "LITA-BR-54F300112233"), .litaBR)
        XCTAssertEqual(WendougeeMachineModel.infer(explicitFrom: "Wendougee DATA-S V200"), .dataS)
        // WDG_Data_ 也可能是 LITA BA/BR 广播名，绝不能直接推断成 DATA-S
        XCTAssertNil(WendougeeMachineModel.infer(explicitFrom: "WDG_Data_004706"))
        XCTAssertNil(WendougeeMachineModel.infer(explicitFrom: "Wendougee_AABBCCDDEEFF"))
        XCTAssertNil(WendougeeMachineModel.infer(explicitFrom: "LITA_54F300112233"))

        let d = WendougeeMachineModel.suggested(peripheralID: "U1", name: "WDG_Data_004706A1B2C3")
        XCTAssertEqual(d.model, .dataS)
        XCTAssertTrue(d.isUncertain)
        let l = WendougeeMachineModel.suggested(peripheralID: "U2", name: "LITA_BA_ABCDEF012345")
        XCTAssertEqual(l.model, .litaBA)
        XCTAssertFalse(l.isUncertain)
        let m = WendougeeMachineModel.suggested(peripheralID: "U1", name: "WDG_Data_004706A1B2C3", rememberedRaw: "litaBR")
        XCTAssertEqual(m.model, .litaBR)
        XCTAssertFalse(m.isUncertain)
    }

    func testDiscoveryIncludesAllLitaFormsAndExcludesAccessories() {
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: "LITA_BA_010203040506"))
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: "LITA_BR_0011"))
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: "LITA BA_54FE12"))
        XCTAssertTrue(WendougeeDiscovery.isCandidate(name: "WDG_Data_004706A1B2C3"))
        XCTAssertFalse(WendougeeDiscovery.isCandidate(name: "BOOKOO_SCALE_01"))
        XCTAssertFalse(WendougeeDiscovery.isCandidate(name: "BGM_Motto_01"))
    }

    func testCapabilityMatrix() {
        let dataNew = WendougeeModelCapabilities(model: .dataS, firmwareVersion: 18706)
        XCTAssertTrue(dataNew.supportsFlowControl)
        XCTAssertFalse(dataNew.supportsHotWater)
        XCTAssertFalse(dataNew.supportsAgileRing)
        XCTAssertEqual(dataNew.profileFormat(), .packed)

        let dataOld = WendougeeModelCapabilities(model: .dataS, firmwareVersion: 18705)
        XCTAssertEqual(dataOld.profileFormat(), .legacy)

        // 即便误把覆盖开关选成 packed，LITA 也强制 legacy
        let baHighFw = WendougeeModelCapabilities(model: .litaBA, firmwareVersion: 20000)
        XCTAssertTrue(baHighFw.supportsFlowControl)
        XCTAssertFalse(baHighFw.supportsHotWater)
        XCTAssertTrue(baHighFw.supportsAgileRing)
        XCTAssertEqual(baHighFw.profileFormat(overrideRaw: "packed"), .legacy)

        let baLowFw = WendougeeModelCapabilities(model: .litaBA, firmwareVersion: 211)
        XCTAssertFalse(baLowFw.supportsAgileRing)

        let brHighFw = WendougeeModelCapabilities(model: .litaBR, firmwareVersion: 212)
        XCTAssertFalse(brHighFw.supportsFlowControl)
        XCTAssertTrue(brHighFw.supportsPressureControl)
        XCTAssertTrue(brHighFw.supportsAgileRing)
        XCTAssertFalse(brHighFw.supportsHotWater)
        XCTAssertEqual(brHighFw.profileFormat(), .legacy)

        let brUnknownFw = WendougeeModelCapabilities(model: .litaBR, firmwareVersion: nil)
        XCTAssertFalse(brUnknownFw.supportsAgileRing)
    }

    func testProfileGatingOnSinglePumpBR() {
        let caps = WendougeeModelCapabilities(model: .litaBR, firmwareVersion: 212)
        let pStage = BrewStage(label: "萃取", duration: 20, priority: .pressure, pressure: 9.0, flow: 0, waitAfter: 0)
        let pOnly = BrewProfile(name: "恒压", brewTempC: 93, finishKind: .weight, finishValue: 36, stages: [pStage])
        XCTAssertNil(caps.profileBlocker(pOnly))

        let fStage = BrewStage(label: "变流", duration: 15, priority: .flow, pressure: 0, flow: 4.0, waitAfter: 0)
        let withFlow = BrewProfile(name: "变压变流", brewTempC: 93, finishKind: .weight, finishValue: 36, stages: [pStage, fStage])
        XCTAssertNotNil(caps.profileBlocker(withFlow))
        XCTAssertNil(WendougeeModelCapabilities(model: .dataS, firmwareVersion: 18800).profileBlocker(withFlow))
        XCTAssertNil(WendougeeModelCapabilities(model: .litaBA, firmwareVersion: 200).profileBlocker(withFlow))

        var rec = FreeCurveRecording(mode: .flow, points: (0..<10).map {
            FreeCurvePoint(tMs: $0 * 1000, pressure: 9, flow: 3, volumeMl: Double($0) * 3, weightG: Double($0) * 3)
        })
        var recProfile = BrewProfile(name: "流量轨迹", brewTempC: 92, finishKind: .weight, finishValue: 30, stages: [], recording: rec)
        XCTAssertNotNil(caps.profileBlocker(recProfile))
        rec.mode = .pressure
        recProfile.recording = rec
        XCTAssertNil(caps.profileBlocker(recProfile))

        let seq = BrewProfile(name: "手冲", brewTempC: 92, finishKind: .volume, finishValue: 120, stages: [pStage], isPourOverSeq: true, pourOverMode: "machine")
        XCTAssertNotNil(caps.profileBlocker(seq))
    }

    func testHeroAssetAndLabels() {
        XCTAssertEqual(WendougeeMachineModel.dataS.heroImageAssetName, "data_machine")
        XCTAssertEqual(WendougeeMachineModel.litaBA.heroImageAssetName, "lita_machine")
        XCTAssertEqual(WendougeeMachineModel.litaBR.heroImageAssetName, "lita_machine")
        XCTAssertEqual(WendougeeMachineModel.dataS.shortBadge, "DATA")
        XCTAssertEqual(WendougeeMachineModel.litaBA.shortBadge, "LITA")
        XCTAssertEqual(WendougeeMachineModel.litaBR.aiCapsuleTitle, "LITA.AI ↗")
    }

    func testMemoryPersistsByPeripheralAndMAC() throws {
        let suite = "WendougeeMachineModelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        WendougeeMachineMemory.remember(.litaBA, peripheralID: "UUID-1", name: "WDG_Data_004706A1B2C3", defaults: defaults)
        XCTAssertEqual(WendougeeMachineMemory.rememberedModel(peripheralID: "UUID-OTHER", name: "WDG_Data_004706A1B2C3", defaults: defaults), .litaBA)
        XCTAssertEqual(WendougeeMachineMemory.lastModel(defaults: defaults), .litaBA)
        XCTAssertNil(WendougeeMachineMemory.rememberedModel(peripheralID: "UUID-2", name: "WDG_Data_004706A1B2C4", defaults: defaults))
    }
}
