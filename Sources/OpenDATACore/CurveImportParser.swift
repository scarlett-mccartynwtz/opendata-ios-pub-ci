import Foundation

public struct ImportedCurveCandidate: Sendable {
    public var profile: BrewProfile
    public var warnings: [String]

    public init(profile: BrewProfile, warnings: [String]) {
        self.profile = profile
        self.warnings = warnings
    }
}

public struct RejectedCurveItem: Sendable {
    public var label: String
    public var reason: String

    public init(label: String, reason: String) {
        self.label = label
        self.reason = reason
    }
}

public struct CurveImportPreview: Sendable {
    public var candidates: [ImportedCurveCandidate]
    public var rejected: [RejectedCurveItem]
    public var isFullBackup: Bool
    public var cleanJSONData: Data?
    public var parseError: String?

    public init(candidates: [ImportedCurveCandidate], rejected: [RejectedCurveItem],
                isFullBackup: Bool = false, cleanJSONData: Data? = nil, parseError: String? = nil) {
        self.candidates = candidates
        self.rejected = rejected
        self.isFullBackup = isFullBackup
        self.cleanJSONData = cleanJSONData
        self.parseError = parseError
    }

    public var canImportCurves: Bool { !candidates.isEmpty }
}

/// 曲线 JSON 宽容导入解析器（Core 纯逻辑，跨端与容错对齐）：
/// - 支持 UTF-8/UTF-16 BOM、markdown ```json 围栏、聊天前后杂文字、多段 JSON 代码块、尾随逗号、微信中文弯引号二次容错；
/// - 支持 OpenDATA.Profile 信封、裸 BrewProfile（缺 notes/roastTag/autoLink/isAI/updatedAt 等非关键字段也可导入）、
///   顶层数组批量、OpenDATA.Backup 备份中提取曲线（不碰豆仓/历史）、data/recipe 等嵌套包装；
/// - 完整保留手冲字段（isPourOverSeq / pourOverMode / tempC / targetWaterMl / stageWeightG / totalWaterMl / 压力斜坡），
///   兼容安卓数字 updatedAt 与 iOS ISO8601 updatedAt；
/// - 支持 iOS 自由手滑 recording 原生无损轨迹导入（优先 FreeCurveLosslessBuilder 构建连续表曲线）。
public enum CurveImportParser {

    public static func preview(from data: Data) -> CurveImportPreview {
        var text: String? = nil
        // 去 UTF-8 BOM 后尝试 UTF-8 解码
        let noBom: Data
        if data.count >= 3, data[data.startIndex] == 0xEF, data[data.startIndex + 1] == 0xBB, data[data.startIndex + 2] == 0xBF {
            noBom = data.subdata(in: (data.startIndex + 3)..<data.endIndex)
        } else {
            noBom = data
        }
        text = String(data: noBom, encoding: .utf8)
        if text == nil || text!.isEmpty {
            text = String(data: data, encoding: .utf16)
        }
        return preview(from: text ?? String(decoding: data, as: UTF8.self))
    }

    public static func preview(from rawText: String) -> CurveImportPreview {
        if let qrPreview = CurveQRShareCodec.previewIfSharedInput(rawText) {
            return qrPreview
        }
        return previewJSON(from: rawText)
    }

    /// 纯 JSON 曲线导入解析（与二维码短链接解码共用同一套清洗/校验/预览管线）
    static func previewJSON(from rawText: String) -> CurveImportPreview {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return CurveImportPreview(candidates: [], rejected: [], parseError: "内容为空，请先选择 .json 文件或粘贴曲线 JSON")
        }

        // 1. 优先提取 markdown 代码块，再兜底扫描整段文本中的平衡 JSON 块
        var sources: [String] = []
        if let regex = try? NSRegularExpression(pattern: "```[a-zA-Z]*\\s*([\\s\\S]*?)```") {
            let ns = trimmed as NSString
            let matches = regex.matches(in: trimmed, range: NSRange(location: 0, length: ns.length))
            for m in matches where m.numberOfRanges >= 2 {
                let inner = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.isEmpty { sources.append(inner) }
            }
        }
        sources.append(trimmed)

        var roots: [JSONValue] = []
        var cleanCandidateData: Data? = nil
        var lastError: String? = nil
        var failedBlockCount = 0

        let codeSources = Array(sources.dropLast()) // 前 n-1 个是 markdown 代码块
        let wholeTextSource = sources.last ?? trimmed

        func scanSource(_ src: String) {
            let blocks = findBalancedBlocks(in: src)
            for block in blocks {
                let variants = blockVariants(block)
                for variant in variants {
                    if let data = variant.data(using: .utf8), let v = try? JSONValue.parse(data) {
                        roots.append(v)
                        if cleanCandidateData == nil { cleanCandidateData = data }
                        break
                    }
                }
                if !variants.isEmpty { failedBlockCount += 1 }
            }
        }

        // 1) 先把所有 markdown 代码块中的有效 JSON 全部收集（支持一次复制多段代码块）
        for codeSrc in codeSources {
            scanSource(codeSrc)
        }
        // 2) 代码块内没有可用 JSON 时，才回退扫描整段原文（避免同一份代码块被整段重复提取）
        if roots.isEmpty {
            scanSource(wholeTextSource)
            if roots.isEmpty, codeSources.isEmpty {
                let errBlocks = findBalancedBlocks(in: wholeTextSource)
                if errBlocks.isEmpty && failedBlockCount == 0 {
                    lastError = "JSON 括号未闭合（可能被聊天软件折叠或截断），建议保存为 .json 文件后用「选择 .json 文件」导入"
                } else if failedBlockCount > 0 {
                    lastError = "JSON 格式有误（检查引号、逗号与括号，微信弯引号或缺逗号），建议直接选择 .json 文件导入"
                }
            }
        }

        // 容错：若块扫描因中文括号等未提取到块，尝试去尾随逗号后整段 parse
        if roots.isEmpty, let data = trimmed.data(using: .utf8), let v = try? JSONValue.parse(data) {
            roots.append(v)
            cleanCandidateData = data
        }

        guard !roots.isEmpty else {
            let detail = lastError ?? "未找到完整的 JSON 对象 {} 或数组 []（若从微信复制长文本，可能被折叠截断，建议改用「选择文件」导入 .json）"
            return CurveImportPreview(candidates: [], rejected: [], parseError: "无法解析 JSON：\(detail)")
        }

