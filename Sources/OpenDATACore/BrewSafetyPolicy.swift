import Foundation

public enum BrewPreheatDecision: Equatable, Sendable {
    case blockBoilerOff
    case blockTempNotReady(current: Double)
    case writeTargetAndWait
    case proceed
}

/// 启动前水温与锅炉门禁纯策略（App / SEQ / 单测共用，禁止用「自动设温」掩盖锅炉关闭或跳过真实升温）。
public enum BrewSafetyPolicy {
    /// 待机静态残压异常硬上限（bar）：锅炉热膨胀 / 冲煮头保压常见的 0.8–4.0 bar 残压允许直接开萃（泵从 0 爬升），
    /// 只有 >4.0 bar 才说明可能存在传感器异常、阀门卡死或异常管路高压，此时阻断启动并提示处理。
    public static let residualPressureHardLimitBar: Double = 4.0

    public static func residualPressureBlocker(pressureBar: Double, isMockMode: Bool = false) -> String? {
        guard !isMockMode else { return nil }
        if !pressureBar.isFinite {
            return "机身压力传感器读数无效（非有限数值），已阻断启动"
        }
        guard pressureBar > residualPressureHardLimitBar else { return nil }
        return String(format: "机身静态压力异常偏高（%.1f bar > %.1f bar），非热膨胀残压，请按冲煮键泄压或重启机器后再试", pressureBar, residualPressureHardLimitBar)
    }
    /// 与 SafetyGate 一致的温度容差判定（含 0.0001 浮点边界容差）。
    public static func heatReady(telemetryTempC: Double, targetTempC: Double, toleranceC: Double) -> Bool {
        abs(telemetryTempC - targetTempC) <= max(0.1, toleranceC) + 0.0001
    }

    /// 水温数值达标且遥测新鲜（防止遥测卡死在旧温度导致误判可开泵）。
    public static func isReadyAndFresh(telemetryTempC: Double, targetTempC: Double, toleranceC: Double,
                                       telemetryAgeSec: Double, maxTelemetryAgeSec: Double = 8.0) -> Bool {
        guard telemetryAgeSec.isFinite, telemetryAgeSec >= 0, telemetryAgeSec <= maxTelemetryAgeSec else { return false }
        return heatReady(telemetryTempC: telemetryTempC, targetTempC: targetTempC, toleranceC: toleranceC)
    }

    public static func preheatDecision(autoSetTemp: Bool, boilerEnabled: Bool, machineTargetTempC: Int,
                                       curveTempC: Int, actualTempC: Double, toleranceC: Double) -> BrewPreheatDecision {
        // 锅炉关闭一律拦截，即使当前水温读数残留温度较高或 autoSetTemp 开启也不允许开泵。
        guard boilerEnabled else { return .blockBoilerOff }
        let warmEnough = heatReady(telemetryTempC: actualTempC, targetTempC: Double(curveTempC), toleranceC: toleranceC)
        if autoSetTemp {
            // 目标设定值相同但水温还没到也必须进入升温等待，不能静默直接开泵冷萃。
            if machineTargetTempC != curveTempC || !warmEnough { return .writeTargetAndWait }
            return .proceed
        }
        return warmEnough ? .proceed : .blockTempNotReady(current: actualTempC)
    }

    /// UI 阻断列表：保留全部非温度类硬门禁，拆开锅炉开关与水温目标检查，不再按标题模糊过滤。
    public static func blockingIssues(from safetyChecks: [SafetyCheck], autoSetTemp: Bool, boilerEnabled: Bool,
                                      machineTargetTempC: Int, profileTempC: Int, actualTempC: Double,
                                      toleranceC: Double, machineExecutesNativeStop: Bool = false) -> [SafetyCheck] {
        // machineExecutesNativeStop（如 LITA 机身固件原生按水量/机身秤/段时停机）：外部 BLE 秤只用于显示与附加保护，
        // 不应因未连外部秤把原生曲线启动按钮锁死；锅炉、故障报警、待机状态、残压等硬门禁仍全部保留。
        let skippedIDs: Set<String> = machineExecutesNativeStop
            ? ["boiler", "brewTempProfile", "scale"]
            : ["boiler", "brewTempProfile"]
        var issues = safetyChecks.filter { !skippedIDs.contains($0.id) && !$0.passed && $0.blocking }
        switch preheatDecision(autoSetTemp: autoSetTemp, boilerEnabled: boilerEnabled,
                               machineTargetTempC: machineTargetTempC, curveTempC: profileTempC,
                               actualTempC: actualTempC, toleranceC: toleranceC) {
        case .blockBoilerOff:
            issues.append(SafetyCheck(id: "boilerEnabled", title: "冲泡锅炉未开启",
                                      detail: "自动设温不会代开锅炉；请先开启冲泡锅炉并预热", passed: false, blocking: true))
        case .blockTempNotReady(let cur):
            issues.append(SafetyCheck(id: "brewTempProfile",
                                      title: "冲泡水温未达曲线目标",
                                      detail: String(format: "当前 %.1f°C，曲线目标 %d°C（容差 ±%.1f°C）；可开启「自动设温」设定目标并等温达标后再开泵", cur, profileTempC, toleranceC),
                                      passed: false, blocking: true))
        case .writeTargetAndWait, .proceed:
            break
        }
        return issues
    }

    /// 曲线库/豆单/历史等入口对手冲 SEQ 走专用执行页路由，避免退化成普通定温意式曲线。
    public static func shouldRouteToPourOverSEQ(_ profile: BrewProfile) -> Bool {
        (profile.isPourOverSeq ?? false) && !profile.stages.isEmpty
    }
}

public struct ShotDeltaSummary: Equatable, Sendable {
    public var deltaYieldG: Double
    public var deltaDurationS: Double
    public var deltaPeakPressure: Double
    public var deltaAvgPressure: Double

    public init(deltaYieldG: Double, deltaDurationS: Double, deltaPeakPressure: Double, deltaAvgPressure: Double) {
        self.deltaYieldG = deltaYieldG
        self.deltaDurationS = deltaDurationS
        self.deltaPeakPressure = deltaPeakPressure
        self.deltaAvgPressure = deltaAvgPressure
    }

    public static func between(_ a: ShotRecord, _ b: ShotRecord) -> ShotDeltaSummary {
        ShotDeltaSummary(deltaYieldG: b.measuredYieldG - a.measuredYieldG,
                         deltaDurationS: b.durationS - a.durationS,
                         deltaPeakPressure: b.peakPressure - a.peakPressure,
                         deltaAvgPressure: b.avgPressure - a.avgPressure)
    }
}
