import XCTest
@testable import OpenDATACore

final class CurveQRShareCodecTests: XCTestCase {

    private func makeEspressoSample() -> BrewProfile {
        let s1 = BrewStage(label: "预浸", duration: 6, priority: .pressure, pressure: 3.0, flow: 0, waitAfter: 8)
        var s2 = BrewStage(label: "主萃", duration: 18, priority: .pressure, pressure: 9.0, flow: 0, waitAfter: 0)
        s2.stageWeightG = 24.0
        s2.pressureRampEnabled = true
        s2.pressureRampStartBar = 2.0
        var s3 = BrewStage(label: "收尾", duration: 8, priority: .pressure, pressure: 6.0, flow: 0, waitAfter: 0)
        s3.tempC = 92.0
        return BrewProfile(
            name: "浅烘耶加·高甜长预浸",
            notes: "高甜干净",
            roastTag: "浅烘",
            brewTempC: 94,
            finishKind: .weight,
            finishValue: 38.0,
            autoLink: false,
            stages: [s1, s2, s3],
            isAI: false,
            isPourOverSeq: false,
            pourOverMode: nil,
            totalWaterMl: nil
        )
    }

    func testOwnQRLinkRoundTripEspresso() throws {
        let original = makeEspressoSample()
        let link = CurveQRShareCodec.encodeShareURL(profile: original)
        XCTAssertTrue(link.hasPrefix("opendata://curve#"))
        XCTAssertLessThan(link.count, 700, "链接应保持短小而易扫")

        let pv = CurveImportParser.preview(from: link)
        XCTAssertNil(pv.parseError)
        XCTAssertEqual(pv.candidates.count, 1)
        let p = try XCTUnwrap(pv.candidates.first?.profile)
        XCTAssertEqual(p.name, original.name)
        XCTAssertEqual(p.brewTempC, 94)
        XCTAssertEqual(p.roastTag, "浅烘")
        XCTAssertEqual(p.finishKind, .weight)
        XCTAssertEqual(p.finishValue, 38.0, accuracy: 0.01)
        XCTAssertEqual(p.stages.count, 3)
        XCTAssertEqual(p.stages[1].pressure, 9.0, accuracy: 0.01)
        XCTAssertEqual(p.stages[1].stageWeightG ?? 0, 24.0, accuracy: 0.01)
        XCTAssertEqual(p.stages[1].pressureRampEnabled, true)
        XCTAssertEqual(p.stages[1].pressureRampStartBar ?? 0, 2.0, accuracy: 0.01)
        XCTAssertEqual(p.stages[0].waitAfter, 8)
        XCTAssertEqual(p.stages[2].priority, .pressure)
        XCTAssertEqual(p.stages[2].pressure, 6.0, accuracy: 0.01)
        XCTAssertEqual(p.stages[2].tempC ?? 0, 92.0, accuracy: 0.01, "u8 整度水温落点")
    }

    func testOwnQRLinkRoundTripPourOverSeq() throws {
        let stages = [
            BrewStage(label: "闷蒸", duration: 5, priority: .flow, pressure: 0, flow: 4.0, waitAfter: 25, tempC: 93, targetWaterMl: 40),
            BrewStage(label: "二段", duration: 15, priority: .flow, pressure: 0, flow: 5.0, waitAfter: 15, tempC: 92, targetWaterMl: 80),
            BrewStage(label: "三段", duration: 20, priority: .flow, pressure: 0, flow: 4.5, waitAfter: 0, tempC: 90, targetWaterMl: 120)
        ]
        let original = BrewProfile(
            name: "花魁·三段手冲", notes: "", roastTag: "手冲",
            brewTempC: 93, finishKind: .volume, finishValue: 240, autoLink: false,
            stages: stages, isAI: false, isPourOverSeq: true, pourOverMode: "guide", totalWaterMl: 240
        )
        let link = CurveQRShareCodec.encodeShareURL(profile: original)
        // 包裹在微信群聊消息与特殊不可见字符中也要能提取
        let chatText = "\u{200B}大家看这条曲线：\n\(link) 。\n保存后扫码"
        let pv = CurveImportParser.preview(from: chatText)
        XCTAssertNil(pv.parseError)
        let p = try XCTUnwrap(pv.candidates.first?.profile)
        XCTAssertEqual(p.name, original.name)
        XCTAssertEqual(p.isPourOverSeq, true)
        XCTAssertEqual(p.pourOverMode, "guide")
        XCTAssertEqual(p.finishValue, 240, accuracy: 0.01)
        XCTAssertEqual(p.stages.count, 3)
        XCTAssertEqual(p.stages[0].targetWaterMl ?? 0, 40, accuracy: 0.01)
        XCTAssertEqual(p.stages[1].tempC ?? 0, 92, accuracy: 0.01)
        XCTAssertEqual(p.stages[0].waitAfter, 25)
    }

