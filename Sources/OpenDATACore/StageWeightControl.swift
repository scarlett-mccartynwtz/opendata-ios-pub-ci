import Foundation

// MARK: - 按阶段液重/时间推进的托管步进器（纯逻辑、可单测）
//
// 规则（与用户确认的整体逻辑一致）：
// 1. 每段限制 = 原有运行时间 duration + 新增可选「本段液重目标 stageWeightG」（本段泵水开始后的秤净增液重）。
// 2. 本段计时达到 duration 或本段净增液重达到 stageWeightG，任一先到即结束本段出水：
//    - 有配置段后浸泡 waitAfter（>0 且非末段）：先泵目标归 0 浸泡 waitAfter 秒，再进入下一段；
//    - 未配置浸泡：立刻以当前这一拍下发下一段参数（零空拍延迟）。
// 3. 最后一段到达其液重目标或时间上限：直接判定本杯完成并停机（shouldStopBrew = true，目标归零），
//    不进入「过了末段保持最后目标空等整杯目标」的状态。
// 4. 整杯全局结束目标（finishKind/finishValue，按秤液重或泵水量）与墙钟保护上限始终优先于分段目标。
// 5. duration > 0 时电子秤数据不新鲜绝不触发按液重跳段，退回按本段 duration 时间推进，保证可预测且不超萃。
// 6. duration == 0 表示「关闭时间上限（纯液重模式）」：绝不按时间跳段，只在秤数据新鲜且本段净增液重达 stageWeightG 时推进/停机；
//    若纯液重段连续无新鲜秤数据满 pureWeightScaleLossStopS（15s），立即安全停泵而非盲目跳到下一段；
//    若 duration == 0 且未设液重目标（两者均未设），按 45s 退化安全上限推进本段并在提示中说明，防止无限开泵。

public struct StageWeightStepper: Equatable, Sendable {
    public struct Decision: Equatable, Sendable {
        public let stageIndex: Int
        public let isSoak: Bool
        public let mainTarget: Double
        public let limitTarget: Double
        public let pumpElapsedS: Double
        public let stageYieldG: Double
        public let shouldStopBrew: Bool
        public let finished: Bool
        public let advancedThisTick: Bool
        public let finishReason: String
        public let statusNote: String

        init(stageIndex: Int, isSoak: Bool, mainTarget: Double, limitTarget: Double,
             pumpElapsedS: Double, stageYieldG: Double, shouldStopBrew: Bool, finished: Bool,
             advancedThisTick: Bool, finishReason: String, statusNote: String) {
            self.stageIndex = stageIndex
            self.isSoak = isSoak
            self.mainTarget = mainTarget
            self.limitTarget = limitTarget
            self.pumpElapsedS = pumpElapsedS
            self.stageYieldG = stageYieldG
            self.shouldStopBrew = shouldStopBrew
            self.finished = finished
            self.advancedThisTick = advancedThisTick
            self.finishReason = finishReason
            self.statusNote = statusNote
        }
    }

    public let stages: [BrewStage]
    public let primaryMode: StagePriority
    public let wallTimeoutS: TimeInterval
    public static let pureWeightScaleLossStopS: TimeInterval = 15.0
    public static let noLimitFallbackDurationS: TimeInterval = 45.0

    public private(set) var stageIndex: Int = 0
    public private(set) var soakRemainingS: TimeInterval = 0
    public private(set) var pumpElapsedS: TimeInterval = 0
    public private(set) var stageStartNetWeightG: Double = 0
    public private(set) var finished: Bool = false
    public private(set) var finishReason: String = ""
    private var lastKnownNetWeightG: Double = 0
    private var scaleLossElapsedS: TimeInterval = 0

    public init(stages: [BrewStage], primaryMode: StagePriority, wallTimeoutS: TimeInterval = 120) {
        self.stages = stages
        self.primaryMode = primaryMode
        self.wallTimeoutS = max(15.0, wallTimeoutS)
    }

    private static func f1(_ v: Double) -> String { String(format: "%.1f", v) }
    private static func f0(_ v: Double) -> String { String(format: "%.0f", v) }

