import Foundation

public enum StagePriority: String, Codable, CaseIterable, Sendable {
    case pressure
    case flow

    public var label: String { self == .pressure ? "压力优先" : "流量优先" }
}

public enum FinishKind: String, Codable, CaseIterable, Sendable {
    case weight
    case volume
}

public struct FreeCurvePoint: Codable, Hashable, Sendable {
    public var tMs: Int
    public var pressure: Double
    public var flow: Double
    public var volumeMl: Double
    public var weightG: Double

    public init(tMs: Int, pressure: Double, flow: Double, volumeMl: Double = 0, weightG: Double = 0) {
        self.tMs = tMs
        self.pressure = pressure
        self.flow = flow
        self.volumeMl = volumeMl
        self.weightG = weightG
    }
}

/// 手滑无损轨迹（每点含压力/流量/累计水量/累计液重，下发时按 500ms 重采样为机身原生 128 点曲线表）
public struct FreeCurveRecording: Codable, Hashable, Sendable {
    public var mode: StagePriority
    public var points: [FreeCurvePoint]

    public init(mode: StagePriority, points: [FreeCurvePoint]) {
        self.mode = mode
        self.points = points
    }

    /// 从任意采样点构造严格递增、0ms 起始的无损录制轨迹（超过机身 127 点容量时保留前 63 秒原速段）
    public static func make(mode: StagePriority, samples: [(t: Double, pressure: Double, flow: Double, volumeMl: Double, weightG: Double)]) -> FreeCurveRecording? {
        let cleaned = samples.filter { $0.t.isFinite && $0.pressure.isFinite && $0.flow.isFinite }.sorted { $0.t < $1.t }
        guard cleaned.count >= 4 else { return nil }
        let t0 = cleaned[0].t
        var pts: [FreeCurvePoint] = []
        var lastMs = -1
        for item in cleaned {
            let ms = Int(((item.t - t0) * 1000.0).rounded())
            guard ms > lastMs else { continue }
            let maxSpanMs = 126 * 500
            if ms > maxSpanMs { break }
            pts.append(FreeCurvePoint(tMs: ms,
                                      pressure: max(0, min(12.0, item.pressure)),
                                      flow: max(0, min(12.0, item.flow)),
                                      volumeMl: max(0, item.volumeMl),
                                      weightG: max(0, item.weightG)))
            lastMs = ms
        }
        guard pts.count >= 4 else { return nil }
        return FreeCurveRecording(mode: mode, points: pts)
    }
}

