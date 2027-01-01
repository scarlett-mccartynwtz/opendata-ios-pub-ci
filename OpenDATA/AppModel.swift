import AudioToolbox
import Foundation
import SwiftUI
import OpenDATACore

struct ProposedProfile: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var profile: BrewProfile
    var reason: String
    var grindAdvice: String
    var source: String
    var createdAt: Date = Date()
}

@MainActor
final class AppModel: ObservableObject {
    @Published var maintenanceLogs: [MaintenanceLogEntry] {
        didSet { LocalStore.save(maintenanceLogs, file: "maintenance_logs.json") }
    }
    @Published var isMaintenancePresented = false
    @Published var isManualControlPresented = false
    @Published var isQuickConnectPresented = false
    @Published var settings: AppSettings {
        didSet {
            LocalStore.save(settings, file: "settings.json")
            applySettingsToChildren()
        }
    }
    @Published var userProfiles: [BrewProfile] {
        didSet { LocalStore.save(userProfiles, file: "user_profiles.json") }
    }
    // 曲线 JSON 导入会话（统一确认弹窗，外部文件打开与曲线库共用）
    @Published var curveImportSheetPresented = false
    @Published var curveImportInitialText: String = ""
    @Published var curveImportSourceLabel: String = ""
    @Published var curveDetailToOpenID: UUID? = nil
    @Published var shots: [ShotRecord] {
        didSet { LocalStore.saveAsync(shots, file: "shots.json") }
    }
    @Published var proposals: [ProposedProfile] {
        didSet { LocalStore.save(proposals, file: "proposals.json") }
    }
    @Published var selectedProfileID: UUID {
        didSet { UserDefaults.standard.set(selectedProfileID.uuidString, forKey: "selectedProfileID") }
    }

    @Published var toastText: String?
    @Published var isActionBusy = false
    @Published var liveCurveSamples: [BrewSample] = []
    /// 当前全局曲线会话的统一计时锚点（与 trackerStart 同步维护）：所有工作台计时显示与曲线横轴共用这一个时间零点。
    @Published private(set) var liveTrackerStartDate: Date? = nil

    // OpenHOYI-aligned state: bean inventory, unified proposal inbox, extraction overlay, native editors
    @Published var beanBatches: [BeanBatch] = []
    @Published var deletedBeanBatches: [BeanBatch] = []
    @Published var lastDeletedBeanBatch: BeanBatch? = nil
    @Published var beanLedger: [BeanLedgerEntry] = []
    @Published var inboxProposals: [InboxProposal] = []
    @Published var isAIChatPresented = false
    @Published var isExtractionVisible = false
    @Published var extractionSessionID: UUID = UUID()
    @Published var brewPrepProfile: BrewProfile? = nil
    /// 曲线库/历史/豆单等点击「用它冲」命中手冲 SEQ 时，拉起专用 SEQ 执行页而非定温意式工作台。
    @Published var pourOverLaunchProfile: BrewProfile? = nil
    /// 全局唯一手冲 SEQ 执行器：不绑定具体弹窗生命周期，关闭弹窗后机器手冲靠安全熔断继续执行，重进页可查看与停止。
    let pourOverRunner = PourOverSEQRunner()
    @Published var editorLaunch: EditorLaunch? = nil
    @Published var beanFormDraft: BeanBatch? = nil
    @Published var reviewDraftLaunch: ReviewDraftLaunch? = nil
    @Published var inboxSheetPresented = false
    @Published var eventLog: [String] = []

    let machine = MachineManager()
    let scale = DirectScaleManager()
    let grinder = DirectGrinderManager()
    let ai = AIAssistant()
    let mcp = LocalMCPServer()
    let closedLoop: ClosedLoopController

    private var toastGeneration = 0
    private var trackerTask: Task<Void, Never>?

    // 非闭环路径（首页手动/直接萃取）自动曲线追踪
    private var trackerActive = false
    private var trackerSamples: [BrewSample] = []
    private var lastLiveCurvePublishAt: Date = .distantPast
    private var trackerStart = Date()
    /// 开萃会话瞬间锁定的本杯用豆 ID 与设定粉量（出杯结算扣豆用，消费后立即清空，避免串到下一杯）
    var brewLockedBeanIDString: String = ""
    var brewLockedDoseG: Double = 0
    private var trackerIdleTicks = 0
    private var trackerBaselineWeight = 0.0
    private var trackerProfile: BrewProfile?
    private var trackerPeakP = 0.0
    private var trackerVolumeOffsetMl = 0.0
    private var trackerLastRawVolumeMl = 0.0
    private var trackerHadFreeHand = false
    private var trackerLastFreeMode: StagePriority = .pressure
    /// 到液重自动停：默认勾选开启；用户手动关闭仅在本次秤连接期间保持，重新连秤恢复默认开启
    @Published var freeAutoStopEnabled = true
    @Published var freeAutoStopWeightG: Double = (UserDefaults.standard.object(forKey: "free_auto_stop_target_g") as? Double) ?? 36.0 {
        didSet { UserDefaults.standard.set(freeAutoStopWeightG, forKey: "free_auto_stop_target_g") }
    }
    private var autoStopGuardLatched = false
    private var volumeAutoStopLatched = false
    private var autoStopGuardIdleTicks = 0
    private var autoStopLastGuardRawG: Double? = nil
    private var autoStopNonPumpSinceS: TimeInterval? = nil
    private var volStopBaseRawMl: Double? = nil
    private var volStopOffsetMl: Double = 0
    private var volStopPrevRawMl: Double = 0
    private var volStopNonPumpSinceS: TimeInterval? = nil
    private var autoStopGuardZeroWeightG = 0.0
    private var autoStopGuardZeroValid = false
    private let autoStopWeightIntegrator = AutoStopWeightIntegrator()
    private let bridgeWeightResolver = BridgeWeightResolver()
    @Published var bridgeScaleLinkActive = false
    private var overPressureSince: Date? = nil
    private var autoStopScaleConnectedPrev = false
    private var autoStopUserDisabledInScaleSession = false
    private var autoStopScaleDisconnectedTicks = 0
    private var autoStopScaleLossTicks = 0
    private var autoStopLastLossToastAt = Date.distantPast
    // AutoFlush（萃取后自动冲水降温）与常亮状态
    @Published var autoFlushCountdownRemaining: Int? = nil
    private var autoFlushDeadline: Date? = nil
    private var autoFlushWasBrewing = false
    private var autoFlushBrewStartAt: Date? = nil
    private var autoFlushSuppressUntilIdle = false
    private var lastAutoFlushEvalAt: Date = .distantPast
    private var isPerformingAutoFlush = false
    private var autoFlushTask: Task<Void, Never>? = nil
    private var trackerStopInFlight = false
    private var trackerLastAutoStopAt = Date.distantPast
    private var reviewInFlightIDs: Set<UUID> = []
    private var autoReviewAttemptedIDs: Set<UUID> = []
    private var trackerScaleLossTicks = 0
    private var scaleFlowEstimator = ScaleWeightFlowEstimator(windowSeconds: 0.8)
    private var bridgeScalePresence = BridgeScalePresenceTracker(latchHoldSeconds: 15.0)
    private var lastScaleFlowSampleAtS: TimeInterval = 0
    private var trackerLastSampleDate: Date? = nil
    private var trackerWasInBrewMode = false
    private var trackerNonBrewTicks = 0
    private var trackerForceFreshStart = false
    private var lastTrackerCupWeightG: Double = 0
    private var trackerFlowUsesScale = false
    private var trackerBaselineCompMl: Double? = nil
    private var trackerMaxScaleWeightG: Double = 0
    private var trackerMaxNetPumpedMl: Double = 0
    private var trackerCurveLedStart = false
    private var scaleZeroPresetAt: Date = .distantPast
    @Published private(set) var brewDisplayScaleOffsetG: Double = 0
    // MARK: - v0.8.0 新功能状态
    @Published var pendingDialInPrompt: DialInPromptItem? = nil
    @Published var activeBeanBarVisible = false
    @Published var structuredEvents: [BrewLifecycleEvent] = []
    @Published private(set) var lastCompletedUnratedShotID: UUID? = nil
    var bleRecoveryWindowUntil: Date = .distantPast
    private var scaleJumpHistory: [(date: Date, weight: Double)] = []
    private var lastAutoCupTareAt: Date = .distantPast
    struct PourOverLogContext { var profile: BrewProfile; var doseG: Double; var startedAt: Date; var endedAt: Date? }
    var pourOverLogContext: PourOverLogContext? = nil

    init() {
        let loadedSettings = LocalStore.load(AppSettings.self, file: "settings.json", default: AppSettings())
        self.settings = loadedSettings
        self.userProfiles = LocalStore.load([BrewProfile].self, file: "user_profiles.json", default: [])
        self.maintenanceLogs = LocalStore.load([MaintenanceLogEntry].self, file: "maintenance_logs.json", default: [])
        self.shots = LocalStore.load([ShotRecord].self, file: "shots.json", default: [])
        self.proposals = LocalStore.load([ProposedProfile].self, file: "proposals.json", default: [])
        if let savedID = UserDefaults.standard.string(forKey: "selectedProfileID").flatMap(UUID.init) {
            self.selectedProfileID = savedID
        } else {
            self.selectedProfileID = BrewProfile.presets[0].id
        }
        self.closedLoop = ClosedLoopController()
        self.beanBatches = LocalStore.load([BeanBatch].self, file: "beans.json", default: [])
        self.beanLedger = LocalStore.load([BeanLedgerEntry].self, file: "bean_ledger.json", default: [])
        self.deletedBeanBatches = LocalStore.load([BeanBatch].self, file: "deleted_beans.json", default: [])
        self.structuredEvents = LocalStore.load([BrewLifecycleEvent].self, file: "lifecycle_events.json", default: [])
        self.inboxProposals = LocalStore.load([InboxProposal].self, file: "inbox_proposals.json", default: [])

        ai.app = self
        closedLoop.app = self
        closedLoop.bean = loadedSettings.beanInput
        closedLoop.autonomy = AutonomyLevel(rawValue: loadedSettings.defaultAutonomyRaw) ?? .l2SemiAuto

        wireCallbacks()
        // 秤自动重连初始恢复（仅在 init 执行一次，避免 SwiftUI onAppear 多次触发重置）
        scale.autoReconnectEnabled = loadedSettings.scaleAutoReconnect
        machine.bridgeScaleAutoReconnectEnabled = loadedSettings.scaleAutoReconnect
        machine.restoreRememberedBridgeScale(loadedSettings.lastBridgeScaleName)
        if loadedSettings.scaleAutoReconnect,
           let uid = UUID(uuidString: loadedSettings.lastDirectScaleUUID),
           let kind = DirectScaleKind(rawValue: loadedSettings.lastDirectScaleKindRaw) {
            let nm = loadedSettings.lastDirectScaleName.isEmpty ? kind.title : loadedSettings.lastDirectScaleName
            scale.restoreRememberedCandidate(id: uid, name: nm, kind: kind)
        }
        applySettingsToChildren()
        wireUnionModelCallbacks()
        pourOverRunner.onStopFailure = { [weak self] msg in
            self?.notifyStopFailure(msg)
            self?.requestSafetyAutoStop(reason: msg)
        }
        migrateLegacyGlobalVolumeAutoStop()
        startGlobalShotTracker()
    }

    /// 设置页「总注水量」已统一到曲线编辑器（曲线级 totalWaterMl）。此处仅做一次老配置迁移：
    /// 升级前若开启过全局 volumeAutoStopEnabled，尽量迁移到当前选中的自定义曲线，再关闭全局开关，杜绝后台残留看不见的暗自停。
    private func migrateLegacyGlobalVolumeAutoStop() {
        guard settings.volumeAutoStopEnabled else { return }
        let legacyMl = min(300.0, max(20.0, settings.volumeAutoStopTargetMl))
        if let idx = userProfiles.firstIndex(where: { $0.id == selectedProfileID }),
           userProfiles[idx].totalWaterMl == nil {
            userProfiles[idx].totalWaterMl = legacyMl
            LocalStore.save(userProfiles, file: "user_profiles.json")
        }
        settings.volumeAutoStopEnabled = false
        LocalStore.save(settings, file: "settings.json")
    }

