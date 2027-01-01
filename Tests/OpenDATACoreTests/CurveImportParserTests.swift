import XCTest
@testable import OpenDATACore

final class CurveImportParserTests: XCTestCase {

    private func basicEnvelope(name: String = "经典意式") -> String {
        """
        {
          "format": "OpenDATA.Profile",
          "version": 1,
          "profile": {
            "id": "11111111-2222-3333-4444-555555555555",
            "name": "\(name)",
            "notes": "预浸后变压",
            "roastTag": "中深烘",
            "brewTempC": 92,
            "finishKind": "weight",
            "finishValue": 36,
            "autoLink": false,
            "isAI": false,
            "updatedAt": "2026-12-31T12:30:00Z",
            "stages": [
              {"id":"00000000-0000-0000-0000-000000000001","label":"预浸","duration":6,"priority":"pressure","pressure":3.0,"flow":0,"waitAfter":5},
              {"id":"00000000-0000-0000-0000-000000000002","label":"主萃","duration":20,"priority":"pressure","pressure":9.0,"flow":0,"waitAfter":0}
            ]
          }
        }
        """
    }

    func testEnvelopeWithIsoDateAndMissingOptionalNonCriticalFields() {
        let p = CurveImportParser.preview(from: basicEnvelope(name: "哥伦比亚SOE"))
        XCTAssertNil(p.parseError)
        XCTAssertEqual(p.candidates.count, 1)
        XCTAssertEqual(p.candidates.first?.profile.name, "哥伦比亚SOE")
        XCTAssertEqual(p.candidates.first?.profile.brewTempC, 92)
        XCTAssertEqual(p.candidates.first?.profile.finishValue, 36)
        XCTAssertEqual(p.candidates.first?.profile.stages.count, 2)
    }

    func testBareProfileMissingNonCriticalKeysDecodes() {
        // 旧 Codable 必挂：缺少 notes / roastTag / finishValue / autoLink / isAI / updatedAt 多个非可选字段
        let json = """
        {"name":"精简曲线","brewTempC":90,"stages":[{"label":"A","duration":12,"priority":"flow","flow":4.5}]}
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertNil(p.parseError)
        XCTAssertEqual(p.candidates.count, 1)
        guard let prof = p.candidates.first?.profile else {
            XCTFail("应解析出候选曲线")
            return
        }
        XCTAssertEqual(prof.name, "精简曲线")
        XCTAssertEqual(prof.stages.first?.priority, .flow)
    }

    func testBomMarkdownAndChatWrapperAndCurlyQuotes() {
        let messy = "\u{FEFF}群友说这个好喝：\n```json\n" + basicEnvelope(name: "耶加雪菲") + "\n```\n磨细两格"
        let p1 = CurveImportParser.preview(from: messy)
        XCTAssertNil(p1.parseError)
        XCTAssertEqual(p1.candidates.first?.profile.name, "耶加雪菲")

        let curly = "{\"name\":\"弯引号曲线\",\"stages\":[{\"label\":\"段1\",\"duration\":10,\"pressure\":6.0}]}"
            .replacingOccurrences(of: "\"", with: "“")
        let p2 = CurveImportParser.preview(from: curly)
        XCTAssertNil(p2.parseError)
        XCTAssertEqual(p2.candidates.first?.profile.name, "弯引号曲线")
    }

    func testArrayAndBackupExtraction() {
        let bare = """
{"name":"裸曲线","brewTempC":90,"stages":[{"label":"A","duration":10,"priority":"pressure","pressure":7.0}]}
"""
        let arr = "[" + basicEnvelope(name: "信封曲线") + "," + bare + "]"
        let pa = CurveImportParser.preview(from: arr)
        XCTAssertNil(pa.parseError)
        XCTAssertEqual(pa.candidates.count, 2)

        let backup = """
        {"format":"OpenDATA.Backup","version":1,"profiles":[\(bare)],"beans":[{"name":"豆A"}],"shots":[]}
        """
        let pb = CurveImportParser.preview(from: backup)
        XCTAssertNil(pb.parseError)
        XCTAssertTrue(pb.isFullBackup)
        XCTAssertEqual(pb.candidates.count, 1)
        XCTAssertEqual(pb.candidates.first?.profile.name, "裸曲线")
    }

    func testAliasesAndHandBrewFieldsPreserved() {
        let json = """
        {
          "name":"手冲三段","isPourOverSeq":true,"pourOverMode":"machine","roastTag":"浅烘","brewTempC":93,"totalWaterMl":225,
          "stages":[
            {"label":"闷蒸","durationS":20,"pressureBar":2.5,"tempC":93,"targetWaterMl":45,"soak":0},
            {"label":"二段","duration":25,"flowMlPerSec":4.2,"soak":10,"tempC":92,"targetWaterMl":90},
            {"label":"三段","duration":30,"priority":"flow","flow":4.0,"tempC":91,"targetWaterMl":90}
          ]
        }
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertNil(p.parseError)
        XCTAssertEqual(p.candidates.count, 1)
        let prof = p.candidates[0].profile
        XCTAssertEqual(prof.isPourOverSeq, true)
        XCTAssertEqual(prof.pourOverMode, "machine")
        XCTAssertEqual(prof.stages[1].flow, 4.2, accuracy: 0.001)
        XCTAssertEqual(prof.stages[1].waitAfter, 10)
        XCTAssertEqual(prof.stages[1].tempC, 92)
        XCTAssertEqual(prof.stages[1].targetWaterMl, 90)
        XCTAssertEqual(prof.totalWaterMl, 225)
        XCTAssertTrue(ProfileCompiler.validationErrors(prof).isEmpty)
    }

