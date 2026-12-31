import Foundation

/// 桥接重量寄存器（1412 / 1415）来源解析（与 Android BridgeWeightResolver 行为一致）
public final class BridgeWeightResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var chosen: Int = 0 // 0 未定, 12 -> 1412, 15 -> 1415
    private var zeroSinceS: Double? = nil

    public init() {}

    public func resetSelection() {
        lock.lock(); defer { lock.unlock() }
        chosen = 0
        zeroSinceS = nil
    }

    public func resolve(modeRaw: String, w1412: Double, w1415: Double, nowS: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        switch modeRaw {
        case "reg1412":
            chosen = 12; zeroSinceS = nil; return w1412
        case "reg1415":
            chosen = 15; zeroSinceS = nil; return w1415
        default:
            break
        }
        if chosen != 12 && chosen != 15 {
            chosen = (abs(w1412) <= 0.05 && abs(w1415) > 0.05) ? 15 : 12
            zeroSinceS = nil
        } else if chosen == 12 {
            if abs(w1412) <= 0.05 && abs(w1415) > 1.0 {
                let z = zeroSinceS ?? nowS
                if zeroSinceS == nil { zeroSinceS = nowS }
                if nowS - z >= 5.0 { chosen = 15; zeroSinceS = nil }
            } else { zeroSinceS = nil }
        } else {
            if abs(w1415) <= 0.05 && abs(w1412) > 1.0 {
                let z = zeroSinceS ?? nowS
                if zeroSinceS == nil { zeroSinceS = nowS }
                if nowS - z >= 5.0 { chosen = 12; zeroSinceS = nil }
            } else { zeroSinceS = nil }
        }
        return chosen == 15 ? w1415 : w1412
    }
}

/// 抗外部去皮的净液重积分器（锚点差值 + 基线平移，与 Android AutoStopWeightIntegrator 行为完全一致）
public final class AutoStopWeightIntegrator: @unchecked Sendable {
    private let lock = NSLock()
    private var baseRawG: Double = 0
    private var baseAccumG: Double = 0
    private var lastRawG: Double? = nil
    private var lastSampleAtS: Double? = nil
    private var nonPumpSinceS: Double? = nil
    private var pendingJumpRawG: Double? = nil

    public init() {}

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        baseRawG = 0; baseAccumG = 0; lastRawG = nil; lastSampleAtS = nil
        nonPumpSinceS = nil; pendingJumpRawG = nil
    }

    public func currentNetG() -> Double {
        lock.lock(); defer { lock.unlock() }
        return max(0, baseAccumG + ((lastRawG ?? baseRawG) - baseRawG))
    }

    private func computeNetUnlocked() -> Double {
        max(0, baseAccumG + ((lastRawG ?? baseRawG) - baseRawG))
    }

    public func update(nowS: Double, inPumpState: Bool, hasFreshScale: Bool, rawScaleG: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        if !inPumpState {
            let start: Double
            if let s = nonPumpSinceS {
                start = s
            } else {
                nonPumpSinceS = nowS
                start = nowS
            }
            if nowS - start >= 2.0 {
                let rawKeep = (hasFreshScale && rawScaleG.isFinite) ? rawScaleG : (lastRawG ?? baseRawG)
                baseRawG = rawKeep; baseAccumG = 0; lastRawG = rawKeep
                lastSampleAtS = nowS; pendingJumpRawG = nil
                return 0
            }
            return computeNetUnlocked()
        }

        nonPumpSinceS = nil
        if !hasFreshScale || !rawScaleG.isFinite { return computeNetUnlocked() }
        guard let last = lastRawG else {
            baseRawG = rawScaleG; baseAccumG = 0; lastRawG = rawScaleG
            lastSampleAtS = nowS; pendingJumpRawG = nil
            return 0
        }

        let prevAt = lastSampleAtS ?? nowS
        let dt = max(0.05, min(10.0, nowS - prevAt))
        let netAtLast = max(0, baseAccumG + (last - baseRawG))

        if dt >= 3.0 {
            baseAccumG = netAtLast; baseRawG = rawScaleG; lastRawG = rawScaleG
            lastSampleAtS = nowS; pendingJumpRawG = nil
            return netAtLast
        }

        let delta = rawScaleG - last
        let maxDeltaG = max(4.0, dt * 12.0)

        if delta >= -2.5 && delta <= maxDeltaG {
            pendingJumpRawG = nil
            lastRawG = rawScaleG
            lastSampleAtS = nowS
            return max(0, baseAccumG + (rawScaleG - baseRawG))
        }

        if delta < -2.5 {
            baseAccumG = netAtLast
            baseRawG = rawScaleG
            lastRawG = rawScaleG
            lastSampleAtS = nowS
            pendingJumpRawG = nil
            return max(0, baseAccumG)
        }

        if let pending = pendingJumpRawG, abs(rawScaleG - pending) <= maxDeltaG {
            baseAccumG = netAtLast
            baseRawG = rawScaleG
            lastRawG = rawScaleG
            lastSampleAtS = nowS
            pendingJumpRawG = nil
            return netAtLast
        }
        pendingJumpRawG = rawScaleG
        lastSampleAtS = nowS
        return netAtLast
    }
}
