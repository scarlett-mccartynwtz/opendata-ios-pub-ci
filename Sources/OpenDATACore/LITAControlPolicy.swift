import Foundation

/// LITA（BA 双泵 / BR 单泵）与 DATA-S 的控制协议差异策略。
/// 证据交叉核对（LitaLite 2026-05-26 LITA-BA 实测、GeeFlow LITA 正式支持提交、Wendougee-Lita-Patch 实测、官方经销商 Intelligent Disc Control 说明）：
/// - 曲线与机身启停实测确认：Legacy 曲线写 2048 段表 + reg 87 = 2（流量变压）+ header[0]=1 + coil 150 按放启停；
/// - 机身手动变压硬件：LITA 冲煮头顶部触摸拨盘 Intelligent Disc Control 即 Agile Ring（reg 28，固件 >=212），无需 App 即可在萃取中滑动调压力（BA 亦可调流量）；
/// - 手动定压（M 档）：App 内定压用单段压力优先 Legacy 曲线（写 2048 槽段表 bar×10 显式闭环压力目标）+ coil 150 启停（GeeFlow startProfileBrewing 对 LITA 配方统一用 150；避开旧版 154 原生无曲线泵在用户机上「有响应不出水」的阀态/预设问题），并由 App 按机内 1405 计时到点主动停泵（恒压曲线末段跑完机身仅进 hold 不自停）。机身 reg 17/19 保留给机身实体 M 键预设，App 定压不改写；
/// - App 实时手滑（157/1419）：LitaLite 仅单独测过 157 与 1459 未走完整序列；GeeFlow 则正式声明 LITA BA 支持实时变压+变流、LITA BR 仅实时变压（同 15=4→1459→157→1419 序列）。故 LITA 滑轨开放但由 MachineManager 做 3 秒真机握手自测，失败自动安全复位；
/// - LITA 液重计数安全红线：LitaLite 与 LitaPatch 均实测萃取中 1412/1415 重量寄存器恒为 0，机身按 g 停机不可靠；1411（mL）累加正常。故 LITA 曲线统一用水量模式停机，液重目标折算安全等效水量 mL 兜底，有电子秤时由 App 按秤重提前停。
public enum LITAControlPolicy {
    public static let freehandUnsupportedMessage = "当前手滑通道暂不可用。LITA 可使用机身冲煮头顶部触摸拨环实时手动变压，或手动定压与分段变压曲线。"
    public static let freehandHandshakeFailedMessage = "LITA 实时手滑（157/1419）机身未出水，已自动安全复位。"

    // MARK: - LITA 真机启动时序与判活策略（v0.10.4，交叉验证自 exact-extract / Crema / LitaLite 官方抓包）

    /// LITA 段表 time/await 秒×1000 后存进 STM32 16 位寄存器，65535ms 上限即单段最长 65 秒；超过会溢出回绕成更短时长。
    public static let litaMaxStageSeconds = 65

    /// DATA-S 原有点动脉冲保持时长（毫秒）：严格保持 100ms 不变。
    public static let dataCoilHoldMs = 100
    /// LITA 首次尝试「收到 FC05 ON 回执后」的额外保持毫秒数：0ms = exact-extract pressCoil / v0.10.6 真机验证机制。
    /// ON 等机身 FC05 echo → 立即发 OFF 再等 echo，STM32 端空中高电平约 30–55ms（正落官方 HCI 抓包 43–54ms 短按窗口）。
    /// 真机教训（13 mini / fw22419）：ON echo 后额外 sleep 50/85/115ms 叠加 BLE 往返，会把高电平拉到 80–175ms 的长按/点动区间，
    /// 导致机身一按泵微动、OFF 一到立刻停泵（1405 只走 0.2s 冻结、1465=0、压峰 0、线圈全灭）。
    public static let litaFirstPulseHoldMs = 0
    /// LITA 受控二次尝试（仅在首轮严格确认机身仍完全待机后）：ON 回执后再保持 15ms（空中高电平约 45–65ms，仍在短按窗内）。
    public static let litaRetryPulseHoldMs = 15
    /// LITA 第三次兜底（仅在前两次均严格核实机身仍完全待机后）：ON 回执后保持 30ms（空中高电平约 60–80ms，绝不跨入 100ms+ 长按点动区）。
    public static let litaThirdPulseHoldMs = 30
    // 停止专用参数（对齐 EE SafetyPolicy 实测：停泵后 0.5s 内钟冻、1.4s 内状态清零，1.5s 内禁止再按 toggle 防重开泵）
    public static let litaStopFirstHoldMs = 30
    public static let litaStopRetryHoldMs = 45
    public static let litaStopLandingMs: UInt64 = 1_250_000_000
    public static let litaStopMinPulseGapMs: Double = 1.5
    public static let litaStopObsIntervalNs: UInt64 = 360_000_000
    /// LITA 自由模式启动宽限（秒）：握手确认期间即允许写入实时目标 1419（参考 exact-extract SafetyPolicy.freeRunStartGrace）。
    public static let litaFreeStartGraceSeconds: Double = 4.0
    /// 手动定压机内泵水量（1411 mL）保险丝区间：机身 mL 只作硬件超时兜底，App 按秒停泵为主。
    /// 过小（如 4s 仅 24mL）会在升压前或杯后残余水量未清零时被机身误判达标秒杀（实测 1405 仅 0.1→0.2s 即停、线圈全灭）；110...240mL 既让开正常升压，又限制极端失控水量。
    public static let litaManualPressureMinFuseMl = 110
    public static let litaManualPressureMaxFuseMl = 240