    private func wireCallbacks() {
        scale.onDirectScaleRemembered = { [weak self] c in
            guard let self else { return }
            if self.settings.lastDirectScaleUUID != c.id.uuidString || self.settings.lastDirectScaleName != c.name || self.settings.lastDirectScaleKindRaw != c.kind.rawValue {
                self.settings.lastDirectScaleUUID = c.id.uuidString
                self.settings.lastDirectScaleName = c.name
                self.settings.lastDirectScaleKindRaw = c.kind.rawValue
            }
        }
        machine.onBridgeScaleRemembered = { [weak self] name in
            guard let self else { return }
            if self.settings.lastBridgeScaleName != name {
                self.settings.lastBridgeScaleName = name
            }
        }
        scale.shouldYieldToBridgeScale = { [weak self] in
            guard let self else { return false }
            if let name = self.machine.connectedScaleName, !name.isEmpty { return true }
            // 咖啡机正在扫描或正在 GATT 连接/Modbus 握手时，电子秤后台自动重连也必须让路，防多 central 抢射频与连接调度
            return self.machine.isMachineLinkBusyForBlePriority
        }
        machine.onMachineBLEPriorityNeeded = { [weak self] in
            guard let self else { return }
            self.scale.pauseAutoConnectForMachineBLE()
        }
        machine.isDirectScaleActiveForBridgeMutex = { [weak self] in
            guard let self else { return false }
            return self.scale.isConnected && !self.scale.isDemoScale
        }
        machine.onLastPeripheral = { [weak self] id in
            guard let self else { return }
            self.settings.lastPeripheralID = id?.uuidString ?? ""
        }
        machine.onPreferenceChange = { [weak self] in
            guard let self else { return }
            self.settings.isMockMode = self.machine.isMockMode
        }

        machine.onLinkRecoveryWindowChanged = { [weak self] secs in
            Task { @MainActor in
                self?.handleLinkRecoveryWindowChanged(secs)
            }
        }

        grinder.onToast = { [weak self] text in
            self?.showToast(text)
        }

        scale.machineWeightProvider = { [weak machine] in
            guard let machine else { return (0, 0) }
            return (machine.telemetry.weightG, machine.telemetry.flowMlS)
        }

        mcp.toolsProvider = { [weak self] in
            self?.mcpToolDescriptors() ?? []
        }
        mcp.callTool = { [weak self] name, argsDict in
            guard let self else { return "{\"error\":\"App 不可用\"}" }
            let client = (argsDict["_clientName"] as? String) ?? "Open MCP"
            var clean = argsDict
            clean.removeValue(forKey: "_clientName")
            return await self.executeMCPTool(name: name, args: clean, clientName: client).text
        }
    }

    private func wireUnionModelCallbacks() {
        machine.onModelNotice = { [weak self] text in
            self?.showToast(text)
        }
        machine.scaleSnapshotProvider = { [weak self] in
            guard let self else { return (hasFresh: false, weightG: 0.0) }
            let s = self.currentScaleSnapshot()
            return (hasFresh: s.hasFresh, weightG: s.weight)
        }
        machine.litaScaleFreshProvider = { [weak self] in
            self?.currentScaleSnapshot().hasFresh ?? false
        }
        machine.weightLeadAdvanceProvider = { [weak self] in
            self?.effectiveWeightLeadG() ?? 0.0
        }
        machine.brewNetWeightProvider = { [weak self] in
            guard let self else { return (false, 0.0) }
            let w = self.currentBrewDisplayWeight()
            return (w.hasFresh, w.weight)
        }
        machine.litaDoseGProvider = { [weak self] in
            guard let self else { return 20.0 }
            let d = self.preparedBean != nil ? self.settings.preparedDoseG : self.settings.beanInput.doseG
            return (d.isFinite && d >= 10 && d <= 45) ? d : 20.0
        }
        machine.preDripCompensationProvider = { [weak self] in
            self?.settings.preDripCompensation ?? 0.0
        }
        machine.userMaxPressureProvider = { [weak self] in
            self?.settings.maxAutoPressure ?? 10.0
        }
        machine.onDualLimitSafetyStop = { [weak self] reason in
            self?.requestSafetyAutoStop(reason: reason)
        }
        machine.onStopFailureNotice = { [weak self] msg in
            self?.notifyStopFailure(msg)
        }
        machine.onNoticeMessage = { [weak self] msg in
            self?.showToast(msg)
        }
    }

    private func applySettingsToChildren() {
        machine.weightSource = settings.weightSource
        machine.formatOverride = settings.profileFormatOverride
        machine.autoReconnect = settings.autoReconnect
        scale.autoReconnectEnabled = settings.scaleAutoReconnect
        machine.bridgeScaleAutoReconnectEnabled = settings.scaleAutoReconnect
        machine.waterSupplyMode = settings.waterSupplyMode
        closedLoop.bean = settings.beanInput
    }

    // MARK: - 清洁保养记录与曲线排序（官方 E-Bar 维护记录 / 自定义曲线顺序）

    @discardableResult
    func recordMaintenanceLog(kind: String, timeS: Double, standbyS: Double, count: Int, note: String = "") -> MaintenanceLogEntry {
        let entry = MaintenanceLogEntry(kind: kind, timeS: timeS, standbyS: standbyS, count: count, note: note)
        maintenanceLogs.insert(entry, at: 0)
        if maintenanceLogs.count > 120 {
            maintenanceLogs = Array(maintenanceLogs.prefix(120))
        }
        let updated = MaintenanceReminderLogic.applyCleaning(kind: kind, lastDaily: settings.lastDailyCleanAt,
                                                              lastDeep: settings.lastDeepCleanAt, now: entry.startedAt)
        settings.lastDailyCleanAt = updated.daily
        settings.lastDeepCleanAt = updated.deep
        return entry
    }

    func skipMaintenanceReminder(deep: Bool) {
        let now = Date()
        if deep {
            settings.lastDeepCleanAt = now
            settings.lastDailyCleanAt = now
        } else {
            settings.lastDailyCleanAt = now
        }
        settings = settings
        showToast(deep ? "已跳过本次深度清洁提醒并顺延周期" : "已跳过本次日常清洁提醒并顺延周期")
    }

    func deleteMaintenanceLogs(at offsets: IndexSet) {
        maintenanceLogs.remove(atOffsets: offsets)
    }

    func clearMaintenanceLogs() {
        maintenanceLogs.removeAll()
        showToast("已清空本地维护记录")
    }

    func moveUserProfiles(from source: IndexSet, to destination: Int) {
        userProfiles.move(fromOffsets: source, toOffset: destination)
    }

