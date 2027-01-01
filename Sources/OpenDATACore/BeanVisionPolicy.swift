import Foundation

// 拍照识别咖啡豆 + 自动生成萃取方案：纯逻辑层（无 UI / 无网络，供 App、单测共用；与 Android BeanVisionPolicy 对齐）。

public struct RecognizedBeanInfo: Equatable, Sendable {
    public var isCoffeeBean: Bool
    public var name: String
    public var roaster: String
    public var origin: String
    public var process: String
    public var variety: String
    public var roastLevel: String
    public var roastDateISO: String
    public var remainingGrams: Double
    public var doseGrams: Double
    public var restTargetDays: Int
    public var flavorNotes: String
    public var brewStyle: String
    public var targetYieldG: Double
    public var grindAdvice: String
    public var confidence: Double

    public init(isCoffeeBean: Bool, name: String, roaster: String = "", origin: String = "", process: String = "",
                variety: String = "", roastLevel: String = "中浅烘", roastDateISO: String = "",
                remainingGrams: Double = 200, doseGrams: Double = 18, restTargetDays: Int = 10,
                flavorNotes: String = "", brewStyle: String = "意式", targetYieldG: Double = 36,
                grindAdvice: String = "", confidence: Double = 0.8) {
        self.isCoffeeBean = isCoffeeBean
        self.name = name
        self.roaster = roaster
        self.origin = origin
        self.process = process
        self.variety = variety
        self.roastLevel = roastLevel
        self.roastDateISO = roastDateISO
        self.remainingGrams = remainingGrams
        self.doseGrams = doseGrams
        self.restTargetDays = restTargetDays
        self.flavorNotes = flavorNotes
        self.brewStyle = brewStyle
        self.targetYieldG = targetYieldG
        self.grindAdvice = grindAdvice
        self.confidence = confidence
    }

    public var originProcessLine: String {
        [roaster, origin, process].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    public var ratioText: String {
        guard doseGrams > 0 else { return "1:2.0" }
        let r = (targetYieldG / doseGrams * 10).rounded() / 10
        return "1:\(String(format: "%.1f", r))"
    }

    public func toBeanBatch(id: UUID = UUID()) -> BeanBatch {
        toBeanBatch(id: id, roastDate: BeanVisionPolicy.parseISODate(roastDateISO))
    }

    public func toBeanBatch(id: UUID, roastDate: Date?) -> BeanBatch {
        BeanBatch(id: id, name: name, roaster: roaster, origin: origin, process: process, variety: variety,
                  roastLevel: roastLevel, brewStyle: brewStyle.isEmpty ? "意式" : brewStyle,
                  roastDate: roastDate, purchaseDate: nil, restTargetDays: restTargetDays,
                  remainingGrams: remainingGrams, doseGrams: doseGrams, price: nil,
                  flavorNotes: flavorNotes, grindNote: grindAdvice, isPinned: false, createdAt: Date(),
                  defaultCurveIdString: nil)
    }
}

public struct BeanVisionPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let providerID: String
    public let baseURL: String
    public let model: String

    public init(id: String, title: String, providerID: String, baseURL: String, model: String) {
        self.id = id
        self.title = title
        self.providerID = providerID
        self.baseURL = baseURL
        self.model = model
    }
}

public struct ParsedBeanCurveDraft: Equatable, Sendable {
    public var profile: BrewProfile
    public var reason: String
    public var grindAdvice: String

    public init(profile: BrewProfile, reason: String, grindAdvice: String) {
        self.profile = profile
        self.reason = reason
        self.grindAdvice = grindAdvice
    }
}

public enum BeanVisionPolicy {
    public static let roastChips = ["浅烘", "中浅烘", "中烘", "中深烘", "深烘", "发酵处理", "低因"]
    public static let maxImageDimension: Double = 1280
    public static let jpegQuality: Double = 0.82