    /// 用于时间轴虚线预览/名义预算估算的参考流速（不参与 duration == 0 纯液重段的实际跳段判定）。
    public static func nominalFlowMlS(for s: BrewStage) -> Double {
        if s.priority == .flow { return max(1.0, s.flow) }
        return min(3.8, max(0.8, (s.pressure - 1.5) * 0.42))
    }

    /// 整杯墙钟安全保险丝：普通曲线保持原口径；含纯液重段（duration == 0）时给足按液重出液的预算，绝不提前按名义秒数掐停。
    public static func recommendedWallTimeoutS(for profile: BrewProfile) -> TimeInterval {
        guard profile.requiresStageWeightStepper else {
            return HostedCurveTimeline.wallTimeoutSeconds(plannedWallDuration: profile.plannedWallDuration)
        }
        var budget = 0.0
        for (idx, s) in profile.stages.enumerated() {
            if s.duration > 0 {
                budget += Double(s.duration)
            } else if let w = s.effectiveStageWeightG {
                budget += min(90.0, max(35.0, w / Self.nominalFlowMlS(for: s) + 15.0))
            } else {
                budget += Self.noLimitFallbackDurationS
            }
            if idx < profile.stages.count - 1 { budget += Double(max(0, s.waitAfter)) }
        }
        return min(300.0, max(120.0, budget + 30.0))
    }

    private func targets(for s: BrewStage) -> (main: Double, limit: Double) {
        guard s.priority == primaryMode else { return (0, 0) }
        let main = primaryMode == .pressure ? max(0, s.pressureAt(elapsedS: pumpElapsedS)) : max(0, s.flow)
        let rawLim = primaryMode == .pressure ? max(0, s.flow) : max(0, s.pressure)
        let lim = rawLim >= DualCurveRouter.minimumLimitValue ? rawLim : 0
        return (main, lim)
    }

    private func pumpDecision(currentIndex: Int, yield: Double, advanced: Bool, prefixNote: String?) -> Decision {
        let s = stages[currentIndex]
        let t = targets(for: s)
        let baseNote: String
        if s.duration <= 0 {
            if let w = s.effectiveStageWeightG {
                baseNote = "第 \(currentIndex + 1)/\(stages.count) 段 · \(s.activeTargetText) · 纯液重 \(Self.f1(yield))/\(Self.f0(w))g（不限时，仅按液重跳段）"
            } else {
                baseNote = "第 \(currentIndex + 1)/\(stages.count) 段 · 目标 \(s.activeTargetText) · 未设液重，按 \(Int(Self.noLimitFallbackDurationS))s 安全上限推进"
            }
        } else if let w = s.effectiveStageWeightG {
            baseNote = "第 \(currentIndex + 1)/\(stages.count) 段 · \(s.activeTargetText) · 本段液重 \(Self.f1(yield))/\(Self.f0(w))g · \(Int(pumpElapsedS))/\(s.duration)s"
        } else {
            baseNote = "第 \(currentIndex + 1)/\(stages.count) 段 · 目标 \(s.activeTargetText) · \(Int(pumpElapsedS))/\(s.duration)s"
        }
        let note = prefixNote.map { "\($0) → \(baseNote)" } ?? baseNote
        return Decision(stageIndex: currentIndex, isSoak: false, mainTarget: t.main, limitTarget: t.limit,
                        pumpElapsedS: pumpElapsedS, stageYieldG: yield, shouldStopBrew: false, finished: false,
                        advancedThisTick: advanced, finishReason: "", statusNote: note)
    }