        // 2. 解包出曲线字典列表
        var curveDicts: [[String: JSONValue]] = []
        var rejected: [RejectedCurveItem] = []
        var isFullBackup = false
        for root in roots {
            collectCurveDicts(from: root, into: &curveDicts, rejected: &rejected, isFullBackup: &isFullBackup, depth: 0)
        }

        guard !curveDicts.isEmpty else {
            let reason = rejected.first?.reason ?? "JSON 中未找到曲线数据（需包含 stages 分段数组、profile 对象、profiles 数组或 recording 轨迹）"
            return CurveImportPreview(candidates: [], rejected: rejected, isFullBackup: isFullBackup, cleanJSONData: cleanCandidateData, parseError: reason)
        }

        // 3. 逐条构建与安全清洗
        let limit = min(curveDicts.count, 50)
        if curveDicts.count > 50 {
            rejected.append(RejectedCurveItem(label: "批量曲线", reason: "单次最多导入 50 条，已截取前 50 条"))
        }
        var candidates: [ImportedCurveCandidate] = []
        for i in 0..<limit {
            let m = curveDicts[i]
            let label = firstString(m, ["name"]) ?? "第 \(i + 1) 条曲线"
            do {
                let (p, warns) = try buildCurve(from: m)
                candidates.append(ImportedCurveCandidate(profile: p, warnings: warns))
            } catch {
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                rejected.append(RejectedCurveItem(label: label, reason: msg))
            }
        }

