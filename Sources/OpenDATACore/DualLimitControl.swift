import Foundation

// MARK: - 泵流量估计（累计水量 1411 差分，规避 1422 非真实流量计读数）

/// 通过寄存器 1411 累计泵入水量在滑动窗口内做最小二乘线性拟合求斜率（mL/s）。
/// 说明：寄存器 1422 与水量积分比例在 0.97x–2.09x 漂移（Crema 实测），不可用于限流闭环；
/// 1411 分辨率为整数 1 mL，最小二乘对多点窗口拟合比首尾差分更能吸收单毫升量化跳变。
public struct PumpFlowEstimator {
    public var windowSec: TimeInterval
    public var minSpanSec: TimeInterval
    private let emaTauSec: Double
    public private(set) var latestEstimateMlS: Double = 0

    private var points: [(t: TimeInterval, v: Double)] = []
    private var lastRawVolume: Double?
    private var lastTime: TimeInterval?
    private var lastEstimateTime: TimeInterval?
    private var hasEstimate: Bool = false
    private var unwrappedBase: Double = 0

    public init(windowSec: TimeInterval = 0.7, minSpanSec: TimeInterval = 0.25) {
        let w = max(0.6, windowSec)
        self.windowSec = w
        self.minSpanSec = min(max(0.15, minSpanSec), w)
        // OLS 窗口群延迟约为 windowSec/2；EMA 时间常数随窗口自适应（默认 0.7s 窗口对应 0.154s），
        // 将流量信号链理论滤波滞后从约 0.88s 降到约 0.5s，避免限流外环用过期流量做补偿。
        self.emaTauSec = min(0.28, max(0.13, w * 0.22))
    }

    public mutating func reset() {
        points.removeAll(keepingCapacity: true)
        lastRawVolume = nil
        lastTime = nil
        lastEstimateTime = nil
        hasEstimate = false
        unwrappedBase = 0
        latestEstimateMlS = 0
    }

    public mutating func addSample(time: TimeInterval, rawVolumeMl: Double) {
        guard time.isFinite, rawVolumeMl.isFinite, rawVolumeMl >= 0 else { return }
        // 时间倒退（异常帧或时钟跳变）则重新起算
        if let lt = lastTime, time < lt - 0.05 {
            reset()
        }
        // 累计泵水量回零（新一杯或机身清零）：大于 3mL 的回落视为清零，窗口重新起算，避免差分出负流速
        if let lr = lastRawVolume, rawVolumeMl < lr - 3.0 {
            points.removeAll(keepingCapacity: true)
            unwrappedBase = rawVolumeMl
        }
        if lastTime == nil || points.isEmpty {
            unwrappedBase = rawVolumeMl
        }
        var u = rawVolumeMl - unwrappedBase
        if let prev = points.last?.v, u < prev {
            // 计量回退几毫升但未达清零阈值时按持平处理
            u = prev
        }
        points.append((t: time, v: u))
        lastRawVolume = rawVolumeMl
        lastTime = time

        let cutoff = time - windowSec
        while points.count > 2, let first = points.first, first.t < cutoff {
            points.removeFirst()
        }
        recompute()
    }

    private mutating func recompute() {
        guard points.count >= 3, let first = points.first, let last = points.last,
              last.t - first.t >= minSpanSec else {
            return
        }
        let n = Double(points.count)
        let meanT = points.reduce(0.0) { $0 + $1.t } / n
        let meanV = points.reduce(0.0) { $0 + $1.v } / n
        var num = 0.0
        var den = 0.0
        for p in points {
            let dt = p.t - meanT
            num += dt * (p.v - meanV)
            den += dt * dt
        }
        guard den > 1e-9 else { return }
        let rawSlope = max(0.0, num / den)
        // 时间常数自适应 EMA（tau≈0.28s）：吸收 1mL 量化端点抖动，同时保持亚秒级响应
        if !hasEstimate {
            latestEstimateMlS = rawSlope
            hasEstimate = true
        } else {
            let dtEst = max(0.01, min(0.5, last.t - (lastEstimateTime ?? (last.t - 0.1))))
            let alpha = 1.0 - exp(-dtEst / emaTauSec)
            latestEstimateMlS = alpha * rawSlope + (1.0 - alpha) * latestEstimateMlS
        }
        lastEstimateTime = last.t
    }
}

