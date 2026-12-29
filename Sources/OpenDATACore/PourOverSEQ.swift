import Foundation

// MARK: - 手冲 SEQ（≤10 段变温变流编排，跳出机身原生 4 段限制）

public struct PourOverStepSpec: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    public var volumeMl: Int
    public var temperatureC: Int
    public var flowMlS: Double
    public var restAfterSeconds: Int

    public init(id: UUID = UUID(), label: String, volumeMl: Int, temperatureC: Int, flowMlS: Double, restAfterSeconds: Int) {
        self.id = id
        self.label = label
        self.volumeMl = volumeMl
        self.temperatureC = temperatureC
        self.flowMlS = flowMlS
        self.restAfterSeconds = restAfterSeconds
    }
}

public enum PourOverSEQLogic {
    public static let maxSteps = 10
    public static let minSettleSeconds = 4
    public static let maxSettleSeconds = 180
    public static let minTempC = 80
    public static let maxTempC = 105
    public static let maxAdjacentTempDiffC = 5

    public static func estimatedPourSeconds(volumeMl: Int, flowMlS: Double) -> Int {
        max(1, Int(ceil(Double(volumeMl) / max(0.5, flowMlS))))
    }

    /// 把任意温度序列平滑收敛到 80...105°C 且相邻温差 <= 5°C。返回收敛后的温度与是否发生收敛。
    public static func smoothTemperatures(_ raw: [Int]) -> (temps: [Int], changed: Bool) {
        guard !raw.isEmpty else { return ([], false) }
        var result = raw.map { min(maxTempC, max(minTempC, $0)) }
        var changed = result != raw
        // 多趟前向+后向约束投影，保证相邻差 <= 5
        for _ in 0..<16 {
            for i in 1..<result.count {
                if result[i] > result[i - 1] + maxAdjacentTempDiffC {
                    result[i] = result[i - 1] + maxAdjacentTempDiffC
                    changed = true
                } else if result[i] < result[i - 1] - maxAdjacentTempDiffC {
                    result[i] = result[i - 1] - maxAdjacentTempDiffC
                    changed = true
                }
                result[i] = min(maxTempC, max(minTempC, result[i]))
            }
            for i in stride(from: result.count - 2, through: 0, by: -1) {
                if result[i] > result[i + 1] + maxAdjacentTempDiffC {
                    result[i] = result[i + 1] + maxAdjacentTempDiffC
                    changed = true
                } else if result[i] < result[i + 1] - maxAdjacentTempDiffC {
                    result[i] = result[i + 1] - maxAdjacentTempDiffC
                    changed = true
                }
                result[i] = min(maxTempC, max(minTempC, result[i]))
            }
        }
        return (result, changed)
    }

    public static func validationIssues(steps: [PourOverStepSpec]) -> [String] {
        var issues: [String] = []
        if steps.isEmpty || steps.count > maxSteps {
            issues.append("手冲 SEQ 段数需为 1~\(maxSteps) 段（当前 \(steps.count) 段）")
        }
        let smoothed = smoothTemperatures(steps.map { $0.temperatureC })
        if smoothed.changed {
            issues.append("相邻段水温差不能超过 \(maxAdjacentTempDiffC)°C（且水温范围 \(minTempC)~\(maxTempC)°C）")
        }
        for (idx, s) in steps.enumerated() {
            if !(2...800).contains(s.volumeMl) { issues.append("第 \(idx + 1) 段注水量需在 2~800 mL 之间") }
            if !(minTempC...maxTempC).contains(s.temperatureC) { issues.append("第 \(idx + 1) 段水温需在 \(minTempC)~\(maxTempC)°C 之间") }
            if !(1.0...10.0).contains(s.flowMlS) { issues.append("第 \(idx + 1) 段流量需在 1.0~10.0 mL/s 之间") }
            if idx < steps.count - 1 && !(minSettleSeconds...maxSettleSeconds).contains(s.restAfterSeconds) {
                issues.append("第 \(idx + 1) 段后浸泡时间需在 \(minSettleSeconds)~\(maxSettleSeconds) 秒之间")
            }
        }
        return issues
    }