    func testOutOfRangeVolumeAndFlowClampedInsteadOfRejected() {
        let json = """
        {"name":"美式长萃","finishKind":"volume","finishValue":320,
         "stages":[
           {"label":"前段","duration":10,"priority":"flow","flow":13.5},
           {"label":"后段","duration":15,"priority":"flow","flow":4.0}
         ]}
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertNil(p.parseError)
        XCTAssertEqual(p.candidates.count, 1)
        let prof = p.candidates[0].profile
        XCTAssertEqual(prof.finishValue, 250.0, accuracy: 0.001)
        XCTAssertEqual(prof.stages[0].flow, 10.0, accuracy: 0.001)
        XCTAssertTrue(ProfileCompiler.validationErrors(prof).isEmpty)
    }

    func testAndroidNumericUpdatedAtStillKeepsSeqAndRampFields() {
        // 安卓导出的数字秒 updatedAt 会让旧 iOS .iso8601 Codable 解码失败并丢掉手冲/斜坡字段
        let json = """
        {
          "name":"安卓手冲曲线","isPourOverSeq":true,"brewTempC":92,"finishKind":"weight","finishValue":36,
          "updatedAt": 1767200000.5,
          "stages":[
            {"label":"段1","duration":10,"priority":"pressure","pressure":5.0,"waitAfter":4,"tempC":92,"targetWaterMl":60,"pressureRampEnabled":true,"pressureRampStartBar":2.0},
            {"label":"段2","duration":20,"priority":"pressure","pressure":8.0,"tempC":91,"targetWaterMl":120}
          ]
        }
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertNil(p.parseError)
        let prof = p.candidates[0].profile
        XCTAssertEqual(prof.isPourOverSeq, true)
        XCTAssertEqual(prof.stages[0].pressureRampEnabled, true)
        XCTAssertEqual(prof.stages[0].pressureRampStartBar, 2.0)
        XCTAssertEqual(prof.stages[1].targetWaterMl, 120)
    }

    func testFreehandRecordingOnlyBuildsLosslessCurve() {
        var pts: [String] = []
        for i in 0..<80 {
            pts.append("{\"tMs\":\(i * 500),\"pressure\":\(3.0 + Double(i % 10) * 0.4),\"flow\":2.0,\"volumeMl\":\(i),\"weightG\":\(i)}")
        }
        let json = "{\"name\":\"手滑曲线\",\"finishKind\":\"weight\",\"finishValue\":36,\"recording\":{\"mode\":\"pressure\",\"points\":[\(pts.joined(separator: ","))]}}"
        let p = CurveImportParser.preview(from: json)
        XCTAssertNil(p.parseError)
        XCTAssertEqual(p.candidates.count, 1)
        let prof = p.candidates[0].profile
        XCTAssertTrue(prof.stages.count >= 4 || prof.usesRecordingCurve)
        XCTAssertTrue(ProfileCompiler.validationErrors(prof).isEmpty)
    }

    func testMixedPriorityWithStageWeightUnifies() {
        let json = """
        {"name":"混控液重曲线","stages":[
          {"label":"压段","duration":15,"priority":"pressure","pressure":8.0,"stageWeightG":25},
          {"label":"流段","duration":15,"priority":"flow","flow":3.0,"stageWeightG":20}
        ]}
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertNil(p.parseError)
        XCTAssertEqual(p.candidates.count, 1)
        XCTAssertTrue(ProfileCompiler.validationErrors(p.candidates[0].profile).isEmpty)
    }

    func testNonCurveJSONGivesFriendlyError() {
        let p = CurveImportParser.preview(from: "{\"hello\":\"world\"}")
        XCTAssertEqual(p.candidates.count, 0)
        XCTAssertNotNil(p.parseError)
    }

    func testTrailingCommasTolerated() {
        let json = """
        {"name":"尾随逗号","stages":[{"label":"段1","duration":10,"pressure":6.0,},],}
        """
        let p = CurveImportParser.preview(from: json)
        XCTAssertNil(p.parseError)
        XCTAssertEqual(p.candidates.first?.profile.name, "尾随逗号")
    }

    func testMultipleMarkdownCodeBlocksAllExtracted() {
        let c1 = basicEnvelope(name: "第一段")
        let c2 = basicEnvelope(name: "第二段")
        let text = "看看这两个：\n```json\n\(c1)\n```\n还有这个：\n```json\n\(c2),\n```\n多谢"
        let p = CurveImportParser.preview(from: text)
        XCTAssertNil(p.parseError)
        XCTAssertEqual(p.candidates.count, 2)
        XCTAssertEqual(p.candidates[0].profile.name, "第一段")
        XCTAssertEqual(p.candidates[1].profile.name, "第二段")
    }
}