// MARK: - 双目标限幅外环（压力主控限流 / 流量主控限压，共用同一套 PI + 快降保护）

/// 机身固定跑单一调节器（1459 锁定），App 在机身原生内环之外叠加限幅外环。
/// - mode == .pressure：定压限流。mainTarget 为用户压力目标(bar)，limitTarget 为流量上限(ml/s)。
/// - mode == .flow：定流限压。mainTarget 为用户流量目标(ml/s)，limitTarget 为压力上限(bar)。
/// 输出始终落在 [0, mainTarget] 内，因此主目标永远不会被突破；限幅为 0 时 100% 原样透传主目标。
public struct DualLimitController: Equatable {
    public var mode: StagePriority
    public var maxPressureBar: Double
    public var maxFlowMlS: Double

    // 定压限流外环参数（平滑 PI + 死区 + 抗积分饱和 + 防停泵地板）
    public var flowDeadband: Double = 0.15
    public var kpPressurePerFlow: Double = 0.35
    public var kiFlowBelowUp: Double = 1.4     // 实测流量低于上限时向主目标恢复的速率系数
    public var kiFlowOverDown: Double = 2.4    // 实测流量超上限时下调允许压力的速率系数

    // 定流限压外环参数（压力为 0.1bar 高精度模拟量，轻 EMA 滤波防尖刺又不拖慢保护）
    public var pressureDeadband: Double = 0.15
    public var pressureEmaAlpha: Double = 0.45
    public var kpFlowPerPressure: Double = 0.85
    public var kiPressBelowUp: Double = 1.8
    public var kiPressOverDown: Double = 4.2

    public private(set) var capValue: Double = 0
    public private(set) var pressureEma: Double? = nil
    private var flowEma: Double = 0
    private var flowEmaInit: Bool = false
    private var prevCmd: Double = 0
    private var startedOnce: Bool = false
    private var lastTickAt: TimeInterval? = nil

    public init(mode: StagePriority, maxPressureBar: Double = 12.0, maxFlowMlS: Double = ProfileCompiler.defaultMaxFlowMlS) {
        self.mode = mode
        self.maxPressureBar = FreehandLiveLogic.maxPressureLimit(userMaxPressureBar: maxPressureBar)
        self.maxFlowMlS = FreehandLiveLogic.maxFlowLimit(userMaxFlowMlS: maxFlowMlS)
    }

    public mutating func reset(initialCap: Double = 0) {
        let hi = mode == .pressure ? maxPressureBar : maxFlowMlS
        capValue = min(max(0, initialCap), hi)
        prevCmd = capValue
        pressureEma = nil
        flowEma = 0
        flowEmaInit = false
        startedOnce = false
        lastTickAt = nil
    }