    public mutating func step(dt: TimeInterval,
                              netWeightG: Double,
                              scaleFresh: Bool,
                              netPumpedMl: Double,
                              finishKind: FinishKind,
                              finishValue: Double,
                              preDripG: Double,
                              wallElapsedS: TimeInterval,
                              weightAdvanceG: Double = 0.0) -> Decision {
        let d = min(max(dt.isFinite ? dt : 0.05, 0), 0.5)
        guard !stages.isEmpty else {
            finished = true
            finishReason = "曲线无有效分段，已停止"
            return Decision(stageIndex: 0, isSoak: true, mainTarget: 0, limitTarget: 0, pumpElapsedS: 0, stageYieldG: 0,
                            shouldStopBrew: true, finished: true, advancedThisTick: false,
                            finishReason: finishReason, statusNote: finishReason)
        }
        if finished {
            return Decision(stageIndex: stageIndex, isSoak: true, mainTarget: 0, limitTarget: 0,
                            pumpElapsedS: pumpElapsedS, stageYieldG: 0, shouldStopBrew: true, finished: true,
                            advancedThisTick: false, finishReason: finishReason, statusNote: finishReason)
        }

        if scaleFresh, netWeightG.isFinite {
            lastKnownNetWeightG = max(0, netWeightG)
        }
        let refNetW = lastKnownNetWeightG
        let currentYield = max(0, refNetW - stageStartNetWeightG)

        // 1. 全局结束目标与墙钟保险丝（优先级最高）
        if wallElapsedS >= 1.5 {
            if finishKind == .weight, finishValue > 0, scaleFresh {
                let goal = max(5.0, finishValue - max(0, preDripG))
                if netWeightG + weightAdvanceG >= goal {
                    finished = true
                    finishReason = String(format: "已达整杯目标液重 %.0fg（当前净液重 %.1fg），自动停萃", finishValue, netWeightG)
                }
            } else if finishKind == .volume, finishValue > 0, netPumpedMl >= finishValue {
                finished = true
                finishReason = String(format: "已达目标泵水量 %.0fmL，自动停萃", finishValue)
            }
            if !finished, wallElapsedS >= wallTimeoutS {
                finished = true
                finishReason = String(format: "达到萃取墙钟保护上限 %.0fs，自动停萃", wallTimeoutS)
            }
            if finished {
                return Decision(stageIndex: stageIndex, isSoak: true, mainTarget: 0, limitTarget: 0,
                                pumpElapsedS: pumpElapsedS, stageYieldG: currentYield, shouldStopBrew: true, finished: true,
                                advancedThisTick: false, finishReason: finishReason, statusNote: finishReason)
            }
        }

        // 2. 段后浸泡阶段：泵目标保持 0；浸泡结束时以最新秤重作为下一段液重基准（不计入浸泡滴漏）
        if soakRemainingS > 0 {
            soakRemainingS = max(0, soakRemainingS - d)
            if soakRemainingS > 0 {
                return Decision(stageIndex: stageIndex, isSoak: true, mainTarget: 0, limitTarget: 0,
                                pumpElapsedS: pumpElapsedS, stageYieldG: currentYield, shouldStopBrew: false, finished: false,
                                advancedThisTick: false, finishReason: "",
                                statusNote: "第 \(stageIndex + 1) 段后浸泡中（剩 \(Int(ceil(soakRemainingS)))s）· 秤读数 \(Self.f1(refNetW))g")
            }
            let nextIdx = min(stages.count - 1, stageIndex + 1)
            stageIndex = nextIdx
            pumpElapsedS = 0
            scaleLossElapsedS = 0
            stageStartNetWeightG = refNetW
            return pumpDecision(currentIndex: nextIdx, yield: 0, advanced: true,
                                prefixNote: "浸泡完成，进入第 \(nextIdx + 1) 段")
        }

        // 3. 正常出水阶段：
        //    - duration > 0：时间限制 + 本段液重限制先到先跳；
        //    - duration == 0：关闭时间上限，纯按本段液重目标跳段（timeReached 恒为 false）。
        pumpElapsedS += d
        scaleLossElapsedS = scaleFresh ? 0 : (scaleLossElapsedS + d)
        let s = stages[stageIndex]
        let wLim = s.effectiveStageWeightG
        let timeLimitEnabled = s.duration > 0
        let timeReached = timeLimitEnabled && pumpElapsedS >= Double(s.duration)
        let weightReached = scaleFresh && (wLim.map { (netWeightG - stageStartNetWeightG + weightAdvanceG) >= $0 } ?? false)
        let noLimitFallbackReached = (!timeLimitEnabled && wLim == nil && pumpElapsedS >= Self.noLimitFallbackDurationS)

        // 纯液重段安全保护：电子秤持续失联绝不按时间盲目跳段，满 15 秒直接自动安全停泵
        if !timeLimitEnabled, wLim != nil, !scaleFresh, scaleLossElapsedS >= Self.pureWeightScaleLossStopS {
            finished = true
            finishReason = String(format: "纯液重段（第 %d 段）电子秤失联超过 %.0f 秒，已自动安全停泵（不按时间盲目跳段）",
                                  stageIndex + 1, Self.pureWeightScaleLossStopS)
            return Decision(stageIndex: stageIndex, isSoak: true, mainTarget: 0, limitTarget: 0,
                            pumpElapsedS: pumpElapsedS, stageYieldG: currentYield, shouldStopBrew: true, finished: true,
                            advancedThisTick: false, finishReason: finishReason, statusNote: finishReason)
        }

        if weightReached || timeReached || noLimitFallbackReached {
            let causeText: String
            if weightReached, let w = wLim {
                causeText = String(format: "本段液重达 %.0fg（实出 %.1fg）", w, currentYield)
            } else if noLimitFallbackReached {
                causeText = "未设时间与液重限制，达 \(Int(Self.noLimitFallbackDurationS))s 安全上限"
            } else {
                causeText = "本段运行满 \(s.duration)s"
            }

            if stageIndex >= stages.count - 1 {
                finished = true
                finishReason = "末段（第 \(stageIndex + 1) 段）\(causeText)，本杯完成自动停泵"
                return Decision(stageIndex: stageIndex, isSoak: true, mainTarget: 0, limitTarget: 0,
                                pumpElapsedS: pumpElapsedS, stageYieldG: currentYield, shouldStopBrew: true, finished: true,
                                advancedThisTick: false, finishReason: finishReason, statusNote: finishReason)
            }

            scaleLossElapsedS = 0
            if s.waitAfter > 0 {
                soakRemainingS = TimeInterval(s.waitAfter)
                pumpElapsedS = 0
                return Decision(stageIndex: stageIndex, isSoak: true, mainTarget: 0, limitTarget: 0,
                                pumpElapsedS: 0, stageYieldG: currentYield, shouldStopBrew: false, finished: false,
                                advancedThisTick: true, finishReason: "",
                                statusNote: "第 \(stageIndex + 1) 段\(causeText)，先浸泡 \(s.waitAfter)s 再进下一段")
            }

            // 无浸泡：立即推进到下一段参数，且液重基准重置为当前净秤重
            stageIndex += 1
            pumpElapsedS = 0
            stageStartNetWeightG = refNetW
            return pumpDecision(currentIndex: stageIndex, yield: 0, advanced: true,
                                prefixNote: "第 \(stageIndex) 段\(causeText) → 立即进入下一段")
        }

        // 未达跳段条件：继续本段参数；若设了液重限制但秤当前不新鲜，在提示里明确告知按时间推进
        var noteOverride: String? = nil
        if !timeLimitEnabled, wLim != nil, !scaleFresh {
            noteOverride = String(format: "第 %d/%d 段 · 纯液重模式：电子秤数据未刷新，保持本段目标不按时间跳段（失联 %d/%.0fs，满 %.0fs 安全停泵）",
                                  stageIndex + 1, stages.count, Int(scaleLossElapsedS), Self.pureWeightScaleLossStopS, Self.pureWeightScaleLossStopS)
        } else if wLim != nil, !scaleFresh {
            noteOverride = "第 \(stageIndex + 1)/\(stages.count) 段 · 秤数据不新鲜，本段暂按时间推进 \(Int(pumpElapsedS))/\(s.duration)s（未按液重跳段）"
        }
        if let n = noteOverride {
            let t = targets(for: s)
            return Decision(stageIndex: stageIndex, isSoak: false, mainTarget: t.main, limitTarget: t.limit,
                            pumpElapsedS: pumpElapsedS, stageYieldG: currentYield, shouldStopBrew: false, finished: false,
                            advancedThisTick: false, finishReason: "", statusNote: n)
        }
        return pumpDecision(currentIndex: stageIndex, yield: currentYield, advanced: false, prefixNote: nil)
    }
}

