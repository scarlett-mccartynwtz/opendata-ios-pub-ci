import Foundation

/// LITA（BA 双泵 / BR 单泵）与 DATA-S 的控制协议差异策略。
/// 证据交叉核对（LitaLite 2026-05-26 LITA-BA 实测、GeeFlow LITA 正式支持提交、Wendougee-Lita-Patch 实测、官方经销商 Intelligent Disc Control 说明）：
/// - 曲线与机身启停实测确认：Legacy 曲线写 2048 段表 + reg 87 = 2（流量变压）+ header[0]=1 + coil 150 按放启停；
/// - 机身手动变压硬件：LITA 冲煮头顶部触摸拨盘 Intelligent Disc Control 即 Agile Ring（reg 28，固件 >=212），无需 App 即可在萃取中滑动调压力（BA 亦可调流量）；
/// - 手动定压（M 档，v0.10.9 修正）：LITA 上 coil 154 是绕过 brew_state_machine 压力闭环的裸 actuator_on(2) 动作（与手动反冲洗共用，exact-extract 固件逆向确认），在部分固件/阀态下只亮 186 手动状态位「有响应」而不增压出水；App 内定压改用已验证出水的单段恒压 Legacy 曲线 + coil 150 启动/停止，并由 App 按机内 1405 计时到点主动停泵（恒压曲线末段跑完机身仅进 hold 不自停）。机身 reg 17/19 保留给机身实体 M 键预设，App 定压不改写；
/// - App 实时手滑（157/1419）：LitaLite 仅单独测过 157 与 1459 未走完整序列；GeeFlow 则正式声明 LITA BA 支持实时变压+变流、LITA BR 仅实时变压（同 15=4→1459→157→1419 序列）。故 LITA 滑轨开放但由 MachineManager 做 3 秒真机握手自测，失败自动安全复位；
/// - LITA 液重计数安全红线：LitaLite 与 LitaPatch 均实测萃取中 1412/1415 重量寄存器恒为 0，机身按 g 停机不可靠；1411（mL）累加正常。故 LITA 曲线统一用水量模式停机，液重目标折算安全等效水量 mL 兜底，有电子秤时由 App 按秤重提前停。
public enum LITAControlPolicy {
    public static let freehandUnsupportedMessage = "当前手滑通道暂不可用。LITA 可使用机身冲煮头顶部触摸拨环实时手动变压，或手动定压与分段变压曲线。"
    public static let freehandHandshakeFailedMessage = "LITA 实时手滑（157/1419）启动未确认，已自动安全复位并恢复原配置。"

    // MARK: - LITA 真机启动时序与判活策略（v0.10.4，交叉验证自 exact-extract / Crema / LitaLite 官方抓包）

    /// LITA 段表 time/await 秒×1000 后存进 STM32 16 位寄存器，65535ms 上限即单段最长 65 秒；超过会溢出回绕成更短时长。
    public static let litaMaxStageSeconds = 65

    /// DATA-S 原有点动脉冲保持时长（毫秒）：严格保持 100ms 不变。
    public static let dataCoilHoldMs = 100
    /// LITA 首次尝试脉冲保持时长（毫秒）：0ms 额外等待、ON echo 收到立即发 OFF（与 exact-extract 真机验证过的 pressCoil 一致，空中间隔约 20–35ms）。
    public static let litaFirstPulseHoldMs = 0
    /// LITA 受控二次尝试脉冲保持时长（毫秒）：35ms 额外等待（空中间隔约 40–50ms，对齐官方 App 抓包 ~50ms，避开 Crema 实测 >100ms 不稳定的区间）。
    public static let litaRetryPulseHoldMs = 35
    /// LITA 自由模式启动宽限（秒）：握手确认期间即允许写入实时目标 1419（参考 exact-extract SafetyPolicy.freeRunStartGrace）。
    public static let litaFreeStartGraceSeconds: Double = 4.0
    /// LITA 上传曲线后的 FC03 回读是否作为「不允许启动」的硬阻断：false（写帧 FC06/FC10 echo 已严格校验；exact-extract/Crema/GeeFlow 均不做回读相等硬门禁）。
    public static let litaBlocksOnReadbackMismatch = false

    /// 点动脉冲 ON 保持毫秒数（仅 LITA 分支使用；DATA-S 恒为 100ms）。
    public static func coilHoldMs(isLita: Bool, overrideMs: Int?) -> Int {
        if !isLita { return dataCoilHoldMs }
        if let overrideMs { return max(0, min(80, overrideMs)) }
        return litaFirstPulseHoldMs
    }