    public static func buildProfile(name: String, doseG: Double, mode: String,
                                    steps: [PourOverStepSpec], extraNote: String = "") -> BrewProfile {
        let safeSteps = steps.prefix(maxSteps)
        let temps = smoothTemperatures(safeSteps.map { $0.temperatureC }).temps
        let totalMl = safeSteps.reduce(0) { $0 + $1.volumeMl }
        var stages: [BrewStage] = []
        for (idx, s) in safeSteps.enumerated() {
            let isLast = idx == safeSteps.count - 1
            let rest = isLast ? 0 : min(maxSettleSeconds, max(minSettleSeconds, s.restAfterSeconds))
            let dur = estimatedPourSeconds(volumeMl: s.volumeMl, flowMlS: s.flowMlS)
            stages.append(BrewStage(label: s.label.isEmpty ? "第 \(idx + 1) 段" : s.label,
                                    duration: dur, priority: .flow, pressure: 0,
                                    flow: min(10.0, max(1.0, s.flowMlS)), waitAfter: rest,
                                    tempC: Double(temps[idx]), targetWaterMl: Double(s.volumeMl)))
        }
        let baseTemp = temps.first ?? min(maxTempC, max(minTempC, 93))
        let summary = safeSteps.map { "\($0.temperatureC)°C/\($0.volumeMl)ml" }.joined(separator: " → ")
        var notes = "手冲 SEQ · \(String(format: "%.0fg", doseG)) 粉 · \(steps.count) 段共 \(totalMl)ml · \(summary)"
        if !extraNote.isEmpty { notes += "\n" + extraNote }
        return BrewProfile(name: name, notes: notes, roastTag: "手冲",
                           brewTempC: baseTemp, finishKind: .volume, finishValue: Double(totalMl),
                           stages: stages, isPourOverSeq: true, pourOverMode: mode)
    }

    public static func steps(from profile: BrewProfile) -> [PourOverStepSpec] {
        profile.stages.prefix(maxSteps).map { s in
            let vol = Int((s.targetWaterMl ?? (Double(s.duration) * max(1, s.flow))).rounded())
            let temp = Int((s.tempC ?? Double(profile.brewTempC)).rounded())
            return PourOverStepSpec(label: s.label, volumeMl: max(2, min(800, vol)),
                                    temperatureC: min(maxTempC, max(minTempC, temp)),
                                    flowMlS: s.priority == .flow ? min(10, max(1, s.flow)) : min(10, max(1, s.flow == 0 ? 4.0 : s.flow)),
                                    restAfterSeconds: min(maxSettleSeconds, max(minSettleSeconds, s.waitAfter)))
        }
    }

