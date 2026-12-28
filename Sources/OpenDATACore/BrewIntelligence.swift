import Foundation

// MARK: - 有效萃取自动扣豆（防冲洗误扣）

public enum BrewConsumptionLogic {
    /// 判断一条萃取记录是否属于「有效出杯」，只有有效出杯才扣豆仓库存（冲洗/放水/极短中断/演示数据绝不扣）。
    public static func shouldDeduct(shot: ShotRecord) -> Bool {
        if shot.isMock { return false }
        if shot.profileName.contains("中断") || shot.profileName.contains("取消") || shot.profileName.contains("冲洗") || shot.profileName.contains("清洗") {
            return false
        }
        if shot.durationS < 8.0 || shot.doseG < 3.0 { return false }
        let isPourOver = (shot.profileSnapshot.isPourOverSeq ?? false) || shot.profileSnapshot.name.contains("手冲")
        let hasScaleSignal = shot.measuredYieldG > 0 || shot.samples.contains(where: { $0.weight > 1.0 })
        if isPourOver {
            if hasScaleSignal { return shot.measuredYieldG >= 30.0 && shot.durationS >= 15.0 }
            return shot.durationS >= 20.0
        }
        // 意式/变压萃取：需要达到一定压力与合理液重（纯放水冲洗压力低或水量时长极短，不会满足）
        if shot.peakPressure < 2.5 { return false }
        if hasScaleSignal {
            return shot.measuredYieldG >= max(10.0, shot.doseG * 0.5) && shot.durationS >= 8.0
        }
        return shot.durationS >= 15.0
    }

    public static func doseToDeduct(shot: ShotRecord) -> Double {
        let d = shot.doseG > 0 ? shot.doseG : 18.0
        return min(max(3.0, d), 60.0)
    }
}

// MARK: - 下杯调参提醒（口感标签闭环）

public struct DialInAdvice: Codable, Equatable, Sendable {
    public var title: String
    public var bullets: [String]
    public var suggestedTempDeltaC: Int
    public var sourceTags: [String]
    public var sourceShotSummary: String

    public init(title: String, bullets: [String], suggestedTempDeltaC: Int, sourceTags: [String], sourceShotSummary: String) {
        self.title = title
        self.bullets = bullets
        self.suggestedTempDeltaC = suggestedTempDeltaC
        self.sourceTags = sourceTags
        self.sourceShotSummary = sourceShotSummary
    }
}

public enum DialInAdvisor {
    public static let quickTasteTags: [String] = ["偏酸", "偏苦", "偏淡", "偏涩", "刚好"]

    /// 根据某豆最近一杯的口味标签/备注生成下杯调参建议（针对 DATA-S 变压变流机型）。
    public static func advice(tags: [String], notes: String = "", shot: ShotRecord? = nil, baseTempC: Int? = nil) -> DialInAdvice? {
        let joined = (tags + [notes]).joined(separator: " ")
        let hasSour = joined.contains("酸")
        let hasBitter = joined.contains("苦") || joined.contains("焦")
        let hasAstringent = joined.contains("涩") || joined.contains("刮")
        let hasWeak = joined.contains("淡") || joined.contains("水感") || joined.contains("薄")
        let hasStrong = joined.contains("浓")
        let hasJustRight = (tags.contains("刚好") || tags.contains("均衡好喝") || tags.contains("好喝")) && !hasSour && !hasBitter && !hasAstringent && !hasWeak && !hasStrong
        let rawTemp = baseTempC ?? shot?.profileSnapshot.brewTempC ?? 93

        if hasJustRight {
            let summary = shot.map { String(format: "上杯 %.1fg · %.0fs", $0.measuredYieldG, $0.durationS) } ?? "上杯表现稳定"
            return DialInAdvice(title: "上杯反馈「刚好」，建议保持基准",
                                bullets: ["保留当前曲线段数、压力/流量节奏与研磨刻度不变。", "若想突出甜感，可在 \(rawTemp)°C 基础上 ±0.5~1°C 微调水温对比。"],
                                suggestedTempDeltaC: 0, sourceTags: tags, sourceShotSummary: summary)
        }
        guard hasSour || hasBitter || hasAstringent || hasWeak || hasStrong else { return nil }

        var titleParts: [String] = []
        var bullets: [String] = []
        var delta = 0

        if hasSour && (hasBitter || hasAstringent) {
            titleParts.append("酸苦并存（多为萃取不均或通道效应）")
            bullets.append("不要单纯拉高温水温或大幅调细研磨：优先把预浸流量调柔（1.5~2.5 ml/s）并延长低压浸润 3~5 秒，让粉饼均匀吃透水。")
            bullets.append("主萃前中段维持平稳压力（8~9 bar）或平缓变流，减少后段高压冲刷细粉带来的涩感。")
        } else if hasSour || hasWeak {
            if hasSour { titleParts.append("偏酸（萃取略不足）") } else { titleParts.append("偏淡 / 水感偏薄") }
            delta = hasSour ? 1 : 0
            if hasSour {
                bullets.append("水温上调 \(rawTemp)→\(min(105, rawTemp + 1))°C（+1°C），提高可溶性风味萃取率。")
                bullets.append("预浸后多给 2~3 秒浸泡，让粉饼内部气体先排出再进主萃，减少尖酸。")
            }
            if hasWeak {
                bullets.append("若主要是醇厚度/浓度偏薄而不尖酸：粉量 +0.5g 或液重目标收 3~5g（更浓更饱满），或研磨微调研磨刻度调细一小格。")
            }
            bullets.append("若粉碗后段稀汤感明显，可略调细研磨（一次 0.1~0.2 格小步进），避免一次调太细引发喷溅苦涩。")
        }

        if hasStrong && !hasSour && !hasBitter && !hasAstringent && !hasWeak {
            titleParts.append("偏浓 / 口感过重")
            bullets.append("目标液重增加 4~6g 拉长粉水比（例如从 1:2 拉到 1:2.3），或粉量微减 0.3~0.5g。")
            bullets.append("若浓同时伴有焦苦，水温再降 1°C 会更干净顺口。")
        }

        if (hasBitter || hasAstringent) && !hasSour {
            titleParts.append(hasAstringent ? "偏涩（后段过萃/细粉冲刷）" : "偏苦（后段过萃）")
            delta = hasAstringent ? -1 : -1
            bullets.append("水温下调 \(rawTemp)→\(max(80, rawTemp - 1))°C（-1°C），降低后段苦味与涩感溶出。")
            bullets.append("尾段提前柔和降压/降流（后段压力比当前低 1~2 bar），或减少最后一段液重 3~5g 截短尾段。")
            bullets.append("研磨方向先调粗一点点（0.1~0.2 格），排查是否细粉过多导致后段发涩。")
        }

        let summary: String
        if let s = shot {
            summary = String(format: "上杯：%@ · %.1fg 液 · %.0fs · 峰值 %.1f bar", s.profileName, s.measuredYieldG, s.durationS, s.peakPressure)
        } else {
            summary = "来自该豆历史口味标签"
        }
        var seenBullets = Set<String>(); let uniq = bullets.filter { seenBullets.insert($0).inserted }
        return DialInAdvice(title: titleParts.joined(separator: " · "), bullets: uniq,
                            suggestedTempDeltaC: delta, sourceTags: tags, sourceShotSummary: summary)
    }
}