    /// 机内萃取计时器 1405（0.1s 单位）是否相对启动前基线走动（待机时 1405 冻结在上杯值，只有计时推进才证明机器会话在跑）。
    public static func shotClockAdvanced(elapsedNow: Double?, baseElapsed: Double?, minDelta: Double = 0.15) -> Bool {
        guard let now = elapsedNow, let base = baseElapsed, now.isFinite, base.isFinite else { return false }
        return now > base && (now - base) >= minDelta
    }

    /// LITA 自由手滑会话是否已活（0 bar 起步时压力/水量本就不涨，不能只靠水压；状态线圈位或 1405 走时或压力/水量任一成立即可）。
    public static func litaFreeRunConfirmed(
        status: MachineRunStatus,
        elapsedNow: Double?,
        baseElapsed: Double?,
        pressureBar: Double?,
        volumeMl: Double?,
        baseVolumeMl: Double?
    ) -> Bool {
        if status == .freeVariable || status == .profile || status == .manual { return true }
        if status != .cleaning && status != .waterFlow && status != .unknown {
            if shotClockAdvanced(elapsedNow: elapsedNow, baseElapsed: baseElapsed) { return true }
            if let v = volumeMl, let bv = baseVolumeMl, v - bv >= 3.0 { return true }
        }
        if let p = pressureBar, p >= 0.5 { return true }
        return false
    }

    /// LITA 原生曲线（Legacy + coil 150）启动是否已生效。
    public static func litaProfileRunConfirmed(
        status: MachineRunStatus,
        elapsedNow: Double?,
        baseElapsed: Double?,
        pressureBar: Double?,
        volumeMl: Double?,
        baseVolumeMl: Double?
    ) -> Bool {
        if status == .profile || status == .freeVariable || status == .manual { return true }
        if status != .cleaning && status != .waterFlow && status != .unknown {
            if shotClockAdvanced(elapsedNow: elapsedNow, baseElapsed: baseElapsed) { return true }
            if let v = volumeMl, let bv = baseVolumeMl, v - bv >= 3.0 { return true }
        }
        if let p = pressureBar, p >= 0.5 { return true }
        return false
    }

    /// 在需要补发一次启动脉冲前，先确认机器确实仍处待机（防误把正在运行的机器 toggle 成停止）。
    public static func litaMachineConfirmedStillIdle(
        status: MachineRunStatus,
        elapsedNow: Double?,
        baseElapsed: Double?,
        pressureBar: Double?,
        volumeMl: Double?,
        baseVolumeMl: Double?,
        errorCode: Int?
    ) -> Bool {
        guard status == .idle || status == .unknown else { return false }
        if let e = errorCode, e != 0 { return false }
        if shotClockAdvanced(elapsedNow: elapsedNow, baseElapsed: baseElapsed, minDelta: 0.15) { return false }
        if let p = pressureBar, p >= 0.4 { return false }
        if let v = volumeMl, let bv = baseVolumeMl, v - bv >= 2.0 { return false }
        return true
    }
    public static let seqAutoUnsupportedMessage = "LITA 不支持 DATA-S 的 App 实时变流会话手冲；可使用「手动壶冲 App 引导」或机身原生曲线。"

    /// 已验证可用于 App 托管限幅曲线与机器自动变流手冲的实时会话（LITA 仍保持关闭，避免未握手的 1419 外环驱动曲线）。
    public static func supportsLiveFreeSession(isLita: Bool, isMock: Bool = false) -> Bool {
        isMock || !isLita
    }

    /// 工作台自由手滑滑轨是否允许发起：LITA 开放（进入 MM 的 3 秒握手自测通道），DATA-S 原生支持。
    public static func supportsFreehandSlider(isLita: Bool) -> Bool {
        _ = isLita
        return true
    }

    /// 原生表头是否使用称重模式：LITA 统一 false（全部按水量 mL 表头下发）。
    public static let litaNativeUsesWeightHeader = false

    /// Legacy 变压段表的 reg 87 模式字：LITA 因 1412/1415 重量计数不更新，统一返回官方 HCI 验证过的 2（流量变压）；DATA-S 亦为 2。
    public static func stageRealMode(isWeight: Bool, isLita: Bool) -> Int {
        _ = isWeight
        _ = isLita
        return 2
    }

