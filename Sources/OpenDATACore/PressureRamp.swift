import Foundation

// MARK: - 曲线内压力斜坡（段内缓升 / 缓降）
// 开关挂在 BrewStage 上（pressureRampEnabled / pressureRampStartBar），默认关闭不影响任何原曲线。
// 终点直接用本段 pressure，渐变用时直接用本段运行秒数 duration（例如 5s 或 10s 从 1 bar 缓慢到 9 bar）。
// 双执行路径：
//  1) 机身原生曲线（LITA / DATA-S coil 150）：编译原生段表时把斜坡段拆成每秒微段（expandedNativeProfileStages），机身内部推进；
//  2) App 托管曲线（DATA-S hostLimited / StageWeightStepper）：HostedCurveTimeline / pressureAt 连续线性插值，1419 平滑输出。

public extension BrewStage {
    /// 斜坡是否生效：开关打开 + 压力主控 + 运行秒数 > 0
    var effectivePressureRampEnabled: Bool {
        (pressureRampEnabled ?? false) && priority == .pressure && duration > 0
    }

    /// 斜坡起始压力 bar（默认 1.0，截断 0–12，保留 0.1 精度）
    var effectivePressureRampStartBar: Double {
        let v = pressureRampStartBar ?? 1.0
        guard v.isFinite else { return 1.0 }
        return min(12.0, max(0.0, (v * 10.0).rounded() / 10.0))
    }

    /// 本段开始第 elapsedS 秒的目标压力：开启斜坡时线性插值，到点后保持终点压力；未开启时恒为本段 pressure。
    func pressureAt(elapsedS: Double) -> Double {
        guard effectivePressureRampEnabled else { return pressure }
        let dur = max(1.0, Double(duration))
        let safeElapsed = elapsedS.isFinite ? max(0, elapsedS) : 0
        let ratio = min(1.0, max(0.0, safeElapsed / dur))
        let v = effectivePressureRampStartBar + (pressure - effectivePressureRampStartBar) * ratio
        return (v * 10.0).rounded() / 10.0
    }

    /// 紧凑摘要，如 "1.0→9.0 bar · 5s"
    var pressureRampSummaryText: String {
        String(format: "%.1f→%.1f bar · %ds", effectivePressureRampStartBar, pressure, max(1, duration))
    }

    /// 方向文案（缓升 / 缓降 / 恒压）
    var pressureRampDirectionText: String {
        let a = effectivePressureRampStartBar
        let b = pressure
        if b > a + 0.01 { return "缓慢升压" }
        if b < a - 0.01 { return "缓慢降压" }
        return "恒压保持"
    }
}

/// 原生曲线段表展开：把开启压力斜坡的阶段按每秒微段（最多不超机身 12 段总预算）展开为普通定压小段。
/// 铁律：
/// - 非斜坡段原样保留（duration / waitAfter / pressure 全不动）；
/// - 每个斜坡段拆出的微段 duration 之和严格等于原 duration（整杯时长与浸泡时间不偏移）；
/// - 展开后总段数 ≤ max( profile.stages.count, maxSegments )，且不超过 12（原始曲线已通过 ≤12 段校验）；
/// - waitAfter 只挂在该斜坡段最后一个微段末尾；isLast 由编译器按展开后数组最后一位写入；
/// - 每个斜坡段的最后一个微段直接取终点压力 pressure（第 1 秒从起始压力起步，第 N 秒到达目标 bar 并衔接/保持），无论是否为曲线末段口径完全一致。
public func expandedNativeProfileStages(for profile: BrewProfile, maxSegments: Int = 12) -> [BrewStage] {
    let stages = profile.stages
    guard stages.contains(where: { $0.effectivePressureRampEnabled }) else { return stages }

    let rampIndices = stages.indices.filter { stages[$0].effectivePressureRampEnabled }
    let nonRampCount = stages.count - rampIndices.count
    // 槽位总预算：默认 12；若极端情况下原始段数已超过 maxSegments，至少保证每个原始段 1 个槽
    let budget = max(max(1, maxSegments), stages.count, nonRampCount + rampIndices.count)
    var counts = [Int](repeating: 1, count: stages.count)
    var remaining = budget - stages.count
    while remaining > 0 {
        // 分给「离每秒 1 段最细粒度缺口最大」的斜坡段
        var bestIdx: Int? = nil
        var bestGap = 0
        for idx in rampIndices {
            let n = max(1, stages[idx].duration)
            let gap = n - counts[idx]
            if gap > bestGap {
                bestGap = gap
                bestIdx = idx
            }
        }
        guard let target = bestIdx, bestGap > 0 else { break }
        counts[target] += 1
        remaining -= 1
    }

    var out: [BrewStage] = []
    for (idx, s) in stages.enumerated() {
        guard s.effectivePressureRampEnabled else {
            var copy = s
            copy.pressureRampEnabled = nil
            copy.pressureRampStartBar = nil
            out.append(copy)
            continue
        }
        let n = max(1, s.duration)
        let c = max(1, min(n, counts[idx]))
        for k in 0..<c {
            let startSec = Int(floor(Double(k) * Double(n) / Double(c)))
            let nextSec = (k == c - 1) ? n : Int(floor(Double(k + 1) * Double(n) / Double(c)))
            let segDur = max(1, nextSec - startSec)
            let bar = (k == c - 1) ? (s.pressure * 10.0).rounded() / 10.0 : s.pressureAt(elapsedS: Double(startSec))
            out.append(BrewStage(
                label: s.label,
                duration: segDur,
                priority: s.priority,
                pressure: bar,
                flow: s.flow,
                waitAfter: k == c - 1 ? s.waitAfter : 0,
                tempC: s.tempC,
                targetWaterMl: s.targetWaterMl,
                stageWeightG: s.stageWeightG,
                pressureRampEnabled: nil,
                pressureRampStartBar: nil
            ))
        }
    }
    return out
}
