import Foundation

public struct SafetySnapshot: Sendable {
    public var isConnected: Bool
    public var isReady: Bool
    public var status: MachineRunStatus
    public var errorCode: Int
    public var brewTempC: Double
    public var targetBrewTempC: Int
    public var brewBoilerEnabled: Bool
    public var pressureBar: Double
    public var telemetryAgeS: Double
    public var hasFreshScale: Bool
    public var scaleAgeS: Double
    public var scaleWeightG: Double
    public var profileUploaded: Bool
    public var readbackVerified: Bool

    public init(isConnected: Bool, isReady: Bool, status: MachineRunStatus, errorCode: Int,
                brewTempC: Double, targetBrewTempC: Int, brewBoilerEnabled: Bool, pressureBar: Double,
                telemetryAgeS: Double, hasFreshScale: Bool, scaleAgeS: Double, scaleWeightG: Double = 0,
                profileUploaded: Bool, readbackVerified: Bool) {
        self.isConnected = isConnected
        self.isReady = isReady
        self.status = status
        self.errorCode = errorCode
        self.brewTempC = brewTempC
        self.targetBrewTempC = targetBrewTempC
        self.brewBoilerEnabled = brewBoilerEnabled
        self.pressureBar = pressureBar
        self.telemetryAgeS = telemetryAgeS
        self.hasFreshScale = hasFreshScale
        self.scaleAgeS = scaleAgeS
        self.scaleWeightG = scaleWeightG
        self.profileUploaded = profileUploaded
        self.readbackVerified = readbackVerified
    }
}

public enum SafetyGate {
    public static func evaluate(snapshot: SafetySnapshot, profile: BrewProfile, autonomy: AutonomyLevel,
                                requireReadback: Bool = true, maxPressureCap: Double = 10.5,
                                brewTempToleranceC: Double = 2.5) -> [SafetyCheck] {
        let curveErrors = ProfileCompiler.validationErrors(profile, maxPressure: maxPressureCap, maxFlow: ProfileCompiler.defaultMaxFlowMlS)
        let needsScale = autonomy != .l1Suggest || profile.finishKind == .weight
        let tempDiff = abs(snapshot.brewTempC - Double(snapshot.targetBrewTempC))

        var items: [SafetyCheck] = []
        let linkOK = snapshot.isConnected && snapshot.isReady && snapshot.telemetryAgeS <= 2.5
        items.append(SafetyCheck(id: "link", title: "机器连接与遥测新鲜",
                                 detail: linkOK ? "在线，遥测延迟 \(String(format: "%.1f", snapshot.telemetryAgeS))s" : "未连接或遥测超过 2.5s 未更新",
                                 passed: linkOK))

        let idleOK = snapshot.status == .idle
        items.append(SafetyCheck(id: "idle", title: "机器处于待机状态",
                                 detail: snapshot.status.label, passed: idleOK))

        let alarmOK = snapshot.errorCode == 0
        items.append(SafetyCheck(id: "alarm", title: "无缺水与故障报警",
                                 detail: alarmOK ? "无报警" : "报警码 \(snapshot.errorCode)（缺水/传感器/加热等需先处理）",
                                 passed: alarmOK))

        let tempTol = max(0.1, brewTempToleranceC)
        // 0.1°C 精度边界保护：避免二进制浮点误差（如 abs(92.9 - 93.0) > 0.1）导致差一丝误判不达标
        let boilerOK = snapshot.brewBoilerEnabled && tempDiff <= tempTol + 0.0001
        items.append(SafetyCheck(id: "boiler", title: "冲泡锅炉开启且温度达标",
                                 detail: String(format: "当前 %.1f°C / 目标 %d°C（容差 ±%.1f°C）", snapshot.brewTempC, snapshot.targetBrewTempC, tempTol),
                                 passed: boilerOK))

        let pressureOK = BrewSafetyPolicy.residualPressureBlocker(pressureBar: snapshot.pressureBar, isMockMode: false) == nil
        items.append(SafetyCheck(id: "pressureZero", title: "萃取前管路压力无异常",
                                 detail: pressureOK
                                     ? String(format: "当前压力 %.2f bar（≤4.0 bar 热膨胀残压可直接开萃，泵从 0 爬升）", snapshot.pressureBar)
                                     : String(format: "当前静态压力 %.2f bar 异常偏高（需 ≤4.0 bar）", snapshot.pressureBar), passed: pressureOK))

        items.append(SafetyCheck(id: "curveBounds", title: "曲线满足自动闭环硬边界",
                                 detail: curveErrors.isEmpty ? "压力 ≤ \(String(format: "%.1f", maxPressureCap)) bar、流量 ≤ \(Int(ProfileCompiler.defaultMaxFlowMlS)) ml/s、段数与时长合规" : curveErrors.joined(separator: "；"),
                                 passed: curveErrors.isEmpty))

        let scaleOK = !needsScale || (snapshot.hasFreshScale && snapshot.scaleAgeS <= 1.5)
        items.append(SafetyCheck(id: "scale", title: needsScale ? "电子秤在线且读数新鲜（≤1.5s）" : "电子秤状态",
                                 detail: snapshot.hasFreshScale ? String(format: "最新读数 %.1f g，延迟 %.2fs", snapshot.scaleWeightG, snapshot.scaleAgeS) : (needsScale ? "未检测到可用秤：按液重结束无秤会导致超量出水，请连接电子秤" : "未检测到新鲜秤读数"),
                                 passed: scaleOK, blocking: needsScale))

        let uploadOK = snapshot.profileUploaded
        items.append(SafetyCheck(id: "uploaded", title: "目标曲线已下发到工作槽",
                                 detail: uploadOK ? "已写入 DATA-S 工作区" : "尚未完成下发", passed: uploadOK))

        let needRead = requireReadback || autonomy == .l3SupervisedBatch
        items.append(SafetyCheck(id: "readback", title: needRead ? "曲线回读校验一致" : "曲线回读（非强制）",
                                 detail: snapshot.readbackVerified ? "回读与下发字一致" : "未通过回读校验",
                                 passed: snapshot.readbackVerified, blocking: needRead))

        return items
    }

    public static func canStart(_ checks: [SafetyCheck]) -> Bool {
        !checks.contains { $0.blocking && !$0.passed }
    }
}