    public static func manualPressureVolumeFuseMl(timeS: Double, doseG: Double = 18) -> Int {
        let t = timeS.isFinite ? timeS : 15
        let d = doseG.isFinite ? doseG : 18
        let raw = max(Double(litaManualPressureMinFuseMl), d * 5.5 + 40.0, t * 5.0)
        return min(litaManualPressureMaxFuseMl, max(litaManualPressureMinFuseMl, Int(raw.rounded())))
    }

    /// LITA 状态线圈读取顺序：mode 2 分段读（182+7 与 193+8 独立 8 线圈块）恒排第一。
    /// 固件 22419 实测单帧 182+24 跨块读第二字节 B=00 看不到 coil 193（自由会话状态位），官方与 Exact Extract 均固定分段读 193 起始的 8 位块。
    public static func litaStatusReadModeOrder(preferred: Int) -> [Int] {
        let p = (0...2).contains(preferred) ? preferred : 2
        let raw = [2, p, 1, 0]
        var out: [Int] = []
        for m in raw where !out.contains(m) { out.append(m) }
        return out
    }

    /// reg 15 仅允许恢复为普通曲线模式字（0...3）；任何 >=4（自由模式请求残留）一律回到 0，绝不把 4 写回机身。
    public static func safeRestoredReg15(_ snapshot: Int?) -> Int {
        guard let s = snapshot, s >= 0, s < 4 else { return 0 }
        return s
    }
    /// LITA 上传曲线后的 FC03 回读是否作为「不允许启动」的硬阻断：false（写帧 FC06/FC10 echo 已严格校验；exact-extract/Crema/GeeFlow 均不做回读相等硬门禁）。
    public static let litaBlocksOnReadbackMismatch = false

