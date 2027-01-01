import XCTest
@testable import OpenDATACore

final class BeanVisionPolicyTests: XCTestCase {

    func testParseStandardBeanBagWithFencesAndAliases() throws {
        let raw = """
        好的，这是我从豆袋读到的信息：
        ```json
        {
          "isCoffeeBean": true,
          "beanName": "耶加雪菲 科契尔 G1",
          "roaster": "某某烘焙",
          "origin": "埃塞俄比亚 耶加雪菲 1900-2100m",
          "process": "水洗",
          "variety": "原生种",
          "roast": "浅烘",
          "roastDate": "2026-12-15",
          "netWeight": "227g",
          "dose": "18g",
          "flavors": ["茉莉花香", "柠檬", "红茶"],
          "grindAdvice": "中细研磨起步"
        }
        ```
        希望对你有帮助！
        """
        let bean = try XCTUnwrap(BeanVisionPolicy.parseRecognizedBean(from: raw))
        XCTAssertTrue(bean.isCoffeeBean)
        XCTAssertEqual(bean.name, "耶加雪菲 科契尔 G1")
        XCTAssertEqual(bean.roaster, "某某烘焙")
        XCTAssertEqual(bean.roastLevel, "浅烘")
        XCTAssertEqual(bean.process, "水洗")
        XCTAssertEqual(bean.remainingGrams, 227, accuracy: 0.01)
        XCTAssertEqual(bean.doseGrams, 18, accuracy: 0.01)
        XCTAssertEqual(bean.flavorNotes, "茉莉花香、柠檬、红茶")
        XCTAssertEqual(bean.roastDateISO, "2026-12-15")
        XCTAssertNotNil(BeanVisionPolicy.parseISODate(bean.roastDateISO))
        // 浅烘默认粉液比 1:2.1 → 18g 对应约 37.8g 液重
        XCTAssertEqual(bean.targetYieldG, 37.8, accuracy: 0.2)
        XCTAssertEqual(bean.originProcessLine, "某某烘焙 · 埃塞俄比亚 耶加雪菲 1900-2100m · 水洗")
        let batch = bean.toBeanBatch()
        XCTAssertEqual(batch.doseGrams, 18)
        XCTAssertEqual(batch.roastLevel, "浅烘")
    }

    func testNonCoffeeBagAndEmptyRejected() {
        XCTAssertNil(BeanVisionPolicy.parseRecognizedBean(from: "{\"isCoffeeBean\": false}"))
        XCTAssertNil(BeanVisionPolicy.parseRecognizedBean(from: "{\"isCoffeeBean\": \"false\", \"name\": \"猫\"}"))
        XCTAssertNil(BeanVisionPolicy.parseRecognizedBean(from: "{\"name\":\"\",\"roaster\":\"\",\"origin\":\"\",\"flavorNotes\":\"\"}"))
        XCTAssertNil(BeanVisionPolicy.parseRecognizedBean(from: "这张照片看不出豆袋信息"))
        // 嵌套大括号字符串不应截断 JSON 扫描
        let tricky = "{\"isCoffeeBean\":true,\"name\":\"花魁 {日晒} 6.0\",\"flavorNotes\":\"草莓、百香果\"} 后续说明 {abc}"
        let b = BeanVisionPolicy.parseRecognizedBean(from: tricky)
        XCTAssertEqual(b?.name, "花魁 {日晒} 6.0")
        XCTAssertEqual(b?.roastLevel, "中浅烘")
    }

    func testRoastNormalizationAndDefaults() throws {
        XCTAssertEqual(BeanVisionPolicy.normalizeRoastLevel("Medium-Light"), "中浅烘")
        XCTAssertEqual(BeanVisionPolicy.normalizeRoastLevel("中深度烘焙"), "中深烘")
        XCTAssertEqual(BeanVisionPolicy.normalizeRoastLevel("浅度烘焙"), "浅烘")
        XCTAssertEqual(BeanVisionPolicy.normalizeRoastLevel("深烘"), "深烘")
        XCTAssertEqual(BeanVisionPolicy.normalizeRoastLevel("", process: "厌氧发酵"), "发酵处理")
        XCTAssertEqual(BeanVisionPolicy.normalizeRoastLevel("中烘", process: "Decaf 低因"), "低因")
        // 1kg 包装净含量
        let kgBean = try XCTUnwrap(BeanVisionPolicy.parseRecognizedBean(from: "{\"name\":\"深烘拼配\",\"netWeight\":\"1kg\",\"roastLevel\":\"深烘\"}"))
        XCTAssertEqual(kgBean.remainingGrams, 1000, accuracy: 0.01)
        XCTAssertEqual(kgBean.roastLevel, "深烘")
    }