    /// 精选起手模板（全部满足 ≤10 段、水温 80~105°C、相邻温差 ≤5°C、浸泡 ≥4s）
    public static let starterProfiles: [BrewProfile] = [
        buildProfile(name: "SEQ · 浅烘均衡五段", doseG: 15, mode: "machine", steps: [
            PourOverStepSpec(label: "闷蒸", volumeMl: 45, temperatureC: 93, flowMlS: 4.0, restAfterSeconds: 18),
            PourOverStepSpec(label: "第 2 段", volumeMl: 45, temperatureC: 93, flowMlS: 4.0, restAfterSeconds: 18),
            PourOverStepSpec(label: "第 3 段", volumeMl: 45, temperatureC: 93, flowMlS: 4.0, restAfterSeconds: 18),
            PourOverStepSpec(label: "第 4 段", volumeMl: 45, temperatureC: 93, flowMlS: 4.0, restAfterSeconds: 18),
            PourOverStepSpec(label: "第 5 段", volumeMl: 45, temperatureC: 93, flowMlS: 4.0, restAfterSeconds: 0),
        ], extraNote: "15g 粉 / 225ml 水 · 每 30 秒周期注水 45ml，均衡甜感与层次。"),
        buildProfile(name: "SEQ · 粕谷哲 4:6 思路", doseG: 15, mode: "machine", steps: [
            PourOverStepSpec(label: "甜感段 1", volumeMl: 45, temperatureC: 95, flowMlS: 4.0, restAfterSeconds: 34),
            PourOverStepSpec(label: "甜感段 2", volumeMl: 45, temperatureC: 95, flowMlS: 4.0, restAfterSeconds: 18),
            PourOverStepSpec(label: "平衡段 3", volumeMl: 45, temperatureC: 90, flowMlS: 4.5, restAfterSeconds: 20),
            PourOverStepSpec(label: "平衡段 4", volumeMl: 45, temperatureC: 90, flowMlS: 4.5, restAfterSeconds: 20),
            PourOverStepSpec(label: "收尾段 5", volumeMl: 45, temperatureC: 90, flowMlS: 4.5, restAfterSeconds: 0),
        ], extraNote: "15g 粉 / 225ml 水 · 前两段高温定甜酸骨架，后三段降 5°C 柔化苦味与涩感。"),
        buildProfile(name: "SEQ · 混水温降五段", doseG: 15, mode: "machine", steps: [
            PourOverStepSpec(label: "高温润湿", volumeMl: 50, temperatureC: 95, flowMlS: 4.0, restAfterSeconds: 23),
            PourOverStepSpec(label: "第 2 段", volumeMl: 45, temperatureC: 95, flowMlS: 4.0, restAfterSeconds: 19),
            PourOverStepSpec(label: "温降 3", volumeMl: 45, temperatureC: 90, flowMlS: 4.0, restAfterSeconds: 19),
            PourOverStepSpec(label: "温降 4", volumeMl: 45, temperatureC: 90, flowMlS: 4.0, restAfterSeconds: 19),
            PourOverStepSpec(label: "温降 5", volumeMl: 45, temperatureC: 90, flowMlS: 4.0, restAfterSeconds: 0),
        ], extraNote: "15g 粉 / 230ml 水 · 前段 95°C 激发香气，第 3 段起 90°C 防后段过萃。"),
        buildProfile(name: "SEQ · 粕谷哲十段萃", doseG: 20, mode: "machine", steps: [
            PourOverStepSpec(label: "第 1 段 闷蒸", volumeMl: 30, temperatureC: 95, flowMlS: 5.0, restAfterSeconds: 24),
        ] + (2...10).map { i in
            PourOverStepSpec(label: "第 \(i) 段", volumeMl: 30, temperatureC: 95, flowMlS: 5.0, restAfterSeconds: i == 10 ? 0 : 9)
        }, extraNote: "20g 粉 / 10 次 30ml 脉冲注水共 300ml · 小水量高频扰动萃出高干净度。"),
        buildProfile(name: "SEQ · 深烘柔和四段", doseG: 15, mode: "machine", steps: [
            PourOverStepSpec(label: "低温闷蒸", volumeMl: 40, temperatureC: 88, flowMlS: 3.0, restAfterSeconds: 21),
            PourOverStepSpec(label: "第 2 段", volumeMl: 50, temperatureC: 88, flowMlS: 3.0, restAfterSeconds: 18),
            PourOverStepSpec(label: "第 3 段", volumeMl: 50, temperatureC: 88, flowMlS: 3.0, restAfterSeconds: 18),
            PourOverStepSpec(label: "第 4 段", volumeMl: 50, temperatureC: 88, flowMlS: 3.0, restAfterSeconds: 0),
        ], extraNote: "15g 粉 / 190ml 水 · 88°C 低水温慢流减少深烘焦苦与燥感。"),
        buildProfile(name: "SEQ · 浅烘快冲三段", doseG: 14, mode: "machine", steps: [
            PourOverStepSpec(label: "快速闷蒸", volumeMl: 60, temperatureC: 92, flowMlS: 5.0, restAfterSeconds: 18),
            PourOverStepSpec(label: "主萃第 2 段", volumeMl: 75, temperatureC: 92, flowMlS: 5.0, restAfterSeconds: 15),
            PourOverStepSpec(label: "主萃第 3 段", volumeMl: 75, temperatureC: 92, flowMlS: 5.0, restAfterSeconds: 0),
        ], extraNote: "14g 粉 / 210ml 水 · 约 1 分钟快冲，突出明亮花果酸香。"),
    ]
}

// MARK: - xBloom 分享链接导入

public enum XBloomLinkTarget: Equatable, Sendable {
    case shareId(String, isChina: Bool)
    case collectiveId(Int64)

    public var shareIdValue: String? {
        if case .shareId(let s, _) = self { return s }
        return nil
    }
    public var isChina: Bool {
        if case .shareId(_, let cn) = self { return cn }
        return false
    }