    /// LITA 液重目标在无原生重量计数时折算的安全等效水量上限（mL）：
    /// 浓缩液密度约 0.95–1.0 g/mL 并考虑出液膨胀与细粉吸水余量，取 g×1.12 向上取整，夹在 20–250 mL。
    /// 接了电子秤时 App 会在目标克重提前停泵，此 mL 只作为机身 1411 硬件停机保险丝。
    public static func equivalentVolumeMl(forWeightG weightG: Double) -> Double {
        guard weightG.isFinite, weightG > 0 else { return 60 }
        let raw = weightG * 1.12
        return min(250.0, max(20.0, Double(Int(raw.rounded(.up)))))
    }

    /// 原生 M 档寄存器编码：reg 17 = 时间秒×10（FC10），reg 19 = 压力 bar×10（FC10）。允许 1–60s、0.5–12 bar。
    public static func manualPresetRegisters(timeS: Double, pressureBar: Double) -> (timeRaw: Int, pressureRaw: Int)? {
        guard timeS.isFinite, pressureBar.isFinite, timeS >= 1, timeS <= 60, pressureBar >= 0.5, pressureBar <= 12 else {
            return nil
        }
        return (Int((timeS * 10).rounded()), Int((pressureBar * 10).rounded()))
    }

    /// LITA 手动定压：用单段压力优先曲线走已验证的 Legacy 槽位（2048）+ coil 150 开/停，不使用 LITA 上绕过压力闭环的 154 裸泵/反冲阀动作。
    /// 注意：恒压曲线末段 duration 走完后机身进入 hold 保持态并不自停（停机条件是水量目标 finishValue 或 450s 硬顶），
    /// 因此这里按秒数取整到 1–65s 保证段表时长准确，真正的「运行 timeS 秒后停机」由 App 侧 LITAManualTimerState 监督任务到点调 stopBrewing（coil 150）完成；
    /// finishValue 只是机身 1411 泵水累计量的硬件保险丝（40–250mL），必须 >0 否则机身水量为 0 目标会拦截 150 启动。
    public static func manualPressureProfile(timeS: Double, pressureBar: Double, brewTempC: Int) -> BrewProfile {
        let dur = min(litaMaxStageSeconds, max(1, Int(timeS.rounded())))
        let p = min(12.0, max(0.5, pressureBar))
        // 段表 duration 下限取 5 秒以通过 ProfileCompiler 全局「整杯计划总时长需 ≥5s」校验（不改全局曲线校验规则）；
        // LITA 恒压末段本来就不按 duration 自停，真实运行时长由 LITAManualTimerState 严格按用户选的 timeS（支持 1–4s）到点停泵。
        let stageDur = max(5, dur)
        // 机身 1411 泵水量硬件保险丝：短定时（≤4s）给 24mL 紧兜底（既不会提前切断正常萃取，又能在 App 失联时限制出水量），长定时夹紧到 250mL 上限。
        let vol = min(250.0, max(20.0, Double(Int((Double(max(dur, 4)) * 6.0).rounded(.up)))))
        let st = BrewStage(label: "手动定压", duration: stageDur, priority: .pressure, pressure: p, flow: 0, waitAfter: 0)
        var out = BrewProfile(name: String(format: "手动定压 %.1fbar", p), brewTempC: brewTempC,
                              finishKind: .volume, finishValue: vol, stages: [st])
        out.notes = "单段定压曲线（coil 150 启动，App 按机内计时到点经 coil 150 停泵）"
        return out
    }

