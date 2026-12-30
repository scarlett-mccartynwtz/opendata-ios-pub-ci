import Foundation

// MARK: - OpenHOYI #374 豆详情杯数预估（4 级参考粉量优先级）

public enum DoseBasis: String, Sendable {
    case beanDefault, lastBrew, lastLedger, fallbackPourOver, fallbackEspresso
    public var label: String {
        switch self {
        case .beanDefault: return "按豆袋粉量"
        case .lastBrew: return "按最近冲煮粉量"
        case .lastLedger: return "按最近扣豆量"
        case .fallbackPourOver: return "手冲默认 15g"
        case .fallbackEspresso: return "意式默认 18g"
        }
    }
}

public struct BeanCupEstimate: Sendable {
    public var referenceDoseG: Double
    public var doseBasis: DoseBasis
    public var remainingCups: Int
    public var totalCups: Int
    public var remainingRatio: Double
    public var canBrewAtLeastOneCup: Bool
    public var formattedRemainingCups: String
    public var formattedTotalCups: String

    public var footerText: String { "\(doseBasis.label) \(Int(referenceDoseG.rounded()))g · 共 \(formattedTotalCups) 杯" }
}

public enum BeanCupEstimateCalculator {
    public static func compute(remainingGrams: Double, initialGrams: Double, beanDoseG: Double,
                               isPourOverStyle: Bool, lastBrewDoseG: Double?, lastLedgerConsumeG: Double?) -> BeanCupEstimate {
        let basis: DoseBasis
        let dose: Double
        if beanDoseG >= 3 && beanDoseG <= 60 {
            basis = .beanDefault; dose = beanDoseG
        } else if let lb = lastBrewDoseG, lb >= 3 {
            basis = .lastBrew; dose = lb
        } else if let ll = lastLedgerConsumeG, ll >= 3 {
            basis = .lastLedger; dose = ll
        } else if isPourOverStyle {
            basis = .fallbackPourOver; dose = 15
        } else {
            basis = .fallbackEspresso; dose = 18
        }
        let refInitial = max(initialGrams, remainingGrams, 1)
        let rem = max(0, remainingGrams)
        let remCups = Int(floor(rem / dose + 1e-6))
        let totalCups = max(1, Int(ceil(refInitial / dose - 1e-6)))
        let canBrew = rem + 1e-6 >= dose
        return BeanCupEstimate(
            referenceDoseG = dose, doseBasis = basis,
            remainingCups = remCups, totalCups = totalCups,
            remainingRatio = min(1, max(0, rem / refInitial)),
            canBrewAtLeastOneCup = canBrew,
            formattedRemainingCups = canBrew ? "\(remCups)" : "<1",
            formattedTotalCups = "\(totalCups)"
        )
    }
}

// MARK: - OpenHOYI #360 冲煮调参笔记（无内容返回 nil，0 占位/空行绝不渲染）

public struct BeanDialInNote: Sendable {
    public var summaryLine: String
    public var grindLine: String
    public var nextLine: String
    public var fullDetailText: String

    public static func from(doseG: Double, yieldG: Double, yieldIsVolumeEstimate: Bool, durationS: Double,
                            rating: Int, grindNote: String?, nextAdjustment: String?) -> BeanDialInNote? {
        let g = (grindNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let n = (nextAdjustment ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if g.isEmpty && n.isEmpty { return nil }
        let unit = yieldIsVolumeEstimate ? "mL" : "g"
        let ratio: String
        if doseG > 0 && yieldG > 0 { ratio = String(format: "1:%.2f", yieldG / doseG) } else { ratio = "—" }
        let ratingPart = rating > 0 ? " · \(String(repeating: "★", count: min(5, rating)))" : ""
        let summary = String(format: "%.0f\(unit)粉 → %.0f%@", doseG, yieldG, unit) + " · \(ratio) · \(Int(durationS.rounded()))s\(ratingPart)"
        var lines: [String] = [summary]
        let grindLine = g.isEmpty ? "" : "研磨/冲煮：\(g)"
        let nextLine = n.isEmpty ? "" : "下杯建议：\(n)"
        if !grindLine.isEmpty { lines.append(grindLine) }
        if !nextLine.isEmpty { lines.append(nextLine) }
        return BeanDialInNote(summaryLine: summary, grindLine: grindLine, nextLine: nextLine, fullDetailText: lines.joined(separator: "\n"))
    }
}

public extension ShotRecord {
    var grindNoteForNoteCard: String? {
        let t = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if t.contains("下杯") || t.contains("下次") { return nil }
        return t
    }
    var nextAdjustmentForNoteCard: String? {
        let t = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.contains("下杯") || t.contains("下次") { return t }
        return nil
    }
}

// MARK: - OpenHOYI #373 持久化默认萃取豆 + 台账归因 + 一次性跳过自动恢复 + 幽灵记录过滤

public enum LedgerSource: String, Sendable {
    case defaultBean = "defaultBean"
    case manualBean = "manualBean"
    case todayMenu = "todayMenu"
    case manualAdjust = "manualAdjust"

    public var label: String {
        switch self {
        case .defaultBean: return "默认豆自动绑定"
        case .manualBean: return "本杯指定豆"
        case .todayMenu: return "今日豆单"
        case .manualAdjust: return "手动库存调整"
        }
    }

    public static func from(raw: String?) -> LedgerSource {
        guard let r = raw, let v = LedgerSource(rawValue: r) else { return .manualAdjust }
        return v
    }
}

public extension BeanLedgerEntry {
    var sourceLabel: String {
        LedgerSource.from(raw: source).label
    }
}

public struct DefaultBeanResolution: Sendable {
    public var beanID: String
    public var fromDefault: Bool
    public var label: String
}

public enum DefaultBeanPolicy {
    public static func resolve(activeID: String, defaultID: String, skipDefaultNextShot: Bool, validIDs: Set<String>) -> DefaultBeanResolution {
        if !activeID.isEmpty && validIDs.contains(activeID) {
            return DefaultBeanResolution(beanID: activeID, fromDefault: false, label: "本杯已指定")
        }
        if !skipDefaultNextShot && !defaultID.isEmpty && validIDs.contains(defaultID) {
            return DefaultBeanResolution(beanID: defaultID, fromDefault: true, label: "默认豆")
        }
        return DefaultBeanResolution(beanID: "", fromDefault: false, label: "未绑定")
    }

    public static func afterShotCompleted(skipFlag: Bool) -> Bool { false }

    public static func isGhostShot(durationS: Double, sampleCount: Int, netYieldG: Double) -> Bool {
        durationS < 1.0 && sampleCount == 0 && netYieldG < 2.0
    }
}

// MARK: - OpenHOYI #365 只读秤软件去皮（不发硬件指令，偏移基线法）

public enum SoftwareTarePolicy {
    public static func makeOffset(currentRawWeightG: Double) -> Double { currentRawWeightG }
    public static func netWeightG(currentRawWeightG: Double, offsetG: Double) -> Double { currentRawWeightG - offsetG }
}

// MARK: - OpenHOYI #376 分享链接粘贴加固（从整段文案提取首个 URL 并剥掉中英文尾随标点）

public enum LinkPasteSanitizer {
    public static func extractFirstURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s<>\"'）)\]，,。！!；;]+"#),
              let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let r = Range(m.range, in: trimmed) else {
            return trimmed
        }
        var s = String(trimmed[r])
        let trailing = Set<Character>([",", "。", "！", "；", "、", ".", ")", ")", "）", "】", "]", "\"", "'", "》", "}"])
        while let last = s.last, trailing.contains(last) { s.removeLast() }
        return s
    }
}