    public var recipeDetailEndpoint: String {
        isChina ? "https://clientcn-api.xbloomcoffee.cn/RecipeDetail.html" : "https://client-api.xbloom.com/RecipeDetail.html"
    }
    public var shareReferer: String {
        isChina ? "https://share-h5.xbloomcoffee.cn/" : "https://share-h5.xbloom.com/"
    }
}

public enum XBloomLinkParser {
    private static func isValidHost(_ host: String) -> Bool {
        let h = host.lowercased()
        for base in ["xbloom.com", "xbloom.cn", "xbloomcoffee.com", "xbloomcoffee.cn"] {
            if h == base || h.hasSuffix("." + base) { return true }
        }
        return false
    }

    public static func parse(_ raw: String) -> XBloomLinkTarget? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 8192 else { return nil }
        // 优先提取文本里的 URL（支持用户直接粘贴小红书/微信整段分享文案）
        let pattern = #"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            let matches = regex.matches(in: text, options: [], range: range)
            for m in matches {
                guard let r = Range(m.range, in: text) else { continue }
                var candidate = String(text[r])
                while let last = candidate.last, ".,;)]}。，；】".contains(last) { candidate.removeLast() }
                if let t = parseSingleURL(candidate) { return t }
            }
        }
        return parseSingleURL(text)
    }

    private static func parseSingleURL(_ candidate: String) -> XBloomLinkTarget? {
        guard let comps = URLComponents(string: candidate), let scheme = comps.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = comps.host?.lowercased(), isValidHost(host) else { return nil }
        if let queryItems = comps.queryItems,
           let idItem = queryItems.first(where: { $0.name == "id" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
           !idItem.isEmpty, idItem.count <= 256 {
            let isCN = host.hasSuffix(".cn") || host == "xbloom.cn" || host == "xbloomcoffee.cn"
            return .shareId(idItem, isChina: isCN)
        }
        if host == "collective.xbloom.com" {
            let parts = comps.path.split(separator: "/")
            if parts.count == 2, parts[0] == "recipe", let num = Int64(parts[1]), num > 0 {
                return .collectiveId(num)
            }
        }
        return nil
    }
}

public struct XBloomImportedRecipe: Sendable {
    public var profile: BrewProfile
    public var doseG: Double?
    public var grinderSize: Int?
    public var grinderRpm: Int?
    public var cupTypeName: String
    public var bypassVolumeMl: Int?
    public var bypassTempC: Int?
    public var notices: [String]
}

public enum XBloomImportError: LocalizedError {
    case invalidLink
    case network(String)
    case refused(String)
    case malformed(String)
    case unsupportedTea
    case unsupportedCount(Int)
    case tempOutOfRange(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidLink: return "未识别到有效的 xBloom 分享链接（支持 xbloom.com / xbloomcoffee.cn 的 ?id= 链接，以及 collective.xbloom.com/recipe/数字 链接）"
        case .network(let m): return "拉取 xBloom 配方失败：\(m)"
        case .refused(let m): return "xBloom 接口未返回配方：\(m.isEmpty ? "分享链接已失效或不存在" : m)"
        case .malformed(let m): return "xBloom 配方数据格式异常：\(m)"
        case .unsupportedTea: return "这是一条茶饮配方（非咖啡冲煮），暂不支持导入到咖啡 SEQ"
        case .unsupportedCount(let n): return "xBloom 配方段数为 \(n) 段，超出支持的 1~10 段范围"
        case .tempOutOfRange(let t): return "配方水温 \(t)°C 超出 DATA-S 支持的 80~105°C 范围"
        }
    }
}

public enum XBloomImporter {
    private static let collectiveEndpoint = "https://collective-api.xbloom.com/communityRecipe/recipe/detail"

