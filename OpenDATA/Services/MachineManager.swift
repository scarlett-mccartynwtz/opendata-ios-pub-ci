import Foundation
import CoreBluetooth
import OpenDATACore

@MainActor
final class MachineManager: ObservableObject {
    // 展示与状态
    @Published var centralStateText = "蓝牙初始化中"
    @Published var isScanning = false
    @Published var discovered: [DiscoveredMachine] = []
    @Published var connectedDeviceName: String = "未连接咖啡机"
    @Published var peripheralUUID: UUID?
    @Published var rssi: Int = 0
    @Published var isConnected = false
    @Published var isReady = false
    /// DATA-S 拨杆暂停后物理出水已停但机身 profile 程序位暂留时的本地锁存：抑制残留线圈位把 UI 重新误点亮为萃取中。
    /// 三重自动解锁：机身回 idle / 泵压回升 >=6bar（用户推拨杆恢复出水）/ 发起新萃取启动；绝不掩盖真实推水。
    @Published private(set) var dataResidualStopLatched: Bool = false
    @Published var runStatus: MachineRunStatus = .unknown {
        didSet {
            if dataResidualStopLatched && runStatus == .idle { dataResidualStopLatched = false }
        }
    }
    @Published var telemetry = MachineTelemetry() {
        didSet {
            if dataResidualStopLatched && telemetry.pressureBar >= 6.0 { dataResidualStopLatched = false }
        }
    }
    @Published var config = MachineConfig()
    /// 电控热水阀（reg 1631）当前是否处于 App 已确认的开启态（仅 LITA LA / LR 支持）
    @Published private(set) var hotWaterDispensing: Bool = false
    @Published var firmwareVersion: Int?
    @Published var lastPollAt: Date?

    @Published var integrationFlags = 0
    @Published var connectedScaleName: String?

    // ==================== 机身桥接秤自动重连 ====================
    var bridgeScaleAutoReconnectEnabled: Bool = true
    private(set) var rememberedBridgeScaleName: String = ""
    private var bridgeScaleManualStopped = false
    private var lastBridgeAutoConnectAt: Date = .distantPast
    private var bridgeScaleOfflineSince: Date? = nil
    private var bridgeAutoConnectRunning = false
    var onBridgeScaleRemembered: ((String) -> Void)? = nil
    var isDirectScaleActiveForBridgeMutex: (@MainActor () -> Bool)? = nil

    func restoreRememberedBridgeScale(_ name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty, FF55Codec.isScaleName(clean) {
            rememberedBridgeScaleName = clean
        }
    }

    private func noteBridgeScaleRemembered(_ name: String, notifyAlways: Bool = false) {
        guard FF55Codec.isScaleName(name) else { return }
        let changed = rememberedBridgeScaleName != name
        rememberedBridgeScaleName = name
        bridgeScaleOfflineSince = nil
        if changed || notifyAlways { onBridgeScaleRemembered?(name) }
    }