    public static let visionPresets: [BeanVisionPreset] = [
        BeanVisionPreset(id: "doubao", title: "豆包视觉", providerID: "doubao",
                         baseURL: "https://ark.cn-beijing.volces.com/api/v3", model: "doubao-seed-1-6-flash-250828"),
        BeanVisionPreset(id: "qwen", title: "通义千问视觉", providerID: "qwen",
                         baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen-vl-max-latest"),
        BeanVisionPreset(id: "moonshot", title: "Kimi 视觉", providerID: "moonshot",
                         baseURL: "https://api.moonshot.cn/v1", model: "moonshot-v1-32k-vision-preview"),
        BeanVisionPreset(id: "zhipu", title: "智谱视觉", providerID: "zhipu",
                         baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-4.5v"),
        BeanVisionPreset(id: "openai", title: "GPT-4o mini", providerID: "openai",
                         baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini"),
        BeanVisionPreset(id: "gemini", title: "Gemini Flash", providerID: "gemini",
                         baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash"),
        BeanVisionPreset(id: "siliconflow", title: "硅基视觉", providerID: "siliconflow",
                         baseURL: "https://api.siliconflow.cn/v1", model: "Qwen/Qwen2.5-VL-32B-Instruct"),
        BeanVisionPreset(id: "anthropic", title: "Claude 视觉", providerID: "anthropic",
                         baseURL: "https://api.anthropic.com", model: "claude-sonnet-4-20250514")
    ]

    public static func defaultVisionModel(forProviderID providerID: String) -> String {
        if let p = visionPresets.first(where: { $0.providerID == providerID }) { return p.model }
        switch providerID {
        case "doubao": return "doubao-seed-1-6-flash-250828"
        case "qwen": return "qwen-vl-max-latest"
        case "moonshot": return "moonshot-v1-32k-vision-preview"
        case "zhipu": return "glm-4.5v"
        case "openai": return "gpt-4o-mini"
        case "gemini": return "gemini-2.5-flash"
        case "siliconflow": return "Qwen/Qwen2.5-VL-32B-Instruct"
        case "anthropic": return "claude-sonnet-4-20250514"
        default: return ""
        }
    }

    /// 仅用于界面温和提醒，不硬拦截（兼容自建网关把文本模型名映射到多模态后端的情况）。
    public static func looksLikeTextOnlyModel(_ model: String) -> Bool {
        let m = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if m.isEmpty { return false }
        if m.contains("vision") || m.contains("vl-") || m.contains("-vl") || m.contains("4o") || m.contains("4.5v") || m.contains("4v") || m.contains("gemini") || m.contains("claude") {
            return false
        }
        let prefixes = ["deepseek-chat", "deepseek-reasoner", "deepseek-v3", "deepseek-r1", "glm-4.6", "glm-4.5", "glm-4-air", "glm-4-flash"]
        for p in prefixes where m == p || m.hasPrefix(p + "-") || m.hasPrefix(p + ".") { return true }
        if m.hasPrefix("moonshot-v1-") && !m.contains("vision") { return true }
        if m.hasPrefix("kimi-k2-") && !m.contains("vision") { return true }
        return false
    }

    public static func isVisionUnsupportedError(_ raw: String) -> Bool {
        let l = raw.lowercased()
        let mentionsImage = l.contains("image") || l.contains("vision") || l.contains("multimodal") || l.contains("visual") ||
            l.contains("图片") || l.contains("图像") || l.contains("多模态") || l.contains("识图")
        guard mentionsImage else { return false }
        let negative = l.contains("not support") || l.contains("unsupported") || l.contains("does not") || l.contains("cannot") ||
            l.contains("invalid") || l.contains("unknown") || l.contains("failed") || l.contains("不支持") || l.contains("无法") ||
            l.contains("400") || l.contains("404") || l.contains("422")
        return negative
    }

    public static func friendlyVisionError(_ raw: String, currentModel: String) -> String {
        let trimmed = String(raw.prefix(220))
        if isVisionUnsupportedError(raw) || (looksLikeTextOnlyModel(currentModel) && (raw.contains("400") || raw.contains("404") || raw.contains("422"))) {
            return "当前识图模型「\(currentModel)」可能不支持图片输入。\n\n请在设置 →「拍照识豆模型」里单独选一个视觉模型（如豆包 doubao-seed-1-6-flash、通义 qwen-vl-max、智谱 glm-4.5v、gpt-4o-mini、Claude 等）并填对应 Key；生成萃取曲线仍会用你原来的对话模型，不受影响。\n\n原始返回：\(trimmed)"
        }
        if raw.contains("401") || raw.lowercased().contains("unauthorized") || raw.contains("api key") || raw.contains("API Key") {
            return "识图模型鉴权失败（API Key 无效或未填）。请到「设置 → 拍照识豆模型」检查所选视觉服务商的 Key。\n\n原始返回：\(trimmed)"
        }
        if raw.contains("404") {
            return "识图模型或接入点未找到（HTTP 404）。若用火山方舟，模型框须填控制台 ep- 开头的推理接入点 ID。\n\n原始返回：\(trimmed)"
        }
        return "拍照识豆请求未完成：\(trimmed)"
    }

    // MARK: - Roast / Process normalization

    public static func normalizeRoastLevel(_ raw: String, process: String = "") -> String {
        let s = (raw + " " + process).lowercased()
        if s.contains("低因") || s.contains("decaf") || s.contains("脱因") { return "低因" }
        let r = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.contains("中浅") || r.contains("浅中") || r.lowercased().contains("medium-light") || r.lowercased().contains("light-medium") { return "中浅烘" }
        if r.contains("中深") || r.lowercased().contains("medium-dark") || r.lowercased().contains("dark-medium") { return "中深烘" }
        if r.contains("浅") || r.lowercased().contains("light") { return "浅烘" }
        if r.contains("深") || r.lowercased().contains("dark") || r.contains("意式烘焙") || r.lowercased().contains("french") || r.lowercased().contains("italian") { return "深烘" }
        if r.contains("中烘") || r == "中" || r.lowercased().contains("medium") { return "中烘" }
        if s.contains("发酵") || s.contains("厌氧") || s.contains("酵素") || s.contains("酒桶") { return "发酵处理" }
        return "中浅烘"
    }

    public static func defaultRestDays(roastChip: String, process: String) -> Int {
        let p = process.lowercased()
        let fermented = p.contains("厌氧") || p.contains("发酵") || p.contains("酵素") || p.contains("酒桶")
        switch roastChip {
        case "浅烘": return fermented ? 12 : 14
        case "中浅烘": return fermented ? 10 : 12
        case "中烘": return 9
        case "中深烘": return 7
        case "深烘": return 5
        case "发酵处理": return 12
        case "低因": return 5
        default: return 10
        }
    }

    public static func defaultRatio(roastChip: String) -> Double {
        switch roastChip {
        case "浅烘": return 2.1
        case "中浅烘": return 2.0
        case "中烘": return 1.9
        case "中深烘": return 1.8
        case "深烘": return 1.6
        case "发酵处理": return 1.8
        case "低因": return 1.8
        default: return 2.0
        }
    }

    public static func defaultGrindAdvice(roastChip: String, process: String) -> String {
        let base: String
        switch roastChip {
        case "浅烘", "中浅烘": base = "结构偏硬，从日常中细偏细刻度起步，看首杯流速微调"
        case "中烘": base = "从日常均衡意式刻度起步，优先保证布粉压粉一致"
        case "中深烘", "深烘": base = "结构疏松，建议比浅烘粗 0.5~1 格起步，避免细粉过萃发苦"
        case "低因": base = "低因豆偏脆易碎，从日常略粗半格起步防细粉苦涩"
        default: base = "从日常意式中细刻度起步，按首杯风味微调"
        }
        if process.contains("厌氧") || process.contains("发酵") || process.contains("酵素") {
            return base + "；发酵处理豆切忌盲目磨太细"
        }
        return base
    }

    public static func roastLevelEnum(for roastChip: String) -> RoastLevel {
        switch roastChip {
        case "浅烘": return .light
        case "中浅烘": return .lightMedium
        case "中烘": return .medium
        case "中深烘": return .mediumDark
        case "深烘": return .dark
        case "低因": return .mediumDark
        default: return .lightMedium
        }
    }

    public static func processEnum(for process: String) -> ProcessMethod {
        let p = process.lowercased()
        if p.contains("厌氧") || p.contains("发酵") || p.contains("酵素") || p.contains("酒桶") || p.contains("乳酸") { return .anaerobic }
        if p.contains("日晒") || p.contains("自然") || p.contains("natural") { return .natural }
        if p.contains("蜜处理") || p.contains("蜜") || p.contains("honey") { return .honey }
        if p.contains("水洗") || p.contains("washed") { return .washed }
        return process.isEmpty ? .washed : .other
    }

    public static func parseISODate(_ iso: String) -> Date? {
        let s = iso.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count >= 10 else { return nil }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.date(from: String(s.prefix(10)))
    }

    // MARK: - JSON extraction & parsing

    /// 提取第一个完整平衡的 JSON 对象（忽略字符串字面量内的括号，容忍 ```json 围栏与前后解释文字）。
    public static func extractJSONObjectText(from raw: String) -> String? {
        let cleaned = raw.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        guard let start = cleaned.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < cleaned.endIndex {
            let ch = cleaned[idx]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 { return String(cleaned[start...idx]) }
                }
            }
            idx = cleaned.index(after: idx)
        }
        return nil
    }

    private static func strField(_ obj: [String: JSONValue], _ keys: [String]) -> String {
        for k in keys {
            if let v = obj[k] {
                if let s = v.stringValue { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty { return t } }
                if let arr = v.arrayValue {
                    let parts = arr.compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if !parts.isEmpty { return parts.joined(separator: "、") }
                }
                if let d = v.doubleValue { return d == d.rounded() ? String(Int(d)) : String(d) }
            }
        }
        return ""
    }

    private static func numField(_ obj: [String: JSONValue], _ keys: [String], default def: Double) -> Double {
        for k in keys {
            if let v = obj[k] {
                if let d = v.doubleValue, d.isFinite { return d }
                if let s = v.stringValue, let n = extractFirstNumber(from: s) {
                    let low = s.lowercased()
                    let unitMul: Double = low.contains("kg") ? 1000 : (s.contains("磅") || low.contains("lb")) ? 453.592 : 1
                    return n * unitMul
                }
            }
        }
        return def
    }

    private static func extractFirstNumber(from text: String) -> Double? {
        var token = ""
        var started = false
        for ch in text {
            if ch.isNumber || ch == "." {
                token.append(ch); started = true
            } else if started {
                break
            }
        }
        return Double(token)
    }

    /// 解析识图模型返回的豆子 JSON。非豆袋或关键信息全空返回 nil；显式 isCoffeeBean=false 也返回 nil。
    public static func parseRecognizedBean(from raw: String) -> RecognizedBeanInfo? {
        guard let objText = extractJSONObjectText(from: raw),
              let data = objText.data(using: .utf8),
              let jv = try? JSONValue.parse(data),
              let obj = jv.objectValue else { return nil }

        if let flag = obj["isCoffeeBean"] {
            if case .bool(false) = flag { return nil }
            if let s = flag.stringValue?.lowercased(), s == "false" { return nil }
        }

        let name = strField(obj, ["name", "beanName", "bean_name", "title"])
        let roaster = strField(obj, ["roaster", "brand", "roastery"])
        let origin = strField(obj, ["origin", "region", "country"])
        let process = strField(obj, ["process", "processing", "processMethod"])
        let flavor = strField(obj, ["flavorNotes", "flavors", "flavor", "tastingNotes"])
        if name.isEmpty && roaster.isEmpty && origin.isEmpty && flavor.isEmpty { return nil }

        let processAll = process + " " + strField(obj, ["variety", "notes"])
        let roastRaw = strField(obj, ["roastLevel", "roast", "roast_degree"])
        let roastChip = normalizeRoastLevel(roastRaw, process: processAll)

        let remainingRaw = numField(obj, ["remainingGrams", "netWeightG", "weightG", "netWeight", "weight"], default: 200)
        let remaining = (remainingRaw > 0 && remainingRaw < 10) ? remainingRaw * 1000 : min(max(remainingRaw, 10), 5000)

        let dose = min(max(numField(obj, ["doseGrams", "doseG", "dose", "dose_g"], default: 18), 5), 40)
        let ratio = defaultRatio(roastChip: roastChip)
        let yieldDefault = (dose * ratio * 10).rounded() / 10
        let targetYield = min(max(numField(obj, ["targetYieldG", "yieldG", "targetYield", "yield"], default: yieldDefault), 15), 120)

        let restDefault = defaultRestDays(roastChip: roastChip, process: processAll)
        let restRaw = numField(obj, ["restTargetDays", "restDays", "rest"], default: Double(restDefault))
        let restDays = min(max(Int(restRaw.rounded()), 0), 60)

        let variety = strField(obj, ["variety", "varietal"])
        let flavorClean = flavor.isEmpty ? "豆袋风味未标注" : flavor
        let grind = strField(obj, ["grindAdvice", "grind", "grindNote"])
        let finalGrind = grind.isEmpty ? defaultGrindAdvice(roastChip: roastChip, process: processAll) : grind
        let brewStyle = strField(obj, ["brewStyle"]).isEmpty ? "意式" : strField(obj, ["brewStyle"])
        var roastISO = strField(obj, ["roastDateISO", "roastDate", "bakeDate"])
        if roastISO.count > 10 { roastISO = String(roastISO.prefix(10)) }
        if parseISODate(roastISO) == nil { roastISO = "" }
        let confidence = min(max(numField(obj, ["confidence"], default: 0.8), 0), 1)

        return RecognizedBeanInfo(
            isCoffeeBean: true,
            name: name.isEmpty ? (origin.isEmpty ? roaster : origin + " 咖啡豆") : String(name.prefix(40)),
            roaster: roaster, origin: origin, process: process, variety: variety,
            roastLevel: roastChip, roastDateISO: roastISO,
            remainingGrams: remaining, doseGrams: dose, restTargetDays: restDays,
            flavorNotes: flavorClean, brewStyle: brewStyle, targetYieldG: targetYield,
            grindAdvice: finalGrind, confidence: confidence
        )
    }

    // MARK: - Prompts

    public static let recognizeSystemPrompt = """
    你是咖啡豆袋与豆卡识别专家。只提取图片上真实可见的文字信息，看不清或未印刷的字段留空字符串，绝不编造品牌、庄园、处理法、烘焙日期或重量。
    若图片不是咖啡豆袋、咖啡豆标签、豆卡或咖啡菜单上的豆子条目（例如人像、风景、无关商品），只输出 {"isCoffeeBean": false}。
    若是咖啡豆信息，只输出一个合法 JSON 对象（不要 Markdown 代码块、不要解释）：
    {"isCoffeeBean":true,"name":"简洁豆名（如 耶加雪菲 科契尔 / 品牌+拼配名，不超过20字）","roaster":"烘焙商/品牌","origin":"产国·产区·庄园·海拔","process":"处理法（如水洗/日晒/厌氧发酵/蜜处理）","variety":"豆种","roastLevel":"浅烘/中浅烘/中烘/中深烘/深烘/低因 选一（仅包装写明发酵处理且看不出深浅时用发酵处理）","roastDateISO":"YYYY-MM-DD 或空","remainingGrams":200,"doseGrams":18,"restTargetDays":10,"flavorNotes":"包装上的风味描述词，顿号分隔","brewStyle":"意式","targetYieldG":36,"grindAdvice":"一句简短研磨起步建议","confidence":0.85}
    规则：remainingGrams 填包装净含量克数（250g 填 250，1kg 填 1000）；targetYieldG 按粉液比换算（浅烘约 1:2.1、中烘 1:1.9、深烘 1:1.6），必须填杯中液重克数而非总水量。所有回复用中文。
    """

    public static func recognizeUserPrompt(extraNote: String) -> String {
        let base = "请识别这张豆袋/豆卡照片中的咖啡豆信息并严格输出 JSON。"
        let t = extraNote.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? base : base + "\n用户补充要求（仅作参考，仍以图片文字为准）：\(t)"
    }

    public static func curveSystemPrompt(machineDisplayName: String, isSinglePump: Bool, maxPressure: Double) -> String {
        let mf = Int(ProfileCompiler.defaultMaxFlowMlS)
        var prompt = """
        你是温豆季 \(machineDisplayName) 意式变压/变流咖啡机的专业萃取曲线研发师。根据用户提供的咖啡豆识别档案设计一条贴合这颗豆个性（烘焙度、处理法、产地海拔、风味走向）的原生萃取曲线，严禁照抄固定三段模板。
        只输出严格 JSON（不要 Markdown 代码块、不要解释文字），格式：
        {"name":"曲线中文名（带豆名特征，≤18字）","brewTempC":92,"finishKind":"weight","finishValue":36,"roastTag":"烘焙标签","notes":"一句话设计逻辑","changeSummary":"设计要点","reason":"为什么这样设计","grindAdvice":"首杯研磨建议","stages":[{"label":"预浸","duration":6,"priority":"pressure","pressure":3.0,"flow":0,"waitAfter":6},{"label":"主萃","duration":14,"priority":"pressure","pressure":8.5,"flow":0,"waitAfter":0}]}
        机器硬约束：brewTempC 必须是 87–96 的整数；1–8 段；每段 duration 为 1–60 秒整数；waitAfter 为 0–30 秒整数（仅预浸/特殊分段给浸泡，主萃内部一般 0，最后一段必须写 0）；priority 只能是 "pressure"（填 pressure 0–\(String(format: "%.1f", maxPressure)) bar，flow 写 0）或 "flow"（填 flow 0–\(mf) ml/s，pressure 写 0）；非主控字段必须写 0，不要输出 stageWeightG。
        finishKind 优先用 "weight"（目标杯中液重 finishValue 单位 g，一般 25–55g），若特殊需求用 "volume"（泵水量 mL，40–90）。
        风味设计指引：浅烘水洗硬豆可较高水温与足够预浸+流量穿透；深烘/低因低温低压早收尾防苦涩；厌氧/发酵处理柔压低扰、避免尾段高压；根据风味描述（花香果酸 vs 坚果巧克力）调整甜感与干净度取舍。
        """
        if isSinglePump {
            prompt += "\n特别硬约束（最高优先级）：当前连接的 \(machineDisplayName) 是单泵机型，仅支持压力优先！所有 stages 的 priority 必须全部是 \"pressure\" 且 flow 写 0、pressure 为 0–\(String(format: "%.1f", maxPressure)) 的数值，严禁出现 priority=\"flow\"。"
        }
        return prompt
    }

    public static func curveUserPrompt(bean: RecognizedBeanInfo, extraNote: String, doseG: Double) -> String {
        var s = """
        请为下面这颗咖啡豆设计专属意式萃取曲线：
        豆名：\(bean.name)
        烘焙商/品牌：\(bean.roaster.isEmpty ? "未标注" : bean.roaster)
        产区/产地：\(bean.origin.isEmpty ? "未标注" : bean.origin)
        处理法：\(bean.process.isEmpty ? "未标注" : bean.process)
        豆种：\(bean.variety.isEmpty ? "未标注" : bean.variety)
        烘焙度：\(bean.roastLevel)
        包装风味描述：\(bean.flavorNotes)
        建议粉量：\(String(format: "%.0f", doseG))g
        建议杯中液重：\(String(format: "%.0f", bean.targetYieldG))g（粉液比约 \(bean.ratioText)）
        """
        let t = extraNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { s += "\n用户额外口味/方案要求：\(t)" }
        s += "\n只输出符合约束的曲线 JSON。"
        return s
    }

    // MARK: - Curve draft parse & fallback

    /// 解析模型曲线 JSON 并做单目标归一（非主控字段清零、末段 waitAfter=0、不带 stageWeightG，避免误触发液重托管跳段校验）。
    public static func parseCurveDraft(from raw: String, fallbackName: String, maxPressure: Double) -> ParsedBeanCurveDraft? {
        guard let objText = extractJSONObjectText(from: raw),
              let data = objText.data(using: .utf8),
              let jv = try? JSONValue.parse(data) else { return nil }
        let root = jv["profile"]?.objectValue != nil ? (jv["profile"] ?? jv) : jv
        guard let obj = root.objectValue else { return nil }

        let rawStages = (root["stages"]?.arrayValue ?? obj["stages"]?.arrayValue ?? [])
        guard !rawStages.isEmpty, rawStages.count <= 12 else { return nil }

        var stages: [BrewStage] = []
        for (i, item) in rawStages.prefix(8).enumerated() {
            guard let so = item.objectValue else { return nil }
            let pRaw = (so["priority"]?.stringValue ?? "pressure").lowercased()
            let isFlow = pRaw.contains("flow") || pRaw.contains("流")
            let priority: StagePriority = isFlow ? .flow : .pressure
            let dur = min(max(Int(numValue(so["duration"]) ?? numValue(so["durationS"]) ?? 10), 1), 90)
            let waitRaw = Int(numValue(so["waitAfter"]) ?? numValue(so["wait"]) ?? 0)
            let pressure = min(max(numValue(so["pressure"]) ?? 0, 0), maxPressure)
            let flow = min(max(numValue(so["flow"]) ?? 0, 0), ProfileCompiler.defaultMaxFlowMlS)
            let label = (so["label"]?.stringValue?.isEmpty == false ? so["label"]!.stringValue! : "第\(i + 1)段")
            stages.append(BrewStage(label: String(label.prefix(16)), duration: dur, priority: priority,
                                    pressure: isFlow ? 0 : pressure, flow: isFlow ? flow : 0,
                                    waitAfter: min(max(waitRaw, 0), 30)))
        }
        guard !stages.isEmpty else { return nil }
        stages[stages.count - 1].waitAfter = 0

        let fkRaw = (root["finishKind"]?.stringValue ?? "weight").lowercased()
        let kind: FinishKind = (fkRaw == "volume" || fkRaw.contains("ml") || fkRaw.contains("水")) ? .volume : .weight
        let defaultFinish: Double = kind == .weight ? 36 : 58
        let finishVal = min(max(numValue(root["finishValue"]) ?? defaultFinish, kind == .weight ? 20 : 30), kind == .weight ? 90 : 160)
        let tempRaw = Int((numValue(root["brewTempC"]) ?? numValue(root["temperatureC"]) ?? 92).rounded())
        let temp = min(max(tempRaw, 85), 96)
        let name = (root["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : String($0.prefix(24)) } ?? fallbackName
        let notes = root["notes"]?.stringValue ?? ""
        let reason = root["reason"]?.stringValue ?? root["changeSummary"]?.stringValue ?? notes
        let grind = root["grindAdvice"]?.stringValue ?? ""
        let roastTag = root["roastTag"]?.stringValue ?? "AI 专属"

        let profile = BrewProfile(name: name, notes: notes, roastTag: roastTag, brewTempC: temp,
                                  finishKind: kind, finishValue: finishVal, autoLink: false,
                                  stages: stages, isAI: true)
        return ParsedBeanCurveDraft(profile: profile, reason: reason, grindAdvice: grind)
    }

    private static func numValue(_ v: JSONValue?) -> Double? {
        guard let v else { return nil }
        if let d = v.doubleValue { return d }
        if let s = v.stringValue { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    /// 本地按烘焙度/处理法的确定性兜底曲线（当 AI 曲线请求失败或连续校验不过时保证用户拿到可用方案）。
    public static func localFallbackCurve(bean: RecognizedBeanInfo, isSinglePump: Bool, maxPressure: Double,
                                          preferVolume: Bool, doseG: Double? = nil) -> BrewProfile {
        let rl = roastLevelEnum(for: bean.roastLevel)
        let pm = processEnum(for: bean.process)
        let dose = doseG ?? bean.doseGrams
        let input = BeanProfileInput(beanName: bean.name, roastLevel: rl, process: pm,
                                     customProcess: pm == .other ? bean.process : "",
                                     doseG: dose, targetYieldG: bean.targetYieldG,
                                     styleGoal: bean.flavorNotes, grindNote: bean.grindAdvice)
        let base = ClosedLoopTuner.initial(input: input).profile
        var stages: [BrewStage] = base.stages.map { st in
            var s = st
            if isSinglePump && s.priority == .flow {
                let convertedP = min(max(s.flow * 2.3, 3.5), min(8.8, maxPressure))
                s = BrewStage(label: s.label, duration: s.duration, priority: .pressure, pressure: convertedP, flow: 0, waitAfter: s.waitAfter)
            }
            if s.priority == .pressure { s.flow = 0 } else { s.pressure = 0 }
            return s
        }
        if !stages.isEmpty { stages[stages.count - 1].waitAfter = 0 }
        var temp = base.brewTempC
        if bean.roastLevel == "低因" { temp = 89 }
        let kind: FinishKind = preferVolume ? .volume : base.finishKind
        let finishVal: Double = preferVolume ? min(max(bean.targetYieldG * 1.5, 40), 95) : min(max(bean.targetYieldG, 20), 80)
        return BrewProfile(name: "\(String(bean.name.prefix(10))) · 专属", notes: base.notes, roastTag: bean.roastLevel,
                           brewTempC: temp, finishKind: kind, finishValue: finishVal,
                           autoLink: false, stages: stages, isAI: true)
    }
}

// MARK: - 多模态消息编码（OpenAI image_url / Anthropic base64 image 块）

public extension AITransportCodec {
    static func openAIUserContent(text: String, imageDataURL: String) -> [[String: Any]] {
        [
            ["type": "text", "text": text.isEmpty ? " " : text],
            ["type": "image_url", "image_url": ["url": imageDataURL]]
        ]
    }

    static func dataURLParts(from dataURL: String) -> (mediaType: String, base64: String)? {
        guard dataURL.hasPrefix("data:"), let commaIdx = dataURL.firstIndex(of: ",") else { return nil }
        let header = String(dataURL[dataURL.index(dataURL.startIndex, offsetBy: 5)..<commaIdx])
        guard header.lowercased().contains(";base64") else { return nil }
        let mime = String(header.split(separator: ";").first ?? "image/jpeg").lowercased()
        let allowed = ["image/jpeg", "image/png", "image/gif", "image/webp"]
        let mediaType = allowed.contains(mime) ? mime : "image/jpeg"
        let b64 = String(dataURL[dataURL.index(after: commaIdx)...])
        guard !b64.isEmpty else { return nil }
        return (mediaType, b64)
    }

    /// 把 OpenAI 形状的 user content（String 或多模态数组）转成 Anthropic content blocks。
    static func anthropicUserBlocks(from content: Any?) -> [[String: Any]] {
        if let s = content as? String {
            let t = s.isEmpty ? " " : s
            return [["type": "text", "text": t]]
        }
        guard let arr = content as? [[String: Any]] else {
            let t = plainText(from: content)
            return [["type": "text", "text": t.isEmpty ? " " : t]]
        }
        var blocks: [[String: Any]] = []
        for b in arr {
            let type = b["type"] as? String ?? "text"
            if type == "image_url", let img = b["image_url"] as? [String: Any],
               let urlStr = img["url"] as? String, let parts = dataURLParts(from: urlStr) {
                blocks.append([
                    "type": "image",
                    "source": ["type": "base64", "media_type": parts.mediaType, "data": parts.base64]
                ])
            } else if type == "image", let source = b["source"] as? [String: Any] {
                blocks.append(["type": "image", "source": source])
            } else {
                let t = b["text"] as? String ?? plainText(from: b["text"])
                if !t.isEmpty { blocks.append(["type": "text", "text": t]) }
            }
        }
        return blocks.isEmpty ? [["type": "text", "text": " "]] : blocks
    }
}
