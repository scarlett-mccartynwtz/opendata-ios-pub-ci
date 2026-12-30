import Foundation

/// 1:1 对齐上游 OpenHOYI CurveDisplaySmoother：只用于实时画线渲染，绝不修改持久化样本或数字读数。
public final class OneEuroFilter {
    private let minCutoff: Double
    private let beta: Double
    private let dCutoff: Double
    private var prevRaw: Double? = nil
    private var prevFiltered: Double? = nil
    private var prevDerivative: Double = 0.0
    private var prevTimestamp: Double? = nil

    public init(minCutoff: Double, beta: Double, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * cutoff)
        return 1.0 / (1.0 + tau / max(dt, 1e-4))
    }

    public func filter(value: Double, timestampS: Double) -> Double {
        guard value.isFinite, timestampS.isFinite else { return value }
        guard let lastT = prevTimestamp, let lastX = prevFiltered, let lastRaw = prevRaw else {
            prevRaw = value; prevFiltered = value; prevTimestamp = timestampS
            return value
        }
        let dt = min(1.0, max(0.005, timestampS - lastT))
        let dx = (value - lastRaw) / dt
        let aD = Self.alpha(cutoff: dCutoff, dt: dt)
        let filteredDx = aD * dx + (1 - aD) * prevDerivative
        let cutoff = minCutoff + beta * abs(filteredDx)
        let a = Self.alpha(cutoff: cutoff, dt: dt)
        let x = a * value + (1 - a) * lastX
        prevRaw = value
        prevFiltered = x
        prevDerivative = filteredDx
        prevTimestamp = timestampS
        return x
    }
}

public enum CurveDisplaySmoother {
    /// 压力 1€ 自适应平滑：快速上升段不滞后，平稳段抑制压力传感器抖动。
    public static func smoothLivePressure(_ values: [Double], timestamps: [Double]) -> [Double] {
        let f = OneEuroFilter(minCutoff: 0.85, beta: 1.15, dCutoff: 1.0)
        return values.enumerated().map { i, v in
            f.filter(value: v, timestampS: i < timestamps.count ? timestamps[i] : Double(i) * 0.2)
        }
    }

    /// 流量平滑：先桥接内部极短掉落（如 BLE 丢包/零漂尖刺），再做 1€ 平滑。
    public static func smoothLiveFlow(_ values: [Double], timestamps: [Double], bridge: Bool = true) -> [Double] {
        let src = bridge ? bridgeBriefDrops(values) : values
        let f = OneEuroFilter(minCutoff: 0.38, beta: 0.9, dCutoff: 1.0)
        return src.enumerated().map { i, v in
            f.filter(value: v, timestampS: i < timestamps.count ? timestamps[i] : Double(i) * 0.2)
        }
    }

    /// 仅桥接「两端都有流量」的内嵌短掉落；序列末尾的真停泵 0 绝不延长。
    public static func bridgeBriefDrops(_ values: [Double], maxGapSamples: Int = 7) -> [Double] {
        var out = values
        let n = values.count
        guard n >= 3 else { return out }
        var i = 1
        while i < n - 1 {
            if values[i] <= 0.1 && values[i - 1] > 0.1 {
                var j = i
                while j < n && values[j] <= 0.1 { j += 1 }
                let gapLen = j - i
                if j < n - 1, values[j] > 0.1, gapLen <= maxGapSamples {
                    let left = values[i - 1]
                    let right = values[j]
                    for k in 0..<gapLen {
                        let t = Double(k + 1) / Double(gapLen + 1)
                        out[i + k] = left + (right - left) * t
                    }
                }
                i = j
            } else {
                i += 1
            }
        }
        return out
    }

    /// 静态曲线零相位高斯对称核平滑：峰位不移动，不修改持久化数据，首末点保持原值。
    public static func smoothStatic(_ values: [Double], sigmaSamples: Double = 1.5) -> [Double] {
        let n = values.count
        guard n >= 5, sigmaSamples > 0 else { return values }
        let radius = max(1, Int(ceil(sigmaSamples * 3.0)))
        var weights: [Double] = []
        for k in -radius...radius {
            weights.append(exp(-0.5 * Double(k * k) / (sigmaSamples * sigmaSamples)))
        }
        let wSum = weights.reduce(0, +)
        var out = values
        for i in 1..<(n - 1) {
            var acc = 0.0
            var idx = 0
            for k in -radius...radius {
                let j = max(0, min(n - 1, i + k))
                acc += values[j] * weights[idx]
                idx += 1
            }
            let smoothed = acc / wSum
            var lo = values[i]
            var hi = values[i]
            for k in -2...2 {
                let v = values[max(0, min(n - 1, i + k))]
                lo = min(lo, v)
                hi = max(hi, v)
            }
            out[i] = min(hi, max(lo, smoothed))
        }
        return out
    }

    /// 分桶保留 min/max 极值点抽稀（供历史超长手滑记录绘图，不改变原样本）。
    public static func decimateKeepPeaks(_ values: [Double], maxPoints: Int = 360) -> [Double] {
        guard values.count > maxPoints, maxPoints >= 6 else { return values }
        let buckets = max(1, (maxPoints - 2) / 2)
        let step = Double(values.count) / Double(buckets)
        var out: [Double] = [values[0]]
        for b in 0..<buckets {
            let start = Int(Double(b) * step)
            let end = min(values.count, Int(Double(b + 1) * step))
            guard start < end else { continue }
            let slice = values[start..<end]
            guard let mn = slice.min(), let mx = slice.max() else { continue }
            out.append(mn)
            if mx != mn { out.append(mx) }
        }
        out.append(values[values.count - 1])
        return out
    }
}