    public static func importFromLink(_ rawInput: String) async throws -> XBloomImportedRecipe {
        guard let target = XBloomLinkParser.parse(rawInput) else { throw XBloomImportError.invalidLink }
        let shareTarget: XBloomLinkTarget
        switch target {
        case .shareId:
            shareTarget = target
        case .collectiveId(let cid):
            shareTarget = try await resolveCollective(communityRecipeId: cid)
        }
        guard case .shareId(let shareId, _) = shareTarget else { throw XBloomImportError.invalidLink }
        guard let detailURL = URL(string: shareTarget.recipeDetailEndpoint) else { throw XBloomImportError.invalidLink }
        var req = URLRequest(url: detailURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue(shareTarget.shareReferer, forHTTPHeaderField: "Referer")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "tableIdOfRSA": shareId,
            "interfaceVersion": 19700101,
            "skey": "testskey"
        ])
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw XBloomImportError.network("HTTP \(http.statusCode)")
        }
        return try mapRecipeDetailData(data)
    }

    private static func resolveCollective(communityRecipeId: Int64) async throws -> XBloomLinkTarget {
        guard let endpointURL = URL(string: collectiveEndpoint) else { throw XBloomImportError.invalidLink }
        var req = URLRequest(url: endpointURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["id": communityRecipeId, "type": 1])
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["code"] as? NSNumber)?.intValue == 200,
              let d = root["data"] as? [String: Any],
              let link = d["shareRecipeLink"] as? String,
              let target = XBloomLinkParser.parse(link) else {
            throw XBloomImportError.refused("Collective 配方未提供可解析的分享链接")
        }
        return target
    }

    /// 纯函数 JSON 映射（与网络解耦，便于单测覆盖）
    public static func mapRecipeDetailData(_ data: Data) throws -> XBloomImportedRecipe {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw XBloomImportError.malformed("响应不是合法 JSON 对象")
        }
        guard (root["result"] as? String) == "success" else {
            throw XBloomImportError.refused((root["info"] as? String) ?? "")
        }
        guard let vo = root["recipeVo"] as? [String: Any] else {
            throw XBloomImportError.malformed("缺少 recipeVo")
        }
        let cupType = (vo["cupType"] as? NSNumber)?.intValue ?? 1
        if cupType == 4 { throw XBloomImportError.unsupportedTea }

        guard let pourList = vo["pourList"] as? [[String: Any]] else {
            throw XBloomImportError.malformed("缺少 pourList")
        }
        let declaredCount = (vo["pourCount"] as? NSNumber)?.intValue ?? pourList.count
        let count = min(declaredCount, pourList.count)
        guard (1...PourOverSEQLogic.maxSteps).contains(count) else {
            throw XBloomImportError.unsupportedCount(count)
        }

        var steps: [PourOverStepSpec] = []
        var rawTemps: [Int] = []
        var clampedPauseCount = 0
        var hasPatternOrVibration = false

        for idx in 0..<count {
            let obj = pourList[idx]
            let rawTemp = (obj["temperature"] as? NSNumber)?.doubleValue ?? 93
            let tempC = Int(rawTemp.rounded())
            guard (PourOverSEQLogic.minTempC...PourOverSEQLogic.maxTempC).contains(tempC) else {
                throw XBloomImportError.tempOutOfRange(tempC)
            }
            let vol = Int(((obj["volume"] as? NSNumber)?.doubleValue ?? 0).rounded())
            guard (2...800).contains(vol) else {
                throw XBloomImportError.malformed("第 \(idx + 1) 段水量 \(vol) ml 超出范围")
            }
            let flow = (obj["flowRate"] as? NSNumber)?.doubleValue ?? 4.0
            guard flow >= 1.0 && flow <= 10.0 else {
                throw XBloomImportError.malformed("第 \(idx + 1) 段流量 \(flow) ml/s 超出 1.0~10.0 范围")
            }
            let pause = max(0, Int(((obj["pausing"] as? NSNumber)?.doubleValue ?? 0).rounded()))
            let isLast = idx == count - 1
            let rest = isLast ? 0 : min(PourOverSEQLogic.maxSettleSeconds, max(PourOverSEQLogic.minSettleSeconds, pause))
            if !isLast && pause < PourOverSEQLogic.minSettleSeconds { clampedPauseCount += 1 }
            let pattern = (obj["pattern"] as? NSNumber)?.intValue ?? 2
            let vibBefore = (obj["isEnableVibrationBefore"] as? NSNumber)?.intValue == 1
            let vibAfter = (obj["isEnableVibrationAfter"] as? NSNumber)?.intValue == 1
            if (1...3).contains(pattern) || vibBefore || vibAfter { hasPatternOrVibration = true }
            let labelRaw = (obj["theName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label = labelRaw.isEmpty ? (idx == 0 ? "闷蒸" : "第 \(idx + 1) 段") : String(labelRaw.prefix(24))
            steps.append(PourOverStepSpec(label: label, volumeMl: vol, temperatureC: tempC,
                                          flowMlS: (flow * 10).rounded() / 10, restAfterSeconds: rest))
            rawTemps.append(tempC)
        }

        let smoothed = PourOverSEQLogic.smoothTemperatures(rawTemps)
        for idx in 0..<steps.count { steps[idx].temperatureC = smoothed.temps[idx] }

        let podsName = ((vo["podsVo"] as? [String: Any])?["theName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawName = (vo["theName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let baseName = !rawName.isEmpty ? rawName : (!podsName.isEmpty ? podsName : "xBloom 配方")
        let recipeName = String((baseName.lowercased().contains("xbloom") ? baseName : "xBloom · \(baseName)").prefix(80))

        let dose = (vo["dose"] as? NSNumber)?.doubleValue
        let doseG = (dose != nil && dose! >= 5.0 && dose! <= 50.0) ? (dose! * 10).rounded() / 10 : nil

        var grinderSize: Int? = nil
        var grinderRpm: Int? = nil
        if (vo["isSetGrinderSize"] as? NSNumber)?.intValue == 1, let g = (vo["grinderSize"] as? NSNumber)?.doubleValue, g >= 1 && g <= 80 {
            grinderSize = Int(g.rounded())
            let rpm = (vo["rpm"] as? NSNumber)?.intValue ?? 0
            if rpm >= 60 && rpm <= 120 { grinderRpm = rpm }
        }

        let cupTypeName: String
        if let cn = (vo["cupTypeName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !cn.isEmpty {
            cupTypeName = cn
        } else {
            switch cupType { case 1: cupTypeName = "XPOD"; case 2: cupTypeName = "OMNI"; case 3: cupTypeName = "OTHER"; default: cupTypeName = "手冲滤杯" }
        }

        var bypassMl: Int? = nil
        var bypassTemp: Int? = nil
        if (vo["isEnableBypassWater"] as? NSNumber)?.intValue == 1,
           let bv = (vo["bypassVolume"] as? NSNumber)?.doubleValue, bv >= 1.0 {
            bypassMl = Int(bv.rounded())
            bypassTemp = Int(((vo["bypassTemp"] as? NSNumber)?.doubleValue ?? 90).rounded())
        }

        var notices: [String] = []
        if smoothed.changed {
            let minRaw = rawTemps.min() ?? 0, maxRaw = rawTemps.max() ?? 0
            notices.append("原配方水温跨度 \(minRaw)~\(maxRaw)°C，已按 DATA-S 相邻段变温规则平滑收敛至相邻温差 ≤5°C（首段 \(smoothed.temps.first ?? 93)°C）")
        }
        if clampedPauseCount > 0 {
            notices.append("\(clampedPauseCount) 段停水浸泡时间短于 \(PourOverSEQLogic.minSettleSeconds)s，已自动补足到至少 \(PourOverSEQLogic.minSettleSeconds)s 保证萃取出味")
        }
        if hasPatternOrVibration {
            notices.append("xBloom 注水画圈轨迹与震粉指令不直接套用到 DATA-S 花洒：DATA-S 按各段流量匀速均匀喷淋")
        }
        if let bm = bypassMl {
            notices.append("原配方含旁路补水 \(bm)ml（\(bypassTemp ?? 90)°C）：未混入过粉水量，建议在冲煮完成后手动兑入旁路水（口感更干净）")
        }

        var noteLines: [String] = []
        if let d = doseG { noteLines.append("参考粉量 \(String(format: "%.1fg", d))") }
        noteLines.append("滤杯 \(cupTypeName)")
        if let gs = grinderSize { noteLines.append("参考 xBloom 研磨 \(gs)\(grinderRpm.map { " / \($0)rpm" } ?? "")（仅作参考，请按手磨/电磨实际刻度调整）") }
        if !notices.isEmpty { noteLines.append(contentsOf: notices) }

        let profile = PourOverSEQLogic.buildProfile(name: recipeName, doseG: doseG ?? 15, mode: "machine", steps: steps,
                                                    extraNote: noteLines.joined(separator: "\n"))
        return XBloomImportedRecipe(profile: profile, doseG: doseG, grinderSize: grinderSize, grinderRpm: grinderRpm,
                                    cupTypeName: cupTypeName, bypassVolumeMl: bypassMl, bypassTempC: bypassTemp, notices: notices)
    }
}