    /// 单步计算应下发到 1419 的目标值（单位与 mode 对应：压力 bar 或流量 ml/s）。
    /// 设计铁律：
    /// 1) 未超限时透传主目标（积分基准顶在 mt，不叠加正向比例，保证滑块线性跟手）；
    /// 2) 超限时只对超差方向叠加比例项并下调积分基准 capValue，绝不把含比例项的 cmd 回写进 capValue；
    /// 3) 防停泵下限：主目标非零时输出永不低于 floor（压力 min(mt,max(1.2,0.25mt)) bar、流量 min(mt,max(0.6,0.2mt)) ml/s），
    ///    绝不把泵目标砸到 0 导致机身停泵退出萃取、随后再恢复形成 0↔上限方波振荡；
    /// 4) 输出 slew 平滑，单拍不突跳。
    public mutating func tick(mainTarget: Double,
                              limitTarget: Double,
                              measuredPressureBar: Double,
                              measuredFlowMlS: Double,
                              at time: TimeInterval) -> Double {
        let dt: TimeInterval
        if let last = lastTickAt {
            dt = min(0.5, max(0.03, time - last))
        } else {
            dt = 0.12
        }
        lastTickAt = time

        let hardP = FreehandLiveLogic.maxPressureLimit(userMaxPressureBar: maxPressureBar)
        let hardF = FreehandLiveLogic.maxFlowLimit(userMaxFlowMlS: maxFlowMlS)
        let rawMain = mainTarget.isFinite ? max(0, mainTarget) : 0
        let mt = mode == .pressure ? min(rawMain, hardP) : min(rawMain, hardF)
        let lim = limitTarget.isFinite ? max(0, limitTarget) : 0

        if mt <= 0.2 {
            // 用户主动把滑块推到 0（浸泡/关泵段）：正常输出 0
            capValue = 0
            prevCmd = 0
            return 0
        }

        if lim <= 0.05 {
            capValue = mt
            prevCmd = mt
            startedOnce = true
            return quantize(mt)
        }
        if !startedOnce {
            startedOnce = true
            capValue = mt
            prevCmd = mt
        }

        if mode == .pressure {
            let rawFlow = max(0, measuredFlowMlS.isFinite ? measuredFlowMlS : 0)
            flowEma = flowEmaInit ? (0.55 * rawFlow + 0.45 * flowEma) : rawFlow
            flowEmaInit = true
            let e = lim - flowEma
            let eEff: Double = abs(e) <= flowDeadband ? 0 : (e - (e > 0 ? flowDeadband : -flowDeadband))
            let floorP = min(mt, max(1.2, mt * 0.25))
            if eEff < 0 {
                capValue = max(floorP, capValue + kiFlowOverDown * eEff * dt)
            } else {
                // 欠限恢复或死区内微调向 mt 靠拢
                let upRate = max(0.2, kiFlowBelowUp * max(0, eEff)) + (e >= 0 ? 0.6 * e : 0)
                capValue = min(mt, max(floorP, capValue + upRate * dt))
            }
            var cmd = min(mt, max(floorP, capValue + kpPressurePerFlow * min(0, eEff)))
            cmd = min(cmd, hardP)
            let maxStep = 14.0 * dt
            cmd = prevCmd + min(maxStep, max(-maxStep, cmd - prevCmd))
            prevCmd = cmd
            return quantize(min(mt, max(floorP, cmd)))
        } else {
            let rawP = measuredPressureBar.isFinite ? max(0, measuredPressureBar) : 0
            let alpha = pressureEmaAlpha
            let ema: Double
            if let prev = pressureEma {
                ema = alpha * rawP + (1 - alpha) * prev
            } else {
                ema = rawP
            }
            pressureEma = ema
            let effLim = min(hardP, max(1.0, lim))
            let e = effLim - ema
            let eEff: Double = abs(e) <= pressureDeadband ? 0 : (e - (e > 0 ? pressureDeadband : -pressureDeadband))
            let floorF = min(mt, max(0.6, mt * 0.2))
            if eEff < 0 {
                capValue = max(floorF, capValue + kiPressOverDown * eEff * dt)
            } else {
                let upRate = max(0.3, kiPressBelowUp * max(0, eEff)) + (e >= 0 ? 1.2 * e : 0)
                capValue = min(mt, max(floorF, capValue + upRate * dt))
            }
            var cmd = min(mt, max(floorF, capValue + kpFlowPerPressure * min(0, eEff)))
            let maxStep = 8.0 * dt
            cmd = prevCmd + min(maxStep, max(-maxStep, cmd - prevCmd))
            prevCmd = cmd
            return quantize(min(mt, max(floorF, cmd)))
        }
    }

    private func quantize(_ value: Double) -> Double {
        FreehandLiveLogic.clampTarget(mode: mode, value: value, maxPressureBar: maxPressureBar)
    }
}

// MARK: - 曲线执行方式分流判定

