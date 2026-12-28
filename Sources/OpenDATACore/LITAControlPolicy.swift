import Foundation

/// LITA（BA 双泵 / BR 单泵）与 DATA-S 的控制协议差异策略。
/// 依据 LitaLite 2026-05-26 在 LITA-BA 上的真机实测（PROTOCOL.md）与 Crema（Swift CoreBluetooth）验证：
/// - 实测有效：Legacy 曲线写 2048 段表 + reg 87 real_mode（0 流量恒压 / 1 称重恒压 / 2 流量变压 / 3 称重变压 / 4 自由变压）+ coil 150 按放开泵、再次按放 150 停泵；
/// - 实测无物理效果：coil 157（DATA-S 自由变流会话线圈）、reg 1459（维度锁）；reg 15 属 0–36 配置区旧模式选择器（正常为 0），不可当作自由会话准备位污染；
/// - LITA 原生自由变压（craft.mode==3 / real_mode==4）走 760/888/1016/1500 等 64 字半区表 + reg 79/358/362/366 控制字，激活用 reg 87 + coil 150（不需要 DATA-S 的 158 提交脉冲）。
public enum LITAControlPolicy {
    public static let freehandUnsupportedMessage = "LITA 固件未开放 DATA-S 的实时手滑通道（157/1419 在 LITA 实测无效）。请使用分段变压曲线、128 点原生轨迹曲线，或 LITA 机身拨杆实时变压。"
    public static let seqAutoUnsupportedMessage = "LITA 不支持 DATA-S 的 App 实时变流会话手冲；可使用「手动壶冲 App 引导」或机身原生曲线。"

    public static func supportsLiveFreeSession(isLita: Bool, isMock: Bool = false) -> Bool {
        isMock || !isLita
    }

    /// Legacy 变压段表的 reg 87 模式字：LITA 严格区分流量目标(2)与液重目标(3)；DATA-S 保持 GeeFlow 实测的 2 不变。
    public static func stageRealMode(isWeight: Bool, isLita: Bool) -> Int {
        isLita ? (isWeight ? 3 : 2) : 2
    }

    /// LITA 手动定压：用单段压力优先曲线走已验证的 Legacy 槽位 + coil 150 开/停，不使用 LITA 上语义为「触发已存配方/raw valve」的 154 线圈。
    public static func manualPressureProfile(timeS: Double, pressureBar: Double, brewTempC: Int) -> BrewProfile {
        let dur = min(120, max(3, Int(timeS.rounded())))
        let p = min(12.0, max(0.5, pressureBar))
        let vol = min(250.0, max(40.0, Double(Int((Double(dur) * 5.0).rounded(.up)))))
        let st = BrewStage(label: "手动定压", duration: dur, priority: .pressure, pressure: p, flow: 0, waitAfter: 0)
        var out = BrewProfile(name: String(format: "手动定压 %.1fbar", p), brewTempC: brewTempC,
                              finishKind: .volume, finishValue: vol, stages: [st])
        out.notes = "单段定压曲线（机身原生执行，coil 150 停止）"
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
            return [BrewStage(label: "轨迹", duration: min(120, max(5, totalSec)), priority: .pressure, pressure: fbP, flow: 0, waitAfter: 0)]
        }
        // 去掉非活动尾部段（避免无意义空泵时段超上限）
        while let lastItem = merged.last, !lastItem.active, merged.count > 1 { merged.removeLast() }
        var out: [BrewStage] = []
        var wallUsed = 0
        for item in merged where item.active {
            let remaining = 180 - wallUsed
            guard remaining > 0, out.count < 12 else { break }
            let d = max(1, min(min(120, item.dur), remaining))
            let w = min(item.wait, min(120, max(0, remaining - d)))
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
