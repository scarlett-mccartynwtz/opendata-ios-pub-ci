import Foundation

public struct FreehandSample: Codable, Equatable, Sendable {
    public let t: Double
    public let pressure: Double
    public let flow: Double

    public init(t: Double, pressure: Double, flow: Double) {
        self.t = t
        self.pressure = pressure
        self.flow = flow
    }
}

/// 将自由变压/变流手控轨迹压缩为整数秒的自定义曲线段，消除抖动并合并相近相邻段。
public enum FreehandRecordingCompressor {
    public static func compress(samples: [FreehandSample], mode: StagePriority, brewTempC: Int, name: String) -> BrewProfile? {
        guard samples.count >= 6 else { return nil }
        let sorted = samples.sorted { $0.t < $1.t }
        // 裁掉开头未建立压力/流量的纯待机前摇
        var startIndex = 0
        while startIndex < sorted.count - 6 {
            let s = sorted[startIndex]
            let value = mode == .pressure ? s.pressure : s.flow
            if value < 0.4 {
                startIndex += 1
            } else {
                break
            }
        }
        let trimmed = Array(sorted[startIndex...])
        guard trimmed.count >= 6 else { return nil }
        let t0 = trimmed[0].t
        let tEnd = trimmed[trimmed.count - 1].t
        let duration = min(180.0, max(6.0, tEnd - t0))
        let binCount = min(8, max(2, Int((duration / 5.5).rounded())))

        struct Bin { var sec: Int; var value: Double }
        var bins: [Bin] = []
        for i in 0..<binCount {
            let start = t0 + duration * Double(i) / Double(binCount)
            let end = t0 + duration * Double(i + 1) / Double(binCount)
            let slice = trimmed.filter { $0.t >= start && ($0.t < end || i == binCount - 1) }
            let values = slice.map { mode == .pressure ? $0.pressure : $0.flow }.sorted()
            let median = values.isEmpty ? (mode == .pressure ? 6.0 : 3.0) : values[values.count / 2]
            let clamped = min(12.0, max(0.5, (median * 10).rounded() / 10))
            let sec = max(1, Int((end - start).rounded()))
            bins.append(Bin(sec: sec, value: clamped))
        }

        // 合并与相邻段差值 < 0.4 的区间，减少无意义的抖动碎段
        var merged: [Bin] = []
        for b in bins {
            if var last = merged.last, abs(last.value - b.value) < 0.4 {
                last.value = (last.value * Double(last.sec) + b.value * Double(b.sec)) / Double(last.sec + b.sec)
                last.value = (last.value * 10).rounded() / 10
                last.sec += b.sec
                merged[merged.count - 1] = last
            } else {
                merged.append(b)
            }
        }

        let stages: [BrewStage] = merged.enumerated().map { idx, b in
            BrewStage(label: "手控第\(idx + 1)段", duration: max(1, b.sec), priority: mode,
                      pressure: mode == .pressure ? b.value : 0,
                      flow: mode == .flow ? b.value : 0)
        }
        // 目标水量按平均有效流量估算，保证下发后完整复现整段轨迹而不是中途按默认 36g 提前结束
        let avgFlow = trimmed.map { max(0, $0.flow) }.reduce(0, +) / Double(trimmed.count)
        let effectiveFlow = avgFlow > 0.5 ? avgFlow : 2.5
        let targetMl = min(400.0, max(30.0, (effectiveFlow * Double(stages.reduce(0) { $0 + $1.duration }) * 0.9).rounded()))

        return BrewProfile(name: name, notes: "由自由手控实时轨迹录制并智能分段生成", brewTempC: brewTempC,
                           finishKind: .volume, finishValue: targetMl, stages: stages, isAI: false)
    }
}


/// 按 GeeFlow FreeHandRecording.playbackPoints 规则把任意采样重采样为 500ms 网格点（供 128 点表编码）
public enum FreeCurveResampler {
    public static let intervalMs = 500

