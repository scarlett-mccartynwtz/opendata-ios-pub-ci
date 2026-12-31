import Foundation

/// DATA-S（非 LITA）停止萃取专用纯逻辑。
///
/// 背景与真机协议事实（GeeFlow DATA-S 控制器 + HA 拨杆抓包交叉核实）：
/// 1. DATA-S 的启停线圈全部是「模拟按键瞬时按下-松开」的 toggle（150 短按冲煮、154 手动、155 清洁、157 自由会话），
///    没有单独的电平「停止」写命令；因此 ON 之后必须可靠释放 OFF，且未确认状态前绝不盲目连发第二次 toggle（会把刚停的机器重新点着）。
/// 2. HA 真机 2Hz 抓包（PADDLE_SHOT_2026-09-26）：物理拨杆（paddle）触发萃取时状态字节 b0=0x02（coil 183），
///    与 App 工作曲线同属 b0 低 4 位 profile 掩码（0x0F）。用户「App 开始萃取 → 拨杆暂停」后，拨杆程序位可能继续保留到程序到期，
///    但物理出水已被拨杆截停（压力/水量不再增长）。此时若死盯状态位反复补 toggle，只会把停下的泵重新启动并卡死队列。
/// 3. 状态位 0x40（coil 188）是 waterFlow（水流/热水输出），绝不能当 cleaning（0x20/0x80）去点 155 清洁线圈放大出水。
public enum DataBrewStopInitialPlan: Equatable, Sendable {
    case idleNoop
    case pulseProfile
    case pulseManual
    case pulseCleaning
    case zeroAndPulseFree
    case waterFlowNoToggle
}

public enum DataBrewStopVerdict: Equatable, Sendable {
    case observing
    case confirmedIdle
    case physicallyStopped
}

public struct DataBrewStopLogic {
    public init() {}

    /// 与 ModbusCodec.parseRunStatusBytes 完全一致的优先级：free > profile(0x0F) > manual(0x10) > cleaning(0x20) > waterFlow(0x40) > cleaning(0x80) > idle。
    public static func initialPlan(status: MachineRunStatus, b0: Int, b1: Int) -> DataBrewStopInitialPlan {
        let byte0 = b0 & 0xFF
        let byte1 = b1 & 0xFF
        let rawMissing = (byte0 == 0 && byte1 == 0 && status != .idle)
        if (byte1 & 0x08) != 0 || (rawMissing && status == .freeVariable) { return .zeroAndPulseFree }
        if (byte0 & 0x0F) != 0 || (rawMissing && status == .profile) { return .pulseProfile }
        if (byte0 & 0x10) != 0 || (rawMissing && status == .manual) { return .pulseManual }
        if (byte0 & 0x20) != 0 { return .pulseCleaning }
        if (byte0 & 0x40) != 0 { return .waterFlowNoToggle }
        if (byte0 & 0x80) != 0 { return .pulseCleaning }
        if rawMissing && status == .cleaning { return .pulseCleaning }
        return .idleNoop
    }

    /// 初始计划对应的 toggle 线圈号（nil 表示不发脉冲）。
    public static func pulseCoil(for plan: DataBrewStopInitialPlan) -> Int? {
        switch plan {
        case .pulseProfile: return 150
        case .pulseManual: return 154
        case .pulseCleaning: return 155
        case .zeroAndPulseFree: return 157
        case .idleNoop, .waterFlowNoToggle: return nil
        }
    }

    /// 判断当前拍是否有「正在物理推水」的证据（抗残压误判）：
    /// - 有水量增量时：水量明显增长（≥1.5mL），或压力≥3bar 且水量增长≥0.6mL（防 8–9bar 残压把 0 水量误判成泵活）；
    /// - 水量缺失时：压力≥6bar 才算推水（保守高阈值）；
    /// - 两者都读不到：返回 true（保守视为状态未知继续观察，由外层 deadline 封顶，绝不死循环）。
    public static func isPushingWater(pressureBar: Double?, volumeDeltaMl: Double?) -> Bool {
        if let v = volumeDeltaMl, v.isFinite {
            let p = pressureBar ?? 0
            return v >= 1.5 || (p >= 3.0 && v >= 0.6)
        }
        if let p = pressureBar, p.isFinite {
            return p >= 6.0
        }
        return true
    }
}

/// DATA-S 停止脉冲后的观察状态机（纯函数式累计，不含线程与计时）：
/// - 连续 2 拍状态为 .idle → confirmedIdle（完全退出程序）；
/// - 连续 3 拍物理未推水 → physicallyStopped（覆盖拨杆暂停后程序位残留但水已停的场景；一旦中途恢复推水立即清零重数）；
/// - 其余 → observing，由外层短预算（≤2.4s）耗尽后快速收尾，绝不自动补发第二次 toggle。
public struct DataBrewStopObserver {
    public private(set) var idleTicks: Int = 0
    public private(set) var noPushTicks: Int = 0
    public private(set) var sampleTicks: Int = 0

    public init() {}

    public mutating func reset() {
        idleTicks = 0
        noPushTicks = 0
        sampleTicks = 0
    }

    @discardableResult
    public mutating func record(status: MachineRunStatus, b0: Int, b1: Int, pressureBar: Double?, volumeDeltaMl: Double?) -> DataBrewStopVerdict {
        let isIdle = (status == .idle && (b0 & 0xFF) == 0 && (b1 & 0x08) == 0)
        sampleTicks += 1
        if isIdle {
            idleTicks += 1
        } else {
            idleTicks = 0
        }
        if isIdle || !DataBrewStopLogic.isPushingWater(pressureBar: pressureBar, volumeDeltaMl: volumeDeltaMl) {
            noPushTicks += 1
        } else {
            noPushTicks = 0
        }
        return verdict()
    }

    public func verdict() -> DataBrewStopVerdict {
        if idleTicks >= 2 { return .confirmedIdle }
        if noPushTicks >= 3 { return .physicallyStopped }
        return .observing
    }
}