public struct BrewStage: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    public var duration: Int
    public var priority: StagePriority
    public var pressure: Double
    public var flow: Double
    public var waitAfter: Int
    /// 手冲 SEQ 专用：本段目标水温（°C）。nil 表示沿用曲线水温（旧曲线 JSON 解码为 nil，完全向后兼容）。
    public var tempC: Double?
    /// 手冲 SEQ 专用：本段目标注水量（mL）。nil 表示普通定时压力/流量段。
    public var targetWaterMl: Double?
    /// 本阶段液重限制（g，按本段泵水开始后电子秤净增液重计算）。
    /// nil 或 0 表示不设液重限制（仅按本段运行秒数推进）；设置后由 App 托管按「时间到或本段液重到，先到为准」跳段。
    public var stageWeightG: Double?
    /// 段内压力斜坡开关（可选 Bool? 保证旧曲线 JSON 缺键解码为 nil，完全向后兼容）。
    /// 开启后本段在运行秒数 duration 内，压力从 pressureRampStartBar 线性缓慢升/降到本段主目标 pressure。
    public var pressureRampEnabled: Bool?
    /// 段内压力斜坡起始压力（bar，nil 默认 1.0）。终点为本段 pressure，用时为本段 duration。
    public var pressureRampStartBar: Double?

    public init(id: UUID = UUID(), label: String, duration: Int, priority: StagePriority,
                pressure: Double = 0, flow: Double = 0, waitAfter: Int = 0,
                tempC: Double? = nil, targetWaterMl: Double? = nil, stageWeightG: Double? = nil,
                pressureRampEnabled: Bool? = nil, pressureRampStartBar: Double? = nil) {
        self.id = id
        self.label = label
        self.duration = duration
        self.priority = priority
        self.pressure = pressure
        self.flow = flow
        self.waitAfter = waitAfter
        self.tempC = tempC
        self.targetWaterMl = targetWaterMl
        self.stageWeightG = stageWeightG
        self.pressureRampEnabled = pressureRampEnabled
        self.pressureRampStartBar = pressureRampStartBar
    }

    /// 生效的本段液重目标（nil 表示未设本段液重限制）
    public var effectiveStageWeightG: Double? {
        guard let w = stageWeightG, w.isFinite, w >= 1.0 else { return nil }
        return min(200.0, w)
    }

    public var stageWeightBadgeText: String? {
        guard let w = effectiveStageWeightG else { return nil }
        return String(format: "液重 %.0fg", w)
    }

    /// 非主控限幅值（仅双目标限幅有效段返回，< 0.05 为不限）
    public var activeLimitValue: Double? {
        let v = priority == .pressure ? flow : pressure
        return v >= 0.05 ? v : nil
    }
    public var limitShortBadgeText: String? {
        guard let lim = activeLimitValue else { return nil }
        return priority == .pressure ? String(format: "≤%.1fml/s", lim) : String(format: "≤%.1fbar", lim)
    }
    public var limitReadableText: String? {
        guard let lim = activeLimitValue else { return nil }
        return priority == .pressure ? String(format: "限流 ≤%.1f ml/s", lim) : String(format: "限压 ≤%.1f bar", lim)
    }

    public var activeTargetText: String {
        priority == .pressure
            ? String(format: "%.1f bar", pressure)
            : String(format: "%.1f ml/s", flow)
    }
}

