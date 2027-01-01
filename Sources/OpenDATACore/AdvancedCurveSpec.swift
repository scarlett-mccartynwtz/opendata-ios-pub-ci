import Foundation

// MARK: - 高级（液重优先）曲线模型
//
// 对齐 OpenHOYI v0.9.x 最新「高级 · 液重优先」曲线编辑器的数据语义（最多阶段、动作四选一、
// 累计出液重 / 时长 / 注水量三种切段条件、自动安全兜底），并把它编译为 DATA‑S / LITA 可直接执行的
// BrewStage 序列（每段折算为「本段液重增量 stageWeightG + 安全超时上限 duration」）。

/// 高级模式单段动作（与 OpenHOYI AdvancedCurveProfile.StageAction 同名同序）
public enum AdvStageAction: String, Codable, CaseIterable, Sendable {
    case pressureConst = "pressure_constant"
    case pressureFollow = "pressure_follow"
    case flow
    case bloom

    public var label: String {
        switch self {
        case .pressureConst: return "恒压"
        case .pressureFollow: return "跟随"
        case .flow: return "恒流"
        case .bloom: return "闷蒸"
        }
    }

    public var metaText: String {
        switch self {
        case .pressureConst: return "压力闭环恒定"
        case .pressureFollow: return "平滑线性过渡"
        case .flow: return "泵流速闭环恒定"
        case .bloom: return "停泵静置排气"
        }
    }

    public var isPressure: Bool { self == .pressureConst || self == .pressureFollow }
    public var isFlow: Bool { self == .flow }
    public var isBloom: Bool { self == .bloom }
}

/// 高级模式切段条件
public enum AdvExitType: String, Codable, CaseIterable, Sendable {
    case weight
    case time
    case water

    public var label: String {
        switch self {
        case .weight: return "出液重 g"
        case .time: return "时长 s"
        case .water: return "注水量 mL"
        }
    }
}

public struct AdvCurveStage: Codable, Hashable, Sendable {
    public var name: String
    public var action: AdvStageAction
    /// 压力量纲：bar×10（10...120）；流量：mL/s×10（10...100）；闷蒸固定 0
    public var targetTenths: Int
    public var exitType: AdvExitType
    /// 出液重：累计出液重（0.01g 单位，50...20000，10 的倍数）
    /// 时长：秒（1...120）；注水量：mL×10（50...3000，10 的倍数）
    public var exitValue: Int
    /// 可选显式单段安全超时（5...180s），nil 用自动兜底
    public var safetyTimeoutS: Int?
    /// 可选显式单段安全水量上限（10...300mL），nil 用自动兜底
    public var safetyWaterMl: Int?

    public init(name: String = "", action: AdvStageAction, targetTenths: Int,
                exitType: AdvExitType, exitValue: Int,
                safetyTimeoutS: Int? = nil, safetyWaterMl: Int? = nil) {
        self.name = name
        self.action = action
        self.targetTenths = targetTenths
        self.exitType = exitType
        self.exitValue = exitValue
        self.safetyTimeoutS = safetyTimeoutS
        self.safetyWaterMl = safetyWaterMl
    }

    public var isFirstDropWeight: Bool {
        exitType == .weight && exitValue <= AdvancedCurveSpec.firstDropMaxHundredthsG
    }

    /// 目标值的显示文本（示例：2.0 bar / 2.5 ml/s / 0）
    public var targetText: String {
        switch action {
        case .pressureConst, .pressureFollow: return String(format: "%.1f bar", Double(targetTenths) / 10.0)
        case .flow: return String(format: "%.1f ml/s", Double(targetTenths) / 10.0)
        case .bloom: return "停泵静置"
        }
    }

    public var exitBadgeText: String {
        switch exitType {
        case .weight:
            return String(format: "至 %.1fg", Double(exitValue) / 100.0)
        case .time:
            return "持续 \(exitValue)s"
        case .water:
            return String(format: "注水 %.0fmL", Double(exitValue) / 10.0)
        }
    }
}