    func testTamperedPayloadRejectedByCRC() {
        let original = makeEspressoSample()
        let payload = CurveQRShareCodec.encodeSharePayload(profile: original)
        guard var raw = CurveQRShareCodec.base64URLDecode(payload) else {
            XCTFail("Base64URL 解码失败"); return
        }
        // 确定性翻转第 4 个字节（finishValue 字节），必定破坏 CRC-16 校验
        raw[raw.startIndex + 3] ^= 0x01
        let tamperedB64 = CurveQRShareCodec.base64URLEncode(raw)
        let pv = CurveImportParser.preview(from: "opendata://curve#" + tamperedB64)
        XCTAssertFalse(pv.canImportCurves, "CRC 不匹配必须拒绝导入")
    }

    func testPlainBase64PayloadAloneAccepted() throws {
        let original = makeEspressoSample()
        let payload = CurveQRShareCodec.encodeSharePayload(profile: original)
        let pv = CurveImportParser.preview(from: payload)
        XCTAssertNil(pv.parseError)
        XCTAssertEqual(pv.candidates.first?.profile.name, original.name)
    }

    func testOwnQRLinkFlowPriorityRoundTrip() throws {
        let stages = [
            BrewStage(label: "大流量前段", duration: 12, priority: .flow, pressure: 0, flow: 4.5, waitAfter: 0),
            BrewStage(label: "缓流尾段", duration: 15, priority: .flow, pressure: 0, flow: 3.0, waitAfter: 0)
        ]
        let original = BrewProfile(
            name: "浅烘变流无损", notes: "", roastTag: "浅烘", brewTempC: 93,
            finishKind: .weight, finishValue: 40.0, autoLink: false,
            stages: stages, isAI: false, isPourOverSeq: false, pourOverMode: nil, totalWaterMl: nil
        )
        let pv = CurveImportParser.preview(from: CurveQRShareCodec.encodeShareURL(profile: original))
        XCTAssertNil(pv.parseError)
        let p = try XCTUnwrap(pv.candidates.first?.profile)
        XCTAssertEqual(p.stages[0].priority, .flow)
        XCTAssertEqual(p.stages[0].flow, 4.5, accuracy: 0.01)
        XCTAssertEqual(p.stages[1].priority, .flow)
        XCTAssertEqual(p.stages[1].flow, 3.0, accuracy: 0.01)
    }

    func testOpenHOYIV1LinkImport() throws {
        // 1. OpenHOYI 官方跨平台 golden 向量（与 site/curve/curve.js 共用同一向量）
        let golden = "AXddDtgAZAIECP-DHgCWIAD6GAD6EADIABzmtYXng5joirHpppkgwrcg5Y-Y5rWB5riQ6ZmNnIA"
        let url = "https://boolean93.github.io/openhoyi/curve/#" + golden
        let pv = CurveImportParser.preview(from: "「\(url)」分享给你")
        XCTAssertNil(pv.parseError)
        let p = try XCTUnwrap(pv.candidates.first?.profile)
        XCTAssertEqual(p.name, "浅烘花香 · 变流渐降")
        XCTAssertEqual(p.brewTempC, 93)
        XCTAssertEqual(p.finishKind, .weight)
        XCTAssertEqual(p.finishValue, 38.0, accuracy: 0.01)
        XCTAssertEqual(p.stages.count, 4)
        XCTAssertEqual(p.stages[1].flow, 3.2, accuracy: 0.01)

        // 2. 官方 schema=1 纯压力向量（深链 ?d= 参数形式）
        let s1Payload = "AQFeDhBaAfQAD1NpbXBsZSBQcmVzc3VyZeH7"
        let pv2 = CurveImportParser.preview(from: "openhoyi://curve?d=" + s1Payload)
        XCTAssertNil(pv2.parseError)
        let p2 = try XCTUnwrap(pv2.candidates.first?.profile)
        XCTAssertEqual(p2.name, "Simple Pressure")
        XCTAssertEqual(p2.brewTempC, 94)
        XCTAssertEqual(p2.finishValue, 36.0, accuracy: 0.01)
        XCTAssertEqual(p2.stages[0].priority, .pressure)
        XCTAssertEqual(p2.stages[0].pressure, 9.0, accuracy: 0.01)
        XCTAssertEqual(p2.isPourOverSeq, false)
    }