    /// 将 128 点/手滑录制轨迹转为 LITA 已验证的 Legacy 原生多段曲线（不使用未在 LITA 官方序列出现的 GeeFlow bank 760/888/356 表地址）。
    /// 零压/低流浸泡桶合并进前一段 waitAfter；主控维度保持 rec.mode；约束在 Legacy validationErrors 边界内。
    public static func legacyStages(from rec: FreeCurveRecording) -> [BrewStage] {
        let pts = FreeCurveResampler.playbackPoints(rec)
        guard let lastPt = pts.last, pts.count >= 2 else {
            let fbP = max(0.8, min(12.0, rec.points.first?.pressure ?? 9.0))
            return [BrewStage(label: "轨迹", duration: 15, priority: .pressure, pressure: fbP, flow: 0, waitAfter: 0)]
        }
        let totalMs = max(500.0, Double(lastPt.tMs))
        let totalSec = min(180, max(5, Int((totalMs / 1000.0).rounded())))
        let buckets = min(10, max(1, totalSec))
        var rawStages: [(dur: Int, wait: Int, p: Double, f: Double, active: Bool)] = []
        for k in 0..<buckets {
            let t0 = Double(k) * Double(totalMs) / Double(buckets)
            let t1 = Double(k + 1) * Double(totalMs) / Double(buckets)
            let slice = pts.filter { Double($0.tMs) >= t0 && (k == buckets - 1 ? Double($0.tMs) <= t1 : Double($0.tMs) < t1) }
            let dur = max(1, Int(((t1 - t0) / 1000.0).rounded()))
            guard !slice.isEmpty else {
                if !rawStages.isEmpty { rawStages[rawStages.count - 1].wait += dur }
                continue
            }
            let avgP = slice.map { $0.pressure }.reduce(0, +) / Double(slice.count)
            let avgF = slice.map { $0.flow }.reduce(0, +) / Double(slice.count)
            let activeCount = slice.filter { rec.mode == .pressure ? $0.pressure >= 0.5 : $0.flow >= 0.3 }.count
            let isActive = Double(activeCount) / Double(slice.count) >= 0.2
            if isActive {
                rawStages.append((dur: dur, wait: 0, p: avgP, f: avgF, active: true))
            } else if !rawStages.isEmpty {
                rawStages[rawStages.count - 1].wait += dur
            }
        }
        var merged = rawStages.filter { $0.active || $0.dur > 0 }
        if merged.isEmpty || !merged.contains(where: { $0.active }) {
            let fbP = max(1.0, min(12.0, pts.map { $0.pressure }.max() ?? 9.0))
            return [BrewStage(label: "轨迹", duration: min(litaMaxStageSeconds, max(5, totalSec)), priority: .pressure, pressure: fbP, flow: 0, waitAfter: 0)]
        }
        // 去掉非活动尾部段（避免无意义空泵时段超上限）
        while let lastItem = merged.last, !lastItem.active, merged.count > 1 { merged.removeLast() }
        var out: [BrewStage] = []
        var wallUsed = 0
        for item in merged where item.active {
            let remaining = 180 - wallUsed
            guard remaining > 0, out.count < 12 else { break }
            let d = max(1, min(min(litaMaxStageSeconds, item.dur), remaining))
            let w = min(item.wait, min(litaMaxStageSeconds, max(0, remaining - d)))
            let st: BrewStage
            if rec.mode == .flow {
                st = BrewStage(label: "轨迹\(out.count + 1)", duration: d, priority: .flow, pressure: 0, flow: min(10.0, max(0.5, item.f)), waitAfter: w)
            } else {
                st = BrewStage(label: "轨迹\(out.count + 1)", duration: d, priority: .pressure, pressure: min(12.0, max(0.8, item.p)), flow: 0, waitAfter: w)
            }
            out.append(st)
            wallUsed += d + w
        }
        if out.isEmpty {
            out = [BrewStage(label: "轨迹", duration: 15, priority: .pressure, pressure: 9.0, flow: 0, waitAfter: 0)]
        }
        if out.reduce(0, { $0 + $1.duration + $1.waitAfter }) < 5 {
            out[0].duration = max(out[0].duration, 5 - out.dropFirst().reduce(0) { $0 + $1.duration + $1.waitAfter } - out[0].waitAfter)
        }
        return out
    }
}

/// LITA 手动定压计时监督动作（纯枚举，便于单测与状态机分支）。
public enum LITAManualTimerAction: Equatable {
    /// 继续观察。
    case keepWaiting
    /// 到达设定秒数，调用方应主动调 stopBrewing（走 150 停泵并做停机确认）。
    case stopForTimeElapsed
    /// 宽限期后仍无压力、无 1405 走时、无泵水增量的「假运行不出水」，调用方应主动停泵并提醒用户。
    case stopForNoWater
    /// 机身出现报警码（固件报警状态下泵不出水或异常），调用方应停泵并提醒。
    case stopForFault(Int)
    /// 机身已自行回到非萃取运行态（idle / cleaning / waterFlow），调用方只做收尾，绝不发送任何 toggle 脉冲。
    case endedByMachine
}