    func testVisionModelHeuristicsAndErrorHints() {
        XCTAssertTrue(BeanVisionPolicy.looksLikeTextOnlyModel("deepseek-chat"))
        XCTAssertTrue(BeanVisionPolicy.looksLikeTextOnlyModel("deepseek-reasoner"))
        XCTAssertTrue(BeanVisionPolicy.looksLikeTextOnlyModel("glm-4.5-air"))
        XCTAssertFalse(BeanVisionPolicy.looksLikeTextOnlyModel("glm-4.5v"))
        XCTAssertFalse(BeanVisionPolicy.looksLikeTextOnlyModel("qwen-vl-max-latest"))
        XCTAssertFalse(BeanVisionPolicy.looksLikeTextOnlyModel("gpt-4o-mini"))
        XCTAssertFalse(BeanVisionPolicy.looksLikeTextOnlyModel("moonshot-v1-32k-vision-preview"))

        XCTAssertTrue(BeanVisionPolicy.isVisionUnsupportedError("HTTP 400: This model does not support image input"))
        XCTAssertTrue(BeanVisionPolicy.isVisionUnsupportedError("HTTP 400: 当前模型不支持图片输入"))
        XCTAssertFalse(BeanVisionPolicy.isVisionUnsupportedError("HTTP 401: invalid api key"))
        let hint = BeanVisionPolicy.friendlyVisionError("HTTP 400: invalid image input for model deepseek-chat", currentModel: "deepseek-chat")
        XCTAssertTrue(hint.contains("不支持图片"))
        XCTAssertTrue(hint.contains("视觉模型"))
        // 预设中的 providerID 都能在服务商目录里找到
        for p in BeanVisionPolicy.visionPresets {
            XCTAssertTrue(AIProviderCatalog.isValidProviderID(p.providerID), p.providerID)
            XCTAssertFalse(BeanVisionPolicy.defaultVisionModel(forProviderID: p.providerID).isEmpty)
        }
    }

    func testOpenAIAndAnthropicMultimodalEncoding() throws {
        let tinyBase64 = "QUJD" // "ABC"
        let dataURL = "data:image/jpeg;base64,\(tinyBase64)"
        let oaContent = AITransportCodec.openAIUserContent(text: "识别豆袋", imageDataURL: dataURL)
        XCTAssertEqual(oaContent.count, 2)
        XCTAssertEqual(oaContent[0]["type"] as? String, "text")
        XCTAssertEqual(oaContent[1]["type"] as? String, "image_url")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(oaContent))

        // OpenAI content 数组原样透传给 OpenAI 端点；Anthropic 端转换为 base64 source image 块
        let openAIMessages: [[String: Any]] = [
            ["role": "system", "content": "sys"],
            ["role": "user", "content": oaContent]
        ]
        let oaRoot: [String: Any] = ["model": "m", "messages": openAIMessages]
        XCTAssertTrue(JSONSerialization.isValidJSONObject(oaRoot))

        let parts = AITransportCodec.anthropicMessageParts(from: openAIMessages + [
            ["role": "user", "content": "补充一句"]
        ])
        XCTAssertEqual(parts.system, "sys")
        XCTAssertEqual(parts.messages.count, 1, "连续两条 user 必须合并为一条满足 Anthropic 交替规则")
        let blocks = parts.messages[0]["content"] as? [[String: Any]] ?? []
        let imageBlocks = blocks.filter { ($0["type"] as? String) == "image" }
        XCTAssertEqual(imageBlocks.count, 1)
        let source = imageBlocks.first?["source"] as? [String: Any]
        XCTAssertEqual(source?["type"] as? String, "base64")
        XCTAssertEqual(source?["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(source?["data"] as? String, tinyBase64)
        let textBlocks = blocks.filter { ($0["type"] as? String) == "text" }
        XCTAssertEqual(textBlocks.count, 2)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(parts.messages))

        // 纯文本 user 兼容不回归
        let plain = AITransportCodec.anthropicMessageParts(from: [["role": "user", "content": "你好"]])
        XCTAssertEqual(plain.messages[0]["content"] as? String, "你好")
    }