public struct AdvancedCurveSpec: Codable, Hashable, Sendable {
    public static let maxStages = 12
    public static let minWeightExitHG = 50
    public static let maxWeightExitHG = 20000
    public static let firstDropMaxHundredthsG = 200
    public static let minTimeExitS = 1
    public static let maxTimeExitS = 120
    public static let minWaterExitTenths = 50
    public static let maxWaterExitTenths = 3000
    public static let minSafetyTimeoutS = 5
    public static let maxSafetyTimeoutS = 180
    public static let minSafetyWaterMl = 10
    public static let maxSafetyWaterMl = 300

    /// 整杯结束不由「本杯目标液重」触发（末段按时长/注水量结束）时写入的占位液重终点。
    public static let noWeightTargetSentinelG: Double = 200.0

    public var stages: [AdvCurveStage]

    public init(stages: [AdvCurveStage]) {
        self.stages = stages
    }

    // MARK: - 派生属性

    public var requiresScale: Bool { stages.contains { $0.exitType == .weight } }

    public var hasPressure: Bool { stages.contains { $0.action.isPressure } }
    public var hasFlow: Bool { stages.contains { $0.action.isFlow } }
    public var hasBloom: Bool { stages.contains { $0.action.isBloom } }
    public var isMixedMode: Bool { hasPressure && hasFlow }

    /// 全部非闷蒸阶段统一为压力 / 统一为流量时的主控方向（混搭时为 nil）
    public var primaryMode: StagePriority? {
        if isMixedMode { return nil }
        if hasFlow { return .flow }
        return .pressure
    }

    public var cutModeText: String { requiresScale ? "液重优先" : "时间/水量" }

    public var finalTargetWeightHundredthsGram: Int {
        guard let last = stages.last, last.exitType == .weight else { return 0 }
        return last.exitValue
    }

    public var finalTargetWeightG: Double { Double(finalTargetWeightHundredthsGram) / 100.0 }

    public func previousWeightExitBefore(index: Int) -> Int {
        var i = index - 1
        while i >= 0 {
            if stages[i].exitType == .weight { return stages[i].exitValue }
            i -= 1
        }
        return 0
    }

    /// 规范化：累计出液重严格大于前一个液重段（0.1g 步进），其余条件按合法范围裁剪
    public func normalized() -> AdvancedCurveSpec {
        var prevWeight = 0
        let mapped = stages.map { st -> AdvCurveStage in
            var s = st
            switch s.action {
            case .bloom:
                s.targetTenths = 0
                if s.exitType != .time {
                    s.exitType = .time
                    s.exitValue = 18
                }
                s.exitValue = min(Self.maxTimeExitS, max(Self.minTimeExitS, s.exitValue))
            case .flow:
                s.targetTenths = min(100, max(10, s.targetTenths))
            case .pressureConst, .pressureFollow:
                s.targetTenths = min(120, max(10, s.targetTenths))
            }
            switch s.exitType {
            case .weight:
                let safe = ((s.exitValue + 5) / 10) * 10
                let v = min(Self.maxWeightExitHG, max(prevWeight + Self.minWeightExitHG, safe))
                s.exitValue = v
                prevWeight = v
            case .time:
                s.exitValue = min(Self.maxTimeExitS, max(Self.minTimeExitS, s.exitValue))
            case .water:
                let safe = ((s.exitValue + 5) / 10) * 10
                s.exitValue = min(Self.maxWaterExitTenths, max(Self.minWaterExitTenths, safe))
            }
            return s
        }
        return AdvancedCurveSpec(stages: mapped)
    }

    // MARK: - 安全兜底（与 OpenHOYI AdvancedCurveProfile 同名策略一致）

    public func effectiveSafetyTimeoutS(index: Int) -> Int {
        guard stages.indices.contains(index) else { return 30 }
        let st = stages[index]
        if let v = st.safetyTimeoutS { return v }
        switch st.exitType {
        case .time:
            return min(180, max(10, st.exitValue + 8))
        case .water:
            let ml = Double(st.exitValue) / 10.0
            let estFlow = st.action.isFlow ? max(1.0, Double(st.targetTenths) / 10.0) : 2.0
            return min(90, max(15, Int((ml / estFlow * 1.8 + 10.0).rounded())))
        case .weight:
            if st.isFirstDropWeight { return 18 }
            let prev = previousWeightExitBefore(index: index)
            let deltaG = max(1.0, Double(st.exitValue - prev) / 100.0)
            return min(60, max(18, Int((deltaG * 1.3 + 12.0).rounded())))
        }
    }