// MARK: - 电子秤重量序列流速估算（OLS 滑动窗口斜率，g/s ≈ mL/s）

public struct ScaleWeightFlowEstimator: Sendable {
    public var windowSeconds: TimeInterval
    public private(set) var latestFlowMlS: Double = 0
    private var samples: [(t: TimeInterval, w: Double)] = []

    public init(windowSeconds: TimeInterval = 0.8) {
        self.windowSeconds = max(0.4, windowSeconds)
    }

    public mutating func reset() {
        samples.removeAll()
        latestFlowMlS = 0
    }

    public mutating func addSample(time t: TimeInterval, weightG w: Double) {
        guard t.isFinite, w.isFinite else { return }
        if let last = samples.last {
            guard t > last.t else { return }
            // 去皮、放杯/取杯等阶跃跳变：旧斜率作废，重新累计窗口，避免瞬时负数或尖峰
            if abs(w - last.w) > 6.0 {
                samples.removeAll()
                latestFlowMlS = 0
            }
        }
        samples.append((t: t, w: w))
        let cutoff = t - windowSeconds
        while samples.count > 2, let first = samples.first, first.t < cutoff {
            samples.removeFirst()
        }
        if samples.count > 40 { samples.removeFirst(samples.count - 40) }

        guard samples.count >= 3,
              let first = samples.first, let last = samples.last,
              last.t - first.t >= 0.25 else {
            latestFlowMlS = 0
            return
        }
        let n = Double(samples.count)
        let meanT = samples.reduce(0.0) { $0 + $1.t } / n
        let meanW = samples.reduce(0.0) { $0 + $1.w } / n
        var num = 0.0, den = 0.0
        for s in samples {
            let dt = s.t - meanT
            num += dt * (s.w - meanW)
            den += dt * dt
        }
        guard den > 1e-6 else { latestFlowMlS = 0; return }
        let slope = max(0.0, num / den)
        latestFlowMlS = min(15.0, (slope * 100).rounded() / 100.0)
    }
}

