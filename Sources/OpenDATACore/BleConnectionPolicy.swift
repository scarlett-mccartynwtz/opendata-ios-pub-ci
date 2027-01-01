import Foundation

/// 与 CoreBluetooth 的 CBManagerState 一一对应的纯 Swift 状态，便于在 SwiftPM 纯逻辑测试中覆盖连接决策。
public enum BlePowerState: String, Sendable, Equatable, CaseIterable {
    case unknown
    case resetting
    case poweredOff
    case unauthorized
    case unsupported
    case poweredOn
}

public enum BleReconnectStep: Equatable, Sendable {
    case done
    case waitMore
    case nextAttempt
}

/// DATA-S / LITA 机器蓝牙连接状态机策略（纯逻辑、可单测）。
/// 修复目标：
/// 1) 蓝牙刚启动处于 .unknown / .resetting 时不应直接拒绝扫描或连接并留下永久「蓝牙初始化中」黄条，而是排队等 .poweredOn 自动执行；
/// 2) .poweredOn 到达或重新扫描时，仅清理「过渡态蓝牙提示」，绝不清除真实业务报警；
/// 3) 自动重连最小握手机会窗口内绝不中途打断 GATT 连接 / Modbus 初始化（旧版 4 秒就重连/扫描导致永远握不上手）；
/// 4) 直连缓存未命中或 UUID 失效时按 MAC 后缀 / 完整名称找回，不死磕旧 UUID；
/// 5) 咖啡机扫描或连接期间，电子秤后台自动重连必须让路，避免多 CBCentralManager 抢占射频/连接调度。
public enum BleConnectionPolicy {
    public static let powerOnDeferTimeoutSeconds: TimeInterval = 6.0
    public static let reconnectMinHandshakeWindowSeconds: TimeInterval = 18.0
    public static let reconnectMaxAttempts: Int = 8
    public static let scaleAutoConnectYieldSeconds: TimeInterval = 10.0

    /// 仅 .unknown / .resetting 属于蓝牙服务正在挂载/重置的过渡态，适合短暂排队等待，不应立即报错给用户。
    public static func shouldDeferForPowerOn(_ state: BlePowerState) -> Bool {
        state == .unknown || state == .resetting
    }

    /// 明确需要用户处理的非过渡态蓝牙状态：立即返回提示，不进入排队。
    public static func immediateError(for state: BlePowerState) -> String? {
        switch state {
        case .poweredOn, .unknown, .resetting:
            return nil
        case .poweredOff:
            return "请开启手机蓝牙"
        case .unauthorized:
            return "蓝牙权限未授予（请到系统设置允许 OpenDATA 使用蓝牙）"
        case .unsupported:
            return "本设备不支持 BLE"
        }
    }

    /// 排队等待 .poweredOn 超过看门狗时间仍未就绪时才提示（避免冷启动前几百毫秒的误报横幅）。
    public static func powerWaitTimeoutError(for state: BlePowerState) -> String {
        switch state {
        case .resetting:
            return "蓝牙重置超时：请开关一次手机蓝牙后点重新连接"
        default:
            return "蓝牙初始化超时：请确认手机蓝牙已开启、已在系统设置允许 OpenDATA 使用蓝牙后重试"
        }
    }

    /// 过渡态 / 蓝牙临时不可用提示：蓝牙恢复 .poweredOn 或用户重新点扫描/连接时可以安全自动清除。
    /// 绝不包含「机器握手未响应」「自动停泵指令未确认」等业务与安全告警。
    public static func isTransientBleBanner(_ text: String?) -> Bool {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return false }
        let markers = [
            "蓝牙初始化中",
            "蓝牙初始化超时",
            "蓝牙重置中",
            "蓝牙重置超时",
            "请开启手机蓝牙",
            "正在扫描找回",
            "系统缓存中未找到该设备",
            "暂未通过广播找到上次的咖啡机"
        ]
        return markers.contains { t.contains($0) }
    }

    /// 自动重连找回匹配：优先按广播名末尾 12 位 MAC 精确匹配，其次按完整广播名匹配；目标名称为空时不按名称盲连。
    public static func matchesReconnectTarget(discoveredName: String, targetName: String, targetMAC: String) -> Bool {
        let mac = targetMAC.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !mac.isEmpty, let suffix = WendougeeDiscovery.macSuffix(discoveredName), suffix == mac {
            return true
        }
        let name = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && discoveredName == name
    }

    /// 单次重连尝试的推进决策：
    /// - 已连接且 isReady：done（完成）；
    /// - 底层链路仍在连接中（linkInProgress）或 GATT 已连但 Modbus 初始化未完成（isConnected && !isReady），
    ///   且未超过最小握手窗口：waitMore（绝不打断重连）；
    /// - 链路已空闲失败且超过最短缓冲 2 秒：nextAttempt（推进下一轮重试）。
    public static func reconnectStep(
        isConnected: Bool,
        isReady: Bool,
        linkInProgress: Bool,
        elapsedInAttempt: TimeInterval,
        attempt: Int,
        maxAttempts: Int = reconnectMaxAttempts,
        minWindow: TimeInterval = reconnectMinHandshakeWindowSeconds
    ) -> BleReconnectStep {
        if isConnected && isReady { return .done }
        if attempt > maxAttempts { return .done }
        if (linkInProgress || isConnected) && elapsedInAttempt < minWindow { return .waitMore }
        if !linkInProgress && !isConnected && elapsedInAttempt < 2.0 { return .waitMore }
        return .nextAttempt
    }

    /// 冷启动/回前台自动连接启动守卫：只有当前未连接、未就绪、底层无在途 GATT 连接且无排队任务时才允许发起，
    /// 防止 SwiftUI onAppear / scenePhase 多次触发把正在进行的握手拆掉重来。
    public static func shouldStartAutoConnect(
        isConnected: Bool,
        isReady: Bool,
        linkInProgress: Bool,
        hasPendingWork: Bool,
        autoReconnect: Bool
    ) -> Bool {
        if !autoReconnect { return false }
        return !isConnected && !isReady && !linkInProgress && !hasPendingWork
    }

    /// 秤后台自动连接（非用户手动发起的连秤）是否应当暂停/让路。
    public static func shouldPauseScaleBackgroundAutoConnect(
        machineIsScanning: Bool,
        machineLinkBusy: Bool,
        scaleIsConnected: Bool,
        scaleIsManualConnecting: Bool
    ) -> Bool {
        if scaleIsConnected || scaleIsManualConnecting { return false }
        return machineIsScanning || machineLinkBusy
    }

    /// 连接弹窗未确认机型的诚实提示文案（删除旧版「连接后按固件核对」这一并未实现的承诺）。
    public static var uncertainModelHint: String {
        "广播名未含具体型号，暂按右侧所示机型；若为 LITA 请先点右侧胶囊选准机型再连接"
    }
}