    public func effectiveSafetyWaterMl(index: Int) -> Int {
        guard stages.indices.contains(index) else { return 30 }
        let st = stages[index]
        if let v = st.safetyWaterMl { return v }
        if st.action.isBloom { return 15 }
        switch st.exitType {
        case .water:
            return min(Self.maxSafetyWaterMl, max(20, st.exitValue / 10 + 15))
        case .time:
            let estFlow = st.action.isFlow ? Double(st.targetTenths) / 10.0 : 2.5
            return min(140, max(20, Int((Double(st.exitValue) * estFlow + 15.0).rounded())))
        case .weight:
            if st.isFirstDropWeight { return 30 }
            let prev = previousWeightExitBefore(index: index)
            let deltaG = max(1.0, Double(st.exitValue - prev) / 100.0)
            let wetBonus = (index == 0 || prev == 0) ? 28.0 : 15.0
            return min(150, max(30, Int((deltaG * 1.8 + wetBonus).rounded())))
        }
    }

    // MARK: - 校验

    public func validationErrors() -> [String] {
        var issues: [String] = []
        if stages.isEmpty || stages.count > Self.maxStages {
            issues.append("高级曲线阶段数需为 1–\(Self.maxStages) 段（当前 \(stages.count) 段）")
        }
        if isMixedMode {
            issues.append("DATA‑S / LITA 同一杯托管不支持恒压与恒流混搭，请统一本杯动作为全恒压或全恒流（闷蒸段除外）")
        }
        var lastWeight = 0
        for (i, st) in stages.enumerated() {
            let label = "第 \(i + 1) 段"
            switch st.action {
            case .pressureConst, .pressureFollow:
                if !(10...120).contains(st.targetTenths) { issues.append("\(label)目标压力需在 1.0–12.0 bar") }
            case .flow:
                if !(10...100).contains(st.targetTenths) { issues.append("\(label)目标流速需在 1.0–10.0 ml/s") }
            case .bloom:
                if st.exitType != .time { issues.append("\(label)闷蒸段只能按时长切段") }
            }
            switch st.exitType {
            case .weight:
                if st.exitValue < Self.minWeightExitHG || st.exitValue > Self.maxWeightExitHG || st.exitValue % 10 != 0 {
                    issues.append("\(label)累计出液重需在 0.5–200 g（0.1g 步进）")
                } else if st.exitValue <= lastWeight {
                    issues.append("\(label)累计出液重必须大于前一段（最低 \(String(format: "%.1f", Double(lastWeight) / 100 + 0.5)) g）")
                }
                lastWeight = max(lastWeight, st.exitValue)
            case .time:
                if !(Self.minTimeExitS...Self.maxTimeExitS).contains(st.exitValue) {
                    issues.append("\(label)时长需在 1–120 秒")
                }
            case .water:
                if st.exitValue < Self.minWaterExitTenths || st.exitValue > Self.maxWaterExitTenths || st.exitValue % 10 != 0 {
                    issues.append("\(label)注水量需在 5–300 mL（1mL 步进）")
                }
            }
            if let t = st.safetyTimeoutS, !(Self.minSafetyTimeoutS...Self.maxSafetyTimeoutS).contains(t) {
                issues.append("\(label)安全超时需在 5–180 秒")
            }
            if let w = st.safetyWaterMl, !(Self.minSafetyWaterMl...Self.maxSafetyWaterMl).contains(w) {
                issues.append("\(label)安全水量上限需在 10–300 mL")
            }
        }
        if let last = stages.last, last.exitType == .weight, last.exitValue < 500 {
            issues.append("末段出液重即本杯停机目标，需不小于 5 g")
        }
        return issues
    }

    // MARK: - 编译为 DATA‑S / LITA 可执行 BrewStage