// MARK: - 流量参考来源决策（变流参考 / UI 流速 / 曲线流量）

public enum ScaleFlowReference {
    /// 计算当前对外展示与流量参考用的流速：
    /// - 直连秤已连接：新鲜时用秤自身上报流速（过小时用秤重差分兜底），不新鲜返回 0（绝不用机器泵流量冒充）；
    /// - 机身桥接秤存在：遥测新鲜时用桥接秤重量速率寄存器（1423）或秤重差分估算，不新鲜返回 0；
    /// - 完全没有任何电子秤信号：回退机器泵流量估算（避免无秤用户曲线流量恒 0），并通过 isScaleFlow=false 标识。
    public static func resolve(directConnected: Bool,
                               directFresh: Bool,
                               directScaleFlowMlS: Double,
                               bridgeScalePresent: Bool,
                               bridgeTelemetryFresh: Bool,
                               bridgeWeightRateG: Double,
                               weightDerivedFlowMlS: Double,
                               machinePumpFallbackFlowMlS: Double) -> (flowMlS: Double, isScaleFlow: Bool) {
        func clean(_ v: Double) -> Double { (v.isFinite && v > 0) ? min(15.0, v) : 0.0 }
        if directConnected {
            guard directFresh else { return (0.0, true) }
            let sf = clean(directScaleFlowMlS)
            let wf = clean(weightDerivedFlowMlS)
            return ((sf < 0.08 && wf > 0.35) ? wf : sf, true)
        }
        if bridgeScalePresent {
            guard bridgeTelemetryFresh else { return (0.0, true) }
            let rate = clean(bridgeWeightRateG)
            let wf = clean(weightDerivedFlowMlS)
            return (rate > 0.05 ? rate : wf, true)
        }
        return (clean(machinePumpFallbackFlowMlS), false)
    }
}