/// 决定一张配方在 DATA-S / LITA 上的执行路径：
/// - nativeSingle：所有段只设了单目标 → 完全走原有 `ProfileCompiler` + `reg 87=2` 机身上传路径（零改动）。
/// - hostLimited(primary)：至少一段同时设了主目标和限幅值，且整杯主控方向一致 → App 托管实时曲线（机身单次进入自由模式，全程不切维度）。
/// - nativeMixedLimitsIgnored：存在双值段但各段主控方向混杂（例如前段流量主控、后段压力主控） → 机身原生分段交替执行（不中途停泵），限幅值不下发并在 UI 明确提示。
public enum CurveExecutionPlan: Equatable {
    case nativeSingle
    case hostLimited(primary: StagePriority)
    case nativeMixedLimitsIgnored

    public var usesHostExecution: Bool {
        if case .hostLimited = self { return true }
        return false
    }
}

public enum DualCurveRouter {
    public static let minimumLimitValue: Double = 0.05

    public static func isNormalStageProfile(_ profile: BrewProfile) -> Bool {
        !profile.usesRecordingCurve && profile.isPourOverSeq != true && !profile.stages.isEmpty
    }

    public static func primaryTarget(for stage: BrewStage) -> Double {
        stage.priority == .pressure ? max(0, stage.pressure) : max(0, stage.flow)
    }

    public static func limitValue(for stage: BrewStage) -> Double {
        stage.priority == .pressure ? max(0, stage.flow) : max(0, stage.pressure)
    }

    public static func stageHasLimit(_ stage: BrewStage) -> Bool {
        limitValue(for: stage) >= minimumLimitValue
    }

    public static func plan(for profile: BrewProfile, supportsFlowControl: Bool = true, supportsLiveFreeSession: Bool = true) -> CurveExecutionPlan {
        guard isNormalStageProfile(profile) else { return .nativeSingle }
        let hasLimit = profile.stages.contains { stageHasLimit($0) }
        let hasStageWeight = profile.requiresStageWeightStepper
        guard hasLimit || hasStageWeight else { return .nativeSingle }
        // LITA 不支持 1419 实时自由会话外环：限幅不启动 App 托管，回落为机身原生分段执行。
        guard supportsLiveFreeSession else { return .nativeMixedLimitsIgnored }

        let priorities = Set(profile.stages.map { $0.priority })
        guard priorities.count == 1, let primary = profile.stages.first?.priority else {
            return .nativeMixedLimitsIgnored
        }
        if primary == .flow && !supportsFlowControl {
            return .nativeMixedLimitsIgnored
        }
        return .hostLimited(primary: primary)
    }

    /// 短标签（用于曲线库卡片角标/详情顶部横幅）
    public static func executionBadge(_ plan: CurveExecutionPlan, supportsLiveFreeSession: Bool = true, hasStageWeights: Bool = false, hasZeroDurationStage: Bool = false) -> (text: String, detail: String)? {
        if !supportsLiveFreeSession, case .nativeMixedLimitsIgnored = plan { return nil }
        if hasZeroDurationStage, case .hostLimited = plan {
            return ("App 托管 · 纯液重跳段", "时间上限为 0 的分段只按本段液重目标推进（不按秒数跳段），末段达液重后自动停泵；纯液重段秤持续失联 15 秒自动安全停泵。需连接电子秤并保持蓝牙连接。")
        }
        if hasStageWeights, case .hostLimited = plan {
            return ("App 托管 · 阶段液重跳段", "每段达到设定时间或本段秤液重目标（先到为准）即推进下一段参数，末段完成后自动停泵；流量参考优先用电子秤实测流速。需保持蓝牙与电子秤连接。")
        }
        if hasStageWeights, case .nativeMixedLimitsIgnored = plan, supportsLiveFreeSession {
            return ("阶段液重未生效 · 方向混排", "已填本段液重目标，但各段压力/流量主控方向不一致；请在编辑器统一为全压力或全流量主控后再运行。")
        }
        switch plan {
        case .nativeSingle:
            return nil
        case .hostLimited(let primary):
            if primary == .pressure {
                return ("App 托管 · 定压限流", "由手机实时推进压力目标并限制流量上限（1419 连续修正），过程中需保持蓝牙连接；不可绑定机身按键离线运行。")
            }
            return ("App 托管 · 定流限压", "由手机实时推进流量目标并限制压力上限（1419 连续修正），过程中需保持蓝牙连接；不可绑定机身按键离线运行。")
        case .nativeMixedLimitsIgnored:
            return ("原生混合段 · 限幅不生效", "曲线混排了压力主控与流量主控段，机身将按段自动切换调节器（整秒分段、不中断）；非主控一侧的数值不会作为限幅参与运行。")
        }
    }
}