public struct BrewProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var notes: String
    public var roastTag: String
    public var brewTempC: Int
    public var finishKind: FinishKind
    public var finishValue: Double
    public var autoLink: Bool
    public var stages: [BrewStage]
    public var isAI: Bool
    public var updatedAt: Date
    public var recording: FreeCurveRecording?
    /// 是否手冲 SEQ 编排配方（最多 10 段，每段按目标水量与水温执行）。
    public var isPourOverSeq: Bool?
    /// 手冲 SEQ 执行方式："machine" 机器变流自动手冲 / "guide" 手动壶冲 App 引导。
    public var pourOverMode: String?
    /// 曲线级总注水量自停目标（mL）：nil 表示关闭，20...300 表示本条曲线开启总注水量自停
    public var totalWaterMl: Double?
    /// 高级（液重优先）曲线原始定义：非 nil 表示该曲线由高级编辑器创建/编辑，阶段由 AdvancedCurveSpec 编译生成
    public var advanced: AdvancedCurveSpec?

    public var isAdvancedCurve: Bool { advanced != nil }

    public init(id: UUID = UUID(), name: String, notes: String = "", roastTag: String = "通用",
                brewTempC: Int = 93, finishKind: FinishKind = .weight, finishValue: Double = 36,
                autoLink: Bool = false, stages: [BrewStage], isAI: Bool = false, updatedAt: Date = Date(),
                recording: FreeCurveRecording? = nil, isPourOverSeq: Bool? = nil, pourOverMode: String? = nil,
                 totalWaterMl: Double? = nil, advanced: AdvancedCurveSpec? = nil) {
        self.id = id
        self.name = name
        self.notes = notes
        self.roastTag = roastTag
        self.brewTempC = brewTempC
        self.finishKind = finishKind
        self.finishValue = finishValue
        self.autoLink = autoLink
        self.stages = stages
        self.isAI = isAI
        self.updatedAt = updatedAt
        self.recording = recording
        self.isPourOverSeq = isPourOverSeq
        self.pourOverMode = pourOverMode
        self.totalWaterMl = totalWaterMl
        self.advanced = advanced
    }

    public var usesRecordingCurve: Bool {
        guard let r = recording else { return false }
        return !r.points.isEmpty
    }

    public var totalDuration: Double { plannedWallDuration }

    public var plannedWallDuration: Double {
        if let rec = recording, let last = rec.points.last, !rec.points.isEmpty {
            return max(1.0, Double(last.tMs) / 1000.0)
        }
        var total = 0.0
        for (index, s) in stages.enumerated() {
            total += s.timelineDurationS + (index == stages.count - 1 ? 0 : Double(s.waitAfter))
        }
        return total
    }

    public func targetPoint(at t: Double) -> (pressure: Double, flow: Double, active: Bool) {
        guard t >= 0 else { return (0, 0, false) }
        if let rec = recording, !rec.points.isEmpty {
            let tMs = t * 1000.0
            let first = rec.points[0]
            let last = rec.points[rec.points.count - 1]
            if tMs <= Double(first.tMs) { return (first.pressure, first.flow, true) }
            if tMs > Double(last.tMs) + 50 { return (0, 0, false) }
            for i in 0..<(rec.points.count - 1) {
                let a = rec.points[i]
                let b = rec.points[i + 1]
                if tMs <= Double(b.tMs) {
                    let span = max(1.0, Double(b.tMs - a.tMs))
                    let ratio = max(0.0, min(1.0, (tMs - Double(a.tMs)) / span))
                    return (a.pressure + (b.pressure - a.pressure) * ratio,
                            a.flow + (b.flow - a.flow) * ratio, true)
                }
            }
            return (last.pressure, last.flow, true)
        }
        var cursor = 0.0
        for (index, s) in stages.enumerated() {
            let pumpEnd = cursor + s.timelineDurationS
            if t < pumpEnd {
                return (s.priority == .pressure ? s.pressureAt(elapsedS: t - cursor) : 0,
                        s.priority == .flow ? s.flow : 0, true)
            }
            let isLast = index == stages.count - 1
            let waitEnd = pumpEnd + (isLast ? 0 : Double(s.waitAfter))
            if t < waitEnd { return (0, 0, false) }
            cursor = waitEnd
        }
        return (0, 0, false)
    }

    public static let presets: [BrewProfile] = [
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!, name: "经典变压浓缩", notes: "低压浸润后进入主萃，尾段柔和降压", roastTag: "中深烘", brewTempC: 92,
                    finishKind: .weight, finishValue: 36, stages: [
            BrewStage(label: "预浸", duration: 6, priority: .pressure, pressure: 3.0, waitAfter: 6),
            BrewStage(label: "升压", duration: 4, priority: .pressure, pressure: 8.5),
            BrewStage(label: "主萃", duration: 14, priority: .pressure, pressure: 8.8),
            BrewStage(label: "尾段降压", duration: 10, priority: .pressure, pressure: 6.2)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!, name: "浅烘 SOE 流量优先", notes: "较高流量穿透浅烘结构，甜感向收尾", roastTag: "浅烘", brewTempC: 94,
                    finishKind: .weight, finishValue: 38, stages: [
            BrewStage(label: "浸润", duration: 5, priority: .flow, flow: 4.0, waitAfter: 8),
            BrewStage(label: "爬升", duration: 6, priority: .flow, flow: 3.2),
            BrewStage(label: "高甜主萃", duration: 14, priority: .flow, flow: 2.6),
            BrewStage(label: "柔压收尾", duration: 8, priority: .pressure, pressure: 5.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000003")!, name: "Turbo 低压长萃", notes: "低压少扰动、较长粉层接触，适合中浅烘拼配", roastTag: "中浅烘", brewTempC: 93,
                    finishKind: .weight, finishValue: 40, stages: [
            BrewStage(label: "低压进水", duration: 5, priority: .pressure, pressure: 3.5, waitAfter: 3),
            BrewStage(label: "低阻萃取", duration: 24, priority: .flow, flow: 3.5),
            BrewStage(label: "稳定尾流", duration: 8, priority: .flow, flow: 2.8)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000004")!, name: "厌氧发酵轻压", notes: "降低扰动抑制苦涩，拉长浸泡与甜感段", roastTag: "发酵处理", brewTempC: 91,
                    finishKind: .weight, finishValue: 34, stages: [
            BrewStage(label: "低压预浸", duration: 8, priority: .pressure, pressure: 2.5, waitAfter: 10),
            BrewStage(label: "温和萃取", duration: 12, priority: .pressure, pressure: 6.5),
            BrewStage(label: "缓降", duration: 10, priority: .flow, flow: 1.8)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000005")!, name: "深烘浓郁低苦", notes: "较短接触、控制尾段压力与温度", roastTag: "深烘", brewTempC: 90,
                    finishKind: .weight, finishValue: 32, stages: [
            BrewStage(label: "快速预浸", duration: 4, priority: .pressure, pressure: 3.0, waitAfter: 3),
            BrewStage(label: "浓缩萃取", duration: 15, priority: .pressure, pressure: 8.0),
            BrewStage(label: "早降尾压", duration: 6, priority: .pressure, pressure: 4.0)
        ]),
        // MARK: DATA-S 官方原生水量结束模式扩展经典曲线（恒压 / 变压 / 预浸闷蒸 / 变流 Bloom / Turbo / 超萃 / 低因等）
        // DATA-S 机身原生按实际累计水量（mL）到达目标值自动停泵，下列新增预设均使用 .volume 水量目标。
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000006")!, name: "恒压 9bar 经典", notes: "官方 Constant Pressure 恒压曲线：单段 9bar 恒压，机身按累计水量自动停泵（物理按键出厂默认类型）", roastTag: "中深烘", brewTempC: 92,
                    finishKind: .volume, finishValue: 60, stages: [
            BrewStage(label: "恒压萃取", duration: 32, priority: .pressure, pressure: 9.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000007")!, name: "中烘拿铁 · 精控闷蒸", notes: "低压预浸后关泵闷蒸润透粉饼，再阶梯升压萃甜、尾段降压减苦，适合中烘拿铁拼配", roastTag: "中烘", brewTempC: 92,
                    finishKind: .volume, finishValue: 62, stages: [
            BrewStage(label: "低压预浸", duration: 8, priority: .pressure, pressure: 2.5, waitAfter: 12),
            BrewStage(label: "柔和升压", duration: 5, priority: .pressure, pressure: 5.5),
            BrewStage(label: "主萃恒压", duration: 12, priority: .pressure, pressure: 8.0),
            BrewStage(label: "尾段降压", duration: 8, priority: .pressure, pressure: 5.5)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000008")!, name: "深烘 Bloom 变流", notes: "小流量预湿后长时关泵 Bloom 排气，再以变流过渡压低细粉扰动，尾段柔压避免焦苦", roastTag: "深烘", brewTempC: 89,
                    finishKind: .volume, finishValue: 58, stages: [
            BrewStage(label: "小流预湿", duration: 6, priority: .flow, flow: 4.0, waitAfter: 16),
            BrewStage(label: "变流萃取", duration: 12, priority: .flow, flow: 3.2),
            BrewStage(label: "柔压收尾", duration: 8, priority: .pressure, pressure: 5.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000009")!, name: "E61 经典预浸变压", notes: "3bar 低压预浸贴合粉层，浸泡后升压至 8.5bar 主萃，尾段降压收尾", roastTag: "中深烘", brewTempC: 92,
                    finishKind: .volume, finishValue: 60, stages: [
            BrewStage(label: "低压预浸", duration: 8, priority: .pressure, pressure: 3.0, waitAfter: 8),
            BrewStage(label: "升压过渡", duration: 5, priority: .pressure, pressure: 5.5),
            BrewStage(label: "峰值主萃", duration: 12, priority: .pressure, pressure: 8.5),
            BrewStage(label: "尾段降压", duration: 10, priority: .pressure, pressure: 6.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000010")!, name: "Slayer 超低压慢预浸", notes: "Slayer 流派：1.8bar 超低压长预浸充分浸润浅烘硬豆，浸泡后高压短促萃出高甜感", roastTag: "浅烘", brewTempC: 93,
                    finishKind: .volume, finishValue: 62, stages: [
            BrewStage(label: "超低压浸润", duration: 18, priority: .pressure, pressure: 1.8, waitAfter: 10),
            BrewStage(label: "高压萃甜", duration: 16, priority: .pressure, pressure: 9.0),
            BrewStage(label: "尾段缓降", duration: 6, priority: .pressure, pressure: 6.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000011")!, name: "Turbo 6mL/s 纯流量快萃", notes: "Turbo Shot 高流速少浸泡思路：短时低压预湿后 6mL/s 流量优先快萃，强调明亮酸质与低苦涩", roastTag: "浅烘", brewTempC: 94,
                    finishKind: .volume, finishValue: 68, stages: [
            BrewStage(label: "快速预湿", duration: 4, priority: .pressure, pressure: 3.0),
            BrewStage(label: "高流主萃", duration: 12, priority: .flow, flow: 6.0),
            BrewStage(label: "稳流收尾", duration: 8, priority: .flow, flow: 5.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000012")!, name: "Allongé 单品超萃", notes: "Allongé 超萃玩法：3.8bar 低压长接触 + 较高液水比拉通萃取率，把浅烘花果香做进大杯量", roastTag: "超萃", brewTempC: 92,
                    finishKind: .volume, finishValue: 115, stages: [
            BrewStage(label: "低压润湿", duration: 5, priority: .pressure, pressure: 3.0, waitAfter: 3),
            BrewStage(label: "低压长萃", duration: 32, priority: .pressure, pressure: 3.8),
            BrewStage(label: "柔流收尾", duration: 10, priority: .flow, flow: 3.2)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000013")!, name: "Cafe Crema 美式长萃", notes: "大水量柔和长萃（约 130mL 泵水量），保留 Crema 与醇厚感，接近手冲/美式口感", roastTag: "超萃", brewTempC: 93,
                    finishKind: .volume, finishValue: 130, stages: [
            BrewStage(label: "温和预浸", duration: 5, priority: .pressure, pressure: 3.0),
            BrewStage(label: "中压长萃", duration: 25, priority: .pressure, pressure: 5.0),
            BrewStage(label: "尾段柔萃", duration: 10, priority: .pressure, pressure: 4.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000014")!, name: "Hyper 超萃手冲感", notes: "预浸后流量优先 4.5mL/s 模拟手冲滴滤节奏做大杯超萃，口感干净高甜", roastTag: "超萃", brewTempC: 92,
                    finishKind: .volume, finishValue: 100, stages: [
            BrewStage(label: "低压预浸", duration: 6, priority: .pressure, pressure: 3.5, waitAfter: 5),
            BrewStage(label: "手冲感流量萃", duration: 20, priority: .flow, flow: 4.5)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000015")!, name: "厌氧发酵 · 极柔低扰", notes: "针对强发酵/厌氧处理豆：极低压力与极低流量减少发酵刺激与涩感释放", roastTag: "发酵处理", brewTempC: 90,
                    finishKind: .volume, finishValue: 52, stages: [
            BrewStage(label: "极低预浸", duration: 10, priority: .pressure, pressure: 2.0, waitAfter: 12),
            BrewStage(label: "小流慢萃", duration: 20, priority: .flow, flow: 1.8),
            BrewStage(label: "轻压收尾", duration: 8, priority: .pressure, pressure: 4.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000016")!, name: "拿铁拼配 · 坚果甜感", notes: "经典意式奶咖曲线：短预浸 + 8bar 醇厚主萃，突出坚果巧克力与油脂支撑奶泡", roastTag: "中深烘", brewTempC: 92,
                    finishKind: .volume, finishValue: 56, stages: [
            BrewStage(label: "快速预浸", duration: 5, priority: .pressure, pressure: 3.5, waitAfter: 4),
            BrewStage(label: "醇厚主萃", duration: 16, priority: .pressure, pressure: 8.0),
            BrewStage(label: "柔和收尾", duration: 8, priority: .pressure, pressure: 6.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000017")!, name: "低因咖啡 · 低温慢萃", notes: "低因豆易苦涩空散，89°C 低温配 2.2mL/s 小流量慢萃柔化口感", roastTag: "低因", brewTempC: 89,
                    finishKind: .volume, finishValue: 50, stages: [
            BrewStage(label: "低温预浸", duration: 8, priority: .pressure, pressure: 2.5, waitAfter: 6),
            BrewStage(label: "小流主萃", duration: 24, priority: .flow, flow: 2.2),
            BrewStage(label: "柔压尾段", duration: 6, priority: .pressure, pressure: 4.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000018")!, name: "Ristretto 深烘短萃", notes: "短水量高浓度（35mL 泵水量），深烘豆压苦涩提甜香，适合直接饮用或短奶咖", roastTag: "深烘", brewTempC: 89,
                    finishKind: .volume, finishValue: 35, stages: [
            BrewStage(label: "快速预浸", duration: 4, priority: .pressure, pressure: 3.0, waitAfter: 3),
            BrewStage(label: "浓郁短萃", duration: 14, priority: .pressure, pressure: 7.5)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000019")!, name: "四段线性变压爬坡", notes: "流量预湿接压力阶梯爬坡至 9bar 再降至 5bar，模拟手拨变压杆爬升与泄压", roastTag: "中浅烘", brewTempC: 93,
                    finishKind: .volume, finishValue: 64, stages: [
            BrewStage(label: "流量预湿", duration: 5, priority: .flow, flow: 4.0),
            BrewStage(label: "低恒压过渡", duration: 5, priority: .pressure, pressure: 4.0),
            BrewStage(label: "峰值恒压", duration: 10, priority: .pressure, pressure: 9.0),
            BrewStage(label: "尾段泄压", duration: 12, priority: .pressure, pressure: 5.0)
        ]),
        BrewProfile(id: UUID(uuidString: "10000000-0000-0000-0000-000000000020")!, name: "冰美式高浓前段", notes: "94°C 高温短水量集中萃前中段高浓液，直接浇冰保留香气不淡口", roastTag: "冰美式", brewTempC: 94,
                    finishKind: .volume, finishValue: 48, stages: [
            BrewStage(label: "预浸", duration: 4, priority: .pressure, pressure: 4.0),
            BrewStage(label: "高温高浓萃取", duration: 14, priority: .pressure, pressure: 9.0),
            BrewStage(label: "尾段收口", duration: 6, priority: .pressure, pressure: 7.0)
        ])
    ]
}

public enum MachineRunStatus: String, Codable, Sendable {
    case unknown, idle, profile, manual, cleaning, waterFlow, freeVariable

    public var label: String {
        switch self {
        case .unknown: return "状态未知"
        case .idle: return "待机"
        case .profile: return "曲线萃取中"
        case .manual: return "手动萃取中"
        case .cleaning: return "冲洗/清洗中"
        case .waterFlow: return "水流输出中"
        case .freeVariable: return "自由变压/变流中"
        }
    }
}

public struct MachineTelemetry: Codable, Equatable, Sendable {
    public var steamTempC: Double = 0
    public var brewTempC: Double = 0
    public var pressureBar: Double = 0
    public var volumeMl: Double = 0
    public var weightG: Double = 0
    public var weight1415G: Double = 0
    public var weight1412G: Double = 0
    public var flowMlS: Double = 0
    public var weightRateG: Double = 0
    public var elapsedSeconds: Double = 0
    public var shotTimeS: Int = 0
    public var errorCode: Int = 0
    public var rawWords: [Int] = []
    public var receivedAt: Date = Date()

    public init() {}

    public var isWaterAlarm: Bool { errorCode == 1 || errorCode == 8 }
    public var hasAlarm: Bool { errorCode != 0 }

    public var errorText: String? {
        switch errorCode {
        case 0: return nil
        case 1: return "缺水报警 (E1)"
        case 2: return "加热超时 (E2)"
        case 3: return "补水超时 (E3)"
        case 4: return "萃取超时 (E4)"
        case 5: return "压力传感器异常 (E5)"
        case 6: return "蒸汽锅炉温度传感器异常 (E6)"
        case 7: return "冲泡锅炉温度传感器异常 (E7)"
        case 8: return "水位异常 (E8)"
        default: return "未知报警码 \(errorCode)"
        }
    }
}

public struct MachineConfig: Codable, Equatable, Sendable {
    public var brewTempTarget: Int = 92
    public var steamTempTarget: Int = 125
    public var brewBoilerEnabled: Bool = true
    public var steamBoilerEnabled: Bool = false
    public var heatingModeFullSpeed: Bool = true
    public var manualBrewTimeS: Double = 4
    public var manualBrewPressureBar: Double = 9
    public var cleaningTimeS: Double = 5
    public var cleaningStandbyS: Double = 5
    public var cleaningCount: Int = 3
    public var waterAlarmEnabled: Bool = true
    /// 智能拨环开关原始状态（reg 28，0/1；仅 LITA 固件 >=212 使用，其他机型为 nil/false）
    public var agileRingEnabled: Bool? = nil

    public init() {}
}

public enum WaterSupplyLogic {
    public static func isSupplyMode(_ raw: String) -> Bool { raw == "supply" }

    /// 上水模式下屏蔽缺水 E1 / 水位异常 E8（外接水源时水箱传感器无水属于正常），其余故障码照常保护。
    public static func effectiveErrorCode(_ code: Int, supplyModeRaw: String) -> Int {
        if isSupplyMode(supplyModeRaw) && (code == 1 || code == 8) { return 0 }
        return code
    }

    /// 供水模式对应的缺水报警保护开关值：上水模式关闭（false），水箱模式开启（true）。
    public static func waterAlarmSwitchValue(supplyModeRaw: String) -> Bool {
        return !isSupplyMode(supplyModeRaw)
    }
}

public struct AccessoryDevice: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var isConnected: Bool
    public var kind: String
    public var operationStatus: Int?
    public var id: String { kind + ":" + name }

    public init(name: String, isConnected: Bool, kind: String, operationStatus: Int? = nil) {
        self.name = name
        self.isConnected = isConnected
        self.kind = kind
        self.operationStatus = operationStatus
    }
}

public extension BrewProfile {
    /// 是否包含任一本段液重限制（仅普通分段曲线支持；手滑录制轨迹曲线与手冲 SEQ 不使用此字段）
    var hasStageWeightLimits: Bool {
        !usesRecordingCurve && isPourOverSeq != true && stages.contains { $0.effectiveStageWeightG != nil }
    }
}

public struct BrewSample: Codable, Sendable {
    public var seq: Int
    public var id: Int { seq }
    public var time: Double
    public var machineTime: Double
    public var pressure: Double
    public var flow: Double
    public var weight: Double
    public var volume: Double
    public var temp: Double
    /// 机器泵水流估算（mL/s），与 flow（秤出液流速或泵流量口径）严格区分；nil 为旧记录未存该序列。
    public var pumpFlow: Double?

    public init(seq: Int, time: Double, machineTime: Double, pressure: Double, flow: Double,
                weight: Double, volume: Double, temp: Double, pumpFlow: Double? = nil) {
        self.seq = seq
        self.time = time
        self.machineTime = machineTime
        self.pressure = pressure
        self.flow = flow
        self.weight = weight
        self.volume = volume
        self.temp = temp
        self.pumpFlow = pumpFlow
    }
}

public struct ShotRecord: Codable, Identifiable, Sendable {
    public var id: UUID
    public var startedAt: Date
    public var endedAt: Date
    public var profileId: UUID
    public var profileName: String
    public var profileSnapshot: BrewProfile
    public var beanName: String
    public var doseG: Double
    public var targetYieldG: Double
    public var measuredYieldG: Double
    public var durationS: Double
    public var peakPressure: Double
    public var avgPressure: Double
    public var peakFlow: Double
    public var samples: [BrewSample]
    public var tasteTags: [String]
    public var rating: Int
    public var notes: String
    public var aiReview: String
    public var isMock: Bool
    /// 本杯曲线 flow 采样口径：true=电子秤出液流速(g/s)，false=机器泵流量(mL/s)；nil 为旧记录。
    public var flowIsScaleMeasured: Bool?
    /// 本杯出液量是否为无秤泵端水量估算（UI 显示 mL 而非 g）；nil 为旧记录按 false 处理。
    public var yieldIsPumpedEstimate: Bool?

    public init(id: UUID = UUID(), startedAt: Date, endedAt: Date, profileId: UUID, profileName: String,
                profileSnapshot: BrewProfile, beanName: String, doseG: Double, targetYieldG: Double,
                measuredYieldG: Double, durationS: Double, peakPressure: Double, avgPressure: Double,
                peakFlow: Double, samples: [BrewSample], tasteTags: [String] = [], rating: Int = 0,
                notes: String = "", aiReview: String = "", isMock: Bool = false,
                flowIsScaleMeasured: Bool? = nil, yieldIsPumpedEstimate: Bool? = nil) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.profileId = profileId
        self.profileName = profileName
        self.profileSnapshot = profileSnapshot
        self.beanName = beanName
        self.doseG = doseG
        self.targetYieldG = targetYieldG
        self.measuredYieldG = measuredYieldG
        self.durationS = durationS
        self.peakPressure = peakPressure
        self.avgPressure = avgPressure
        self.peakFlow = peakFlow
        self.samples = samples
        self.tasteTags = tasteTags
        self.rating = rating
        self.notes = notes
        self.aiReview = aiReview
        self.isMock = isMock
        self.flowIsScaleMeasured = flowIsScaleMeasured
        self.yieldIsPumpedEstimate = yieldIsPumpedEstimate
    }

    public var ratioText: String {
        guard doseG > 0, measuredYieldG > 0 else { return "—" }
        return String(format: "1:%.2f", measuredYieldG / doseG)
    }
}

public struct TasteFeedback: Codable, Hashable, Sendable {
    public var tags: Set<String>
    public var note: String

    public init(tags: Set<String> = [], note: String = "") {
        self.tags = tags
        self.note = note
    }

    public static let quickTags = ["均衡好喝", "偏酸", "偏苦", "发涩", "太淡", "太浓", "流速过快", "流速过慢", "甜感好"]

    public var hasSignal: Bool { !tags.isEmpty || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

public enum AutonomyLevel: Int, Codable, CaseIterable, Sendable {
    case l1Suggest = 1
    case l2SemiAuto = 2
    case l3SupervisedBatch = 3

    public var title: String {
        switch self {
        case .l1Suggest: return "L1 方案建议"
        case .l2SemiAuto: return "L2 半自动闭环（推荐）"
        case .l3SupervisedBatch: return "L3 监督式自动连杯"
        }
    }

    public var detail: String {
        switch self {
        case .l1Suggest:
            return "AI 只生成和调整曲线，人工确认保存、下发和启停。"
        case .l2SemiAuto:
            return "自动调参、自动下发并回读、自动去皮/基准与称重停萃、自动复盘出下一杯；换粉布粉压粉由人完成后一键启动。"
        case .l3SupervisedBatch:
            return "预先授权 2–5 杯，每杯下发后进入倒计时供你换粉准备；倒计时结束且全部门禁通过才自动启动。异常立即中止批次。"
        }
    }
}

public struct SafetyCheck: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var detail: String
    public var passed: Bool
    public var blocking: Bool

    public init(id: String, title: String, detail: String, passed: Bool, blocking: Bool = true) {
        self.id = id
        self.title = title
        self.detail = detail
        self.passed = passed
        self.blocking = blocking
    }
}

public enum ProfileFormat: String, Codable, Sendable {
    case legacy
    case packed

    public var label: String { self == .legacy ? "经典格式（<18706 / 未知）" : "新版压缩格式（≥18706）" }
}


public struct MaintenanceLogEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var startedAt: Date
    public var kind: String // "quick" 快冲 / "daily" 日常清洁 / "deep" 深度反冲洗
    public var timeS: Double
    public var standbyS: Double
    public var count: Int
    public var note: String

    public init(id: UUID = UUID(), startedAt: Date = Date(), kind: String, timeS: Double, standbyS: Double, count: Int, note: String = "") {
        self.id = id
        self.startedAt = startedAt
        self.kind = kind
        self.timeS = timeS
        self.standbyS = standbyS
        self.count = count
        self.note = note
    }

    public var kindLabel: String {
        switch kind {
        case "quick": return "快速冲水"
        case "deep": return "深度清洁（反冲洗）"
        case "autoFlush": return "自动冲水降温"
        case "daily": return "日常清水冲洗"
        default: return "日常清洁"
        }
    }
}