/// 机身桥接电子秤在线状态判定器（纯值类型，供单测覆盖所有边界）：
/// 目标只有一个——只要秤真的在称重/在线，对外流速、变流参考与曲线流量就始终用秤的出液流速；
/// 绝不因为去皮净重为 0、秤名推送迟到或寄存器单拍归零而中途偷偷回退成「机器泵流量」。
public struct BridgeScalePresenceTracker: Equatable {
    public private(set) var lastActivityAt: TimeInterval?
    public private(set) var lastWeightG: Double = 0
    public private(set) var hasLastWeightSample = false
    /// 活动锁存保持窗口（秒）：最后一次见到明确秤活动后，窗口内持续认定为有秤。
    public var latchHoldSeconds: TimeInterval

    public init(latchHoldSeconds: TimeInterval = 15.0) {
        self.latchHoldSeconds = latchHoldSeconds
    }

    public mutating func reset() {
        lastActivityAt = nil
        lastWeightG = 0
        hasLastWeightSample = false
    }

    /// 更新并返回当前是否认定桥接秤在线：
    /// 1. FF55 明确上报 connectedScaleName：在线；
    /// 2. 寄存器 1423 秤重量速率 weightRateG > 0.08：在线（机器泵流量不写这个秤专属寄存器）；
    /// 3. 新鲜遥测秤重 > 5.0g（秤上放着杯/咖啡液，绝非无秤时的 0.1g 零点残漂）：在线；
    /// 4. 相邻两次秤重变化 ≥ 0.3g（重量在动态增减，证明秤正在工作）：在线；
    /// 5. 以上任一活动发生过后的 latchHoldSeconds 内（即使刚去皮变 0g、或 1423 暂时为 0）：仍在线，保证变流中途不跳成泵流量。
    @discardableResult
    public mutating func update(connectedScaleName: String?,
                                telemetryFresh: Bool,
                                weightG: Double,
                                weightRateG: Double,
                                now: TimeInterval) -> Bool {
        let cleanName = (connectedScaleName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let namePresent = !cleanName.isEmpty

        if telemetryFresh {
            let rateActivity = weightRateG.isFinite && weightRateG > 0.08
            let weightActivity = weightG.isFinite && weightG > 5.0
            var dynamicActivity = false
            if hasLastWeightSample, weightG.isFinite {
                let delta = abs(weightG - lastWeightG)
                if delta >= 0.3 && (weightG > 0.05 || lastWeightG > 0.05) {
                    dynamicActivity = true
                }
            }
            if namePresent || rateActivity || weightActivity || dynamicActivity {
                lastActivityAt = now
            }
            lastWeightG = weightG
            hasLastWeightSample = true
        } else if namePresent {
            // 遥测短暂卡住但机身明确上报秤名：视为活动证据（流量侧仍会因 bridgeTelemetryFresh=false 返回 0，不用泵流量冒充）
            lastActivityAt = now
        }

        if namePresent { return true }
        if let t = lastActivityAt, now >= t, now - t <= latchHoldSeconds { return true }
        return false
    }
}

// MARK: - 萃取工作台运行态同步策略（纯函数，防止自由锁自锁与残压复活）

public enum BrewSessionSyncPolicy {
    public static let idleConfirmTicks = 2

    /// 机身是否处于真实萃取运行状态（残压不参与判定：停泵后管路残压高不是“还在萃取”）。
    public static func isBodyRunning(runStatus: MachineRunStatus, isHostCurveActive: Bool) -> Bool {
        if isHostCurveActive { return true }
        switch runStatus {
        case .profile, .manual, .freeVariable: return true
        case .idle, .unknown, .cleaning, .waterFlow: return false
        }
    }

