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
    @Published var runStatus: MachineRunStatus = .unknown
    @Published var telemetry = MachineTelemetry()
    @Published var config = MachineConfig()
    @Published var firmwareVersion: Int?
    @Published var lastPollAt: Date?

    @Published var integrationFlags = 0
    @Published var connectedScaleName: String?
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
    /// 最近一次 LITA 状态线圈原始字节（用于启动失败诊断回传）。
    private(set) var lastLITACoilDebug: String = "A:-- B:--"
    /// LITA 最近一次启动失败的精简诊断串（供报错文案附加，方便真机截图一次定位）。
    private(set) var lastLITAStartDiagnostics: String = ""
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
    }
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
        // 残压（热膨胀保压 / 传感器零漂）绝不等于正在萃取：只看运行状态线圈、切维度过渡或 App 托管激活
        if isFreeModeTransitioning || isHostCurveActive { return true }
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
                self.isScanning = self.ble.isScanning
                if state != .poweredOn { self.stopScan() }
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
                if let key = self.pendingScanMatchKey, !self.isConnected, !self.userInitiatedDisconnect {
                    let mac = UserDefaults.standard.string(forKey: "opendata.lastMachineMAC") ?? ""
                    let matchByMAC = !mac.isEmpty && WendougeeDiscovery.macSuffix(d.name) == mac
                    let matchByName = !key.isEmpty && d.name == key
                    if matchByMAC || matchByName {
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
                if !self.isReady { self.errorBanner = msg }
            }
        }
    }

    func log(_ message: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss.SSS"
        logs.insert("\(fmt.string(from: Date())) \(message)", at: 0)
        if logs.count > 300 { logs.removeLast(logs.count - 300) }
    }

    func exportDiagnostics() throws -> URL {
        let body = ([
            "OpenDATA diagnostic \(ISO8601DateFormatter().string(from: Date()))",
            "mock=\(isMockMode) connected=\(isConnected) ready=\(isReady) status=\(runStatus.rawValue)",
            "firmware=\(String(describing: firmwareVersion)) format=\(effectiveFormat.rawValue) weightSource=\(weightSource.rawValue)",
            "config=\(config)", "telemetry=\(telemetry)",
            "--- recent events ---"
        ] + Array(logs.reversed())).joined(separator: "\n")
        return try LocalStore.writeTemp(Data(body.utf8), filename: "OpenDATA-诊断-\(Int(Date().timeIntervalSince1970)).txt")
    }

    // MARK: - 连接与扫描

    func startScan(expanded: Bool = false) {
        userInitiatedDisconnect = false
        reconnectTask?.cancel()
        pendingScanMatchKey = nil
        if isMockMode {
            startMockSimulation()
            return
        }
        discovered.removeAll()
        ble.startScan()
        isScanning = true
        log("开始全量扫描温豆季咖啡机（识别 WDG_Data_ / Wendougee 广播名）")
    }

    func stopScan() {
        ble.stopScan()
        isScanning = false
    }

    func connect(peripheralID: UUID, keepTargetMatch: Bool = false) {
        resolveModelBeforeConnecting(peripheralID: peripheralID)
        userInitiatedDisconnect = false
        reconnectTask?.cancel()
        if !keepTargetMatch { pendingScanMatchKey = nil }
        initFailureAttempts = 0
        if isMockMode { setMockMode(false) }
        lastPeripheralID = peripheralID
        onLastPeripheral?(peripheralID)
        if let name = discovered.first(where: { $0.id == peripheralID })?.name {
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
        log("正在连接 \(peripheralID.uuidString.prefix(8))…")
        ble.connect(id: peripheralID)
    }

    func reconnectLast(savedIDString: String) {
        guard !isMockMode else { startMockSimulation(); return }
        userInitiatedDisconnect = false
        let savedName = UserDefaults.standard.string(forKey: "opendata.lastMachineName") ?? ""
        pendingScanMatchKey = savedName.isEmpty ? nil : savedName
        let candidate = lastPeripheralID?.uuidString ?? savedIDString
        if let id = UUID(uuidString: candidate), !savedIDString.isEmpty {
            connect(peripheralID: id, keepTargetMatch: true)
        } else {
            ble.startScan()
        }
    }

    func disconnect() {
        cancelLinkSelfRecovery()
        userInitiatedDisconnect = true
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
        litaFreeSessionLive = false
        litaIdleClearTicks = 0
        litaSessionIdleStopTicks = 0
        litaIdleFirstShotClockS = nil
        if !isMockMode { connectedDeviceName = "未连接咖啡机" }
    }

    private func scheduleReconnect(id: UUID) {
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            for attempt in 1...6 {
                let delaySec = min(2 + attempt * 2, 10)
                try? await Task.sleep(nanoseconds: UInt64(delaySec) * 1_000_000_000)
                guard let self, !Task.isCancelled, !self.userInitiatedDisconnect, !self.isConnected, !self.isMockMode else { return }
                self.log("自动重连第 \(attempt) 次")
                let savedName = UserDefaults.standard.string(forKey: "opendata.lastMachineName") ?? ""
                self.pendingScanMatchKey = savedName.isEmpty ? nil : savedName
                self.ble.connect(id: id)
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if self.isConnected && self.isReady { self.pendingScanMatchKey = nil; return }
                // UUID 直连未连上时，开启 6 秒广播扫描按名称/MAC 兜底找回
                if !self.isConnected, self.pendingScanMatchKey != nil {
                    self.ble.startScan()
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    self.ble.stopScan()
                }
                if self.isConnected && self.isReady { self.pendingScanMatchKey = nil; return }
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
                errorBanner = "蓝牙已连上但机器未回复 Modbus 数据：请彻底退出温豆季 E-Bar App（含后台卡片）后重连，若仍不行请开关一次机器电源。"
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
                           isBackgroundPoll: Bool = false) async throws -> Data {
        guard !isMockMode, isConnected else {
            if isMockMode { throw ModbusProtocolError.deviceNotReady("演示模式不走真实 Modbus") }
            throw ModbusProtocolError.deviceNotReady("机器未连接")
        }
        // 自由模式接管/切维度握手期间：非轮询类握手指令优先于后台轮询执行，且同优先级严格 FIFO 保持先后顺序不颠倒
        let effectivePriority = priorityFirst || (isFreeModeTransitioning && !isBackgroundPoll)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            let item = PendingCommand(id: UUID(), request: request, expectedFC: expectedFC,
                                      timeout: timeout, retriesLeft: allowRetry ? 2 : 0,
                                      label: label, continuation: cont, priorityFirst: effectivePriority)
            commandQueue.append(item)
            pumpQueue()
        }
    }

    private func pumpQueue() {
        guard activeCommand == nil else { return }
        guard isConnected, !isMockMode else {
            failAllCommands(ModbusProtocolError.deviceNotReady("连接不可用"))
            return
        }
        guard !commandQueue.isEmpty else { return }
        // 优先取队中第一条优先指令（同优先级保持 FIFO，绝不插到下标0颠倒寄存器写入顺序），不阻塞在当前正在收发的帧之后
        let pickIndex = commandQueue.firstIndex(where: { $0.priorityFirst }) ?? 0
        let next = commandQueue.remove(at: pickIndex)
        activeCommand = next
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
        if item.retriesLeft > 0 {
            item.retriesLeft -= 1
            activeCommand = item
            log("Modbus 超时重试（\(item.label)）")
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
                item.continuation.resume(returning: data)
            } catch {
                // Modbus 异常帧（0x8x）属于机器明确拒绝，必须作为失败抛出，绝不能当写入成功
                item.continuation.resume(throwing: error)
            }
        case .failure(let error): item.continuation.resume(throwing: error)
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
        for frame in frames {
            if let active = activeCommand,
               ModbusCodec.matchesResponse(frame, request: active.request, expectedFC: active.expectedFC) {
                completeActive(.success(frame))
            }
        }
    }

    private func readSingleRegister(_ address: Int, timeout: TimeInterval = 0.8) async throws -> Int {
        let req = try ModbusCodec.readHolding(address: address, count: 1)
        let resp = try await runModbus(req, expectedFC: 0x03, timeout: timeout, allowRetry: true, label: "读寄存器 \(address)")
        return try ModbusCodec.parseRegisters(resp, expectedCount: 1)[0]
    }

    private func writeSingle(_ address: Int, value: Int) async throws {
        let req = try ModbusCodec.writeRegister(address: address, value: value)
        _ = try await runModbus(req, expectedFC: 0x06, timeout: 0.8, allowRetry: true, label: "写寄存器 \(address)=\(value)")
    }

    /// GeeFlow 对 396 缺水开关、17/19 手动定压参数、0/1/2 清洁参数均使用 FC10 写 1 个字（而非 FC06）。
    private func writeSingleFC10(_ address: Int, value: Int) async throws {
        let req = try ModbusCodec.writeRegisters(address: address, values: [value])
        _ = try await runModbus(req, expectedFC: 0x10, timeout: 1.0, allowRetry: true, label: "FC10 写寄存器 \(address)=\(value)")
    }

    private func writeBlock(_ address: Int, values: [Int]) async throws {
        let req = try ModbusCodec.writeRegisters(address: address, values: values)
        _ = try await runModbus(req, expectedFC: 0x10, timeout: 0.85, allowRetry: true, label: "写寄存器块 \(address) (\(values.count)字)")
    }

    @discardableResult
    private func pulseCoil(_ coil: Int, overrideHoldMs: Int? = nil) async throws -> Bool {
        // 参考 GeeFlow ModbusSession.pulseCoil（DATA-S 实测）：ON 绝不重试，但即使按下超时/抛错也必须尝试 OFF 释放。
        // LITA 真机证据：官方 HCI 抓包 ON→OFF 约 50ms，exact-extract 真机 pressCoil 为 ON echo 后 0ms 立即 OFF；
        // Crema 在 LITA-BA 实测等 ACK 再延迟把脉冲拉到 ~130ms 会导致固件认不出短按。故 LITA 采用短点动（默认 0ms 保持），DATA-S 保持 100ms 不变。
        let holdMs = LITAControlPolicy.coilHoldMs(isLita: usesLITAStageProtocol, overrideMs: overrideHoldMs)
        let onReq = try ModbusCodec.writeCoil(address: coil, on: true)
        let offReq = try ModbusCodec.writeCoil(address: coil, on: false)
        func release() async throws {
            _ = try await runModbus(offReq, expectedFC: 0x05, timeout: 4.0, allowRetry: true, label: "释放线圈 \(coil) OFF")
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
            return t
        }
        let words = try ModbusCodec.parseRegisters(resp)
        telemetryWordCount = words.count
        let t = try ModbusCodec.parseTelemetry(resp, weightSource: weightSource)
        telemetry = t
        lastPollAt = Date()
        recordFlowEstimatorSample(t)
        return t
    }

    private var statusCoilReadMode: Int = 0
    private var lastLoggedStatusCoilMode: Int = -1

    @discardableResult
    func refreshStatusNow(isBackgroundPoll: Bool = false) async throws -> MachineRunStatus {
        let s = try await readRunStatusWithFallback(isBackgroundPoll: isBackgroundPoll)
        runStatus = s
        if usesLITAStageProtocol {
            // LITA：自由会话位由 157 沿触发、由机内计时或物理按键管理。为防止单拍线圈抖动吞滑杆，同时保证机身真停时及时停萃：
            // 结合 1405 机内计时器（0.1s 单位）判定：连续 2 拍 .idle 且 1405 计时器停走（差值 ≤0.05s）才认定机身已自停并清除；
            // 若计时器仍在走，说明泵还在抽（只是状态位抖动），刷新时钟基准保持会话不清。清洗/水流态也立即清除。
            if s == .freeVariable || s == .profile || s == .manual {
                litaSessionIdleStopTicks = 0
                litaIdleFirstShotClockS = nil
            } else if s == .cleaning || s == .waterFlow {
                litaFreeSessionLive = false
                litaSessionIdleStopTicks = 0
                litaIdleFirstShotClockS = nil
            } else if s == .idle && litaFreeSessionLive {
                if litaSessionIdleStopTicks == 0 { litaIdleFirstShotClockS = telemetry.elapsedSeconds }
                litaSessionIdleStopTicks += 1
                let baseClock = litaIdleFirstShotClockS ?? telemetry.elapsedSeconds
                if (telemetry.elapsedSeconds - baseClock) > 0.05 {
                    litaIdleFirstShotClockS = telemetry.elapsedSeconds
                    litaSessionIdleStopTicks = 1
                } else if litaSessionIdleStopTicks >= 2 {
                    litaFreeSessionLive = false
                    litaSessionIdleStopTicks = 0
                    litaIdleFirstShotClockS = nil
                }
            } else {
                litaSessionIdleStopTicks = 0
                litaIdleFirstShotClockS = nil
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
            // LITA 优先走官方验证过的两帧分段读 182+7 / 193+8（直接拿 coil 193 freeRunStatus，避开跨块读不含 193 位的固件差异），失败再回退 182+16 与 182+24
            var rawOrder = [2, statusCoilReadMode, 1, 0]
            var seen = Set<Int>()
            rawOrder = rawOrder.filter { seen.insert($0).inserted }
            order = rawOrder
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

    private func readStatusWithMode(_ mode: Int, isBackgroundPoll: Bool) async throws -> MachineRunStatus {
        switch mode {
        case 0:
            let req = try ModbusCodec.readCoils(address: WDG.statusCoilBase, count: WDG.statusCoilCount)
            let resp = try await runModbus(req, expectedFC: 0x01, timeout: 0.45, allowRetry: false, label: "状态线圈 182+24", isBackgroundPoll: isBackgroundPoll)
            if usesLITAStageProtocol, let cb = try? ModbusCodec.coilBytes(resp), cb.count >= 2 {
                lastLITACoilDebug = String(format: "A:%02X B:%02X", Int(cb[0]), Int(cb[1]))
            }
            return try ModbusCodec.parseRunStatus(resp)
        case 1:
            let req = try ModbusCodec.readCoils(address: WDG.statusCoilBase, count: 16)
            let resp = try await runModbus(req, expectedFC: 0x01, timeout: 0.45, allowRetry: false, label: "状态线圈 182+16", isBackgroundPoll: isBackgroundPoll)
            let b = try ModbusCodec.coilBytes(resp)
            guard b.count >= 2 else { throw ModbusProtocolError.invalidLength("182+16 线圈字节不足 \(b.count)") }
            if usesLITAStageProtocol { lastLITACoilDebug = String(format: "A:%02X B:%02X", Int(b[0]), Int(b[1])) }
            return ModbusCodec.parseRunStatusBytes(b0: Int(b[0]), b1: Int(b[1]))
        default:
            let reqA = try ModbusCodec.readCoils(address: 182, count: 7)
            let respA = try await runModbus(reqA, expectedFC: 0x01, timeout: 0.45, allowRetry: false, label: "状态线圈 182+7", isBackgroundPoll: isBackgroundPoll)
            let bytesA = try ModbusCodec.coilBytes(respA)
            let reqB = try ModbusCodec.readCoils(address: 193, count: 8)
            let respB = try await runModbus(reqB, expectedFC: 0x01, timeout: 0.45, allowRetry: false, label: "状态线圈 193+8", isBackgroundPoll: isBackgroundPoll)
            let bytesB = try ModbusCodec.coilBytes(respB)
            guard let b0 = bytesA.first, let c193 = bytesB.first else {
                throw ModbusProtocolError.invalidLength("官方分段线圈字节为空")
            }
            let b1 = (Int(c193) & 0x01) << 3
            if usesLITAStageProtocol { lastLITACoilDebug = String(format: "A:%02X B:%02X", Int(b0), Int(c193)) }
            return ModbusCodec.parseRunStatusBytes(b0: Int(b0), b1: b1)
        }
    }

    @discardableResult
    func refreshConfig(timeout: TimeInterval = 1.2) async throws -> MachineConfig {
        let req = try ModbusCodec.readHolding(address: WDG.configBase, count: WDG.configCount)
        let resp = try await runModbus(req, expectedFC: 0x03, timeout: timeout, allowRetry: true, label: "参数区 0")
        var water: Bool? = nil
        if let w = try? await readSingleRegister(WDG.waterAlarmRegister, timeout: 0.8) { water = (w == 1) }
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
                if self.pollCounter % 60 == 0, self.runStatus == .idle {
                    _ = try? await self.refreshConfig(timeout: 1.0)
                }
                // 对齐 GeeFlow：自由变压 70ms、普通萃取约 120ms、待机 200ms，兼顾曲线密度与指令优先
                let interval: Double
                switch self.runStatus {
                case .freeVariable: interval = 0.08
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
        let tol = max(0.8, toleranceC)
        let deadline = Date().addingTimeInterval(timeoutSec)
        var consecutiveFailures = 0
        while Date() < deadline {
            try Task.checkCancellation()
            do {
                let t = try await readTelemetryNow()
                consecutiveFailures = 0
                onProgress?(t.brewTempC)
                if t.brewTempC > 40, abs(t.brewTempC - Double(targetC)) <= tol {
                    return
                }
                // 若水温远高于目标（如从高水温曲线切到低水温曲线，超温 3°C 以上），同样需回落到目标容差带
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
        throw ModbusProtocolError.deviceNotReady("等待水温达标超时（目标 \(targetC)°C ±\(String(format: "%.1f", tol))°C，当前 \(String(format: "%.1f", telemetry.brewTempC))°C），已阻止开泵")
    }

    func setSteamTemperature(_ tempC: Int) async throws {
        guard (105...140).contains(tempC) else { throw ModbusProtocolError.invalidArgument("蒸汽温度范围 105–140°C") }
        if isMockMode { config.steamTempTarget = tempC; return }
        try await writeSingle(WDG.regSteamTemp, value: tempC)
        config.steamTempTarget = tempC
        log("写入蒸汽目标温度 \(tempC)°C")
    }

    func setBoiler(brewEnabled: Bool? = nil, steamEnabled: Bool? = nil) async throws {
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

    /// 电控热水出水（reg 1631，FC06 写 1/0）：国内 DATA-S / BA / BR 均关闭此入口
    func setHotWaterDispensing(_ on: Bool) async throws {
        guard capabilities.supportsHotWater else {
            throw ModbusProtocolError.invalidArgument("当前机型不支持电控热水出水")
        }
        if on { try ensureIdleForAction() }
        if isMockMode { log("演示：电控热水 \(on ? "开启" : "关闭")"); return }
        try await writeSingle(WDG.hotWaterRegister, value: on ? 1 : 0)
        log("电控热水 \(on ? "开启" : "关闭")（1631）")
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
        guard timeS >= 1, timeS <= 60, pressureBar >= 0.5, pressureBar <= 12 else {
            throw ModbusProtocolError.invalidArgument("手动萃取需 1–60s、0.5–12 bar")
        }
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
        if mode == .flow && !capabilities.supportsFlowControl {
            throw ModbusProtocolError.invalidArgument("\(machineModel.displayName) 为单泵机型，不支持变流手滑")
        }
        guard target >= 0 else { throw ModbusProtocolError.invalidArgument("自由曲线目标不能为负") }
        if mode == .pressure && target > 12 { throw ModbusProtocolError.invalidArgument("压力最大 12 bar") }
        if mode == .flow && target > 12 { throw ModbusProtocolError.invalidArgument("自由变流固件上限 12 ml/s") }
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
        if usesLITAStageProtocol && !litaFreeSessionLive { return }
        if mode == .flow && !capabilities.supportsFlowControl {
            return
        }
        let clamped = FreehandLiveLogic.clampTarget(mode: mode, value: target, maxPressureBar: userMaxPressureBar, maxFlowMlS: FreehandLiveLogic.hardMaxFlowMlS)
        if mode == .pressure {
            if abs(freeTargetPressure - clamped) > 0.0001 { freeTargetPressure = clamped }
        } else {
            if abs(freeTargetFlow - clamped) > 0.0001 { freeTargetFlow = clamped }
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
        guard !liveFreeWorkerRunning, !isFreeModeTransitioning, !isMockMode,
              isConnected, runStatus == .freeVariable || litaFreeSessionLive else { return }
        liveFreeWorkerRunning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.liveFreeWorkerRunning = false }
            while let next = self.pendingLiveFreeTarget {
                self.pendingLiveFreeTarget = nil
                let sessionStillFree = self.runStatus == .freeVariable || self.litaFreeSessionLive
                if self.isFreeModeTransitioning || !sessionStillFree || !self.isConnected { break }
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
        if mode == .pressure { freeTargetPressure = clamped } else { freeTargetFlow = clamped }
        // 提前同步目标模式与快照：手滑会话（含待机直启）在整个握手/切维度过渡期 UI 状态锁定，不跳回 idle 或旧模式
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
        preFreeTransitionStatus = (runStatus == .idle) ? .freeVariable : runStatus
        isFreeModeTransitioning = true
        pendingLiveFreeTarget = nil
        defer {
            if freeTransitionToken == token {
                isFreeModeTransitioning = false
                preFreeTransitionStatus = .idle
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
        if current != .idle {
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
        if freeLimitEnabled && !usesLITAStageProtocol {
            kickManualLimitWorker()
        } else if pendingLiveFreeTarget != nil {
            kickLiveFreeWorker()
        }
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
            let msg = "内部回滚停泵未确认：\(error.localizedDescription)，已升级全局安全停泵"
            log(msg)
            if let cb = onDualLimitSafetyStop { cb(msg) }
        }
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
        // 全局停泵互斥：切维度途中点停止、握手兜底补停并发调用时共用同一个停泵任务，绝不双发 toggle 脉冲
        if let running = activeStopTask {
            return try await running.value
        }
        let t = Task { @MainActor in
            try await self.stopBrewingInternal()
        }
        activeStopTask = t
        defer {
            activeStopTask = nil
            clearHostCurvePublishedState()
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

    /// LITA 实时状态感知精确停泵：
    /// 1) 先发脉冲前必须实时读到非 unknown 状态（状态读不出绝不盲发 toggle，防把停着的机器误开）；
    /// 2) 按运行状态 + 本端记录的启动通道选择主停止线圈（150 曲线 / 154 M档手动 / 157 自由手滑，自由手滑先写 1419=[0,0] 归零目标）；
    /// 3) 未停时只有在实时确认仍处于运行状态的前提下才补一次对症线圈（兼容 154/157 在部分 LITA 固件上状态位报 profile 的情况）。
    private func stopLITAWithCoil150() async throws {
        var s: MachineRunStatus = .unknown
        for _ in 0..<2 {
            if let st = try? await refreshStatusNow() { s = st; break }
        }
        guard s != .unknown else {
            log("LITA 停止请求：连续读取机身实时状态失败，为防误启动泵未发送 toggle 脉冲")
            throw ModbusProtocolError.deviceNotReady("无法确认机身当前状态（蓝牙无响应），为防止误开泵未发送停止信号；请立即按咖啡机机身停止键！")
        }
        switch s {
        case .profile, .freeVariable, .manual:
            var stopped = try await stopLITARunningPass(initialStatus: s)
            if !stopped {
                try? await Task.sleep(nanoseconds: 200_000_000)
                stopped = try await stopLITARunningPass(initialStatus: nil)
            }
            if try await litaIsBrewRunningSafe() {
                throw ModbusProtocolError.deviceNotReady("LITA 停止脉冲已发送但机身仍在运行，请立即按机身停止键！")
            }
            litaFreeSessionLive = false
            litaSessionIdleStopTicks = 0
            litaIdleFirstShotClockS = nil
            litaLastPumpChannel = 150
            log("LITA 停泵已确认（按实时状态/启动通道选停止线圈，机身已退出运行态）")
            await restoreLITAReg15AfterSessionIfNeeded()
        case .cleaning:
            try await pulseCoil(WDG.coilCleaningToggle)
            _ = try? await refreshStatusNow()
            litaFreeSessionLive = false
            litaSessionIdleStopTicks = 0
            litaIdleFirstShotClockS = nil
            log("已发送 LITA 清洁停止脉冲（155）")
        case .idle:
            if litaFreeSessionLive {
                // App 确认当前有它启动的 LITA 自由手滑会话仍在管理中，但线圈状态位报 .idle（部分固件 coil 193 稀疏）：
                // 先写 1419=[0,0] 卸掉目标压力/流量（非开关量，安全），再发一次短脉冲 157 关闭会话，
                // 并以「机内计时器 1405 在脉冲后是否真正停走」确认停止（已停走绝不补发第二次防重新开泵）。
                try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
                liveFreeLastSentValues = [0, 0]
                for pass in 0..<2 {
                    try? await pulseCoil(WDG.coilFreeVarToggle, overrideHoldMs: LITAControlPolicy.litaFirstPulseHoldMs)
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if !(await litaShotClockStillRunning()) {
                        litaFreeSessionLive = false
                        litaSessionIdleStopTicks = 0
                        litaIdleFirstShotClockS = nil
                        litaLastPumpChannel = 150
                        log("LITA 自由会话已通过 157 短脉冲关闭（1405 计时器停走确认，第 \(pass + 1) 次）")
                        return
                    }
                    log("LITA 自由会话停止脉冲后 1405 仍在走时，在 1419=0 保护下再确认一次（第 \(pass + 1) 次未停）")
                }
                if await litaShotClockStillRunning() {
                    throw ModbusProtocolError.deviceNotReady("LITA 自由手滑会话停止后机身计时仍在走时，请立即按咖啡机机身停止键！")
                }
            }
            litaFreeSessionLive = false
            litaSessionIdleStopTicks = 0
            litaIdleFirstShotClockS = nil
            log("LITA 停止请求到达时已是待机且机内计时未走，未发送脉冲（防误开泵）")
            await restoreLITAReg15AfterSessionIfNeeded()
        default:
            log("LITA 停止请求：机身处于「\(s.label)」，未盲目发送 toggle 脉冲")
            throw ModbusProtocolError.deviceNotReady("机身当前处于「\(s.label)」状态，请按咖啡机机身上的出水/停止按键停止水流")
        }
    }

    /// 执行一轮「选主停止线圈 → 脉冲 → 等 250ms → 实时状态复查」，只有仍确认在运行才再发一次；若读状态失败立即抛错不盲发。
    private func stopLITARunningPass(initialStatus: MachineRunStatus?) async throws -> Bool {
        let st: MachineRunStatus
        if let initialStatus {
            st = initialStatus
        } else {
            st = try await refreshStatusNow()
            guard st != .unknown else {
                throw ModbusProtocolError.deviceNotReady("停泵过程中机身状态读取失败，已停止盲发脉冲；请立即按机身停止键！")
            }
        }
        if st != .profile && st != .manual && st != .freeVariable {
            return true
        }
        let coil = LITAStopSelector.primaryStopCoil(status: st, lastChannel: litaLastPumpChannel, freeLive: litaFreeSessionLive)
        if coil == WDG.coilFreeVarToggle {
            try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
            liveFreeLastSentValues = [0, 0]
        }
        if coil == WDG.coilManualToggle {
            try await pulseCoil(coil, overrideHoldMs: LITAControlPolicy.litaRetryPulseHoldMs)
        } else {
            try await pulseCoil(coil)
        }
        try? await Task.sleep(nanoseconds: 260_000_000)
        let after = try await refreshStatusNow()
        if after == .idle || after == .cleaning || after == .waterFlow {
            return true
        }
        // 仅在确认仍在萃取运行态时补一次（若报 profile 且首发不是 150，用 150 对曲线状态收尾；否则按当前状态再选）
        let follow = LITAStopSelector.followUpStopCoil(firstCoil: coil, afterStatus: after)
        if follow != coil || after == .profile {
            if follow == WDG.coilFreeVarToggle {
                try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
            }
            if follow == WDG.coilManualToggle {
                try await pulseCoil(follow, overrideHoldMs: LITAControlPolicy.litaRetryPulseHoldMs)
            } else {
                try await pulseCoil(follow)
            }
            try? await Task.sleep(nanoseconds: 260_000_000)
            let finalS = try await refreshStatusNow()
            return finalS == .idle || finalS == .cleaning || finalS == .waterFlow
        }
        return false
    }

    /// 连续两次读取机内萃取计时器 1405（间隔 0.65s）：只有 1405 仍在递增才说明机器内部仍有活动会话在计时。
    private func litaShotClockStillRunning() async -> Bool {
        guard let a = try? await readTelemetryNow() else { return false }
        try? await Task.sleep(nanoseconds: 650_000_000)
        guard let b = try? await readTelemetryNow() else { return false }
        // 清洁/热水等非萃取线圈位若在亮，1405 走动不算自由萃取；此处只判计时器本身是否推进
        return b.elapsedSeconds > a.elapsedSeconds + 0.05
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
        // 自由会话目标先尝试清零（只写 1419 不是 toggle，不会启动待机泵）
        try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
        var st: MachineRunStatus = .unknown
        for _ in 0..<2 {
            if let s = try? await refreshStatusNow(), s != .unknown { st = s; break }
        }
        if st == .profile || st == .manual || st == .freeVariable {
            log("LITA 回滚：确认机身仍在 \(st.label)，发送对症停止线圈")
            try? await stopLITARunningPass(initialStatus: st)
            if (try? await litaIsBrewRunningSafe()) == true {
                log("LITA 回滚停泵未确认，触发全局安全停泵升级")
                if let cb = onDualLimitSafetyStop { cb("LITA 手滑/手动回滚停泵未确认，请立即按机身停止键") }
            }
        } else if st == .unknown {
            log("LITA 回滚警告：机身状态读取失败，未发送任何 toggle 脉冲；若正在出水请立即按机身停止键")
        } else if shotClockAdvanced {
            // 状态位读成待机但启动期间机内计时器 1405 已确认走动（自由会话线圈位缺失的固件）：补发一次 157 短脉冲退出自由模式
            log("LITA 回滚：状态位报待机但 1405 计时器已走时，补发一次 157 短脉冲退出自由会话")
            try? await pulseCoil(WDG.coilFreeVarToggle, overrideHoldMs: LITAControlPolicy.litaFirstPulseHoldMs)
            try? await Task.sleep(nanoseconds: 250_000_000)
        } else {
            log("LITA 回滚确认：机身处于待机（\(st.label)），未发送任何启停脉冲")
        }
        // 恢复 LITA 常规曲线模式字（避免临时 reg 15 / reg 87 状态残留）
        try? await writeSingle(WDG.profileModeRegister, value: lastLITAModeWord)
    }

    /// LITA 自由手滑握手自测（v0.10.4 对齐 exact-extract 真机序列与脉冲宽度）：
    /// 序列：FC06 reg87=2 → FC06 reg15=4 → FC06 reg1459(0压/1流) → 短脉冲 coil 157（首次 ON echo 后立即 OFF）→ 写 1419 目标。
    /// 握手宽限期内即置 litaFreeSessionLive = true（允许用户即时推滑杆写入 1419），用「官方分块状态位 或 1405 计时器走时 或 压力/水量」判活；
    /// 首轮未确认且严格核实机身仍完全待机无报警时，再用官方 ~40–50ms 脉冲宽度受控补试一次；两轮均失败才安全回滚、恢复原 reg15 并附诊断信息抛出。
    private func startLITAFreeVariableWithHandshake(mode: StagePriority, target: Double, expectedStopGen: Int?) async throws {
        if mode == .flow && !capabilities.supportsFlowControl {
            throw ModbusProtocolError.invalidArgument("\(machineModel.displayName) 为单泵机型，不支持变流手滑")
        }
        cancelLITAManualTimerSupervision()
        let origReg15 = min(4, max(0, (try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.6)) ?? 0))
        litaReg15BeforeFreeSession = (origReg15 >= 0 && origReg15 < 4) ? origReg15 : 0
        lastLITAModeWord = LITAControlPolicy.stageRealMode(isWeight: false, isLita: true)
        var didRollback = false
        var sawClockAdvance = false
        func performRollback(_ reason: String) async {
            guard !didRollback else { return }
            didRollback = true
            await rollbackLITAUnconfirmedStart(reason: reason, shotClockAdvanced: sawClockAdvance)
            try? await writeSingle(WDG.regFreeVarPrepare, value: origReg15)
            try? await writeSingle(WDG.profileModeRegister, value: lastLITAModeWord)
            litaFreeSessionLive = false
            litaSessionIdleStopTicks = 0
            litaIdleFirstShotClockS = nil
            litaReg15BeforeFreeSession = nil
        }

        let baseTelemetry = try? await readTelemetryNow()
        if let err = baseTelemetry?.errorCode, err != 0 {
            throw ModbusProtocolError.deviceNotReady("LITA 机身当前报警码 \(err)（如缺水/传感告警），固件在报警未清除时按启动键只清故障不出水；请先在机身上排除并清除报警后再启动。")
        }
        let baseElapsed = baseTelemetry?.elapsedSeconds
        let baseVolume = baseTelemetry?.volumeMl
        let maxP = userMaxPressureProvider?() ?? 12.0
        let initClamped = FreehandLiveLogic.clampTarget(mode: mode, value: target, maxPressureBar: maxP)
        let initVals = FreehandLiveLogic.registerValues(mode: mode, target: initClamped)
        let bStr = baseElapsed.map { String(format: "%.1f", $0) } ?? "nil"

        log("LITA 手滑握手开始（原 reg15=\(origReg15)，模式 \(mode.label)，初始目标 \(target)，基线1405=\(bStr)）")

        let holds = [LITAControlPolicy.litaFirstPulseHoldMs, LITAControlPolicy.litaRetryPulseHoldMs]
        var lastElapsedSeen: Double? = baseElapsed

        for attempt in 0..<holds.count {
            do {
                if attempt > 0 {
                    let checkS = (try? await refreshStatusNow()) ?? .unknown
                    let checkT = try? await readTelemetryNow()
                    lastElapsedSeen = checkT?.elapsedSeconds ?? lastElapsedSeen
                    guard LITAControlPolicy.litaMachineConfirmedStillIdle(
                        status: checkS,
                        elapsedNow: checkT?.elapsedSeconds,
                        baseElapsed: baseElapsed,
                        pressureBar: checkT?.pressureBar,
                        volumeMl: checkT?.volumeMl,
                        baseVolumeMl: baseVolume,
                        errorCode: checkT?.errorCode
                    ) else {
                        log("LITA 手滑第 2 次补试跳过：机身状态非完全空闲（\(checkS.label)），直接转安全回滚")
                        break
                    }
                    log("LITA 手滑第 1 次短脉冲未确认且已核实机身完全待机，改用约 40–50ms 点动脉冲宽度受控补试第 2 次")
                }

                try await writeSingle(WDG.profileModeRegister, value: lastLITAModeWord)
                try await writeSingle(WDG.regFreeVarPrepare, value: WDG.freeVarPrepareValue)
                try await writeSingle(WDG.regFreeVarMode, value: mode == .pressure ? 0 : 1)
                try await pulseCoil(WDG.coilFreeVarToggle, overrideHoldMs: holds[attempt])

                // 进入启动宽限期（参考 exact-extract freeRunStartGrace）：握手未完成也开放 1419 实时目标下发
                litaFreeSessionLive = true
                litaSessionIdleStopTicks = 0
                litaIdleFirstShotClockS = nil
                freeSessionMode = mode

                try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
                try? await writeBlock(WDG.regFreeVarTargetBase, values: initVals)
                liveFreeLastSentValues = initVals
                var lastWrittenLiveVals = initVals

                for i in 0..<14 {
                    if Task.isCancelled || (expectedStopGen != nil && expectedStopGen != stopGeneration) {
                        await performRollback("手滑启动被用户取消")
                        throw ModbusProtocolError.cancelled("已请求停止，取消 LITA 自由手滑启动")
                    }
                    if i > 0 { try? await Task.sleep(nanoseconds: 190_000_000) }

                    let curMode = freeSessionMode
                    let curTarget = curMode == .flow ? freeTargetFlow : freeTargetPressure
                    let curVals = FreehandLiveLogic.registerValues(mode: curMode, target: curTarget)
                    if curVals != lastWrittenLiveVals {
                        try? await writeBlock(WDG.regFreeVarTargetBase, values: curVals)
                        lastWrittenLiveVals = curVals
                        liveFreeLastSentValues = curVals
                    }

                    let st = (try? await refreshStatusNow()) ?? .unknown
                    let t = try? await readTelemetryNow()
                    if let te = t?.elapsedSeconds { lastElapsedSeen = te }
                    if let tel = t, LITAControlPolicy.shotClockAdvanced(elapsedNow: tel.elapsedSeconds, baseElapsed: baseElapsed) {
                        sawClockAdvance = true
                    }

                    let confirmed = LITAControlPolicy.litaFreeRunConfirmed(
                        status: st,
                        elapsedNow: t?.elapsedSeconds,
                        baseElapsed: baseElapsed,
                        pressureBar: t?.pressureBar,
                        volumeMl: t?.volumeMl,
                        baseVolumeMl: baseVolume
                    )
                    if confirmed {
                        litaFreeSessionLive = true
                        litaSessionIdleStopTicks = 0
                        litaIdleFirstShotClockS = nil
                        litaLastPumpChannel = WDG.coilFreeVarToggle
                        freeSessionMode = mode
                        lastLITAStartDiagnostics = ""
                        liveFreeLastSentValues = nil
                        let pStr = String(format: "%.2f", t?.pressureBar ?? 0)
                        let elStr = t.map { String(format: "%.1f", $0.elapsedSeconds) } ?? "nil"
                        log("LITA 手滑握手成功（第 \(attempt + 1) 轮第 \(i + 1) 拍，状态 \(st.label)，1405=\(elStr)s，压力 \(pStr) bar）")
                        let finalMode = freeSessionMode
                        let finalTarget = finalMode == .flow ? freeTargetFlow : freeTargetPressure
                        let finalVals = FreehandLiveLogic.registerValues(mode: finalMode, target: finalTarget)
                        if finalVals != [0, 0] { try? await writeBlock(WDG.regFreeVarTargetBase, values: finalVals) }
                        return
                    }
                }
            } catch {
                await performRollback("自由手滑启动异常")
                throw error
            }
        }

        await performRollback("自由手滑 157/1419 两轮启动均未确认")
        lastLITAStartDiagnostics = await litaDiagnosticSnapshot(baseElapsed: baseElapsed, lastElapsed: lastElapsedSeen)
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
        return "固件\(fw) reg15=\(r15) 模式1465=\(m1465) 报警\(err) 线圈[\(lastLITACoilDebug)] 1405钟\(bS)→\(lS) 1419=[\(v1419),\(v1420)]"
    }

    private func stopBrewingInternal() async throws {
        if isMockMode {
            if mockBrewStart != nil { finishMockBrew() }
            else if runStatus == .cleaning { runStatus = .idle }
            else { runStatus = .idle; mockPressure = 0 }
            log("演示：执行停止萃取")
            return
        }
        if usesLITAStageProtocol {
            try await stopLITAWithCoil150()
            return
        }
        // 关键安全点：停止开关全部是 toggle 线圈。绝不能在状态读取失败时凭旧缓存发脉冲（会把已停的泵启动）。
        var s: MachineRunStatus = .unknown
        for _ in 0..<2 {
            if let st = try? await refreshStatusNow() { s = st; break }
        }
        guard s != .unknown else {
            log("停止请求：连续 2 次读取机身实时状态失败，为防误启动泵未发送 toggle 脉冲，请按机身停止键")
            throw ModbusProtocolError.deviceNotReady("无法确认机身当前状态（蓝牙无响应），为防止误开泵未发送停止信号；请立即按咖啡机机身停止键！")
        }

        switch s {
        case .profile:
            try await pulseCoil(WDG.coilProfileToggle)
            if try await isStillInMode(.profile) {
                // 仅当实时状态确认为仍在 profile 才补发一次
                try await pulseCoil(WDG.coilProfileToggle)
                if try await isStillInMode(.profile) {
                    throw ModbusProtocolError.deviceNotReady("曲线停止脉冲已发送但机身仍在萃取状态，请立即按机身停止键！")
                }
            }
            log("曲线萃取停止已确认（机身已退出 profile）")

        case .manual:
            try await pulseCoil(WDG.coilManualToggle)
            if try await isStillInMode(.manual) {
                try await pulseCoil(WDG.coilManualToggle)
                if try await isStillInMode(.manual) {
                    throw ModbusProtocolError.deviceNotReady("手动萃取停止脉冲已发送但机身仍在运行，请立即按机身停止键！")
                }
            }
            log("手动萃取停止已确认（机身已退出 manual）")

        case .freeVariable:
            // 对齐 GeeFlow：写零后不做多余中间状态读取，直接点动 157 退出；最后统一刷新确认退出结果。
            for attempt in 0..<2 {
                do {
                    try await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
                    break
                } catch {
                    log("自由模式归零写入失败（第 \(attempt + 1) 次）：\(error.localizedDescription)")
                }
            }
            liveFreeLastSentValues = [0, 0]
            do {
                try await pulseCoil(WDG.coilFreeVarToggle)
            } catch {
                log("自由模式退出脉冲报错：\(error.localizedDescription)，立即回读确认机身真实状态")
            }
            if try await isStillInMode(.freeVariable) {
                try? await writeBlock(WDG.regFreeVarTargetBase, values: [0, 0])
                try? await pulseCoil(WDG.coilFreeVarToggle)
                if try await isStillInMode(.freeVariable) {
                    throw ModbusProtocolError.deviceNotReady("自由手滑仍留在运行模式（目标已归零不抽水泵，但模式未退出）；请再点一次停止或按机身键退出，否则无法开启新萃取")
                }
            }
            log("自由手滑停止并退出自由模式已确认")

        case .cleaning:
            try await pulseCoil(WDG.coilCleaningToggle)
            _ = try? await refreshStatusNow()
            log("已发送停止清洁脉冲（155）")

        case .idle:
            log("停止请求到达时机器已是待机，未发送线圈脉冲（防误触开关）")

        default:
            // .waterFlow 等未确认安全停止线圈的状态：绝不静默假装已停，明确抛错引导用户按机身键
            log("停止请求：机身处于「\(s.label)」，App 未盲目发送 toggle 脉冲")
            throw ModbusProtocolError.deviceNotReady("机身当前处于「\(s.label)」状态，请按咖啡机机身上的出水/停止按键停止水流")
        }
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
                let action = timer.tick(
                    status: st,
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

    /// 自由手滑结束后，在确认机身已回待机且当前 reg 15 仍为自由模式 4 时，恢复进入前的模式值（非开关量写，绝不触碰运行态模式）。
    private func restoreLITAReg15AfterSessionIfNeeded() async {
        guard usesLITAStageProtocol, !isMockMode, let restoreVal = litaReg15BeforeFreeSession else { return }
        litaReg15BeforeFreeSession = nil
        let st = (try? await refreshStatusNow()) ?? .unknown
        guard st == .idle else { return }
        guard let cur = try? await readSingleRegister(WDG.regFreeVarPrepare, timeout: 0.6),
              cur == WDG.freeVarPrepareValue, restoreVal != WDG.freeVarPrepareValue else { return }
        do {
            try await writeSingle(WDG.regFreeVarPrepare, value: restoreVal)
            log("LITA 会话结束后已将模式寄存器 reg 15 从自由模式 4 恢复为 \(restoreVal)")
        } catch {
            log("LITA 恢复 reg 15 未成功（不影响当前待机）：\(error.localizedDescription)")
        }
    }

    // MARK: - 曲线下发、回读、绑定与启动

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
                                                 isLita: usesLITAStageProtocol)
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

        for w in plan.writes {
            let req = try w.frameData()
            _ = try await runModbus(req, expectedFC: w.usesSingleFunction ? 0x06 : 0x10,
                                    timeout: 0.8, allowRetry: true, label: "写曲线 @\(w.address)")
        }
        lastUploadedProfileID = profile.id
        uploadedWorkingProfile = profile

        if usesLITAStageProtocol {
            // LITA：写帧 FC06/FC10 echo 已在上方严格确认；FC03 回读仅作诊断参考，不因固件规范化某些表头/段字而拦截 coil 150 启动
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
        let t0 = try? await readTelemetryNow()
        if let err = t0?.errorCode, err != 0 {
            throw ModbusProtocolError.deviceNotReady("LITA 机身当前报警码 \(err)（如缺水/传感告警），报警未清除时按启动键只清故障不出水；请先在机身上排除并清除报警后再试配方。")
        }
        let baseElapsed = t0?.elapsedSeconds
        let baseVolume = t0?.volumeMl
        let holds = [LITAControlPolicy.litaFirstPulseHoldMs, LITAControlPolicy.litaRetryPulseHoldMs]
        var lastElapsedSeen: Double? = baseElapsed

        for attempt in 0..<holds.count {
            if attempt > 0 {
                let checkS = (try? await refreshStatusNow()) ?? .unknown
                let checkT = try? await readTelemetryNow()
                lastElapsedSeen = checkT?.elapsedSeconds ?? lastElapsedSeen
                guard LITAControlPolicy.litaMachineConfirmedStillIdle(
                    status: checkS,
                    elapsedNow: checkT?.elapsedSeconds,
                    baseElapsed: baseElapsed,
                    pressureBar: checkT?.pressureBar,
                    volumeMl: checkT?.volumeMl,
                    baseVolumeMl: baseVolume,
                    errorCode: checkT?.errorCode
                ) else {
                    log("LITA 曲线第 2 次 150 补试跳过：机身并非完全空闲（\(checkS.label)）")
                    break
                }
                log("LITA 曲线第 1 次 150 短脉冲未确认且机身完全待机，改用约 40–50ms 点动脉冲宽度受控补试第 2 次")
            }

            try await writeSingle(WDG.profileModeRegister, value: lastLITAModeWord)
            try await Task.sleep(nanoseconds: 50_000_000)
            try await pulseCoil(WDG.coilProfileToggle, overrideHoldMs: holds[attempt])

            for i in 0..<20 {
                if i > 0 { try? await Task.sleep(nanoseconds: 170_000_000) }
                let st = (try? await refreshStatusNow()) ?? .unknown
                let t = try? await readTelemetryNow()
                if let te = t?.elapsedSeconds { lastElapsedSeen = te }
                if LITAControlPolicy.litaProfileRunConfirmed(
                    status: st,
                    elapsedNow: t?.elapsedSeconds,
                    baseElapsed: baseElapsed,
                    pressureBar: t?.pressureBar,
                    volumeMl: t?.volumeMl,
                    baseVolumeMl: baseVolume
                ) {
                    litaLastPumpChannel = WDG.coilProfileToggle
                    log("LITA 配方曲线启动已确认（第 \(attempt + 1) 轮第 \(i + 1) 拍，状态 \(st.label)，压力 \(String(format: "%.2f", t?.pressureBar ?? 0)) bar）")
                    return true
                }
            }
        }

        lastLITAStartDiagnostics = await litaDiagnosticSnapshot(baseElapsed: baseElapsed, lastElapsed: lastElapsedSeen)
        return false
    }

    func startProfileBrew(_ profile: BrewProfile) async throws {
        cancelLITAManualTimerSupervision()
        if !isMockMode, !config.brewBoilerEnabled {
            throw ModbusProtocolError.deviceNotReady("冲泡锅炉未开启，已阻止开泵冷萃；请先开启冲泡锅炉并等待水温达标")
        }
        if profile.requiresStageWeightStepper {
            let hasPureWeightStage = profile.stages.contains { $0.duration <= 0 }
            guard supportsLiveFreeSession else {
                let why = hasPureWeightStage ? "含「时间上限设为 0（纯液重模式）」的分段，必须依赖电子秤由 App 实时按液重跳段" : "设置了本段液重跳段目标，需要 App 实时推进自由会话（1419 托管外环）"
                throw ModbusProtocolError.deviceNotReady("「\(profile.name)」\(why)；\(machineModel.displayName) 当前未开放该托管外环（支持机型：DATA-S）。请把该段时间上限改回大于 0 秒并清掉液重目标改用纯计时，或连接 DATA-S 运行。")
            }
            guard Set(profile.stages.map { $0.priority }).count == 1 else {
                throw ModbusProtocolError.invalidArgument("「\(profile.name)」含液重跳段或纯液重分段，但各段压力/流量主控方向混排。请在曲线编辑器点「全流量主控」或「全压力主控」统一后再启动。")
            }
        }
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
        if usesLITAStageProtocol, profile.finishKind == .weight {
            let eqMl = Int(LITAControlPolicy.equivalentVolumeMl(forWeightG: profile.finishValue).rounded())
            log("LITA 液重目标 \(Int(profile.finishValue))g：机身按安全水量上限 \(eqMl)mL 硬件停机兜底；如已连电子秤，App 会在约 \(Int(profile.finishValue))g 按秤提前停泵")
        }
        _ = try await uploadProfile(profile, isBinding: false)
        let confirmed = try await triggerUploadedProfileStart()
        if !confirmed {
            if usesLITAStageProtocol, !lastLITAStartDiagnostics.isEmpty {
                throw ModbusProtocolError.deviceNotReady("LITA 配方已下发但 150 启动未确认［\(lastLITAStartDiagnostics)］。请确认冲煮头未切在手动拨环档且机身无报警，或截图此提示发我定位。")
            }
            throw ModbusProtocolError.deviceNotReady("启动脉冲已发送但在确认窗口内未读到萃取状态；为防止误触开关未重复点动，请确认机身状态（若正在出水请立即按停止）")
        }
    }

    func bindProfileToShortcut(_ profile: BrewProfile, syncBrewTemp: Bool = true) async throws {
        _ = try await uploadProfile(profile, isBinding: true)
        if syncBrewTemp && !isMockMode {
            // 机身拨杆运行绑定曲线时使用机身冲泡目标温度（寄存器 9），同步曲线设定水温以解决官方不能按曲线定温的痛点
            if (70...110).contains(profile.brewTempC) {
                try? await writeSingle(WDG.regBrewTemp, value: profile.brewTempC)
                config.brewTempTarget = profile.brewTempC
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

    // MARK: - 机身附件（FF55）

    private func handleControlData(_ data: Data) {
        let frames = controlStream.push(data)
        for f in frames {
            guard let event = FF55Codec.parseEvent(f) else { continue }
            switch event {
            case .integrationFlags(let flags):
                integrationFlags = flags
            case .scanStatus:
                break
            case .scaleFound(let name), .scaleHistory(let name):
                // 严格秤白名单（已排除 BOOKOO MT80 等磨豆机），不再用「非磨豆机即秤」宽松条件
                if FF55Codec.isScaleName(name) {
                    if !foundScaleNames.contains(name) { foundScaleNames.append(name) }
                }
            case .scaleConnected(let name):
                if !isGrinderOnly(name) {
                    connectedScaleName = name
                    if !foundScaleNames.contains(name) { foundScaleNames.append(name) }
                }
            case .scaleDisconnected(let name):
                if connectedScaleName == name || connectedScaleName == nil { connectedScaleName = nil }
            case .scaleStatus(let name):
                connectedScaleName = name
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
        ble.writeControl(data)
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
        if integrationFlags & 0x04 != 0 || integrationFlags & 0x01 != 0 {
            try? await sendControlFrame(FF55Codec.scaleScan)
        }
        try? await sendControlFrame(FF55Codec.scaleStatusRequest)
        log("已查询机身附件集成标志与秤在线状态")
    }

    func scanMachineScales() async throws {
        if integrationFlags & 0x04 == 0 {
            try await setScaleBridgeEnabled(true)
            try await Task.sleep(nanoseconds: 600_000_000)
        }
        try await sendControlFrame(FF55Codec.scaleScan)
        try await sendControlFrame(FF55Codec.scaleStatusRequest)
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

    func disconnectMachineScale() async throws {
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

    /// 限幅外环/托管循环统一下发 1419 目标（演示模式直接驱动模拟目标，真机走 priorityFirst 实时帧）
    private func writeBoundedFreeTarget(mode: StagePriority, target: Double, label: String) async throws -> [Int] {
        let vals = FreehandLiveLogic.registerValues(mode: mode, target: target)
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
        _ = try await runModbus(req, expectedFC: 0x10, timeout: 0.32, allowRetry: false, label: label, priorityFirst: true)
        liveFreeLastSentValues = vals
        return vals
    }

    // MARK: 手滑限幅（压力优先时限流量、流量优先时限压力）

    func kickManualLimitWorker() {
        guard freeLimitEnabled, activeHostProfile == nil, runStatus == .freeVariable, !isFreeModeTransitioning else { return }
        pendingLiveFreeTarget = nil
        if let t = manualLimitTask, !t.isCancelled { return }
        manualLimitLastSentVals = nil
        manualLimitConsecutiveFails = 0
        let userMaxP = userMaxPressureProvider?() ?? 12.0
        let initialCap = freeSessionMode == .pressure ? telemetry.pressureBar : max(telemetry.pressureBar > 0 ? telemetry.pressureBar : 0.5, 0.5)
        manualLimitController = DualLimitController(mode: freeSessionMode, maxPressureBar: userMaxP, maxFlowMlS: ProfileCompiler.defaultMaxFlowMlS)
        manualLimitController.reset(initialCap: manualLimitController.mode == .pressure ? initialCap : max(1.0, freeTargetFlow * 0.4))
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
                if !self.isMockMode, (!self.isConnected || self.telemetryAgeSeconds > 2.0) {
                    self.freeLimitEnabled = false
                    self.isManualLimitRunning = false
                    self.requestLimitSafetyStop("手滑限幅运行中遥测超过 2 秒未更新，已触发自动停泵保护")
                    return
                }

                let mode = self.freeSessionMode
                let userTarget = mode == .pressure ? self.freeTargetPressure : self.freeTargetFlow
                // 定压限流上限为流量上限(ml/s)；定流限压上限为压力上限(bar)
                let appliedLimit = mode == .pressure ? min(ProfileCompiler.defaultMaxFlowMlS, max(0.3, self.freeFlowLimitMlS)) : min(userMaxP, max(2.0, self.freePressureLimitBar))
                let cmd = self.manualLimitController.tick(mainTarget: userTarget, limitTarget: appliedLimit,
                                                          measuredPressureBar: self.telemetry.pressureBar,
                                                          measuredFlowMlS: self.estimatedFlowMlS,
                                                          at: now.timeIntervalSince1970)
                self.limitEngagedNow = appliedLimit > 0.05 && cmd < userTarget - 0.06

                let vals = FreehandLiveLogic.registerValues(mode: mode, target: cmd)
                let dueWrite = now.timeIntervalSince(lastWriteAt) >= 0.11
                let changed = vals != self.manualLimitLastSentVals
                if dueWrite && (changed || now.timeIntervalSince(lastWriteAt) >= 1.0) {
                    lastWriteAt = now
                    do {
                        _ = try await self.writeBoundedFreeTarget(mode: mode, target: cmd, label: "手滑限幅目标")
                        self.manualLimitLastSentVals = vals
                        self.manualLimitConsecutiveFails = 0
                    } catch {
                        self.manualLimitConsecutiveFails += 1
                        if self.manualLimitConsecutiveFails >= 8 {
                            self.isManualLimitRunning = false
                            self.requestLimitSafetyStop("手滑限幅连续写入 1419 失败（蓝牙通信异常），已触发自动停泵保护")
                            return
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 45_000_000)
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
                                          generation: gen, startedAt: now)
        }
    }

    private func runHostedCurveLoop(profile: BrewProfile,
                                    primaryMode: StagePriority,
                                    userMaxPressureBar: Double,
                                    generation gen: Int,
                                    startedAt: Date) async {
        var limiter = DualLimitController(mode: primaryMode, maxPressureBar: userMaxPressureBar, maxFlowMlS: ProfileCompiler.defaultMaxFlowMlS)
        limiter.reset(initialCap: primaryMode == .pressure ? telemetry.pressureBar : 0.5)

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
                if telemetryAgeSeconds > 2.0 {
                    hostCurveGeneration &+= 1
                    clearIfOwner()
                    requestLimitSafetyStop("托管曲线运行中遥测超过 2 秒未更新，已自动停泵保护")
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
            let netWeight = sSnap.hasFresh ? max(0, sSnap.weightG - baselineScaleW) : 0.0
            let desired: Double
            let lim: Double
            let isSoakNow: Bool
            let stageIdxOut: Int
            var stepNote: String? = nil

            if weightStepper != nil {
                let dt = min(0.4, max(0.02, now.timeIntervalSince(lastStepTickAt)))
                lastStepTickAt = now
                var ws = weightStepper!
                let d = ws.step(dt: dt, netWeightG: netWeight, scaleFresh: sSnap.hasFresh, netPumpedMl: netPumped,
                                finishKind: profile.finishKind, finishValue: profile.finishValue, preDripG: preDrip, wallElapsedS: t)
                weightStepper = ws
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
            if elapsedSinceWrite >= 0.1, (vals != lastSentVals || elapsedSinceWrite >= 0.8) {
                lastWriteAt = Date()
                do {
                    _ = try await writeBoundedFreeTarget(mode: primaryMode, target: cmd, label: "托管曲线目标")
                    lastSentVals = vals
                    writeFails = 0
                } catch {
                    writeFails += 1
                    if writeFails >= 8 {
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