/// LITA 手动定压（coil 150 单段恒压曲线）的计时停机与「有状态位但不出水」监督器（纯逻辑，跨平台可单测）。
/// 设计依据（exact-extract ShotBackstop / STM32 brew_state_machine 逆向）：
/// 1) 恒压曲线最后一段 duration 到期后机身进入 hold，直到水量/液重目标或 450s 才停 —— 所以按秒 M 档必须 App 主动到点停泵；
/// 2) 状态线圈位（如 182/186）可能亮着但泵未建立压力 —— 用「压力 ≥0.4bar 或 1405 走时推进或 1411 水量增量 ≥1.5mL」作为真实泵活证据；
/// 3) 1405 在新杯开始时会清零重计（如上杯残留 41.7s 跌到 0.2s）—— 检测回落自动重置计时起点；
/// 4) 墙钟到点兜底保证即便 1405 在部分固件冻结不走，也不会超过用户设定秒数无限运行。
public struct LITAManualTimerState {
    public private(set) var originRawElapsed: Double? = nil
    public private(set) var machineElapsedS: Double = 0
    public private(set) var sawClockProgress = false
    public private(set) var peakPressureBar: Double = 0
    public private(set) var maxVolumeDeltaMl: Double = 0

    public init() {}

    public mutating func tick(
        status: MachineRunStatus,
        elapsedNow: Double?,
        pressureBar: Double?,
        volumeMl: Double?,
        baseVolumeMl: Double?,
        errorCode: Int?,
        wallElapsedS: Double,
        targetSeconds: Double,
        noWaterGraceSeconds: Double = 4.0
    ) -> LITAManualTimerAction {
        if let err = errorCode, err != 0 {
            return .stopForFault(err)
        }

        if let e = elapsedNow, e.isFinite {
            if let orig = originRawElapsed {
                if e < orig - 0.5 {
                    // 机内计时器归零重开：重置起点与累计运行秒数
                    originRawElapsed = e
                    machineElapsedS = 0
                } else {
                    let delta = max(0, e - orig)
                    if delta >= 0.15 { sawClockProgress = true }
                    machineElapsedS = max(machineElapsedS, delta)
                }
            } else {
                originRawElapsed = e
            }
        }

        if let p = pressureBar, p.isFinite {
            peakPressureBar = max(peakPressureBar, p)
        }
        if let v = volumeMl, let bv = baseVolumeMl, v.isFinite, bv.isFinite {
            maxVolumeDeltaMl = max(maxVolumeDeltaMl, v - bv)
        }

        if status == .idle || status == .cleaning || status == .waterFlow {
            return .endedByMachine
        }

        let pumpMoving = peakPressureBar >= 0.4 || sawClockProgress || maxVolumeDeltaMl >= 1.5
        if !pumpMoving && wallElapsedS >= noWaterGraceSeconds {
            return .stopForNoWater
        }

        let target = max(1.0, targetSeconds)
        if sawClockProgress && machineElapsedS >= target - 0.05 {
            return .stopForTimeElapsed
        }
        if wallElapsedS >= target {
            return .stopForTimeElapsed
        }
        return .keepWaiting
    }
}

/// LITA 停止线圈选择器（纯逻辑，便于单测）：任何线圈脉冲仅在调用方已实时确认运行状态的前提下发出。
public enum LITAStopSelector {
    /// 首发停止线圈：手动 M 档状态(.manual)优先 154；自由模式状态(.freeVariable)或已确认自由手滑会话优先 157；其余优先 150 曲线。
    public static func primaryStopCoil(status: MachineRunStatus, lastChannel: Int, freeLive: Bool) -> Int {
        switch status {
        case .manual:
            return WDG.coilManualToggle
        case .freeVariable:
            return WDG.coilFreeVarToggle
        default:
            if freeLive && lastChannel == WDG.coilFreeVarToggle {
                return WDG.coilFreeVarToggle
            }
            return WDG.coilProfileToggle
        }
    }

    /// 补发停止线圈（仅在实时确认机器仍处于运行状态时调用）：若机器当前报 .profile 且首发不是 150，改用 150 对曲线状态收尾；否则按当前状态对应线圈。
    public static func followUpStopCoil(firstCoil: Int, afterStatus: MachineRunStatus) -> Int {
        switch afterStatus {
        case .profile:
            return WDG.coilProfileToggle
        case .manual:
            return WDG.coilManualToggle
        case .freeVariable:
            return WDG.coilFreeVarToggle
        default:
            return firstCoil
        }
    }
}