    /// 工作台是否仍在萃取运行态。
    /// - App 主动发起的切维度/接管过渡（isTransitioning）保持连续运行，不闪回待机；
    /// - 机身回 idle 等非运行状态后，仅允许极短 1–2 拍防抖桥接，随后必须由 finishCup 收尾，绝不靠 freeSessionLocked 永久自锁。
    public static func isLiveRunning(stopping: Bool,
                                     userStopRequested: Bool,
                                     stopUnconfirmed: Bool,
                                     finished: Bool,
                                     isStarting: Bool,
                                     isTransitioning: Bool,
                                     isBodyRunning: Bool,
                                     bodyIdleTicks: Int,
                                     sawRunningOrLocked: Bool,
                                     startupElapsedS: Double?,
                                     startupGraceS: Double = 2.5) -> Bool {
        if stopping || userStopRequested || stopUnconfirmed || finished { return false }
        if isTransitioning || isBodyRunning { return true }
        if isStarting { return true }
        if sawRunningOrLocked && bodyIdleTicks < idleConfirmTicks { return true }
        if !sawRunningOrLocked, let el = startupElapsedS, el.isFinite, el >= 0, el < startupGraceS { return true }
        return false
    }
}

// MARK: - 纯液重（时间上限关闭）曲线辅助扩展

public extension BrewStage {
    /// 时间轴虚线预览与名义时长预算使用的段时长：
    /// - `duration > 0` 恒等于 `Double(duration)`；
    /// - `duration == 0`（纯液重模式）给出基于液重目标与估算流速的名义秒数（10–35s），**仅用于曲线预览绘制与校验估算，绝不参与实际跳段**。
    var timelineDurationS: Double {
        if duration > 0 { return Double(duration) }
        if let w = effectiveStageWeightG, w > 0 {
            let flow = StageWeightStepper.nominalFlowMlS(for: self)
            return min(35.0, max(10.0, w / flow))
        }
        return 25.0
    }
}

public extension BrewProfile {
    /// 是否必须走 App 阶段步进器（StageWeightStepper）执行：含任一段液重目标，或任一段 `duration == 0`（关闭时间上限）。
    /// 这些曲线绝不能下发给机身原生定时段表（0 秒段表在机身上无意义），必须 DATA-S 托管执行。
    var requiresStageWeightStepper: Bool {
        !usesRecordingCurve && isPourOverSeq != true && (hasStageWeightLimits || stages.contains { $0.duration <= 0 })
    }
}


// MARK: - 定重提前补偿（前馈流速延迟预估 + 手动微调，纯逻辑可单测）

public enum WeightTargetLead {
    /// 动态前馈补偿（覆盖停泵判定间隔 + Modbus 队列传输 + 泵停惯性滴漏总滞后，默认窗口 0.48s：3g/s 流速提前约 1.44g，使落杯误差收敛至约 1g 内）。
    public static func autoLeadG(flowGPerS: Double, baseLeadSeconds: Double = 0.48) -> Double {
        let f = flowGPerS.isFinite ? min(6.0, max(0.5, flowGPerS)) : 2.5
        let raw = f * max(0.0, baseLeadSeconds)
        return min(3.6, max(0.3, raw))
    }

    /// 总提前克数 = 自动动态前馈（开关可控）+ 手动额外提前量（正数更提前、负数延后，夹紧 -5...+10g）。
    public static func effectiveAdvanceG(flowGPerS: Double, autoEnabled: Bool, manualExtraG: Double, baseLeadSeconds: Double = 0.48) -> Double {
        let auto = autoEnabled ? autoLeadG(flowGPerS: flowGPerS, baseLeadSeconds: baseLeadSeconds) : 0.0
        let manual = manualExtraG.isFinite ? min(10.0, max(-5.0, manualExtraG)) : 0.0
        return auto + manual
    }

    public static func triggerThreshold(targetG: Double, preDripG: Double, advanceG: Double) -> Double {
        max(3.0, targetG - max(0, preDripG) - advanceG)
    }

    public static func isReached(netWeightG: Double, targetG: Double, preDripG: Double, advanceG: Double) -> Bool {
        guard netWeightG.isFinite, targetG > 0 else { return false }
        return netWeightG >= triggerThreshold(targetG: targetG, preDripG: preDripG, advanceG: advanceG)
    }
}