// MARK: - 托管曲线时间轴（与图上目标分段严格同一时间游标）

public enum HostedCurveTimeline {
    public struct Point: Equatable {
        public var mainTarget: Double
        public var limitTarget: Double
        public var isSoak: Bool
        public var stageIndex: Int
        public var stageElapsed: Double
        public var stageDuration: Double
        public var pastLastStage: Bool
    }

    /// 求曲线时间在 t 秒时的主目标、限幅与浸泡状态。
    /// 游标推进规则与 `BrewProfile.targetPoint(at:)` 及 `LiveCurveChartView` 完全一致（段后浸泡计入墙钟时间）；
    /// 最后一个出水段结束后若全局结束目标（液重/水量）尚未达到，则保持最后一段目标继续推进（GeeFlow waitsForGlobalGoal 同款策略），由 wallTimeout 兜底。
    public static func point(at t: TimeInterval, stages: [BrewStage], primaryMode: StagePriority) -> Point {
        guard t >= 0, !stages.isEmpty else {
            return Point(mainTarget: 0, limitTarget: 0, isSoak: true, stageIndex: 0, stageElapsed: 0, stageDuration: 0, pastLastStage: false)
        }
        var cursor = 0.0
        for (index, s) in stages.enumerated() {
            let dur = max(1.0, Double(s.duration))
            let pumpEnd = cursor + dur
            if t < pumpEnd {
                let isPrimary = s.priority == primaryMode
                let main = isPrimary ? max(0, (primaryMode == .pressure ? s.pressureAt(elapsedS: t - cursor) : s.flow)) : 0
                let lim = isPrimary ? limitTargetLocal(s, primaryMode: primaryMode) : 0
                return Point(mainTarget: main, limitTarget: lim, isSoak: false, stageIndex: index,
                             stageElapsed: max(0, t - cursor), stageDuration: dur, pastLastStage: false)
            }
            let isLast = index == stages.count - 1
            let wait = isLast ? 0 : max(0, Double(s.waitAfter))
            let waitEnd = pumpEnd + wait
            if t < waitEnd {
                return Point(mainTarget: 0, limitTarget: 0, isSoak: true, stageIndex: index,
                             stageElapsed: dur, stageDuration: dur, pastLastStage: false)
            }
            cursor = waitEnd
        }
        let last = stages[stages.count - 1]
        let lastIsPrimary = last.priority == primaryMode
        return Point(
            mainTarget: lastIsPrimary ? primaryTargetLocal(last, primaryMode: primaryMode) : 0,
            limitTarget: lastIsPrimary ? limitTargetLocal(last, primaryMode: primaryMode) : 0,
            isSoak: false, stageIndex: stages.count - 1,
            stageElapsed: max(0, t - (cursor - Double(last.duration))), stageDuration: max(1.0, Double(last.duration)),
            pastLastStage: true
        )
    }

    private static func primaryTargetLocal(_ s: BrewStage, primaryMode: StagePriority) -> Double {
        primaryMode == .pressure ? max(0, s.pressure) : max(0, s.flow)
    }

    private static func limitTargetLocal(_ s: BrewStage, primaryMode: StagePriority) -> Double {
        let v = primaryMode == .pressure ? max(0, s.flow) : max(0, s.pressure)
        return v >= DualCurveRouter.minimumLimitValue ? v : 0
    }

    /// 墙钟保护上限（秒），与 AppModel 曲线保护时长口径一致：min(200, max(45, planned + 25))
    public static func wallTimeoutSeconds(plannedWallDuration: Double) -> TimeInterval {
        min(200.0, max(45.0, plannedWallDuration + 25.0))
    }
}