    public static func playbackPoints(_ recording: FreeCurveRecording) -> [FreeCurvePoint] {
        let sorted = recording.points.sorted { $0.tMs < $1.tMs }
        guard !sorted.isEmpty else { return [] }
        let baseT = sorted[0].tMs
        let norm = sorted.map { p -> FreeCurvePoint in
            FreeCurvePoint(tMs: max(0, p.tMs - baseT), pressure: max(0, min(12, p.pressure)),
                           flow: max(0, min(12, p.flow)), volumeMl: max(0, p.volumeMl), weightG: max(0, p.weightG))
        }
        let lastTms = max(0, norm[norm.count - 1].tMs)
        let rawCount = Int((Double(lastTms) / Double(intervalMs)).rounded()) + 1
        let count = max(1, min(WDG.fvMaxPoints, rawCount))
        let last = norm[norm.count - 1]
        var out: [FreeCurvePoint] = []
        out.reserveCapacity(count)
        for index in 0..<count {
            if index == count - 1 {
                out.append(last)
                continue
            }
            let grid = index * intervalMs
            var best = norm[0]
            var bestDist = abs(best.tMs - grid)
            for p in norm {
                let d = abs(p.tMs - grid)
                if d < bestDist { best = p; bestDist = d }
            }
            out.append(best)
        }
        return out
    }
}


/// 将手控录制的原始轨迹生成「无损 128 点曲线 + 阶梯摘要」的 BrewProfile
public enum FreeCurveLosslessBuilder {
    public static func build(recording: FreeCurveRecording, brewTempC: Int, name: String,
                             finishKind: FinishKind = .volume, finishValue: Double? = nil) -> BrewProfile? {
        guard recording.points.count >= 4 else { return nil }
        let grid = FreeCurveResampler.playbackPoints(recording)
        guard !grid.isEmpty else { return nil }
        let lastT = Double(grid[grid.count - 1].tMs) / 1000.0

        // 分段阶梯摘要（仅用于列表/卡片展示，真实下发走 recording 连续表）
        let binCount = min(8, max(2, Int((lastT / 5.5).rounded())))
        var stages: [BrewStage] = []
        for i in 0..<binCount {
            let tStart = lastT * Double(i) / Double(binCount)
            let tEnd = lastT * Double(i + 1) / Double(binCount)
            let slice = grid.filter { p in
                let t = Double(p.tMs) / 1000.0
                return t >= tStart && (t < tEnd || i == binCount - 1)
            }
            guard !slice.isEmpty else { continue }
            let n = Double(slice.count)
            let avgP = slice.map { $0.pressure }.reduce(0, +) / n
            let avgF = slice.map { $0.flow }.reduce(0, +) / n
            let sec = max(1, Int((tEnd - tStart).rounded()))
            let val = recording.mode == .pressure ? avgP : avgF
            let roundedVal = min(12.0, max(0.0, (val * 10).rounded() / 10))
            stages.append(BrewStage(label: "轨迹\(stages.count + 1)", duration: sec, priority: recording.mode,
                                    pressure: recording.mode == .pressure ? roundedVal : 0,
                                    flow: recording.mode == .flow ? roundedVal : 0))
        }
        if stages.isEmpty {
            stages = [BrewStage(label: "自由轨迹", duration: max(1, Int(lastT.rounded())), priority: recording.mode,
                                pressure: recording.mode == .pressure ? (grid[0].pressure * 10).rounded() / 10 : 0,
                                flow: recording.mode == .flow ? (grid[0].flow * 10).rounded() / 10 : 0)]
        }

        // 平均流速估算默认水量结束目标（避免手滑保存后按默认 36g 提前断流）
        let avgFlow = grid.map { max(0, $0.flow) }.reduce(0, +) / Double(grid.count)
        let fallbackMl = min(300.0, max(30.0, (max(1.5, avgFlow) * max(6.0, lastT) * 0.85).rounded()))
        let fv = finishValue ?? (finishKind == .volume ? fallbackMl : 36.0)
        let cleanFinish: Double = finishKind == .volume ? min(250.0, max(20.0, fv)) : min(200.0, max(5.0, fv))

        var out = BrewProfile(name: name, notes: "无损手滑轨迹（原生 \(grid.count) 点连续曲线表，机身平滑插值复刻）",
                              brewTempC: min(105, max(75, brewTempC)), finishKind: finishKind, finishValue: cleanFinish,
                              autoLink: false, stages: stages, isAI: false, recording: recording)
        out.recording = recording
        return out
    }
}