    /// 将高级曲线编译为机身可执行的阶段序列：
    /// - 出液重切段 → stageWeightG（本段液重增量 = 累计值 − 上一液重段）+ duration 取安全超时上限（到重或超时先到先切）
    /// - 时长切段 → duration = 时长
    /// - 注水量切段 → 按目标流速折算 duration（DATA‑S / LITA 无分段水量传感器），并保留 targetWaterMl 作展示
    /// - 闷蒸 → 主控目标 0（停泵静置），duration = 闷蒸时长
    /// - 跟随 → 压力段 + 段内压力斜坡（从上一压力段目标缓慢过渡到本段目标）
    public func compiledStages() -> [BrewStage] {
        let primary: StagePriority = hasFlow && !hasPressure ? .flow : .pressure
        var prevWeightHG = 0
        var prevPressureBar = 0.0
        var out: [BrewStage] = []
        for (i, st) in stages.enumerated() {
            let timeout = min(120, max(1, effectiveSafetyTimeoutS(index: i)))
            var priority: StagePriority = .pressure
            var pressure = 0.0
            var flow = 0.0
            var rampOn: Bool? = nil
            var rampStart: Double? = nil
            switch st.action {
            case .pressureConst:
                priority = .pressure
                pressure = Double(st.targetTenths) / 10.0
            case .pressureFollow:
                priority = .pressure
                pressure = Double(st.targetTenths) / 10.0
                if timeout >= 2 {
                    rampOn = true
                    rampStart = prevPressureBar > 0.1 ? prevPressureBar : 1.0
                }
            case .flow:
                priority = .flow
                flow = Double(st.targetTenths) / 10.0
            case .bloom:
                priority = primary
                if priority == .pressure { pressure = 0.0 } else { flow = 0.0 }
            }
            if st.action.isPressure { prevPressureBar = Double(st.targetTenths) / 10.0 }

            var duration = timeout
            var stageWeight: Double? = nil
            var targetWater: Double? = nil
            switch st.exitType {
            case .weight:
                let deltaG = Double(max(Self.minWeightExitHG, st.exitValue - prevWeightHG)) / 100.0
                prevWeightHG = st.exitValue
                stageWeight = max(1.0, (deltaG * 100).rounded() / 100.0)
                duration = timeout
            case .time:
                duration = min(Self.maxTimeExitS, max(1, st.exitValue))
            case .water:
                let ml = Double(st.exitValue) / 10.0
                targetWater = ml
                let estFlow: Double
                if st.action.isFlow { estFlow = max(0.5, Double(st.targetTenths) / 10.0) }
                else if st.action.isBloom { estFlow = 0.5 }
                else { estFlow = 2.0 }
                duration = min(120, max(1, Int((ml / estFlow).rounded(.up))))
            }
            let trimmedName = st.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = trimmedName.isEmpty ? "第\(i + 1)段 · \(st.action.label)" : trimmedName
            out.append(BrewStage(label: label, duration: duration, priority: priority,
                                 pressure: pressure, flow: flow, waitAfter: 0,
                                 targetWaterMl: targetWater, stageWeightG: stageWeight,
                                 pressureRampEnabled: rampOn, pressureRampStartBar: rampStart))
        }
        return out
    }

    /// 把高级曲线写回 BrewProfile（阶段 + 整杯终点 + 曲线级高级数据）
    public func apply(to profile: inout BrewProfile) {
        profile.stages = compiledStages()
        profile.advanced = self
        profile.recording = nil
        if finalTargetWeightHundredthsGram >= 500 {
            profile.finishKind = .weight
            profile.finishValue = min(200.0, max(5.0, finalTargetWeightG))
        } else {
            profile.finishKind = .weight
            profile.finishValue = Self.noWeightTargetSentinelG
        }
    }

    // MARK: - 内置高级模板（对齐 OpenHOYI AdvancedCurveCatalog，按 DATA‑S/LITA 同杯单一主控约束适配）

    public struct Template: Sendable {
        public let id: String
        public let name: String
        public let shortName: String
        public let category: String
        public let temperatureC: Int
        public let spec: AdvancedCurveSpec
    }