    func setWaterSupplyMode(_ mode: String) {
        settings.waterSupplyMode = mode
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.machine.setWaterSupplyMode(mode)
                self.showToast(mode == "supply" ? "已切换上水模式，缺水报警已关闭" : "已切换水箱模式，缺水报警已开启")
            } catch {
                self.machine.log("设置供水模式失败：\(error.localizedDescription)")
                self.showToast("缺水报警开关写入失败：\(error.localizedDescription)")
            }
        }
    }

    private var didRunColdAutoConnect = false

    func bootstrapOnAppear() {
        if settings.isMockMode {
            machine.setMockMode(true)
        } else if !didRunColdAutoConnect, settings.autoReconnect {
            // 冷启动自动连接每次进程只发起一次：避免 RootView.onAppear 多次触发反复打断握手。
            // 只要连过机器（有 UUID 或有上次机器名）就自动找回，不再因 UUID 缓存失效而放弃。
            let savedName = UserDefaults.standard.string(forKey: "opendata.lastMachineName") ?? ""
            if !settings.lastPeripheralID.isEmpty || !savedName.isEmpty {
                didRunColdAutoConnect = true
                machine.reconnectLast(savedIDString: settings.lastPeripheralID)
            }
        }
        if UserDefaults.standard.bool(forKey: "mcpEnabled") { mcp.start(port: settings.mcpPort) }
    }

    /// App 从后台切回前台：若开启自动连接、有记忆目标、当前未连接且非用户主动点「断开」导致，自动找回连接。
    func handleAppDidBecomeActive() {
        guard !settings.isMockMode, !machine.isMockMode, settings.autoReconnect else { return }
        guard !machine.isConnected, !machine.isReady, !machine.isAutoConnectSuppressedByUser else { return }
        let savedName = UserDefaults.standard.string(forKey: "opendata.lastMachineName") ?? ""
        guard !settings.lastPeripheralID.isEmpty || !savedName.isEmpty else { return }
        machine.reconnectLast(savedIDString: settings.lastPeripheralID)
    }

    var allProfiles: [BrewProfile] {
        let customIDs = Set(userProfiles.map { $0.id })
        return BrewProfile.presets.filter { !customIDs.contains($0.id) } + userProfiles
    }

    var selectedProfile: BrewProfile {
        allProfiles.first(where: { $0.id == selectedProfileID }) ?? BrewProfile.presets[0]
    }


    func openExtraction(profile: BrewProfile) {
        if BrewSafetyPolicy.shouldRouteToPourOverSEQ(profile) {
            selectedProfileID = profile.id
            touchRecentProfile(profile.id)
            brewPrepProfile = nil
            pourOverLaunchProfile = profile
            return
        }
        selectedProfileID = profile.id
        touchRecentProfile(profile.id)
        brewPrepProfile = nil
        extractionSessionID = UUID()
        isExtractionVisible = true
    }

    @Published private(set) var isConnectingBridgeScale = false
    func connectBridgeScaleFlow() {
        guard !isConnectingBridgeScale else { return }
        isConnectingBridgeScale = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isConnectingBridgeScale = false }
            let msg = await self.machine.connectBridgeScaleNow()
            self.showToast(msg)
        }
    }

    func showToast(_ text: String) {
        toastGeneration += 1
        let gen = toastGeneration
        toastText = text
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, self.toastGeneration == gen else { return }
            self.toastText = nil
        }
    }

    func runAsyncAction(_ label: String, successText: String? = nil, action: @escaping () async throws -> Void) {
        guard !isActionBusy else { return }
        isActionBusy = true
        Task { [weak self] in
            guard let self else { return }
            do {
                try await action()
                self.isActionBusy = false
                if let successText { self.showToast(successText) }
            } catch {
                self.isActionBusy = false
                self.machine.log("\(label)失败：\(error.localizedDescription)")
                self.showToast("\(label)失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 曲线库

    func toggleFavorite(_ id: UUID) {
        let key = id.uuidString
        if settings.favorites.contains(key) { settings.favorites.removeAll { $0 == key } }
        else { settings.favorites.append(key) }
    }

    func isFavorite(_ id: UUID) -> Bool { settings.favorites.contains(id.uuidString) }

    func saveUserProfile(_ profile: BrewProfile, select: Bool = true) {
        var p = profile
        p.updatedAt = Date()
        if let idx = userProfiles.firstIndex(where: { $0.id == p.id }) {
            userProfiles[idx] = p
        } else {
            if BrewProfile.presets.contains(where: { $0.id == p.id }) { p.id = UUID() }
            userProfiles.append(p)
        }
        if select { selectedProfileID = p.id }
        recordEvent("curve.saved", p.name)
        showToast("已保存曲线「\(p.name)」")
    }

    func deleteUserProfile(id: UUID) {
        userProfiles.removeAll { $0.id == id }
        if selectedProfileID == id { selectedProfileID = allProfiles.first?.id ?? BrewProfile.presets[0].id }
    }

    func importProfileData(_ data: Data) {
        let pv = CurveImportParser.preview(from: data)
        guard let first = pv.candidates.first else {
            let reason = pv.parseError ?? pv.rejected.first?.reason ?? "未识别到有效曲线"
            showToast("无法识别 JSON 曲线：\(reason)")
            return
        }
        _ = confirmImportCurves([first.profile])
    }

    /// 打开统一导入确认面板（预填文本与来源）
    func presentCurveImport(text: String, sourceLabel: String) {
        curveImportInitialText = text
        curveImportSourceLabel = sourceLabel
        curveImportSheetPresented = true
    }

    /// 处理外部「用其他应用打开」.json 文件 URL
    func handleOpenedCurveFileURL(_ url: URL) {
        if url.scheme?.lowercased() == "opendata" {
            presentCurveImport(text: url.absoluteString, sourceLabel: "曲线分享链接导入")
            return
        }
        guard url.isFileURL else {
            showToast("暂不支持非本地文件链接导入曲线")
            return
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            presentCurveImport(text: text, sourceLabel: url.lastPathComponent)
        } catch {
            showToast("读取曲线文件失败：\(error.localizedDescription)")
        }
    }

    /// 批量确认导入曲线：分配新 UUID 防覆盖现有曲线/预设，插到用户曲线最前，一次持久化，不改动当前选中冲煮曲线
    @discardableResult
    func confirmImportCurves(_ drafts: [BrewProfile]) -> [BrewProfile] {
        guard !drafts.isEmpty else { return [] }
        var existingIDs = Set(allProfiles.map { $0.id })
        var now = Date()
        var saved: [BrewProfile] = []
        for draft in drafts {
            var p = draft
            while existingIDs.contains(p.id) {
                p.id = UUID()
            }
            existingIDs.insert(p.id)
            now = now.addingTimeInterval(0.001)
            p.updatedAt = now
            saved.append(p)
        }
        userProfiles = saved + userProfiles
        if let last = saved.last {
            recordEvent("curve.imported", "\(saved.count) curves, last: \(last.name)")
        }
        return saved
    }

    private var profileShareURLCache: [UUID: (url: URL, updatedAt: Date)] = [:]

    /// 带内存缓存的曲线分享临时文件 URL（避免在 SwiftUI body 求值时每次重绘都重写磁盘）
    func cachedProfileShareURL(_ profile: BrewProfile) -> URL? {
        // 命中本会话内存缓存直接复用，避免列表 body 每次重算都对每行执行 FileManager.fileExists 磁盘系统调用
        if let hit = profileShareURLCache[profile.id], hit.updatedAt == profile.updatedAt {
            return hit.url
        }
        guard let url = profileFileURL(profile) else { return nil }
        profileShareURLCache[profile.id] = (url, profile.updatedAt)
        return url
    }

    func profileFileURL(_ profile: BrewProfile) -> URL? {
        guard let data = try? ProfileShareCodec.encode(profile) else { return nil }
        return try? LocalStore.writeTemp(data, filename: "\(profile.name)-\(Int(Date().timeIntervalSince1970)).json")
    }

    @discardableResult
    func acceptProposal(_ proposal: ProposedProfile) -> BrewProfile {
        var p = proposal.profile
        if allProfiles.contains(where: { $0.id == p.id }) { p.id = UUID() }
        p.isAI = true
        saveUserProfile(p, select: true)
        proposals.removeAll { $0.id == proposal.id }
        return p
    }

    func dismissProposal(_ proposal: ProposedProfile) {
        proposals.removeAll { $0.id == proposal.id }
    }

    // MARK: - 历史记录

    func addShot(_ shot: ShotRecord) {
        var next = [shot] + shots.filter { $0.id != shot.id }
        if next.count > 400 { next = Array(next.prefix(400)) }
        shots = next
        postShotBrewIntelligence(shot)
        // 自动复盘唯一入口：统一检查开关、Key、mock/采样数与单杯去重，避免多入口并发重复扣费
        Task { [weak self] in
            _ = await self?.requestAutoReviewIfNeeded(for: shot)
        }
    }

    func updateShotFeedback(id: UUID, tags: [String], note: String) {
        guard let i = shots.firstIndex(where: { $0.id == id }) else { return }
        shots[i].tasteTags = tags
        shots[i].notes = note
    }

    func updateShotReview(id: UUID, text: String) {
        guard let i = shots.firstIndex(where: { $0.id == id }) else { return }
        shots[i].aiReview = text
    }

    func updateShotMeta(id: UUID, yield: Double? = nil, rating: Int? = nil, tags: [String]? = nil, notes: String? = nil) {
        guard let i = shots.firstIndex(where: { $0.id == id }) else { return }
        if let yield { shots[i].measuredYieldG = yield }
        if let rating { shots[i].rating = rating }
        if let tags { shots[i].tasteTags = tags }
        if let notes { shots[i].notes = notes }
    }

    func deleteShot(id: UUID) { shots.removeAll { $0.id == id } }

    func exportShotsCSVURL() -> URL? {
        var lines = ["时间,曲线,豆子,粉量g,目标液重g,液重g,粉水比,时长s,峰值压力bar,平均压力bar,峰值流量ml/s,评分,标签,备注"]
        let fmt = ISO8601DateFormatter()
        for s in shots.reversed() {
            let cols = [fmt.string(from: s.startedAt), s.profileName, s.beanName, String(format: "%.1f", s.doseG),
                        String(format: "%.1f", s.targetYieldG), String(format: "%.1f", s.measuredYieldG), s.ratioText,
                        String(format: "%.1f", s.durationS), String(format: "%.2f", s.peakPressure),
                        String(format: "%.2f", s.avgPressure), String(format: "%.2f", s.peakFlow),
                        String(s.rating), s.tasteTags.joined(separator: "|"), s.notes]
            let escaped = cols.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            lines.append(escaped.joined(separator: ","))
        }
        return try? LocalStore.writeTemp(Data(("\u{FEFF}" + lines.joined(separator: "\n")).utf8), filename: "OpenDATA-萃取历史.csv")
    }

    // MARK: - 非闭环萃取自动追踪

    /// 机身桥接秤是否在线：复用纯逻辑判定器（秤名 / 1423 秤流速 / 有效秤重 / 动态重量变化 + 15s 活动锁存），
    /// 既保证真桥接秤在去皮 0g 或秤名未推送时仍被识别，又排除无秤时的静态 0.1g 残漂。
    private func isBridgeScalePresent() -> Bool {
        let m = machine
        guard m.isConnected else {
            if bridgeScalePresence.lastActivityAt != nil || bridgeScalePresence.hasLastWeightSample {
                bridgeScalePresence.reset()
            }
            return false
        }
        let age = m.telemetryAgeSeconds
        let fresh = age.isFinite && age >= 0 && age <= 3.0
        let tracked = bridgeScalePresence.update(
            connectedScaleName: m.connectedScaleName,
            telemetryFresh: fresh,
            weightG: rawBridgeWeightG(),
            weightRateG: m.telemetry.weightRateG,
            now: Date().timeIntervalSince1970
        )
        // 机身桥接开关已开启（integrationFlags bit2 = 0x04）且遥测新鲜时，直接认定桥接秤通道可读：
        // 旧版要求「秤重 >5g 或有秤名/速率才承认桥接存在」，导致开杯前 5g 真实出液被当基准吞掉、自停永远慢 5g 甚至不触发。
        return tracked || (fresh && ((m.integrationFlags & 0x04) != 0 || m.connectedScaleName?.isEmpty == false))
    }

    /// 机身桥接秤原始净重寄存器值（1415 优先，1412 次优），不依赖任何秤名开关门控。
    func rawBridgeWeightG() -> Double {
        let t = machine.telemetry
        return bridgeWeightResolver.resolve(modeRaw: settings.weightSource.rawValue, w1412: t.weight1412G, w1415: t.weight1415G, nowS: Date().timeIntervalSince1970)
    }

    /// 统一电子秤快照：直连秤优先（查新鲜度 3.0s，兼容低推送频率/静置降频秤），否则机身桥接秤（需真实在线且遥测新鲜）。
    func currentScaleSnapshot() -> (hasFresh: Bool, age: Double, weight: Double, canTare: Bool) {
        let hasBridge = !scale.isConnected && (isBridgeScalePresent() || machine.isMockMode)
        return currentScaleSnapshot(bridgePresent: hasBridge)
    }

    private func currentScaleSnapshot(bridgePresent: Bool) -> (hasFresh: Bool, age: Double, weight: Double, canTare: Bool) {
        if scale.isConnected {
            let age = scale.sampleAgeSeconds
            let fresh = age.isFinite && age >= 0 && age <= 3.0
            return (fresh, age, scale.weightG, true)
        }
        if bridgePresent {
            let m = machine
            let age = m.telemetryAgeSeconds
            let fresh = m.isConnected && age.isFinite && age >= 0 && age <= 3.0
            return (fresh, age, rawBridgeWeightG(), fresh)
        }
        return (false, 999, 0, false)
    }

    // MARK: - 电子秤流速统一入口（变流参考、流速显示与曲线流量统计）

    private func sampleScaleFlowState() -> (flowMlS: Double, isScaleFlow: Bool) {
        let nowT = Date().timeIntervalSince1970
        let m = machine
        let hasBridge = !scale.isConnected && (isBridgeScalePresent() || m.isMockMode)
        let s = currentScaleSnapshot(bridgePresent: hasBridge)
        if s.hasFresh, nowT - lastScaleFlowSampleAtS >= 0.06 {
            lastScaleFlowSampleAtS = nowT
            scaleFlowEstimator.addSample(time: nowT, weightG: s.weight)
        }
        let pumpFallback = m.estimatedFlowMlS > 0.05 ? m.estimatedFlowMlS : m.telemetry.flowMlS
        return ScaleFlowReference.resolve(
            directConnected: scale.isConnected,
            directFresh: s.hasFresh && scale.isConnected,
            directScaleFlowMlS: scale.flowMlS,
            bridgeScalePresent: hasBridge,
            bridgeTelemetryFresh: s.hasFresh && !scale.isConnected,
            bridgeWeightRateG: m.telemetry.weightRateG,
            weightDerivedFlowMlS: scaleFlowEstimator.latestFlowMlS,
            machinePumpFallbackFlowMlS: pumpFallback
        )
    }

    /// 实时展示与曲线统计流量：有电子秤一律用秤的出液流速；秤在但数据不新鲜返回 0（不用机器泵流量冒充）；
    /// 完全没连任何秤时才回退机器泵流量估算，保证无秤用户曲线不全为 0。
    /// 定重提前补偿总克数（自动流速前馈 + 手动额外提前量），手滑定重停、曲线定重停与托管分段液重共用同一口径。
    func effectiveWeightLeadG() -> Double {
        let fState = sampleScaleFlowState()
        return WeightTargetLead.effectiveAdvanceG(flowGPerS: fState.flowMlS,
                                                 autoEnabled: settings.autoWeightLeadEnabled,
                                                 manualExtraG: settings.weightAdvanceG)
    }

    /// 本杯曲线采样的流量值：开杯锁定口径（有秤恒用秤出液流速，秤不新鲜为 0 不回退泵；无秤恒用泵流量 mL/s），保证一条曲线单位纯一。
    private func sampleLockedCupFlowMlS(usesScale: Bool) -> Double {
        if usesScale {
            let hasBridge = !scale.isConnected
            let s = currentScaleSnapshot(bridgePresent: hasBridge)
            let nowT = Date().timeIntervalSince1970
            if s.hasFresh, nowT - lastScaleFlowSampleAtS >= 0.06 {
                lastScaleFlowSampleAtS = nowT
                scaleFlowEstimator.addSample(time: nowT, weightG: s.weight)
            }
            return ScaleFlowReference.resolve(
                directConnected: scale.isConnected,
                directFresh: s.hasFresh && scale.isConnected,
                directScaleFlowMlS: scale.flowMlS,
                bridgeScalePresent: hasBridge,
                bridgeTelemetryFresh: s.hasFresh && !scale.isConnected,
                bridgeWeightRateG: machine.telemetry.weightRateG,
                weightDerivedFlowMlS: scaleFlowEstimator.latestFlowMlS,
                machinePumpFallbackFlowMlS: 0
            ).flowMlS
        }
        let m = machine
        let pf = m.estimatedFlowMlS > 0.05 ? m.estimatedFlowMlS : m.telemetry.flowMlS
        return (pf.isFinite && pf > 0) ? min(15.0, pf) : 0
    }

    func currentDisplayFlowMlS() -> Double {
        sampleScaleFlowState().flowMlS
    }

    /// 当前流速读数到底是不是电子秤出液流速（true=秤流速，false=无秤回退的机器泵流量），供界面标签如实标注。
    func isCurrentFlowScaleMeasured() -> Bool {
        sampleScaleFlowState().isScaleFlow
    }

    @discardableResult
    func tareCurrentScale() async -> Bool {
        if scale.isConnected {
            let ok = await scale.tare()
            if ok {
                let raw = currentScaleSnapshot().weight
                applySoftwareZeroOffset(raw)
                showToast("电子秤已去皮归零")
                return true
            }
            let snap = currentScaleSnapshot()
            if snap.hasFresh || snap.weight != 0 || scale.sampleAgeSeconds < 3 {
                applySoftwareZeroOffset(snap.weight)
                showToast("硬件去皮未响应，已自动软件归零")
                return true
            }
            showToast("秤去皮指令未成功，请重试")
            return false
        }
        let snap = currentScaleSnapshot()
        if snap.hasFresh {
            applySoftwareZeroOffset(snap.weight)
            showToast("已按当前秤重软件归零")
            return true
        }
        showToast("秤去皮需要连接蓝牙电子秤（机身桥接秤请在机身秤面操作）")
        return false
    }

    // MARK: - v0.8.0 类内核心辅助

    func applySoftwareZeroOffset(_ newOffset: Double) {
        let delta = newOffset - brewDisplayScaleOffsetG
        brewDisplayScaleOffsetG = newOffset
        scaleZeroPresetAt = Date()
        autoStopGuardZeroWeightG = newOffset
        autoStopGuardZeroValid = true
        guard trackerActive else { return }
        trackerBaselineWeight = newOffset
        trackerSamples = trackerSamples.map { s in
            var c = s
            c.weight = max(0.0, s.weight - delta)
            return c
        }
        liveCurveSamples = trackerSamples
    }

    func handleLinkRecoveryWindowChanged(_ windowSeconds: TimeInterval?) {
        if let secs = windowSeconds, secs > 0 {
            bleRecoveryWindowUntil = max(bleRecoveryWindowUntil, Date().addingTimeInterval(secs))
        } else {
            bleRecoveryWindowUntil = .distantPast
        }
    }

    @discardableResult
    func appendStructuredEvent(type: String, summary: String, shotId: String? = nil,
                               beanBatchId: String? = nil, detail: [String: String] = [:]) -> BrewLifecycleEvent {
        let lastID = UserDefaults.standard.integer(forKey: "opendata.lifecycleEventSeq")
        let nextID = lastID + 1
        UserDefaults.standard.set(nextID, forKey: "opendata.lifecycleEventSeq")
        let ev = BrewLifecycleEvent(id: nextID, type: type, date: Date(), summary: summary,
                                    shotId: shotId, beanBatchId: beanBatchId, detail: detail)
        structuredEvents.insert(ev, at: 0)
        if structuredEvents.count > 200 { structuredEvents = Array(structuredEvents.prefix(200)) }
        LocalStore.save(structuredEvents, file: "lifecycle_events.json")
        return ev
    }

    func appendStructuredEventFromKind(_ kind: String, _ text: String) {
        var mapped = kind
        var shotID: String? = nil
        var beanID: String? = nil
        switch kind {
        case "shot.completed":
            mapped = "extraction.completed"
            shotID = shots.first?.id.uuidString
        case "shot.interrupted":
            mapped = "extraction.interrupted"
            shotID = shots.first?.id.uuidString
        case "bean.prepared":
            mapped = "bean.prepared"
            beanID = preparedBean?.id.uuidString
        case "bean.saved":
            mapped = "bean.saved"
            beanID = beanBatches.first(where: { text.hasPrefix($0.name) })?.id.uuidString
        default:
            break
        }
        if mapped == "extraction.completed" || mapped == "extraction.interrupted" {
            if let first = structuredEvents.first, first.type == mapped,
               Date().timeIntervalSince(first.date) < 1.5 {
                return
            }
        }
        _ = appendStructuredEvent(type: mapped, summary: text, shotId: shotID, beanBatchId: beanID)
    }

    private func postShotBrewIntelligence(_ shot: ShotRecord) {
        if DefaultBeanPolicy.isGhostShot(durationS: shot.durationS, sampleCount: shot.samples.count, netYieldG: shot.measuredYieldG) { return }
        let interrupted = shot.profileName.contains("中断")
        _ = appendStructuredEvent(
            type: interrupted ? "extraction.interrupted" : "extraction.completed",
            summary: "\(shot.profileName) · 出液 \(Int(shot.measuredYieldG.rounded()))g · \(Int(shot.durationS.rounded()))s",
            shotId: shot.id.uuidString,
            detail: ["beanName": shot.beanName, "doseG": "\(shot.doseG)", "yieldG": "\(shot.measuredYieldG)", "durationS": "\(shot.durationS)"]
        )
        if !shot.isMock {
            lastCompletedUnratedShotID = shot.id
        }

        let skipDefaultBeforeReset = settings.skipDefaultBeanNextShot
        // 一次性跳过状态在完成一杯真实冲煮后恢复默认豆（幽灵记录不计）
        if settings.skipDefaultBeanNextShot { settings.skipDefaultBeanNextShot = false }
        // 取出开萃时锁定的本杯豆与粉量并立即清空（即使后续判定不扣也绝不把锁留给下一杯）
        let lockedBeanID = brewLockedBeanIDString
        let lockedDose = brewLockedDoseG
        brewLockedBeanIDString = ""
        brewLockedDoseG = 0

        guard settings.autoDeductBeanAfterBrew else { return }
        let targetRes = BeanBrewLinkage.resolveTargetBean(
            lockedBeanID: lockedBeanID,
            activeBeanID: settings.activeBeanIDString,
            defaultBeanID: settings.defaultBeanIDString,
            skipDefault: skipDefaultBeforeReset,
            shotBeanName: shot.beanName,
            beans: beanBatches.map { (id: $0.id.uuidString, name: $0.name) }
        )
        guard let res = targetRes else { return }
        let dedupKey = shot.id.uuidString
        var keys = UserDefaults.standard.stringArray(forKey: "opendata.autoConsumedShotIDs") ?? []
        guard !keys.contains(dedupKey) else { return }

        let isPourOverShot = BrewSafetyPolicy.shouldRouteToPourOverSEQ(shot.profileSnapshot)
        let hasScale = (shot.flowIsScaleMeasured == true) || shot.measuredYieldG > 0
        guard BeanBrewLinkage.shouldDeductForBrew(
            profileName: shot.profileName, durationS: shot.durationS, peakPressureBar: shot.peakPressure,
            netYieldG: shot.measuredYieldG, hasScaleSignal: hasScale, isPourOver: isPourOverShot, isMock: shot.isMock
        ) else { return }

        guard let idx = beanBatches.firstIndex(where: { $0.id.uuidString == res.beanID }) else { return }
        let bean = beanBatches[idx]
        let primaryDose = isPourOverShot ? shot.doseG : (lockedDose > 0 ? lockedDose : shot.doseG)
        let (targetG, actualG) = BeanBrewLinkage.resolveDeductGrams(
            brewDoseG: primaryDose, shotDoseG: shot.doseG, beanDoseG: bean.doseGrams, remainingGrams: bean.remainingGrams
        )
        guard actualG > 0 else { return }

        keys.insert(dedupKey, at: 0)
        if keys.count > 300 { keys = Array(keys.prefix(300)) }
        UserDefaults.standard.set(keys, forKey: "opendata.autoConsumedShotIDs")

        let updated = bean.consuming(actualG)
        beanBatches[idx] = updated
        let clearedNote = targetG > actualG + 0.05 ? "，余量不足扣至清零" : ""
        beanLedger.insert(BeanLedgerEntry(
            batchId: updated.id, batchName: updated.name, kind: "CONSUME",
            deltaGrams: -actualG,
            note: "出杯自动扣豆（本杯粉量 \(String(format: "%.1f", targetG))g\(clearedNote) · \(res.label)）",
            source: res.source.rawValue
        ), at: 0)
        if beanLedger.count > 300 { beanLedger = Array(beanLedger.prefix(300)) }
        LocalStore.save(beanBatches, file: "beans.json")
        LocalStore.save(beanLedger, file: "bean_ledger.json")
        recordEvent("bean.auto_consumed", "\(updated.name) -\(String(format: "%.1f", actualG))g（自动扣豆）")
        showToast("已自动扣豆 -\(String(format: "%.1f", actualG))g · \(updated.name)（余 \(Int(updated.remainingGrams))g）")
    }

    func applyBeanSelectionIntelligence(_ b: BeanBatch) {
        var chosenCurve: BrewProfile = selectedProfile
        if let cidStr = b.defaultCurveIdString, let cid = UUID(uuidString: cidStr),
           let bound = allProfiles.first(where: { $0.id == cid }) {
            selectedProfileID = bound.id
            chosenCurve = bound
        }
        let candidates = shots.filter { !$0.isMock && $0.beanName == b.name }
        for shot in candidates.prefix(6) {
            if let advice = DialInAdvisor.advice(tags: shot.tasteTags, notes: shot.notes, shot: shot, baseTempC: chosenCurve.brewTempC) {
                pendingDialInPrompt = DialInPromptItem(beanID: b.id, beanName: b.name, advice: advice,
                                                       baseTempC: Double(chosenCurve.brewTempC), targetProfileID: chosenCurve.id)
                return
            }
        }
    }

    func acceptDialInPrompt(_ prompt: DialInPromptItem) {
        pendingDialInPrompt = nil
        let base = allProfiles.first(where: { $0.id == prompt.targetProfileID }) ?? selectedProfile
        let adj = DialInAdvisor.adjustedProfile(base: base, advice: prompt.advice)
        if !userProfiles.contains(where: { $0.id == adj.id }) {
            userProfiles.insert(adj, at: 0)
        }
        selectedProfileID = adj.id
        openExtraction(profile: adj)
    }


    /// 萃取工作台「秤读数 g」显示的克重：本杯净液重（已扣本杯自动归零点）。
    /// 刚停萃时保留本杯成绩不抹零，下一次开始萃取时自动归零。
    func currentBrewDisplayWeight() -> (hasFresh: Bool, weight: Double) {
        let snap = currentScaleSnapshot()
        guard snap.hasFresh else { return (false, 0) }
        return (true, max(0, snap.weight - brewDisplayScaleOffsetG))
    }

    /// 开萃前自动去皮归零：蓝牙直连秤优先硬件去皮（失败也软件兜底）；机身桥接秤记录当前读数作软件零点。
    func prepareScaleZeroBeforeBrew() async {
        if Date().timeIntervalSince(scaleZeroPresetAt) < 1.5 { return }
        let rawNow = currentCupScaleWeight()
        if scale.isConnected {
            _ = await scale.tare()
            brewDisplayScaleOffsetG = scale.weightG
        } else {
            brewDisplayScaleOffsetG = rawNow
        }
        scaleZeroPresetAt = Date()
        autoStopGuardZeroWeightG = brewDisplayScaleOffsetG
        autoStopGuardZeroValid = true
        // 每次开新萃显式复位自停基准：本杯从 0 起算，绝不沿用上一杯累计读数
        autoStopWeightIntegrator.reset()
        autoStopGuardZeroWeightG = brewDisplayScaleOffsetG
        autoStopGuardZeroValid = true
        autoStopLastGuardRawG = currentCupScaleWeight()
        volStopBaseRawMl = nil; volStopOffsetMl = 0; volStopPrevRawMl = 0
        volumeAutoStopLatched = false
        autoStopGuardLatched = false
    }

    /// UI 手动切换「到液重自动停」：手动关闭仅在本次秤连接期间记住，秤断开后重连自动恢复默认开启
    func setFreeAutoStopEnabledByUser(_ on: Bool) {
        freeAutoStopEnabled = on
        autoStopUserDisabledInScaleSession = !on
    }

    /// 独立到液重自动停守护（每 200ms 全局 tick 最前部执行，不受 trackerActive / clPhase / session 重建提前 return 影响）：
    /// - 开关默认开启；连秤上升沿自动恢复默认勾选（本轮手动关过则不强行改回）；触发停泵不关闭开关；
    /// - 用独立锁存防同一次出水重复停泵，停稳 ≥2s 或去皮/换杯净重 < 3g 自动解锁供下一杯；
    /// - 秤短暂不新鲜只跳过当帧按重并限频提醒，绝不悄悄把开关关掉；独立净重零点不随 tracker 会话重建而漂移。
    private func tickAutoStopGuard(now: Date) {
        let hasBridge = !scale.isConnected && (isBridgeScalePresent() || machine.isMockMode)
        let snap = currentScaleSnapshot(bridgePresent: hasBridge)
        let scaleConnectedNow = scale.isConnected || (hasBridge && machine.isConnected)

        if scaleConnectedNow {
            autoStopScaleDisconnectedTicks = 0
            if !autoStopScaleConnectedPrev {
                autoStopScaleConnectedPrev = true
                if !autoStopUserDisabledInScaleSession && !freeAutoStopEnabled {
                    freeAutoStopEnabled = true
                }
            }
        } else {
            autoStopScaleDisconnectedTicks += 1
            if autoStopScaleDisconnectedTicks >= 15 {
                autoStopScaleConnectedPrev = false
                autoStopUserDisabledInScaleSession = false
            }
        }

        let _newBridgeLink = hasBridge || (machine.isConnected && (machine.connectedScaleName?.isEmpty == false))
        if bridgeScaleLinkActive != _newBridgeLink { bridgeScaleLinkActive = _newBridgeLink }
        guard (machine.isConnected || machine.isMockMode), machine.isReady || machine.isMockMode else { return }
        let mStatus = machine.runStatus
        let inPumpNow = mStatus == .freeVariable || mStatus == .profile || mStatus == .manual || machine.isFreeModeTransitioning || machine.litaFreeSessionLive || machine.isHostCurveActive
        autoStopGuardIdleTicks = inPumpNow ? 0 : (autoStopGuardIdleTicks + 1)

        let rawGuardInput = scale.isConnected ? snap.weight : rawBridgeWeightG()
        // 自停积分器仅作去皮/偏载参考；实际自停判重与秤屏/大字统一用「本杯锁定零点 + 实时秤净读数」，杜绝积分器吞液造成的读数差。
        _ = autoStopWeightIntegrator.update(nowS: now.timeIntervalSince1970, inPumpState: inPumpNow, hasFreshScale: snap.hasFresh, rawScaleG: rawGuardInput)
        if !inPumpNow {
            if autoStopNonPumpSinceS == nil { autoStopNonPumpSinceS = now.timeIntervalSince1970 }
            if let t0 = autoStopNonPumpSinceS, now.timeIntervalSince1970 - t0 >= 8.0 {
                autoStopGuardZeroValid = false
            }
            // 非泵态短停泵 <6s（切维度重启间隙）保持注水量基线连续；超 6s 视为本杯结束，清基线供下一杯重采
            if volStopNonPumpSinceS == nil { volStopNonPumpSinceS = now.timeIntervalSince1970 }
            volStopPrevRawMl = machine.telemetry.volumeMl
            if let tv = volStopNonPumpSinceS, now.timeIntervalSince1970 - tv >= 6.0 {
                volStopBaseRawMl = nil; volStopOffsetMl = 0
            }
        } else {
            autoStopNonPumpSinceS = nil
            volStopNonPumpSinceS = nil
        }
        let netGuardRawG: Double
        if snap.hasFresh {
            if inPumpNow && !autoStopGuardZeroValid {
                // 锁定本杯自停零点：刚做过开萃去皮（10s 内）用去皮基准，否则以当前秤净读数为本杯零点
                let z = Date().timeIntervalSince(scaleZeroPresetAt) <= 10.0 ? brewDisplayScaleOffsetG : rawGuardInput
                autoStopGuardZeroWeightG = z
                autoStopGuardZeroValid = true
                autoStopLastGuardRawG = rawGuardInput
            }
            if inPumpNow, autoStopGuardZeroValid, let prevRaw = autoStopLastGuardRawG, rawGuardInput - prevRaw < -3.0 {
                // 萃取途中用户手动按秤硬件去皮：零点随之下移补偿，已萃净重不丢失
                autoStopGuardZeroWeightG += (rawGuardInput - prevRaw)
            }
            autoStopLastGuardRawG = rawGuardInput
            netGuardRawG = max(0.0, rawGuardInput - autoStopGuardZeroWeightG)
        } else {
            netGuardRawG = 0.0
        }

        if FreehandLiveLogic.shouldResetAutoStopLatch(
            latched: autoStopGuardLatched, inPumpState: inPumpNow, idleTicks: autoStopGuardIdleTicks,
            idleTicksNeeded: 10, hasFreshScale: snap.hasFresh,
            netWeightG: netGuardRawG) {
            autoStopGuardLatched = false
        }

        if !inPumpNow, autoStopGuardIdleTicks >= 10 { volumeAutoStopLatched = false }
        guard !isPerformingAutoFlush else { return }
        let clPh = closedLoop.phase
        if inPumpNow && (clPh == .extracting || clPh == .taring) { return }
        guard inPumpNow, !pourOverRunner.isRunning else { return }

        // 本杯累计机身注水量（处理 1411 中途清零与切维度 <6s 短停泵间隙连续累计）
        let rawV = machine.telemetry.volumeMl
        if volStopBaseRawMl == nil {
            volStopBaseRawMl = rawV; volStopPrevRawMl = rawV; volStopOffsetMl = 0; volStopNonPumpSinceS = nil
        } else {
            if rawV < volStopPrevRawMl - 3.0 { volStopOffsetMl += volStopPrevRawMl }
            volStopPrevRawMl = rawV
        }
        let netPumpedMl = max(0.0, rawV - (volStopBaseRawMl ?? rawV) + volStopOffsetMl)

        // ① 总注水量自动停：统一按当前曲线「总注水量 (mL)」开关（曲线级 totalWaterMl）执行，不再使用设置页全局回退
        let curveForVolStop = machine.activeHostProfile ?? (liveTrackerStartDate != nil ? (trackerProfile ?? selectedProfile) : selectedProfile)
        if let curveWaterTarget = curveForVolStop.totalWaterMl,
           curveWaterTarget.isFinite, curveWaterTarget >= 20.0, curveWaterTarget <= 300.0,
           !volumeAutoStopLatched {
            let targetMl = curveWaterTarget
            let flowEst = max(0.0, machine.estimatedFlowMlS)
            let leadMl = min(4.0, flowEst * 0.45)
            if netPumpedMl >= max(10.0, targetMl - leadMl) {
                volumeAutoStopLatched = true
                requestSafetyAutoStop(reason: String(format: "已达曲线总注水量目标 %dmL（本杯净注水 %.1fmL），已自动停泵（开关保持开启）", Int(targetMl.rounded()), netPumpedMl))
                return
            }
        }

        // ② 到液重自动停（默认开启、勾选保持）：覆盖手滑、自由会话、手动定压、原生曲线与托管曲线，手冲 runner 除外。
        guard freeAutoStopEnabled, !autoStopGuardLatched else { return }
        if !snap.hasFresh {
            autoStopScaleLossTicks += 1
            if autoStopScaleLossTicks >= 25, now.timeIntervalSince(autoStopLastLossToastAt) >= 20 {
                autoStopLastLossToastAt = now
                showToast("电子秤读数中断超 5 秒，自动停萃暂未触发（开关保持开启，恢复读数后自动继续保护），请留意杯量")
            }
            return
        }
        autoStopScaleLossTicks = 0
        let netW = netGuardRawG
        let adv = effectiveWeightLeadG()
        if netW > 3.0 && WeightTargetLead.isReached(netWeightG: netW, targetG: freeAutoStopWeightG, preDripG: 0, advanceG: adv) {
            autoStopGuardLatched = true
            let targetStr = String(format: "%.0f", freeAutoStopWeightG)
            let wStr = String(format: "%.1f", netW)
            requestSafetyAutoStop(reason: "已达目标液重 \(targetStr)g（秤净重 \(wStr)g 提前触发，含停泵余液补偿），已自动停泵（自动停保持开启）")
        }
    }

    private func currentCupScaleWeight() -> Double {
        currentScaleSnapshot().weight
    }

    private func startGlobalShotTracker() {
        trackerTask?.cancel()
        trackerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // 萃取泵运行期 100ms 检查一次自停/保护，待机 200ms 省电，降低判定平均滞后
                let brewBusy = (self?.machine.runStatus ?? .idle) != .idle
                try? await Task.sleep(nanoseconds: brewBusy ? 100_000_000 : 200_000_000)
                self?.tickGlobalShotTracker()
            }
        }
    }

    private func tickGlobalShotTracker() {
        let st = machine.runStatus
        let brewLike = st == .profile || st == .manual || st == .freeVariable || machine.isFreeModeTransitioning || machine.litaFreeSessionLive
        let wantKeepScreenOn = settings.keepScreenOnDuringBrew && (brewLike || trackerActive)
        if UIApplication.shared.isIdleTimerDisabled != wantKeepScreenOn {
            UIApplication.shared.isIdleTimerDisabled = wantKeepScreenOn
        }

        tickAutoFlushStateMachine()
        // 5b 时序修复：在进入自停守护前先完成新杯零点与注水量基线锁定，消除「先用上一杯旧零点判第一拍」窗口
        do {
            let mSt = machine.runStatus
            let brewNow = mSt == .profile || mSt == .manual || mSt == .freeVariable || machine.isFreeModeTransitioning || machine.litaFreeSessionLive
            let allowSplitNow = (trackerForceFreshStart && (trackerNonBrewTicks > 0 || mSt == .idle || mSt == .unknown)) ||
                BrewSessionClockPolicy.shouldSplitForNonBrewGap(nonBrewTicks: trackerNonBrewTicks, isTransitioning: machine.isFreeModeTransitioning)
            let clPh0 = closedLoop.phase
            if !isPerformingAutoFlush, clPh0 != .extracting, clPh0 != .taring,
               BrewSessionClockPolicy.shouldStartNewSession(inBrewMode: brewNow, trackerActive: trackerActive, forceFreshStart: allowSplitNow) {
                let curW0 = currentCupScaleWeight()
                if Date().timeIntervalSince(scaleZeroPresetAt) > 10.0 { brewDisplayScaleOffsetG = curW0 }
                autoStopGuardZeroWeightG = brewDisplayScaleOffsetG
                autoStopGuardZeroValid = true
                autoStopLastGuardRawG = curW0
                volStopBaseRawMl = machine.telemetry.volumeMl
                volStopPrevRawMl = machine.telemetry.volumeMl
                volStopOffsetMl = 0
                volStopNonPumpSinceS = nil
                volumeAutoStopLatched = false
                autoStopGuardLatched = false
            }
        }
        tickAutoStopGuard(now: Date())

        guard !isPerformingAutoFlush else {
            trackerActive = false
            return
        }

        guard machine.isConnected, machine.isReady else {
            if Date() < bleRecoveryWindowUntil {
                if trackerActive {
                    trackerStart = trackerStart.addingTimeInterval(0.2)
                    liveTrackerStartDate = trackerStart
                    trackerLastSampleDate = Date()
                }
                return
            }
            if trackerActive {
                // 萃取途中断连：保留半截历史 + 声光告警提醒立即按机身键，绝不静默丢弃假装没事
                if trackerSamples.count >= 10 {
                    persistTrackerShot(finishSuffix: "（蓝牙断连中断）")
                    recordEvent("shot.interrupted", "萃取中蓝牙断开，已保存断点前记录")
                    Task { @MainActor in
                        for _ in 0..<3 {
                            AudioServicesPlaySystemSound(1005)
                            try? await Task.sleep(nanoseconds: 420_000_000)
                        }
                    }
                    showToast("警告：萃取中蓝牙连接断开！已保存当前记录。App 无法远程停泵，请立即按机身停止键！")
                } else {
                    trackerActive = false
                }
            }
            return
        }

        let clPhase = closedLoop.phase
        if clPhase == .extracting || clPhase == .taring {
            if trackerActive { trackerActive = false }
            if clPhase == .extracting { liveCurveSamples = closedLoop.liveSamples }
            return
        }

        let mStatus = machine.runStatus
        let inBrewMode = (mStatus == .profile || mStatus == .manual || mStatus == .freeVariable || machine.isFreeModeTransitioning || machine.litaFreeSessionLive)
        // 机身仍在连续运行时切手滑/接管不强制拆杯（避免一条完整萃取被拆成 2s 碎片 + 44s 手滑两条记录）；停机回 idle 后再启动才拆新杯
        let allowForcedSplit = (trackerForceFreshStart && (trackerNonBrewTicks > 0 || machine.runStatus == .idle || machine.runStatus == .unknown)) ||
            BrewSessionClockPolicy.shouldSplitForNonBrewGap(nonBrewTicks: trackerNonBrewTicks, isTransitioning: machine.isFreeModeTransitioning)
        let enteringNewBrewSession = BrewSessionClockPolicy.shouldStartNewSession(
            inBrewMode: inBrewMode, trackerActive: trackerActive, forceFreshStart: allowForcedSplit)

        if enteringNewBrewSession {
            // 真正的新一杯才重置计时零点与曲线：短停泵/状态位抖动不再触发此分支，彻底根治计时乱跳与曲线清掉重画
            if trackerActive && trackerSamples.count >= 3 {
                persistTrackerShot(finishSuffix: nil)
            }
            trackerActive = true
            trackerSamples.removeAll()
            trackerStart = Date()
            // 开萃瞬间锁定本杯用豆与设定粉量：哪怕萃取中途切换豆子/曲线，结算也只扣这一杯实际用的豆与粉量
            let lockRes = DefaultBeanPolicy.resolve(
                activeID: settings.activeBeanIDString,
                defaultID: settings.defaultBeanIDString,
                skipDefaultNextShot: settings.skipDefaultBeanNextShot,
                validIDs: Set(beanBatches.map { $0.id.uuidString })
            )
            brewLockedBeanIDString = lockRes.beanID
            let lockedBeanForDose = beanBatches.first(where: { $0.id.uuidString == lockRes.beanID })
            brewLockedDoseG = settings.preparedDoseG >= 3 ? settings.preparedDoseG : (lockedBeanForDose?.doseGrams ?? 18)
            liveTrackerStartDate = trackerStart
            trackerForceFreshStart = false
            lastTrackerCupWeightG = 0
            trackerIdleTicks = 0
            let curW = currentCupScaleWeight()
            if Date().timeIntervalSince(scaleZeroPresetAt) <= 10.0 {
                // 开萃前已完成自动去皮归零，沿用同一零点，不漏计开泵初段液重
                trackerBaselineWeight = brewDisplayScaleOffsetG
            } else {
                // 机身键/预设等其它入口启动：同样以开萃时刻读数为基准自动归零
                brewDisplayScaleOffsetG = curW
                trackerBaselineWeight = curW
            }
            // 新一杯同步锁定自停零点与注水量基准（与屏幕大字口径一致，防止快萃两杯串零点）
            autoStopGuardZeroWeightG = brewDisplayScaleOffsetG
            autoStopGuardZeroValid = true
            autoStopLastGuardRawG = curW
            volStopBaseRawMl = machine.telemetry.volumeMl
            volStopPrevRawMl = machine.telemetry.volumeMl
            volStopOffsetMl = 0
            volStopNonPumpSinceS = nil
            scaleZeroPresetAt = .distantPast
            lastLiveCurvePublishAt = .distantPast
            liveCurveSamples = []
            trackerLastSampleDate = Date()
            trackerNonBrewTicks = 0
            trackerProfile = machine.activeHostProfile ?? machine.uploadedWorkingProfile ?? selectedProfile
            trackerPeakP = 0
            trackerVolumeOffsetMl = 0
            trackerLastRawVolumeMl = machine.telemetry.volumeMl
            trackerHadFreeHand = ((mStatus == .freeVariable || machine.litaFreeSessionLive) && !machine.isHostCurveActive)
            trackerLastFreeMode = machine.freeSessionMode
            trackerScaleLossTicks = 0
            scaleFlowEstimator.reset()
            trackerFlowUsesScale = scale.isConnected || isBridgeScalePresent() || machine.isMockMode
            trackerBaselineCompMl = nil
            trackerMaxScaleWeightG = 0
            trackerMaxNetPumpedMl = 0
            trackerCurveLedStart = (mStatus == .profile || machine.isHostCurveActive)
        }
        trackerWasInBrewMode = inBrewMode

        if !inBrewMode {
            // 非萃取宽限期（5s / 25 拍）：切变压变流停泵泄压、预浸停顿、状态位短暂掉出运行态都不拆杯、不清曲线、不重置计时；
            // 宽限内继续落入下方公共采样段追加连续样本，满 25 拍确认真正停机后才归档复位。
            guard trackerActive else { return }
            trackerNonBrewTicks = BrewSessionClockPolicy.nextNonBrewTicks(
                current: trackerNonBrewTicks, isTransitioning: machine.isFreeModeTransitioning)
            if BrewSessionClockPolicy.shouldArchiveOnNonBrew(
                nonBrewTicks: trackerNonBrewTicks, isTransitioning: machine.isFreeModeTransitioning) {
                finalizeLiveTrackerSessionNow()
                return
            }
        } else {
            trackerNonBrewTicks = 0
        }

        guard trackerActive else { return }

        let t = machine.telemetry
        let elapsed = Date().timeIntervalSince(trackerStart)
        let scaleSnap = currentScaleSnapshot()
        // 基线只在秤有新鲜读数时扣除；无秤时净重恒为 0，绝不拿机身恒 0 冒充秤读数触发逻辑
        if scaleSnap.hasFresh, elapsed <= 15.0 {
            let nowD = Date()
            let prev = scaleJumpHistory.last
            scaleJumpHistory.append((nowD, scaleSnap.weight))
            if scaleJumpHistory.count > 12 { scaleJumpHistory.removeFirst(scaleJumpHistory.count - 12) }
            if nowD.timeIntervalSince(lastAutoCupTareAt) > 2.0, let p = prev,
               ScaleAutoTareLogic.shouldAutoZeroForCupPlacement(prevWeight: p.weight, prevAt: p.date, currentWeight: scaleSnap.weight, currentAt: nowD, brewStartAt: trackerStart) {
                let preJumpNet = p.weight - trackerBaselineWeight
                if preJumpNet < 12.0 {
                    lastAutoCupTareAt = nowD
                    applySoftwareZeroOffset(scaleSnap.weight)
                    showToast("检测到刚放置杯子，已自动补去皮归零")
                }
            }
        }
        let w: Double
        if scaleSnap.hasFresh {
            w = scale.isConnected ? max(0, scaleSnap.weight - trackerBaselineWeight) : max(0, autoStopWeightIntegrator.currentNetG())
            lastTrackerCupWeightG = w
        } else {
            // 秤短暂不新鲜时沿用本杯最近有效净重，避免秤重曲线掉崖归 0（液重跳段引擎本身仍严格查 scaleFresh）
            w = lastTrackerCupWeightG
        }
        let vc = FreehandLiveLogic.volumeCompensation(rawVolume: t.volumeMl, previousRawVolume: trackerLastRawVolumeMl, currentOffset: trackerVolumeOffsetMl)
        trackerVolumeOffsetMl = vc.offset
        trackerLastRawVolumeMl = t.volumeMl
        if machine.isHostCurveActive, let hp = machine.activeHostProfile {
            trackerProfile = hp
        }
        if (mStatus == .freeVariable || machine.litaFreeSessionLive) && !machine.isHostCurveActive {
            trackerHadFreeHand = true
            trackerLastFreeMode = machine.freeSessionMode
        }
        if trackerBaselineCompMl == nil { trackerBaselineCompMl = vc.compensated }
        let netPumpedMl = max(0, vc.compensated - (trackerBaselineCompMl ?? vc.compensated))
        trackerMaxNetPumpedMl = max(trackerMaxNetPumpedMl, netPumpedMl)
        if scaleSnap.hasFresh { trackerMaxScaleWeightG = max(trackerMaxScaleWeightG, w) }
        let sampledFlow = sampleLockedCupFlowMlS(usesScale: trackerFlowUsesScale)
        trackerSamples.append(BrewSample(seq: trackerSamples.count, time: elapsed, machineTime: t.elapsedSeconds,
                                         pressure: t.pressureBar, flow: sampledFlow, weight: w, volume: vc.compensated, temp: t.brewTempC,
                                         pumpFlow: max(0, machine.estimatedFlowMlS)))
        trackerLastSampleDate = Date()
        // 图表实时曲线发布限频到 5Hz（历史数组 trackerSamples 仍全量 10Hz 保留），避免 10Hz 全 App @Published 广播造成滑动卡顿
        let _nowPub = Date()
        if _nowPub.timeIntervalSince(lastLiveCurvePublishAt) >= 0.2 {
            lastLiveCurvePublishAt = _nowPub
            liveCurveSamples = trackerSamples
        }
        if liveTrackerStartDate != trackerStart { liveTrackerStartDate = trackerStart }
        trackerPeakP = max(trackerPeakP, t.pressureBar)

        // 手滑到液重自动停萃已上移至 tickAutoStopGuard 独立守护（开关默认开启、触发后不关闭、秤短断不关开关）。

        // 运行中全局压力安全硬上限实时保护：任何模式（原生曲线/手动/手滑/托管）实测压力持续超硬上限 1.0s 立即安全停泵，
        // 杜绝「设 10 bar / 硬上限 10.5 bar，实测压力冲到 12~13 bar」无人干预的情况。
        if !machine.isMockMode, inBrewMode || mStatus == .profile || mStatus == .manual || machine.litaFreeSessionLive {
            let hardLimit = max(4.0, settings.maxAutoPressure)
            if t.pressureBar.isFinite && t.pressureBar > hardLimit + 0.8 {
                if overPressureSince == nil { overPressureSince = Date() }
                if let s = overPressureSince, Date().timeIntervalSince(s) >= 1.0 {
                    overPressureSince = nil
                    requestSafetyAutoStop(reason: String(format: "实测压力 %.1f bar 超出压力安全上限 %.1f bar，已自动停泵保护", t.pressureBar, hardLimit))
                }
            } else {
                overPressureSince = nil
            }
        } else {
            overPressureSince = nil
        }

        // 分段曲线 App 侧保护（原生曲线 + 托管限幅曲线同享）：有秤按重双保险；无新鲜秤用泵水量上限保险丝防超萃
        // 注：LITA 自由手滑若状态线圈报 .profile，litaFreeSessionLive 为 true 时不套用旧曲线的墙钟/液重停止，而由手滑开关与机身安全控制。
        // LITA 曲线模式下机身状态位可能报 .profile/.manual/.freeVariable：只要不是 App 自由手滑会话，曲线液重到重提前停泵同样生效
        if (inBrewMode || machine.isHostCurveActive) && (mStatus == .profile || machine.isHostCurveActive || (machine.machineModel.isLita && (mStatus == .manual || mStatus == .freeVariable))) && elapsed > 2.0 && !machine.litaFreeSessionLive {
            let tp = machine.isHostCurveActive ? (machine.activeHostProfile ?? trackerProfile) : trackerProfile
            if let tp = tp, tp.finishKind == .weight, tp.finishValue > 0, scaleSnap.hasFresh, !trackerHadFreeHand {
                if WeightTargetLead.isReached(netWeightG: w, targetG: tp.finishValue, preDripG: settings.preDripCompensation, advanceG: effectiveWeightLeadG()) {
                    requestSafetyAutoStop(reason: "已达目标液重 \(Int((tp.finishValue).rounded()))g（含停泵延迟提前补偿，App 辅助停泵）")
                }
            }
            if !scaleSnap.hasFresh, settings.volumeCeilingMl > 20 {
                // 无新鲜秤读数时的泵水量保险丝：液重目标曲线按目标液重折算合理泵水余量（如 36g 液重对应约 88mL 泵水），
                // 取用户全局上限与该折算值的较小者，避免秤断开时一路出到 160mL 严重过萃；绝不用泵水上限代替有秤时的克重自停。
                let fuseMl = tp?.finishKind == .weight && (tp?.finishValue ?? 0) > 0
                    ? min(settings.volumeCeilingMl, max(45.0, (tp?.finishValue ?? 36) * 2.1 + 12.0))
                    : settings.volumeCeilingMl
                if netPumpedMl >= fuseMl {
                    requestSafetyAutoStop(reason: "未检测到新鲜电子秤，已达无秤保护泵水量上限 \(Int(fuseMl))mL，已自动停泵")
                }
            }
            if machine.isHostCurveActive, let tp = tp, tp.finishKind == .volume, tp.finishValue > 0, netPumpedMl >= tp.finishValue {
                requestSafetyAutoStop(reason: "已达目标泵水量 \(Int(tp.finishValue))mL，自动停泵（App 保险丝）")
                return
            }
            if let tp = tp, !tp.usesRecordingCurve {
                let wallLimit = tp.requiresStageWeightStepper
                    ? StageWeightStepper.recommendedWallTimeoutS(for: tp)
                    : min(200.0, max(45.0, Double(tp.plannedWallDuration) + 25.0))
                if elapsed > wallLimit {
                    requestSafetyAutoStop(reason: "萃取墙钟超出安全上限，已自动停泵")
                }
            }
        }

    }

    /// 用户在 App 内主动点击「开始萃取/开始自由手滑」前调用：标记下一拍开新曲线会话。
    /// 若当前机身尚未进入萃取态，先清空上一张预览并挂起标记，等 tracker 第一拍真正看到 inBrewMode 时再统一锚定 trackerStart，
    /// 避免在异步下发曲线/开泵确认的 1–3 秒里提前把计时起点往前拉。
    func prepareFreshLiveCurveForNextBrew() {
        trackerForceFreshStart = true
        let mStatus = machine.runStatus
        let inBrewNow = (mStatus == .profile || mStatus == .manual || mStatus == .freeVariable || machine.isFreeModeTransitioning || machine.litaFreeSessionLive)
        if !inBrewNow {
            trackerActive = false
            trackerSamples.removeAll()
            lastLiveCurvePublishAt = .distantPast
            liveCurveSamples = []
            liveTrackerStartDate = nil
            lastTrackerCupWeightG = 0
            trackerNonBrewTicks = 0
        }
    }

    /// 立即收尾当前 tracker 会话（确认停机后调用）：保留已采样本在 liveCurveSamples 供大屏复盘，并同步写入历史。
    /// 幂等：若 tracker 已停止/已归档则为空操作。
    func finalizeLiveTrackerSessionNow() {
        guard trackerActive else { return }
        if trackerSamples.count >= 3 {
            liveCurveSamples = trackerSamples
            persistTrackerShot(finishSuffix: nil)
        } else {
            trackerActive = false
            trackerSamples.removeAll()
            trackerNonBrewTicks = 0
        }
    }

    private func cleanHistoryBeanName() -> String {
        let raw = (preparedBean?.name ?? settings.beanInput.beanName).trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw.isEmpty || raw == "当前咖啡豆") ? "未指定豆" : raw
    }

    private func persistTrackerShot(finishSuffix: String?) {
        guard trackerActive || !trackerSamples.isEmpty else { return }
        trackerActive = false
        trackerNonBrewTicks = 0
        let mStatus = machine.runStatus
        let t = machine.telemetry
        // 历史记录的时长/结束时刻对齐曲线最后一个采样点，不把停机后等待归档的几秒空档算进杯时长
        let elapsed = trackerSamples.last?.time ?? max(0, Date().timeIntervalSince(trackerStart))
        let duration = (elapsed * 10).rounded() / 10
        // 过滤极短碎片与空跑假启动（泵从未出水且未出压），不进历史库
        if duration < 3.0 || (trackerPeakP < 0.5 && trackerMaxNetPumpedMl < 5.0 && trackerMaxScaleWeightG < 3.0) {
            machine.log("跳过未出水/极短空跑历史归档（时长 \(String(format: "%.1f", duration))s，峰值 \(String(format: "%.1f", trackerPeakP))bar）")
            trackerSamples.removeAll()
            return
        }
        let scaleSnap = currentScaleSnapshot()
        let liveNetW = scaleSnap.hasFresh ? max(0, scaleSnap.weight - trackerBaselineWeight) : 0
        // 归档时用户常已端走杯子，秤实时值已归 0：必须取本杯采样历史峰值与实时值的最大者，绝不被 0 覆盖！
        let sampledPeakW = trackerSamples.map { $0.weight }.max() ?? 0
        let scaleYield = max(trackerMaxScaleWeightG, max(liveNetW, sampledPeakW))
        let yieldIsEst = scaleYield < 0.5
        let yield = (yieldIsEst ? trackerMaxNetPumpedMl : scaleYield).rounded()
        let pressures = trackerSamples.map { $0.pressure }
        let avgP = pressures.isEmpty ? trackerPeakP : pressures.reduce(0, +) / Double(pressures.count)
        let p = trackerProfile ?? selectedProfile
        var name = (mStatus == .manual && !trackerHadFreeHand) ? "手动萃取" : p.name
        var snapshot = p
        if trackerHadFreeHand {
            let baseHandName = trackerLastFreeMode == .pressure ? "自由手滑变压" : "自由手滑变流"
            name = trackerCurveLedStart ? "\(p.name) · 手滑接管" : baseHandName
            let brewC: Int = t.brewTempC > 1 ? Int(t.brewTempC.rounded()) : machine.config.brewTempTarget
            let rawPts = trackerSamples.map { FreeCurvePoint(tMs: Int(($0.time * 1000).rounded()), pressure: $0.pressure, flow: $0.flow, volumeMl: $0.volume, weightG: $0.weight) }
            let rec = FreeCurveRecording(mode: trackerLastFreeMode, points: rawPts)
            if let built = FreeCurveLosslessBuilder.build(recording: rec, brewTempC: brewC, name: baseHandName) {
                snapshot = built
            } else if let compressed = FreehandRecordingCompressor.compress(samples: trackerSamples.map { FreehandSample(t: $0.time, pressure: $0.pressure, flow: $0.flow) }, mode: trackerLastFreeMode, brewTempC: brewC, name: baseHandName) {
                snapshot = compressed
            }
        }
        if let suffix = finishSuffix { name += suffix }
        var shot = ShotRecord(startedAt: trackerStart, endedAt: trackerStart.addingTimeInterval(max(0.1, duration)), profileId: snapshot.id, profileName: name,
                              profileSnapshot: snapshot, beanName: cleanHistoryBeanName(),
                              doseG: preparedBean != nil ? settings.preparedDoseG : settings.beanInput.doseG,
                              targetYieldG: snapshot.finishKind == .weight ? snapshot.finishValue : 0,
                              measuredYieldG: yield, durationS: max(0.1, duration), peakPressure: trackerPeakP,
                              avgPressure: avgP, peakFlow: trackerSamples.map { $0.flow }.max() ?? 0,
                              samples: trackerSamples, isMock: machine.isMockMode,
                              flowIsScaleMeasured: trackerFlowUsesScale, yieldIsPumpedEstimate: yieldIsEst)
        if let ctx = pourOverLogContext {
            let ctxEnd = ctx.endedAt
            let withinTime = (ctxEnd == nil || Date().timeIntervalSince(ctxEnd!) < 6.0) && trackerStart >= ctx.startedAt.addingTimeInterval(-5)
            if withinTime {
                shot.profileName = ctx.profile.name
                shot.profileId = ctx.profile.id
                shot.profileSnapshot = ctx.profile
                shot.doseG = ctx.doseG
                shot.targetYieldG = Double(ctx.profile.stages.reduce(0.0) { $0 + ($1.targetWaterMl ?? 0) })
                if ctxEnd != nil { pourOverLogContext = nil }
            }
        }
        addShot(shot)
        recordEvent(finishSuffix == nil ? "shot.completed" : "shot.interrupted", "\(shot.profileName) · \(String(format: "%.1f", shot.measuredYieldG))g")
        trackerSamples.removeAll()
    }

    /// 停泵失败显著反馈：报警音 + Toast + 日志，任何 UI/服务层都不允许静默吞掉停机失败。
    func notifyStopFailure(_ message: String) {
        AudioServicesPlaySystemSound(1005)
        machine.log("停泵告警：\(message)")
        showToast(message)
    }

    func requestSafetyAutoStop(reason: String) {
        if trackerStopInFlight { return }
        if Date().timeIntervalSince(trackerLastAutoStopAt) < 3.0 { return }
        trackerStopInFlight = true
        trackerLastAutoStopAt = Date()
        showToast(reason)
        Task { @MainActor [weak self] in
            guard let self else { return }
            var stopped = false
            var lastErr = ""
            // LITA 的 stopBrewing 内部已包含落地观察与受控脉冲；DATA 的 stopBrewing 内部也有 1.8s 同通道脉冲冷却与同任务合并。
            // 外层绝不把「被并发停止合并/接管」的 .cancelled 误判为停泵失败（不弹报警、不计失败、不重发），只对真实失败做有限次复核。
            let isLitaReal = self.machine.machineModel.isLita && !self.machine.isMockMode
            let maxRealFailures = isLitaReal ? 1 : 2
            var realFailures = 0
            var rounds = 0
            while realFailures < maxRealFailures && rounds < 6 {
                rounds += 1
                if Task.isCancelled { break }
                do {
                    try await self.machine.stopBrewing()
                    stopped = true
                    break
                } catch {
                    if Task.isCancelled { break }
                    var isCancel = error is CancellationError
                    if let me = error as? ModbusProtocolError, case .cancelled = me { isCancel = true }
                    if isCancel {
                        self.machine.log("自动停泵请求并入进行中的停止（非失败），继续核验停泵结果")
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        continue
                    }
                    realFailures += 1
                    lastErr = error.localizedDescription
                    if !isLitaReal && realFailures < maxRealFailures {
                        AudioServicesPlaySystemSound(1005)
                        self.showToast("自动停泵指令未确认（第 \(realFailures) 次），正在复核！若仍出水请按机身停止键！")
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            }
            if stopped {
                self.machine.log("安全自动停泵已确认：\(reason)")
            } else {
                AudioServicesPlaySystemSound(1005)
                self.showToast(isLitaReal ? "停泵指令未确认（\(lastErr)），请立即按咖啡机机身停止键！" : "自动停泵连续复核仍未确认：\(lastErr)。请立即按咖啡机机身停止键！")
                self.machine.log("自动停泵未确认：\(reason) · \(lastErr)")
            }
            self.trackerStopInFlight = false
        }
    }

    private func setAutoFlushCountdown(_ value: Int?) {
        // @Published 赋相同值也会发 objectWillChange；必须判等后再写，避免空闲时每 0.2s 触发全 App 重绘
        if autoFlushCountdownRemaining != value {
            autoFlushCountdownRemaining = value
        }
    }

    func cancelAutoFlushCountdown() {
        autoFlushDeadline = nil
        setAutoFlushCountdown(nil)
    }

    private func tickAutoFlushStateMachine() {
        // 倒计时显示精度为整秒，内部判定降到每 0.5s 一次即可；配合判等写入保证空闲时 0 次无效广播
        let now = Date()
        guard now.timeIntervalSince(lastAutoFlushEvalAt) >= 0.5 else { return }
        lastAutoFlushEvalAt = now

        guard settings.autoFlushEnabled, machine.isConnected, machine.isReady, !machine.isMockMode, !machine.machineModel.isLita else {
            autoFlushDeadline = nil
            setAutoFlushCountdown(nil)
            autoFlushWasBrewing = false
            autoFlushBrewStartAt = nil
            autoFlushSuppressUntilIdle = false
            return
        }
        if isPerformingAutoFlush || machine.isFreeModeTransitioning { return }
        let st = machine.runStatus
        if st == .profile || st == .manual || st == .freeVariable {
            if closedLoop.phase == .extracting || closedLoop.phase == .taring { autoFlushSuppressUntilIdle = true }
            autoFlushDeadline = nil
            setAutoFlushCountdown(nil)
            if !autoFlushWasBrewing {
                autoFlushWasBrewing = true
                autoFlushBrewStartAt = Date()
            }
        } else if st == .idle {
            if autoFlushWasBrewing {
                let dur = now.timeIntervalSince(autoFlushBrewStartAt ?? now)
                autoFlushWasBrewing = false
                autoFlushBrewStartAt = nil
                let canTrigger = !autoFlushSuppressUntilIdle && dur >= 5.0 && machine.effectiveErrorCode == 0 && closedLoop.phase != .extracting
                autoFlushSuppressUntilIdle = false
                if canTrigger {
                    let delay = min(15, max(3, settings.autoFlushDelayS))
                    autoFlushDeadline = now.addingTimeInterval(Double(delay))
                    setAutoFlushCountdown(delay)
                }
            } else if let deadline = autoFlushDeadline {
                if machine.effectiveErrorCode != 0 || closedLoop.phase == .extracting {
                    cancelAutoFlushCountdown()
                    return
                }
                let rem = Int(ceil(deadline.timeIntervalSince(now)))
                if rem <= 0 {
                    cancelAutoFlushCountdown()
                    startAutoFlushNow()
                } else {
                    setAutoFlushCountdown(rem)
                }
            }
        } else {
            // .cleaning / .waterFlow / .unknown 期间不自动冲水
            autoFlushDeadline = nil
            setAutoFlushCountdown(nil)
            autoFlushWasBrewing = false
            autoFlushBrewStartAt = nil
        }
    }

    func startAutoFlushNow() {
        guard !isPerformingAutoFlush else { return }
        guard machine.isConnected, machine.isReady, machine.runStatus == .idle, machine.effectiveErrorCode == 0 else {
            showToast("机器当前不在待机或无连接，已取消本次自动冲水")
            return
        }
        autoFlushTask?.cancel()
        isPerformingAutoFlush = true
        autoFlushTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.machine.performLowPressureFlush(timeS: 4.0, pressureBar: 2.5)
                self.recordMaintenanceLog(kind: "autoFlush", timeS: 4.0, standbyS: 0, count: 1, note: "萃取后 4s / 2.5 bar 低压冲水，机身 M 键参数已恢复")
            } catch {
                self.showToast("自动冲水未执行：\(error.localizedDescription)")
            }
            self.isPerformingAutoFlush = false
            self.autoFlushWasBrewing = false
            self.autoFlushBrewStartAt = nil
            self.autoFlushSuppressUntilIdle = false
        }
    }

    // MARK: - 工具与 MCP 共享执行器

    func executeTool(name: String, argumentsJSON: String) async -> String {
        let argsData = Data(argumentsJSON.utf8)
        let args = (try? JSONSerialization.jsonObject(with: argsData) as? [String: Any]) ?? [:]

        switch name {
        case "get_machine_status":
            let obj: [String: Any] = [
                "connected": machine.isConnected, "ready": machine.isReady, "mockMode": machine.isMockMode,
                "deviceName": machine.connectedDeviceName, "runStatus": machine.runStatus.rawValue, "runStatusLabel": machine.runStatus.label,
                "brewTempC": r1(machine.telemetry.brewTempC), "targetBrewTempC": machine.config.brewTempTarget,
                "steamTempC": r1(machine.telemetry.steamTempC), "targetSteamTempC": machine.config.steamTempTarget,
                "brewBoilerEnabled": machine.config.brewBoilerEnabled, "steamBoilerEnabled": machine.config.steamBoilerEnabled,
                "pressureBar": r1(machine.telemetry.pressureBar), "flowMlS": r1(machine.telemetry.flowMlS),
                "pumpVolumeMl": machine.telemetry.volumeMl, "scaleWeightG": r1(machine.telemetry.weightG),
                "scale1415G": r1(machine.telemetry.weight1415G), "scale1412G": r1(machine.telemetry.weight1412G),
                "machineScaleConnected": machine.connectedScaleName as Any, "directScaleConnected": scale.isConnected,
                "directScaleWeightG": r1(scale.weightG), "errorCode": machine.telemetry.errorCode,
                "errorText": machine.telemetry.errorText as Any, "firmware": machine.firmwareVersion as Any,
                "profileFormat": machine.effectiveFormat.rawValue, "lastUploadSummary": machine.lastUploadSummary,
                "lastUploadVerified": machine.lastUploadVerified
            ]
            return dictString(obj)

        case "list_profiles":
            let arr: [[String: Any]] = allProfiles.prefix(50).map { p in
                [
                    "id": p.id.uuidString, "name": p.name, "roastTag": p.roastTag, "brewTempC": p.brewTempC,
                    "finishKind": p.finishKind.rawValue, "finishValue": p.finishValue, "stageCount": p.stages.count,
                    "isAI": p.isAI, "summary": p.stages.map { "\($0.label):\($0.priority.rawValue) \($0.duration)s" }.joined(separator: " -> ")
                ]
            }
            return arrayString(arr)

        case "get_profile_detail":
            let idStr = args["id"] as? String
            let found = idStr.flatMap(UUID.init).flatMap { id in allProfiles.first { $0.id == id } } ?? selectedProfile
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
            return String(data: (try? encoder.encode(found)) ?? Data(), encoding: .utf8) ?? "{}"

        case "get_shot_history":
            let limit = min(max((args["limit"] as? Int) ?? (Int(args["limit"] as? Double ?? 5)), 1), 20)
            let fmt = ISO8601DateFormatter()
            let arr: [[String: Any]] = shots.prefix(limit).map { s in
                [
                    "id": s.id.uuidString, "time": fmt.string(from: s.startedAt), "profile": s.profileName, "bean": s.beanName,
                    "doseG": s.doseG, "targetYieldG": s.targetYieldG, "measuredYieldG": s.measuredYieldG, "ratio": s.ratioText,
                    "durationS": s.durationS, "peakPressureBar": s.peakPressure, "avgPressureBar": s.avgPressure,
                    "peakFlowMlS": s.peakFlow, "tasteTags": s.tasteTags, "rating": s.rating, "notes": s.notes, "mock": s.isMock
                ]
            }
            return arrayString(arr)

        case "get_shot_curve":
            let idStr = args["id"] as? String
            let shot = idStr.flatMap(UUID.init).flatMap { id in shots.first { $0.id == id } } ?? shots.first
            guard let shot else { return "{\"samples\":[],\"message\":\"暂无历史萃取曲线\"}" }
            let maxPoints = min(max((args["maxPoints"] as? Int) ?? 60, 10), 200)
            let samples = downsample(shot.samples, limit: maxPoints)
            return arrayString(samples.map { s in
                ["time": r1(s.time), "pressureBar": r1(s.pressure), "flowMlS": (s.flow * 100).rounded() / 100,
                 "weightG": r1(s.weight), "tempC": r1(s.temp)]
            })

        case "propose_profile":
            do {
                guard let data = argumentsJSON.data(using: .utf8) else { throw ModbusProtocolError.invalidArgument("空 JSON") }
                let j = try JSONValue.parse(data)
                var p = try ProfileShareCodec.profile(from: j)
                let issues = ProfileCompiler.validationErrors(p)
                guard issues.isEmpty else {
                    return dictString(["ok": false, "validationIssues": issues, "hint": "请修正参数后再次调用 propose_profile"])
                }
                p.isAI = true
                let reason = (args["reason"] as? String) ?? (j["reason"]?.stringValue ?? "")
                let grind = (args["grindAdvice"] as? String) ?? (j["grindAdvice"]?.stringValue ?? "")
                let proposal = ProposedProfile(profile: p, reason: reason, grindAdvice: grind, source: "AI 工具提案")
                proposals.insert(proposal, at: 0)
                return dictString([
                    "ok": true, "proposalId": proposal.id.uuidString, "profileName": p.name,
                    "status": "已进入 App 待确认提案区。请在回复中说明曲线要点，并提示用户点提案卡片上的保存或下发按钮；不要声称已经写入咖啡机。"
                ])
            } catch {
                return dictString(["ok": false, "error": error.localizedDescription])
            }

        case "get_closed_loop_status":
            let cl = closedLoop
            let candidateSummary: [String: Any]? = cl.candidate.map { ["id": $0.id.uuidString, "name": $0.name, "temp": $0.brewTempC, "target": $0.finishValue, "stages": $0.stages.count] }
            var obj: [String: Any] = [
                "armed": cl.phase != .idle, "phase": cl.phase.rawValue, "autonomy": cl.autonomy.rawValue,
                "statusMessage": cl.statusMessage, "iteration": cl.currentIteration, "completedInBatch": cl.completedInBatch,
                "lastUploadVerified": machine.lastUploadVerified, "canStartBySafetyGates": SafetyGate.canStart(cl.checks)
            ]
            obj["candidate"] = candidateSummary ?? NSNull()
            return dictString(obj)

        default:
            return "{\"error\":\"不存在的工具：\(name)\"}"
        }
    }

    @discardableResult
    func testAIConnection() async -> String {
        guard !isActionBusy else { return "当前有任务执行中，请稍后再测试" }
        isActionBusy = true
        defer { isActionBusy = false }
        let providerName = settings.aiProviderShortTitle
        do {
            let reply = try await OpenAICompatibleClient.chat(apiKey: ai.getAPIKey(), baseURL: settings.aiBaseURL,
                                                               model: settings.aiModel, protocolKind: settings.aiProtocolKind,
                                                               initialMessages: [["role": "user", "content": "测试连接，请只回复四个字：连接正常。"]],
                                                               tools: nil, timeout: 30)
            let msg = "\(providerName) 连接成功：\(String(reply.prefix(40)))"
            showToast(msg)
            return msg
        } catch {
            let baseMsg = "\(providerName) 连接失败：\(error.localizedDescription)"
            let lower = baseMsg.lowercased()
            let extra: String = (lower.contains("does not exist") || lower.contains("http 404") || (lower.contains("404") && lower.contains("model")))
                ? "（模型或接入点无效：火山方舟模型名须填控制台「推理接入点 ID」即 ep- 开头那串 ID，且 Key 有该接入点权限；若想用 Kimi 官方接口，接口地址请填 https://api.moonshot.cn/v1 ，并填 Moonshot 的 API Key 与对应模型名）"
                : ""
            let msg = baseMsg + extra
            showToast(msg)
            return msg
        }
    }

    func requestAIReview(for shot: ShotRecord) async -> String? {
        do { return try await ai.reviewShot(shot) }
        catch { showToast("AI 复盘失败：\(error.localizedDescription)"); return nil }
    }

    /// 自动复盘唯一收敛点：尊重「萃取后自动复盘」开关，同一杯严格去重且跳过 mock/短样本，失败不写脏 aiReview。
    @discardableResult
    func requestAutoReviewIfNeeded(for shot: ShotRecord) async -> String? {
        guard settings.autoReviewAfterShot, ai.hasAPIKey, !shot.isMock, shot.samples.count >= 10 else { return nil }
        guard shot.aiReview.isEmpty else { return nil }
        guard !autoReviewAttemptedIDs.contains(shot.id), !reviewInFlightIDs.contains(shot.id) else { return nil }
        autoReviewAttemptedIDs.insert(shot.id)
        reviewInFlightIDs.insert(shot.id)
        defer { reviewInFlightIDs.remove(shot.id) }
        do {
            let text = try await ai.reviewShot(shot)
            guard !text.isEmpty else { return nil }
            updateShotReview(id: shot.id, text: text)
            return text
        } catch {
            machine.log("自动 AI 复盘失败（未自动重复扣费重试，可手动点复盘）：\(error.localizedDescription)")
            return nil
        }
    }

    /// 手动点击复盘：显式用户动作允许重新生成，但仍通过 in-flight 去重拦截双击/多入口并发重复请求。
    @discardableResult
    func requestManualAIReview(for shot: ShotRecord) async -> String? {
        guard ai.hasAPIKey else { showToast("请先在设置中配置 AI API Key"); return nil }
        guard !reviewInFlightIDs.contains(shot.id) else { return nil }
        reviewInFlightIDs.insert(shot.id)
        defer { reviewInFlightIDs.remove(shot.id) }
        if let text = await requestAIReview(for: shot), !text.isEmpty {
            updateShotReview(id: shot.id, text: text)
            autoReviewAttemptedIDs.insert(shot.id)
            return text
        }
        return nil
    }

    private func r1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    private func dictString(_ dict: [String: Any]) -> String {
        // NSNull / Optional 清理
        let clean = dict.mapValues { v -> Any in
            let mirror = Mirror(reflecting: v)
            if mirror.displayStyle == .optional {
                if let child = mirror.children.first { return child.value }
                return NSNull()
            }
            return v
        }
        return String(data: (try? JSONSerialization.data(withJSONObject: clean, options: .sortedKeys)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
    }
    private func arrayString(_ arr: [[String: Any]]) -> String {
        String(data: (try? JSONSerialization.data(withJSONObject: arr)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
    }
    private func downsample(_ arr: [BrewSample], limit: Int) -> [BrewSample] {
        guard arr.count > limit, limit > 1 else { return arr }
        let step = Double(arr.count - 1) / Double(limit - 1)
        return (0..<limit).map { arr[min(arr.count - 1, Int((Double($0) * step).rounded()))] }
    }
}
