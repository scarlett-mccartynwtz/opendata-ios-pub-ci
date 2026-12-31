import Foundation

/// 萃取中自由滑动变压/变流的纯逻辑边界与跟手合并策略（不依赖 BLE，便于单元测试）
public enum FreehandLiveLogic {
    public static let hardMaxPressureBar: Double = 12.0
    public static let hardMaxFlowMlS: Double = 12.0

    public static func maxPressureLimit(userMaxPressureBar: Double = 12.0) -> Double {
        min(hardMaxPressureBar, max(2.0, userMaxPressureBar))
    }

    public static func maxFlowLimit(userMaxFlowMlS: Double = 12.0) -> Double {
        min(hardMaxFlowMlS, max(1.0, userMaxFlowMlS))
    }

    /// 把目标值四舍五入到 0.1 精度并限制在安全范围内
    public static func clampTarget(mode: StagePriority, value: Double,
                                   maxPressureBar: Double = 12.0, maxFlowMlS: Double = 12.0) -> Double {
        guard value.isFinite else { return 0 }
        let upper = mode == .pressure ? maxPressureLimit(userMaxPressureBar: maxPressureBar) : maxFlowLimit(userMaxFlowMlS: maxFlowMlS)
        let clamped = min(upper, max(0.0, value))
        return (clamped * 10).rounded() / 10
    }

    /// 寄存器 1419 双字编码：压力模式 [bar*10, 0]，流量模式 [0, ml/s*10]
    public static func registerValues(mode: StagePriority, target: Double) -> [Int] {
        let v = Int((max(0, target) * 10).rounded())
        return mode == .pressure ? [v, 0] : [0, v]
    }

    /// 跟手合并判定：immediate（松手/按钮/急停归零）必发；同值不重发；非立即模式下按最小间隔节流
    public static func shouldSendTarget(newTarget: Double, lastSentTarget: Double?,
                                        elapsedSinceLastSend: TimeInterval, immediate: Bool,
                                        minInterval: TimeInterval = 0.09) -> Bool {
        if immediate { return true }
        if let last = lastSentTarget, abs(last - newTarget) < 0.049 { return false }
        return elapsedSinceLastSend >= minInterval
    }

    /// 机器内部累计水量计数在自由会话重启时可能归零，补偿偏移保证整杯曲线单调不回跳
    public static func volumeCompensation(rawVolume: Double, previousRawVolume: Double,
                                          currentOffset: Double) -> (offset: Double, compensated: Double) {
        var nextOffset = currentOffset
        if rawVolume < previousRawVolume - 3.0 {
            nextOffset += max(0, previousRawVolume)
        }
        return (nextOffset, max(0, rawVolume + nextOffset))
    }

    public static func isAutoStopReached(netWeightG: Double, targetWeightG: Double, enabled: Bool) -> Bool {
        enabled && targetWeightG > 0 && netWeightG.isFinite && netWeightG >= targetWeightG
    }

    /// 到液重自动停触发锁存复位判定（开关本身保持用户开启状态，仅用锁存防同一次出水重复触发）：
    /// 1) 机器退出出水态持续达到 idleTicksNeeded 拍 → 本杯结束，解锁供下一杯使用；
    /// 2) 出水态内净液重因换杯去皮/手动去皮回落到 < 3g → 解锁供新一杯/下一段重萃使用。
    public static func shouldResetAutoStopLatch(latched: Bool, inPumpState: Bool, idleTicks: Int,
                                               idleTicksNeeded: Int = 10, hasFreshScale: Bool,
                                               netWeightG: Double) -> Bool {
        guard latched else { return false }
        if !inPumpState && idleTicks >= idleTicksNeeded { return true }
        if hasFreshScale && netWeightG < 3.0 { return true }
        return false
    }

    /// 自由手滑启动专用安全门禁（区别于机身曲线 SafetyGate：不强制电子秤，仅在自动液重停萃开启时要求秤）
    public static func startBlockerReason(isConnected: Bool, isMockMode: Bool, isReady: Bool,
                                          status: MachineRunStatus, effectiveErrorCode: Int,
                                          brewBoilerEnabled: Bool, pressureBar: Double,
                                          autoStopEnabled: Bool, hasFreshScale: Bool) -> String? {
        if !isConnected && !isMockMode { return "请先连接 DATA-S 咖啡机（或开启演示模式预览）" }
        if !isReady && !isMockMode { return "咖啡机蓝牙正在初始化，请稍候片刻" }
        if status != .idle && status != .freeVariable {
            if status == .unknown { return "机器状态读取中，请稍候再启动" }
            return "机器当前为「\(status.label)」，请先停止当前流程或直接使用「手滑接管」"
        }
        if effectiveErrorCode != 0 { return "存在缺水或故障报警（码 \(effectiveErrorCode)），请先处理后再萃取" }
        if !brewBoilerEnabled && !isMockMode { return "冲泡锅炉未开启，请先开启锅炉并等温度达标" }
        if status == .idle, let pBlock = BrewSafetyPolicy.residualPressureBlocker(pressureBar: pressureBar, isMockMode: isMockMode) { return pBlock }
        if autoStopEnabled && !hasFreshScale {
            return "已开启「到液重自动停萃」，但未检测到新鲜电子秤读数；请连接电子秤或关闭自动停萃"
        }
        return nil
    }

    /// 萃取中接管 / 手滑切维度 / 手控页切换统一门禁（比待机启动多允许 profile/manual/freeVariable，但严禁缺水故障下重启泵）
    public static func switchBlockerReason(isConnected: Bool, isMockMode: Bool, isReady: Bool,
                                           status: MachineRunStatus, effectiveErrorCode: Int,
                                           brewBoilerEnabled: Bool, isTransitioning: Bool,
                                           autoStopEnabled: Bool = false, hasFreshScale: Bool = true) -> String? {
        if !isConnected && !isMockMode { return "请先连接 DATA-S 咖啡机" }
        if !isReady && !isMockMode { return "咖啡机蓝牙正在初始化，请稍候片刻" }
        if isTransitioning { return "正在切换自由手滑模式，请稍候片刻" }
        if effectiveErrorCode != 0 { return "存在缺水或故障报警（码 \(effectiveErrorCode)），已禁止接管或切维度重启泵，请先处理报警" }
        if !brewBoilerEnabled && !isMockMode { return "冲泡锅炉未开启，请先开启锅炉" }
        switch status {
        case .idle, .profile, .manual, .freeVariable:
            break
        case .cleaning:
            return "清洁程序运行中，请先停止清洁，不要直接切入手滑"
        case .waterFlow:
            return "机身正在水流输出，请先按机身键停止水流"
        default:
            return "机器当前状态为「\(status.label)」，暂不能启动或切换手滑"
        }
        if autoStopEnabled && !hasFreshScale {
            return "已开启「到液重自动停萃」，但未检测到新鲜电子秤读数；请连接电子秤或关闭自动停萃"
        }
        return nil
    }
}