    public static let templates: [Template] = [
        Template(
            id: "adv-preset-classic-9to6",
            name: "经典 9 bar 尾段降压",
            shortName: "9→6 降压",
            category: "中烘",
            temperatureC: 93,
            spec: AdvancedCurveSpec(stages: [
                AdvCurveStage(name: "预浸", action: .pressureConst, targetTenths: 20, exitType: .weight, exitValue: 150),
                AdvCurveStage(name: "主萃", action: .pressureConst, targetTenths: 90, exitType: .weight, exitValue: 2500),
                AdvCurveStage(name: "降压", action: .pressureConst, targetTenths: 60, exitType: .weight, exitValue: 3200),
                AdvCurveStage(name: "收尾", action: .pressureConst, targetTenths: 60, exitType: .weight, exitValue: 3600),
            ])
        ),
        Template(
            id: "adv-preset-flow-adaptive",
            name: "定流建压自适应",
            shortName: "定流建压",
            category: "中烘",
            temperatureC: 93,
            spec: AdvancedCurveSpec(stages: [
                AdvCurveStage(name: "定流填粉", action: .flow, targetTenths: 25, exitType: .time, exitValue: 8),
                AdvCurveStage(name: "定流主萃", action: .flow, targetTenths: 30, exitType: .weight, exitValue: 2800),
                AdvCurveStage(name: "定流收尾", action: .flow, targetTenths: 16, exitType: .weight, exitValue: 4000),
            ])
        ),
        Template(
            id: "adv-preset-blooming",
            name: "浅烘长闷蒸 Blooming",
            shortName: "长闷蒸",
            category: "浅烘",
            temperatureC: 94,
            spec: AdvancedCurveSpec(stages: [
                AdvCurveStage(name: "快速润粉", action: .flow, targetTenths: 30, exitType: .water, exitValue: 200),
                AdvCurveStage(name: "停泵闷蒸", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 18),
                AdvCurveStage(name: "恒流萃取", action: .flow, targetTenths: 22, exitType: .weight, exitValue: 3600),
                AdvCurveStage(name: "轻柔收尾", action: .flow, targetTenths: 15, exitType: .weight, exitValue: 4500),
            ])
        ),
        Template(
            id: "adv-preset-turbo",
            name: "Turbo 高流快萃",
            shortName: "Turbo 快萃",
            category: "超萃",
            temperatureC: 92,
            spec: AdvancedCurveSpec(stages: [
                AdvCurveStage(name: "快建压", action: .flow, targetTenths: 32, exitType: .weight, exitValue: 200),
                AdvCurveStage(name: "高流主萃", action: .flow, targetTenths: 32, exitType: .weight, exitValue: 4800),
            ])
        ),
    ]

    /// 新建高级曲线时的默认草稿（= 经典 9 bar 尾段降压）
    public static func defaultDraft() -> AdvancedCurveSpec {
        templates.first?.spec ?? AdvancedCurveSpec(stages: [
            AdvCurveStage(name: "预浸", action: .pressureConst, targetTenths: 20, exitType: .weight, exitValue: 150),
            AdvCurveStage(name: "主萃", action: .pressureConst, targetTenths: 90, exitType: .weight, exitValue: 3600),
        ])
    }

    /// 从传统（无高级数据的）曲线反向生成一份等价的高级草稿（尽量保留压力/流量目标、时长、液重）
    public static func fromTraditional(_ profile: BrewProfile) -> AdvancedCurveSpec {
        var out: [AdvCurveStage] = []
        var runningWeightHG = 0
        for (i, s) in profile.stages.enumerated() {
            let act: AdvStageAction = s.priority == .flow ? .flow : .pressureConst
            let target: Int = s.priority == .flow ? Int((s.flow * 10).rounded()) : Int((s.pressure * 10).rounded())
            var exitType: AdvExitType = .time
            var exitValue: Int = max(1, min(120, s.duration))
            if let w = s.effectiveStageWeightG, w >= 0.5 {
                runningWeightHG += Int((w * 100).rounded())
                exitType = .weight
                exitValue = min(maxWeightExitHG, max(minWeightExitHG, runningWeightHG))
            } else if s.duration <= 0 {
                runningWeightHG += 500
                exitType = .weight
                exitValue = min(maxWeightExitHG, runningWeightHG)
            }
            out.append(AdvCurveStage(name: s.label, action: act,
                                     targetTenths: max(10, min(act == .flow ? 100 : 120, target)),
                                     exitType: exitType, exitValue: exitValue))
        }
        if out.isEmpty {
            return defaultDraft()
        }
        if out.count > maxStages { out = Array(out.prefix(maxStages)) }
        return AdvancedCurveSpec(stages: out).normalized()
    }
}