    func testOpenHOYIV2AutoPourDeeplinkImport() throws {
        // 官方 CurveShareCodecTest 中的 golden 向量
        let link = "openhoyi://curve#c=AgBX5AAZ5Zub5YWt5rOVIMK3IOa1heeDmOaJi-WGsgcFLTIoHihdWAQAli0K"
        let pv = CurveImportParser.preview(from: link)
        XCTAssertNil(pv.parseError)
        let p = try XCTUnwrap(pv.candidates.first?.profile)
        XCTAssertEqual(p.name, "四六法 · 浅烘手冲")
        XCTAssertEqual(p.isPourOverSeq, true)
        XCTAssertEqual(p.stages.count, 5)
        XCTAssertEqual(p.stages[0].targetWaterMl ?? 0, 50, accuracy: 0.01)
        XCTAssertEqual(p.stages[1].targetWaterMl ?? 0, 45, accuracy: 0.01)
        XCTAssertEqual(p.stages[0].tempC ?? 0, 93, accuracy: 0.01)
        XCTAssertEqual(p.stages[2].tempC ?? 0, 93, accuracy: 0.01)
        XCTAssertEqual(p.stages[3].tempC ?? 0, 88, accuracy: 0.01)
        XCTAssertEqual(p.stages[4].tempC ?? 0, 88, accuracy: 0.01)
    }

    func testOpenHOYIV3WeightCurveRawPayloadImport() throws {
        let rawPayload = "AwJaDhAAAAADSB4ACA8G6aKE5rW4AFoH0AbkuLvokIMAPA4QBuWwvuautQAS5rex54OY6YaH5Y6a5aW25ZKWKnY"
        let pv = CurveImportParser.preview(from: rawPayload)
        XCTAssertNil(pv.parseError)
        let p = try XCTUnwrap(pv.candidates.first?.profile)
        XCTAssertEqual(p.name, "深烘醇厚奶咖")
        XCTAssertEqual(p.roastTag, "深烘")
        XCTAssertEqual(p.brewTempC, 90)
        XCTAssertEqual(p.finishValue, 36.0, accuracy: 0.01)
        XCTAssertEqual(p.stages.count, 3)
        XCTAssertEqual(p.stages[0].duration, 8)
        XCTAssertEqual(p.stages[0].pressure, 3.0, accuracy: 0.01)
        XCTAssertNil(p.stages[0].stageWeightG)
        XCTAssertEqual(p.stages[1].pressure, 9.0, accuracy: 0.01)
        XCTAssertEqual(p.stages[1].stageWeightG ?? 0, 20.0, accuracy: 0.01)
        XCTAssertEqual(p.stages[2].pressure, 6.0, accuracy: 0.01)
        XCTAssertNil(p.stages[2].stageWeightG)
        XCTAssertTrue(p.stages.allSatisfy { $0.priority == .pressure })
    }

    func testOpenHOYIV3FlowActionMapsToFlow() throws {
        let rawPayload = "AwJeD6AAAAICCi0ADA_lpKfmtYHph4_liY3mrrUKHgAPDOmZjeWOi-WwvuautQAS5rWF54OY5Y-Y5rWB6ZW_6JCDnHc"
        let pv = CurveImportParser.preview(from: rawPayload)
        XCTAssertNil(pv.parseError)
        let p = try XCTUnwrap(pv.candidates.first?.profile)
        XCTAssertEqual(p.name, "浅烘变流长萃")
        XCTAssertEqual(p.roastTag, "浅烘")
        XCTAssertEqual(p.stages.count, 2)
        XCTAssertEqual(p.stages[0].priority, .flow)
        XCTAssertEqual(p.stages[0].flow, 4.5, accuracy: 0.01)
        XCTAssertEqual(p.stages[0].duration, 12)
        XCTAssertEqual(p.stages[1].priority, .flow)
        XCTAssertEqual(p.stages[1].flow, 3.0, accuracy: 0.01)
    }

    func testOriginalJSONImportStillWorksUnchanged() {
        let original = makeEspressoSample()
        let data = try? JSONEncoder().encode(original)
        let jsonText = String(data: data ?? Data(), encoding: .utf8) ?? "{}"
        let pv = CurveImportParser.preview(from: jsonText)
        XCTAssertNil(pv.parseError)
        XCTAssertEqual(pv.candidates.count, 1)
        XCTAssertEqual(pv.candidates.first?.profile.name, original.name)
    }
}