    /// 桥接秤掉线后自动向机身发 0x80 连接记忆的秤（不发 0x82 全局扫描，避免射频扫描抢占/干扰）
    func tickBridgeScaleAutoReconnect(now: Date = Date()) {
        guard bridgeScaleAutoReconnectEnabled, !bridgeScaleManualStopped, !isMockMode, isConnected, !bridgeAutoConnectRunning else { return }
        if let cur = connectedScaleName, !cur.isEmpty, !isGrinderOnly(cur) {
            bridgeScaleOfflineSince = nil
            return
        }
        let offlineStart: Date
        if let s = bridgeScaleOfflineSince {
            offlineStart = s
        } else {
            bridgeScaleOfflineSince = now
            offlineStart = now
        }
        guard now.timeIntervalSince(offlineStart) >= 4.0 else { return }
        guard now.timeIntervalSince(lastBridgeAutoConnectAt) >= 12.0 else { return }
        let target = rememberedBridgeScaleName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, FF55Codec.isScaleName(target) else { return }
        if isDirectScaleActiveForBridgeMutex?() == true { return }

        bridgeAutoConnectRunning = true
        lastBridgeAutoConnectAt = now
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.bridgeAutoConnectRunning = false }
            if self.integrationFlags == 0 {
                try? await self.sendControlFrame(FF55Codec.scaleSearchQuery)
                return
            }
            if self.integrationFlags & 0x04 == 0 {
                try? await self.setScaleBridgeEnabled(true)
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            if let cur = self.connectedScaleName, !cur.isEmpty, !self.isGrinderOnly(cur) { return }
            try? await self.sendControlFrame(FF55Codec.connectAccessory(name: target))
            self.log("桥接秤自动重连：已向机身发送连接 \(target)")
        }
    }
    @Published var foundScaleNames: [String] = []
    @Published var connectedGrinderName: String?
    @Published var foundGrinderNames: [String] = []
    @Published var grinderStanding: Int? = nil
    @Published var grinderOperationStatus: Int?

    @Published var lastUploadSummary = "尚未下发曲线"
    @Published var lastUploadVerified = false
    @Published var lastUploadedProfileID: UUID?
    @Published var uploadedWorkingProfile: BrewProfile?
    @Published var errorBanner: String?
    @Published var logs: [String] = []

    // 可由 AppSettings 同步的偏好
    @Published var isMockMode = false
    @Published var weightSource: WeightRegisterSource = .automatic
    @Published var formatOverride = "auto"
    // 温豆季联合版：当前生效机型与能力矩阵（默认沿用上次的机型，初始为 DATA-S）
    @Published private(set) var machineModel: WendougeeMachineModel = WendougeeMachineMemory.lastModel()
    @Published private(set) var modelIsUncertain: Bool = false
    private var sessionModelChoices: [String: WendougeeMachineModel] = [:]
    private var lastKnownNameByID: [UUID: String] = [:]
    private var currentConnectedDeviceKey: String? = nil
    var onModelNotice: ((String) -> Void)?

    var capabilities: WendougeeModelCapabilities {
        WendougeeModelCapabilities(model: machineModel, firmwareVersion: firmwareVersion)
    }

    private var lastLITAModeWord: Int = 2
    private var usesLITAStageProtocol: Bool { machineModel.isLita && !isMockMode }
    /// 已验证可用于曲线托管外环/自动变流手冲的会话能力：LITA 仍为 false（曲线库继续走原生 Legacy 分段曲线）。
    var supportsLiveFreeSession: Bool {
        LITAControlPolicy.supportsLiveFreeSession(isLita: machineModel.isLita, isMock: isMockMode)
    }
    /// 工作台自由手滑滑轨可用性：LITA 开放，但启动/接管必须经过带安全复位的 3 秒握手自测。
    var supportsFreehandSlider: Bool { LITAControlPolicy.supportsFreehandSlider(isLita: machineModel.isLita) }
    /// LITA 自由手滑握手已成功确认激活；为 true 时即使机身状态位报 .profile 也允许实时写 1419 与滑轨跟手。
    @Published private(set) var litaFreeSessionLive: Bool = false
    private var litaIdleClearTicks: Int = 0
    /// LITA 自由会话期间连续读到 .idle 的拍数（防止 1–2 拍状态位抖动误清 litaFreeSessionLive 导致滑杆被吞；连续 6 拍才认定机身自停）。
    private var litaSessionIdleStopTicks: Int = 0
    private var litaIdleFirstShotClockS: Double? = nil
    private var litaIdleWatchdog = LITAIdleWatchdog()
    private var pulseGateActive: Bool = false
    private var litaStartupSeqGate: Bool = false
    private var precisePulseOffFrame: Data? = nil
    private var precisePulseOffDelayMs: Int = 0
    private var precisePulseExpectedOff: Data? = nil
    private var precisePulseOffReceived: Bool = false
    private var precisePulseOffDispatched: Bool = false
    private var precisePulseToken: UUID = UUID()
    private var litaFirstFreePulseDiag: String = ""
    private var litaLastSeqWriteDiag: String = ""
    private var litaPulseBusy: Bool = false
    private var restoringLITAReg15: Bool = false
    /// LITA 液重曲线 1411 保险丝参数：是否已有新鲜电子秤（App 可按秤停）与实际粉量（AppModel 注入）
    var litaScaleFreshProvider: (() -> Bool)? = nil
    /// 定重提前补偿克数（流速轻量前馈+手动微调），仅用于托管曲线 StageWeightStepper。
    var weightLeadAdvanceProvider: (() -> Double)? = nil
    /// 与工作台屏幕完全同源的本杯净液重（秤重 - 开泵前去皮零点），避免开泵确认后晚采零点吃掉前 ~3g 出液。
    var brewNetWeightProvider: (() -> (hasFresh: Bool, netWeightG: Double))? = nil
    var litaDoseGProvider: (() -> Double)? = nil
    /// 最近一次 LITA 状态线圈原始字节（用于启动失败诊断回传）。
    private(set) var lastLITACoilDebug: String = "A:-- B:--"
    /// LITA 最近一次启动失败的精简诊断串（供报错文案附加，方便真机截图一次定位）。
    private(set) var lastLITAStartDiagnostics: String = ""
    let modbusTrace = ModbusTraceRing(capacity: 450)
    private var telemetryTimeline: [String] = []
    private var lastTimelineSampleAt: Date = .distantPast
    private lazy var timelineFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.S"
        return f
    }()
    /// 最近一次在 LITA 上确认启动泵所用的线圈通道（150 曲线 / 154 M档手动 / 157 自由手滑），辅助停止选首发线圈。
    private var litaLastPumpChannel: Int = 150
    /// LITA 手动定压（150 单段曲线）后台定时停机监督任务与代际令牌（防用户手动停止后迟到脉冲误重开泵）。
    private var litaManualTimerTask: Task<Void, Never>? = nil
    private var litaManualTimerGeneration: UInt64 = 0
    /// 进入 LITA 自由手滑前机身模式寄存器 reg 15 的原值（自由模式会把 reg15 改成 4，停泵回待机后恢复，防残留自由模式影响实体键/M 档）。
    private var litaReg15BeforeFreeSession: Int? = nil
    /// 轻量非阻塞提示回调（由 AppModel 接到 showToast），用于定压空跑自动停泵等安全告知。
    var onNoticeMessage: ((String) -> Void)? = nil
    /// 自由会话是否可用于滑轨实时交互（DATA-S 看 .freeVariable 状态；LITA 兼容报 .profile 但已握手成功的会话）。
    var isFreeSessionInteractive: Bool {
        if runStatus == .freeVariable { return true }
        return machineModel.isLita && litaFreeSessionLive
    }

    func resolvedModel(for dev: DiscoveredMachine) -> (model: WendougeeMachineModel, isUncertain: Bool) {
        let uuidKey = "uuid:" + dev.id.uuidString
        let devKey = WendougeeMachineMemory.deviceKey(peripheralID: dev.id.uuidString, name: dev.name)
        if let m = sessionModelChoices[uuidKey] ?? sessionModelChoices[devKey] { return (m, false) }
        if let m = WendougeeMachineMemory.rememberedModel(peripheralID: dev.id.uuidString, name: dev.name) { return (m, false) }
        if let m = WendougeeMachineModel.infer(explicitFrom: dev.name) { return (m, false) }
        return WendougeeMachineModel.suggested(peripheralID: dev.id.uuidString, name: dev.name, rememberedRaw: nil)
    }

    /// 用户在扫描列表里明确选择/确认机型：立即记住并持久化到该设备（MAC + UUID 双键）
    func chooseModel(_ model: WendougeeMachineModel, for dev: DiscoveredMachine) {
        let uuidKey = "uuid:" + dev.id.uuidString
        let devKey = WendougeeMachineMemory.deviceKey(peripheralID: dev.id.uuidString, name: dev.name)
        sessionModelChoices[uuidKey] = model
        sessionModelChoices[devKey] = model
        WendougeeMachineMemory.remember(model, peripheralID: dev.id.uuidString, name: dev.name)
        WendougeeMachineMemory.remember(key: uuidKey, model: model)
        WendougeeMachineMemory.saveLastModel(model)
        if isConnected && peripheralUUID == dev.id {
            applyActiveModel(model, uncertain: false)
            currentConnectedDeviceKey = devKey
        }
        objectWillChange.send()
    }

    /// 在设置页手动覆盖当前连接/模拟机型
    func setActiveModelForCurrent(_ model: WendougeeMachineModel) {
        applyActiveModel(model, uncertain: false)
        WendougeeMachineMemory.saveLastModel(model)
        if let key = currentConnectedDeviceKey {
            sessionModelChoices[key] = model
            WendougeeMachineMemory.remember(key: key, model: model)
        }
        if let pid = peripheralUUID {
            sessionModelChoices["uuid:" + pid.uuidString] = model
            WendougeeMachineMemory.remember(key: "uuid:" + pid.uuidString, model: model)
        }
        log("已将当前机型设为 \(model.pickerLabel)（\((!model.isSinglePump) ? "支持变压/变流" : "单泵仅变压")）")
    }

    private func applyActiveModel(_ model: WendougeeMachineModel, uncertain: Bool) {
        machineModel = model
        modelIsUncertain = uncertain
        if !(model == .litaLA || model == .litaLR) {
            hotWaterDispensing = false
        }
        if model.isSinglePump && runStatus == .idle && freeSessionMode == .flow {
            freeSessionMode = .pressure
        }
    }

    private func resolveModelBeforeConnecting(peripheralID: UUID) {
        let dev = discovered.first(where: { $0.id == peripheralID })
        let name = dev?.name ?? lastKnownNameByID[peripheralID] ?? ""
        let uuidKey = "uuid:" + peripheralID.uuidString
        let devKey = WendougeeMachineMemory.deviceKey(peripheralID: peripheralID.uuidString, name: name)
        var model: WendougeeMachineModel = .dataS
        var uncertain = false
        if let m = sessionModelChoices[uuidKey] ?? sessionModelChoices[devKey] {
            model = m
        } else if let m = WendougeeMachineMemory.rememberedModel(forKey: devKey) ?? WendougeeMachineMemory.rememberedModel(forKey: uuidKey) {
            model = m
        } else if let m = WendougeeMachineModel.infer(explicitFrom: name) {
            model = m
        } else {
            let s = WendougeeMachineModel.suggested(peripheralID: peripheralID.uuidString, name: name, rememberedRaw: nil)
            model = s.model
            uncertain = s.isUncertain
            if uncertain {
                let last = WendougeeMachineMemory.lastModel()
                if last.isLita { model = last }
            }
        }
        applyActiveModel(model, uncertain: uncertain)
        currentConnectedDeviceKey = devKey
        WendougeeMachineMemory.saveLastModel(model)
        if uncertain && !isMockMode {
            onModelNotice?("广播名未区分 DATA/LITA，本次先按 \(model.displayName) 识别；如不对请在「设置 → 当前机型」改一次，之后会自动记住")
        }
        log("联合版机型识别：\(model.displayName)（\(uncertain ? "默认推测，可手动纠正" : "已确认")）")
    }

    @Published var autoReconnect = true
    @Published var waterSupplyMode = "tank"

    // 自由手控实时会话状态（萃取中滑动变压/变流）
    @Published var freeSessionMode: StagePriority = .pressure
    @Published var freeTargetPressure: Double = 0.0
    @Published var freeTargetFlow: Double = 0.0

    // MARK: 双目标限幅（手滑限幅 + 托管曲线共用同一套 Core 外环）
    @Published var freeLimitEnabled: Bool = UserDefaults.standard.bool(forKey: "opendata.freeLimit.enabled") {
        didSet {
            UserDefaults.standard.set(freeLimitEnabled, forKey: "opendata.freeLimit.enabled")
            if freeLimitEnabled {
                if activeHostProfile == nil, runStatus == .freeVariable { kickManualLimitWorker() }
            } else {
                stopManualLimitWorker(restoreUserTarget: true)
            }
        }
    }
    @Published var freeFlowLimitMlS: Double = UserDefaults.standard.object(forKey: "opendata.freeLimit.flowMlS") as? Double ?? 3.0 {
        didSet { UserDefaults.standard.set(freeFlowLimitMlS, forKey: "opendata.freeLimit.flowMlS") }
    }
    @Published var freePressureLimitBar: Double = UserDefaults.standard.object(forKey: "opendata.freeLimit.pressureBar") as? Double ?? 9.0 {
        didSet { UserDefaults.standard.set(freePressureLimitBar, forKey: "opendata.freeLimit.pressureBar") }
    }
    @Published private(set) var estimatedFlowMlS: Double = 0
    @Published private(set) var isManualLimitRunning: Bool = false
    @Published private(set) var limitEngagedNow: Bool = false
    @Published private(set) var activeHostProfile: BrewProfile?
    @Published private(set) var hostCurvePrimary: StagePriority = .pressure
    @Published private(set) var hostCurveDesiredMain: Double = 0
    @Published private(set) var hostCurveCommandedMain: Double = 0
    @Published private(set) var hostCurveActiveLimit: Double = 0
    @Published private(set) var hostCurveActiveStageIndex: Int = 0
    @Published private(set) var hostCurveStageYieldG: Double = 0
    @Published private(set) var hostCurveStagePumpElapsedS: Double = 0
    @Published private(set) var hostCurveStatusNote: String = ""

    var isHostCurveActive: Bool { activeHostProfile != nil }

    var onDualLimitSafetyStop: ((String) -> Void)?
    /// 停止/回滚失败的纯告警回调：只响铃、提示与记日志，绝不据此自动重发 toggle 脉冲（杜绝乒乓启停循环）。
    var onStopFailureNotice: ((String) -> Void)?
    var scaleSnapshotProvider: (() -> (hasFresh: Bool, weightG: Double))?
    var preDripCompensationProvider: (() -> Double)?
    var userMaxPressureProvider: (() -> Double)?

    private var flowEstimator = PumpFlowEstimator(windowSec: 0.7, minSpanSec: 0.25)
    private var manualLimitTask: Task<Void, Never>?
    private var manualLimitController = DualLimitController(mode: .pressure, maxPressureBar: 10, maxFlowMlS: ProfileCompiler.defaultMaxFlowMlS)
    private var manualLimitLastSentVals: [Int]?
    private var manualLimitConsecutiveFails: Int = 0
    private var hostCurveTask: Task<Void, Never>?
    private var hostCurveGeneration: Int = 0
    private var lastBackgroundTelemetryAt: Date = .distantPast
    private var lastHostStatusRefreshAt: Date = .distantPast
    @Published var isFreeModeTransitioning: Bool = false
    /// 切入自由模式/切维度过渡前的机身运行状态快照（与 isFreeModeTransitioning 同事务读写，供 UI 保持会话连续不闪）
    private(set) var preFreeTransitionStatus: MachineRunStatus = .idle
    @Published var lastFreeTargetSentAt: Date? = nil

    private var freeTransitionToken = UUID()
    private var stopGeneration = 0
    private var activeStopTask: Task<Void, Error>? = nil
    private var cleaningRestoreTask: Task<Void, Never>?
    private var pendingCleanRegs: [Int]?
    private var pendingLiveFreeTarget: (mode: StagePriority, target: Double)? = nil
    private var liveFreeWorkerRunning = false
    private var liveFreeTimerTask: Task<Void, Never>? = nil
    private var liveFreeLastSentValues: [Int]? = nil
    private var liveFreeConsecutiveFailures = 0

    var onLastPeripheral: ((UUID?) -> Void)?
    var onPreferenceChange: (() -> Void)?

    var isSupplyMode: Bool { waterSupplyMode == "supply" }
    var effectiveErrorCode: Int { WaterSupplyLogic.effectiveErrorCode(telemetry.errorCode, supplyModeRaw: waterSupplyMode) }
    var visibleAlarmText: String? {
        guard effectiveErrorCode != 0 else { return nil }
        return telemetry.errorText
    }

    var effectiveFormat: ProfileFormat {
        // DATA-S 尊重用户覆盖并按固件判断；LITA 全系强制 Legacy（GeeFlow WendougeeProfileFormat 一致）
        return capabilities.profileFormat(overrideRaw: formatOverride)
    }

    private let ble = WendougeeBLETransport()
    private var userInitiatedDisconnect = false
    private var lastPeripheralID: UUID?
    // MARK: - #363 BLE 下行卡死 3 步自恢复
    var onLinkRecoveryWindowChanged: ((TimeInterval?) -> Void)?
    @Published private(set) var linkRecoveryStage: Int = 0
    private var consecutiveCommFailures: Int = 0
    private var linkRecoveryTask: Task<Void, Never>? = nil

    private var modbusStream = ModbusStreamReassembler()
    private var controlStream = ControlFrameStream()
    private var pollTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var coldReconnectWatchdogTask: Task<Void, Never>?
    private var cacheMissRecoveryWork: DispatchWorkItem?
    /// 咖啡机开始扫描/连接/自动重连时通知 AppModel，让电子秤后台自动连接立即让路，避免多 central 抢占蓝牙调度。
    var onMachineBLEPriorityNeeded: (() -> Void)?

    /// 咖啡机当前是否处于扫描或连接/握手活跃期（供电子秤后台自动重连持续让路判断）。
    var isMachineLinkBusyForBlePriority: Bool {
        if isMockMode { return false }
        return isScanning || ble.isLinkInProgress || ble.hasPendingBleWork || (isConnected && !isReady)
    }
    private var pollCounter = 0
    private var telemetryWordCount = WDG.telemetryCount
    private var initFailureAttempts = 0
    private var pendingScanMatchKey: String? = nil
    private var mockCleaningEndAt: Date? = nil

    private struct PendingCommand {
        let id: UUID
        let request: Data
        let expectedFC: UInt8
        let timeout: TimeInterval
        var retriesLeft: Int
        let label: String
        let continuation: CheckedContinuation<Data, Error>
        let priorityFirst: Bool
        var isPulseStep: Bool = false
        var isBackgroundPoll: Bool = false
        var isSafetyStop: Bool = false
        var abortRetries: Bool = false
        /// DATA-S 停止专用世代号：0 表示普通命令（或 OFF 释放帧，永不过期）；非 0 时若与当前 dataStopEpoch 不符则绝不派发
        var dataStopEpoch: Int = 0
    }
    private var dataStopEpoch: Int = 0
    private var lastDataStopPulseAt: Date? = nil
    private var lastDataStopPulseCoil: Int = 0
    private var lastFreeRunStatusAt: Date = .distantPast
    private var lastDataPumpCoil: Int = WDG.coilProfileToggle
    private var commandQueue: [PendingCommand] = []
    private var activeCommand: PendingCommand?
    private var activeTimeoutTask: Task<Void, Never>?

    // Mock 仿真内部状态
    private var mockLoopTask: Task<Void, Never>?
    private var mockBrewStart: Date?
    private var mockActiveProfile: BrewProfile = BrewProfile.presets[0]
    private var mockFinishOverride: (kind: FinishKind, value: Double)?
    private var mockScaleWeightG = 0.0
    private var mockScaleBaselineAtBrew = 0.0
    private var mockPressure = 0.0
    private var mockFlow = 0.0
    private var mockBrewTemp = 92.0
    private var mockSteamTemp = 124.0
    private var mockVolume = 0.0
    private var mockLastWeightRate = 0.0
    private var mockErrorCode = 0

    init() {
        wireTransport()
        startMockTimer()
    }

    var isBrewingLikeState: Bool {
        if dataResidualStopLatched && !machineModel.isLita { return false }
        // 残压（热膨胀保压 / 传感器零漂）绝不等于正在萃取：只看运行状态线圈、切维度过渡或 App 托管激活
        if isFreeModeTransitioning || isHostCurveActive || litaFreeSessionLive { return true }
        switch runStatus {
        case .profile, .manual, .freeVariable: return true
        default: return false
        }
    }

    var telemetryAgeSeconds: TimeInterval { Date().timeIntervalSince(telemetry.receivedAt) }

    private func wireTransport() {
        ble.onCentralState = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                self.centralStateText = self.ble.stateDescription
                switch state {
                case .poweredOn:
                    // 蓝牙恢复已开启：自动清除残留的过渡态横幅（如「蓝牙初始化中」），业务报警绝不清除
                    if BleConnectionPolicy.isTransientBleBanner(self.errorBanner) {
                        self.errorBanner = nil
                    }
                    self.isScanning = self.ble.isScanning || self.ble.hasPendingBleWork
                case .poweredOff, .unauthorized, .unsupported:
                    self.isScanning = false
                    self.stopScan()
                default:
                    // .unknown / .resetting 不调用 stopScan，避免清掉正在排队的扫描意图
                    self.isScanning = self.ble.isScanning || self.ble.hasPendingBleWork
                }
            }
        }
        ble.onDiscovered = { [weak self] d in
            Task { @MainActor in
                guard let self else { return }
                self.lastKnownNameByID[d.id] = d.name
                if let idx = self.discovered.firstIndex(where: { $0.id == d.id }) {
                    self.discovered[idx] = d
                } else {
                    self.discovered.insert(d, at: 0)
                }
                self.discovered.sort { ($0.isLikelyData ? 0 : 1, -$0.rssi) < ($1.isLikelyData ? 0 : 1, -$1.rssi) }
                // 重连兜底：UUID 缓存失效时按广播名/MAC 后缀找回同一台机器
                let mac = UserDefaults.standard.string(forKey: "opendata.lastMachineMAC") ?? ""
                if (self.pendingScanMatchKey != nil || !mac.isEmpty), !self.isConnected, !self.ble.isLinkInProgress, !self.userInitiatedDisconnect, self.isScanning {
                    if BleConnectionPolicy.matchesReconnectTarget(discoveredName: d.name, targetName: self.pendingScanMatchKey ?? "", targetMAC: mac) {
                        self.log("扫描已找回目标机器 \(d.name)，自动重连")
                        self.pendingScanMatchKey = nil
                        self.ble.stopScan()
                        self.connect(peripheralID: d.id, keepTargetMatch: true)
                    }
                }
            }
        }
        ble.onScanningChanged = { [weak self] scanning in
            Task { @MainActor in self?.isScanning = scanning }
        }
        ble.onConnected = { [weak self] id, name in
            Task { @MainActor in
                guard let self else { return }
                self.isConnected = true
                self.isReady = false
                self.peripheralUUID = id
                self.lastPeripheralID = id
                self.connectedDeviceName = name
                self.lastUploadVerified = false
                self.errorBanner = nil
                self.onLastPeripheral?(id)
                self.log("GATT 已连接 \(name)，发现特征…")
            }
        }
        ble.onDisconnected = { [weak self] id, error in
            Task { @MainActor in
                guard let self else { return }
                let wasConnected = self.isConnected
                self.failAllCommands(ModbusProtocolError.deviceNotReady("蓝牙连接已断开"))
                self.pollTask?.cancel()
                self.teardownDualLimitTasksOnDisconnect()
                // 意外断线必须清理瞬态会话状态，否则重连后 litaFreeSessionLive/isFreeModeTransitioning 残留会锁死手滑与停止
                self.litaFreeSessionLive = false
                self.isFreeModeTransitioning = false
                self.preFreeTransitionStatus = .idle
                self.freeTransitionToken = UUID()
                self.pendingLiveFreeTarget = nil
                self.liveFreeTimerTask?.cancel()
                self.liveFreeTimerTask = nil
                self.hotWaterDispensing = false
                self.dataResidualStopLatched = false
                self.pulseGateActive = false
                self.litaPulseBusy = false
                self.litaIdleWatchdog.reset()
                self.litaSessionIdleStopTicks = 0
                self.litaIdleFirstShotClockS = nil
                self.litaIdleClearTicks = 0
                self.litaReg15BeforeFreeSession = nil
                self.isConnected = false
                self.isReady = false
                self.runStatus = .unknown
                if !self.isMockMode { self.connectedDeviceName = "未连接咖啡机" }
                self.log("蓝牙断开 \(id.uuidString.prefix(8)) \(error?.localizedDescription ?? "")")
                if !self.isMockMode && (wasConnected || !self.isReady) && !self.userInitiatedDisconnect && self.autoReconnect {
                    self.scheduleReconnect(id: id)
                }
            }
        }
        ble.onReady = { [weak self] id in
            Task { @MainActor in await self?.initializeAfterGATTReady() }
        }
        ble.onModbusData = { [weak self] data in
            Task { @MainActor in self?.handleModbusData(data) }
        }
        ble.onControlData = { [weak self] data in
            Task { @MainActor in self?.handleControlData(data) }
        }
        ble.onError = { [weak self] msg in
            Task { @MainActor in
                guard let self else { return }
                self.log("BLE: \(msg)")
                self.isScanning = self.ble.isScanning || (self.ble.hasPendingBleWork && self.ble.isPoweredOn)
                if !self.isReady { self.errorBanner = msg }
            }
        }
        ble.onConnectTargetUnavailable = { [weak self] id in
            Task { @MainActor in
                guard let self, !self.userInitiatedDisconnect, !self.isMockMode else { return }
                self.log("系统外设缓存未命中 \(id.uuidString.prefix(8))，自动转广播扫描按名称/MAC 找回")
                self.beginBroadcastRecoveryForTarget()
            }
        }
    }

    /// 缓存 UUID 直连失败后按上次广播名/MAC 自动广播找回（不写死系统缓存错误横幅）。
    private func beginBroadcastRecoveryForTarget() {
        let savedName = UserDefaults.standard.string(forKey: "opendata.lastMachineName") ?? ""
        pendingScanMatchKey = savedName.isEmpty ? nil : savedName
        if !BleConnectionPolicy.isTransientBleBanner(errorBanner) && errorBanner != nil {
            // 保留真实业务错误
        } else {
            errorBanner = "正在扫描找回上次的咖啡机…"
        }
        ble.startScan()
        isScanning = ble.isScanning || ble.hasPendingBleWork
        cacheMissRecoveryWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard !self.isConnected, !self.ble.isLinkInProgress, !self.userInitiatedDisconnect else { return }
            self.ble.stopScan()
            self.isScanning = false
            self.pendingScanMatchKey = nil
            self.errorBanner = "暂未通过广播找到上次的咖啡机：请确认机器已开机并靠近手机，然后点「连接」手动选择"
        }
        cacheMissRecoveryWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 18.0, execute: item)
    }

    func log(_ message: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss.SSS"
        logs.insert("\(fmt.string(from: Date())) \(message)", at: 0)
        if logs.count > 300 { logs.removeLast(logs.count - 300) }
    }

    private func appendTelemetryTimelineSample() {
        let now = Date()
        let t = telemetry
        let active = !isMockMode && (abs(t.pressureBar) > 0.25 || t.flowMlS > 0.2 || t.elapsedSeconds > 0.2 || t.volumeMl > 0.5)
        let minInterval: TimeInterval = active ? 0.35 : 3.0
        guard now.timeIntervalSince(lastTimelineSampleAt) >= minInterval else { return }
        lastTimelineSampleAt = now
        let line = String(format: "%@ 温%.1f℃ 压%.2fbar 流%.2f 水%.0fmL 秤%.1fg 钟%.1fs 警%d",
                          timelineFmt.string(from: now), t.brewTempC, t.pressureBar, t.flowMlS, t.volumeMl, t.weightG, t.elapsedSeconds, t.errorCode)
        telemetryTimeline.append(line)
        if telemetryTimeline.count > 180 { telemetryTimeline.removeFirst(telemetryTimeline.count - 180) }
    }

    private func recordStartAttempt(entry: String, profileSummary: String, ok: Bool, detail: String) {
        let clean = detail.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        StartAttemptStore.append(StartAttemptRecord(timeISO: f.string(from: Date()), entry: entry,
                                                    profileSummary: profileSummary, ok: ok, detail: clean))
        if !ok {
            log("【启动未成功·\(entry)】\(profileSummary) → \(clean)")
        }
    }

    /// 工作台「没抛异常但整杯判为未出水」路径调用，确保假完成也落进持久化诊断记录。
    func noteSilentNoBrew(_ reason: String) {
        recordStartAttempt(entry: "工作台未出水判定", profileSummary: "页面显示「启动未出水」但未抛异常", ok: false,
                           detail: "\(reason) ｜ 遥测: 水温\(telemetry.brewTempC)℃ 压\(telemetry.pressureBar)bar 泵水\(telemetry.volumeMl)mL 秤\(telemetry.weightG)g 钟\(telemetry.elapsedSeconds)s 警\(telemetry.errorCode)")
    }

    func exportDiagnostics() async throws -> URL {
        // 先快照纯内存环形缓冲与遥测时间线，避免本次导出补读的指令混进「客户失败现场」
        let traceSnapshot = modbusTrace.lines()
        let timelineSnapshot = telemetryTimeline
        let recentAttempts = StartAttemptStore.load()
        let lastFailOrLast = recentAttempts.last(where: { !$0.ok }) ?? recentAttempts.last
        let lastSummaryForTriage = lastFailOrLast?.detail ?? lastLITAStartDiagnostics

        // 导出瞬间实时只读寄存器（仅在已连接且不在脉冲点动独占窗口内执行；每帧 0.3s 硬超时、不重试）
        let canReadLive = isConnected && !isMockMode && !pulseGateActive
        let rFw: Int? = canReadLive ? (try? await readSingleRegister(WDG.firmwareRegister, timeout: 0.3, allowRetry: false)) : nil
        let r15: Int? = canReadLive ? (try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.3, allowRetry: false)) : nil
        let r1465: Int? = canReadLive ? (try? await readSingleRegister(1465, timeout: 0.3, allowRetry: false)) : nil
        let r1406: Int? = canReadLive ? (try? await readSingleRegister(1406, timeout: 0.3, allowRetry: false)) : nil
        let r17: Int? = canReadLive ? (try? await readSingleRegister(17, timeout: 0.3, allowRetry: false)) : nil
        let r19: Int? = canReadLive ? (try? await readSingleRegister(19, timeout: 0.3, allowRetry: false)) : nil
        let r14: Int? = canReadLive ? (try? await readSingleRegister(14, timeout: 0.3, allowRetry: false)) : nil
        let r9: Int? = canReadLive ? (try? await readSingleRegister(WDG.regBrewTemp, timeout: 0.3, allowRetry: false)) : nil

        let effectiveFw = rFw ?? firmwareVersion
        var ti = NoBrewTriageInput()
        ti.isConnected = isConnected
        ti.isReady = isReady
        ti.machineModelRaw = String(describing: machineModel)
        ti.machineDisplayName = machineModel.displayName
        ti.isLitaModel = (machineModel != .dataS)
        ti.isSinglePump = !capabilities.supportsFlowControl
        ti.modelIsUncertain = modelIsUncertain
        ti.deviceName = connectedDeviceName
        ti.firmware = effectiveFw
        ti.effectiveFormatDesc = effectiveFormat.label
        ti.reg15 = r15
        ti.mode1465 = r1465
        ti.alarm1406 = r1406
        ti.mTimeReg17 = r17
        ti.mPressReg19 = r19
        ti.standbyTempReg14 = r14
        ti.brewTempC = telemetry.brewTempC
        ti.brewTargetC = config.brewTempTarget
        ti.boilerEnabled = config.brewBoilerEnabled
        ti.uploadSummary = "lastUploadVerified=\(lastUploadVerified)"
        ti.lastStartSummary = lastSummaryForTriage

        let advice = NoBrewTriage.evaluate(ti)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let fileTs = DateFormatter()
        fileTs.dateFormat = "yyyyMMdd-HHmmss"
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let savedName = UserDefaults.standard.string(forKey: "opendata.lastMachineName") ?? ""
        func optInt(_ v: Int?) -> String { v.map(String.init) ?? "未读到(nil)" }

        var lines: [String] = []
        lines.append("==================== OpenDATA「不出水」专项诊断报告 ====================")
        lines.append("生成时间: \(df.string(from: Date()))    App 版本: \(ver) (\(build))")
        lines.append("平台: iOS / OpenDATA（温豆季联合版）")
        lines.append("")
        lines.append("【一、自动初步判读（按命中线索列出，最终请结合下文原始数据核对）】")
        for a in advice { lines.append("• " + a) }
        lines.append("")
        lines.append("【二、连接与机型识别（优先排查 LITA 被识别成 DATA-S / 固件格式不符）】")
        lines.append("当前机型: \(machineModel.displayName)（\(String(describing: machineModel))）  modelIsUncertain=\(modelIsUncertain)")
        lines.append("isLitaModel=\(machineModel != .dataS)  supportsFlowControl=\(capabilities.supportsFlowControl)")
        lines.append("当前连接广播名 connectedDeviceName: \(connectedDeviceName)")
        lines.append("记忆的上次机型名 lastMachineName: \(savedName.isEmpty ? "无" : savedName)")
        lines.append("isConnected=\(isConnected)  isReady=\(isReady)  isMockMode=\(isMockMode)  rssi=\(rssi)")
        lines.append("固件版本: \(effectiveFw.map(String.init) ?? "未知")  生效曲线格式: \(effectiveFormat.label)")
        lines.append("上传验证状态 lastUploadVerified=\(lastUploadVerified)  最近上传曲线ID=\(lastUploadedProfileID.map { $0.uuidString } ?? "无")")
        lines.append("")
        lines.append("【三、关键寄存器实时只读回执（导出瞬间读取，0.3s 超时未回标 nil）与配置/遥测】")
        lines.append("fw(1441)=\(optInt(rFw))  reg15=\(optInt(r15))（上次 reg15 写入记录：\(litaLastReg15WriteNote)）")
        lines.append("m1465=\(optInt(r1465))  alarm1406=\(optInt(r1406))  reg17(M档时间,0.1s)=\(optInt(r17))  reg19(M档压力,0.1bar)=\(optInt(r19))")
        lines.append("reg14(待机温)=\(optInt(r14))  reg9(冲泡设定温)=\(optInt(r9))")
        lines.append("config: \(config)")
        lines.append("telemetry: brewTempC=\(telemetry.brewTempC) steamTempC=\(telemetry.steamTempC) pressureBar=\(telemetry.pressureBar) flowMlS=\(telemetry.flowMlS) volumeMl=\(telemetry.volumeMl) weightG=\(telemetry.weightG) elapsedSeconds=\(telemetry.elapsedSeconds) shotTimeS=\(telemetry.shotTimeS) errorCode=\(telemetry.errorCode)")
        lines.append("weightSource=\(weightSource.rawValue)  connectedScaleName=\(connectedScaleName ?? "未连")  errorBanner=\(errorBanner ?? "无")")
        lines.append("")
        lines.append("【四、最近一次 LITA 启动确认快照 lastLITAStartDiagnostics（脉冲宽度/钟/压峰/模式）】")
        lines.append(lastLITAStartDiagnostics.isEmpty ? "（空：本次 App 运行期间尚无进入脉冲确认失败阶段的记录，请看第五节最近启动尝试详情）" : lastLITAStartDiagnostics)
        lines.append("")
        lines.append("【五、最近启动尝试记录（最新在最前，最多 10 条；持久化保存，重启 App 不丢）】")
        if recentAttempts.isEmpty {
            lines.append("（暂无记录：请让客户先复现一次「不出水」，等提示或 15 秒后再导出）")
        } else {
            for (idx, rec) in recentAttempts.reversed().enumerated() {
                lines.append("#\(idx + 1) [\(rec.timeISO)] [\(rec.entry)] [\(rec.ok ? "启动握手通过" : "未成功")] \(rec.profileSummary)\n     详情: \(rec.detail)")
            }
        }
        lines.append("")
        lines.append("【六、遥测时间线（最近 \(timelineSnapshot.count) 点，纯内存节流采样，无额外蓝牙读；运行/有压力时每 0.35s 一条，待机每 3s 一条）】")
        if timelineSnapshot.isEmpty { lines.append("（空：连接并轮询遥测后自动产生）") }
        for s in timelineSnapshot { lines.append(s) }
        lines.append("")
        lines.append("【七、Modbus 关键收发追踪（最近 \(traceSnapshot.count) 行，纯内存环形缓冲；已滤除后台常规遥测轮询，保留启动探针/表头段表写入回读/150/157 脉冲步）】")
        lines.append("阅读方法：重点看失败发生时间点附近最后几组 TX → / RX ←。TX 后只有 TIMEOUT-RETRY 和 FAIL 而没有 RX ← 即为机身未回应该指令。")
        for s in traceSnapshot { lines.append(s) }
        lines.append("")
        lines.append("【八、通信与操作日志（最近 \(min(250, logs.count)) 条，时间正序）】")
        for s in Array(logs.prefix(250)).reversed() { lines.append(s) }

        let text = lines.joined(separator: "\n")
        let fileName = "OpenDATA-不出水诊断-\(fileTs.string(from: Date())).txt"
        return try LocalStore.writeTemp(Data(text.utf8), filename: fileName)
    }

    // MARK: - 连接与扫描

    func startScan(expanded: Bool = false) {
        userInitiatedDisconnect = false
        reconnectTask?.cancel()
        coldReconnectWatchdogTask?.cancel()
        cacheMissRecoveryWork?.cancel()
        pendingScanMatchKey = nil
        if BleConnectionPolicy.isTransientBleBanner(errorBanner) {
            errorBanner = nil
        }
        if isMockMode {
            startMockSimulation()
            return
        }
        onMachineBLEPriorityNeeded?()
        discovered.removeAll()
        ble.startScan()
        isScanning = ble.isScanning || ble.hasPendingBleWork
        log("开始全量扫描温豆季咖啡机（识别 WDG_Data_ / Wendougee / LITA 广播名）")
    }

    func stopScan() {
        ble.stopScan()
        isScanning = false
    }

    func connect(peripheralID: UUID, keepTargetMatch: Bool = false) {
        resolveModelBeforeConnecting(peripheralID: peripheralID)
        userInitiatedDisconnect = false
        reconnectTask?.cancel()
        coldReconnectWatchdogTask?.cancel()
        cacheMissRecoveryWork?.cancel()
        if !keepTargetMatch { pendingScanMatchKey = nil }
        initFailureAttempts = 0
        if isMockMode { setMockMode(false) }
        lastPeripheralID = peripheralID
        onLastPeripheral?(peripheralID)
        if let name = discovered.first(where: { $0.id == peripheralID })?.name ?? lastKnownNameByID[peripheralID] {
            UserDefaults.standard.set(name, forKey: "opendata.lastMachineName")
            if let mac = WendougeeDiscovery.macSuffix(name) {
                UserDefaults.standard.set(mac, forKey: "opendata.lastMachineMAC")
            }
        }
        isConnected = false
        isReady = false
        isScanning = false
        errorBanner = nil
        statusCoilReadMode = 0
        lastLoggedStatusCoilMode = -1
        onMachineBLEPriorityNeeded?()
        log("正在连接 \(peripheralID.uuidString.prefix(8))…")
        ble.connect(id: peripheralID)
        isScanning = ble.isScanning
    }

    /// 是否因用户主动点「断开」而暂时抑制自动连接（只读给 App 生命周期恢复判断用）。
    var isAutoConnectSuppressedByUser: Bool { userInitiatedDisconnect }

    func reconnectLast(savedIDString: String) {
        guard !isMockMode else { startMockSimulation(); return }
        // 幂等守卫：已连接/已就绪/正在 GATT 连接/已有排队任务时绝不重入，绝不把正在进行的握手拆掉重来。
        guard BleConnectionPolicy.shouldStartAutoConnect(
            isConnected: isConnected,
            isReady: isReady,
            linkInProgress: ble.isLinkInProgress,
            hasPendingWork: ble.hasPendingBleWork,
            autoReconnect: autoReconnect
        ) else {
            log("自动连接已在进行或已就绪，跳过重复触发")
            return
        }
        userInitiatedDisconnect = false
        onMachineBLEPriorityNeeded?()
        let savedName = UserDefaults.standard.string(forKey: "opendata.lastMachineName") ?? ""
        pendingScanMatchKey = savedName.isEmpty ? nil : savedName
        coldReconnectWatchdogTask?.cancel()
        let candidate = lastPeripheralID?.uuidString ?? savedIDString
        if let id = UUID(uuidString: candidate), !savedIDString.isEmpty {
            connect(peripheralID: id, keepTargetMatch: true)
        } else {
            pendingScanMatchKey = savedName.isEmpty ? nil : savedName
            ble.startScan()
            isScanning = ble.isScanning || ble.hasPendingBleWork
        }
        // 冷启动找回兜底：5 秒时若还没进入 GATT 链路（系统缓存慢或失效、蓝牙慢就绪），立即开广播按名称/MAC 找回。
        // 若已进入 GATT 链路（ble.isLinkInProgress == true）则安静等待；一旦卡住，传输层 25s/20s 超时已改为保证触发
        // onDisconnected，自动进入 scheduleReconnect 按广播名/MAC + UUID 多轮退避重连，不会再永久卡死只能手动点连接。
        coldReconnectWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, !Task.isCancelled, !self.userInitiatedDisconnect, self.autoReconnect, !self.isMockMode else { return }
            guard !self.isReady, !self.isConnected else { return }
            guard !self.ble.isLinkInProgress else { return }
            self.log("冷启动 5 秒未进入连接链路，主动广播扫描按名称/MAC 找回")
            self.pendingScanMatchKey = savedName.isEmpty ? nil : savedName
            self.ble.startScan()
            self.isScanning = self.ble.isScanning || self.ble.hasPendingBleWork
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, !self.isConnected, !self.ble.isLinkInProgress, !self.userInitiatedDisconnect else { return }
            // 15 秒广播找回仍未命中：交给 scheduleReconnect 继续按退避自动重试，而不是彻底放弃等用户手动点。
            self.ble.stopScan()
            self.isScanning = false
            if !self.ble.hasPendingBleWork {
                if let targetUUID = UUID(uuidString: candidate) {
                    self.scheduleReconnect(id: targetUUID)
                } else {
                    self.pendingScanMatchKey = savedName.isEmpty ? nil : savedName
                    self.ble.startScan()
                    self.isScanning = self.ble.isScanning || self.ble.hasPendingBleWork
                }
            }
        }
    }

    /// 用户主动断开咖啡机连接：若机身仍在出水先做一次有界安全停泵（停止链内部有脉冲上限与落地窗口），随后立即断开 GATT 释放单连接通道给官方 App。
    /// disconnect() 内部会置 userInitiatedDisconnect=true 并取消自恢复与自动重连任务，手动断开后绝不自动抢回连接。
    func disconnectGracefullyForUser() async {
        if isConnected && !isMockMode {
            let running = (runStatus == .profile || runStatus == .manual || runStatus == .freeVariable || runStatus == .cleaning) || litaFreeSessionLive || activeHostProfile != nil
            if running {
                _ = try? await stopBrewing()
            }
        }
        disconnect()
    }

    func disconnect() {
        cancelLinkSelfRecovery()
        userInitiatedDisconnect = true
        coldReconnectWatchdogTask?.cancel()
        coldReconnectWatchdogTask = nil
        cacheMissRecoveryWork?.cancel()
        cacheMissRecoveryWork = nil
        pendingScanMatchKey = nil
        freeTransitionToken = UUID()
        isFreeModeTransitioning = false
        preFreeTransitionStatus = .idle
        pendingLiveFreeTarget = nil
        liveFreeTimerTask?.cancel()
        teardownDualLimitTasksOnDisconnect()
        reconnectTask?.cancel()
        pollTask?.cancel()
        failAllCommands(ModbusProtocolError.cancelled("用户断开连接"))
        ble.disconnect()
        isConnected = false
        isReady = false
        runStatus = .unknown
        hotWaterDispensing = false
        litaFreeSessionLive = false
        litaIdleClearTicks = 0
        litaSessionIdleStopTicks = 0
        litaIdleFirstShotClockS = nil
        litaIdleWatchdog.reset()
        litaReg15BeforeFreeSession = nil
        pulseGateActive = false
        litaPulseBusy = false
        if !isMockMode { connectedDeviceName = "未连接咖啡机" }
    }

    private func scheduleReconnect(id: UUID) {
        reconnectTask?.cancel()
        onMachineBLEPriorityNeeded?()
        reconnectTask = Task { [weak self] in
            for attempt in 1...BleConnectionPolicy.reconnectMaxAttempts {
                guard let self, !Task.isCancelled, !self.userInitiatedDisconnect, self.autoReconnect, !self.isMockMode, !(self.isConnected && self.isReady) else { return }
                self.log("自动重连第 \(attempt) 次")
                self.onMachineBLEPriorityNeeded?()
                let savedName = UserDefaults.standard.string(forKey: "opendata.lastMachineName") ?? ""
                self.pendingScanMatchKey = savedName.isEmpty ? nil : savedName

                // 有名称/MAC 线索时先短时扫描（最多 4s）定位当前真实广播 UUID，解决换证书/缓存清理后旧 UUID 失效；
                // 一旦 onDiscovered 自动匹配连上（ble.isLinkInProgress 变 true 或 reconnectTask 被手动 connect 取消），立即停扫转入看护。
                if !savedName.isEmpty || !(UserDefaults.standard.string(forKey: "opendata.lastMachineMAC") ?? "").isEmpty {
                    self.ble.startScan()
                    self.isScanning = self.ble.isScanning
                    for _ in 0..<8 {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        if Task.isCancelled || self.userInitiatedDisconnect || !self.autoReconnect {
                            self.ble.stopScan()
                            return
                        }
                        if self.isConnected || self.ble.isLinkInProgress { break }
                    }
                    self.ble.stopScan()
                    self.isScanning = false
                }
                if Task.isCancelled || self.userInitiatedDisconnect || !self.autoReconnect { return }

                // 仅在底层未处于连接/会话推进时才发起直连，绝不把刚匹配上的连接覆盖重发
                if !(self.isConnected && self.isReady) && !self.ble.isLinkInProgress {
                    self.ble.connect(id: id)
                }

                // 看护本轮尝试：遵守 reconnectMinHandshakeWindowSeconds（18s），绝不在旧版 4s 处打断握手
                var elapsed = 0.0
                while elapsed < 26.0 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled, !self.userInitiatedDisconnect, self.autoReconnect, !self.isMockMode else { return }
                    elapsed += 1.0
                    let step = BleConnectionPolicy.reconnectStep(
                        isConnected: self.isConnected,
                        isReady: self.isReady,
                        linkInProgress: self.ble.isLinkInProgress,
                        elapsedInAttempt: elapsed,
                        attempt: attempt,
                        maxAttempts: BleConnectionPolicy.reconnectMaxAttempts,
                        minWindow: BleConnectionPolicy.reconnectMinHandshakeWindowSeconds
                    )
                    if step == .done || step == .nextAttempt { break }
                }
                if self.isConnected && self.isReady {
                    self.pendingScanMatchKey = nil
                    return
                }
            }
            self?.pendingScanMatchKey = nil
        }
    }

    private func initializeAfterGATTReady() async {
        modbusStream.reset()
        controlStream.reset()
        // 对齐 GeeFlow sendInitCommands：先读核心配置区确认 Modbus 双向通，再读缺水开关/固件/语言帧，最后拉遥测。
        do {
            _ = try await refreshConfig(timeout: 2.5)
            // 关键握手已通过，下面辅助读取全部容错降级，不再因为某一步超时把整台机器卡成不可用。
            telemetryWordCount = WDG.telemetryCount
            if let w = try? await readSingleRegister(WDG.waterAlarmRegister, timeout: 1.2) {
                config.waterAlarmEnabled = (w == 1)
            }
            if isSupplyMode && config.waterAlarmEnabled {
                // 上水模式连接即核对 396，未关则补写 FC10=0，彻底落实「上水关闭缺水报警」
                try? await setWaterAlarmEnabled(false)
            }
            firmwareVersion = try? await readSingleRegister(WDG.firmwareRegister, timeout: 1.2)
            // 广播名无法判明机型（如通用 WDG_Data_XXXXXX）：绝不按固件版本号位数猜机型（新版 LITA 实测固件号为五位数 22419，与 DATA-S 18xxx 同区间重叠）。
            // 若机器实为 LITA 却按 DATA-S 协议运行，曲线会走 Packed 格式导致 LITA 拒绝执行——明确提示用户手动选定具体 LITA 型号。
            if modelIsUncertain && machineModel == .dataS {
                onNoticeMessage?("已连接，但广播名未标明机型，暂按 DATA-S 协议运行。若这台是 LITA，请先在设置里改选对应的 LITA 型号（BA / LA / BR / LR）再启动。")
                log("机型未确认（通用广播名）：暂按 DATA-S 协议初始化，已提示若本机为 LITA 请在设置手动选 LITA（BA/LA/BR/LR）")
            }
            if ble.hasControlChannel {
                ble.writeControl(FF55Codec.setLanguage)
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            _ = try? await readTelemetryNow()
            _ = try? await refreshStatusNow()
            isReady = true
            isConnected = true
            initFailureAttempts = 0
            errorBanner = nil
            coldReconnectWatchdogTask?.cancel()
            coldReconnectWatchdogTask = nil
            cacheMissRecoveryWork?.cancel()
            cacheMissRecoveryWork = nil
            pendingScanMatchKey = nil
            log("初始化完成：固件 \(firmwareVersion.map(String.init) ?? "未知")，曲线格式 \(effectiveFormat.label)，供水 \(isSupplyMode ? "上水(缺水报警关)" : "水箱")")
            startPollingLoop()
            if ble.hasControlChannel {
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    try? await self?.refreshAccessories()
                }
            }
        } catch {
            log("初始化核心配置读取失败：\(error.localizedDescription)")
            if !userInitiatedDisconnect && !isMockMode && initFailureAttempts < 2 {
                initFailureAttempts += 1
                errorBanner = "机器握手未响应，正在自动重试（\(initFailureAttempts)/2）…"
                ble.disconnect() // 触发断线回调进入 scheduleReconnect
            } else {
                userInitiatedDisconnect = true
                ble.disconnect()
                isConnected = false
                isReady = false
                errorBanner = "蓝牙已连上但机器未回复 Modbus 数据：请彻底退出温豆季官方 App（含后台卡片）后重连；若这台是 LITA 请在连接列表右侧胶囊先选准 LITA BA / LA / BR / LR 再连。"
            }
        }
    }

    func retryInitialization() async {
        guard isConnected, !isMockMode else { return }
        initFailureAttempts = 0
        isReady = false
        await initializeAfterGATTReady()
    }

    // MARK: - Modbus 队列（严格串行；动作脉冲绝不重试）

    private func runModbus(_ request: Data, expectedFC: UInt8, timeout: TimeInterval = 0.8,
                           allowRetry: Bool = true, label: String, priorityFirst: Bool = false,
                           isBackgroundPoll: Bool = false, isPulseStep: Bool = false,
                           safetyStop: Bool = false, dataStopEpoch: Int = 0) async throws -> Data {
        guard !isMockMode, isConnected else {
            if isMockMode { throw ModbusProtocolError.deviceNotReady("演示模式不走真实 Modbus") }
            throw ModbusProtocolError.deviceNotReady("机器未连接")
        }
        // 自由模式接管/切维度握手期间：非轮询类握手指令优先于后台轮询执行，且同优先级严格 FIFO 保持先后顺序不颠倒
        let effectivePriority = priorityFirst || safetyStop || (isFreeModeTransitioning && !isBackgroundPoll)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            var item = PendingCommand(id: UUID(), request: request, expectedFC: expectedFC,
                                      timeout: timeout, retriesLeft: allowRetry ? 2 : 0,
                                      label: label, continuation: cont, priorityFirst: effectivePriority,
                                      isPulseStep: isPulseStep, isBackgroundPoll: isBackgroundPoll)
            item.isSafetyStop = safetyStop
            item.dataStopEpoch = dataStopEpoch
            if safetyStop {
                if var cur = self.activeCommand, !cur.isPulseStep, !cur.isSafetyStop {
                    cur.abortRetries = true
                    self.activeCommand = cur
                }
                // 插到其它安全停止/脉冲步之后、全部普通命令之前，保持停止指令间 FIFO 且绝不排在慢读帧后
                let lastSafety = commandQueue.lastIndex(where: { $0.isSafetyStop || $0.isPulseStep })
                let insertAt = lastSafety.map { $0 + 1 } ?? 0
                commandQueue.insert(item, at: min(max(0, insertAt), commandQueue.count))
            } else {
                commandQueue.append(item)
            }
            pumpQueue()
        }
    }

    private func pumpQueue() {
        guard activeCommand == nil else { return }
        guard isConnected, !isMockMode else {
            failAllCommands(ModbusProtocolError.deviceNotReady("连接不可用"))
            return
        }
        // 跳过所有已过期的 DATA 停止脉冲帧（Swift 取消无法撤销已入队 continuation，必须在派发口硬拦截防旧停止重发 toggle）
        while !commandQueue.isEmpty {
            let staleIdx = commandQueue.firstIndex(where: { $0.dataStopEpoch != 0 && $0.dataStopEpoch != self.dataStopEpoch })
            guard let si = staleIdx else { break }
            let stale = commandQueue.remove(at: si)
            stale.continuation.resume(throwing: ModbusProtocolError.cancelled("过期停止命令已作废"))
        }
        guard !commandQueue.isEmpty else { return }
        // pulseGateActive 点动独占期间：只派发本次脉冲自己的 isPulseStep 帧（ON/OFF），其它轮询/1419 写入原地留在队里等脉冲结束，
        // 确保 ON echo 回来后下一帧绝不被非脉冲帧插队。非点动期（含全部 DATA-S 场景）挑帧逻辑与原版完全一致。
        let gatePulse = pulseGateActive || litaStartupSeqGate
        let pickIndex: Int? = gatePulse
            ? commandQueue.firstIndex(where: { $0.isPulseStep && ($0.dataStopEpoch == 0 || $0.dataStopEpoch == self.dataStopEpoch) })
            : (commandQueue.firstIndex(where: { $0.priorityFirst }) ?? 0)
        guard let idx = pickIndex, commandQueue.indices.contains(idx) else { return }
        let next = commandQueue.remove(at: idx)
        activeCommand = next
        if !next.isBackgroundPoll {
            modbusTrace.add("TX → " + (next.isPulseStep ? "[脉冲步] " : "") + ModbusFrameSummary.describe(next.request))
        }
        ble.writeModbus(next.request)
        armActiveTimeout()
    }

    private func armActiveTimeout() {
        activeTimeoutTask?.cancel()
        guard let item = activeCommand else { return }
        let id = item.id
        let nanos = UInt64(item.timeout * 1_000_000_000)
        activeTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.handleActiveTimeout(id: id)
        }
    }

    private func handleActiveTimeout(id: UUID) {
        guard var item = activeCommand, item.id == id else { return }
        if item.abortRetries && !item.isSafetyStop && !item.isPulseStep {
            completeActive(.failure(ModbusProtocolError.timeout("已让位于安全停止")))
            return
        }
        if item.retriesLeft > 0 {
            item.retriesLeft -= 1
            activeCommand = item
            log("Modbus 超时重试（\(item.label)）")
            if !item.isBackgroundPoll { modbusTrace.add("TIMEOUT-RETRY ← [\(item.label)] 120ms 后重发") }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let self, self.activeCommand?.id == id else { return }
                self.ble.writeModbus(item.request)
                self.armActiveTimeout()
            }
        } else {
            completeActive(.failure(ModbusProtocolError.timeout(item.label)))
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 160_000_000)
                self?.pumpQueue()
            }
        }
    }

    private func completeActive(_ result: Result<Data, Error>) {
        guard let item = activeCommand else { return }
        activeTimeoutTask?.cancel()
        activeCommand = nil
        switch result {
        case .success(let data):
            do {
                _ = try ModbusCodec.validateFrame(data)
                if !item.isBackgroundPoll {
                    modbusTrace.add("RX ← " + (item.isPulseStep ? "[脉冲步] " : "") + ModbusFrameSummary.describe(data))
                }
                item.continuation.resume(returning: data)
            } catch {
                // Modbus 异常帧（0x8x）属于机器明确拒绝，必须作为失败抛出，绝不能当写入成功
                modbusTrace.add("RX-ERR ← [\(item.label)] " + ModbusFrameSummary.describe(data) + " 原因=\(error.localizedDescription)")
                item.continuation.resume(throwing: error)
            }
        case .failure(let error):
            if !item.isBackgroundPoll {
                modbusTrace.add("FAIL ← [\(item.label)] \(error.localizedDescription)")
            }
            item.continuation.resume(throwing: error)
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000)
            self?.pumpQueue()
        }
    }

    private func failAllCommands(_ error: Error) {
        activeTimeoutTask?.cancel()
        if let active = activeCommand {
            activeCommand = nil
            active.continuation.resume(throwing: error)
        }
        let queued = commandQueue
        commandQueue.removeAll()
        for item in queued { item.continuation.resume(throwing: error) }
    }

    private func handleModbusData(_ data: Data) {
        let frames = modbusStream.push(data)
        if frames.isEmpty && !data.isEmpty && (activeCommand.map { !$0.isBackgroundPoll } ?? false) {
            let hex = data.prefix(40).map { String(format: "%02X", $0) }.joined(separator: " ")
            modbusTrace.add("RX-CHUNK 收到尚未凑成完整帧的字节 len=\(data.count) [\(hex)\(data.count > 40 ? "…" : "")]")
        }
        for frame in frames {
            // 精确脉冲 OFF 回执优先捕获并消费，避免落入后续 activeCommand 造成串包
            if let offReq = precisePulseExpectedOff,
               ModbusCodec.matchesResponse(frame, request: offReq, expectedFC: 0x05) {
                precisePulseOffReceived = true
                continue
            }
            if let active = activeCommand,
               ModbusCodec.matchesResponse(frame, request: active.request, expectedFC: active.expectedFC) {
                // 157 精确启动脉冲关键：在收到 ON echo 的同一同步 BLE 回调栈内直发/精准定时发出 OFF，
                // 完全剔除「await continuation 唤醒 → MainActor 排队 → 再入 commandQueue」的 30~70ms 不确定延迟。
                // 实测机身端高电平 = ON echo 回程(~12~20ms) + 本地<1ms + h + OFF 去程(~12~20ms)，稳定落进官方短按窗。
                if let offToFire = precisePulseOffFrame {
                    precisePulseOffFrame = nil
                    precisePulseOffDispatched = true
                    precisePulseExpectedOff = offToFire
                    precisePulseOffReceived = false
                    let dMs = precisePulseOffDelayMs
                    let token = precisePulseToken
                    if dMs <= 0 {
                        ble.writeModbus(offToFire)
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + Double(dMs) / 1000.0) { [weak self] in
                            guard let self, self.precisePulseToken == token else { return }
                            self.ble.writeModbus(offToFire)
                        }
                    }
                }
                completeActive(.success(frame))
            }
        }
    }

    private func readSingleRegister(_ address: Int, timeout: TimeInterval = 0.8, allowRetry: Bool = true) async throws -> Int {
        let req = try ModbusCodec.readHolding(address: address, count: 1)
        let resp = try await runModbus(req, expectedFC: 0x03, timeout: timeout, allowRetry: allowRetry, label: "读寄存器 \(address)")
        return try ModbusCodec.parseRegisters(resp, expectedCount: 1)[0]
    }

    private func writeSingle(_ address: Int, value: Int, timeout: TimeInterval = 0.8, allowRetry: Bool = true) async throws {
        let req = try ModbusCodec.writeRegister(address: address, value: value)
        _ = try await runModbus(req, expectedFC: 0x06, timeout: timeout, allowRetry: allowRetry, label: "写寄存器 \(address)=\(value)")
    }

    /// GeeFlow 对 396 缺水开关、17/19 手动定压参数、0/1/2 清洁参数均使用 FC10 写 1 个字（而非 FC06）。
    private func writeSingleFC10(_ address: Int, value: Int, timeout: TimeInterval = 1.0, allowRetry: Bool = true) async throws {
        let req = try ModbusCodec.writeRegisters(address: address, values: [value])
        _ = try await runModbus(req, expectedFC: 0x10, timeout: timeout, allowRetry: allowRetry, label: "FC10 写寄存器 \(address)=\(value)")
    }

    private func writeBlock(_ address: Int, values: [Int], timeout: TimeInterval = 0.85, allowRetry: Bool = true) async throws {
        let req = try ModbusCodec.writeRegisters(address: address, values: values)
        _ = try await runModbus(req, expectedFC: 0x10, timeout: timeout, allowRetry: allowRetry, label: "写寄存器块 \(address) (\(values.count)字)")
    }

    /// 固件 22419 实测部分保持寄存器 FC06 写入可能被忽略（此前水温 FC06 无效需 FC10，reg15 残留 4 写 0 后仍 4）。
    /// 先按官方字面帧 FC06 写并立即回读核验；不一致时用本机已验证生效的 FC10 单字兜底再回读。返回最终回读值（失败为 -1）。
    @discardableResult
    private func setLITAReg15Verified(_ value: Int) async -> Int {
        try? await writeSingle(WDG.regFreeVarPrepare, value: value, timeout: 0.4, allowRetry: false)
        var rb = (try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.35, allowRetry: false)) ?? -1
        if rb != value {
            try? await writeSingleFC10(WDG.regFreeVarPrepare, value: value, timeout: 0.45, allowRetry: false)
            rb = (try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.35, allowRetry: false)) ?? -1
        }
        litaLastReg15WriteNote = "写\(value)读\(rb)"
        return rb
    }

    private struct LITAStartupProbe {
        var clockRaw: Int
        var clockS: Double
        var errorCode: Int
        var pressureBar: Double
        var volumeMl: Double
        var status: MachineRunStatus?
    }

    /// LITA 启动窗口专用轻量探针：只读 1404 起 8 字（16 字节响应单包即达，替代 45 字节大包多分包丢片超时），
    /// 按需以 mode 2 分段（182+7 / 193+8）读运行线圈；低超时、不重试，超时立刻下一拍，杜绝把握手拖成十几秒。
    private func probeLITAStartup(withCoils: Bool = true) async -> LITAStartupProbe? {
        guard let req = try? ModbusCodec.readHolding(address: WDG.telemetryBase, count: 8) else { return nil }
        guard let resp = try? await runModbus(req, expectedFC: 0x03, timeout: 0.32, allowRetry: false,
                                              label: "LITA启动探针1404x8", priorityFirst: true, isBackgroundPoll: false, isPulseStep: false),
              let w = try? ModbusCodec.parseRegisters(resp, expectedCount: 8) else { return nil }
        let rawClock = w[1]
        let err = w[2]
        let pBar = Double(w[6]) / 10.0
        let vMl = Double(w[7])

        var st: MachineRunStatus? = nil
        if withCoils {
            let reqA = try? ModbusCodec.readCoils(address: 182, count: 7)
            let reqB = try? ModbusCodec.readCoils(address: 193, count: 8)
            var b0: UInt8? = nil
            var c193: UInt8? = nil
            if let reqA, let rA = try? await runModbus(reqA, expectedFC: 0x01, timeout: 0.24, allowRetry: false,
                                                       label: "探针C182", priorityFirst: true, isBackgroundPoll: false, isPulseStep: false) {
                b0 = (try? ModbusCodec.coilBytes(rA))?.first
            }
            if let reqB, let rB = try? await runModbus(reqB, expectedFC: 0x01, timeout: 0.24, allowRetry: false,
                                                       label: "探针C193", priorityFirst: true, isBackgroundPoll: false, isPulseStep: false) {
                c193 = (try? ModbusCodec.coilBytes(rB))?.first
            }
            if let b0v = b0, let c193v = c193 {
                st = ModbusCodec.parseRunStatusBytes(b0: Int(b0v), b1: (Int(c193v) & 0x01) << 3)
                lastLITACoilDebug = String(format: "A:%02X C193:%02X(M2)", Int(b0v), Int(c193v))
            }
        }

        if pBar > litaProbePeakPressure { litaProbePeakPressure = pBar }
        if rawClock > litaProbeMaxClockRaw { litaProbeMaxClockRaw = rawClock }
        if let st, st == .profile || st == .freeVariable || st == .manual { litaProbeSawRunCoil = true }
        return LITAStartupProbe(clockRaw: rawClock, clockS: Double(rawClock) / 10.0,
                                errorCode: err, pressureBar: pBar, volumeMl: vMl, status: st)
    }

    /// 补试下一档脉冲前确认「此刻机身确已停住」：间隔 200ms 连读两次轻量探针，要求 1405 原始值不动、水量不涨、残压 ≤4 bar、无报警。
    private func confirmLITASafeForNextAttempt() async -> Bool {
        guard let p1 = await probeLITAStartup(withCoils: true) else { return false }
        try? await Task.sleep(nanoseconds: 200_000_000)
        guard let p2 = await probeLITAStartup(withCoils: true) else { return false }
        return LITAControlPolicy.litaProbeConfirmedIdle(
            status: p2.status ?? p1.status ?? .unknown,
            prevClockRaw: p1.clockRaw, nowClockRaw: p2.clockRaw,
            prevVolumeMl: p1.volumeMl, nowVolumeMl: p2.volumeMl,
            pressureBar: p2.pressureBar, errorCode: p2.errorCode
        )
    }

    @discardableResult
    private func pulseCoil(_ coil: Int, overrideHoldMs: Int? = nil) async throws -> Bool {
        if usesLITAStageProtocol {
            return try await pulseLITACoilAtomic(coil, holdMs: LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: overrideHoldMs))
        }
        // 参考 GeeFlow ModbusSession.pulseCoil（DATA-S 实测）：ON 绝不重试，但即使按下超时/抛错也必须尝试 OFF 释放。
        // DATA-S 保持 v0.10.6 已验证的 100ms 原逻辑不变。
        let holdMs = LITAControlPolicy.coilHoldMs(isLita: false, overrideMs: overrideHoldMs)
        let onReq = try ModbusCodec.writeCoil(address: coil, on: true)
        let offReq = try ModbusCodec.writeCoil(address: coil, on: false)
        func release() async throws {
            do {
                _ = try await runModbus(offReq, expectedFC: 0x05, timeout: 1.0, allowRetry: false, label: "释放线圈 \(coil) OFF", priorityFirst: true)
            } catch {
                // OFF 写 0 非 toggle 幂等：直接补写一次原始释放帧，绝不把机身按键线圈卡在 ON
                self.ble.writeModbus(offReq)
                throw error
            }
        }
        do {
            _ = try await runModbus(onReq, expectedFC: 0x05, timeout: 1.0, allowRetry: false, label: "点动线圈 \(coil) ON")
            if holdMs > 0 {
                try? await Task.sleep(nanoseconds: UInt64(holdMs) * 1_000_000)
            }
        } catch {
            let pressError = error
            _ = try? await Task { @MainActor in try? await release() }.value
            throw pressError
        }
        try await release()
        return true
    }

    /// LITA 原子点动（对齐 exact-extract pressCoil 的不可分割队列操作 + GeeFlow ModbusSession.pulseCoil 等回执机制）：
    /// - ON 通过 runModbus 发 FC05 并严格等机身 FC05 回执（allowRetry=false，ON 绝不自动重发，防 toggle 误开/误停）；
    /// - 收到 ON 回执后保持 holdMs（0ms 即与 exact-extract/v0.10.6 真机验证一致），再发 OFF 并等 FC05 回执；
    /// - 全程 pulseGateActive=true 且只放行 isPulseStep 帧，保证 ON 与 OFF 之间绝不插入任何遥测读取或 1419 写入；
    /// - 修正 v0.10.12 盲写缺陷：不再 fire-and-forget 塞 BLE outbox 定时 35ms，避免两帧在同一个 BLE 连接间隔内背靠背到达 STM32 而完全看不到按键沿；
    /// - OFF 写 0x0000 为释放动作（不触发 toggle 边沿），超时重试安全；任何异常路径都兜底补发一次释放，绝不残留高电平。
    private func pulseLITACoilAtomic(_ coil: Int, holdMs: Int) async throws -> Bool {
        guard isConnected, !isMockMode else { throw ModbusProtocolError.deviceNotReady("机器未连接") }
        while litaPulseBusy {
            if Task.isCancelled { throw ModbusProtocolError.cancelled("点动已取消") }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        litaPulseBusy = true
        pulseGateActive = true
        defer {
            pulseGateActive = false
            litaPulseBusy = false
            pumpQueue()
        }

        // 清理理论上不存在的残留脉冲步（防 continuation 泄漏）
        let stalePulse = commandQueue.filter { $0.isPulseStep }
        commandQueue.removeAll { $0.isPulseStep }
        for item in stalePulse {
            item.continuation.resume(throwing: ModbusProtocolError.cancelled("清理残留脉冲步"))
        }

        // 等当前在途非脉冲命令自然收尾（pulseGateActive 已阻止 pumpQueue 派发后续非脉冲项）
        let waitStart = Date()
        while activeCommand != nil && Date().timeIntervalSince(waitStart) < 0.6 {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        let onReq = try ModbusCodec.writeCoil(address: coil, on: true)
        let offReq = try ModbusCodec.writeCoil(address: coil, on: false)
        let h = LITAControlPolicy.coilHoldMs(isLita: true, overrideMs: holdMs)

        func releaseAndWait() async throws {
            do {
                _ = try await runModbus(offReq, expectedFC: 0x05, timeout: 2.0, allowRetry: true,
                                        label: "释放线圈 \(coil) OFF", isPulseStep: true)
            } catch {
                // 幂等释放兜底（写 0000 不会启动机器），随后把错误如实抛出交由上层判断
                ble.writeModbus(offReq)
                throw error
            }
        }

        let onSentAt = Date()
        var onEchoAt = Date()
        do {
            _ = try await runModbus(onReq, expectedFC: 0x05, timeout: 0.45, allowRetry: false,
                                    label: "点动线圈 \(coil) ON", isPulseStep: true)
            onEchoAt = Date()
            if h > 0 {
                try? await Task.sleep(nanoseconds: UInt64(h) * 1_000_000)
            }
        } catch {
            let pressError = error
            litaLastPulseNote = String(format: "p%d:hold%d/ON未回执补OFF", coil, h)
            _ = try? await releaseAndWait()
            throw pressError
        }
        let echoGapMs = Date().timeIntervalSince(onEchoAt) * 1000.0
        try await releaseAndWait()
        let actualMs = Date().timeIntervalSince(onSentAt) * 1000.0
        litaLastPulseNote = String(format: "p%d:hold%d/gap%.0f/total%.0fms", coil, h, echoGapMs, actualMs)
        return true
    }

    // MARK: - 遥测、状态与轮询

    @discardableResult
    func readTelemetryNow() async throws -> MachineTelemetry {
        let req = try ModbusCodec.readHolding(address: WDG.telemetryBase, count: telemetryWordCount)
        let resp: Data
        do {
            resp = try await runModbus(req, expectedFC: 0x03, timeout: 0.5, allowRetry: false, label: "遥测 1404", isBackgroundPoll: true)
        } catch ModbusProtocolError.modbusException {
            // 若固件拒绝 20 字读而需要 22 字，自动切换一次并记忆
            let altCount = telemetryWordCount == 20 ? 22 : 20
            let altReq = try ModbusCodec.readHolding(address: WDG.telemetryBase, count: altCount)
            let altResp = try await runModbus(altReq, expectedFC: 0x03, timeout: 0.8, allowRetry: false, label: "遥测 1404 备选长度", isBackgroundPoll: true)
            let t = try ModbusCodec.parseTelemetry(altResp, weightSource: weightSource)
            telemetryWordCount = altCount
            telemetry = t
            lastPollAt = Date()
            recordFlowEstimatorSample(t)
            appendTelemetryTimelineSample()
            return t
        }
        let words = try ModbusCodec.parseRegisters(resp)
        telemetryWordCount = words.count
        let t = try ModbusCodec.parseTelemetry(resp, weightSource: weightSource)
        telemetry = t
        lastPollAt = Date()
        recordFlowEstimatorSample(t)
        appendTelemetryTimelineSample()
        return t
    }

    private var lastScaleStatusQueryAt: Date = .distantPast
    private var statusCoilReadMode: Int = 0
    private var lastLoggedStatusCoilMode: Int = -1
    private var lastLITAIdleConfigRefreshAt: Date = .distantPast
    @Published private(set) var isLITAHandshakeInFlight = false
    /// LITA 启动信道独占截止时刻：上传后脉冲与启动确认窗口内暂停 pollTask 的后台遥测/状态/参数/扫描轮询，结束后立即恢复。
    private var litaStartupQuietUntil: Date = .distantPast
    private var isLITAStartupQuiet: Bool {
        machineModel.isLita && Date() < litaStartupQuietUntil
    }
    private var litaLastPulseNote: String = "未发"
    private var litaLastReg15WriteNote: String = ""
    private var litaProbePeakPressure: Double = 0
    private var litaProbeMaxClockRaw: Int = -1
    private var litaProbeSawRunCoil: Bool = false
    /// LITA 上传前采集的机内计时/水量基线（用于首按 150 前零中间通信帧背靠背启动后的判活基准）
    private var litaPreUploadClockRaw: Int? = nil
    private var litaPreUploadClockS: Double? = nil
    private var litaPreUploadVolumeMl: Double? = nil
    private var litaPreUploadBaselineAt: Date = .distantPast

    /// 自由会话是否已被机身真实确认（区别于仅处于握手宽限可写 1419 的阶段）：UI 据此区分「启动确认中」与「停止自由萃取」。
    var isFreeSessionConfirmedLive: Bool {
        if !machineModel.isLita { return runStatus == .freeVariable }
        return runStatus == .freeVariable || (litaFreeSessionLive && !isLITAHandshakeInFlight)
    }

    @discardableResult
    func refreshStatusNow(isBackgroundPoll: Bool = false) async throws -> MachineRunStatus {
        let s = try await readRunStatusWithFallback(isBackgroundPoll: isBackgroundPoll)
        runStatus = s
        if usesLITAStageProtocol {
            // LITA 自由会话状态线圈可能稀疏报 .idle（部分固件 coil 193 稀疏），必须用「新鲜读取的 1405 计时 + 1411 水量」联合确认自停，
            // 绝不能拿旧缓存 telemetry.elapsedSeconds 跟它比（旧实现因此误清 litaFreeSessionLive，导致滑杆 1419 写入被静默丢弃而泵继续跑）。
            if s == .freeVariable || s == .profile || s == .manual {
                litaIdleWatchdog.reset()
                litaSessionIdleStopTicks = 0
                litaIdleFirstShotClockS = nil
            } else if s == .cleaning || s == .waterFlow {
                litaFreeSessionLive = false
                litaIdleWatchdog.reset()
                litaSessionIdleStopTicks = 0
                litaIdleFirstShotClockS = nil
            } else if s == .idle && litaFreeSessionLive && !isFreeModeTransitioning && !isLITAHandshakeInFlight {
                // 握手/切维度过渡宽限期内绝不跑 idle 看门狗清 litaFreeSessionLive（0 bar 起步或线圈延迟时 1405 未必立刻走，误清会导致滑杆 1419 断流）
                // 仅在状态报 .idle 且非过渡、自由会话仍活时才额外读一次遥测确认
                if let t = try? await readTelemetryNow() {
                    let nowWall = Date().timeIntervalSince1970
                    if litaIdleWatchdog.observe(nowWallS: nowWall, shotClockS: t.elapsedSeconds, volumeMl: t.volumeMl) {
                        litaFreeSessionLive = false
                        litaIdleWatchdog.reset()
                        litaSessionIdleStopTicks = 0
                        litaIdleFirstShotClockS = nil
                        log("LITA 自由会话确认机身自停（新鲜 1405 计时与 1411 水量持续停走 ≥0.9s）")
                    }
                }
            } else {
                litaSessionIdleStopTicks = 0
                litaIdleFirstShotClockS = nil
            }
            // 待机状态下若仍有未恢复的 reg15（例如机身物理键自停、157 补停路径提前返回等），自动兜底恢复，绝不把 reg15=4 留在机身上
            if s == .idle && !litaFreeSessionLive && !isFreeModeTransitioning && !isLITAHandshakeInFlight && (litaReg15BeforeFreeSession != nil || persistedLITAPendingReg15Restore != nil) {
                await restoreLITAReg15AfterSessionIfNeeded()
            }
            return s
        }
        if s == .idle {
            litaIdleClearTicks += 1
            if litaIdleClearTicks >= 2 { litaFreeSessionLive = false }
        } else {
            litaIdleClearTicks = 0
        }
        return s
    }

    /// 状态线圈多路自适应读取：182+24 在部分 LITA 固件上可能跨越未映射线圈报异常；
    /// 依次回退 182+16（完整覆盖 byte0 与 coil 193 所在的 byte1 0x08 位）与官方夹具 182+7 / 193+8 两段读法。
    private func readRunStatusWithFallback(isBackgroundPoll: Bool) async throws -> MachineRunStatus {
        let order: [Int]
        if usesLITAStageProtocol {
            // v0.10.14 恢复 v0.10.6 真机验证顺序：mode 2 官方分段读（182+7 与 193+8）恒优先。
            // 固件 22419 实测 mode 0 单帧 182+24 跨块合并读返回 B:00，导致 coil 193 自由会话位不可见、157 握手永远判未启动。
            order = LITAControlPolicy.litaStatusReadModeOrder(preferred: statusCoilReadMode)
        } else {
            var rawOrder = [statusCoilReadMode, 0, 1, 2]
            var seen = Set<Int>()
            rawOrder = rawOrder.filter { seen.insert($0).inserted }
            order = rawOrder
        }
        var lastError: Error = ModbusProtocolError.timeout("状态线圈读取超时")
        for m in order {
            do {
                let s = try await readStatusWithMode(m, isBackgroundPoll: isBackgroundPoll)
                statusCoilReadMode = m
                if lastLoggedStatusCoilMode != m {
                    lastLoggedStatusCoilMode = m
                    if m != 0 {
                        let desc = m == 1 ? "182+16 精简整段" : "官方夹具 182+7 / 193+8 分段读取"
                        log("状态线圈自适应通道生效：\(desc)")
                    }
                }
                return s
            } catch {
                lastError = error
                continue
            }
        }
        if statusCoilReadMode != 0 { statusCoilReadMode = 0 }
        throw lastError
    }

    private func readStatusWithMode(_ mode: Int, isBackgroundPoll: Bool, safetyStop: Bool = false) async throws -> MachineRunStatus {
        switch mode {
        case 0:
            let req = try ModbusCodec.readCoils(address: WDG.statusCoilBase, count: WDG.statusCoilCount)
            let resp = try await runModbus(req, expectedFC: 0x01, timeout: usesLITAStageProtocol ? 0.32 : 0.45, allowRetry: false, label: "状态线圈 182+24", isBackgroundPoll: isBackgroundPoll, safetyStop: safetyStop)
            if usesLITAStageProtocol, let cb = try? ModbusCodec.coilBytes(resp), cb.count >= 2 {
                lastLITACoilDebug = String(format: "A:%02X B:%02X(M0)", Int(cb[0]), Int(cb[1]))
            }
            return try ModbusCodec.parseRunStatus(resp)
        case 1:
            let req = try ModbusCodec.readCoils(address: WDG.statusCoilBase, count: 16)
            let resp = try await runModbus(req, expectedFC: 0x01, timeout: usesLITAStageProtocol ? 0.32 : 0.45, allowRetry: false, label: "状态线圈 182+16", isBackgroundPoll: isBackgroundPoll, safetyStop: safetyStop)
            let b = try ModbusCodec.coilBytes(resp)
            guard b.count >= 2 else { throw ModbusProtocolError.invalidLength("182+16 线圈字节不足 \(b.count)") }
            if usesLITAStageProtocol { lastLITACoilDebug = String(format: "A:%02X B:%02X(M1)", Int(b[0]), Int(b[1])) }
            return ModbusCodec.parseRunStatusBytes(b0: Int(b[0]), b1: Int(b[1]))
        default:
            let reqA = try ModbusCodec.readCoils(address: 182, count: 7)
            let respA = try await runModbus(reqA, expectedFC: 0x01, timeout: usesLITAStageProtocol ? 0.32 : 0.45, allowRetry: false, label: "状态线圈 182+7", isBackgroundPoll: isBackgroundPoll, safetyStop: safetyStop)
            let bytesA = try ModbusCodec.coilBytes(respA)
            let reqB = try ModbusCodec.readCoils(address: 193, count: 8)
            let respB = try await runModbus(reqB, expectedFC: 0x01, timeout: usesLITAStageProtocol ? 0.32 : 0.45, allowRetry: false, label: "状态线圈 193+8", isBackgroundPoll: isBackgroundPoll, safetyStop: safetyStop)
            let bytesB = try ModbusCodec.coilBytes(respB)
            guard let b0 = bytesA.first, let c193 = bytesB.first else {
                throw ModbusProtocolError.invalidLength("官方分段线圈字节为空")
            }
            let b1 = (Int(c193) & 0x01) << 3
            if usesLITAStageProtocol { lastLITACoilDebug = String(format: "A:%02X C193:%02X(M2)", Int(b0), Int(c193)) }
            return ModbusCodec.parseRunStatusBytes(b0: Int(b0), b1: b1)
        }
    }

    @discardableResult
    func refreshConfig(timeout: TimeInterval = 1.2) async throws -> MachineConfig {
        let req = try ModbusCodec.readHolding(address: WDG.configBase, count: WDG.configCount)
        let resp = try await runModbus(req, expectedFC: 0x03, timeout: timeout, allowRetry: true, label: "参数区 0")
        var water: Bool? = nil
        if let w = try? await readSingleRegister(WDG.waterAlarmRegister, timeout: 0.8) { water = (w == 1) }
        // reg7 冲泡锅炉按机身实读（w[7]==0 为开），LITA 同样尊重面板锅炉开关：关炉时 UI 状态如实显示且拦截冷萃
        let c = try ModbusCodec.parseConfig(resp, waterAlarmEnabled: water)
        config = c
        return c
    }

    // MARK: - #363 BLE 下行卡死自恢复实现（Stage1 主动探测 -> Stage2 直连重连 -> Stage3 扫描找回退避）

    private func checkLinkStallAndRecoverIfNeeded() {
        guard isConnected, isReady, !userInitiatedDisconnect, !isMockMode else { return }
        guard linkRecoveryTask == nil else { return }
        // 连续至少 8 次遥测读取全部超时（约 8~10 秒无一条下行回包）且非萃取命令高峰，确认下行卡死
        guard consecutiveCommFailures >= 8 else { return }
        guard runStatus != .profile || activeCommand == nil else { return }
        startLinkSelfRecovery()
    }

    func cancelLinkSelfRecovery() {
        linkRecoveryTask?.cancel()
        linkRecoveryTask = nil
        consecutiveCommFailures = 0
        if linkRecoveryStage != 0 {
            linkRecoveryStage = 0
            onLinkRecoveryWindowChanged?(nil)
        }
    }

    private func startLinkSelfRecovery() {
        linkRecoveryTask?.cancel()
        consecutiveCommFailures = 0
        linkRecoveryStage = 1
        onLinkRecoveryWindowChanged?(50)
        log("⚠️ 蓝牙下行连续超时无回包，启动 #363 三步链路自恢复…")
        linkRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.linkRecoveryTask = nil }

            // ---- Stage 1: 主动遥测探测重试 ----
            for _ in 0..<3 {
                if Task.isCancelled { return }
                _ = try? await self.readTelemetryNow()
                if self.telemetryAgeSeconds < 1.5 {
                    self.finishLinkSelfRecovery(ok: true, note: "Stage1 主动探测恢复成功")
                    return
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
            }

            // ---- Stage 2: 干净直连重连（不清用户意图标志，走标准初始化流程）----
            self.linkRecoveryStage = 2
            self.onLinkRecoveryWindowChanged?(45)
            self.log("Stage1 无效，执行 Stage2 直连重连…")
            let savedID = self.lastPeripheralID
            let savedName = UserDefaults.standard.string(forKey: "opendata.lastMachineName") ?? ""
            self.reconnectTask?.cancel()
            self.ble.stopScan()
            self.ble.disconnect()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if Task.isCancelled { return }
            if let id = savedID {
                self.connect(peripheralID: id, keepTargetMatch: true)
            } else {
                self.reconnectLast(savedIDString: "")
            }
            let s2Deadline = Date().addingTimeInterval(16)
            while Date() < s2Deadline && !Task.isCancelled {
                if self.isConnected && self.isReady {
                    _ = try? await self.readTelemetryNow()
                    if self.telemetryAgeSeconds < 1.5 {
                        self.finishLinkSelfRecovery(ok: true, note: "Stage2 直连重连恢复成功")
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }

            // ---- Stage 3: 扫描找回 + 指数退避重试（2 轮）----
            self.linkRecoveryStage = 3
            self.onLinkRecoveryWindowChanged?(34)
            self.log("Stage2 超时，执行 Stage3 扫描找回…")
            let backoffs: [UInt64] = [2_000_000_000, 4_000_000_000]
            for (round, bo) in backoffs.enumerated() {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: bo)
                self.reconnectTask?.cancel()
                if !savedName.isEmpty { self.pendingScanMatchKey = savedName }
                self.ble.startScan()
                self.isScanning = true
                let scanDeadline = Date().addingTimeInterval(6)
                while Date() < scanDeadline && !Task.isCancelled {
                    if self.isConnected && self.isReady { break }
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
                self.ble.stopScan()
                self.isScanning = false
                if !self.isConnected, let id = savedID {
                    self.connect(peripheralID: id, keepTargetMatch: true)
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                }
                if self.isConnected && self.isReady {
                    _ = try? await self.readTelemetryNow()
                    if self.telemetryAgeSeconds < 1.5 {
                        self.finishLinkSelfRecovery(ok: true, note: "Stage3 第 \(round + 1) 轮扫描找回成功")
                        return
                    }
                }
            }

            // 三步均未恢复：立即关闭恢复保护窗口，交回原断连中断归档/声光告警与后台 autoReconnect
            self.linkRecoveryStage = 0
            self.onLinkRecoveryWindowChanged?(nil)
            self.consecutiveCommFailures = 0
            self.log("❌ 三步自恢复均未成功，已退出保护窗口并交回原断连告警与后台重连机制")
        }
    }

    private func finishLinkSelfRecovery(ok: Bool, note: String) {
        linkRecoveryStage = 0
        onLinkRecoveryWindowChanged?(nil)
        consecutiveCommFailures = 0
        if ok {
            log("✅ 链路自恢复完成：\(note)")
            // #366 状态核对：恢复瞬间立即强制拉取一次机器运行状态与遥测，防止沿用断链前缓存的 runStatus
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = try? await self.readTelemetryNow()
                _ = try? await self.refreshStatusNow(isBackgroundPoll: false)
            }
        }
    }

    private func startPollingLoop() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                if self.isMockMode {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    continue
                }
                guard self.isConnected && self.isReady else {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    continue
                }
                if self.pulseGateActive || self.isLITAStartupQuiet {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    continue
                }
                if self.activeStopTask != nil {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    continue
                }
                let idleQueue = self.activeCommand == nil && self.commandQueue.isEmpty
                let now = Date()
                // 防饿死：连续写 1419 时限幅外环也必须持续拿到新遥测；托管曲线还需定期读状态线圈以感知机身实体键停机
                let hostActive = self.isHostCurveActive
                let manualLimActive = self.freeLimitEnabled && self.runStatus == .freeVariable
                let telemetryDueEvenIfBusy: TimeInterval = hostActive ? 0.16 : (manualLimActive ? 0.22 : (self.isBrewingLikeState ? 0.45 : 1.5))
                let forceReadForBusyQueue = now.timeIntervalSince(self.lastBackgroundTelemetryAt) >= telemetryDueEvenIfBusy
                if idleQueue || forceReadForBusyQueue {
                    _ = try? await self.readTelemetryNow()
                    self.lastBackgroundTelemetryAt = Date()
                    if self.telemetryAgeSeconds < 1.5 {
                        self.consecutiveCommFailures = 0
                    } else {
                        self.consecutiveCommFailures += 1
                        self.checkLinkStallAndRecoverIfNeeded()
                    }
                    if idleQueue {
                        _ = try? await self.refreshStatusNow(isBackgroundPoll: true)
                        self.lastHostStatusRefreshAt = Date()
                    } else if (hostActive || manualLimActive || self.litaFreeSessionLive || self.runStatus == .freeVariable || self.runStatus == .profile || self.runStatus == .manual) && now.timeIntervalSince(self.lastHostStatusRefreshAt) >= 0.65 {
                        _ = try? await self.refreshStatusNow(isBackgroundPoll: true)
                        self.lastHostStatusRefreshAt = Date()
                    }
                } else {
                    try? await Task.sleep(nanoseconds: 40_000_000)
                }
                self.pollCounter += 1
                let scaleQueryDue = now.timeIntervalSince(self.lastScaleStatusQueryAt) >= (self.connectedScaleName == nil ? 2.8 : 9.0)
                if self.activeStopTask == nil && scaleQueryDue && (self.connectedScaleName == nil || self.integrationFlags & 0x04 != 0) {
                    self.lastScaleStatusQueryAt = now
                    try? await self.sendControlFrame(FF55Codec.scaleStatusRequest)
                }
                self.tickBridgeScaleAutoReconnect(now: now)
                if self.runStatus == .idle {
                    if self.usesLITAStageProtocol {
                        // LITA 机身物理 M 键 / 面板会改变设定温度（如约 94°C）：待机且队列空闲时每 3s 同步一次参数区，既不抢占泵控与 1419，又能及时反映机身设定
                        if idleQueue && now.timeIntervalSince(self.lastLITAIdleConfigRefreshAt) >= 3.0 {
                            self.lastLITAIdleConfigRefreshAt = now
                            _ = try? await self.refreshConfig(timeout: 1.0)
                        }
                    } else if self.pollCounter % 60 == 0 {
                        _ = try? await self.refreshConfig(timeout: 1.0)
                    }
                }
                // 对齐 GeeFlow：自由变压 70ms、普通萃取约 120ms、待机 200ms，兼顾曲线密度与指令优先
                let interval: Double
                switch self.runStatus {
                case .freeVariable: interval = 0.12
                case .profile, .manual: interval = 0.12
                default: interval = 0.20
                }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    // MARK: - 参数与手动控制

    func setBrewTemperature(_ tempC: Int) async throws {
        guard (75...105).contains(tempC) else { throw ModbusProtocolError.invalidArgument("冲泡水温范围 75–105°C") }
        if isMockMode {
            config.brewTempTarget = tempC
            log("演示：冲泡目标温度设为 \(tempC)°C")
            return
        }
        if usesLITAStageProtocol {
            // Exact Extract LITA 真机验证：配置区温度寄存器（reg 9）须用单字 FC10 写，且必须回读确认对机身生效。
            // 旧版用 FC06 写后只改本地缓存，造成 Open 显示 95 而机身真实设定仍是 92、重连官方 App 又变回 92。
            var readBack = -1
            for attempt in 0..<2 {
                try await writeSingleFC10(WDG.regBrewTemp, value: tempC)
                try? await Task.sleep(nanoseconds: 80_000_000)
                readBack = (try? await readSingleRegister(WDG.regBrewTemp, timeout: 1.0)) ?? -1
                if readBack == tempC { break }
                log("LITA 冲泡水温设定第 \(attempt + 1) 次回读不符（目标 \(tempC)，实读 \(readBack)），重试一次")
            }
            if readBack > 0 { config.brewTempTarget = readBack }
            guard readBack == tempC else {
                let rbText = readBack > 0 ? "\(readBack)" : "读取失败"
                throw ModbusProtocolError.verificationFailed("LITA 机身未确认冲泡温度设定 \(tempC)°C（实读回 \(rbText)°C，Open 显示已同步机身实读设定）")
            }
            config.brewTempTarget = tempC
            log("LITA 冲泡目标温度 FC10 写入并回读确认 \(tempC)°C")
            return
        }
        try await writeSingle(WDG.regBrewTemp, value: tempC)
        config.brewTempTarget = tempC
        log("写入冲泡目标温度 \(tempC)°C")
    }

    /// 萃取前锅炉预热与温度达标硬门禁：
    /// 1. 非 mock 下冲泡锅炉未开启直接抛错（绝不绕过锅炉检查开泵冷萃）；
    /// 2. autoSetTemp（allowSetTarget）开启时严格写入目标水温 reg 9（写入失败直接抛错，不吞错）；
    /// 3. 主动轮询遥测，直到实测冲泡水温新鲜且落在目标容差带内才返回（设定值相同也绝不跳过热平衡检查）；
    /// 4. 超时或 Task 取消（用户点停止/离开页面）抛错，调用方在取消路径绝不继续开泵。
    func ensureBrewTemperatureReady(targetC: Int,
                                    toleranceC: Double,
                                    allowSetTarget: Bool,
                                    timeoutSec: Double = 180,
                                    onProgress: (@MainActor (Double) -> Void)? = nil) async throws {
        guard (75...105).contains(targetC) else {
            throw ModbusProtocolError.invalidArgument("目标冲泡水温 \(targetC)°C 超出安全范围 75–105°C")
        }
        if isMockMode {
            if allowSetTarget { config.brewTempTarget = targetC }
            onProgress?(Double(targetC))
            try? await Task.sleep(nanoseconds: 60_000_000)
            return
        }
        _ = try? await refreshConfig()
        guard config.brewBoilerEnabled else {
            throw ModbusProtocolError.deviceNotReady("冲泡锅炉未开启，已阻止冷萃；请先开启冲泡锅炉并等待水温升至 \(targetC)°C")
        }
        if allowSetTarget, config.brewTempTarget != targetC {
            try await setBrewTemperature(targetC)
        }
        let lowTol = BrewPreheatGate.lowTolerance(toleranceC: toleranceC)
        let deadline = Date().addingTimeInterval(timeoutSec)
        var highObserveStart: Date? = nil
        var consecutiveFailures = 0
        while Date() < deadline {
            try Task.checkCancellation()
            do {
                let t = try await readTelemetryNow()
                consecutiveFailures = 0
                onProgress?(t.brewTempC)
                if t.brewTempC > 105.0 {
                    throw ModbusProtocolError.deviceNotReady(String(format: "冲泡水温传感器读数异常偏高（%.1f°C > 105°C），已拒绝开萃保护", t.brewTempC))
                }
                guard t.brewTempC > 40, t.brewTempC <= 105.0 else {
                    try await Task.sleep(nanoseconds: 850_000_000)
                    continue
                }
                if highObserveStart == nil, t.brewTempC > Double(targetC) + BrewPreheatGate.highBand(toleranceC: toleranceC) {
                    highObserveStart = Date()
                }
                let highElapsed = highObserveStart.map { Date().timeIntervalSince($0) } ?? 0
                let action = BrewPreheatGate.evaluate(currentC: t.brewTempC, targetC: Double(targetC), toleranceC: toleranceC, highObserveElapsedS: highElapsed)
                switch action {
                case .ready:
                    if highElapsed >= BrewPreheatGate.highObserveMaxSec && t.brewTempC > Double(targetC) + BrewPreheatGate.highBand(toleranceC: toleranceC) {
                        log(String(format: "水温 %.1f°C 高于目标 %d°C，回落观察满 %.0fs 到点放行开萃（出水换热自然降温），绝不无限等降温", t.brewTempC, targetC, BrewPreheatGate.highObserveMaxSec))
                    } else if t.brewTempC > Double(targetC) {
                        log(String(format: "当前水温 %.1f°C 在目标 %d°C 带宽内，直接开萃控温（出水换热回落）", t.brewTempC, targetC))
                    } else {
                        log(String(format: "预热达标：当前 %.1f°C ≥ 下限 %.1f°C（目标 %d°C），允许开萃", t.brewTempC, Double(targetC) - lowTol, targetC))
                    }
                    return
                case .observeHigh:
                    break
                case .waitLow:
                    highObserveStart = nil
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                consecutiveFailures += 1
                if consecutiveFailures >= 6 {
                    throw ModbusProtocolError.deviceNotReady("预热过程中连续读取水温失败（蓝牙通信异常），已阻止开泵；请检查连接后重试")
                }
            }
            try await Task.sleep(nanoseconds: 850_000_000)
        }
        throw ModbusProtocolError.deviceNotReady("等待水温达标超时（目标 \(targetC)°C，当前 \(String(format: "%.1f", telemetry.brewTempC))°C），已阻止开泵")
    }

    func setSteamTemperature(_ tempC: Int) async throws {
        guard (105...140).contains(tempC) else { throw ModbusProtocolError.invalidArgument("蒸汽温度范围 105–140°C") }
        if isMockMode { config.steamTempTarget = tempC; return }
        if usesLITAStageProtocol {
            var readBack = -1
            for _ in 0..<2 {
                try await writeSingleFC10(WDG.regSteamTemp, value: tempC)
                try? await Task.sleep(nanoseconds: 80_000_000)
                readBack = (try? await readSingleRegister(WDG.regSteamTemp, timeout: 1.0)) ?? -1
                if readBack == tempC { break }
            }
            if readBack > 0 { config.steamTempTarget = readBack }
            guard readBack == tempC else {
                let rbText = readBack > 0 ? "\(readBack)" : "读取失败"
                throw ModbusProtocolError.verificationFailed("LITA 机身未确认蒸汽温度设定 \(tempC)°C（实读回 \(rbText)°C，已按机身实读同步）")
            }
            config.steamTempTarget = tempC
            log("LITA 蒸汽目标温度 FC10 写入并回读确认 \(tempC)°C")
            return
        }
        try await writeSingle(WDG.regSteamTemp, value: tempC)
        config.steamTempTarget = tempC
        log("写入蒸汽目标温度 \(tempC)°C")
    }

    private var litaSteamSwitchInFlight = false

    func setBoiler(brewEnabled: Bool? = nil, steamEnabled: Bool? = nil) async throws {
        if machineModel.isLita && !isMockMode {
            if brewEnabled != nil || steamEnabled != nil {
                guard !litaSteamSwitchInFlight else {
                    throw ModbusProtocolError.deviceNotReady("锅炉电源开关正在下发中，请稍候")
                }
                litaSteamSwitchInFlight = true
                defer { litaSteamSwitchInFlight = false }
                // GeeFlow 定义：STEAM_BOILER_STATE=reg6、BREW_BOILER_STATE=reg7，值 0=开、非 0（写 1）=关；LITA 配置区走单字 FC10 + FC03 回读确认
                if let steamEnabled {
                    let want = steamEnabled ? 0 : 1
                    var lastReadBack: Int? = nil
                    var confirmed = false
                    for attempt in 0..<2 {
                        do {
                            try await writeSingleFC10(WDG.regSteamBoilerState, value: want, timeout: 0.6, allowRetry: false)
                        } catch {
                            log("LITA 蒸汽 reg6 FC10 第 \(attempt + 1) 次写入异常：\(error.localizedDescription)")
                        }
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        if let rb = try? await readSingleRegister(WDG.regSteamBoilerState, timeout: 0.45, allowRetry: false) {
                            lastReadBack = rb
                            if steamEnabled ? (rb == 0) : (rb != 0) { confirmed = true; break }
                        }
                        try? await Task.sleep(nanoseconds: 80_000_000)
                    }
                    if confirmed {
                        config.steamBoilerEnabled = steamEnabled
                        log("LITA 蒸汽锅炉已通过 FC10+回读切换为 \(steamEnabled ? "开启" : "关闭")（reg6=\(want)）")
                        onNoticeMessage?(steamEnabled ? "蒸汽锅炉已开启，正在加热至目标 \(config.steamTempTarget)°C" : "蒸汽锅炉已关闭")
                    } else {
                        if let rb = lastReadBack { config.steamBoilerEnabled = (rb == 0) }
                        log("LITA 蒸汽 reg6 回读未确认（实读 reg6=\(String(describing: lastReadBack))），已回退实读状态")
                        throw ModbusProtocolError.deviceNotReady("机身固件未接受 App 蒸汽电源开关，请在机身触控面板开关蒸汽（App 内 ＋/－ 可调水温）")
                    }
                }
                if let brewEnabled {
                    let want = brewEnabled ? 0 : 1
                    var lastReadBack: Int? = nil
                    var confirmed = false
                    for attempt in 0..<2 {
                        do {
                            try await writeSingleFC10(WDG.regBrewBoilerState, value: want, timeout: 0.6, allowRetry: false)
                        } catch {
                            log("LITA 冲泡锅炉 reg7 FC10 第 \(attempt + 1) 次写入异常：\(error.localizedDescription)")
                        }
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        if let rb = try? await readSingleRegister(WDG.regBrewBoilerState, timeout: 0.45, allowRetry: false) {
                            lastReadBack = rb
                            if brewEnabled ? (rb == 0) : (rb != 0) { confirmed = true; break }
                        }
                        try? await Task.sleep(nanoseconds: 80_000_000)
                    }
                    if confirmed {
                        config.brewBoilerEnabled = brewEnabled
                        log("LITA 冲泡锅炉已通过 FC10+回读切换为 \(brewEnabled ? "开启" : "关闭")（reg7=\(want)）")
                        onNoticeMessage?(brewEnabled ? "冲泡锅炉已开启，正在加热" : "冲泡锅炉已关闭")
                    } else {
                        if let rb = lastReadBack { config.brewBoilerEnabled = (rb == 0) }
                        log("LITA 冲泡锅炉 reg7 回读未确认（实读 reg7=\(String(describing: lastReadBack))），已回退实读状态")
                        throw ModbusProtocolError.deviceNotReady("机身固件未接受 App 冲泡锅炉电源开关，请在机身面板操作")
                    }
                }
            }
            return
        }
        if let brewEnabled {
            if isMockMode { config.brewBoilerEnabled = brewEnabled }
            else {
                try await writeSingle(WDG.regBrewBoilerState, value: brewEnabled ? 0 : 1)
                config.brewBoilerEnabled = brewEnabled
            }
        }
        if let steamEnabled {
            if isMockMode { config.steamBoilerEnabled = steamEnabled }
            else {
                try await writeSingle(WDG.regSteamBoilerState, value: steamEnabled ? 0 : 1)
                config.steamBoilerEnabled = steamEnabled
            }
        }
    }

    func setHeatingFullSpeed(_ enabled: Bool) async throws {
        if isMockMode { config.heatingModeFullSpeed = enabled; return }
        try await writeSingle(WDG.regHeatingMode, value: enabled ? 1 : 0)
        config.heatingModeFullSpeed = enabled
    }

    func setWaterAlarmEnabled(_ enabled: Bool) async throws {
        if isMockMode { config.waterAlarmEnabled = enabled; return }
        // GeeFlow 实测：396 必须用 FC10 写一个寄存器，FC06 会被部分固件拒绝
        try await writeSingleFC10(WDG.waterAlarmRegister, value: enabled ? 1 : 0)
        config.waterAlarmEnabled = enabled
    }

    /// 智能拨环开关（reg 28，FC10 写 0/1）：仅 LITA 固件 >= 212 开放
    func setAgileRingEnabled(_ enabled: Bool) async throws {
        guard capabilities.supportsAgileRing else {
            throw ModbusProtocolError.invalidArgument("当前机型或固件不支持拨环（仅 LITA 且固件 ≥212 支持）")
        }
        if isMockMode { config.agileRingEnabled = enabled; return }
        try ensureIdleForAction()
        try await writeSingleFC10(WDG.agileRingRegister, value: enabled ? 1 : 0)
        config.agileRingEnabled = enabled
        log("拨环开关已设为 \(enabled ? "开启" : "关闭")（reg 28）")
    }

    /// 电控热水出水（reg 0x065F = 1631，FC06 写 1=开 / 0=关，与 GeeFlow WendougeeHotWaterControl 一致）：
    /// 仅 LITA LA / LR 开放；开启前强制待机校验（萃取/手滑/过渡态拒绝开启）。
    func setHotWaterDispensing(_ on: Bool) async throws {
        guard capabilities.supportsHotWater else {
            throw ModbusProtocolError.invalidArgument("当前机型不支持电控热水出水（仅 LITA LA / LR 配置热水阀）")
        }
        if on {
            try ensureIdleForAction()
            guard !isBrewingLikeState && !isFreeModeTransitioning else {
                throw ModbusProtocolError.invalidArgument("萃取或手滑进行中，禁止开启热水出水")
            }
        }
        if isMockMode {
            hotWaterDispensing = on
            log("演示：电控热水 \(on ? "开启" : "关闭")")
            return
        }
        try await writeSingle(WDG.hotWaterRegister, value: on ? 1 : 0)
        hotWaterDispensing = on
        log("电控热水 \(on ? "开启" : "关闭")（1631）")
    }

    /// 启动任何萃取/手滑前的安全联动：若热水阀处于开启态，先串行关闭 1631 再允许开泵，绝不边出热水边萃取。
    private func stopHotWaterBeforeExtraction() async {
        guard hotWaterDispensing else { return }
        do {
            try await setHotWaterDispensing(false)
            log("开泵前已自动关闭电控热水（1631）")
        } catch {
            log("开泵前关闭电控热水失败：\(error.localizedDescription)")
        }
    }

    func setWaterSupplyMode(_ mode: String) async throws {
        waterSupplyMode = mode
        guard isMockMode || (isConnected && isReady) else { return }
        try await setWaterAlarmEnabled(WaterSupplyLogic.waterAlarmSwitchValue(supplyModeRaw: mode))
    }

    func saveManualPreset(timeS: Double, pressureBar: Double) async throws {
        guard timeS >= 1, timeS <= 60, pressureBar >= 0.5, pressureBar <= 12 else {
            throw ModbusProtocolError.invalidArgument("机身 M 键预设需 1–60s、0.5–12 bar")
        }
        if isMockMode {
            config.manualBrewTimeS = timeS
            config.manualBrewPressureBar = pressureBar
            log("演示：已保存 M 键预设 \(String(format: "%.1f", timeS))s / \(String(format: "%.1f", pressureBar)) bar（未启动）")
            return
        }
        try await writeSingleFC10(WDG.regManualBrewTime, value: Int((timeS * 10).rounded()))
        try await writeSingleFC10(WDG.regManualBrewPressure, value: Int((pressureBar * 10).rounded()))
        config.manualBrewTimeS = timeS
        config.manualBrewPressureBar = pressureBar
        log("已写入机身手动定压预设（寄存器 17/19）：\(String(format: "%.1f", timeS))s / \(String(format: "%.1f", pressureBar)) bar，未启动")
    }

    func startManualBrew(timeS: Double, pressureBar: Double) async throws {
        dataResidualStopLatched = false
        do {
            try await startManualBrewImpl(timeS: timeS, pressureBar: pressureBar)
            recordStartAttempt(entry: "手动定压", profileSummary: "目标 \(timeS)s / \(pressureBar)bar", ok: true, detail: "启动握手确认通过")
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            let extraSnap = (usesLITAStageProtocol && isConnected && !isMockMode && lastLITAStartDiagnostics.isEmpty)
                ? await litaDiagnosticSnapshot(baseElapsed: nil, lastElapsed: nil) : lastLITAStartDiagnostics
            recordStartAttempt(entry: "手动定压", profileSummary: "目标 \(timeS)s / \(pressureBar)bar", ok: false,
                               detail: error.localizedDescription + (extraSnap.isEmpty ? "" : " ｜ 现场快照: \(extraSnap)"))
            throw error
        }
    }

    private func startManualBrewImpl(timeS: Double, pressureBar: Double) async throws {
        guard timeS >= 1, timeS <= 60, pressureBar >= 0.5, pressureBar <= 12 else {
            throw ModbusProtocolError.invalidArgument("手动萃取需 1–60s、0.5–12 bar")
        }
        await stopHotWaterBeforeExtraction()
        if isMockMode {
            try await ensureIdleForAction()
            var p = BrewProfile(name: "手动定压", brewTempC: config.brewTempTarget, finishKind: .volume,
                                finishValue: 200, stages: [BrewStage(label: "手动", duration: Int(timeS.rounded()), priority: .pressure, pressure: pressureBar)])
            mockStartBrew(with: p, finishOverride: (.volume, max(80, pressureBar * 2 * timeS)))
            runStatus = .manual
            return
        }
        if usesLITAStageProtocol {
            // LITA 定压 M 档（v0.10.9 根因修复）：
            // 不再点 coil 154（LITA 上 154 是绕过 brew_state_machine 压力闭环的裸 actuator_on(2) 动作，与手动反冲洗共用，
            // 在部分 LITA 固件/阀态下只点亮 186 手动状态位或响阀「有响应」，但不建立萃取压力不出水；旧逻辑看到 .manual 即误报成功）。
            // 改走用户真机已验证能出水的单段压力优先 Legacy 曲线（2048 工作槽 + reg87=2 + coil 150），与曲线库启动同一条可靠通路；
            // 并用 LITAManualTimerState 监督任务按机内 1405 计时在 timeS 秒到点主动停泵（恒压曲线末段到期机身只进 hold 不自停）。
            // 同时不改写机身寄存器 17/19，把机身实体 M 键自身的时间/压力预设完整留给机身。
            guard LITAControlPolicy.manualPresetRegisters(timeS: timeS, pressureBar: pressureBar) != nil else {
                throw ModbusProtocolError.invalidArgument("LITA 手动定压参数需为 1–60 秒、0.5–12 bar")
            }
            cancelLITAManualTimerSupervision()
            let cur = try await refreshStatusNow()
            guard cur == .idle else { throw ModbusProtocolError.deviceNotReady("机器当前为 \(cur.label)，不能启动手动定压") }
            try ensureBrewAllowedNow()
            guard config.brewBoilerEnabled else {
                throw ModbusProtocolError.deviceNotReady("冲泡锅炉未开启，请先开启冲泡锅炉并等待水温达标")
            }
            if let tel = try? await readTelemetryNow(), tel.errorCode != 0 {
                throw ModbusProtocolError.deviceNotReady("LITA 机身当前报警码 \(tel.errorCode)（如缺水/传感告警），报警未清除时按启动只会清故障不出水；请先排除并清除机身报警后再启动。")
            }
            litaFreeSessionLive = false
            litaSessionIdleStopTicks = 0
            litaIdleFirstShotClockS = nil
            litaIdleWatchdog.reset()

            let profile = LITAControlPolicy.manualPressureProfile(timeS: timeS, pressureBar: pressureBar, brewTempC: config.brewTempTarget)
            log("LITA 手动定压改走已验证出水的 150 单段压力曲线通道（不点 154 裸动作，不改机身 reg17/19）：目标 \(String(format: "%.1f", pressureBar)) bar / \(String(format: "%.1f", timeS)) s")
            try await startProfileBrew(profile)
            litaLastPumpChannel = WDG.coilProfileToggle
            litaFreeSessionLive = false
            litaSessionIdleStopTicks = 0
            litaIdleFirstShotClockS = nil
            config.manualBrewTimeS = timeS
            config.manualBrewPressureBar = pressureBar
            startLITAManualTimerSupervision(targetSeconds: timeS)
            log("LITA 手动定压已启动并进入计时监督：\(String(format: "%.1f", pressureBar)) bar，计划 \(String(format: "%.1f", timeS)) 秒后自动停泵（也可随时点停止）")
            return
        }
        _ = try await refreshStatusNow()
        guard runStatus == .idle else { throw ModbusProtocolError.deviceNotReady("机器当前为 \(runStatus.label)，不能启动手动萃取") }
        try ensureBrewAllowedNow()
        let expT = Int((timeS * 10).rounded())
        let expP = Int((pressureBar * 10).rounded())
        try await writeSingleFC10(WDG.regManualBrewTime, value: expT)
        try await writeSingleFC10(WDG.regManualBrewPressure, value: expP)
        if let rt = try? await readSingleRegister(WDG.regManualBrewTime, timeout: 0.6),
           let rp = try? await readSingleRegister(WDG.regManualBrewPressure, timeout: 0.6),
           (rt != expT || rp != expP) {
            throw ModbusProtocolError.verificationFailed("手动参数回读不一致（\(rt)/\(rp)），已取消启动泵")
        }
        try await pulseCoil(WDG.coilManualToggle)
        config.manualBrewTimeS = timeS
        config.manualBrewPressureBar = pressureBar
        log("手动萃取启动：\(String(format: "%.1f", timeS))s / \(String(format: "%.1f", pressureBar)) bar")
    }

    func startCleaning() async throws {
        if isMockMode {
            if runStatus == .cleaning {
                runStatus = .idle
                mockCleaningEndAt = nil
            } else {
                runStatus = .cleaning
                mockCleaningEndAt = Date().addingTimeInterval(15)
            }
            log("演示：冲洗/清洁状态切换")
            return
        }
        try await ensureIdleForAction()
        try await pulseCoil(WDG.coilCleaningToggle)
        log("已发送冲洗/清洁点动脉冲")
    }

    /// 读取并写入机身清洁程序三参数（寄存器 0 冲水 0.1s、1 间歇 0.1s、2 次数，全部 FC10 写单字）
    func setCleaningSettings(timeS: Double, standbyS: Double, count: Int) async throws {
        if let msg = CleaningProgramLogic.validationMessage(timeS: timeS, standbyS: standbyS, count: count) {
            throw ModbusProtocolError.invalidArgument(msg)
        }
        if isMockMode {
            config.cleaningTimeS = timeS
            config.cleaningStandbyS = standbyS
            config.cleaningCount = count
            log("演示：已保存清洁参数 \(timeS)s / 间歇 \(standbyS)s × \(count)")
            return
        }
        guard isConnected && isReady else { throw ModbusProtocolError.deviceNotReady("咖啡机未连接就绪") }
        let vals = CleaningProgramLogic.registerValues(timeS: timeS, standbyS: standbyS, count: count)
        try await writeSingleFC10(WDG.cleaningTimeRegister, value: vals[0])
        try? await Task.sleep(nanoseconds: 60_000_000)
        try await writeSingleFC10(WDG.cleaningStandbyRegister, value: vals[1])
        try? await Task.sleep(nanoseconds: 60_000_000)
        try await writeSingleFC10(WDG.cleaningCountRegister, value: vals[2])
        config.cleaningTimeS = timeS
        config.cleaningStandbyS = standbyS
        config.cleaningCount = count
        log("已写入清洁参数并确认：冲水 \(String(format: "%.1f", timeS))s，间歇 \(String(format: "%.1f", standbyS))s，循环 \(count) 次")
    }

    func startCleaningProgram(timeS: Double, standbyS: Double, count: Int, writeSettingsFirst: Bool) async throws {
        if let msg = CleaningProgramLogic.validationMessage(timeS: timeS, standbyS: standbyS, count: count) {
            throw ModbusProtocolError.invalidArgument(msg)
        }
        if isMockMode {
            try ensureIdleForAction()
            config.cleaningTimeS = timeS
            config.cleaningStandbyS = standbyS
            config.cleaningCount = count
            runStatus = .cleaning
            mockCleaningEndAt = Date().addingTimeInterval(min(60, (timeS + standbyS) * Double(count)))
            log("演示：启动清洁程序 \(String(format: "%.1f", timeS))s × \(count)")
            return
        }
        _ = try await refreshStatusNow()
        try ensureIdleForAction()
        if writeSettingsFirst {
            try await setCleaningSettings(timeS: timeS, standbyS: standbyS, count: count)
        }
        try await pulseCoil(WDG.coilCleaningToggle)
        log("清洁程序已启动（点动 155）：冲水 \(String(format: "%.1f", timeS))s / 间歇 \(String(format: "%.1f", standbyS))s × \(count)")
    }

    /// 安全停止清洁：只在状态确认为清洁中时才点动 155，避免待机时误触发启动。
    func stopCleaningIfActive() async throws {
        if isMockMode {
            if runStatus == .cleaning { runStatus = .idle; mockCleaningEndAt = nil }
            return
        }
        let current: MachineRunStatus
        do {
            current = try await refreshStatusNow()
        } catch {
            throw ModbusProtocolError.deviceNotReady("读取机身清洁状态失败（蓝牙通信异常），为防止误开清洁未发送 155 脉冲；请按机身清洁键确认")
        }
        guard current == .cleaning else {
            log("停止清洁请求到达时机器状态为 \(current.label)，未点动清洁开关以防误启动")
            return
        }
        try await pulseCoil(WDG.coilCleaningToggle)
        log("已发送停止清洁脉冲（155）")
    }

    func startFreeVariable(mode: StagePriority, target: Double, expectedStopGen: Int? = nil) async throws {
        dataResidualStopLatched = false
        do {
            try await startFreeVariableImpl(mode: mode, target: target, expectedStopGen: expectedStopGen)
            recordStartAttempt(entry: "自由手滑", profileSummary: "\(mode.label) 初始目标 \(target)", ok: true, detail: "启动握手确认通过")
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            let extraSnap = (usesLITAStageProtocol && isConnected && !isMockMode && lastLITAStartDiagnostics.isEmpty)
                ? await litaDiagnosticSnapshot(baseElapsed: nil, lastElapsed: nil) : lastLITAStartDiagnostics
            recordStartAttempt(entry: "自由手滑", profileSummary: "\(mode.label) 初始目标 \(target)", ok: false,
                               detail: error.localizedDescription + (extraSnap.isEmpty ? "" : " ｜ 现场快照: \(extraSnap)"))
            throw error
        }
    }

    private func startFreeVariableImpl(mode: StagePriority, target: Double, expectedStopGen: Int? = nil) async throws {
        if mode == .flow && !capabilities.supportsFlowControl {
            throw ModbusProtocolError.invalidArgument("\(machineModel.displayName) 为单泵机型，不支持变流手滑")
        }
        guard target >= 0 else { throw ModbusProtocolError.invalidArgument("自由曲线目标不能为负") }
        if mode == .pressure && target > 12 { throw ModbusProtocolError.invalidArgument("压力最大 12 bar") }
        if mode == .flow && target > 12 { throw ModbusProtocolError.invalidArgument("自由变流固件上限 12 ml/s") }
        await stopHotWaterBeforeExtraction()
        freeSessionMode = mode
        activeHostProfile = nil
        flowEstimator.reset()
        estimatedFlowMlS = 0
        if mode == .pressure { freeTargetPressure = target } else { freeTargetFlow = target }
        if isMockMode {
            try await ensureIdleForAction()
            let stage = BrewStage(label: "自由变", duration: 600, priority: mode, pressure: mode == .pressure ? target : 0, flow: mode == .flow ? target : 0)
            let p = BrewProfile(name: "自由\(mode.label)", brewTempC: config.brewTempTarget, finishKind: .volume, finishValue: 180, stages: [stage])
            mockStartBrew(with: p, finishOverride: (.volume, 9999))
            runStatus = .freeVariable
            if freeLimitEnabled { kickManualLimitWorker() }
            return
        }
        if let g = expectedStopGen, g != stopGeneration {
            throw ModbusProtocolError.cancelled("已请求停止，取消自由模式启动")
        }
        _ = try await refreshStatusNow()
        if let g = expectedStopGen, g != stopGeneration {
            throw ModbusProtocolError.cancelled("已请求停止，取消自由模式启动")
        }
        guard runStatus == .idle else { throw ModbusProtocolError.deviceNotReady("机器非待机，无法进入自由变压/变流") }
        try ensureBrewAllowedNow()
        if usesLITAStageProtocol {
            // LITA 走带 3 秒握手自测的完整 GeeFlow 自由会话序列，握手失败自动安全复位并恢复寄存器，不残留泵运行
            try await startLITAFreeVariableWithHandshake(mode: mode, target: target, expectedStopGen: expectedStopGen)
            return
        }
        lastFreeRunStatusAt = Date()
        lastDataPumpCoil = WDG.coilFreeVarToggle
        if let g = expectedStopGen, g != stopGeneration {
            throw ModbusProtocolError.cancelled("已请求停止，取消自由模式启动")
        }
        try await writeSingle(WDG.regFreeVarPrepare, value: WDG.freeVarPrepareValue)
        if let g = expectedStopGen, g != stopGeneration {
            throw ModbusProtocolError.cancelled("已请求停止，取消自由模式启动")
        }
        try await writeSingle(WDG.regFreeVarMode, value: mode == .pressure ? 0 : 1)
        if let g = expectedStopGen, g != stopGeneration {
            throw ModbusProtocolError.cancelled("已请求停止，取消自由模式启动")
        }
        try await pulseCoil(WDG.coilFreeVarToggle)
        // GeeFlow 启动脉冲后先清零目标防上次残值猛冲，再下发本次目标
        try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
        try? await Task.sleep(nanoseconds: 120_000_000)
        try await updateFreeVariableTarget(mode: mode, target: target)
        liveFreeLastSentValues = FreehandLiveLogic.registerValues(mode: mode, target: target)
        lastFreeTargetSentAt = Date()
        log("自由\(mode.label)启动，初始目标 \(target)")
        // 启动握手期间用户若已拖动滑杆，立刻补发最新待发送目标（开启限幅时交由限幅外环统一下发）
        if freeLimitEnabled {
            kickManualLimitWorker()
        } else if pendingLiveFreeTarget != nil {
            kickLiveFreeWorker()
        }
    }

    func updateFreeVariableTarget(mode: StagePriority, target: Double) async throws {
        if usesLITAStageProtocol && !litaFreeSessionLive { return }
        if mode == .flow && !capabilities.supportsFlowControl {
            throw ModbusProtocolError.invalidArgument("\(machineModel.displayName) 为单泵机型，不支持变流目标写入")
        }
        if isMockMode {
            guard mode == .pressure || mode == .flow else { return }
            if mode == .pressure { freeTargetPressure = target } else { freeTargetFlow = target }
            mockActiveProfile = BrewProfile(name: "自由", brewTempC: config.brewTempTarget, finishKind: .volume, finishValue: 200,
                                            stages: [BrewStage(label: "自由", duration: 600, priority: mode,
                                                               pressure: mode == .pressure ? target : 0, flow: mode == .flow ? target : 0)])
            return
        }
        let values = mode == .pressure ? [Int((target * 10).rounded()), 0] : [0, Int((target * 10).rounded())]
        try await writeBlock(WDG.regFreeVarTargetBase, values: values)
        liveFreeLastSentValues = values
        lastFreeTargetSentAt = Date()
    }

    // MARK: - 萃取中自由滑动变压/变流：跟手下发与安全接管

    /// 非阻塞、可高频调用的实时滑杆入口（latest-wins 合并不积压 BLE 队列）
    func setFreeTargetLive(mode: StagePriority, target: Double, userMaxPressureBar: Double = 12.0, immediate: Bool = false) {
        if mode == .flow && !capabilities.supportsFlowControl {
            return
        }
        let clamped = FreehandLiveLogic.clampTarget(mode: mode, value: target, maxPressureBar: userMaxPressureBar, maxFlowMlS: FreehandLiveLogic.hardMaxFlowMlS)
        // 本地目标值先行更新（手指位置即时反映到 freeTargetPressure/Flow，供握手确认点读取最新值）
        if mode == .pressure {
            if abs(freeTargetPressure - clamped) > 0.0001 { freeTargetPressure = clamped }
        } else {
            if abs(freeTargetFlow - clamped) > 0.0001 { freeTargetFlow = clamped }
        }
        // 停止进行中禁止任何非零 1419 实时手滑写入把已归零的目标重新抬起来（含滑杆松手回写、动画或重入）
        if activeStopTask != nil { pendingLiveFreeTarget = nil; return }
        if usesLITAStageProtocol && !litaFreeSessionLive {
            // LITA 157 握手尚未确认激活：先缓存最新目标到本地（线性跟手不丢手指位置），暂不往未启动机身写非零 1419 干扰握手；
            // 握手确认激活点会读取此处最新值一次性下发。
            pendingLiveFreeTarget = (mode, clamped)
            return
        }

        if isMockMode {
            if freeLimitEnabled, activeHostProfile == nil {
                if runStatus == .freeVariable { kickManualLimitWorker() }
                return
            }
            // 演示模式：仅在自由模式运行时跟随调节模拟压力/流量
            if runStatus == .freeVariable && mode == freeSessionMode {
                mockActiveProfile = BrewProfile(name: "自由", brewTempC: config.brewTempTarget, finishKind: .volume, finishValue: 200,
                                                stages: [BrewStage(label: "自由", duration: 600, priority: mode,
                                                                   pressure: mode == .pressure ? clamped : 0, flow: mode == .flow ? clamped : 0)])
            }
            return
        }
        guard mode == freeSessionMode, runStatus == .freeVariable || litaFreeSessionLive || isFreeModeTransitioning else { return }
        if freeLimitEnabled, activeHostProfile == nil, !usesLITAStageProtocol {
            // 手滑限幅开启时：滑杆目标只更新 userTarget，由限幅外环统一计算安全目标后经单一下发口写 1419
            pendingLiveFreeTarget = nil
            kickManualLimitWorker()
            return
        }
        pendingLiveFreeTarget = (mode, clamped)

        let lastT = lastFreeTargetSentAt ?? .distantPast
        let elapsed = Date().timeIntervalSince(lastT)
        if FreehandLiveLogic.shouldSendTarget(newTarget: clamped, lastSentTarget: nil, elapsedSinceLastSend: elapsed, immediate: immediate, minInterval: 0.10) {
            liveFreeTimerTask?.cancel()
            kickLiveFreeWorker()
        } else if liveFreeTimerTask == nil {
            let delaySec = max(0.01, 0.10 - elapsed)
            liveFreeTimerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.liveFreeTimerTask = nil
                self.kickLiveFreeWorker()
            }
        }
    }

    func flushLiveFreeTarget() {
        kickLiveFreeWorker()
    }

    private func kickLiveFreeWorker() {
        if freeLimitEnabled, activeHostProfile == nil, !usesLITAStageProtocol {
            kickManualLimitWorker()
            return
        }
        guard activeStopTask == nil, !liveFreeWorkerRunning, !isFreeModeTransitioning, !isMockMode,
              isConnected, runStatus == .freeVariable || litaFreeSessionLive else { return }
        liveFreeWorkerRunning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.liveFreeWorkerRunning = false }
            while let next = self.pendingLiveFreeTarget {
                self.pendingLiveFreeTarget = nil
                let sessionStillFree = self.runStatus == .freeVariable || self.litaFreeSessionLive
                if self.activeStopTask != nil || self.isFreeModeTransitioning || !sessionStillFree || !self.isConnected { break }
                if next.mode == .flow && !self.capabilities.supportsFlowControl { continue }
                let vals = FreehandLiveLogic.registerValues(mode: next.mode, target: next.target)
                if vals == self.liveFreeLastSentValues { continue }
                self.lastFreeTargetSentAt = Date()
                do {
                    let req = try ModbusCodec.writeRegisters(address: WDG.regFreeVarTargetBase, values: vals)
                    _ = try await self.runModbus(req, expectedFC: 0x10, timeout: 0.32, allowRetry: false, label: "实时手滑目标", priorityFirst: true)
                    self.liveFreeLastSentValues = vals
                    self.liveFreeConsecutiveFailures = 0
                } catch {
                    self.liveFreeConsecutiveFailures += 1
                    if self.liveFreeConsecutiveFailures == 4 {
                        self.log("实时手滑目标连续 4 次未收到回执（蓝牙繁忙），已自动跳过旧帧追最新滑杆位置")
                    }
                    if self.liveFreeConsecutiveFailures >= 12 { break }
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
            }
        }
    }

    /// 一键平滑进入/接管/切换自由手滑会话（支持 idle 新启、freeVariable 换维度、profile/manual 曲线运行中手滑接管）
    func switchOrTakeOverToFreeSession(mode: StagePriority, target: Double, userMaxPressureBar: Double = 12.0) async throws {
        // 必须在改状态或停泵之前拦截：单泵机型（如 LITA BR）任何变流接管请求直接拒绝，绝不停现有泵或发流量写帧
        if mode == .flow && !capabilities.supportsFlowControl {
            throw ModbusProtocolError.invalidArgument("\(machineModel.displayName) 为单泵机型，不支持切换/接管到变流")
        }
        let clamped = FreehandLiveLogic.clampTarget(mode: mode, value: target, maxPressureBar: userMaxPressureBar, maxFlowMlS: FreehandLiveLogic.hardMaxFlowMlS)
        // 先记录原维度与原目标再改状态：旧版先改 freeSessionMode 再读 prevFreeSessionMode，切维度失败时无法还原旧目标/旧维度
        let prevFreeSessionMode = freeSessionMode
        let prevTargetPressure = freeTargetPressure
        let prevTargetFlow = freeTargetFlow
        if mode == .pressure { freeTargetPressure = clamped } else { freeTargetFlow = clamped }
        freeSessionMode = mode
        // 托管曲线同维度平滑接管：机身已在目标自由调节维度内运行，直接移交控制权，不停泵、不退 idle
        if activeHostProfile != nil && hostCurvePrimary == mode {
            hostCurveTask?.cancel()
            hostCurveTask = nil
            hostCurveGeneration &+= 1
            activeHostProfile = nil
            hostCurveStatusNote = ""
            hostCurveDesiredMain = clamped
            hostCurveCommandedMain = clamped
            hostCurveActiveLimit = 0
            limitEngagedNow = false
            log("托管曲线同维度平滑接管：直接转为手动\(mode.label)（无停泵切换）")
            setFreeTargetLive(mode: mode, target: clamped, userMaxPressureBar: userMaxPressureBar, immediate: true)
            if runStatus == .freeVariable { return }
        } else if activeHostProfile != nil {
            hostCurveTask?.cancel()
            hostCurveTask = nil
            hostCurveGeneration &+= 1
            activeHostProfile = nil
            hostCurveStatusNote = ""
            limitEngagedNow = false
        }
        let startStopGen = stopGeneration

        let token = UUID()
        freeTransitionToken = token
        var switchDidSucceed = false
        preFreeTransitionStatus = (runStatus == .idle) ? .freeVariable : runStatus
        isFreeModeTransitioning = true
        pendingLiveFreeTarget = nil
        defer {
            // 修复：外部停止（如安全停泵调用 stopBrewing）会把 freeTransitionToken 改写，旧实现因此跳过复位，
            // 导致 isFreeModeTransitioning 永久卡 true、UI 永远显示「手滑中」且「切为变压/变流」永久灰掉。
            // 函数退出即结束过渡期；若切换未完成则恢复原手滑维度与目标值，杜绝滑块停在 10 bar 而机身仍在跑原曲线高压力。
            isFreeModeTransitioning = false
            preFreeTransitionStatus = .idle
            if !switchDidSucceed {
                freeSessionMode = prevFreeSessionMode
                freeTargetPressure = prevTargetPressure
                freeTargetFlow = prevTargetFlow
            }
        }

        if isMockMode {
            if runStatus != .idle {
                runStatus = .idle
                mockBrewStart = nil
                mockPressure = 0
                mockFlow = 0
                try? await Task.sleep(nanoseconds: 650_000_000)
            }
            guard freeTransitionToken == token, startStopGen == stopGeneration else { throw ModbusProtocolError.cancelled("手滑接管已取消") }
            freeSessionMode = mode
            try await startFreeVariable(mode: mode, target: clamped, expectedStopGen: startStopGen)
            runStatus = .freeVariable
            if freeTransitionToken != token {
                runStatus = .idle
                mockBrewStart = nil
                throw ModbusProtocolError.cancelled("手滑接管已取消")
            }
            switchDidSucceed = true
            return
        }

        guard isConnected && isReady else { throw ModbusProtocolError.deviceNotReady("咖啡机蓝牙未连接就绪") }
        if effectiveErrorCode != 0 {
            throw ModbusProtocolError.deviceNotReady("机身存在缺水或故障报警（码 \(effectiveErrorCode)），已禁止接管或切维度重启泵")
        }
        if !config.brewBoilerEnabled {
            throw ModbusProtocolError.deviceNotReady("冲泡锅炉未开启，请先开启冲泡锅炉")
        }

        var current = (try? await refreshStatusNow()) ?? runStatus
        if current == .cleaning { throw ModbusProtocolError.deviceNotReady("清洁程序运行中，请先停止清洁再切入手滑") }
        if current == .waterFlow { throw ModbusProtocolError.deviceNotReady("机身正在水流输出，请先按机身键停止水流") }
        if usesLITAStageProtocol {
            // LITA 接管/切维度停旧泵：统一走经过实据验证的 LITA 停止链（绝不盲发 150/154 toggle，自动处理自由会话报 .profile 或稀疏 .idle，并恢复 reg15）
            if current != .idle || litaFreeSessionLive {
                try await stopBrewingInternal()
            }
            var litaIdleOK = false
            for i in 0..<20 {
                if i > 0 { try? await Task.sleep(nanoseconds: 150_000_000) }
                guard freeTransitionToken == token else { throw ModbusProtocolError.cancelled("手滑接管已取消") }
                current = (try? await refreshStatusNow()) ?? .unknown
                if current == .idle && !litaFreeSessionLive { litaIdleOK = true; break }
            }
            guard litaIdleOK else {
                throw ModbusProtocolError.deviceNotReady("LITA 机身尚未退回待机（当前 \(current.label)），为安全起见未自动重启泵；请点「立即停止」确认停泵后再试")
            }
        } else if current != .idle {
            // 先把自由目标清零泄压，避免带压切换冲击粉饼
            if current == .freeVariable {
                try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
                try? await Task.sleep(nanoseconds: 220_000_000)
            }
            guard freeTransitionToken == token else { throw ModbusProtocolError.cancelled("手滑接管已取消") }

            switch current {
            case .profile:
                try await pulseCoil(WDG.coilProfileToggle)
            case .manual:
                try await pulseCoil(WDG.coilManualToggle)
            case .freeVariable:
                try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
                if (try? await refreshStatusNow()) == .freeVariable {
                    try await pulseCoil(WDG.coilFreeVarToggle)
                }
            case .cleaning:
                try? await stopCleaningIfActive()
            default:
                break
            }

            var idleConfirmed = false
            for i in 0..<20 {
                if i > 0 {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                guard freeTransitionToken == token else { throw ModbusProtocolError.cancelled("手滑接管已取消") }
                current = (try? await refreshStatusNow()) ?? .unknown
                if current == .idle {
                    idleConfirmed = true
                    break
                }
            }
            guard idleConfirmed else {
                throw ModbusProtocolError.deviceNotReady("机身尚未退回待机（当前 \(current.label)），为安全起见未自动重启泵；请点「立即停止」确认停泵后再试")
            }
        }

        guard freeTransitionToken == token else { throw ModbusProtocolError.cancelled("手滑接管已取消") }
        try ensureBrewAllowedNow()
        freeSessionMode = mode
        try await startFreeVariable(mode: mode, target: clamped, expectedStopGen: startStopGen)

        if freeTransitionToken != token || startStopGen != stopGeneration {
            await stopBrewingWithEscalation()
            throw ModbusProtocolError.cancelled("手滑接管已取消")
        }
        // 确认机身固件已切入自由模式（最多轮询约 1.0s），避免启动后立即滑杆被 idle 状态拦截
        var confirmed = (runStatus == .freeVariable) || (usesLITAStageProtocol && litaFreeSessionLive)
        for i in 0..<6 where !confirmed {
            if i > 0 {
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            if freeTransitionToken != token || startStopGen != stopGeneration {
                await stopBrewingWithEscalation()
                throw ModbusProtocolError.cancelled("手滑接管已取消")
            }
            let st = (try? await refreshStatusNow()) ?? .idle
            confirmed = (st == .freeVariable) || (usesLITAStageProtocol && litaFreeSessionLive)
        }
        if !confirmed {
            log("自由模式启动后状态未确认到 freeVariable（当前 \(runStatus.rawValue)）")
        }
        // 先结束过渡期标记再 flush：defer 在函数退出才清 isFreeModeTransitioning，而 kickLiveFreeWorker 要求 !isFreeModeTransitioning，
        // 旧顺序会让过渡期间缓存的滑杆目标永远发不出去（LITA 报 .profile 时尤其明显）。
        if freeTransitionToken == token {
            isFreeModeTransitioning = false
            preFreeTransitionStatus = .idle
        }
        if freeLimitEnabled && !usesLITAStageProtocol {
            kickManualLimitWorker()
        } else {
            kickLiveFreeWorker()
        }
        switchDidSucceed = true
    }

    private func ensureIdleForAction() throws {
        guard runStatus == .idle || runStatus == .unknown else {
            throw ModbusProtocolError.deviceNotReady("机器当前为 \(runStatus.label)，请先停止当前流程")
        }
        try ensureBrewAllowedNow()
    }

    /// 底层防泵门禁：非上水模式缺水报警与所有故障码一律禁止启泵（上水模式 effectiveErrorCode 已将 1/8 归零）
    private func ensureBrewAllowedNow() throws {
        if effectiveErrorCode != 0 {
            throw ModbusProtocolError.deviceNotReady("存在缺水或故障报警（码 \(effectiveErrorCode)），已禁止启动水泵，请先处理报警")
        }
    }

    /// 内部取消/安全回滚专用：停泵失败不再静默吞掉，升级回调到 AppModel 全局安全自动停泵重试并写日志。
    private func stopBrewingWithEscalation() async {
        do {
            try await stopBrewing()
        } catch {
            let msg = "内部回滚停泵未确认：\(error.localizedDescription)，请立即按机身停止键确认"
            log(msg)
            onStopFailureNotice?(msg)
        }
    }

    private var activeStopStartedAt: Date = .distantPast
    private var activeStopToken: UUID? = nil

    private func preemptQueueForUserStop() {
        if var cur = activeCommand, !cur.isPulseStep, !cur.isSafetyStop {
            cur.abortRetries = true
            activeCommand = cur
        }
        let drop = commandQueue.filter { !$0.isPulseStep && !$0.isSafetyStop }
        commandQueue.removeAll { !$0.isPulseStep && !$0.isSafetyStop }
        for item in drop {
            item.continuation.resume(throwing: ModbusProtocolError.cancelled("已让位于安全停止"))
        }
        pumpQueue()
    }

    private func readTelemetryFastForStop() async -> MachineTelemetry? {
        guard !isMockMode else { return telemetry }
        guard let req = try? ModbusCodec.readHolding(address: WDG.telemetryBase, count: telemetryWordCount) else { return nil }
        guard let resp = try? await runModbus(req, expectedFC: 0x03, timeout: 0.32, allowRetry: false, label: "停止遥测快读", priorityFirst: true, isBackgroundPoll: false, isPulseStep: false, safetyStop: true) else { return nil }
        guard let t = try? ModbusCodec.parseTelemetry(resp, weightSource: weightSource) else { return nil }
        telemetry = t
        lastPollAt = Date()
        return t
    }

    private func readLITAStatusFastForStop() async -> MachineRunStatus? {
        if isMockMode { return runStatus }
        let firstMode = statusCoilReadMode
        let modes = Array(Set(firstMode == 2 ? [2] : [2, firstMode]))
        // 固定 2 优先，最多再试一次当前首选模式（2 次快读封顶，避免多模式循环阻塞停止）
        let ordered = modes.sorted { $0 == 2 && $1 != 2 }
        for m in ordered.prefix(2) {
            if let s = try? await readStatusWithMode(m, isBackgroundPoll: false, safetyStop: true), s != .unknown {
                statusCoilReadMode = m
                runStatus = s
                return s
            }
        }
        return nil
    }

    func stopBrewing() async throws {
        cancelLITAManualTimerSupervision()
        hostCurveGeneration &+= 1
        hostCurveTask?.cancel()
        hostCurveTask = nil
        manualLimitTask?.cancel()
        manualLimitTask = nil
        isManualLimitRunning = false
        limitEngagedNow = false
        stopGeneration &+= 1
        freeTransitionToken = UUID()
        isFreeModeTransitioning = false
        preFreeTransitionStatus = .idle
        pendingLiveFreeTarget = nil
        liveFreeTimerTask?.cancel()
        liveFreeTimerTask = nil
        liveFreeLastSentValues = nil
        litaIdleWatchdog.reset()
        pendingLiveFreeTarget = nil
        // 全局停泵互斥：停止窗口（5.5s）内任何自动停/手动停/重入调用直接复用同一个停止任务等待结果——
        // 绝不 preempt 它的队列、绝不递增 dataStopEpoch 或 cancel 它，杜绝把在途停止打成 .cancelled 后误判失败再补第二枪 toggle。
        if let running = activeStopTask {
            let age = Date().timeIntervalSince(activeStopStartedAt)
            if DataBrewStopLogic.shouldCoalesceActiveStop(activeAgeS: age) {
                log("复用进行中的停止任务（已运行 \(String(format: "%.1f", age))s），共享停机结果不重复发脉冲")
                return try await running.value
            }
            log("上一次停止任务超过 5.5s 仍未收尾，发起新一轮停止核验")
        }
        preemptQueueForUserStop()
        dataStopEpoch &+= 1
        let myStopEpoch = dataStopEpoch
        cancelStaleDataStopCommands(keepEpoch: myStopEpoch)
        let token = UUID()
        let t = Task { @MainActor in
            try await self.stopBrewingInternal(stopEpoch: myStopEpoch)
        }
        activeStopTask = t
        activeStopToken = token
        activeStopStartedAt = Date()
        defer {
            if self.activeStopToken == token {
                self.activeStopTask = nil
                self.activeStopToken = nil
                clearHostCurvePublishedState()
            }
        }
        try await t.value
    }

    /// 只有实时读到的真实状态仍处于运行模式，才允许重发 toggle 脉冲（杜绝把已停的机器重新启动）
    private func isStillInMode(_ targetMode: MachineRunStatus) async throws -> Bool {
        for _ in 0..<2 {
            if let st = try? await refreshStatusNow() { return st == targetMode }
        }
        throw ModbusProtocolError.deviceNotReady("停止后确认状态读取失败（蓝牙通信异常）；请立即观察机身，若仍在出水请按机身停止键")
    }

    private func isLITAPumpActive() async throws -> Bool {
        for _ in 0..<2 {
            if let st = try? await refreshStatusNow() {
                return st == .profile || st == .freeVariable || st == .manual
            }
        }
        throw ModbusProtocolError.deviceNotReady("停止后确认状态读取失败（蓝牙通信异常）；请立即观察机身，若仍在出水请按机身停止键")
    }

    /// LITA 实时状态感知精确停泵（v0.10.12 安全重写）：
    /// 1) 绝不使用 154 裸三通阀线圈；只按启动通道与实时状态选官方 brew toggle 150 或自由会话线圈 157；
    /// 2) 停止确认联合「线圈状态 + 两次独立新鲜遥测的 1405 计时增量与 1411 泵水量增量」，窗口 ≥0.3s，杜绝残压误判和状态位延迟误补开泵；
    /// 3) 单个停止流程同一通道最多发 2 次脉冲，且第 2 次必须有「泵仍在推进」的实据；严禁 toggle 连打把刚停的机器重新启动；
    /// 4) 所有出口统一清理自由会话标志并尽力恢复进入前的 reg 15。
    private func stopLITAWithCoil150() async throws {
        defer {
            litaFreeSessionLive = false
            litaSessionIdleStopTicks = 0
            litaIdleFirstShotClockS = nil
            litaIdleWatchdog.reset()
        }

        var s: MachineRunStatus = .unknown
        for _ in 0..<2 {
            if let st = await readLITAStatusFastForStop(), st != .unknown { s = st; break }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        guard s != .unknown else {
            log("LITA 停止请求：连续 2 次读取机身实时状态失败，为防止误开泵未发送任何 toggle 脉冲")
            throw ModbusProtocolError.deviceNotReady("无法确认 LITA 机身当前状态（蓝牙无响应），为防止误开泵未发送停止信号；请立即按机身停止键！")
        }

        switch s {
        case .profile, .freeVariable, .manual:
            let freeCoilOn = await readLITAFreeRunCoilOnNow()
            let targetCoil = LITAStopSelector.resolveInitialStopCoil(status: s, lastChannel: litaLastPumpChannel, freeLive: litaFreeSessionLive, freeRunCoilOn: freeCoilOn)
            log("LITA 停止首发通道：状态=\(s.rawValue)，lastChannel=\(litaLastPumpChannel)，freeLive=\(litaFreeSessionLive)，c193=\(String(describing: freeCoilOn)) -> coil \(targetCoil)")
            try await stopLITAChannelUntilPumpStill(preferredCoil: targetCoil, allowInitialPulse: true)
            litaLastPumpChannel = WDG.coilProfileToggle
            log("LITA 停泵已确认（目标线圈 \(targetCoil)，1405 计时/1411 水量泵活实据核验通过）")
            await restoreLITAReg15AfterSessionIfNeeded()
        case .cleaning, .waterFlow:
            try? await pulseCoil(WDG.coilCleaningToggle, overrideHoldMs: LITAControlPolicy.litaStopFirstHoldMs)
            log("已发送 LITA 清洁/热水停止脉冲（155）")
        case .idle:
            if litaFreeSessionLive {
                // 线圈报 idle 但 App 仍持有自由会话标记：先看真实泵活证据（1411 水量或 1405 计时在走），再决定补 157 还是不点！
                // 旧实现不看泵活直接连点最多 2 次 157——若机器刚刚自停，这一下 157 会把泵重新启动！
                try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
                liveFreeLastSentValues = [0, 0]
                try await stopLITAChannelUntilPumpStill(preferredCoil: WDG.coilFreeVarToggle, allowInitialPulse: false)
                litaLastPumpChannel = WDG.coilProfileToggle
            } else {
                // 线圈报 idle 但无自由标记：同样先双采样验证 1405/1411 泵活，仅当确有泵水时才对本机上次启动通道（150）发停止脉冲；
                // 泵未推进则内部零脉冲直接返回（杜绝线圈漏报时机器出水却停不了，同时绝不向真待机误发 toggle）。
                let ch = self.litaLastPumpChannel == WDG.coilFreeVarToggle ? WDG.coilFreeVarToggle : WDG.coilProfileToggle
                try await stopLITAChannelUntilPumpStill(preferredCoil: ch, allowInitialPulse: false)
                log("LITA 状态报待机时的泵活核验完成（有泵活已按原通道停泵，无泵活未发脉冲）")
            }
            await restoreLITAReg15AfterSessionIfNeeded()
        default:
            // 拨杆半行程/非典型组合：快采样物理推水（不看 1405 计时），确有出水才按配对通道停一次，否则安全快速返回
            let b1 = await readTelemetryFastForStop()
            try? await Task.sleep(nanoseconds: 350_000_000)
            let b2 = await readTelemetryFastForStop()
            let vd: Double? = (b1 != nil && b2 != nil) ? max(0, b2!.volumeMl - b1!.volumeMl) : nil
            let pushing = LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: vd, pressureBar: b2?.pressureBar ?? 0)
            log("LITA 机身处于「\(s.label)」，物理推水复核 pushing=\(pushing), vDelta=\(String(describing: vd))")
            if pushing {
                let ch = (litaLastPumpChannel == WDG.coilFreeVarToggle && litaFreeSessionLive) ? WDG.coilFreeVarToggle : WDG.coilProfileToggle
                try await stopLITAChannelUntilPumpStill(preferredCoil: ch, allowInitialPulse: true)
            } else {
                log("LITA 非典型状态但未检测到物理推水，不盲目发 toggle，结束停止流程")
            }
        }
    }

    /// 对指定安全停止通道（150 或 157）做实据闭环停止：
    /// - allowInitialPulse=false（进入时线圈已报 .idle）：必须先采两帧遥测证明泵确实还在动（1405 或 1411 推进），才发脉冲；
    /// - allowInitialPulse=true（线圈确认在运行）：立即首发脉冲；
    /// - 脉冲后每 ~320ms 联合采样线圈与新鲜遥测增量：只要 1405/1411 还在走就最多对本通道补发（总脉冲数 ≤2）；
    /// - 连续两次有效间隔（≥0.28s 墙钟差）观测到计时与水量均不推进，即确认泵物理上已停（不再因状态位延迟补 toggle 重开泵）。
    /** 直读线圈 193（自由运行状态位，bit0）当前是否点亮；读不到返回 nil（区分于明确 false） */
    private func readLITAFreeRunCoilOnNow() async -> Bool? {
        guard let reqB = try? ModbusCodec.readCoils(address: 193, count: 8) else { return nil }
        guard let rB = try? await runModbus(reqB, expectedFC: 0x01, timeout: 0.26, allowRetry: false,
                                            label: "停泵判C193", priorityFirst: true, isBackgroundPoll: false, isPulseStep: false) else { return nil }
        guard let b = (try? ModbusCodec.coilBytes(rB))?.first else { return nil }
        return (b & 0x01) != 0
    }

    /// 04-protocol 硬前提：线圈 157 只在 reg15==4 时按下沿才生效。仅当明确读到非 4 时写回 4 并核验；读超时/写失败不阻断后续停止脉冲。
    private func prepareLITAReg15ForFreeStopIfNeeded() async {
        if let cur = try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.28, allowRetry: false), cur != WDG.freeVarPrepareValue {
            log("LITA 157 停止前检测到 reg15=\(cur) != 4，快写 reg15=4 保证 157 按下沿有效（不阻塞多轮回读）")
            try? await writeSingle(WDG.regFreeVarPrepare, value: WDG.freeVarPrepareValue, timeout: 0.35, allowRetry: false)
        }
    }

    private func sendLITAStopPulseOnce(_ coil: Int, holdMs: Int) async throws {
        var guardTicks = 0
        while pulseGateActive && guardTicks < 25 {
            try? await Task.sleep(nanoseconds: 40_000_000)
            guardTicks += 1
        }
        if coil == WDG.coilFreeVarToggle {
            try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
            liveFreeLastSentValues = [0, 0]
            await prepareLITAReg15ForFreeStopIfNeeded()
        }
        try await pulseCoil(coil, overrideHoldMs: holdMs)
    }

    private func litaWallSeconds() -> Double {
        Date().timeIntervalSince1970
    }

    /// LITA 安全停止闭环（对齐 EE SafetyPolicy 落地参数 stopLanding=1.5s / stopSettle=2s）：
    /// - 停止脉冲使用停止专用 hold（首发 30ms / 补停 45ms，空中高电平约 50-80ms），不用启动 0ms 防误触档。
    /// - 首发脉冲后先静默落地 1.25s，绝不 320ms 就补第二下 toggle 把正在停的自由泵重新点着。
    /// - 判泵活铁证只用新鲜遥测 1405 时钟推进（>=0.15s）或 1411 水量增长（>=1.5mL）；
    ///   状态线圈位延迟清零或稀疏误报 .profile 绝不单独触发补脉冲。
    /// - 两拍独立新鲜遥测确认 1405/1411 停走即判定物理停泵成功返回；同通道/复查修正通道最多 2 次脉冲。
    private func stopLITAChannelUntilPumpStill(preferredCoil: Int, allowInitialPulse: Bool) async throws {
        var coil = preferredCoil == WDG.coilFreeVarToggle ? WDG.coilFreeVarToggle : WDG.coilProfileToggle
        var pulsesSent = 0

        if !allowInitialPulse {
            // 状态位报 idle（拨杆暂停常见）：仅凭 1411 水量增长或高压微涨判定物理推水，严禁拿 1405 程序计时走字去 toggle 把泵点着！
            let b1 = await readTelemetryFastForStop()
            try? await Task.sleep(nanoseconds: 380_000_000)
            let b2 = await readTelemetryFastForStop()
            let vd0: Double? = (b1 != nil && b2 != nil) ? max(0, b2!.volumeMl - b1!.volumeMl) : nil
            let moving0 = LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: vd0, pressureBar: b2?.pressureBar ?? 0)
            if !moving0 {
                log("LITA 状态为待机且未发生物理推水（vDelta=\(String(describing: vd0))，已弃用 1405 计时判泵活），确认未出水不发 toggle")
                litaLastPumpChannel = WDG.coilProfileToggle
                return
            }
        }

        try await sendLITAStopPulseOnce(coil, holdMs: LITAControlPolicy.litaStopFirstHoldMs)
        pulsesSent = 1
        var lastPulseAtS = litaWallSeconds()
        log("LITA 停止第 1 次脉冲已发（coil \(coil)，hold=\(LITAControlPolicy.litaStopFirstHoldMs)ms），进入落地静默窗口")

        var prevT = await readTelemetryFastForStop()
        var prevWallS = litaWallSeconds()
        let landingRemainS = Double(LITAControlPolicy.litaStopLandingMs) / 1_000_000_000.0 - (litaWallSeconds() - lastPulseAtS)
        if landingRemainS > 0 {
            try? await Task.sleep(nanoseconds: UInt64(landingRemainS * 1_000_000_000))
        }

        var stillStreak = 0
        var idleStatusStreak = 0
        var skipObsSleep = false
        for obs in 0..<5 {
            if !skipObsSleep {
                try? await Task.sleep(nanoseconds: min(LITAControlPolicy.litaStopObsIntervalNs, 380_000_000))
            }
            skipObsSleep = false

            let tNow = await readTelemetryFastForStop()
            let stNow = (await readLITAStatusFastForStop()) ?? runStatus
            let nowWallS = litaWallSeconds()
            let sincePulseS = nowWallS - lastPulseAtS

            var volumeDelta: Double? = nil
            if let prev = prevT, let nowT = tNow {
                volumeDelta = max(0, nowT.volumeMl - prev.volumeMl)
            }
            let pushing = LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: volumeDelta, pressureBar: tNow?.pressureBar ?? 0)
            let sampleFreshEnough = (prevT != nil && tNow != nil && (nowWallS - prevWallS) >= 0.25)

            log("LITA 停泵落地观察#\(obs)：st=\(stNow.rawValue)，vDelta=\(String(describing: volumeDelta))，p=\(String(describing: tNow?.pressureBar))，距脉冲=\(String(format: "%.2f", sincePulseS))s，pulses=\(pulsesSent)")

            if pushing && sampleFreshEnough {
                stillStreak = 0
                idleStatusStreak = 0
                if sincePulseS >= LITAControlPolicy.litaStopMinPulseGapMs {
                    if pulsesSent < 2 {
                        let freeCoilNow = await readLITAFreeRunCoilOnNow()
                        let nextCoil = LITAStopSelector.resolveRetryStopCoil(firstCoil: coil, freeRunCoilOn: freeCoilNow, freeLive: litaFreeSessionLive)
                        log("LITA 落地后仍实测物理推水（vDelta=\(String(describing: volumeDelta))），复查 c193=\(String(describing: freeCoilNow)) -> 补停 coil \(nextCoil)")
                        try await sendLITAStopPulseOnce(nextCoil, holdMs: LITAControlPolicy.litaStopRetryHoldMs)
                        coil = nextCoil
                        pulsesSent = 2
                        lastPulseAtS = litaWallSeconds()
                        prevT = await readTelemetryFastForStop()
                        prevWallS = litaWallSeconds()
                        // 第 2 次脉冲后再次给足落地窗口：1150ms + 下轮 360ms ≈ 1.51s 后再判
                        try? await Task.sleep(nanoseconds: 1_150_000_000)
                        skipObsSleep = true
                        continue
                    } else {
                        let msg = "LITA 停止指令后机身仍在推水（coil \(coil) 已发 2 次脉冲且 1411 水量仍增长），请立即按咖啡机机身停止键！"
                        log(msg)
                        onStopFailureNotice?(msg)
                        throw ModbusProtocolError.deviceNotReady(msg)
                    }
                }
            } else {
                // 物理未推水：即便 1405 计时仍在走（拨杆暂停/浸泡）也判定停泵，绝不补脉冲
                if tNow != nil {
                    stillStreak += 1
                    if stillStreak >= 2 {
                        log("LITA 物理停泵确认成功（1411/压力连续 2 拍无推水，共发 \(pulsesSent) 次停止脉冲）")
                        if coil == WDG.coilFreeVarToggle { litaLastPumpChannel = WDG.coilProfileToggle }
                        return
                    }
                } else {
                    stillStreak = 0
                }
                if stNow == .idle {
                    idleStatusStreak += 1
                    if idleStatusStreak >= 3 {
                        log("LITA 连续 3 拍状态为待机且未观测到物理推水，确认停泵完成")
                        return
                    }
                } else { idleStatusStreak = 0 }
            }

            if let tNow {
                prevT = tNow
                prevWallS = nowWallS
            }
        }

        // 循环耗尽（多为连续丢包未凑齐静止拍数）：做最后一次双采样复核，停走即成功
        let f1 = await readTelemetryFastForStop()
        try? await Task.sleep(nanoseconds: 380_000_000)
        let f2 = await readTelemetryFastForStop()
        // 只有两次遥测都成功读到且确认无物理推水，才判定停泵成功；丢包读不到绝不算停稳
        guard let t1 = f1, let t2 = f2 else {
            let msgMiss = "LITA 停泵末次复核未能读到有效遥测（蓝牙丢包），无法确认物理停泵，请立即按咖啡机机身停止键确认！"
            onStopFailureNotice?(msgMiss)
            throw ModbusProtocolError.deviceNotReady(msgMiss)
        }
        let fcd: Double = t2.elapsedSeconds - t1.elapsedSeconds
        let fvd: Double = max(0, t2.volumeMl - t1.volumeMl)
        let finalStill = !LITAStopSelector.isPumpPhysicallyPushing(volumeDeltaMl: fvd, pressureBar: t2.pressureBar)
        if finalStill {
            log("LITA 停泵末次复核无物理推水，判定物理停泵成功")
            litaLastPumpChannel = WDG.coilProfileToggle
            return
        }
        let msg2 = "LITA 停止后未能确认停泵（末次 cDelta=\(fcd), vDelta=\(fvd)），请按咖啡机机身停止键确认！"
        onStopFailureNotice?(msg2)
        throw ModbusProtocolError.deviceNotReady(msg2)
    }

    private func litaIsBrewRunningSafe() async throws -> Bool {
        let s = try await refreshStatusNow()
        return s == .profile || s == .manual || s == .freeVariable
    }

    /// 自由会话/手动启动未确认出水时的安全清理：绝不盲发 toggle；仅在确认机身处于运行态时发对应停止线圈，并恢复 LITA 寄存器配置。
    private func rollbackLITAUnconfirmedStart(reason: String, shotClockAdvanced: Bool = false) async {
        log("LITA \(reason)：开始安全回滚检查")
        litaFreeSessionLive = false
        litaSessionIdleStopTicks = 0
        litaIdleFirstShotClockS = nil
        litaIdleWatchdog.reset()
        // 自由会话目标先尝试清零（只写 1419 不是 toggle，不会启动待机泵）
        try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
        var st: MachineRunStatus = .unknown
        for _ in 0..<2 {
            if let s = try? await refreshStatusNow(), s != .unknown { st = s; break }
        }
        if st == .profile || st == .manual || st == .freeVariable {
            let freeCoilOn = await readLITAFreeRunCoilOnNow()
            let coil = LITAStopSelector.resolveInitialStopCoil(status: st, lastChannel: litaLastPumpChannel, freeLive: false, freeRunCoilOn: freeCoilOn)
            log("LITA 回滚：确认机身仍在 \(st.label)，c193=\(String(describing: freeCoilOn))，执行安全停止通道 \(coil)（不碰 154）")
            do {
                try await stopLITAChannelUntilPumpStill(preferredCoil: coil, allowInitialPulse: true)
            } catch {
                log("LITA 回滚停泵异常（内部已触发安全升级）：\(error.localizedDescription)")
            }
        } else if st == .unknown {
            log("LITA 回滚警告：机身状态读取失败，未发送任何 toggle 脉冲；若正在出水请立即按机身停止键")
            onStopFailureNotice?("LITA 启动回滚时无法读取机身状态，请立即确认并按机身停止键！")
        } else if shotClockAdvanced {
            // 状态位报待机但本次曾观测到走时/清零：用 157 通道「先双采样验泵活、有泵活才发、已自停则零脉冲」，绝不把已停机器重新点着
            log("LITA 回滚：状态位报待机但曾观测走时，用 157 通道做先验泵活的复核停泵")
            do {
                try await stopLITAChannelUntilPumpStill(preferredCoil: WDG.coilFreeVarToggle, allowInitialPulse: false)
            } catch {
                log("LITA 回滚 157 复核停泵异常：\(error.localizedDescription)")
            }
        } else {
            log("LITA 回滚确认：机身处于待机（\(st.label)），未发送任何启停脉冲")
        }
        // 清理自由模式请求态残留（reg 15 = 4 会让后续实体 M 键 / 150 响应异常），仅在当前确为 >=4 或有待恢复快照时写回安全值
        let fallback15 = LITAControlPolicy.safeRestoredReg15(litaReg15BeforeFreeSession)
        let hadMemSnapshot15 = litaReg15BeforeFreeSession != nil
        var reg15RestoredOK = false
        if let cur15 = try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.8) {
            if cur15 >= 4 || hadMemSnapshot15 {
                let rb = await setLITAReg15Verified(fallback15)
                reg15RestoredOK = (rb >= 0 && rb < 4)
                if !reg15RestoredOK {
                    log("LITA 回滚恢复 reg 15 回读仍 \(rb)，保留持久化待恢复记录（目标 \(fallback15)）")
                }
            } else {
                reg15RestoredOK = true
            }
        }
        litaReg15BeforeFreeSession = nil
        persistLITAPendingReg15Restore(reg15RestoredOK ? nil : fallback15)
        try? await writeSingle(WDG.profileModeRegister, value: lastLITAModeWord)
        _ = try? await refreshStatusNow()
    }

    /// LITA 自由手滑握手自测（v0.10.12 对齐 GeeFlow startFreeVariableBrewing 官方序列 + Crema 单向精准脉冲）：
    /// 序列：reg87=2 → reg15=4 → reg1459(0压/1流) → 1419=[0,0] → 单向精准点动 157 → 1419=[0,0]（GeeFlow 在脉冲后写 0 目标）；
    /// 确认活跃之前只保持 0 目标、绝不往未切入自由模式的机身写非零 1419（防非零目标干扰 157 握手导致「157/1419 握手未响应」）；
    /// 确认活跃瞬间一次性下发用户滑轨的最新手指位置（握手期间滑杆推到哪里都跟手），之后 1419 全部交给统一 liveFreeWorker 单一写入。
    /// LITA 自由手滑启动（v0.10.14 对照 v0.10.6 真机验证版 + Exact Extract freeRunStartGrace 恢复）：
    /// 序列：reg87=2 → reg15=4 → reg1459(0压/1流) → 原子点动 157（FC05 回执同步，首试 0ms / 二次 35ms）→ 写 1419=[0,0]；
    /// 关键修复：脉冲 157 发出后立即开启启动宽限期 `litaFreeSessionLive = true`，允许滑杆实时 1419 下发（v0.10.13 握手前锁死 1419 又等泵动确认，形成死锁）；
    /// 14 拍循环内每拍同步手指最新目标，用「coil 193（官方分段读）/ 1405 走时 / 压力 / 水量」判活；两轮未确认或取消时安全回滚并把 reg 15 恢复为 <4 的安全值。
    /// 157 自由启动专用精确原子脉冲：ON 严格等 FC05 echo，在 BLE 回执回调栈内立即（或精准延时 dMs）直发 OFF，
    /// 保证机身端高电平稳定在预期窗口且不受 MainActor 卡顿影响；OFF 释放幂等，超时自动走标准队列补发兜底，绝不残留高电平。
    private func pulseLITAFreeStartPrecise(coil: Int, postEchoHoldMs: Int) async throws -> String {
        guard isConnected, !isMockMode else { throw ModbusProtocolError.deviceNotReady("机器未连接") }
        while litaPulseBusy {
            if Task.isCancelled { throw ModbusProtocolError.cancelled("点动已取消") }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        litaPulseBusy = true
        defer {
            precisePulseToken = UUID()
            precisePulseOffFrame = nil
            precisePulseExpectedOff = nil
            litaPulseBusy = false
            pumpQueue()
        }

        let onReq = try ModbusCodec.writeCoil(address: coil, on: true)
        let offReq = try ModbusCodec.writeCoil(address: coil, on: false)

        func releaseFallback() async {
            precisePulseToken = UUID()
            precisePulseOffFrame = nil
            precisePulseExpectedOff = nil
            _ = try? await runModbus(offReq, expectedFC: 0x05, timeout: 1.0, allowRetry: true, label: "脉冲兜底 OFF", isPulseStep: true)
        }

        let t0 = Date()
        precisePulseToken = UUID()
        precisePulseOffReceived = false
        precisePulseOffDispatched = false
        precisePulseOffDelayMs = postEchoHoldMs
        precisePulseExpectedOff = offReq
        precisePulseOffFrame = offReq

        do {
            _ = try await runModbus(onReq, expectedFC: 0x05, timeout: 0.5, allowRetry: false,
                                    label: "精确脉冲 ON \(coil)", isPulseStep: true)
        } catch {
            litaLastPulseNote = "p\(coil):pxExtra\(postEchoHoldMs)/ON未回执已补OFF"
            await releaseFallback()
            throw error
        }

        // 若同步钩子已发出 OFF（dispatched=true）直接等 OFF echo；若钩子尚未触发（极端队列路径）兜底补发 OFF
        let offWaitStart = Date()
        while Date().timeIntervalSince(offWaitStart) < 0.45 {
            if precisePulseOffReceived { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        if !precisePulseOffReceived {
            await releaseFallback()
        } else {
            precisePulseToken = UUID()
            precisePulseExpectedOff = nil
        }
        let totalMs = Date().timeIntervalSince(t0) * 1000.0
        let note = String(format: "p%d:pxD%d/sync=%d/tot%.0fms", coil, postEchoHoldMs, precisePulseOffDispatched ? 1 : 0, totalMs)
        litaLastPulseNote = note
        return note
    }

    private func startLITAFreeVariableWithHandshake(mode: StagePriority, target: Double, expectedStopGen: Int?) async throws {
        if mode == .flow && !capabilities.supportsFlowControl {
            throw ModbusProtocolError.invalidArgument("\(machineModel.displayName) 为单泵机型，不支持变流手滑")
        }
        cancelLITAManualTimerSupervision()
        liveFreeTimerTask?.cancel()
        liveFreeTimerTask = nil
        pendingLiveFreeTarget = nil
        // 不预置 liveFreeLastSentValues = [0,0]，保证启动后一定无条件清一次 1419=[0,0]，防机身残留上次 0x058B 目标
        liveFreeLastSentValues = nil
        // 若调用方传入了非零初始目标且当前滑轨仍在 0，则同步到手滑目标状态
        if target > 0 {
            if mode == .pressure && freeTargetPressure <= 0.05 { freeTargetPressure = target }
            if mode == .flow && freeTargetFlow <= 0.05 { freeTargetFlow = target }
        }

        let origReg15Raw = (try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.6)) ?? 0
        let origReg15 = LITAControlPolicy.safeRestoredReg15(origReg15Raw)
        litaReg15BeforeFreeSession = origReg15
        persistLITAPendingReg15Restore(origReg15)
        lastLITAModeWord = LITAControlPolicy.stageRealMode(isWeight: false, isLita: true)
        isLITAHandshakeInFlight = true
        litaStartupQuietUntil = Date().addingTimeInterval(28.0)
        litaProbePeakPressure = 0
        litaProbeMaxClockRaw = -1
        litaProbeSawRunCoil = false
        litaFirstFreePulseDiag = ""
        litaLastSeqWriteDiag = ""
        defer {
            litaStartupSeqGate = false
            isLITAHandshakeInFlight = false
            litaStartupQuietUntil = .distantPast
        }

        var didRollback = false
        var sawClockAdvance = false
        func performRollback(_ reason: String) async {
            guard !didRollback else { return }
            didRollback = true
            litaFreeSessionLive = false
            await rollbackLITAUnconfirmedStart(reason: reason, shotClockAdvanced: sawClockAdvance)
            let rb15 = await setLITAReg15Verified(origReg15)
            let extra15OK = (rb15 >= 0 && rb15 < 4)
            if !extra15OK {
                log("LITA 回滚补写 reg15=\(origReg15) 暂未确认（回读 \(rb15)），保留持久化恢复记录")
            }
            try? await writeSingle(WDG.profileModeRegister, value: lastLITAModeWord)
            litaFreeSessionLive = false
            litaSessionIdleStopTicks = 0
            litaIdleFirstShotClockS = nil
            litaIdleWatchdog.reset()
            litaReg15BeforeFreeSession = nil
            if extra15OK { persistLITAPendingReg15Restore(nil) }
            _ = try? await refreshStatusNow()
        }

        // 核心 4 步序列严格对齐 GeeFlow / Exact Extract 官方验证序列，并在 litaStartupSeqGate 总线门禁内执行，
        // 期间后台轮询/读帧一律不派发，15=4 与 1459 与 157 之间零插帧：
        //   reg15=4（写模式） → 1459（0=压力,1=流量） → 157 精确脉冲 → 1419=[0,0]（清 0x058B 残留）
        func writeSeqReg(_ address: Int, value: Int, useFC10: Bool, label: String) async throws {
            let req = useFC10
                ? (try ModbusCodec.writeRegisters(address: address, values: [value]))
                : (try ModbusCodec.writeRegister(address: address, value: value))
            let fc: UInt8 = useFC10 ? 0x10 : 0x06
            _ = try await runModbus(req, expectedFC: fc, timeout: 0.5, allowRetry: true, label: label, isPulseStep: true)
        }

        func runCoreSequence(useFC10: Bool, delayMs: Int) async throws -> String {
            litaStartupSeqGate = true
            defer {
                litaStartupSeqGate = false
                pumpQueue()
            }
            // 1) reg15 = 4（自由模式硬前提：STM32 仅在 mode reg 0x0F == 4 时响应 157 启动自由会话）
            try await writeSeqReg(WDG.regFreeVarPrepare, value: WDG.freeVarPrepareValue, useFC10: useFC10, label: "序列reg15=4")
            // 2) 1459 优先级（严格 try await 确认写入回执，不 try? 吞错）
            try await writeSeqReg(WDG.regFreeVarMode, value: mode == .pressure ? 0 : 1, useFC10: useFC10, label: "序列1459=\(mode == .pressure ? 0 : 1)")
            litaLastSeqWriteDiag = "\(useFC10 ? "FC10" : "FC06")15=4/1459=\(mode == .pressure ? 0 : 1)echoOK"
            // 3) 157 精确原子脉冲（ON echo 同栈直发 OFF，机身端高电平精确可控）
            let pNote: String
            do {
                pNote = try await pulseLITAFreeStartPrecise(coil: WDG.coilFreeVarToggle, postEchoHoldMs: delayMs)
            } catch {
                // ON echo 丢失但已兜底补 OFF：ON 可能已触发机身，交给后续确认探针核实真实状态
                log("LITA 157 精确脉冲回执异常（已补 OFF），交由确认探针核实：\(error.localizedDescription)")
                pNote = "p157:pxD\(delayMs)/ONerr"
            }
            // 4) OFF 后无条件立即写 1419=[0,0]，防机身按上次残留目标运行（GeeFlow / Exact Extract 同款动作）
            let clearReq = try ModbusCodec.writeRegisters(address: WDG.regFreeVarTargetBase, values: [0, 0])
            _ = try? await runModbus(clearReq, expectedFC: 0x10, timeout: 0.5, allowRetry: true, label: "序列清1419=0", isPulseStep: true)
            liveFreeLastSentValues = [0, 0]
            return pNote
        }

        litaStartupQuietUntil = Date().addingTimeInterval(24.0)
        let baseProbe = await probeLITAStartup(withCoils: true)
        let baseTelemetry = try? await readTelemetryNow()
        let errCode = (baseProbe.map { $0.errorCode > 0 } ?? false) ? (baseProbe?.errorCode ?? 0) : (baseTelemetry?.errorCode ?? 0)
        if errCode != 0 {
            litaReg15BeforeFreeSession = nil
            isLITAHandshakeInFlight = false
            throw ModbusProtocolError.deviceNotReady("LITA 机身当前报警码 \(errCode)（如缺水/传感告警），报警未清除时按启动键只清故障不出水；请先在机身上排除并清除报警。")
        }
        let baseVolume = baseProbe?.volumeMl ?? baseTelemetry?.volumeMl
        let bStr = baseProbe.map { String(format: "%.1f", $0.clockS) } ?? "nil"
        log("LITA 手滑握手开始（原 reg15=\(origReg15Raw) 快照=\(origReg15)，模式 \(mode.label)，基线1405=\(bStr)，官方4步序列+精确157脉冲）")

        // 三档参数：(是否用FC10写配置, ON echo后再延时发出OFF的毫秒数)
        // 机身端实际高电平 ≈ (ON echo回程 12~20ms + OFF去程 12~20ms) + delayMs ≈ 24~40ms + delayMs：
        // 档1 delay=0 → 机身端约 24~40ms；档2 delay=16 → 机身端约 40~56ms（正中官方 HCI 抓包 43–54ms 短按 toggle 窗）；档3 delay=55 → 约 79~95ms（GeeFlow 100ms 窗）
        let configs: [(Bool, Int)] = [(false, 0), (false, 16), (true, 55)]
        var lastElapsedSeen: Double? = baseProbe?.clockS

        for attempt in 0..<configs.count {
            litaStartupQuietUntil = Date().addingTimeInterval(16.0)
            if attempt > 0 {
                let idleOK = await confirmLITASafeForNextAttempt()
                if !idleOK {
                    // 未确认静止时分两种情况：若机身其实已处于自由运行态，说明 157 已生效只是探针未捕获早期信号——直接认成功开放手滑，绝不补发 157 把泵 toggle 关掉！
                    let stNow = (try? await refreshStatusNow()) ?? runStatus
                    if stNow == .freeVariable {
                        litaFreeSessionLive = true
                        litaLastPumpChannel = WDG.coilFreeVarToggle
                        log("LITA 手滑补试前确认机身已在自由模式运行（freeVariable），直接开放滑轨跟手，不再补发脉冲")
                        return
                    }
                    log("LITA 手滑第 \(attempt) 轮补试前探针未确认机身静止（状态 \(stNow.label)），停止补试避免误 toggle")
                    break
                }
            }

            let (useFC10, dMs) = configs[attempt]
            do {
                litaFreeSessionLive = false
                litaIdleWatchdog.reset()
                litaSessionIdleStopTicks = 0
                litaIdleFirstShotClockS = nil

                let pulseNote = try await runCoreSequence(useFC10: useFC10, delayMs: dMs)
                if attempt == 0 { litaFirstFreePulseDiag = pulseNote }
                log("LITA 手滑第 \(attempt + 1) 轮序列已下发：\(litaLastSeqWriteDiag)，\(pulseNote)")

                // OFF 后立刻开放滑轨实时跟手（对齐 GeeFlow/Exact Extract：无长时间阻塞门禁，用户推滑杆立即加压出水）
                freeSessionMode = mode
                litaFreeSessionLive = true
                litaLastPumpChannel = WDG.coilFreeVarToggle
                litaIdleWatchdog.reset()
                litaSessionIdleStopTicks = 0
                litaIdleFirstShotClockS = nil
                kickLiveFreeWorker()

                var lastWrittenLiveVals: [Int] = [0, 0]
                let initialTarget = mode == .flow ? freeTargetFlow : freeTargetPressure
                let initialVals = FreehandLiveLogic.registerValues(mode: mode, target: initialTarget)
                if initialVals != [0, 0] {
                    try? await writeBlock(WDG.regFreeVarTargetBase, values: initialVals, timeout: 0.55, allowRetry: true)
                    lastWrittenLiveVals = initialVals
                    liveFreeLastSentValues = initialVals
                }

                let roundDeadline = Date().addingTimeInterval(4.2)
                var prevClockRaw: Int? = baseProbe.map { $0.clockRaw } ?? nil
                var sawUserNonZeroTarget = false // 初始目标只是残留值，绝不算用户推杆/泵活证据
                var confirmedOK = false
                var confirmedStatusLabel = "探针"
                var confirmedPressure = 0.0
                var confirmedClockS = 0.0

                while Date() < roundDeadline {
                    if Task.isCancelled || (expectedStopGen != nil && expectedStopGen != stopGeneration) {
                        await performRollback("手滑启动被用户取消")
                        throw ModbusProtocolError.cancelled("已请求停止，取消 LITA 自由手滑启动")
                    }

                    let curMode = freeSessionMode
                    let curTarget = curMode == .flow ? freeTargetFlow : freeTargetPressure
                    if curTarget > 0.3 { sawUserNonZeroTarget = true }
                    let curVals = FreehandLiveLogic.registerValues(mode: curMode, target: curTarget)
                    if curVals != lastWrittenLiveVals {
                        try? await writeBlock(WDG.regFreeVarTargetBase, values: curVals, timeout: 0.6, allowRetry: true)
                        lastWrittenLiveVals = curVals
                        liveFreeLastSentValues = curVals
                    }

                    if let pr = await probeLITAStartup(withCoils: true) {
                        lastElapsedSeen = pr.clockS
                        confirmedPressure = pr.pressureBar
                        confirmedClockS = pr.clockS
                        let st = pr.status ?? .unknown
                        if let pc = prevClockRaw, (pr.clockRaw > pc || pr.clockRaw < pc - 2) {
                            sawClockAdvance = true
                        }
                        let clockTicking = (prevClockRaw != nil && pr.clockRaw > prevClockRaw!)
                        // 判活：1) coil 193 自由会话状态位置亮（官方 Exact Extract 唯一确认标准）；2) 1405 计时在相邻采样间真实递增（排除 0.1s 点动冻结）；
                        //       3) 压力与水量同增；4) 用户已推非零目标且机身报运行态。
                        if st == .freeVariable || clockTicking ||
                            (pr.pressureBar >= 0.8 && pr.volumeMl > (baseVolume ?? 0) + 2.0) ||
                            (sawUserNonZeroTarget && (st == .profile || st == .manual) && (pr.pressureBar >= 0.5 || pr.volumeMl > (baseVolume ?? 0) + 1.0)) {
                            confirmedOK = true
                            confirmedStatusLabel = st == .unknown ? "走字/出水" : st.label
                            prevClockRaw = pr.clockRaw
                            break
                        }
                        prevClockRaw = pr.clockRaw
                    }
                    try? await Task.sleep(nanoseconds: 380_000_000)
                }

                // 只有机身给出物理运行证据（193 亮/走时递增/压力水量同增）才确认成功；绝不仅因目标非零就假成功跳过回滚
                if confirmedOK {
                    litaFreeSessionLive = true
                    litaIdleWatchdog.reset()
                    litaSessionIdleStopTicks = 0
                    litaIdleFirstShotClockS = nil
                    litaLastPumpChannel = WDG.coilFreeVarToggle
                    lastLITAStartDiagnostics = ""
                    kickLiveFreeWorker()
                    log("LITA 手滑握手成功（第 \(attempt + 1) 轮，确认=\(confirmedOK)，状态 \(confirmedStatusLabel)，1405=\(String(format: "%.1f", confirmedClockS))s，压力 \(String(format: "%.2f", confirmedPressure)) bar，用户推杆=\(sawUserNonZeroTarget)）")
                    return
                }
            } catch {
                if case ModbusProtocolError.cancelled = error {
                    await performRollback("手滑启动取消清理")
                    throw error
                }
                if Task.isCancelled {
                    await performRollback("手滑启动 Task 取消清理")
                    throw ModbusProtocolError.cancelled("已请求停止，取消 LITA 自由手滑启动")
                }
                litaFreeSessionLive = false
                log("LITA 手滑第 \(attempt + 1) 轮异常：\(error.localizedDescription)")
            }
        }

        await performRollback("自由手滑 157/1419 三档精确脉冲均未确认机身进入自由会话")
        lastLITAStartDiagnostics = await litaDiagnosticSnapshot(baseElapsed: baseProbe.map { $0.clockS }, lastElapsed: lastElapsedSeen)
        let diag = lastLITAStartDiagnostics.isEmpty ? "" : "［\(lastLITAStartDiagnostics)］"
        throw ModbusProtocolError.deviceNotReady(LITAControlPolicy.freehandHandshakeFailedMessage + diag)
    }

    /// 生成一次精简 LITA 启动诊断串（全部 try? 只读，不影响回滚）：固件 1441、reg15 回读、1465 当前模式、1406 报警、线圈原始字节、1405 走时与 1419 回读。
    private func litaDiagnosticSnapshot(baseElapsed: Double?, lastElapsed: Double?) async -> String {
        let fw = (try? await readSingleRegister(WDG.firmwareRegister, timeout: 0.5)) ?? -1
        let r15 = (try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.5)) ?? -1
        let m1465 = (try? await readSingleRegister(1465, timeout: 0.5)) ?? -1
        let t = try? await readTelemetryNow()
        let v1419 = (try? await readSingleRegister(1419, timeout: 0.5)).map { "\($0)" } ?? "--"
        let v1420 = (try? await readSingleRegister(1420, timeout: 0.5)).map { "\($0)" } ?? "--"
        let bS = baseElapsed.map { String(format: "%.1f", $0) } ?? "nil"
        let lastSec = t?.elapsedSeconds ?? lastElapsed
        let lS = lastSec.map { String(format: "%.1f", $0) } ?? "nil"
        let err = t?.errorCode ?? -1
        _ = (v1419, v1420)
        let pkS = litaProbeMaxClockRaw >= 0 ? String(format: "%.1f", Double(litaProbeMaxClockRaw) / 10.0) : "--"
        let pkP = String(format: "%.1f", litaProbePeakPressure)
        let fP = litaFirstFreePulseDiag.isEmpty ? litaLastPulseNote : litaFirstFreePulseDiag
        let seqD = litaLastSeqWriteDiag.isEmpty ? "" : " 序列:\(litaLastSeqWriteDiag)"
        return "fw\(fw) r15=\(r15) m1465=\(m1465) 报\(err) 1419/20=\(v1419)/\(v1420) [\(lastLITACoilDebug)] 钟\(bS)→\(lS)/峰\(pkS) 压峰\(pkP) 运行位:\(litaProbeSawRunCoil ? 1 : 0) \(fP)\(seqD)"
    }

    private func stopBrewingInternal(stopEpoch: Int? = nil) async throws {
        if usesLITAStageProtocol {
            try await stopLITAWithCoil150()
            return
        }
        try await stopDataBrewingInternal(expectedEpoch: stopEpoch ?? dataStopEpoch)
    }

    private func cancelStaleDataStopCommands(keepEpoch: Int) {
        let stale = commandQueue.filter { $0.dataStopEpoch != 0 && $0.dataStopEpoch != keepEpoch }
        commandQueue.removeAll { $0.dataStopEpoch != 0 && $0.dataStopEpoch != keepEpoch }
        for item in stale {
            item.continuation.resume(throwing: ModbusProtocolError.cancelled("已并入新一轮停止"))
        }
        if !stale.isEmpty { pumpQueue() }
    }

    /// DATA-S 停止专用原子点动：复用 pulseGateActive 确保 ON→OFF 之间不插任何遥测或 1419 写入；
    /// 整个 ON+100ms+OFF 放在独立 unstructured Task 内执行，外层停止任务被取消时也不会丢掉 OFF 释放；
    /// OFF 帧 dataStopEpoch=0（不过期）且失败后直写原始 FC05 补释放，杜绝 150 线圈卡在「按住不放」。
    private func pulseDataStopCoil(_ coil: Int, expectedEpoch: Int) async throws -> Bool {
        guard isConnected, !isMockMode else { throw ModbusProtocolError.deviceNotReady("机器未连接") }
        let work: Task<Bool, Error> = Task { @MainActor in
            // 点动互斥锁等待（自带 0.9s 上限，不无限等）
            let lockDeadline = Date().addingTimeInterval(0.9)
            while litaPulseBusy && Date() < lockDeadline {
                if expectedEpoch != self.dataStopEpoch { throw ModbusProtocolError.cancelled("已并入新一轮停止") }
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            guard !litaPulseBusy else {
                throw ModbusProtocolError.deviceNotReady("前一次点动脉冲尚未结束，请再点一次停止")
            }
            litaPulseBusy = true
            pulseGateActive = true
            defer {
                pulseGateActive = false
                litaPulseBusy = false
                pumpQueue()
            }

            // 等当前在途非脉冲帧收尾（已标 abortRetries 不再重试），最长 0.7s
            if var cur = self.activeCommand, !cur.isPulseStep, !cur.isSafetyStop {
                cur.abortRetries = true
                self.activeCommand = cur
            }
            let drainStart = Date()
            while self.activeCommand != nil && Date().timeIntervalSince(drainStart) < 0.7 {
                try? await Task.sleep(nanoseconds: 15_000_000)
            }

            guard expectedEpoch == self.dataStopEpoch else {
                throw ModbusProtocolError.cancelled("已并入新一轮停止")
            }
            let onReq = try ModbusCodec.writeCoil(address: coil, on: true)
            let offReq = try ModbusCodec.writeCoil(address: coil, on: false)

            func releaseOff() async {
                // OFF（写 0 释放）幂等、绝不触发 toggle 边沿：放宽超时并允许重试，确保高负载蓝牙下也能把线圈松开
                do {
                    _ = try await self.runModbus(offReq, expectedFC: 0x05, timeout: 0.9, allowRetry: true,
                                                 label: "DATA停止释放 \(coil) OFF", priorityFirst: true,
                                                 isPulseStep: true, safetyStop: true, dataStopEpoch: 0)
                } catch {
                    // OFF 写 0 幂等：立即直写原始 FC05 释放帧并再确认一次，保证机身松开按键
                    self.ble.writeModbus(offReq)
                    _ = try? await self.runModbus(offReq, expectedFC: 0x05, timeout: 0.8, allowRetry: true,
                                                  label: "DATA停止补释放 \(coil) OFF", priorityFirst: true,
                                                  isPulseStep: true, safetyStop: true, dataStopEpoch: 0)
                }
            }

            do {
                _ = try await self.runModbus(onReq, expectedFC: 0x05, timeout: 1.0, allowRetry: false,
                                             label: "DATA停止点动 \(coil) ON", priorityFirst: true,
                                             isPulseStep: true, safetyStop: true, dataStopEpoch: expectedEpoch)
            } catch {
                // ON 即使超时/报错（可能帧已到机身只是 echo 丢失）也必须紧跟 OFF 释放
                await releaseOff()
                throw error
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            await releaseOff()
            return true
        }
        return try await work.value
    }

    /// 停止快读机身状态（覆盖 0/1/2 全部三种读取模式，优先当前已验证可用的 statusCoilReadMode；首个有效响应立即返回并锁定该模式）。
    private func readDataStopStatusSnapshot() async -> (status: MachineRunStatus, b0: Int, b1: Int)? {
        if isMockMode { return (runStatus, 0, 0) }
        for m in DataBrewStopLogic.statusReadModesForStop(preferred: statusCoilReadMode) {
            if m == 0 {
                if let req = try? ModbusCodec.readCoils(address: WDG.statusCoilBase, count: WDG.statusCoilCount),
                   let resp = try? await runModbus(req, expectedFC: 0x01, timeout: 0.35, allowRetry: false, label: "停止快读状态0", priorityFirst: true, safetyStop: true),
                   let bytes = try? ModbusCodec.coilBytes(resp), !bytes.isEmpty {
                    let b0 = Int(bytes[0]), b1 = bytes.count > 1 ? Int(bytes[1]) : 0
                    let parsed = ModbusCodec.parseRunStatusBytes(b0: b0, b1: b1)
                    statusCoilReadMode = 0
                    return (parsed, b0, b1)
                }
            } else if m == 1 {
                if let req = try? ModbusCodec.readCoils(address: WDG.statusCoilBase, count: 16),
                   let resp = try? await runModbus(req, expectedFC: 0x01, timeout: 0.35, allowRetry: false, label: "停止快读状态1", priorityFirst: true, safetyStop: true),
                   let bytes = try? ModbusCodec.coilBytes(resp), bytes.count >= 2 {
                    let b0 = Int(bytes[0]), b1 = Int(bytes[1])
                    let parsed = ModbusCodec.parseRunStatusBytes(b0: b0, b1: b1)
                    statusCoilReadMode = 1
                    return (parsed, b0, b1)
                }
            } else {
                var m2B0: Int? = nil
                if let reqA = try? ModbusCodec.readCoils(address: 182, count: 7),
                   let respA = try? await runModbus(reqA, expectedFC: 0x01, timeout: 0.30, allowRetry: false, label: "停止分段读182+7", priorityFirst: true, safetyStop: true),
                   let bytesA = try? ModbusCodec.coilBytes(respA), let first = bytesA.first {
                    m2B0 = Int(first)
                }
                var c193On: Bool? = nil
                if let reqB = try? ModbusCodec.readCoils(address: 193, count: 8),
                   let respB = try? await runModbus(reqB, expectedFC: 0x01, timeout: 0.30, allowRetry: false, label: "停止分段读193+8", priorityFirst: true, safetyStop: true),
                   let bytesB = try? ModbusCodec.coilBytes(respB), let firstB = bytesB.first {
                    c193On = (Int(firstB) & 0x01) != 0
                }
                if let b0 = m2B0, let c193 = c193On {
                    let b1 = c193 ? 0x08 : 0
                    let parsed = ModbusCodec.parseRunStatusBytes(b0: b0, b1: b1)
                    statusCoilReadMode = 2
                    return (parsed, b0, b1)
                }
            }
        }
        return nil
    }

    /// 自由 157 停止前确保 reg15==4（DATA-S 自由启动同样写 reg15=4，157 上升沿仅在 reg15=4 时有效；读失败不阻断脉冲）。
    private func prepareDataReg15ForFreeStop() async {
        guard let cur = try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.25, allowRetry: false) else { return }
        if cur != WDG.freeVarPrepareValue {
            log("DATA 自由停止检测到 reg15=\(cur) != 4，快写 reg15=4 确保 157 停止边沿有效")
            try? await writeSingle(WDG.regFreeVarPrepare, value: WDG.freeVarPrepareValue, timeout: 0.35, allowRetry: false)
        }
    }

    /// DATA 非 LITA 机型停止闭环：全模式读状态（含 182+7/193+8）→ 1419 清零 + 配对单脉冲（带 1.8s 同通道去重）→ 联合观察线圈与 1411/1410 物理推水。
    private func stopDataBrewingInternal(expectedEpoch: Int) async throws {
        if isMockMode {
            runStatus = .idle
            liveFreeLastSentValues = nil
            return
        }
        let overallDeadline = Date().addingTimeInterval(5.5)
        var lastVol: Double? = nil
        if let t0 = await readTelemetryFastForStop() { lastVol = t0.volumeMl }
        var snap: (status: MachineRunStatus, b0: Int, b1: Int)? = await readDataStopStatusSnapshot()
        if snap == nil {
            snap = await readDataStopStatusSnapshot()
        }

        var plan: DataBrewStopInitialPlan = .idleNoop
        var firstSnapStatus: MachineRunStatus = .idle
        var firstB0: Int = 0
        if let s = snap {
            plan = DataBrewStopLogic.initialPlan(status: s.status, b0: s.b0, b1: s.b1)
            firstSnapStatus = s.status
            firstB0 = s.b0
        } else {
            let ta = await readTelemetryFastForStop()
            try? await Task.sleep(nanoseconds: 200_000_000)
            let tb = await readTelemetryFastForStop()
            var dvT: Double? = nil
            if let v0 = ta?.volumeMl, let v1 = tb?.volumeMl, v1 >= v0 { dvT = v1 - v0 }
            let pushing = DataBrewStopLogic.isPushingWater(pressureBar: tb?.pressureBar ?? ta?.pressureBar, volumeDeltaMl: dvT)
            guard pushing else {
                throw ModbusProtocolError.deviceNotReady("停止前未读到机身状态（蓝牙响应慢）且遥测未证实推水，未盲目发送按键；若机身在出水请再点「停止」或按机身停止键")
            }
            let recentFree = Date().timeIntervalSince(lastFreeRunStatusAt) < 30.0 || runStatus == .freeVariable || lastDataPumpCoil == WDG.coilFreeVarToggle
            plan = DataBrewStopLogic.resolveIdleNoopPhysicalFallback(pushingWater: true, recentChannelWasFree: recentFree, lastPumpCoil: lastDataPumpCoil)
            firstSnapStatus = recentFree ? .freeVariable : .profile
            log("DATA 停止：状态线圈读取超时但遥测确认仍在推水，按配对通道执行 \(plan)")
        }

        if plan == .idleNoop {
            let t0 = await readTelemetryFastForStop()
            try? await Task.sleep(nanoseconds: 200_000_000)
            let t1 = await readTelemetryFastForStop()
            var dvIdle: Double? = nil
            if let v0 = t0?.volumeMl, let v1 = t1?.volumeMl, v1 >= v0 { dvIdle = v1 - v0 }
            let pBar = t1?.pressureBar ?? t0?.pressureBar
            let conflict = DataBrewStopLogic.idleSnapshotConflictsWithPush(pressureBar: pBar, volumeDeltaMl: dvIdle)
            let recentFree = Date().timeIntervalSince(lastFreeRunStatusAt) < 30.0 || runStatus == .freeVariable || lastDataPumpCoil == WDG.coilFreeVarToggle
            let fallback = DataBrewStopLogic.resolveIdleNoopPhysicalFallback(pushingWater: conflict, recentChannelWasFree: recentFree, lastPumpCoil: lastDataPumpCoil)
            if fallback != .idleNoop {
                log("DATA 停止：线圈报待机但物理推水核验仍在出水（ΔV=\(String(format: "%.2f", dvIdle ?? -1))mL，压力=\(String(format: "%.1f", pBar ?? 0))bar），按配对通道执行 \(fallback)")
                plan = fallback
                firstSnapStatus = recentFree ? .freeVariable : .profile
            } else {
                log("DATA 停止：机身状态待机且物理推水核验通过（未推水，b0=\(firstB0)），未发送线圈脉冲")
                runStatus = .idle
                dataResidualStopLatched = true
                liveFreeLastSentValues = nil
                return
            }
        }

        var observer = DataBrewStopObserver()
        var skippedPulse = false

        if plan != .waterFlowNoToggle {
            guard expectedEpoch == dataStopEpoch else { throw ModbusProtocolError.cancelled("已并入新一轮停止") }
            let coil = DataBrewStopLogic.pulseCoil(for: plan) ?? WDG.coilFreeVarToggle
            let skipPulse = DataBrewStopLogic.shouldSkipDuplicatePulse(
                coil: coil, lastCoil: lastDataStopPulseCoil, lastPulseAt: lastDataStopPulseAt, now: Date())
            if skipPulse {
                skippedPulse = true
                log("DATA 停止：\(coil) 在 1.8s 内刚发过停止点动，本次不重复 toggle（防误重启），直接进入物理停机确认")
            } else {
                lastDataStopPulseAt = Date()
                lastDataStopPulseCoil = coil
                if plan == .zeroAndPulseFree {
                    liveFreeLastSentValues = [0, 0]
                    if let zeroReq = try? ModbusCodec.writeRegisters(address: WDG.regFreeVarTargetBase, values: [0, 0]) {
                        _ = try? await runModbus(zeroReq, expectedFC: 0x10, timeout: 0.45, allowRetry: false,
                                                 label: "DATA停止1419归零", priorityFirst: true, safetyStop: true, dataStopEpoch: expectedEpoch)
                    }
                    await prepareDataReg15ForFreeStop()
                }
                do {
                    _ = try await pulseDataStopCoil(coil, expectedEpoch: expectedEpoch)
                    log("DATA 停止：已向通道状态（\(firstSnapStatus.label)，b0=0x\(String(firstB0, radix: 16))）发送一次 \(coil) 停止点动并确认释放")
                } catch {
                    log("DATA 停止：\(coil) 点动通信异常（\(error.localizedDescription)），转入物理状态观察")
                }
            }
        } else {
            log("DATA 停止：机身处于水流输出状态（b0=0x\(String(firstB0, radix: 16))），不发 155 清洁或盲 toggle，转物理出水观察")
        }

        let observeBudget: TimeInterval = plan == .waterFlowNoToggle ? 1.4 : (skippedPulse ? 3.4 : 3.2)
        let observeDeadline = min(overallDeadline, Date().addingTimeInterval(observeBudget))
        var unreadTicks = 0
        while Date() < observeDeadline {
            let sSnap = await readDataStopStatusSnapshot()
            let t = await readTelemetryFastForStop()
            var dv: Double? = nil
            if let vol = t?.volumeMl {
                if let prev = lastVol {
                    let diff = vol - prev
                    dv = diff >= 0 ? diff : nil
                }
                lastVol = vol
            }
            if sSnap == nil && t == nil {
                unreadTicks += 1
                if unreadTicks >= 8 {
                    throw ModbusProtocolError.deviceNotReady("停止后蓝牙连续无响应，无法确认停泵结果；请立即观察机身，若仍在出水按机身停止键！")
                }
            } else {
                unreadTicks = 0
            }
            if sSnap != nil || t != nil {
                let stToRecord = sSnap?.status ?? (firstSnapStatus == .idle ? MachineRunStatus.profile : firstSnapStatus)
                let b0ToRecord = sSnap?.b0 ?? firstB0
                let b1ToRecord = sSnap?.b1 ?? 0
                let verdict = observer.record(status: stToRecord, b0: b0ToRecord, b1: b1ToRecord,
                                              pressureBar: t?.pressureBar, volumeDeltaMl: dv)
                if verdict == .confirmedIdle {
                    log("DATA 停止确认：机身已连续回到 idle（线圈状态确认）")
                    runStatus = .idle
                    liveFreeLastSentValues = nil
                    return
                }
                if verdict == .physicallyStopped {
                    log("DATA 停止确认：物理出水已停（连续 \(observer.noPushTicks) 拍水量无增长/无推压），不补 toggle 防重启，安全结束本次停止")
                    liveFreeLastSentValues = nil
                    dataResidualStopLatched = true
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 220_000_000)
        }

        if plan == .waterFlowNoToggle {
            throw ModbusProtocolError.deviceNotReady("机身仍在水流输出状态，请将机身拨杆拨回零位（或按机身水键关闭水流）后结束")
        }
        throw ModbusProtocolError.deviceNotReady("已发一次停止指令仍未确认停泵（未盲目连按防误重启）；若机身仍在出水，请再点一次「再点停止」或直接按机身停止键")
    }

    // MARK: - LITA 手动定压计时监督与自由模式 reg15 恢复

    private func cancelLITAManualTimerSupervision() {
        litaManualTimerGeneration &+= 1
        litaManualTimerTask?.cancel()
        litaManualTimerTask = nil
    }

    /// LITA 手动定压启动成功后运行：每 ~180ms 读机内状态与遥测，按机内 1405 计时（墙钟兜底）在设定秒数主动调 stopBrewing 停泵。
    /// 所有停泵调用都放在独立 `Task { @MainActor ... }` 中执行，避免 stopBrewing 内部取消 litaManualTimerTask 时自取消当前停机流程；
    /// 且 stopBrewing 自带 activeStopTask 互斥与用户手动停止合并，绝不会因并发停止双发 toggle 脉冲。
    private func startLITAManualTimerSupervision(targetSeconds: Double) {
        cancelLITAManualTimerSupervision()
        let gen = litaManualTimerGeneration
        let target = max(1.0, targetSeconds)
        litaManualTimerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var timer = LITAManualTimerState()
            let baseT = try? await self.readTelemetryNow()
            let baseVol = baseT?.volumeMl
            let startWall = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled, self.litaManualTimerGeneration == gen, self.isConnected, !self.isMockMode else { return }
                let st = (try? await self.refreshStatusNow()) ?? self.runStatus
                let tel = try? await self.readTelemetryNow()
                let wall = Date().timeIntervalSince(startWall)
                // 防部分 LITA 固件运行线圈稀疏/不亮导致监督首拍误判 endedByMachine 退出（机身进 hold 后无人停泵）：
                // 前 1.2s 启动宽限或压力已建立 ≥0.4 bar 时按 .profile 交给监督状态机，到秒仍严格走 150 配对停泵。
                var effStatus = st
                if effStatus == .idle && (wall < 1.2 || (tel?.pressureBar ?? 0) >= 0.4) {
                    effStatus = .profile
                }
                let action = timer.tick(
                    status: effStatus,
                    elapsedNow: tel?.elapsedSeconds,
                    pressureBar: tel?.pressureBar,
                    volumeMl: tel?.volumeMl,
                    baseVolumeMl: baseVol,
                    errorCode: tel?.errorCode,
                    wallElapsedS: wall,
                    targetSeconds: target
                )
                switch action {
                case .keepWaiting:
                    continue
                case .endedByMachine:
                    self.log("LITA 手动定压已由机身自行结束（当前状态 \(st.label)），监督任务收尾不发脉冲")
                    if self.litaManualTimerGeneration == gen { self.litaManualTimerTask = nil }
                    return
                case .stopForTimeElapsed:
                    self.log("LITA 手动定压到达设定 \(String(format: "%.1f", target)) 秒，开始自动停泵（150 通道）")
                    if self.litaManualTimerGeneration == gen { self.litaManualTimerTask = nil }
                    do {
                        try await Task { @MainActor in try await self.stopBrewing() }.value
                        self.log("LITA 手动定压到点停泵已确认")
                    } catch {
                        let msg = "LITA 手动定压到点自动停泵未确认：\(error.localizedDescription)"
                        self.log(msg)
                        self.onDualLimitSafetyStop?(msg)
                    }
                    return
                case .stopForNoWater:
                    self.log("LITA 手动定压宽限期内未检测到压力/机内计时/水量活动，判定状态位亮但泵未出水，自动停泵保护")
                    if self.litaManualTimerGeneration == gen { self.litaManualTimerTask = nil }
                    _ = try? await Task { @MainActor in try await self.stopBrewing() }.value
                    self.onNoticeMessage?("定压已启动但未检测到压力与泵水活动，已自动停泵保护。请检查机身报警、水路供水与冲煮头状态后再试。")
                    return
                case .stopForFault(let err):
                    self.log("LITA 手动定压中出现机身报警码 \(err)，自动停泵保护")
                    if self.litaManualTimerGeneration == gen { self.litaManualTimerTask = nil }
                    _ = try? await Task { @MainActor in try await self.stopBrewing() }.value
                    self.onNoticeMessage?("定压运行中机身报警（代码 \(err)），已自动停泵。请先处理机身报警再启动。")
                    return
                }
            }
        }
    }

    private var litaPendingReg15RestoreKey: String { "opendata.lita.pendingReg15Restore.v1" }

    private var persistedLITAPendingReg15Restore: Int? {
        guard let raw = UserDefaults.standard.object(forKey: litaPendingReg15RestoreKey) as? Int else { return nil }
        return LITAControlPolicy.safeRestoredReg15(raw)
    }

    private func persistLITAPendingReg15Restore(_ value: Int?) {
        if let value {
            UserDefaults.standard.set(LITAControlPolicy.safeRestoredReg15(value), forKey: litaPendingReg15RestoreKey)
        } else {
            UserDefaults.standard.removeObject(forKey: litaPendingReg15RestoreKey)
        }
    }

    /// 自由手滑结束后恢复进入前的 reg 15（只有确认恢复写入成功才清除待恢复记录；状态非 idle 时保留记录，由后台轮询下拍自动重试）。
    /// v0.10.15 增加持久化兜底防 App 被杀/断连丢恢复（残留 reg15=4 会让实体 M 键失灵）：
    /// - 内存快照仍在（本次会话刚结束）：恢复为进入前原值；
    /// - 仅有持久化快照（重连后补恢复）：仅当机身当前仍卡在 reg15 >= 4 时才写回安全值；若机身已被官方 App/机身键切回 0...3 正常模式，只清理过期记录、绝不覆盖用户当前模式。
    private func restoreLITAReg15AfterSessionIfNeeded() async {
        guard usesLITAStageProtocol, !isMockMode else { return }
        guard !restoringLITAReg15, !litaFreeSessionLive, !isFreeModeTransitioning, !isLITAHandshakeInFlight else { return }
        guard runStatus == .idle else { return }
        let memSnapshot = litaReg15BeforeFreeSession
        let persistedSnapshot = persistedLITAPendingReg15Restore
        guard memSnapshot != nil || persistedSnapshot != nil else { return }
        let restoreVal = LITAControlPolicy.safeRestoredReg15(memSnapshot ?? persistedSnapshot)
        restoringLITAReg15 = true
        defer { restoringLITAReg15 = false }
        do {
            let cur = try await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.8)
            if memSnapshot == nil, cur < 4 {
                persistLITAPendingReg15Restore(nil)
                log("LITA 重连 reg15 检查：机身当前已是正常模式 \(cur)（非 4 残留），仅清理过期恢复记录、不覆盖机身模式")
                return
            }
            if cur != restoreVal {
                try await writeSingle(WDG.regFreeVarPrepare, value: restoreVal)
                log("LITA 已将模式寄存器 reg 15 从 \(cur) 恢复为安全值 \(restoreVal)（内存快照=\(memSnapshot != nil)）")
            }
            litaReg15BeforeFreeSession = nil
            persistLITAPendingReg15Restore(nil)
        } catch {
            log("LITA 恢复 reg 15 暂未成功（已保留记录，待机身待机下拍自动重试）：\(error.localizedDescription)")
        }
    }

    func uploadProfile(_ profile: BrewProfile, isBinding: Bool = false,
                       finishOverride: (kind: FinishKind, value: Double)? = nil) async throws -> Bool {
        if !isBinding { litaFreeSessionLive = false }
        litaSessionIdleStopTicks = 0
        litaIdleFirstShotClockS = nil
        let uploadPlan = DualCurveRouter.plan(for: profile, supportsFlowControl: capabilities.supportsFlowControl, supportsLiveFreeSession: supportsLiveFreeSession)
        if isBinding, profile.requiresStageWeightStepper || uploadPlan.usesHostExecution {
            throw ModbusProtocolError.invalidArgument("含限幅、本段液重目标或时间上限为 0 的曲线需由 App 实时执行，不能绑定到机身按键离线运行（机身按键只执行机身寄存器段表，不支持纯液重跳段与 App 限幅）。如需绑定按键，请给每段设置大于 0 的运行秒数并把限幅与液重目标清 0 另存为纯定时曲线。")
        }
        if let blocker = capabilities.profileBlocker(profile) {
            throw ModbusProtocolError.invalidArgument(blocker)
        }
        let issues = ProfileCompiler.validationErrors(profile, maxPressure: 12, maxFlow: ProfileCompiler.defaultMaxFlowMlS)
        guard issues.isEmpty else { throw ModbusProtocolError.invalidArgument(issues.joined(separator: "；")) }

        if isMockMode {
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard runStatus == .idle || runStatus == .unknown else { throw ModbusProtocolError.deviceNotReady("演示机正在运行，不能覆盖曲线") }
            uploadedWorkingProfile = profile
            lastUploadedProfileID = profile.id
            lastUploadVerified = true
            mockFinishOverride = finishOverride
            lastUploadSummary = "演示模式：已写入 \(effectiveFormat.label) 工作区并通过仿真回读"
            log(lastUploadSummary)
            return true
        }

        try await refreshStatusNow()
        guard runStatus == .idle else { throw ModbusProtocolError.deviceNotReady("机器正在 \(runStatus.label)，请先停止再写入曲线") }

        let plan = try ProfileCompiler.buildPlan(profile: profile, isBinding: isBinding,
                                                 format: effectiveFormat, finishOverride: finishOverride,
                                                 isLita: usesLITAStageProtocol,
                                                 litaScaleAssisted: litaScaleFreshProvider?() ?? false,
                                                 litaDoseG: litaDoseGProvider?() ?? 20.0)
        if usesLITAStageProtocol {
            let wKind = finishOverride?.kind ?? profile.finishKind
            lastLITAModeWord = LITAControlPolicy.stageRealMode(isWeight: wKind == .weight, isLita: true)
            if let overStage = ProfileCompiler.litaOverflowStageNumber(in: plan) {
                throw ModbusProtocolError.invalidArgument("LITA 固件段表按「秒×1000」存入 16 位寄存器，单段萃取/浸泡最长 65 秒；第 \(overStage) 段超过 65 秒会溢出回绕成更短时间，请先把该段时长与浸泡改到 1–65 秒内再下发。")
            }
        }
        lastUploadVerified = false
        lastUploadSummary = "正在写入 \(plan.format.label)…"
        log("下发曲线「\(profile.name)」到基址 \(plan.base)，格式 \(plan.format.rawValue)")

        if usesLITAStageProtocol && !isBinding {
            // 上传前完成 reg15 残留清理与遥测基线采样，确保「最后一帧 reg87=2 echo → 150 ON」之间零多余 FC03/写帧（官方背靠背时序）
            litaPreUploadClockRaw = nil
            litaPreUploadClockS = nil
            litaPreUploadVolumeMl = nil
            litaPreUploadBaselineAt = .distantPast
            if let bt = try? await readTelemetryNow() {
                if bt.errorCode > 0 {
                    throw ModbusProtocolError.deviceNotReady("LITA 机身当前报警码 \(bt.errorCode)（如缺水/传感告警），报警未清除时按启动键只清故障不出水；请先在机身上排除并清除报警后再试配方。")
                }
                litaPreUploadClockS = bt.elapsedSeconds
                litaPreUploadClockRaw = Int((bt.elapsedSeconds * 10.0).rounded())
                litaPreUploadVolumeMl = bt.volumeMl
                litaPreUploadBaselineAt = Date()
            }
            if let cur15 = try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.35, allowRetry: false), cur15 >= 4 {
                var rb15 = await setLITAReg15Verified(0)
                if rb15 != 0 {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    rb15 = await setLITAReg15Verified(0)
                }
                log("LITA 启动前清理残留 reg15：原值 \(cur15)，两次清理后回读 \(rb15)")
                if rb15 != 0 {
                    lastLITAStartDiagnostics = "启动前 reg15 卡自由模式且清理未成功：清理前 r15=\(cur15)，两次 FC06+FC10 写 0 后回读 rb15=\(rb15)（\(litaLastReg15WriteNote)）"
                    throw ModbusProtocolError.deviceNotReady("机身自由模式状态未复位（reg15：\(cur15)→\(rb15)）。该状态下 LITA 启动不出水、机身物理 M 键也可能失灵，已停止下发。请将咖啡机彻底断电关机 30 秒后重新开机再试（不要连续点按启动）。")
                }
            }
        }

        for w in plan.writes {
            let req = try w.frameData()
            _ = try await runModbus(req, expectedFC: w.usesSingleFunction ? 0x06 : 0x10,
                                    timeout: 0.8, allowRetry: true, label: "写曲线 @\(w.address)")
        }
        lastUploadedProfileID = profile.id
        uploadedWorkingProfile = profile

        if usesLITAStageProtocol && !isBinding {
            // LITA 工作槽即启：上传与按 150 之间绝不插入 FC03 回读或额外 sleep（对齐官方 HCI / Crema / GeeFlow 干净背靠背序列）。
            // 写帧 FC06/FC10 echo 已逐帧严格核验；槽 1 表头与段 1 仅在启动失败诊断时才读回核对。
            lastUploadVerified = true
            lastUploadSummary = "写帧 \(plan.writes.count) 组回执已确认（即启免回读，直接进 150 序列）"
        } else if usesLITAStageProtocol {
            // LITA 绑定快捷键：非立即按 150 场景，保留 FC03 回读作参考
            //（exact-extract / Crema / GeeFlow 上传后均不做回读内容相等硬门禁；DATA-S 下方严格回读抛错逻辑保持不变）。
            var okBlocks = 0
            var diffNotes: [String] = []
            for block in plan.readback {
                if let req = try? ModbusCodec.readHolding(address: block.address, count: block.expected.count),
                   let resp = try? await runModbus(req, expectedFC: 0x03, timeout: 0.6, allowRetry: true, label: "诊断回读曲线 @\(block.address)"),
                   let actual = try? ModbusCodec.parseRegisters(resp, expectedCount: block.expected.count) {
                    if actual == block.expected {
                        okBlocks += 1
                    } else if diffNotes.count < 2 {
                        diffNotes.append("@\(block.address) 下发\(block.expected) 实读\(actual)")
                    }
                } else if diffNotes.count < 2 {
                    diffNotes.append("@\(block.address) 回读超时")
                }
            }
            lastUploadVerified = okBlocks == plan.readback.count
            if lastUploadVerified {
                lastUploadSummary = "下发并逐块回读一致：\(profile.name)"
            } else {
                lastUploadSummary = "曲线写帧已全部确认（\(plan.writes.count) 组），回读一致 \(okBlocks)/\(plan.readback.count) 块，继续按官方序列启动（差异：\(diffNotes.joined(separator: "；"))）"
            }
            log(lastUploadSummary)
        } else {
            var verifiedBlocks = 0
            do {
                for block in plan.readback {
                    let req = try ModbusCodec.readHolding(address: block.address, count: block.expected.count)
                    let resp = try await runModbus(req, expectedFC: 0x03, timeout: 0.8, allowRetry: true, label: "回读曲线 @\(block.address)")
                    let actual = try ModbusCodec.parseRegisters(resp, expectedCount: block.expected.count)
                    guard actual == block.expected else {
                        throw ModbusProtocolError.verificationFailed("@\(block.address) 期望 \(block.expected)，实读 \(actual)")
                    }
                    verifiedBlocks += 1
                }
            } catch {
                lastUploadVerified = false
                lastUploadSummary = "已写入全部块（\(plan.writes.count) 块），回读在第 \(verifiedBlocks + 1) 块中断：\(error.localizedDescription)"
                log(lastUploadSummary)
                throw ModbusProtocolError.verificationFailed("曲线已写入但回读未通过：\(error.localizedDescription)")
            }
        }

        if let commit = plan.commitCoil {
            _ = try await refreshStatusNow()
            guard runStatus == .idle else { throw ModbusProtocolError.deviceNotReady("提交曲线前机身状态变为 \(runStatus.label)，已停止后续操作") }
            try await pulseCoil(commit)
            try? await Task.sleep(nanoseconds: 160_000_000)
            log("已点动曲线表提交线圈 \(commit)（\(isBinding ? "绑定槽" : "工作槽")）")
        }
        if let bind = plan.bindExtraWrite {
            let req = try bind.frameData()
            _ = try await runModbus(req, expectedFC: 0x10, timeout: 0.8, allowRetry: true, label: "绑定机身一键曲线")
        }

        if !usesLITAStageProtocol {
            lastUploadVerified = true
            lastUploadSummary = "下发并逐块回读一致：\(profile.name)（\(plan.format.label)，\(plan.readback.count) 组校验）"
            log(lastUploadSummary)
        }
        return true
    }

    /// 工作槽已上传后的启动点动。DATA-S 保持只发一次脉冲（绝不因超时盲目重发开关）；
    /// LITA 对齐官方抓包 reg87=2 → 间隔 50ms → 短脉冲 coil 150，用官方分块状态位或 1405 机内计时器走时或压力/水量确认启动，
    /// 若首轮未确认且严格核实机身仍完全待机无报警，才用约 40–50ms 脉冲宽度受控补试一次（绝不在机器已运行时 toggle）。
    @discardableResult
    func triggerUploadedProfileStart() async throws -> Bool {
        if !usesLITAStageProtocol {
            try await pulseCoil(WDG.coilProfileToggle)
            for i in 0..<11 {
                if i > 0 { try? await Task.sleep(nanoseconds: 150_000_000) }
                if let st = try? await refreshStatusNow(), st == .profile || st == .freeVariable {
                    return true
                }
            }
            return false
        }

        litaFreeSessionLive = false
        litaSessionIdleStopTicks = 0
        litaIdleFirstShotClockS = nil
        lastLITAStartDiagnostics = ""
        litaStartupQuietUntil = Date().addingTimeInterval(16.0)
        litaProbePeakPressure = 0
        litaProbeMaxClockRaw = -1
        litaProbeSawRunCoil = false
        defer { litaStartupQuietUntil = .distantPast }

        // 仅在工作台「上传完立即启动」（3s 内新鲜基线）走首按前零通信背靠背；闭环控制器延后触发等非紧邻场景退回常规基线探针+重写 reg87
        let freshBaseline = litaPreUploadClockRaw != nil && Date().timeIntervalSince(litaPreUploadBaselineAt) < 3.0
        var nonFreshClockS: Double? = nil
        var nonFreshVolMl: Double? = nil
        var nonFreshRaw: Int? = nil
        if !freshBaseline {
            if let p = await probeLITAStartup(withCoils: true) {
                if p.errorCode > 0 {
                    throw ModbusProtocolError.deviceNotReady("LITA 机身当前报警码 \(p.errorCode)（如缺水/传感告警），报警未清除时按启动键只清故障不出水；请先在机身上排除并清除报警后再试配方。")
                }
                nonFreshClockS = p.clockS
                nonFreshVolMl = p.volumeMl
                nonFreshRaw = p.clockRaw
            }
        }
        let baseElapsed = freshBaseline ? litaPreUploadClockS : nonFreshClockS
        let baseVolume = freshBaseline ? litaPreUploadVolumeMl : nonFreshVolMl
        let holds = [LITAControlPolicy.litaFirstPulseHoldMs, LITAControlPolicy.litaRetryPulseHoldMs, LITAControlPolicy.litaThirdPulseHoldMs]
        var lastElapsedSeen: Double? = baseElapsed
        var prevClockRaw: Int? = freshBaseline ? litaPreUploadClockRaw : nonFreshRaw

        for attempt in 0..<holds.count {
            litaStartupQuietUntil = Date().addingTimeInterval(10.0)
            if attempt > 0 {
                let idleOK = await confirmLITASafeForNextAttempt()
                guard idleOK else {
                    log("LITA 曲线第 \(attempt + 1) 次 150 补试跳过：相邻探针未确认机身已静止")
                    break
                }
                log("LITA 曲线第 \(attempt + 1) 次 150 受控补试（ON回执后保持 \(holds[attempt])ms，已确认计时冻结/残压安全）")
            }
            if attempt > 0 || !freshBaseline {
                // 补试轮与非紧邻首按重写 reg87 并核验 reg15；紧邻上传的首按轮紧贴 reg87=2 echo 立即发 150
                if let cur15 = try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.35, allowRetry: false), cur15 >= 4 {
                    _ = await setLITAReg15Verified(0)
                }
                try? await writeSingle(WDG.profileModeRegister, value: lastLITAModeWord, timeout: 0.4, allowRetry: false)
            }

            do {
                _ = try await pulseCoil(WDG.coilProfileToggle, overrideHoldMs: holds[attempt])
            } catch {
                log("LITA 150 脉冲回执异常（已补 OFF 释放），继续探针确认机身真实泵活：\(error.localizedDescription)")
            }

            let roundDeadline = Date().addingTimeInterval(3.2)
            var startConfirmer = LITACurveStartConfirmer()
            while Date() < roundDeadline {
                if let pr = await probeLITAStartup(withCoils: true) {
                    lastElapsedSeen = pr.clockS
                    if let pc = prevClockRaw, pr.clockRaw < pc - 2 {
                        log("LITA 曲线探针观察到 1405 从 \(pc) 清零重计到 \(pr.clockRaw)")
                    }
                    // 曲线 150 启动专属持续确认：硬出水证据秒确认；纯线圈/时钟需持续满窗口，杜绝 1405 走 0.1~0.2s 即自停的「假确认」跳过补试
                    let verdict = startConfirmer.evaluate(
                        status: pr.status ?? .unknown,
                        nowClockRaw: pr.clockRaw,
                        pressureBar: pr.pressureBar,
                        nowVolumeMl: pr.volumeMl,
                        baseVolumeMl: baseVolume,
                        now: Date().timeIntervalSinceReferenceDate
                    )
                    switch verdict {
                    case .confirmed:
                        litaLastPumpChannel = WDG.coilProfileToggle
                        lastLITAStartDiagnostics = ""
                        log("LITA 配方曲线启动已确认（第 \(attempt + 1) 轮，压力 \(String(format: "%.2f", pr.pressureBar)) bar，1405 原始 \(pr.clockRaw)，泵水量 \(String(format: "%.1f", pr.volumeMl))mL）")
                        return true
                    case .retryNextPulse:
                        log("LITA 曲线第 \(attempt + 1) 轮探针识别「微走后自停」（运行线圈熄灭且 1405 冻结于 \(pr.clockRaw)），提前进入下一档安全补试")
                        prevClockRaw = pr.clockRaw
                    case .keepProbing:
                        prevClockRaw = pr.clockRaw
                    }
                    if case .retryNextPulse = verdict { break }
                }
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }

        var diag = await litaDiagnosticSnapshot(baseElapsed: baseElapsed, lastElapsed: lastElapsedSeen)
        if let hReq = try? ModbusCodec.readHolding(address: WDG.profileWorkingBase, count: 7),
           let hResp = try? await runModbus(hReq, expectedFC: 0x03, timeout: 0.4, allowRetry: false, label: "失败诊断读表头"),
           let hv = try? ModbusCodec.parseRegisters(hResp, expectedCount: 7) {
            diag += " 头\(hv.map(String.init).joined(separator: ","))"
        }
        if let sReq = try? ModbusCodec.readHolding(address: WDG.profileWorkingBase + 8, count: 6),
           let sResp = try? await runModbus(sReq, expectedFC: 0x03, timeout: 0.4, allowRetry: false, label: "失败诊断读段1"),
           let sv = try? ModbusCodec.parseRegisters(sResp, expectedCount: 6) {
            diag += " 段[\(sv.map(String.init).joined(separator: ","))]"
        }
        lastLITAStartDiagnostics = diag
        return false
    }

    func startProfileBrew(_ profile: BrewProfile) async throws {
        dataResidualStopLatched = false
        do {
            try await startProfileBrewImpl(profile)
            recordStartAttempt(entry: "曲线启动", profileSummary: "\(profile.name)（\(profile.stages.count)段）", ok: true, detail: "启动握手确认通过")
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            let extraSnap = (usesLITAStageProtocol && isConnected && !isMockMode && lastLITAStartDiagnostics.isEmpty)
                ? await litaDiagnosticSnapshot(baseElapsed: nil, lastElapsed: nil) : lastLITAStartDiagnostics
            recordStartAttempt(entry: "曲线启动", profileSummary: "\(profile.name)（\(profile.stages.count)段，格式 \(effectiveFormat.label)）", ok: false,
                               detail: error.localizedDescription + (extraSnap.isEmpty ? "" : " ｜ 现场快照: \(extraSnap)"))
            throw error
        }
    }

    private func startProfileBrewImpl(_ profile: BrewProfile) async throws {
        cancelLITAManualTimerSupervision()
        if !usesLITAStageProtocol { lastDataPumpCoil = WDG.coilProfileToggle }
        if !isMockMode, !config.brewBoilerEnabled {
            throw ModbusProtocolError.deviceNotReady("冲泡锅炉未开启，已阻止开泵冷萃；请先开启冲泡锅炉并等待水温达标")
        }
        if usesLITAStageProtocol, profile.stages.contains(where: { $0.duration <= 0 }) {
            throw ModbusProtocolError.deviceNotReady("「\(profile.name)」含「时间上限设为 0（纯液重模式）」的分段：LITA 机身段表只支持按秒推进，不支持纯液重无限时跳段。请把各段时长改为大于 0 秒（本段液重会由整杯液重停机保护）或连接 DATA-S 运行。")
        }
        if profile.requiresStageWeightStepper && !usesLITAStageProtocol {
            let hasPureWeightStage = profile.stages.contains { $0.duration <= 0 }
            guard supportsLiveFreeSession else {
                let why = hasPureWeightStage ? "含「时间上限设为 0（纯液重模式）」的分段，必须依赖电子秤由 App 实时按液重跳段" : "设置了本段液重跳段目标，需要 App 实时推进自由会话（1419 托管外环）"
                throw ModbusProtocolError.deviceNotReady("「\(profile.name)」\(why)；\(machineModel.displayName) 当前未开放该托管外环（支持机型：DATA-S）。请把该段时间上限改回大于 0 秒并清掉液重目标改用纯计时，或连接 DATA-S 运行。")
            }
            guard Set(profile.stages.map { $0.priority }).count == 1 else {
                throw ModbusProtocolError.invalidArgument("「\(profile.name)」含液重跳段或纯液重分段，但各段压力/流量主控方向混排。请在曲线编辑器点「全流量主控」或「全压力主控」统一后再启动。")
            }
        }
        await stopHotWaterBeforeExtraction()
        let plan = DualCurveRouter.plan(for: profile, supportsFlowControl: capabilities.supportsFlowControl, supportsLiveFreeSession: supportsLiveFreeSession)
        if case .hostLimited(let primary) = plan {
            let maxP = userMaxPressureProvider?() ?? 12.0
            try await startHostedCurveBrew(profile: profile, primaryMode: primary, userMaxPressureBar: maxP)
            return
        }
        if case .nativeMixedLimitsIgnored = plan {
            if supportsLiveFreeSession {
                log("「\(profile.name)」主控方向混排：走机身原生分段交替执行（段间机身自动切压力/流量优先），限幅值不参与运行")
            } else {
                log("「\(profile.name)」LITA 原生分段执行：机身按段表目标自动运行（LITA 不使用 App 实时限幅外环）")
            }
        }
        var brewProfile = profile
        if usesLITAStageProtocol {
            // LITA Legacy 段表按固定秒数推进：本段液重目标(duration>0)自动降级为按原段时长计时执行，不再整曲线拒绝启动；整杯终点保护保持不变
            if brewProfile.stages.contains(where: { ($0.stageWeightG ?? 0) > 0 }) {
                for i in brewProfile.stages.indices { brewProfile.stages[i].stageWeightG = nil }
                onNoticeMessage?("LITA 不支持本段液重提前跳段，已按各段设定秒数计时运行（整杯终点保护不变）")
                log("LITA 曲线含本段液重目标：已兼容降级为按原段时长计时执行（清空 stageWeightG 跳段值，保留整杯 finishKind/finishValue）")
            }
            if brewProfile.finishKind == .weight {
                let scaleFresh = litaScaleFreshProvider?() ?? false
                let dose = litaDoseGProvider?() ?? 20.0
                let fuseMl = Int(LITAControlPolicy.curveWeightFuseMl(forWeightG: brewProfile.finishValue, scaleAssisted: scaleFresh, doseG: dose).rounded())
                if scaleFresh {
                    log("LITA 液重目标 \(Int(brewProfile.finishValue))g：已检测到新鲜电子秤，App 将按约 \(Int(brewProfile.finishValue))g 提前停泵；机身 1411 泵水量保险丝 \(fuseMl)mL（含粉饼吸水余量，不抢跑）")
                } else {
                    log("LITA 液重目标 \(Int(brewProfile.finishValue))g：未接电子秤，机身按补偿粉饼吸水后的泵端水量约 \(fuseMl)mL 近似停机")
                    onNoticeMessage?("未接电子秤：按泵端水量约 \(fuseMl)mL 近似停机（已含粉饼吸水补偿）；连接电子秤可按 \(Int(brewProfile.finishValue))g 精准停泵")
                }
            }
        }
        _ = try await uploadProfile(brewProfile, isBinding: false)
        let confirmed: Bool
        do {
            confirmed = try await triggerUploadedProfileStart()
        } catch {
            if usesLITAStageProtocol {
                await rollbackLITAUnconfirmedStart(reason: "曲线启动通信异常自动清理", shotClockAdvanced: false)
            }
            throw error
        }
        if !confirmed {
            let diag = lastLITAStartDiagnostics
            if usesLITAStageProtocol {
                await rollbackLITAUnconfirmedStart(reason: "150 启动未确认自动清理", shotClockAdvanced: false)
                if !diag.isEmpty {
                    throw ModbusProtocolError.deviceNotReady("LITA 曲线已下发但机身未出水\(diag.isEmpty ? "" : "［\(diag)］")。已安全复位。若官方 App 同样不出水请查水路/拨杆；若官方 App 能出水请把本图发我。")
                }
            }
            throw ModbusProtocolError.deviceNotReady("启动脉冲已发送但在确认窗口内未读到萃取状态；为防止误触开关未重复点动，请确认机身状态（若正在出水请立即按停止）")
        }
    }

    func bindProfileToShortcut(_ profile: BrewProfile, syncBrewTemp: Bool = true) async throws {
        _ = try await uploadProfile(profile, isBinding: true)
        if syncBrewTemp && !isMockMode {
            // 机身拨杆运行绑定曲线时使用机身冲泡目标温度（寄存器 9），同步曲线设定水温以解决官方不能按曲线定温的痛点
            if (70...110).contains(profile.brewTempC) {
                if usesLITAStageProtocol {
                    try? await setBrewTemperature(profile.brewTempC)
                } else {
                    try? await writeSingle(WDG.regBrewTemp, value: profile.brewTempC)
                    config.brewTempTarget = profile.brewTempC
                }
            }
        }
        if !isMockMode {
            if usesLITAStageProtocol {
                // LITA 工作/按键槽位直接写入对应槽基址（2048/2560），不使用 DATA-S 的 reg 30 绑定标志；回读槽头确认已落槽
                let expectedW0 = LITAControlPolicy.litaNativeUsesWeightHeader ? 0 : 1
                if let v = try? await readSingleRegister(WDG.profileBoundBase) {
                    guard v == expectedW0 else { throw ModbusProtocolError.verificationFailed("LITA 绑定槽头读回异常：\(v)") }
                }
                log("LITA 曲线已写入按键槽基址 \(WDG.profileBoundBase)（开机启动请按对应实体键或在 App 内启动）")
                return
            }
            // 写入后读回绑定寄存器确认
            if let v = try? await readSingleRegister(WDG.bindProfileRegister) {
                guard v == 1 else { throw ModbusProtocolError.verificationFailed("绑定寄存器 \(WDG.bindProfileRegister) 读回 \(v)") }
            }
        }
        log("已写入机身绑定曲线槽并确认绑定寄存器 = 1")
    }

    private var lastScaleBridgeEnableAt: Date = .distantPast
    private var lastManualScaleScanAt: Date = .distantPast
    private var bridgeConnectNowInFlight = false

    // MARK: - 机身附件（FF55）

    private func handleControlData(_ data: Data) {
        let frames = controlStream.push(data)
        for f in frames {
            if let extra = extractBridgeScaleCandidate(f, manualWindow: Date().timeIntervalSince(lastManualScaleScanAt) < 15.0), !isGrinderOnly(extra) {
                if !foundScaleNames.contains(extra) { foundScaleNames.append(extra) }
            }
            guard let event = FF55Codec.parseEvent(f) else { continue }
            switch event {
            case .integrationFlags(let flags):
                if Date().timeIntervalSince(lastScaleBridgeEnableAt) < 5.0, flags & 0x04 == 0 {
                    integrationFlags = flags | 0x04
                } else {
                    integrationFlags = flags
                }
            case .scanStatus:
                break
            case .scaleFound(let name), .scaleHistory(let name):
                // 严格秤白名单（已排除 BOOKOO MT80 等磨豆机），不再用「非磨豆机即秤」宽松条件
                if FF55Codec.isScaleName(name) {
                    if !foundScaleNames.contains(name) { foundScaleNames.append(name) }
                }
            case .scaleConnected(let name):
                if !isGrinderOnly(name) {
                    noteBridgeScaleRemembered(name)
                    connectedScaleName = name
                    if !foundScaleNames.contains(name) { foundScaleNames.append(name) }
                }
            case .scaleDisconnected(let name):
                if connectedScaleName == name || connectedScaleName == nil { connectedScaleName = nil }
            case .scaleStatus(let name):
                connectedScaleName = name
                if let name { noteBridgeScaleRemembered(name) }
                if let name, !foundScaleNames.contains(name) { foundScaleNames.append(name) }
            case .grinderFound(let name):
                if !foundGrinderNames.contains(name) { foundGrinderNames.append(name) }
            case .grinderConnected(let name):
                connectedGrinderName = name
                if !foundGrinderNames.contains(name) { foundGrinderNames.append(name) }
            case .grinderDisconnected(let name):
                if connectedGrinderName == name { connectedGrinderName = nil }
            case .grinderStatus(let name):
                connectedGrinderName = name
            case .grinderGrindStatus(let standing, let status):
                grinderStanding = standing
                grinderOperationStatus = status
            }
        }
    }

    private func isGrinderOnly(_ name: String) -> Bool { FF55Codec.isGrinderName(name) || FF55Codec.isMotto80GrinderName(name) }

    private func sendControlFrame(_ data: Data) async throws {
        if isMockMode { simulateControlFrame(data); return }
        guard isConnected else { throw ModbusProtocolError.deviceNotReady("机器未连接") }
        guard ble.writeControl(data) else { throw ModbusProtocolError.deviceNotReady("机器控制通道未就绪") }
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    func refreshAccessories() async throws {
        if isMockMode {
            try await sendControlFrame(FF55Codec.scaleSearchQuery)
            integrationFlags |= 0x05
            return
        }
        // 修复旧版 0ms race：旧代码刚发完 0x9A 查询就立刻判 integrationFlags（此时默认 0、机身回包还没到），导致冷启动首次连机从不发 0x8B，
        // connectedScaleName 一直是 nil，桥接秤在线也读不到名字。现先等最多 1.2s 收 0x9A 回包，且无条件发一次 0x8B 秤状态查询。
        try? await sendControlFrame(FF55Codec.scaleSearchQuery)
        for _ in 0..<6 where integrationFlags == 0 {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        // 对齐 GeeFlow：自动刷新不发 0x82 机身蓝牙扫描，避免扫描射频窗口干扰已连桥接秤
        try? await sendControlFrame(FF55Codec.scaleStatusRequest)
        if integrationFlags & 0x04 != 0 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            try? await sendControlFrame(FF55Codec.scaleStatusRequest)
        }
        if integrationFlags & 0x05 != 0 {
            try? await sendControlFrame(FF55Codec.scaleListRequest)
        }
        try? await Task.sleep(nanoseconds: 180_000_000)
        try? await sendControlFrame(FF55Codec.scaleOnlyStatusRequest)
        if integrationFlags & 0x04 != 0 || Date().timeIntervalSince(lastScaleBridgeEnableAt) < 60 {
            try? await Task.sleep(nanoseconds: 180_000_000)
            try? await sendControlFrame(FF55Codec.scaleOnlyListRequest)
        }
        lastScaleStatusQueryAt = Date()
        log("已安静查询机身附件集成标志与秤在线状态")
    }

    func scanMachineScales() async throws {
        lastManualScaleScanAt = Date()
        if integrationFlags & 0x04 == 0 {
            try await setScaleBridgeEnabled(true)
            try await Task.sleep(nanoseconds: 600_000_000)
        }
        // 发完 0x82 扫描指令后给机身留安静扫描窗口，不紧跟 0x8B 查询打断射频扫描
        try await sendControlFrame(FF55Codec.scaleScan)
        try? await Task.sleep(nanoseconds: 4_200_000_000)
        try? await sendControlFrame(FF55Codec.scaleOnlyStatusRequest)
    }

    func scanMachineGrinders() async throws {
        if integrationFlags & 0x01 == 0 {
            try await setGrinderBridgeEnabled(true)
            try await Task.sleep(nanoseconds: 600_000_000)
        }
        try await sendControlFrame(FF55Codec.scaleScan)
        try await sendControlFrame(FF55Codec.scaleStatusRequest)
    }

    func setScaleBridgeEnabled(_ enabled: Bool) async throws {
        bridgeScaleManualStopped = !enabled
        if enabled { lastScaleBridgeEnableAt = Date() }
        if isMockMode {
            integrationFlags = enabled ? (integrationFlags | 0x04) : (integrationFlags & ~0x04)
            return
        }
        let flags = integrationFlags != 0 ? integrationFlags : 5
        try await sendControlFrame(FF55Codec.integrationConnectivity(flags: flags, mask: 0x04, enabled: enabled))
        integrationFlags = enabled ? (integrationFlags | 0x04) : (integrationFlags & ~0x04)
    }

    func setGrinderBridgeEnabled(_ enabled: Bool) async throws {
        if isMockMode {
            integrationFlags = enabled ? (integrationFlags | 0x01) : (integrationFlags & ~0x01)
            return
        }
        let flags = integrationFlags != 0 ? integrationFlags : 4
        try await sendControlFrame(FF55Codec.integrationConnectivity(flags: flags, mask: 0x01, enabled: enabled))
        integrationFlags = enabled ? (integrationFlags | 0x01) : (integrationFlags & ~0x01)
        if enabled {
            try await sendControlFrame(FF55Codec.scaleListRequest)
            try await sendControlFrame(FF55Codec.scaleScan)
        }
    }

    func connectMachineScale(named name: String) async throws {
        if !isGrinderOnly(name) {
            bridgeScaleManualStopped = false
            if FF55Codec.isScaleName(name) {
                noteBridgeScaleRemembered(name, notifyAlways: true)
            }
            lastBridgeAutoConnectAt = Date()
        }
        if isMockMode {
            if FF55Codec.isGrinderName(name) { connectedGrinderName = name; grinderOperationStatus = 0 }
            else { connectedScaleName = name }
            return
        }
        if FF55Codec.isGrinderName(name), integrationFlags & 0x01 == 0 {
            try await setGrinderBridgeEnabled(true)
            try await Task.sleep(nanoseconds: 400_000_000)
        } else if !FF55Codec.isGrinderName(name), integrationFlags & 0x04 == 0 {
            try await setScaleBridgeEnabled(true)
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        try await sendControlFrame(FF55Codec.connectAccessory(name: name))
        log("已发送机身连接配件请求：\(name)")
    }

    /// 一键连接机身桥接秤全流程：开桥接位 → 查秤状态/配对列表 → 连记忆秤 → 搜秤 → 自动连唯一候选
    @discardableResult
    func connectBridgeScaleNow() async -> String {
        guard isConnected || isMockMode else { return "请先连接咖啡机，再连接机身桥接秤" }
        if bridgeConnectNowInFlight { return "正在自动搜索并连接桥接秤，请稍候…" }
        bridgeConnectNowInFlight = true
        defer { bridgeConnectNowInFlight = false }
        bridgeScaleManualStopped = false
        lastScaleBridgeEnableAt = Date()
        if isMockMode {
            integrationFlags |= 0x04
            return "演示模式：桥接已开启"
        }
        var baseFlags = integrationFlags != 0 ? integrationFlags : 0x01
        baseFlags |= 0x04
        integrationFlags = baseFlags
        try? await sendControlFrame(FF55Codec.integrationConnectivity(flags: baseFlags, mask: 0x04, enabled: true))
        try? await Task.sleep(nanoseconds: 350_000_000)

        try? await sendControlFrame(FF55Codec.scaleSearchQuery)
        try? await Task.sleep(nanoseconds: 200_000_000)
        try? await sendControlFrame(FF55Codec.scaleOnlyStatusRequest)
        try? await Task.sleep(nanoseconds: 200_000_000)
        try? await sendControlFrame(FF55Codec.scaleOnlyListRequest)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        if let cur = connectedScaleName, !cur.isEmpty, !isGrinderOnly(cur) {
            lastBridgeAutoConnectAt = Date()
            log("桥接秤已在线：\(cur)")
            return "桥接秤已连接：\(cur)"
        }

        let remembered = rememberedBridgeScaleName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remembered.isEmpty, !isGrinderOnly(remembered) {
            lastBridgeAutoConnectAt = Date()
            try? await sendControlFrame(FF55Codec.connectAccessory(name: remembered))
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if let cur = connectedScaleName, !cur.isEmpty, !isGrinderOnly(cur) { return "桥接秤已连接：\(cur)" }
        }

        lastManualScaleScanAt = Date()
        try? await sendControlFrame(FF55Codec.scaleScan)
        try? await Task.sleep(nanoseconds: 4_500_000_000)
        if let cur = connectedScaleName, !cur.isEmpty, !isGrinderOnly(cur) { return "桥接秤已连接：\(cur)" }

        let candidates = Array(Set(foundScaleNames.filter { !isGrinderOnly($0) })).sorted()
        var autoTarget: String? = nil
        if !remembered.isEmpty, candidates.contains(remembered) { autoTarget = remembered }
        else if candidates.count == 1 { autoTarget = candidates.first }
        if let target = autoTarget {
            lastBridgeAutoConnectAt = Date()
            noteBridgeScaleRemembered(target, notifyAlways: false)
            try? await sendControlFrame(FF55Codec.connectAccessory(name: target))
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if let cur = connectedScaleName, !cur.isEmpty, !isGrinderOnly(cur) { return "桥接秤已连接：\(cur)" }
            return "已向机身发送连接 \(target)，可点「刷新秤状态」确认上线"
        }
        if !candidates.isEmpty {
            return "找到 \(candidates.count) 台候选秤，请在电子秤页下方列表点选你的秤连接"
        }
        return "暂未搜到电子秤：请确认秤已开机并在咖啡机附近，然后再点一次「一键连接桥接秤」"
    }

    /// 从原始 FF55 帧提取候选秤名：0x81 在手动扫描 15s 窗口内放宽非磨豆机白名单；0x8C 机身明确 type==2 标为秤时也收
    private func extractBridgeScaleCandidate(_ frame: Data, manualWindow: Bool) -> String? {
        let b = [UInt8](frame)
        guard b.count >= 9, b[0] == 0xFF, b[1] == 0x55 else { return nil }
        let cmd = b[4]
        let len = (Int(b[5]) << 8) | Int(b[6])
        guard len > 0, b.count >= 7 + len else { return nil }
        let data = Array(b[7..<(7 + len)])
        if cmd == 0x81 {
            guard manualWindow else { return nil }
            return printableScaleName(from: data)
        } else if cmd == 0x8C, data.count >= 2 {
            let type = data[0]
            guard type == 2 || (manualWindow && type == 1) else { return nil }
            let nameLen = Int(data[1])
            guard nameLen > 0, 2 + nameLen <= data.count else { return nil }
            return printableScaleName(from: data[2..<(2 + nameLen)])
        }
        return nil
    }

    private func printableScaleName<S: Sequence>(from bytes: S) -> String? where S.Element == UInt8 {
        let cleanBytes = bytes.filter { $0 >= 32 && $0 < 127 }
        let trimmed = String(bytes: cleanBytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard trimmed.count >= 2, trimmed.count <= 32, !isGrinderOnly(trimmed), !trimmed.lowercased().contains("mt80") else { return nil }
        return trimmed
    }

    func disconnectMachineScale() async throws {
        bridgeScaleManualStopped = true
        if isMockMode { connectedScaleName = nil; return }
        guard let name = connectedScaleName else { return }
        try await sendControlFrame(FF55Codec.disconnectAccessory(name: name))
        connectedScaleName = nil
        log("已请求断开机身电子秤：\(name)")
    }

    func disconnectMachineGrinder() async throws {
        if isMockMode { connectedGrinderName = nil; return }
        guard let name = connectedGrinderName else { return }
        try await sendControlFrame(FF55Codec.disconnectAccessory(name: name))
        connectedGrinderName = nil
        log("已请求断开机身磨豆机：\(name)")
    }

    func runSingleDoseGrinder(size: Int, rpm: Int) async throws {
        guard (0...600).contains(size), (200...1000).contains(rpm) else {
            throw ModbusProtocolError.invalidArgument("研磨度需 0–600，转速需 200–1000 RPM")
        }
        guard connectedGrinderName != nil else { throw ModbusProtocolError.deviceNotReady("未连接兼容蓝牙磨豆机") }
        if isMockMode {
            grinderOperationStatus = 1
            log("演示：磨豆机以 size=\(size), rpm=\(rpm) 研磨 6 秒")
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                self?.grinderOperationStatus = 0
            }
            return
        }
        guard grinderOperationStatus == nil || grinderOperationStatus == 0 else {
            throw ModbusProtocolError.deviceNotReady("磨豆机非空闲状态（当前状态码 \(grinderOperationStatus!)）")
        }
        guard let standing = grinderStanding else {
            throw ModbusProtocolError.deviceNotReady("尚未收到磨豆机 0x20 状态帧（含 standing），请稍候或重新刷新后再试")
        }
        try await sendControlFrame(FF55Codec.grindCommand(standing: standing, size: size, rpm: rpm))
        log("发送磨豆机指令：size=\(size)，rpm=\(rpm)")
    }

    private func simulateControlFrame(_ data: Data) {
        let b = [UInt8](data)
        guard b.count > 7 else { return }
        switch b[4] {
        case 0x80:
            let name = String(decoding: b[7..<(b.count - 1)], as: UTF8.self)
            if FF55Codec.isGrinderName(name) { connectedGrinderName = name } else { connectedScaleName = name }
        case 0x87:
            let name = String(decoding: b[7..<(b.count - 1)], as: UTF8.self)
            if connectedScaleName == name { connectedScaleName = nil }
            if connectedGrinderName == name { connectedGrinderName = nil }
        default: break
        }
    }

    // MARK: - Mock 仿真器


    // MARK: - 双目标限幅与托管曲线执行引擎（App 侧外环，机身单次进入自由模式，全程不切 1459）

    private func recordFlowEstimatorSample(_ t: MachineTelemetry) {
        flowEstimator.addSample(time: t.receivedAt.timeIntervalSince1970, rawVolumeMl: t.volumeMl)
        let q = flowEstimator.latestEstimateMlS
        let rounded = (q * 10).rounded() / 10.0
        if abs(rounded - estimatedFlowMlS) >= 0.05 {
            estimatedFlowMlS = rounded
        }
    }

    private func teardownDualLimitTasksOnDisconnect() {
        cancelLITAManualTimerSupervision()
        litaReg15BeforeFreeSession = nil
        hostCurveGeneration &+= 1
        hostCurveTask?.cancel()
        hostCurveTask = nil
        manualLimitTask?.cancel()
        manualLimitTask = nil
        isManualLimitRunning = false
        limitEngagedNow = false
        flowEstimator.reset()
        clearHostCurvePublishedState()
    }

    private func clearHostCurvePublishedState() {
        activeHostProfile = nil
        hostCurveDesiredMain = 0
        hostCurveCommandedMain = 0
        hostCurveActiveLimit = 0
        hostCurveActiveStageIndex = 0
        hostCurveStageYieldG = 0
        hostCurveStagePumpElapsedS = 0
        hostCurveStatusNote = ""
        limitEngagedNow = false
    }

    private func requestLimitSafetyStop(_ reason: String) {
        log("双目标安全停泵：\(reason)")
        if let cb = onDualLimitSafetyStop {
            cb(reason)
        } else {
            Task { @MainActor [weak self] in await self?.stopBrewingWithEscalation() }
        }
    }

    /// 限幅外环/托管循环统一下发 1419 目标：
    /// 走普通 FIFO 队列（不抢 priorityFirst 插队饿死后台遥测）、0.65s 超时 + 底层自动重试 2 次，消除单帧超时堆积导致的通信看门狗误停泵。
    private func writeBoundedFreeTarget(mode: StagePriority, target: Double, label: String) async throws -> [Int] {
        let vals = FreehandLiveLogic.registerValues(mode: mode, target: target)
        if activeStopTask != nil, vals.contains(where: { $0 != 0 }) {
            throw ModbusProtocolError.cancelled("停止进行中，拒绝非零自由目标写入")
        }
        if isMockMode {
            if mode == .pressure { freeTargetPressure = target } else { freeTargetFlow = target }
            mockActiveProfile = BrewProfile(name: "自由", brewTempC: config.brewTempTarget, finishKind: .volume, finishValue: 9999,
                                            stages: [BrewStage(label: "自由", duration: 600, priority: mode,
                                                               pressure: mode == .pressure ? target : 0, flow: mode == .flow ? target : 0)])
            if mockBrewStart == nil { mockBrewStart = Date() }
            liveFreeLastSentValues = vals
            return vals
        }
        let req = try ModbusCodec.writeRegisters(address: WDG.regFreeVarTargetBase, values: vals)
        _ = try await runModbus(req, expectedFC: 0x10, timeout: 0.65, allowRetry: true, label: label)
        liveFreeLastSentValues = vals
        return vals
    }

    // MARK: 手滑限幅（压力优先时限流量、流量优先时限压力）

    func kickManualLimitWorker() {
        guard activeStopTask == nil, freeLimitEnabled, activeHostProfile == nil, runStatus == .freeVariable, !isFreeModeTransitioning else { return }
        pendingLiveFreeTarget = nil
        if let t = manualLimitTask, !t.isCancelled, manualLimitController.mode == freeSessionMode { return }
        manualLimitTask?.cancel()
        manualLimitTask = nil
        manualLimitLastSentVals = nil
        manualLimitConsecutiveFails = 0
        let userMaxP = userMaxPressureProvider?() ?? 12.0
        let initMode = freeSessionMode
        manualLimitController = DualLimitController(mode: initMode, maxPressureBar: userMaxP, maxFlowMlS: ProfileCompiler.defaultMaxFlowMlS)
        manualLimitController.reset(initialCap: initMode == .pressure ? freeTargetPressure : freeTargetFlow)
        isManualLimitRunning = true

        manualLimitTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var lastWriteAt = Date.distantPast
            while !Task.isCancelled {
                guard self.freeLimitEnabled, self.activeHostProfile == nil,
                      self.runStatus == .freeVariable, !self.isFreeModeTransitioning,
                      self.activeStopTask == nil else {
                    self.isManualLimitRunning = false
                    self.limitEngagedNow = false
                    return
                }
                let now = Date()
                if !self.isMockMode, (!self.isConnected || self.telemetryAgeSeconds > 3.5) {
                    // 看门狗保护触发停泵时绝不悄悄修改用户「限流/限压」开关勾选状态
                    self.isManualLimitRunning = false
                    self.limitEngagedNow = false
                    self.requestLimitSafetyStop("手滑限幅运行中遥测超过 3.5 秒未更新，已触发自动停泵保护（限幅开关保持开启）")
                    return
                }

                let mode = self.freeSessionMode
                if self.manualLimitController.mode != mode {
                    self.manualLimitController = DualLimitController(mode: mode, maxPressureBar: userMaxP, maxFlowMlS: ProfileCompiler.defaultMaxFlowMlS)
                    self.manualLimitController.reset(initialCap: mode == .pressure ? self.freeTargetPressure : self.freeTargetFlow)
                    self.manualLimitLastSentVals = nil
                }
                let userTarget = mode == .pressure ? self.freeTargetPressure : self.freeTargetFlow
                // 定压限流上限为流量上限(ml/s)；定流限压上限为压力上限(bar)
                let appliedLimit = mode == .pressure ? min(ProfileCompiler.defaultMaxFlowMlS, max(0.3, self.freeFlowLimitMlS)) : min(userMaxP, max(2.0, self.freePressureLimitBar))
                let cmd = self.manualLimitController.tick(mainTarget: userTarget, limitTarget: appliedLimit,
                                                          measuredPressureBar: self.telemetry.pressureBar,
                                                          measuredFlowMlS: self.estimatedFlowMlS,
                                                          at: now.timeIntervalSince1970)
                self.limitEngagedNow = appliedLimit > 0.05 && cmd < userTarget - 0.06

                let vals = FreehandLiveLogic.registerValues(mode: mode, target: cmd)
                let dueWrite = now.timeIntervalSince(lastWriteAt) >= 0.12
                let changed = vals != self.manualLimitLastSentVals
                if dueWrite && (changed || now.timeIntervalSince(lastWriteAt) >= 1.2) {
                    lastWriteAt = now
                    do {
                        _ = try await self.writeBoundedFreeTarget(mode: mode, target: cmd, label: "手滑限幅目标")
                        self.manualLimitLastSentVals = vals
                        self.manualLimitConsecutiveFails = 0
                    } catch {
                        self.manualLimitConsecutiveFails += 1
                        if self.manualLimitConsecutiveFails >= 20 {
                            self.isManualLimitRunning = false
                            self.requestLimitSafetyStop("手滑限幅连续写入 1419 失败（蓝牙通信长时间异常），已触发自动停泵保护（限幅开关保持开启）")
                            return
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            self.isManualLimitRunning = false
        }
    }

    private func stopManualLimitWorker(restoreUserTarget: Bool) {
        manualLimitTask?.cancel()
        manualLimitTask = nil
        isManualLimitRunning = false
        limitEngagedNow = false
        manualLimitLastSentVals = nil
        if restoreUserTarget, activeHostProfile == nil {
            if runStatus == .freeVariable, isConnected {
                pendingLiveFreeTarget = (freeSessionMode, freeSessionMode == .pressure ? freeTargetPressure : freeTargetFlow)
                liveFreeLastSentValues = nil
                kickLiveFreeWorker()
            }
        }
    }

    // MARK: 托管曲线启动与执行循环

    private func startHostedCurveBrew(profile: BrewProfile, primaryMode: StagePriority, userMaxPressureBar: Double) async throws {
        guard supportsLiveFreeSession else {
            throw ModbusProtocolError.deviceNotReady(LITAControlPolicy.freehandUnsupportedMessage)
        }
        if let blocker = capabilities.profileBlocker(profile) {
            throw ModbusProtocolError.invalidArgument(blocker)
        }
        if primaryMode == .flow && !capabilities.supportsFlowControl {
            throw ModbusProtocolError.invalidArgument("\(machineModel.displayName) 为单泵机型，不支持流量主控托管曲线")
        }
        let issues = ProfileCompiler.validationErrors(profile, maxPressure: userMaxPressureBar, maxFlow: ProfileCompiler.defaultMaxFlowMlS)
        guard issues.isEmpty else { throw ModbusProtocolError.invalidArgument(issues.joined(separator: "；")) }

        // 先清理上一轮托管/手滑状态并确保停止完成
        hostCurveTask?.cancel()
        hostCurveTask = nil
        manualLimitTask?.cancel()
        manualLimitTask = nil
        if runStatus != .idle {
            await stopBrewingWithEscalation()
        }
        _ = try? await refreshStatusNow()
        guard runStatus == .idle else {
            throw ModbusProtocolError.deviceNotReady("机器当前为 \(runStatus.label)，请先停止后再启动托管曲线")
        }
        try ensureBrewAllowedNow()

        // 仅以 0 初始目标进入一次机身自由模式（1459 整杯锁定），之后由 App 按曲线时间轴连续下发目标
        let startGen = stopGeneration
        // 在开泵脉冲发出前锁定曲线计时零点；液重零点用 brewNetWeightProvider（开泵前去皮基准），不再等确认后晚采
        let brewClockStart = Date()
        try await startFreeVariable(mode: primaryMode, target: 0.0, expectedStopGen: startGen)

        var confirmed = isMockMode || runStatus == .freeVariable
        for i in 0..<8 where !confirmed {
            if i > 0 { try? await Task.sleep(nanoseconds: 150_000_000) }
            confirmed = ((try? await refreshStatusNow()) ?? .idle) == .freeVariable
        }
        guard confirmed else {
            await stopBrewingWithEscalation()
            throw ModbusProtocolError.deviceNotReady("进入自由模式未确认成功（当前 \(runStatus.label)），已取消托管曲线启动")
        }
        guard startGen == stopGeneration else {
            await stopBrewingWithEscalation()
            throw ModbusProtocolError.cancelled("托管曲线启动已被停止请求取消")
        }

        // 曲线计时从泵开始出水起算；记录泵水量基线与秤基线
        let now = Date()
        uploadedWorkingProfile = profile
        lastUploadedProfileID = profile.id
        let modeLabel = primaryMode == .pressure ? "定压限流" : "定流限压"
        let hasZeroDurationStage = profile.stages.contains { $0.duration <= 0 }
        lastUploadSummary = profile.requiresStageWeightStepper
            ? (hasZeroDurationStage
                ? "App 托管纯液重模式运行中：\(profile.name)（\(modeLabel)，时间上限 0 的段只按本段秤液重跳段）"
                : "App 托管阶段液重跳段运行中：\(profile.name)（\(modeLabel)，每段达时间或本段秤液重即跳下一段）")
            : "App 托管曲线运行中：\(profile.name)（\(modeLabel)，全程不切维度）"
        log("启动托管曲线「\(profile.name)」：主控 \(primaryMode.label)，步进器=\(profile.requiresStageWeightStepper)，纯液重段=\(hasZeroDurationStage)，锁 \(primaryMode.label) 维度")

        flowEstimator.reset()
        estimatedFlowMlS = 0
        activeHostProfile = profile
        hostCurvePrimary = primaryMode
        hostCurveDesiredMain = HostedCurveTimeline.point(at: 0, stages: profile.stages, primaryMode: primaryMode).mainTarget
        hostCurveCommandedMain = 0
        hostCurveActiveLimit = 0
        hostCurveActiveStageIndex = 0
        hostCurveStageYieldG = 0
        hostCurveStagePumpElapsedS = 0
        hostCurveStatusNote = "托管曲线启动，外环限幅就绪"
        limitEngagedNow = false
        lastHostStatusRefreshAt = now
        lastBackgroundTelemetryAt = now

        hostCurveGeneration &+= 1
        let gen = hostCurveGeneration
        hostCurveTask?.cancel()
        hostCurveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runHostedCurveLoop(profile: profile, primaryMode: primaryMode,
                                          userMaxPressureBar: userMaxPressureBar,
                                          generation: gen, startedAt: brewClockStart)
        }
    }

    private func runHostedCurveLoop(profile: BrewProfile,
                                    primaryMode: StagePriority,
                                    userMaxPressureBar: Double,
                                    generation gen: Int,
                                    startedAt: Date) async {
        var limiter = DualLimitController(mode: primaryMode, maxPressureBar: userMaxPressureBar, maxFlowMlS: ProfileCompiler.defaultMaxFlowMlS)
        limiter.reset(initialCap: 0)

        var lastSentVals: [Int]? = nil
        var lastWriteAt = Date.distantPast
        var writeFails = 0
        let startRawVolume = telemetry.volumeMl
        var rawVolOffset = 0.0
        var prevRawVol = startRawVolume
        let scaleAtStart = scaleSnapshotProvider?() ?? (hasFresh: isMockMode || connectedScaleName != nil, weightG: telemetry.weight1415G)
        let baselineScaleW = scaleAtStart.hasFresh ? scaleAtStart.weightG : 0.0
        let preDrip = preDripCompensationProvider?() ?? 0.0
        let wallTimeout = StageWeightStepper.recommendedWallTimeoutS(for: profile)
        var weightStepper: StageWeightStepper? = profile.requiresStageWeightStepper
            ? StageWeightStepper(stages: profile.stages, primaryMode: primaryMode, wallTimeoutS: wallTimeout)
            : nil
        var lastStepTickAt: Date = startedAt

        func clearIfOwner() {
            self.clearHostCurvePublishedState()
        }

        func finishNaturally(_ reason: String) async {
            guard self.hostCurveGeneration == gen else { return }
            self.hostCurveGeneration &+= 1
            clearIfOwner()
            self.log(reason)
            // 在独立 Task 中执行停泵确认，避免 self-cancel 中断停止脉冲
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.stopBrewing()
                    self.log("托管曲线停机确认完成：\(reason)")
                } catch {
                    self.requestLimitSafetyStop("托管曲线结束时停泵确认异常：\(error.localizedDescription)，请确认机身已停")
                }
            }
        }

        while !Task.isCancelled, self.hostCurveGeneration == gen {
            let now = Date()
            let t = now.timeIntervalSince(startedAt)

            // 1. 蓝牙与遥测看门狗（2 秒无新鲜遥测立即进入安全停泵流程）
            if !isMockMode {
                if !isConnected {
                    hostCurveGeneration &+= 1
                    clearIfOwner()
                    log("托管曲线运行中蓝牙断开，已终止托管循环")
                    return
                }
                if telemetryAgeSeconds > 3.5 {
                    hostCurveGeneration &+= 1
                    clearIfOwner()
                    requestLimitSafetyStop("托管曲线运行中遥测超过 3.5 秒未更新，已自动停泵保护")
                    return
                }
            }

            // 2. 机身被实体键手动停止 / 自动退回待机：识别为自然结束，不盲目补发运行脉冲
            if !isFreeModeTransitioning && activeStopTask == nil && t > (profile.hasStageWeightLimits ? 1.5 : 3.0) {
                if runStatus == .idle {
                    hostCurveGeneration &+= 1
                    clearIfOwner()
                    log("机身已自行退出萃取（机身按键或机身内部停止条件），托管曲线正常结束")
                    return
                }
                if runStatus == .profile || runStatus == .manual || runStatus == .cleaning {
                    hostCurveGeneration &+= 1
                    clearIfOwner()
                    log("机身运行状态变为 \(runStatus.label)，托管循环退出")
                    return
                }
            }

            // 3. 计算本杯累计泵水量（处理 1411 中途清零）
            let rawNow = telemetry.volumeMl
            if rawNow < prevRawVol - 3.0 { rawVolOffset += prevRawVol }
            prevRawVol = rawNow
            let netPumped = max(0, rawNow - startRawVolume + rawVolOffset)

            // 4. 全局结束目标与阶段推进（有阶段液重目标时由 StageWeightStepper 统一处理「时间/本段秤液重先到先跳 + 末段停机」）
            let sSnap = scaleSnapshotProvider?() ?? (hasFresh: isMockMode || connectedScaleName != nil, weightG: telemetry.weight1415G)
            let brewNet = brewNetWeightProvider?()
            let netWeight = brewNet?.netWeightG ?? (sSnap.hasFresh ? max(0, sSnap.weightG - baselineScaleW) : 0.0)
            let scaleFreshNow = brewNet?.hasFresh ?? sSnap.hasFresh
            let desired: Double
            let lim: Double
            let isSoakNow: Bool
            let stageIdxOut: Int
            var stepNote: String? = nil
            var stageAdvancedNow = false

            if weightStepper != nil {
                let dt = min(0.4, max(0.02, now.timeIntervalSince(lastStepTickAt)))
                lastStepTickAt = now
                var ws = weightStepper!
                let leadG = weightLeadAdvanceProvider?() ?? 0.0
                let d = ws.step(dt: dt, netWeightG: netWeight, scaleFresh: scaleFreshNow, netPumpedMl: netPumped,
                                finishKind: profile.finishKind, finishValue: profile.finishValue, preDripG: preDrip, wallElapsedS: t,
                                weightAdvanceG: leadG)
                weightStepper = ws
                stageAdvancedNow = d.advancedThisTick
                if d.shouldStopBrew {
                    await finishNaturally(d.finishReason)
                    return
                }
                desired = d.mainTarget
                lim = d.limitTarget
                isSoakNow = d.isSoak
                stageIdxOut = d.stageIndex
                stepNote = d.statusNote
                hostCurveStageYieldG = d.stageYieldG
                hostCurveStagePumpElapsedS = d.pumpElapsedS
            } else {
                if t >= 1.5 {
                    if profile.finishKind == .weight, profile.finishValue > 0, sSnap.hasFresh,
                       netWeight >= max(5.0, profile.finishValue - preDrip) {
                        await finishNaturally(String(format: "已达目标液重 %.0fg（实测净液重 %.1fg），托管曲线自动停萃", profile.finishValue, netWeight))
                        return
                    }
                    if profile.finishKind == .volume, profile.finishValue > 0, netPumped >= profile.finishValue {
                        await finishNaturally(String(format: "已达目标泵水量 %.0fmL，托管曲线自动停萃", profile.finishValue))
                        return
                    }
                    if t >= wallTimeout {
                        await finishNaturally(String(format: "托管曲线达到墙钟保护上限 %.0fs，已自动停萃", wallTimeout))
                        return
                    }
                }
                let pt = HostedCurveTimeline.point(at: t, stages: profile.stages, primaryMode: primaryMode)
                desired = pt.mainTarget
                lim = pt.isSoak ? 0.0 : pt.limitTarget
                isSoakNow = pt.isSoak
                stageIdxOut = pt.stageIndex
                hostCurveStagePumpElapsedS = pt.stageElapsed
            }

            // 5. 外环限幅（限流器内部反馈沿用经整定的泵流量估算，防止预浸粉饼吸水时杯口流速为 0 引起积分超压；对外展示与变流参考统一用秤流速）
            let cmd = limiter.tick(mainTarget: desired, limitTarget: lim,
                                   measuredPressureBar: telemetry.pressureBar,
                                   measuredFlowMlS: estimatedFlowMlS,
                                   at: now.timeIntervalSince1970)

            hostCurveDesiredMain = desired
            hostCurveCommandedMain = cmd
            hostCurveActiveLimit = lim
            hostCurveActiveStageIndex = min(max(0, stageIdxOut), max(0, profile.stages.count - 1))
            let cappingNow = !isSoakNow && lim >= DualCurveRouter.minimumLimitValue && cmd < desired - 0.06
            limitEngagedNow = cappingNow
            if let note = stepNote, !note.isEmpty {
                hostCurveStatusNote = cappingNow
                    ? String(format: "%@ · 限幅已介入（下发 %.2f）", note, cmd)
                    : note
            } else if isSoakNow {
                hostCurveStatusNote = "段后浸泡（第 \(stageIdxOut + 1) 段后）：泵目标归 0"
            } else if cappingNow {
                hostCurveStatusNote = primaryMode == .pressure
                    ? String(format: "限流介入：压住压力（下发 %.1f bar）以守住流量上限 %.1f ml/s", cmd, lim)
                    : String(format: "限压介入：收住流量（下发 %.1f ml/s）以守住压力上限 %.1f bar", cmd, lim)
            } else {
                hostCurveStatusNote = String(format: "第 %d 段托管推进：目标 %.1f · 下发 %.1f%@", stageIdxOut + 1, desired, cmd, primaryMode == .pressure ? " bar" : " ml/s")
            }

            // 6. 写目标：变化才写，最小写间隔 100ms（GeeFlow DATA-S 实测下限），心跳 0.8s 一次
            let vals = FreehandLiveLogic.registerValues(mode: primaryMode, target: cmd)
            let elapsedSinceWrite = now.timeIntervalSince(lastWriteAt)
            // 液重到点跳段当拍立即下发新目标（不等 0.1s 节流），消除换段响应延迟
            if stageAdvancedNow || (elapsedSinceWrite >= 0.1 && (vals != lastSentVals || elapsedSinceWrite >= 0.8)) {
                lastWriteAt = Date()
                do {
                    _ = try await writeBoundedFreeTarget(mode: primaryMode, target: cmd, label: "托管曲线目标")
                    lastSentVals = vals
                    writeFails = 0
                } catch {
                    writeFails += 1
                    if writeFails >= 20 {
                        hostCurveGeneration &+= 1
                        clearIfOwner()
                        requestLimitSafetyStop("托管曲线连续写入目标失败（蓝牙繁忙/断连），已触发自动停泵保护")
                        return
                    }
                }
            }

            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func setMockMode(_ enabled: Bool) {
        if enabled == isMockMode {
            if enabled { startMockSimulation() }
            return
        }
        if enabled { startMockSimulation() } else { stopMockSimulation() }
        onPreferenceChange?()
    }

    private func startMockSimulation() {
        ble.disconnect()
        isMockMode = true
        isConnected = true
        isReady = true
        peripheralUUID = nil
        connectedDeviceName = "\(machineModel.displayName) 仿真机"
        firmwareVersion = machineModel == .dataS ? 18713 : 213
        runStatus = .idle
        config.brewTempTarget = 92
        config.brewBoilerEnabled = true
        config.steamBoilerEnabled = false
        connectedScaleName = "BOOKOO-MOCK"
        foundScaleNames = ["BOOKOO-MOCK", "TFY_Mock"]
        foundGrinderNames = ["BGM_MockPro"]
        integrationFlags = 0x05
        grinderStanding = 0
        grinderOperationStatus = 0
        errorBanner = nil
        lastUploadVerified = false
        log("进入内置 DATA-S 仿真模式（固件模拟 18713，可手动改格式）")
    }

    private func stopMockSimulation() {
        teardownDualLimitTasksOnDisconnect()
        isMockMode = false
        isConnected = false
        isReady = false
        runStatus = .unknown
        connectedScaleName = nil
        connectedDeviceName = "未连接咖啡机"
        telemetry = MachineTelemetry()
        mockBrewStart = nil
        onPreferenceChange?()
        startScan()
    }

    private func startMockTimer() {
        mockLoopTask?.cancel()
        mockLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                self?.stepMock(dt: 0.12)
            }
        }
    }

    private func mockStartBrew(with profile: BrewProfile, finishOverride: (kind: FinishKind, value: Double)?) {
        mockActiveProfile = profile
        mockFinishOverride = finishOverride
        mockBrewStart = Date()
        mockPressure = 0
        mockFlow = 0
        mockVolume = 0
        mockScaleBaselineAtBrew = mockScaleWeightG
        mockLastWeightRate = 0
        runStatus = .profile
        lastUploadVerified = lastUploadVerified
    }

    private func finishMockBrew() {
        mockBrewStart = nil
        runStatus = .idle
        let netW = mockScaleWeightG - mockScaleBaselineAtBrew
        log("萃取结束：净液重 \(String(format: "%.1f", netW))g，泵水 \(String(format: "%.0f", mockVolume))mL")
    }

    private func stepMock(dt: Double) {
        guard isMockMode else { return }
        let targetBrew = Double(config.brewTempTarget)
        mockBrewTemp += (targetBrew - mockBrewTemp) * min(1, dt * 0.35)
        let targetSteam = config.steamBoilerEnabled ? Double(config.steamTempTarget) : min(108, mockSteamTemp)
        mockSteamTemp += (targetSteam - mockSteamTemp) * min(1, dt * 0.05)

        var elapsed = 0.0
        if let start = mockBrewStart {
            elapsed = Date().timeIntervalSince(start)
            let pt = mockActiveProfile.targetPoint(at: elapsed)
            let resistance = 2.75 + sin(elapsed * 0.35) * 0.22 // 模拟粉饼阻力
            if pt.active {
                if mockActiveProfile.stages.contains(where: { $0.priority == .flow && $0.flow > 0 }) && pt.pressure == 0 {
                    // 流量优先段
                    mockFlow += (pt.flow - mockFlow) * min(1, dt * 5)
                    let targetP = mockFlow * resistance
                    mockPressure += (targetP - mockPressure) * min(1, dt * 4)
                } else {
                    mockPressure += (pt.pressure - mockPressure) * min(1, dt * 4.5)
                    let targetF = max(0, (mockPressure - 0.3) / resistance)
                    mockFlow += (targetF - mockFlow) * min(1, dt * 5)
                }
            } else {
                mockPressure *= 0.82
                mockFlow *= 0.8
            }
            mockFlow = max(0, mockFlow)
            mockPressure = max(0, mockPressure)
            let prevVol = mockVolume
            mockVolume += mockFlow * dt
            if elapsed > 5.2 || mockVolume > 12 {
                let prevW = mockScaleWeightG
                let desiredFlow = max(0, mockFlow - (mockVolume - prevVol) * 0)
                mockScaleWeightG += max(0, desiredFlow * 0.93 * dt * (elapsed > 6.5 ? 1 : (elapsed - 5.2) / 1.3))
                mockLastWeightRate = max(0, (mockScaleWeightG - prevW) / dt)
            }

            let finish = mockFinishOverride ?? (mockActiveProfile.finishKind, mockActiveProfile.finishValue)
            let nativeScaleReady = connectedScaleName != nil
            if finish.kind == .weight && nativeScaleReady && (mockScaleWeightG - mockScaleBaselineAtBrew) >= finish.value {
                finishMockBrew()
            } else if finish.kind == .volume && mockVolume >= finish.value {
                finishMockBrew()
            } else if elapsed > max(95, mockActiveProfile.plannedWallDuration + 35) {
                finishMockBrew()
            }
        } else {
            if runStatus == .cleaning, let endAt = mockCleaningEndAt, Date() >= endAt {
                runStatus = .idle
                mockCleaningEndAt = nil
                log("演示：清洁程序已自动完成")
            }
            mockPressure *= 0.65
            mockFlow *= 0.65
            if runStatus == .cleaning {
                mockFlow = 3.0
                mockVolume += mockFlow * dt
            }
            mockLastWeightRate = 0
        }

        var w = Array(repeating: 0, count: 22)
        w[1] = Int((elapsed * 10).rounded())
        w[2] = mockErrorCode
        w[4] = Int((mockSteamTemp * 10).rounded())
        w[5] = Int((mockBrewTemp * 10).rounded())
        w[6] = Int((mockPressure * 10).rounded())
        w[7] = Int(mockVolume.rounded())
        w[8] = connectedScaleName != nil ? Int((mockScaleWeightG * 10).rounded()) : 0
        w[11] = connectedScaleName != nil ? Int((mockScaleWeightG * 10).rounded()) : 0
        w[13] = Int(elapsed.rounded())
        w[18] = Int(mockFlow.rounded())
        w[19] = Int((mockLastWeightRate * 10).rounded())

        var t = MachineTelemetry()
        t.rawWords = w
        t.steamTempC = Double(w[4]) / 10
        t.brewTempC = Double(w[5]) / 10
        t.pressureBar = Double(w[6]) / 10
        t.volumeMl = Double(w[7])
        t.weight1415G = Double(w[11]) / 10
        t.weight1412G = Double(w[8]) / 10
        t.weightG = connectedScaleName != nil ? t.weight1415G : 0
        t.flowMlS = Double(w[18])
        t.weightRateG = Double(w[19]) / 10
        t.elapsedSeconds = Double(w[1]) / 10
        t.shotTimeS = w[13]
        t.errorCode = mockErrorCode
        t.receivedAt = Date()
        telemetry = t
        lastPollAt = Date()
        recordFlowEstimatorSample(t)
        appendTelemetryTimelineSample()
    }
}


extension MachineManager {
    private func readRegistersChunked(address: Int, count: Int, chunkSize: Int = 40) async throws -> [Int] {
        var result: [Int] = []
        var offset = 0
        while offset < count {
            let n = min(chunkSize, count - offset)
            let req = try ModbusCodec.readHolding(address: address + offset, count: n)
            let resp = try await runModbus(req, expectedFC: 0x03, timeout: 1.0, allowRetry: true, label: "批量读寄存器 \(address + offset)")
            let chunk = try ModbusCodec.parseRegisters(resp, expectedCount: n)
            result.append(contentsOf: chunk)
            offset += n
        }
        return result
    }

    /// 从机身工作槽（2048 / 模式 87）或绑定槽（2560 / 模式 88）反向读取曲线（支持分段与原生 128 点录制表）
    func readProfileFromMachine(isBinding: Bool) async throws -> BrewProfile {
        let label = isBinding ? "绑定槽" : "工作槽"
        if isMockMode {
            try await Task.sleep(nanoseconds: 400_000_000)
            let baseProfile = uploadedWorkingProfile ?? BrewProfile.presets[0]
            var copy = baseProfile
            copy.id = UUID()
            copy.name = "演示\(label) · \(baseProfile.name)"
            copy.notes = "演示模式读取机身槽位曲线"
            copy.updatedAt = Date()
            return copy
        }
        guard isConnected && isReady else {
            throw ModbusProtocolError.deviceNotReady("咖啡机蓝牙未连接就绪，无法读取机身曲线")
        }
        let modeReg = isBinding ? WDG.boundProfileModeRegister : WDG.profileModeRegister
        let modeVal = try? await readSingleRegister(modeReg)
        let tempC = min(105, max(75, config.brewTempTarget))

        if modeVal == WDG.recordingProfileMode {
            var banks: [Int: [Int]] = [:]
            for base in WDG.freeVarBankBases {
                banks[base] = try await readRegistersChunked(address: base, count: WDG.fvHalfCount)
            }
            let keyOffset = isBinding ? 1 : 0
            var paramRegs: [Int: Int] = [modeReg: WDG.recordingProfileMode]
            let paramAddrs = [
                WDG.freeVarFinishCondBase + keyOffset,
                WDG.fvTargetValueBase + keyOffset,
                WDG.fvControlModeBase + keyOffset,
                WDG.fvAutoLinkBase + keyOffset
            ]
            for addr in paramAddrs {
                paramRegs[addr] = (try? await readSingleRegister(addr)) ?? 0
            }
            guard var out = ProfileCompiler.decodeWorkingProfile(
                words: [], modeValue: WDG.recordingProfileMode, format: effectiveFormat,
                name: "机身读取\(label)·原生曲线", isBinding: isBinding,
                banks: banks, paramRegs: paramRegs) else {
                throw ModbusProtocolError.unexpectedResponse("机身\(label)为原生曲线模式，但曲线表数据无法解码")
            }
            out.brewTempC = tempC
            log("已从机身\(label)反向读取原生 128 点曲线表")
            return out
        }

        let base = isBinding ? WDG.profileBoundBase : WDG.profileWorkingBase
        let words = try await readRegistersChunked(address: base, count: 120)
        guard words.contains(where: { $0 != 0 }) else {
            throw ModbusProtocolError.unexpectedResponse("机身\(label)存储区为空，还没有保存曲线")
        }
        guard var out = ProfileCompiler.decodeWorkingProfile(
            words: words, modeValue: modeVal, format: effectiveFormat,
            name: "机身读取\(label)", isBinding: isBinding) else {
            throw ModbusProtocolError.unexpectedResponse("机身\(label)未解码出有效分段（模式字 \(modeVal.map(String.init) ?? "?")）")
        }
        out.brewTempC = tempC
        log("已从机身\(label)反向读取曲线（\(out.stages.count) 段）")
        return out
    }

    /// 用指定冲洗参数临时启动机身清洁，清洁结束自动恢复机身存储的原参数（不影响用户机身面板原预设）
    func runCleaningWithTempSettings(timeS: Int, standbyS: Int, count: Int) async throws {
        if isMockMode {
            try await startCleaningProgram(timeS: Double(timeS), standbyS: Double(standbyS), count: count, writeSettingsFirst: true)
            let orig = pendingCleanRegs ?? [20, 5, 6]
            config.cleaningTimeS = Double(orig[0])
            config.cleaningStandbyS = Double(orig[1])
            config.cleaningCount = orig[2]
            log("演示：临时参数冲洗启动，参数显示已恢复 \(orig)")
            return
        }
        // 先恢复可能残留的上一轮备份，再读取最干净的原始参数，防止连续点两次快捷冲洗丢备份
        if let old = pendingCleanRegs, isConnected, isReady {
            try? await writeSingleFC10(WDG.cleaningTimeRegister, value: old[0])
            try? await writeSingleFC10(WDG.cleaningStandbyRegister, value: old[1])
            try? await writeSingleFC10(WDG.cleaningCountRegister, value: old[2])
            pendingCleanRegs = nil
        }
        let orig0 = (try? await readSingleRegister(WDG.cleaningTimeRegister)) ?? Int(config.cleaningTimeS.rounded())
        let orig1 = (try? await readSingleRegister(WDG.cleaningStandbyRegister)) ?? Int(config.cleaningStandbyS.rounded())
        let orig2 = (try? await readSingleRegister(WDG.cleaningCountRegister)) ?? config.cleaningCount
        let backup = [orig0, orig1, orig2]

        try await startCleaningProgram(timeS: Double(timeS), standbyS: Double(standbyS), count: count, writeSettingsFirst: true)
        pendingCleanRegs = backup

        cleaningRestoreTask?.cancel()
        let startedAt = Date()
        cleaningRestoreTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var idleStreak = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                if self.isMockMode { self.pendingCleanRegs = nil; return }
                guard self.isConnected, self.isReady else { idleStreak = 0; continue }
                if Date().timeIntervalSince(startedAt) < 5 { continue }
                _ = try? await self.refreshStatusNow()
                if self.runStatus == .idle { idleStreak += 1 } else { idleStreak = 0 }
                let timedOut = Date().timeIntervalSince(startedAt) > 1200
                if (idleStreak >= 3 || timedOut), let regs = self.pendingCleanRegs {
                    self.cleaningRestoreTask = nil
                    do {
                        try await self.writeSingleFC10(WDG.cleaningTimeRegister, value: regs[0])
                        try await self.writeSingleFC10(WDG.cleaningStandbyRegister, value: regs[1])
                        try await self.writeSingleFC10(WDG.cleaningCountRegister, value: regs[2])
                        self.config.cleaningTimeS = Double(regs[0])
                        self.config.cleaningStandbyS = Double(regs[1])
                        self.config.cleaningCount = regs[2]
                        self.pendingCleanRegs = nil
                        self.log("清洁结束，已自动恢复机身原清洁参数：\(regs[0])s / 停\(regs[1])s × \(regs[2])")
                    } catch {
                        self.log("恢复机身原清洁参数失败：\(error.localizedDescription)，重连待机后会重试")
                    }
                    return
                }
            }
        }
    }

    /// 执行一次短时低压冲水降温（借用机身 M 键短时运行，结束后自动恢复原 M 键预设参数）
    func performLowPressureFlush(timeS: Double = 4.0, pressureBar: Double = 2.5) async throws {
        let tSec = min(10.0, max(1.5, timeS))
        let pBar = min(5.0, max(1.0, pressureBar))
        if isMockMode {
            log("演示：自动冲水降温 \(tSec)s / \(pBar) bar（模拟）")
            try await Task.sleep(nanoseconds: UInt64(min(2.0, tSec) * 1_000_000_000))
            return
        }
        guard isConnected && isReady else { throw ModbusProtocolError.deviceNotReady("蓝牙未连接就绪") }
        if usesLITAStageProtocol {
            // LITA 保护：自动冲水不借用 reg 17/19 + coil 154（154 在 LITA 上不一定出水，且改写/恢复失败会污染机身实体 M 键的时间与压力预设）。
            throw ModbusProtocolError.deviceNotReady("LITA 已保护机身 M 键参数与出水通道，不使用 M 档 154 低压冲水；请使用机身清洁/冲洗功能。")
        }
        _ = try await refreshStatusNow()
        guard runStatus == .idle else { throw ModbusProtocolError.deviceNotReady("机器非待机，取消自动冲水") }
        try ensureBrewAllowedNow()

        let expT = Int((tSec * 10).rounded())
        let expP = Int((pBar * 10).rounded())
        let origT = (try? await readSingleRegister(WDG.regManualBrewTime)) ?? Int((config.manualBrewTimeS * 10).rounded())
        let origP = (try? await readSingleRegister(WDG.regManualBrewPressure)) ?? Int((config.manualBrewPressureBar * 10).rounded())

        // 防呆：绝不把异常 0 秒 / 0 bar（或越界值）写回机身 M 键寄存器，避免冲水后机身实体 M 键变成 0 bar 不出水
        let safeT = (5...900).contains(origT) ? origT : Int((min(60, max(1, config.manualBrewTimeS)) * 10).rounded())
        let safeP = (10...150).contains(origP) ? origP : Int((min(12, max(1, config.manualBrewPressureBar)) * 10).rounded())
        func restoreM() async {
            for _ in 0..<2 {
                do {
                    try await self.writeSingleFC10(WDG.regManualBrewTime, value: safeT)
                    try await self.writeSingleFC10(WDG.regManualBrewPressure, value: safeP)
                    self.config.manualBrewTimeS = Double(safeT) / 10.0
                    self.config.manualBrewPressureBar = Double(safeP) / 10.0
                    return
                } catch {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
            self.log("警告：自动冲水后恢复 M 键参数失败，请检查手动定压预设")
        }

        do {
            try await writeSingleFC10(WDG.regManualBrewTime, value: expT)
            try await writeSingleFC10(WDG.regManualBrewPressure, value: expP)
            try await pulseCoil(WDG.coilManualToggle)
            var enteredManual = false
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 180_000_000)
                if let st = try? await refreshStatusNow(), st == .manual {
                    enteredManual = true
                    break
                }
            }
            guard enteredManual else {
                await restoreM()
                throw ModbusProtocolError.deviceNotReady("自动冲水脉冲未让机器进入手动运行，已恢复原 M 键参数")
            }
            let startT = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                let elapsed = Date().timeIntervalSince(startT)
                let st = (try? await refreshStatusNow()) ?? runStatus
                if st != .manual { break } // 机身定时自然结束或用户手动停止
                if elapsed >= tSec + 0.4 {
                    // 兜底停泵（只在实时确认为 .manual 时）
                    try? await stopBrewingInternal()
                    break
                }
            }
            if Task.isCancelled {
                if (try? await refreshStatusNow()) == .manual { try? await stopBrewingInternal() }
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
            await restoreM()
            log("自动冲水降温完成，机身 M 键原参数已恢复")
        } catch {
            await restoreM()
            throw error
        }
    }
}