// MARK: - 秤自动去皮增强（#365：后放杯瞬间重量阶跃识别）

public extension DialInAdvisor {
    /// 根据口感建议生成独立的微调曲线副本（不改原曲线、不直接下发机器）。
    static func adjustedProfile(base: BrewProfile, advice: DialInAdvice) -> BrewProfile {
        var copy = base
        copy.id = UUID()
        copy.name = String((base.name + " · 口感微调").prefix(40))
        let delta = advice.suggestedTempDeltaC
        copy.brewTempC = Int(min(105, max(80, base.brewTempC + delta)))
        var prevTemp: Int? = nil
        for idx in copy.stages.indices {
            let currentStageTemp = copy.stages[idx].tempC ?? Double(base.brewTempC)
            var targetT = min(105, max(80, Int(currentStageTemp.rounded()) + delta))
            if let pt = prevTemp {
                targetT = min(pt + 5, max(pt - 5, targetT))
            }
            copy.stages[idx].tempC = Double(targetT)
            prevTemp = targetT
        }
        let note = "口感调参建议：\(advice.title)"
        copy.notes = base.notes.isEmpty ? note : (base.notes + "\n" + note)
        return copy
    }
}

public enum ScaleAutoTareLogic {
    /// 检测「先开萃、后放杯」：开萃后短窗口内秤读数在极短时间内出现 >= 25g 的正向阶跃，
    /// 而正常出液/注水在 0.8s 内不可能增加 25g（物理流速上限远低于 31ml/s），可可靠区分放杯与咖啡液流入。
    public static func shouldAutoZeroForCupPlacement(prevWeight: Double, prevAt: Date,
                                                     currentWeight: Double, currentAt: Date,
                                                     brewStartAt: Date,
                                                     windowSeconds: TimeInterval = 15.0) -> Bool {
        let sinceBrew = currentAt.timeIntervalSince(brewStartAt)
        guard sinceBrew >= 0, sinceBrew <= windowSeconds else { return false }
        let dt = currentAt.timeIntervalSince(prevAt)
        guard dt > 0, dt <= 0.9 else { return false }
        let jump = currentWeight - prevWeight
        return jump >= 25.0
    }
}

// MARK: - 结构化生命周期事件（#352，供 MCP 外部 AI 订阅出杯与追问口感）

public struct BrewLifecycleEvent: Codable, Identifiable, Sendable {
    public var id: Int
    public var type: String
    public var date: Date
    public var summary: String
    public var shotId: String?
    public var beanBatchId: String?
    public var detail: [String: String]

    public init(id: Int, type: String, date: Date = Date(), summary: String, shotId: String? = nil, beanBatchId: String? = nil, detail: [String: String] = [:]) {
        self.id = id
        self.type = type
        self.date = date
        self.summary = summary
        self.shotId = shotId
        self.beanBatchId = beanBatchId
        self.detail = detail
    }
}


/// 选豆后弹出（非阻塞）的「下杯调参提醒」数据模型。
public struct DialInPromptItem: Identifiable, Sendable {
    public let id: UUID // 与 beanID 相同
    public var beanID: UUID
    public var beanName: String
    public var advice: DialInAdvice
    public var baseTempC: Double
    public var targetProfileID: UUID

    public init(beanID: UUID, beanName: String, advice: DialInAdvice, baseTempC: Double, targetProfileID: UUID) {
        self.id = beanID
        self.beanID = beanID
        self.beanName = beanName
        self.advice = advice
        self.baseTempC = baseTempC
        self.targetProfileID = targetProfileID
    }
}
