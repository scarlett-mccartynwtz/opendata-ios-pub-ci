import XCTest
@testable import OpenDATACore

final class CurveQRShareCodecTests: XCTestCase {

    private func makeEspressoSample() -> BrewProfile {
        let s1 = BrewStage(label: "预浸", duration: 6, priority: .pressure, pressure: 3.0, flow: 0, waitAfter: 8)
        var s2 = BrewStage(label: "主萃", duration: 18, priority: .pressure, pressure: 9.0, flow: 3.5, waitAfter: 0)
        s2.stageWeightG = 24.0
        s2.pressureRampEnabled = true
        s2.pressureRampStartBar = 2.0
        var s3 = BrewStage(label: "收尾", duration: 8, priority: .flow, pressure: 0, flow: 2.2, waitAfter: 0)
        s3.tempC = 91.5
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
        XCTAssertEqual(p.stages[2].priority, .flow)
        XCTAssertEqual(p.stages[2].flow, 2.2, accuracy: 0.01)
        XCTAssertEqual(p.stages[2].tempC ?? 0, 92.0, accuracy: 0.01, "round-to-integer u8 水温落点")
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

    func testOpenHOYIV1LinkImport() throws {
        let url = "https://boolean93.github.io/openhoyi/curve#ASBdDhBaAABaAHg8AJYAGeiAtuWKoOmbquiPsiDnu4_lhbjkuInmrrUzKQ"
        let pv = CurveImportParser.preview(from: "分享一下 \(url) 谢谢")
        XCTAssertNil(pv.parseError)
        let p = try XCTUnwrap(pv.candidates.first?.profile)
        XCTAssertEqual(p.name, "耶加雪菲 经典三段")
        XCTAssertEqual(p.brewTempC, 93)
        XCTAssertEqual(p.finishKind, .weight)
        XCTAssertEqual(p.finishValue, 36.0, accuracy: 0.01)
        XCTAssertEqual(p.stages.count, 3)
        XCTAssertEqual(p.stages[0].pressure, 9.0, accuracy: 0.01)
        XCTAssertEqual(p.stages[0].priority, .pressure)
        XCTAssertEqual(p.isPourOverSeq, false)
    }

    func testOpenHOYIV2AutoPourDeeplinkImport() throws {
        let link = "openhoyi://curve#c=AgAJYAAZ6IKv5bC85LqaIEFBIOS4ieauteaJi-WGsgcDPCgyHhRdWQMAllxY"
        let pv = CurveImportParser.preview(from: link)
        XCTAssertNil(pv.parseError)
        let p = try XCTUnwrap(pv.candidates.first?.profile)
        XCTAssertEqual(p.name, "肯尼亚 AA 三段手冲")
        XCTAssertEqual(p.isPourOverSeq, true)
        XCTAssertEqual(p.stages.count, 3)
        XCTAssertEqual(p.stages[0].targetWaterMl ?? 0, 40, accuracy: 0.01)
        XCTAssertEqual(p.stages[1].targetWaterMl ?? 0, 60, accuracy: 0.01)
        XCTAssertEqual(p.stages[0].tempC ?? 0, 93, accuracy: 0.01)
        XCTAssertEqual(p.stages[2].tempC ?? 0, 89, accuracy: 0.01)
    }

    func testOpenHOYIV3WeightCurveRawPayloadImport() throws {
        let rawPayload = "AwJcDtj_7AECEAAeAAgG6aKE5rW4AgA8DhAG5Li76JCDABHmtYXng5ggU09FIOWPmOa1gXNB"
        let pv = CurveImportParser.preview(from: rawPayload)
        XCTAssertNil(pv.parseError)
        let p = try XCTUnwrap(pv.candidates.first?.profile)
        XCTAssertEqual(p.name, "浅烘 SOE 变流")
        XCTAssertEqual(p.brewTempC, 92)
        XCTAssertEqual(p.finishValue, 38.0, accuracy: 0.01)
        XCTAssertEqual(p.stages.count, 2)
        XCTAssertEqual(p.stages[0].duration, 8)
        XCTAssertEqual(p.stages[0].pressure, 3.0, accuracy: 0.01)
        XCTAssertEqual(p.stages[1].priority, .flow)
        XCTAssertEqual(p.stages[1].flow, 6.0, accuracy: 0.01)
        XCTAssertEqual(p.stages[1].stageWeightG ?? 0, 36.0, accuracy: 0.01)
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