        return CurveImportPreview(
            candidates: candidates,
            rejected: rejected,
            isFullBackup: isFullBackup,
            cleanJSONData: cleanCandidateData,
            parseError: nil
        )
    }

    private enum CurveImportError: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self { case .invalid(let m): return m }
        }
    }

    // ==================== 顶层解包 ====================

    private static func collectCurveDicts(from node: JSONValue,
                                          into acc: inout [[String: JSONValue]],
                                          rejected: inout [RejectedCurveItem],
                                          isFullBackup: inout Bool,
                                          depth: Int) {
        if depth > 8 { return }
        if let arr = node.arrayValue {
            for item in arr {
                if item.objectValue != nil || item.arrayValue != nil {
                    collectCurveDicts(from: item, into: &acc, rejected: &rejected, isFullBackup: &isFullBackup, depth: depth + 1)
                }
            }
            return
        }
        guard let map = node.objectValue else { return }

        let format = (map["format"]?.stringValue ?? "")
        let profilesArr = map["profiles"]?.arrayValue
        let curvesArr = map["curves"]?.arrayValue

        if format == "OpenDATA.Backup" || (profilesArr != nil && (map["beans"] != nil || map["shots"] != nil)) {
            isFullBackup = true
            if let pa = profilesArr {
                collectCurveDicts(from: .array(pa), into: &acc, rejected: &rejected, isFullBackup: &isFullBackup, depth: depth + 1)
            }
            return
        }
        if let pa = profilesArr {
            collectCurveDicts(from: .array(pa), into: &acc, rejected: &rejected, isFullBackup: &isFullBackup, depth: depth + 1)
            return
        }
        if let ca = curvesArr {
            collectCurveDicts(from: .array(ca), into: &acc, rejected: &rejected, isFullBackup: &isFullBackup, depth: depth + 1)
            return
        }

        if let innerProfile = map["profile"]?.objectValue {
            var merged = innerProfile
            for k in ["name", "notes", "roastTag", "brewTempC"] where merged[k] == nil {
                if let v = map[k] { merged[k] = v }
            }
            if merged["stages"] != nil || merged["recording"] != nil {
                acc.append(merged)
                return
            }
        }

        if map["stages"] != nil || map["recording"] != nil || isOpenHoyiSequenceMap(map) {
            acc.append(map)
            return
        }

        for key in ["data", "result", "recipe", "payload", "item", "content"] {
            if let child = map[key], child.objectValue != nil || child.arrayValue != nil {
                let before = acc.count
                collectCurveDicts(from: child, into: &acc, rejected: &rejected, isFullBackup: &isFullBackup, depth: depth + 1)
                if acc.count > before { return }
            }
        }

        let label = (map["name"]?.stringValue) ?? (format.isEmpty ? "未识别 JSON 对象" : format)
        rejected.append(RejectedCurveItem(label: label, reason: "该对象不包含曲线 stages 分段或 profile 字段"))
    }

    // ==================== 单条曲线构建与清洗 ====================

    private static func buildCurve(from map: [String: JSONValue]) throws -> (BrewProfile, [String]) {
        if isOpenHoyiSequenceMap(map) {
            return try buildOpenHoyiSequence(from: map)
        }
        if isOpenHoyiLocalMap(map) {
            return try buildOpenHoyiLocalCurve(from: map)
        }
        var warnings: [String] = []
        let rawStagesArr = map["stages"]?.arrayValue ?? []
        let recordingObj = map["recording"]?.objectValue

        let name = firstString(map, ["name", "title", "label"]) ?? "导入曲线"
        let notes = firstString(map, ["notes", "note", "description", "reason"]) ?? ""
        let roastTag = firstString(map, ["roastTag", "roast", "roastLevel"]) ?? "通用"
        let rawTemp = firstDouble(map, ["brewTempC", "temperature", "tempC"]) ?? 93.0
        let tempInt = min(max(safeInt(rawTemp.rounded(), default: 93), 75), 105)
        if tempInt != safeInt(rawTemp.rounded(), default: 93) {
            warnings.append("设定水温超出 75–105°C 范围，已调整为 \(tempInt)°C")
        }

        let kindRaw = (firstString(map, ["finishKind", "targetType", "stopType"]) ?? "").lowercased()
        let kind: FinishKind = (kindRaw == "volume" || kindRaw == "ml" || kindRaw == "flow" || kindRaw == "water") ? .volume : .weight

        // 自由手滑录制轨迹曲线：若 stages 缺失/为空，且 recording 有效，优先无损构建原生连续轨迹曲线
        if rawStagesArr.isEmpty, let recObj = recordingObj, let rec = buildRecording(from: recObj) {
            let defaultFinish: Double = kind == .weight ? 36.0 : 60.0
            let rawFinish = firstDouble(map, ["finishValue", "targetYieldG", "targetWeight", "targetWeightG"]) ?? defaultFinish
            let finish = kind == .weight ? min(max(rawFinish, 5.0), 200.0) : min(max(rawFinish, 5.0), 300.0)
            if let built = FreeCurveLosslessBuilder.build(recording: rec, brewTempC: tempInt, name: String(name.prefix(60)), finishKind: kind, finishValue: finish) {
                var p = built
                p.notes = notes
                p.roastTag = String(roastTag.prefix(20))
                p.isPourOverSeq = false
                p.isAI = firstBool(map, ["isAI"]) ?? false
                p.id = UUID()
                p.updatedAt = Date()
                let errs = ProfileCompiler.validationErrors(p)
                if errs.isEmpty {
                    warnings.append("已导入原生自由手滑无损轨迹曲线（保留连续 128 点下发能力）")
                    return (p, warnings)
                }
            }
            // 若无损构建校验未过则走下方 stages 采样兜底
        }

        var stages: [BrewStage] = []
        if !rawStagesArr.isEmpty {
            let take = min(rawStagesArr.count, 12)
            if rawStagesArr.count > 12 { warnings.append("原曲线超过 12 段，已保留前 12 段") }
            for i in 0..<take {
                guard let sm = rawStagesArr[i].objectValue else {
                    throw CurveImportError.invalid("第 \(i + 1) 段不是有效的参数对象")
                }
                stages.append(try buildStage(from: sm, index: i, warnings: &warnings))
            }
        } else if let recObj = recordingObj, let rec = buildRecording(from: recObj) {
            stages = sampleRecordingToStages(rec, warnings: &warnings)
        } else {
            throw CurveImportError.invalid("缺少有效的 stages 分段数据（需 1–12 段）")
        }

        // 手冲 SEQ 自动识别（显式标记或 ≥2 段注水量目标或手冲名称/标签）
        let explicitSeq = firstBool(map, ["isPourOverSeq"])
        let waterStages = stages.filter { $0.targetWaterMl != nil }.count
        let looksSeqByText = roastTag.contains("手冲") || name.contains("手冲") || name.lowercased().contains("seq") ||
            (firstString(map, ["brewMethod", "method", "category"])?.lowercased().contains("pour") ?? false)
        let isSeq = (explicitSeq == true) || (explicitSeq != false && (waterStages >= 2 || looksSeqByText))

        let defaultFinish: Double = kind == .weight ? 36.0 : 60.0
        let rawFinish = firstDouble(map, ["finishValue", "targetYieldG", "targetWeight", "targetWeightG", "targetVolumeMl"]) ?? defaultFinish
        let finish = kind == .weight ? min(max(rawFinish, 5.0), 200.0) : min(max(rawFinish, 20.0), 250.0)
        if abs(finish - rawFinish) > 0.05 {
            warnings.append("目标量已调整到机身可下发范围内（当前 \(Int(finish))\(kind == .weight ? "g" : "ml")）")
        }

        let rawWaterMl = firstDouble(map, ["totalWaterMl", "totalWaterTargetMl"])
        let totalWaterMl: Double? = (rawWaterMl != nil && rawWaterMl! >= 20.0 && rawWaterMl! <= 300.0) ? rawWaterMl : nil
        if rawWaterMl != nil && totalWaterMl == nil && rawWaterMl! > 0 {
            warnings.append("总注水量目标超出 20–300mL，已忽略该附加限制")
        }

        let modeRaw = firstString(map, ["pourOverMode"])
        let pourOverMode: String? = isSeq ? (modeRaw == "machine" || modeRaw == "guide" ? modeRaw : "guide") : nil

        var working = stages
        var profile = BrewProfile(
            id: UUID(), name: String(name.prefix(60)), notes: notes, roastTag: String(roastTag.prefix(20)),
            brewTempC: tempInt, finishKind: kind, finishValue: finish,
            autoLink: firstBool(map, ["autoLink"]) ?? false, stages: working,
            isAI: firstBool(map, ["isAI"]) ?? false, updatedAt: Date(),
            recording: nil, isPourOverSeq: isSeq, pourOverMode: pourOverMode, totalWaterMl: totalWaterMl
        )

        // 含液重跳段 / duration=0 的非 SEQ 曲线：统一主控方向，避免混控无法托管
        if profile.requiresStageWeightStepper {
            let modes = Set(working.map { $0.priority })
            if modes.count > 1 {
                let flowCount = working.filter { $0.priority == .flow }.count
                let targetMode: StagePriority = flowCount * 2 > working.count ? .flow : .pressure
                working = working.map { s in
                    var c = s
                    if c.priority != targetMode {
                        if targetMode == .pressure {
                            c.priority = .pressure
                            if c.pressure < 0.5 || c.pressure > 12.0 { c.pressure = 6.0 }
                        } else {
                            c.priority = .flow
                            if c.flow < 0.2 || c.flow > 10.0 { c.flow = 3.0 }
                        }
                    }
                    return c
                }
                warnings.append("原曲线混控且带液重跳段，已统一主控方向为「\(targetMode == .pressure ? "压力" : "流量")优先」")
            }
        }

        // 非 stepper 总时长约束（意式 5–180s；手冲分段亦按 180s 或 SEQ 900s 安全上限等比收敛）
        profile = rebuildProfile(base: profile, stages: working)
        if !profile.requiresStageWeightStepper {
            let maxWall: Double = isSeq ? 180.0 : 180.0
            if profile.plannedWallDuration > maxWall {
                let scale = (maxWall - 10.0) / max(profile.plannedWallDuration, 1.0)
                working = working.map { s in
                    var c = s
                    c.duration = s.duration <= 0 ? 0 : max(1, safeInt((Double(s.duration) * scale).rounded(), default: s.duration))
                    return c
                }
                profile = rebuildProfile(base: profile, stages: working)
                warnings.append("原曲线估算总时长超上限，已按原比例缩放段时长至约 \(Int(profile.plannedWallDuration))s")
            } else if profile.plannedWallDuration < 5.0 {
                let minEach = max(3, 8 / max(working.count, 1))
                working = working.map { s in
                    var c = s; c.duration = max(s.duration, minEach); return c
                }
                profile = rebuildProfile(base: profile, stages: working)
                warnings.append("原曲线估算总时长过短，已上调段时长至约 \(Int(profile.plannedWallDuration))s")
            }
        } else if profile.plannedWallDuration < 5.0 {
            var w = working
            w[0].duration = max(w[0].duration, 6)
            working = w
            profile = rebuildProfile(base: profile, stages: working)
            warnings.append("已为前段保留至少 6s 基础预浸时间")
        }

        let errs = ProfileCompiler.validationErrors(profile)
        guard errs.isEmpty else {
            throw CurveImportError.invalid("曲线参数未通过安全校验：\(errs.first ?? "")")
        }

        let noteSuffix = warnings.isEmpty ? "" : "\n[导入适配] " + warnings.joined(separator: "；")
        let combinedNotes = String((notes + noteSuffix).prefix(1500))
        profile.notes = combinedNotes
        return (profile, warnings)
    }

    private static func rebuildProfile(base: BrewProfile, stages: [BrewStage]) -> BrewProfile {
        var p = base
        p.stages = stages
        return p
    }

    private static func buildStage(from so: [String: JSONValue], index: Int, warnings: inout [String]) throws -> BrewStage {
        let label = firstString(so, ["label", "name", "title"]) ?? "阶段\(index + 1)"
        let rawDur = firstDouble(so, ["duration", "durationS", "timeS", "seconds", "time"]) ?? 10.0
        let dur = min(max(safeInt(rawDur.rounded(), default: 10), 0), 120)
        if dur != safeInt(rawDur.rounded(), default: 10) { warnings.append("第 \(index + 1) 段时长已调整至 0–120s") }

        let pr = min(max(firstDouble(so, ["pressure", "pressureBar"]) ?? 0.0, 0.0), 12.0)
        let rawFl = min(max(firstDouble(so, ["flow", "flowMlS", "flowMlPerSec"]) ?? 0.0, 0.0), 12.0)
        let fl = min(rawFl, 10.0)
        if rawFl > 10.0 { warnings.append("第 \(index + 1) 段流量超出 10 ml/s 上限已归一化") }

        let prioText = (so["priority"]?.stringValue ?? so["type"]?.stringValue ?? so["mode"]?.stringValue ?? "").lowercased()
        var prio: StagePriority
        if prioText.contains("flow") || prioText.contains("流量") {
            prio = .flow
        } else if prioText.contains("pressure") || prioText.contains("压力") {
            prio = .pressure
        } else {
            prio = (fl > 0.0 && pr <= 0.0) ? .flow : .pressure
        }

        var pressure = pr
        var flow = fl
        if prio == .flow && flow <= 0.0 && pressure > 0.0 {
            prio = .pressure
            warnings.append("第 \(index + 1) 段标记流量优先但流量为 0，已按压力段导入")
        } else if prio == .pressure && pressure <= 0.0 && flow > 0.0 {
            prio = .flow
            warnings.append("第 \(index + 1) 段压力为 0 但流量有效，已按流量优先导入")
        } else if pressure <= 0.0 && flow <= 0.0 {
            pressure = 3.0
            prio = .pressure
            warnings.append("第 \(index + 1) 段压力与流量均为 0，已设保底预浸 3bar（请核对）")
        }

        let wait = min(max(safeInt((firstDouble(so, ["waitAfter", "wait", "soak", "soakS", "pauseS"]) ?? 0.0).rounded(), default: 0), 0), 120)
        let swRaw = firstDouble(so, ["stageWeightG", "stageWeight", "stageYieldG", "stageWeightTargetG"])
        let sw: Double? = (swRaw != nil && swRaw! >= 1.0 && swRaw! <= 200.0) ? swRaw : nil
        let twRaw = firstDouble(so, ["targetWaterMl", "targetWater", "waterMl", "targetVolumeMl"])
        let tw: Double? = (twRaw != nil && twRaw! > 0) ? twRaw : nil

        let tempRaw = firstDouble(so, ["tempC", "tempCelsius", "segmentTempC"])
        var tempC: Double? = nil
        if let tr = tempRaw, tr >= 75.0 && tr <= 105.0 {
            tempC = tr
        } else if let tr = tempRaw, tr >= 50.0 && tr <= 120.0 {
            tempC = min(max(tr, 80.0), 105.0)
        }

        let uuid: UUID = (firstString(so, ["id"]).flatMap { UUID(uuidString: $0) }) ?? UUID()
        let rampOn = firstBool(so, ["pressureRampEnabled", "rampEnabled"])
        let rampStart = firstDouble(so, ["pressureRampStartBar", "rampStartBar"]).map { min(max($0, 0.0), 12.0) }

        return BrewStage(
            id: uuid, label: String(label.prefix(40)), duration: dur, priority: prio,
            pressure: pressure, flow: flow, waitAfter: wait,
            tempC: tempC, targetWaterMl: tw, stageWeightG: sw,
            pressureRampEnabled: rampOn, pressureRampStartBar: rampStart
        )
    }

    private static func buildRecording(from rec: [String: JSONValue]) -> FreeCurveRecording? {
        guard let ptsArr = rec["points"]?.arrayValue, ptsArr.count >= 4 else { return nil }
        let modeRaw = (rec["mode"]?.stringValue ?? "pressure").lowercased()
        let mode: StagePriority = modeRaw.contains("flow") ? .flow : .pressure
        var points: [FreeCurvePoint] = []
        for item in ptsArr {
            guard let m = item.objectValue else { continue }
            let tMs: Int
            if let v = firstDouble(m, ["tMs"]) {
                tMs = safeInt(v, default: 0)
            } else if let tSec = firstDouble(m, ["t", "time", "timeS"]) {
                tMs = safeInt(tSec * 1000.0, default: 0)
            } else {
                continue
            }
            let p = min(max(firstDouble(m, ["pressure"]) ?? 0.0, 0.0), 12.0)
            let f = min(max(firstDouble(m, ["flow"]) ?? 0.0, 0.0), 10.0)
            let v = max(0.0, firstDouble(m, ["volumeMl", "volume"]) ?? 0.0)
            let w = max(0.0, firstDouble(m, ["weightG", "weight"]) ?? 0.0)
            points.append(FreeCurvePoint(tMs: max(0, tMs), pressure: p, flow: f, volumeMl: v, weightG: w))
        }
        points.sort { $0.tMs < $1.tMs }
        // 去除重复时间戳
        var dedup: [FreeCurvePoint] = []
        for pt in points {
            if dedup.last?.tMs == pt.tMs { continue }
            dedup.append(pt)
        }
        guard dedup.count >= 4 else { return nil }
        return FreeCurveRecording(mode: mode, points: dedup)
    }

    private static func sampleRecordingToStages(_ rec: FreeCurveRecording, warnings: inout [String]) -> [BrewStage] {
        let sorted = rec.points.sorted { $0.tMs < $1.tMs }
        let t0 = Double(sorted.first?.tMs ?? 0) / 1000.0
        let tEnd = Double(sorted.last?.tMs ?? 0) / 1000.0
        let span = max(1.0, tEnd - t0)
        let count = min(12, max(4, safeInt((span / 4.0).rounded(), default: 6)))
        let isFlow = rec.mode == .flow
        var out: [BrewStage] = []
        for i in 0..<count {
            let s0 = t0 + span * Double(i) / Double(count)
            let s1 = i == count - 1 ? (t0 + span) : (t0 + span * Double(i + 1) / Double(count))
            let inWin = sorted.filter { Double($0.tMs) / 1000.0 >= s0 - 0.0001 && Double($0.tMs) / 1000.0 < s1 - 0.0001 }
            let src = inWin.isEmpty ? [sorted[min(sorted.count - 1, max(0, i * sorted.count / count))]] : inWin
            let avgP = min(max(src.map { $0.pressure }.reduce(0, +) / Double(src.count), 0.0), 12.0)
            let avgF = min(max(src.map { $0.flow }.reduce(0, +) / Double(src.count), 0.0), 10.0)
            out.append(BrewStage(
                label: "手滑采样\(i + 1)", duration: max(1, safeInt((s1 - s0).rounded(), default: 4)),
                priority: isFlow ? .flow : .pressure,
                pressure: isFlow ? 0.0 : avgP, flow: isFlow ? avgF : 0.0, waitAfter: 0
            ))
        }
        warnings.append("已将自由手滑轨迹均值采样转换为 \(out.count) 段分段曲线")
        return out
    }

    // ==================== 括号块扫描与容错变体 ====================

    private static func findBalancedBlocks(in text: String) -> [String] {
        let chars = Array(text)
        var out: [String] = []
        var i = 0
        let n = chars.count
        while i < n {
            let ch = chars[i]
            if ch != "{" && ch != "[" { i += 1; continue }
            let start = i
            var stack: [Character] = [ch]
            var inStr = false
            var escaped = false
            var closed = false
            i += 1
            while i < n && !closed {
                let c = chars[i]
                if inStr {
                    if escaped { escaped = false }
                    else if c == "\\" { escaped = true }
                    else if c == "\"" { inStr = false }
                } else {
                    if c == "\"" { inStr = true }
                    else if c == "{" || c == "[" { stack.append(c) }
                    else if c == "}" || c == "]" {
                        let expected: Character = c == "}" ? "{" : "["
                        if stack.last == expected {
                            stack.removeLast()
                            if stack.isEmpty { closed = true }
                        } else {
                            stack.removeAll()
                            i += 1
                            break
                        }
                    }
                }
                i += 1
            }
            if closed {
                out.append(String(chars[start..<i]))
            } else {
                i = start + 1
            }
        }
        return out
    }

    /// 生成候选字符串变体：原样 → 去尾随逗号 → 中文弯引号替换 → 组合
    private static func blockVariants(_ block: String) -> [String] {
        let stripTrailingCommas: (String) -> String = { s in
            guard let regex = try? NSRegularExpression(pattern: ",\\s*([}\\]])") else { return s }
            let ns = s as NSString
            return regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "$1")
        }
        let stripOuterFences: (String) -> String = { s in
            s.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```JSON", with: "").replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let base = stripOuterFences(block)
        var list: [String] = []
        var seen = Set<String>()
        let candidates = [
            base,
            stripTrailingCommas(base),
            base.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"").replacingOccurrences(of: "„", with: "\""),
            stripTrailingCommas(base.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"").replacingOccurrences(of: "„", with: "\""))
        ]
        for c in candidates where !c.isEmpty {
            if !seen.contains(c) { seen.insert(c); list.append(c) }
        }
        return list
    }

    // ==================== 取值辅助 ====================

    private static func safeInt(_ d: Double, default def: Int) -> Int {
        guard d.isFinite else { return def }
        let clamped = min(max(d, -100_000.0), 100_000.0)
        return Int(clamped)
    }

    private static func firstString(_ map: [String: JSONValue], _ keys: [String]) -> String? {
        for k in keys {
            if let s = map[k]?.stringValue {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
        }
        return nil
    }

    private static func firstDouble(_ map: [String: JSONValue], _ keys: [String]) -> Double? {
        for k in keys {
            if let d = map[k]?.doubleValue, d.isFinite { return d }
        }
        return nil
    }

    private static func firstBool(_ map: [String: JSONValue], _ keys: [String]) -> Bool? {
        for k in keys {
            guard let v = map[k] else { continue }
            if case .bool(let b) = v { return b }
            if let s = v.stringValue {
                let sl = s.trimmingCharacters(in: .whitespaces).lowercased()
                if sl == "true" || sl == "yes" || sl == "1" { return true }
                if sl == "false" || sl == "no" || sl == "0" { return false }
            }
            if case .number(let n) = v {
                if n == 0 { return false }
                if n == 1 { return true }
            }
        }
        return nil
    }
}

// MARK: - OpenHOYI 官方导出格式兼容解析（CustomCurveDocument schema 1–4 / CurveSequenceDocument）

extension CurveImportParser {
    private static func isOpenHoyiSequenceMap(_ map: [String: JSONValue]) -> Bool {
        if map["kind"]?.stringValue == "openhoyi.curve-sequence" { return true }
        if map["autoPour"]?.objectValue != nil || map["customGroup"]?.objectValue != nil { return true }
        return false
    }

    private static func isOpenHoyiLocalMap(_ map: [String: JSONValue]) -> Bool {
        if map["brewTempC"] != nil || map["finishKind"] != nil { return false }
        if map["kind"]?.stringValue == "openhoyi.local-curve" { return true }
        if map["temperatureC"] != nil && (map["targetHundredthsGram"] != nil || map["advancedProfile"] != nil) {
            return map["stages"] != nil || map["advancedProfile"] != nil
        }
        if let firstStage = map["stages"]?.arrayValue?.first?.objectValue,
           firstStage["target"] != nil, firstStage["duration"] == nil && firstStage["pressure"] == nil {
            return true
        }
        return false
    }

    private static func clampWallTime(_ stages: [BrewStage], maxTotal: Double = 175.0) -> [BrewStage] {
        var out = stages
        guard !out.isEmpty else { return out }
        let total = out.map { Double($0.duration + $0.waitAfter) }.reduce(0, +)
        if total > maxTotal {
            let scale = (maxTotal - 5.0) / max(total, 1.0)
            for i in out.indices {
                let newDur = max(1, Int((Double(out[i].duration) * scale).rounded()))
                let newWait = Int((Double(out[i].waitAfter) * scale).rounded())
                out[i].duration = min(120, newDur)
                out[i].waitAfter = min(120, newWait)
            }
        }
        return out
    }

    private static func clampStageList(_ stages: [BrewStage], warnings: inout [String], origin: String) -> [BrewStage] {
        var list = stages
        if list.count > 12 {
            list = Array(list.prefix(12))
            warnings.append("\(origin)分段超过 12 段，已保留前 12 段")
        }
        if list.isEmpty {
            list = [BrewStage(label: "预浸", duration: 8, priority: .pressure, pressure: 3.0, flow: 0, waitAfter: 5),
                    BrewStage(label: "萃取", duration: 22, priority: .pressure, pressure: 9.0, flow: 0, waitAfter: 0)]
            warnings.append("未识别到有效分段，已补默认两段压力曲线，请在详情核对")
        }
        for i in list.indices {
            list[i].duration = min(120, max(1, list[i].duration))
            list[i].waitAfter = min(120, max(0, list[i].waitAfter))
            if i == list.count - 1 { list[i].waitAfter = 0 }
            list[i].pressure = min(12.0, max(0.0, list[i].pressure))
            list[i].flow = min(10.0, max(0.0, list[i].flow))
            list[i].stageWeightG = nil
        }
        return clampWallTime(list)
    }

    private static func openHoyiLocalStages(from map: [String: JSONValue], warnings: inout [String]) -> [BrewStage] {
        let cfg = map["configuration"]?.objectValue
        let controlMode = (map["controlMode"]?.stringValue ?? "pressure").lowercased()
        let varFlow = cfg.flatMap { firstBool($0, ["variableFlowLogic", "flowLogic"]) } ?? false
        let firstFlow = cfg.flatMap { firstBool($0, ["firstSegmentFlowMode", "firstSegmentFlow"]) } ?? false
        let preInfSec = cfg.flatMap { firstDouble($0, ["preinfusionSeconds", "preInfusionSeconds"]) } ?? 0
        let firstDurLimit = cfg.flatMap { firstDouble($0, ["firstDurationSeconds"]) } ?? 0

        var rawBuilt: [BrewStage] = []

        if let adv = map["advancedProfile"]?.objectValue, let advStages = adv["stages"]?.arrayValue, !advStages.isEmpty {
            for (i, item) in advStages.enumerated() {
                guard let sm = item.objectValue else { continue }
                let action = (firstString(sm, ["action", "type"]) ?? "pressure_constant").lowercased()
                let targetTenths = firstDouble(sm, ["targetTenths", "target"]) ?? (action == "flow" ? 30.0 : 80.0)
                let exitType = (firstString(sm, ["exitType", "exitConditionType"]) ?? "time").lowercased()
                let exitValue = firstDouble(sm, ["exitValue", "value"]) ?? 10.0

                var prio: StagePriority = .pressure
                var pVal: Double = 8.0
                var fVal: Double = 0.0
                var label = "压力段 \(i + 1)"

                if action.contains("flow") {
                    prio = .flow
                    fVal = min(10.0, max(1.0, targetTenths / 10.0))
                    pVal = 9.0
                    label = String(format: "定流 %.1f mL/s", fVal)
                } else if action.contains("bloom") || action.contains("闷蒸") {
                    prio = .pressure
                    pVal = targetTenths > 0 ? min(4.0, max(1.5, targetTenths / 10.0)) : 2.5
                    label = "闷蒸润湿"
                } else {
                    prio = .pressure
                    pVal = min(12.0, max(1.0, targetTenths / 10.0))
                    label = action.contains("follow") ? String(format: "压力跟随 %.1f bar", pVal) : String(format: "恒压 %.1f bar", pVal)
                }

                var dur: Int = 12
                var wait: Int = 0
                if exitType.contains("time") || exitType == "s" {
                    dur = min(120, max(1, Int(exitValue.rounded())))
                } else if exitType.contains("weight") {
                    let exitG = exitValue / 100.0
                    let estFlow = prio == .flow ? max(1.2, fVal) : 2.2
                    dur = min(90, max(3, Int((exitG / estFlow).rounded(.up))))
                    label += " · 目标 \(String(format: "%.0f", exitG))g"
                } else {
                    let waterMl = exitValue / 10.0
                    let estFlow = prio == .flow ? max(1.0, fVal) : 2.2
                    dur = min(90, max(2, Int((waterMl / estFlow).rounded(.up))))
                    label += String(format: " · 水量 %.0fml", waterMl)
                }
                if action.contains("bloom") && exitType.contains("time") {
                    // 闷蒸段先短时低压润湿再停泵浸泡等待
                    let soak = min(60, max(2, dur - 3))
                    dur = 3
                    wait = soak
                }

                let rampOn = firstBool(sm, ["ramp", "pressureRampEnabled"]) ?? false
                let rampStart = firstDouble(sm, ["startTargetTenths", "pressureRampStartBar"]).map { $0 > 10 ? $0 / 10.0 : $0 }

                rawBuilt.append(BrewStage(
                    label: String(label.prefix(36)), duration: dur, priority: prio,
                    pressure: pVal, flow: fVal, waitAfter: wait,
                    pressureRampEnabled: rampOn,
                    pressureRampStartBar: rampOn ? (rampStart.map { min(12, max(0, $0)) } ?? pVal) : nil
                ))
            }
            if !rawBuilt.isEmpty {
                warnings.append("已按官方高级配方（\(rawBuilt.count) 段动作与目标）导入为常规分段曲线")
            }
        }

        if rawBuilt.isEmpty {
            let arr = map["stages"]?.arrayValue ?? []
            for item in arr {
                guard let sm = item.objectValue else { continue }
                let tgt = firstDouble(sm, ["target"])
                let waterTenths = firstDouble(sm, ["waterTenthsMl"]) ?? 0
                if let t = tgt {
                    if abs(t) < 0.01 && waterTenths <= 0 { continue }
                    rawBuilt.append(buildOpenHoyiPlainStage(
                        index: rawBuilt.count, target: t, waterTenths: waterTenths,
                        controlMode: controlMode, varFlow: varFlow, firstFlow: firstFlow,
                        firstDurLimit: firstDurLimit, warnings: &warnings
                    ))
                } else {
                    if let built = try? buildStage(from: sm, index: rawBuilt.count, warnings: &warnings) {
                        rawBuilt.append(built)
                    }
                }
            }
        }

        var stages = clampStageList(rawBuilt, warnings: &warnings, origin: "OpenHOYI 曲线")
        if preInfSec >= 1, !stages.isEmpty {
            let soak = min(120, Int(preInfSec.rounded()))
            stages[0].waitAfter = max(stages[0].waitAfter, soak)
            warnings.append("已保留原配方的预浸/闷蒸等待 \(soak) 秒（在第 1 段后浸泡）")
        }
        return stages
    }

    private static func buildOpenHoyiPlainStage(
        index: Int, target: Double, waterTenths: Double,
        controlMode: String, varFlow: Bool, firstFlow: Bool,
        firstDurLimit: Double, warnings: inout [String]
    ) -> BrewStage {
        let isFlow: Bool
        if varFlow {
            isFlow = (index > 0 || firstFlow)
        } else {
            isFlow = (controlMode == "flow" || controlMode == "flow-raw") && !(index == 0 && !firstFlow)
        }

        let waterMl = max(0, waterTenths) / 10.0
        let prio: StagePriority = isFlow ? .flow : .pressure
        var pVal: Double = 0
        var fVal: Double = 0
        var label: String

        if isFlow {
            let flowVal: Double
            if controlMode == "flow-raw" {
                flowVal = min(10.0, max(1.0, 1.5 + (target / 255.0) * 4.5))
                warnings.append("第 \(index + 1) 段为原始流量寄存器值（flow-raw），已近似折算为 \(String(format: "%.1f", flowVal)) mL/s")
            } else {
                flowVal = min(10.0, max(1.0, target / 10.0))
            }
            fVal = (flowVal * 10).rounded() / 10.0
            pVal = 9.0
            label = String(format: "流量 %.1f mL/s", fVal)
        } else {
            let barVal = min(12.0, max(1.0, target > 0 ? target / 10.0 : 3.0))
            pVal = (barVal * 10).rounded() / 10.0
            fVal = 0
            label = String(format: "压力 %.1f bar", pVal)
        }

        var dur: Int
        if waterMl > 0.5 {
            let estFlow = isFlow ? max(1.0, fVal) : 2.2
            dur = min(90, max(1, Int((waterMl / estFlow).rounded(.up))))
            label += String(format: " · 折算 %.0fml", waterMl)
        } else if index == 0 && firstDurLimit > 0 {
            dur = min(120, max(1, Int(firstDurLimit.rounded())))
        } else {
            dur = index == 0 ? 8 : 12
        }
        return BrewStage(label: String(label.prefix(36)), duration: dur, priority: prio, pressure: pVal, flow: fVal, waitAfter: 0)
    }

    private static func buildOpenHoyiLocalCurve(from map: [String: JSONValue]) throws -> (BrewProfile, [String]) {
        var warnings: [String] = []
        let name = firstString(map, ["name", "title"]) ?? "导入的官方曲线"
        let roastTag = firstString(map, ["category", "roastTag", "roast"]) ?? "通用"
        let rawTemp = firstDouble(map, ["temperatureC", "brewTempC", "tempC"]) ?? 93.0
        let tempInt = min(105, max(75, safeInt(rawTemp.rounded(), default: 93)))
        let stages = openHoyiLocalStages(from: map, warnings: &warnings)

        let targetHg = firstDouble(map, ["targetHundredthsGram", "targetWeightHg"]) ?? 0
        let targetG = targetHg / 100.0
        let waterLimit = firstDouble(map, ["totalWaterLimitMl", "totalWaterMl"]) ?? 0
        let totalWaterMl: Double? = (waterLimit >= 20 && waterLimit <= 300) ? waterLimit : nil

        let kind: FinishKind
        let finishVal: Double
        if targetG >= 5.0 {
            kind = .weight
            finishVal = min(200.0, targetG)
        } else if totalWaterMl != nil || waterLimit >= 20 {
            kind = .volume
            finishVal = min(250.0, max(20.0, waterLimit))
        } else {
            kind = .weight
            finishVal = 36.0
            warnings.append("原文件未设置目标液重，默认按出杯液重 36g 自动停萃")
        }

        let baseNotes = firstString(map, ["notes", "brewNote", "note"]) ?? ""
        var profile = BrewProfile(
            id: UUID(), name: String(name.prefix(60)), notes: baseNotes, roastTag: String(roastTag.prefix(20)),
            brewTempC: tempInt, finishKind: kind, finishValue: finishVal,
            autoLink: false, stages: stages, isAI: false, updatedAt: Date(),
            recording: nil, isPourOverSeq: false, pourOverMode: nil, totalWaterMl: totalWaterMl
        )
        let errs = ProfileCompiler.validationErrors(profile)
        if !errs.isEmpty {
            throw CurveImportError.invalid("曲线参数未通过安全校验：\(errs.first ?? "")")
        }
        let noteSuffix = warnings.isEmpty ? "" : "\n[兼容适配] " + warnings.joined(separator: "；")
        profile.notes = String((baseNotes + noteSuffix).prefix(1500))
        warnings.append("已兼容导入 OpenHOYI 官方曲线（按液重自动停萃已开启）")
        return (profile, warnings)
    }

    private static func buildOpenHoyiSequence(from map: [String: JSONValue]) throws -> (BrewProfile, [String]) {
        var warnings: [String] = []
        let name = firstString(map, ["name", "title"]) ?? "手冲组合配方"
        let brewNote = firstString(map, ["brewNote", "notes", "note"]) ?? ""
        let doseTenths = firstDouble(map, ["doseTenthsGram"]) ?? 0
        let doseText = doseTenths > 0 ? String(format: "粉量 %.1fg · ", doseTenths / 10.0) : ""
        let targetG = (firstDouble(map, ["targetHundredthsGram"]) ?? 0) / 100.0

        if let ap = map["autoPour"]?.objectValue {
            let poursRaw = safeInt(firstDouble(ap, ["pours"]) ?? 3, default: 3)
            let pours = min(10, max(1, poursRaw))
            if poursRaw > 10 { warnings.append("手冲段数超过 10 段，已合并为前 10 段") }
            let waterPer = max(10, firstDouble(ap, ["waterPerPourMl"]) ?? 45)
            let firstMl = firstDouble(ap, ["firstPourMl"]).map { max(10, $0) } ?? waterPer
            let flowMlS = min(10, max(1, (firstDouble(ap, ["flowTenthsMlPerSecond"]) ?? 40) / 10.0))
            let cycleSec = max(5, firstDouble(ap, ["cycleEverySeconds"]) ?? 25)
            let firstCycleSec = firstDouble(ap, ["firstCycleSeconds"]) ?? cycleSec
            let startTemp = min(105, max(75, safeInt(firstDouble(ap, ["startTemperatureC"]) ?? 92, default: 92)))
            let laterTempVal = firstDouble(ap, ["laterTemperatureC"]) ?? Double(startTemp)
            let laterTemp = min(105, max(75, Int(laterTempVal.rounded())))
            let changeAt = safeInt(firstDouble(ap, ["changeAtPour"]) ?? 2, default: 2)

            var stages: [BrewStage] = []
            var totalWater: Double = 0
            for i in 0..<pours {
                let ml = (i == 0 ? firstMl : waterPer)
                totalWater += ml
                let pourSec = min(120, max(2, Int((ml / flowMlS).rounded(.up))))
                let baseCycle = (i == 0 ? firstCycleSec : cycleSec)
                let waitSec = (i == pours - 1) ? 0 : min(120, max(0, Int(baseCycle.rounded()) - pourSec))
                let tc = (i + 1 >= max(1, changeAt)) ? laterTemp : startTemp
                stages.append(BrewStage(
                    label: "第 \(i + 1) 段注水 \(Int(ml))ml",
                    duration: pourSec, priority: .flow, pressure: 0, flow: flowMlS,
                    waitAfter: waitSec, tempC: Double(tc), targetWaterMl: ml
                ))
            }
            let finishMl = min(250.0, max(20.0, totalWater))
            let totalWaterLimit: Double? = (totalWater >= 20 && totalWater <= 300) ? totalWater : nil
            let notes = "\(doseText)总注水 \(Int(totalWater))mL，分段流量 \(String(format: "%.1f", flowMlS)) mL/s" + (brewNote.isEmpty ? "" : "\n" + brewNote)
            let profile = BrewProfile(
                id: UUID(), name: String(name.prefix(60)), notes: notes, roastTag: "手冲",
                brewTempC: startTemp, finishKind: .volume, finishValue: finishMl,
                autoLink: false, stages: stages, isAI: false, updatedAt: Date(),
                recording: nil, isPourOverSeq: true, pourOverMode: "machine", totalWaterMl: totalWaterLimit
            )
            let errs = ProfileCompiler.validationErrors(profile)
            if !errs.isEmpty {
                throw CurveImportError.invalid("手冲分段参数未通过安全校验：\(errs.first ?? "")")
            }
            warnings.append("已将手冲编排（auto-pour）导入为机器自动手冲 SEQ 分段，共 \(stages.count) 段")
            _ = targetG
            return (profile, warnings)
        }

        if let cg = map["customGroup"]?.objectValue, let steps = cg["steps"]?.arrayValue, !steps.isEmpty {
            let groupRepeat = min(5, max(1, safeInt(firstDouble(cg, ["groupRepeatCount"]) ?? 1, default: 1)))
            var collected: [BrewStage] = []
            for g in 0..<groupRepeat {
                for stItem in steps {
                    guard let sm = stItem.objectValue else { continue }
                    let repeatCount = min(6, max(1, safeInt(firstDouble(sm, ["repeatCount"]) ?? 1, default: 1)))
                    let restSec = min(120, max(0, safeInt(firstDouble(sm, ["restAfterSeconds"]) ?? 0, default: 0)))
                    let stepName = firstString(sm, ["stepName", "name"]) ?? "分段"
                    let subMap = sm["curve"]?.objectValue ?? map
                    var subWarnings: [String] = []
                    let subStages = openHoyiLocalStages(from: subMap, warnings: &subWarnings)
                    for r in 0..<repeatCount {
                        for (k, var s) in subStages.enumerated() {
                            if k == subStages.count - 1 {
                                s.waitAfter = (r < repeatCount - 1 || restSec > 0) ? max(s.waitAfter, restSec) : s.waitAfter
                            }
                            s.label = String("\(stepName) \(k + 1)".prefix(36))
                            collected.append(s)
                        }
                    }
                    _ = g
                }
            }
            let finalStages = clampStageList(collected, warnings: &warnings, origin: "组合曲线")
            let kind: FinishKind = targetG >= 5 ? .weight : .volume
            let finishVal = targetG >= 5 ? min(200, targetG) : min(250, max(20, targetG * 1.6 > 20 ? targetG * 1.6 : 45))
            let notes = "由官方组合曲线（custom-group）展开为 \(finalStages.count) 段。" + (brewNote.isEmpty ? "" : "\n" + brewNote)
            let profile = BrewProfile(
                id: UUID(), name: String(name.prefix(60)), notes: notes, roastTag: "组合",
                brewTempC: 92, finishKind: kind, finishValue: finishVal,
                autoLink: false, stages: finalStages, isAI: false, updatedAt: Date(),
                recording: nil, isPourOverSeq: false, pourOverMode: nil, totalWaterMl: nil
            )
            let errs = ProfileCompiler.validationErrors(profile)
            if !errs.isEmpty {
                throw CurveImportError.invalid("组合曲线参数未通过安全校验：\(errs.first ?? "")")
            }
            warnings.append("已将组合曲线（custom-group）展开为常规分段曲线，可直接下发或调整")
            return (profile, warnings)
        }

        throw CurveImportError.invalid("该组合配方缺少 autoPour 或 customGroup 参数，无法导入")
    }
}