    func testCurveDraftParseSanitizeAndSinglePumpGuard() throws {
        let raw = """
        ```json
        {"name":"耶加茉莉高甜","brewTempC":94,"finishKind":"weight","finishValue":38,"roastTag":"浅烘水洗",
         "notes":"高水温配流量穿透","reason":"浅烘水洗需要较高水温萃出花果香","grindAdvice":"比日常细半格",
         "stages":[
           {"label":"预浸","duration":6,"priority":"pressure","pressure":3.0,"flow":2.5,"waitAfter":8,"stageWeightG":12},
           {"label":"穿透","duration":12,"priority":"flow","pressure":7.0,"flow":3.2,"waitAfter":3},
           {"label":"收尾","duration":8,"priority":"pressure","pressure":6.0,"flow":0,"waitAfter":5}
         ]}
        ```
        """
        let draft = try XCTUnwrap(BeanVisionPolicy.parseCurveDraft(from: raw, fallbackName: "兜底", maxPressure: 10.5))
        let p = draft.profile
        XCTAssertEqual(p.stages.count, 3)
        XCTAssertEqual(p.stages[0].flow, 0, "压力优先段非主控 flow 必须清零，避免误成定压限流")
        XCTAssertEqual(p.stages[0].stageWeightG, nil)
        XCTAssertEqual(p.stages[1].pressure, 0, "流量优先段非主控 pressure 必须清零")
        XCTAssertEqual(p.stages[2].waitAfter, 0, "末段 waitAfter 必须为 0")
        let clean = ProfileSanitizer.sanitize(p, maxPressure: 10.5, maxFlow: ProfileCompiler.defaultMaxFlowMlS).profile
        XCTAssertTrue(ProfileCompiler.validationErrors(clean, maxPressure: 10.5, maxFlow: ProfileCompiler.defaultMaxFlowMlS).isEmpty,
                      "曲线草稿清洗后必须通过 ProfileCompiler 校验")
        XCTAssertNil(BeanVisionPolicy.parseCurveDraft(from: "{\"stages\":[]}", fallbackName: "x", maxPressure: 10.5))
    }

    func testLocalFallbackCurveForSinglePumpAndMultiPump() {
        let bean = RecognizedBeanInfo(isCoffeeBean: true, name: "厌氧瑰夏", process: "厌氧发酵", roastLevel: "浅烘",
                                      doseGrams: 18, flavorNotes: "玫瑰、草莓")
        // 单泵（LITA）：所有段必须 pressure 且 flow=0
        let single = BeanVisionPolicy.localFallbackCurve(bean: bean, isSinglePump: true, maxPressure: 10.0, preferVolume: false)
        XCTAssertFalse(single.stages.isEmpty)
        for s in single.stages {
            XCTAssertEqual(s.priority, .pressure, "单泵兜底曲线严禁 flow 段")
            XCTAssertEqual(s.flow, 0, accuracy: 0.001)
            XCTAssertTrue(s.pressure >= 0 && s.pressure <= 10.0)
        }
        let cleanSingle = ProfileSanitizer.sanitize(single, maxPressure: 10.0).profile
        XCTAssertTrue(ProfileCompiler.validationErrors(cleanSingle, maxPressure: 10.0).isEmpty)

        // 多泵 DATA-S preferVolume（安卓泵水量优先）
        let multi = BeanVisionPolicy.localFallbackCurve(bean: bean, isSinglePump: false, maxPressure: 10.5, preferVolume: true)
        XCTAssertEqual(multi.finishKind, .volume)
        XCTAssertTrue(multi.finishValue >= 40 && multi.finishValue <= 95)
        let cleanMulti = ProfileSanitizer.sanitize(multi, maxPressure: 10.5).profile
        XCTAssertTrue(ProfileCompiler.validationErrors(cleanMulti, maxPressure: 10.5).isEmpty)
    }
}