    /// 点动脉冲 ON 保持毫秒数（仅 LITA 分支使用；DATA-S 恒为 100ms）。
    public static func coilHoldMs(isLita: Bool, overrideMs: Int?) -> Int {
        if !isLita { return dataCoilHoldMs }
        if let overrideMs { return max(0, min(130, overrideMs)) }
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

    /// 基于「相邻两次采样读到的 1405 原始分秒整数」判活——彻底免疫「上杯计时冻结残值 baseElapsed 大于本杯清零重计初值」的误判。
    /// 固件实测：1405 在杯间冻结保持上杯终值（如 0.9s 或 14.8s），新萃取启动时才清零从 0.1 重计。
    /// 旧比较 nowElapsed > baseElapsed + 0.15 在 base 残留较大时前十几秒永远为 false，会把刚启动的机身误判未启动并回滚停泵！
    public static func litaClockAdvancing(prevRaw: Int?, nowRaw: Int) -> Bool {
        guard let prev = prevRaw else { return false }
        return nowRaw > prev
    }

    /// LITA 轻量探针版启动确认（曲线 150 与手滑 157 共用底层物理判据，expectedFree 控制接受的运行线圈）：
    /// 1) 状态线圈已报运行态；2) 相邻两次探针之间 1405 原始值递增（≥1 个分秒，即时钟确实在走，不受上杯残值影响）；
    /// 3) 压力 ≥0.5 bar 或水量相对本次启动前基准增加 ≥3 mL（后两项保留原物理出液证据，排除 cleaning/waterFlow）。
    public static func litaProbeMotionConfirmed(
        status: MachineRunStatus,
        prevClockRaw: Int?,
        nowClockRaw: Int,
        pressureBar: Double,
        nowVolumeMl: Double,
        baseVolumeMl: Double?,
        expectedFree: Bool
    ) -> Bool {
        if expectedFree {
            if status == .freeVariable || status == .profile || status == .manual { return true }
        } else {
            if status == .profile || status == .freeVariable || status == .manual { return true }
        }
        if status != .cleaning && status != .waterFlow {
            if litaClockAdvancing(prevRaw: prevClockRaw, nowRaw: nowClockRaw) { return true }
            if let bv = baseVolumeMl, nowVolumeMl.isFinite, nowVolumeMl - bv >= 3.0 { return true }
        }
        if pressureBar.isFinite, pressureBar >= 0.5 { return true }
        return false
    }

    /// 补试下一档脉冲前「此刻确已静止」判定：比较相邻两次探针采样之间（约 200ms）计时是否冻结、水量是否不涨，而非跟开杯前残值比。
    /// 即使上一发让机身跑了 0.2s 后自停（1405 冻结在新的残值上），只要此刻已停稳即可允许换脉冲宽度补试。
    public static func litaProbeConfirmedIdle(
        status: MachineRunStatus,
        prevClockRaw: Int?,
        nowClockRaw: Int,
        prevVolumeMl: Double?,
        nowVolumeMl: Double,
        pressureBar: Double,
        errorCode: Int
    ) -> Bool {
        guard status == .idle || status == .unknown else { return false }
        guard errorCode == 0 else { return false }
        guard let prev = prevClockRaw, nowClockRaw == prev else { return false }
        if let pv = prevVolumeMl, abs(nowVolumeMl - pv) >= 2.0 { return false }
        guard pressureBar.isFinite, pressureBar <= BrewSafetyPolicy.residualPressureHardLimitBar else { return false }
        return true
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
        // v0.10.15：待机热膨胀/冲煮头保压残压 0.4–4.0 bar 属常见正常状态（与 BrewSafetyPolicy 残压硬上限一致），
        // 不应卡死 35/70ms 补试梯度；仅残压超 4.0 bar 硬上限或读数非有限时阻断。计时/水量推进判据保持原样。
        if let p = pressureBar {
            if !p.isFinite || p > BrewSafetyPolicy.residualPressureHardLimitBar { return false }
        }
        if let v = volumeMl, let bv = baseVolumeMl, (!v.isFinite || !bv.isFinite || v - bv >= 2.0) { return false }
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

    /// LITA 液重曲线写入 1411 泵水量保险丝的 mL 值。
    /// 物理事实：1411 是泵端推水体积（PROTOCOL.md：体积累加 & 流量按 1411 差分），粉饼会吸走约 2.0–2.2 g/g 干咖啡粉的水。
    /// 旧公式 g×1.12（36g 只给 41mL 泵水）会让机身在粉饼吸完水后只出约 10–18g 液就提前切泵（严重萃不足）！
    public static func curveWeightFuseMl(forWeightG weightG: Double, scaleAssisted: Bool, doseG: Double = 20.0) -> Double {
        guard weightG.isFinite, weightG > 0 else { return scaleAssisted ? 110 : 80 }
        let d = doseG.isFinite && doseG > 0 ? min(40.0, max(12.0, doseG)) : 20.0
        let raw = scaleAssisted
            ? (weightG + 2.2 * d) * 1.15
            : (weightG + 2.0 * d)
        let lo = scaleAssisted ? 45.0 : 40.0
        return min(250.0, max(lo, Double(Int(raw.rounded(.up)))))
    }

    /// LITA 状态读取候选顺序：GeeFlow 官方控制器对 DATA-S 与 LITA 统一用 readCoils(182, 24) 单帧（含 coil 193 自由位 byte1 0x08）。
    public static func statusReadModeOrder(preferred: Int) -> [Int] {
        let p = (0...2).contains(preferred) ? preferred : 0
        var out = [p]
        for m in [0, 1, 2] where !out.contains(m) { out.append(m) }
        return out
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
    /// finishValue 只是机身 1411 泵水累计量的硬件保险丝（110–240mL），必须 >0 否则机身水量为 0 目标会拦截 150 启动，过小又会在升压前自停。
    public static func manualPressureProfile(timeS: Double, pressureBar: Double, brewTempC: Int) -> BrewProfile {
        let dur = min(litaMaxStageSeconds, max(1, Int(timeS.rounded())))
        let p = min(12.0, max(0.5, pressureBar))
        // 段表 duration 下限取 5 秒以通过 ProfileCompiler 全局「整杯计划总时长需 ≥5s」校验（不改全局曲线校验规则）；
        // LITA 恒压末段本来就不按 duration 自停，真实运行时长由 LITAManualTimerState 严格按用户选的 timeS（支持 1–4s）到点停泵。
        let stageDur = max(5, dur)
        // 机身 1411 泵水量硬件保险丝：下限 110mL（避免 24mL 在升压/预浸期被机身误判达标而 0.1s 自停），上限 240mL；真实按秒停机仍由 LITAManualTimerState 监督执行。
        let vol = Double(manualPressureVolumeFuseMl(timeS: Double(dur)))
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

    /// 泵/阀是否仍在物理推水（严禁把 1405 程序计时器走字单独当泵活铁证：拨杆暂停/预浸浸泡期 1405 仍走但水路已关）。
    public static func isPumpPhysicallyPushing(volumeDeltaMl: Double?, pressureBar: Double) -> Bool {
        let p = pressureBar.isFinite ? pressureBar : 0
        guard let v = volumeDeltaMl, v.isFinite else { return p >= 6.0 }
        return v >= 1.5 || (p >= 3.0 && v >= 0.5)
    }
    /// 首发停止线圈（安全红线：App 内曲线/定压/手滑统一从 150/157 启动，停止只使用 150 与 157，绝不混点 154/跨通道补 toggle；
    /// 优先停「启动时的本通道」防止状态位延迟误切通道）。
    public static func primaryStopCoil(status: MachineRunStatus, lastChannel: Int, freeLive: Bool) -> Int {
        if freeLive && lastChannel == WDG.coilFreeVarToggle {
            return WDG.coilFreeVarToggle
        }
        if status == .freeVariable && lastChannel != WDG.coilProfileToggle {
            return WDG.coilFreeVarToggle
        }
        return WDG.coilProfileToggle
    }

    /// 首发停止线圈裁决（EE runningActionCoils 原则：只有按当前正在跑的运行对应的线圈才是停止）：
    /// - 状态为 .freeVariable 或本 App 自由会话标记 freeLive 仍活：一律 157（自由会话绝不能用 150 停）。
    /// - 实时直读自由运行线圈 193 为亮且非本 App 活跃 150 曲线会话：157。
    /// - 上次泵通道为 157 且 193 未明确熄灭：157（自由模式状态位稀疏常报 .profile 或漏读 193，保守按 157 停）。
    /// - 其余（明确 150 曲线会话 / 手动定压 150 曲线）：150。
    public static func resolveInitialStopCoil(status: MachineRunStatus, lastChannel: Int, freeLive: Bool, freeRunCoilOn: Bool?) -> Int {
        if status == .freeVariable { return WDG.coilFreeVarToggle }
        if freeLive { return WDG.coilFreeVarToggle }
        if freeRunCoilOn == true && !(status == .profile && lastChannel == WDG.coilProfileToggle) {
            return WDG.coilFreeVarToggle
        }
        if lastChannel == WDG.coilFreeVarToggle && freeRunCoilOn != false {
            return WDG.coilFreeVarToggle
        }
        return WDG.coilProfileToggle
    }

    /// 补停前复查通道：若复查发现 193 仍亮或自由会话标记仍活，说明首发 150 没停到自由泵，补停改走 157；否则严格同通道补停。
    public static func resolveRetryStopCoil(firstCoil: Int, freeRunCoilOn: Bool?, freeLive: Bool) -> Int {
        if freeRunCoilOn == true || freeLive { return WDG.coilFreeVarToggle }
        return firstCoil == WDG.coilFreeVarToggle ? WDG.coilFreeVarToggle : WDG.coilProfileToggle
    }

    /// 补发停止线圈：坚持同通道补停，绝不跨通道乱补——
    /// 首发 157 后补发永远是 157（旧实现首发 157 后若状态还报 .profile 就补发 150，会把已停的自由会话重新启动成曲线！）；
    /// 首发 150 后补发也保持 150（仅当状态明确进入自由会话时才用 157，绝不跨到其它通道）。
    public static func followUpStopCoil(firstCoil: Int, afterStatus: MachineRunStatus) -> Int {
        if firstCoil == WDG.coilFreeVarToggle {
            return WDG.coilFreeVarToggle
        }
        if afterStatus == .freeVariable {
            return WDG.coilFreeVarToggle
        }
        return WDG.coilProfileToggle
    }
}

/// LITA 自由会话疑似自停看门狗：严格基于两次「独立读取的新鲜遥测」比较 1405 计时与 1411 水量，并要求墙钟跨度。
/// 杜绝旧实现只读线圈不读遥测、拿陈旧缓存 1405 跟它比导致误清 litaFreeSessionLive（滑杆随后静默失效、泵继续跑）。
public struct LITAIdleWatchdog: Equatable, Sendable {
    public private(set) var lastSampleWallS: Double? = nil
    public private(set) var baselineClockS: Double = 0
    public private(set) var baselineVolumeMl: Double = 0
    public private(set) var idleStreak: Int = 0

    public init() {}

    public mutating func reset() {
        lastSampleWallS = nil
        baselineClockS = 0
        baselineVolumeMl = 0
        idleStreak = 0
    }

    /// 返回 true 表示确认机身真自停（1405 不走且 1411 不涨，连续 3 次间隔 ≥0.45s 的有效采样，累计跨度 ≥0.9s）。
    /// 任意一次采样看到 1405 推进 ≥0.1s 或 1411 增长 ≥1mL，立即判定泵仍在抽并重新计数。
    public mutating func observe(nowWallS: Double, shotClockS: Double, volumeMl: Double) -> Bool {
        guard let prevWall = lastSampleWallS else {
            lastSampleWallS = nowWallS
            baselineClockS = shotClockS
            baselineVolumeMl = volumeMl
            idleStreak = 1
            return false
        }
        let dt = nowWallS - prevWall
        if dt < 0.45 {
            // 距上次基准太近（如 150ms 内连读状态），不重复累计也不移动基准
            return false
        }
        let clockMoved = (shotClockS - baselineClockS) >= 0.1
        let volumeMoved = (volumeMl - baselineVolumeMl) >= 1.0
        if clockMoved || volumeMoved {
            baselineClockS = shotClockS
            baselineVolumeMl = volumeMl
            lastSampleWallS = nowWallS
            idleStreak = 1
            return false
        }
        idleStreak += 1
        lastSampleWallS = nowWallS
        return idleStreak >= 3
    }
}

/// LITA 停止前/后的泵活探测动作（避免「只凭线圈状态位延迟就补发 toggle 把刚停的泵重开」与「线圈漏报但泵还在转却不补停」两类故障）。
public enum LITAStopProbeAction: Equatable, Sendable {
    case confirmedStopped
    case needPulseSameChannel
    case needMoreObservation
}

public enum LITAStopProbe {
    /// 联合 1405 计时增量、1411 泵水量增量与线圈状态判断下一步停止动作。
    /// 泵还在转的铁证：1405 推进 ≥0.1s 或 1411 增长 ≥1mL（哪怕线圈漏报成 .idle 也算在转！）。
    public static func evaluate(status: MachineRunStatus, clockDelta: Double?, volumeDelta: Double?) -> LITAStopProbeAction {
        let clockMoving = (clockDelta ?? 0) >= 0.1
        let volumeMoving = (volumeDelta ?? 0) >= 1.0
        if clockMoving || volumeMoving {
            return .needPulseSameChannel
        }
        if clockDelta != nil || volumeDelta != nil {
            if status != .profile && status != .manual && status != .freeVariable {
                return .confirmedStopped
            }
            return .needMoreObservation
        }
        return (status == .profile || status == .manual || status == .freeVariable) ? .needPulseSameChannel : .confirmedStopped
    }
}
// ============================================================================
// v0.12.11：预热门控双向温度带 + LITA 曲线 150 启动持续确认状态机（与 Android 1.4.11 逐字对齐）
// ============================================================================

public enum BrewPreheatAction: String, Equatable, Sendable {
    case ready          // 温度已在预热带内，允许下发启动
    case waitLow        // 水温低于预热带下限，继续升温等待
    case observeHigh    // 水温明显高于目标（如 94°C 跑 90°C），最多观察 12s 自然回落，到点强制放行靠出水换热降温
}

public enum BrewPreheatGate: Sendable {
    /// 低温有效容差：不超过 1.5°C（不小于 0.5°C），避免默认容差 2.5°C 时 92°C 被秒放行进入 94°C 曲线导致锅炉加热惯性空烧冲温。
    public static func lowTolerance(toleranceC: Double) -> Double {
        let t = toleranceC.isFinite ? max(0.5, toleranceC) : 1.5
        return min(t, 1.5)
    }

    /// 高温直放带宽：在此带宽内（含比目标略高）直接放行，靠出水冷流换热回落，不空转等降温。
    public static func highBand(toleranceC: Double) -> Double {
        let t = toleranceC.isFinite ? max(0.5, toleranceC) : 2.5
        return max(2.0, t)
    }

    /// 超出高温带宽时的最长回落观察窗口（秒）：绝不无限干等降温导致「一直转圈圈」，到点强制放行开泵让冷水把温度带下来。
    public static let highObserveMaxSec: Double = 12.0

    public static func evaluate(currentC: Double, targetC: Double, toleranceC: Double, highObserveElapsedS: Double) -> BrewPreheatAction {
        guard currentC.isFinite else { return .waitLow }
        if currentC > Double(targetC) + highBand(toleranceC: toleranceC) {
            return highObserveElapsedS >= highObserveMaxSec ? .ready : .observeHigh
        }
        if currentC >= Double(targetC) - lowTolerance(toleranceC: toleranceC) {
            return .ready
        }
        return .waitLow
    }
}

public enum LITACurveStartVerdict: String, Equatable, Sendable {
    case confirmed      // 已确认真实建压/出水或持续运行，返回启动成功
    case keepProbing    // 证据不足，继续本轮探针轮询
    case retryNextPulse // 识别到本轮点动脉冲「微走后自停」（计时冻结、线圈熄灭），提前结束本轮进入下一档安全补试
}

/// LITA 曲线 150 启动专属确认器（只用于 triggerUploadedProfileStart 曲线启动循环，不影响手滑 157 的 litaProbeMotionConfirmed）：
/// - 硬物理出水证据（压力 ≥0.5bar 或泵水量较基准 +3mL）立即确认，正常启动零感知延迟；
/// - 纯运行线圈/时钟证据必须连续保持 ≥0.85s 才确认，杜绝单次「线圈亮一下 / 1405 走 0.1s（1 tick）」的假启动确认；
/// - 见过运行迹象后运行线圈熄灭（idle）且 1405 冻结 ≥0.4s，立即返回 retryNextPulse，外层无需空等 3.2s 即可进入 15/30ms 受控补试。
public struct LITACurveStartConfirmer: Sendable {
    private var lastClockRaw: Int? = nil
    private var lastClockChangeAt: Double? = nil
    private var clockTicksSeen: Int = 0
    private var continuousActiveSince: Double? = nil
    private var sawMotionEvidence: Bool = false

    public init() {}

    public mutating func evaluate(
        status: MachineRunStatus,
        nowClockRaw: Int,
        pressureBar: Double,
        nowVolumeMl: Double,
        baseVolumeMl: Double?,
        now: Double
    ) -> LITACurveStartVerdict {
        if pressureBar.isFinite, pressureBar >= 0.5 { return .confirmed }
        let nonWaterModes = (status != .cleaning && status != .waterFlow)
        if nonWaterModes, let bv = baseVolumeMl, nowVolumeMl.isFinite, nowVolumeMl - bv >= 3.0 {
            return .confirmed
        }

        if let prev = lastClockRaw {
            if nowClockRaw > prev {
                clockTicksSeen += 1
                lastClockChangeAt = now
                sawMotionEvidence = true
            } else if nowClockRaw < prev - 2 {
                lastClockChangeAt = now
            }
        } else {
            lastClockChangeAt = now
        }
        lastClockRaw = nowClockRaw

        let runCoil = (status == .profile || status == .freeVariable || status == .manual)
        if runCoil { sawMotionEvidence = true }

        let clockFreshlyMoving = clockTicksSeen >= 2 && (lastClockChangeAt.map { now - $0 <= 0.5 } ?? false)
        let activeNow = nonWaterModes && (runCoil || (status != .unknown && clockFreshlyMoving))

        if activeNow {
            if continuousActiveSince == nil { continuousActiveSince = now }
            if let since = continuousActiveSince, now - since >= 0.85 {
                if runCoil || clockTicksSeen >= 5 { return .confirmed }
            }
            return .keepProbing
        }

        continuousActiveSince = nil

        if sawMotionEvidence, status == .idle,
           let lc = lastClockChangeAt, now - lc >= 0.4 {
            return .retryNextPulse
        }
        return .keepProbing
    }
}
