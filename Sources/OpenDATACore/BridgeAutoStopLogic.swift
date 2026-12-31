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
    private var lastCommitAtS: Double? = nil

    public init() {}

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        baseRawG = 0; baseAccumG = 0; lastRawG = nil; lastSampleAtS = nil
        nonPumpSinceS = nil; pendingJumpRawG = nil; lastCommitAtS = nil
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
            // 非泵态短窗口（<8s，覆盖开萃确认窗、手滑切维度停泵重启 2~4s 间隙）绝不清零、绝不吞已萃液重：
            // 保持 baseAccumG + (raw - baseRawG) 不变量：首次或每拍把当前净重结算进 baseAccumG 并将 baseRawG 同步到当前读数，
            // 既不把首次进入时的皮重（如空杯 20g）误算成液重，也不在切维度间隙丢液重。
            if nowS - start < 8.0 {
                if hasFreshScale && rawScaleG.isFinite {
                    if let last = lastRawG {
                        let oldNet = baseAccumG + (last - baseRawG)
                        let delta = rawScaleG - last
                        // 非泵态不出液：放杯/挪动秤造成的 >12g 跃升不计入净液重（防停泵间隙放 150g 新杯虚增），余滴小增量如实累计
                        baseAccumG = max(0.0, delta > 12.0 ? oldNet : oldNet + delta)
                    } else {
                        baseAccumG = 0.0
                    }
                    baseRawG = rawScaleG
                    lastRawG = rawScaleG
                }
                lastSampleAtS = nowS; pendingJumpRawG = nil; lastCommitAtS = nowS
                return computeNetUnlocked()
            }
            let rawKeep = (hasFreshScale && rawScaleG.isFinite) ? rawScaleG : (lastRawG ?? baseRawG)
            baseRawG = rawKeep; baseAccumG = 0; lastRawG = rawKeep
            lastSampleAtS = nowS; pendingJumpRawG = nil; lastCommitAtS = nowS
            return 0
        }

        nonPumpSinceS = nil
        if !hasFreshScale || !rawScaleG.isFinite { return computeNetUnlocked() }
        guard let last = lastRawG else {
            baseRawG = rawScaleG; baseAccumG = 0; lastRawG = rawScaleG
            lastSampleAtS = nowS; pendingJumpRawG = nil; lastCommitAtS = nowS
            return 0
        }

        let prevAt = lastSampleAtS ?? nowS
        let dt = max(0.05, min(10.0, nowS - prevAt))
        let netAtLast = max(0, baseAccumG + (last - baseRawG))

        if dt >= 3.0 {
            // 长断拍恢复区分「真实出液」与「外部放重物」：断拍期增量在浓缩物理流速上限（5.5g/s，下限 8g 裕量）内如实计入；
            // 只有一次性暴涨（如放 150g 杯子/壶）才并入基线吸收，杜绝总线短暂繁忙 3 秒就吞掉十几克真实液重。
            let jump = rawScaleG - last
            let physicalMax = max(8.0, dt * 5.5)
            if jump >= -2.5 && jump <= physicalMax {
                pendingJumpRawG = nil; lastRawG = rawScaleG
                lastSampleAtS = nowS; lastCommitAtS = nowS
                return max(0, baseAccumG + (rawScaleG - baseRawG))
            }
            baseAccumG = netAtLast; baseRawG = rawScaleG; lastRawG = rawScaleG
            lastSampleAtS = nowS; pendingJumpRawG = nil; lastCommitAtS = nowS
            return netAtLast
        }

        // 修复「连秤不到重量自停」核心：门限 dt 必须取「距上次实际记账新读数的间隔 sinceCommit」，而不是 App 固定 0.2s 轮询间隔！
        // BLE 直连秤 / Modbus 桥接秤往往 0.5~1.0s 才推送一次新重量，中间 2~4 拍 delta=0 不更新 lastCommitAtS；
        // 等新重量到达时真实累计出液已达 3~8g，sinceCommit 正确为 0.6~1.2s，物理流速门限随之放宽到 7~12g，直接全额计入；
        // 而旧版 dt 恒为 0.2s（门限死卡 4g），把这些真实出液误判为尖刺并在下一拍平移基线永久抹掉，导致净重永远涨不到自停目标。
        let sinceCommit = max(0.2, min(3.0, nowS - (lastCommitAtS ?? (nowS - dt))))
        let delta = rawScaleG - last
        // 秤读数未变化（慢推间隔内的 App 重复轮询帧）：不刷新时间窗基准、不动 pending，直接返回当前净重
        if abs(delta) < 1e-9 { lastSampleAtS = nowS; return netAtLast }
        // 正常下限 12g 覆盖开萃确认前已萃首段液重与 BLE 慢推单帧增量；放杯子/重物（百克级突跳）仍进 pending 次拍平移吸收
        let maxDeltaG = max(12.0, sinceCommit * 9.0 + 2.0)

        lastSampleAtS = nowS

        if delta >= -2.5 && delta <= maxDeltaG {
            pendingJumpRawG = nil
            lastRawG = rawScaleG
            lastCommitAtS = nowS
            return max(0, baseAccumG + (rawScaleG - baseRawG))
        }

        if delta < -2.5 {
            // 机身开泵自动去皮或手动去皮（负向大跌）：保留已萃净重累计并平移锚点
            baseAccumG = netAtLast
            baseRawG = rawScaleG
            lastRawG = rawScaleG
            pendingJumpRawG = nil
            lastCommitAtS = nowS
            return max(0, baseAccumG)
        }

        // 超出物理流速上限的跳变（放置重物/单帧尖刺）：首拍暂记待确认，第二拍维持高位才吸收偏载（不丢已萃净重、不误触发自停）
        if let pending = pendingJumpRawG, abs(rawScaleG - pending) <= maxDeltaG {
            baseAccumG = netAtLast
            baseRawG = rawScaleG
            lastRawG = rawScaleG
            lastCommitAtS = nowS
            pendingJumpRawG = nil
            return netAtLast
        }
        pendingJumpRawG = rawScaleG
        return netAtLast
    }
}
