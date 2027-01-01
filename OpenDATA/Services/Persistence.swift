import Foundation
import UIKit
import Security
import OpenDATACore

enum KeychainStore {
    private static let service = "io.opendata.mobile.secrets"

    static func read(_ account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ value: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let base: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        // M34 修复：绝不「先删后加」（新增失败会连旧 Key 一起丢掉）。先 SecItemUpdate 原地更新，不存在才 SecItemAdd。
        let attrs: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let upd = SecItemUpdate(base as CFDictionary, attrs as CFDictionary)
        if upd == errSecSuccess { return true }
        if upd != errSecItemNotFound { return false }
        var add = base
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ account: String) {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(query as CFDictionary)
    }
}

enum LocalStore {
    private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    }

    static func load<T: Decodable>(_ type: T.Type, file: String, default defaultValue: T) -> T {
        let url = documents.appendingPathComponent(file)
        guard let data = try? Data(contentsOf: url) else { return defaultValue }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(type, from: data)
        } catch {
            // H2 修复：文件存在但解码失败时，先把原始字节隔离备份到 .corrupt-<时间戳>，避免随后默认值被保存覆盖造成不可逆数据丢失
            let name = AuditSafety.quarantinedFilename(original: file, timestamp: Int(Date().timeIntervalSince1970))
            let quarantineURL = url.deletingLastPathComponent().appendingPathComponent(name)
            try? data.write(to: quarantineURL, options: .atomic)
            return defaultValue
        }
    }

    static func save<T: Encodable>(_ value: T, file: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        writeWithBackup(data, file: file)
    }

    @discardableResult
    private static func writeWithBackup(_ data: Data, file: String) -> Bool {
        let fm = FileManager.default
        let url = documents.appendingPathComponent(file)
        if fm.fileExists(atPath: url.path), let oldData = try? Data(contentsOf: url), !oldData.isEmpty, oldData != data {
            let bak = url.deletingLastPathComponent().appendingPathComponent(file + ".bak")
            try? fm.removeItem(at: bak)
            try? fm.copyItem(at: url, to: bak)
        }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: - 大数组后台合并落盘（避免主线程每次同步全量编码写盘）

    private final class AsyncWriteState: @unchecked Sendable {
        let lock = NSLock()
        var latestGen: [String: Int] = [:]
        var writtenGen: [String: Int] = [:]
        var pending: [String: () -> Data?] = [:]
        var installedLifecycleFlush = false
    }

    private static let asyncState = AsyncWriteState()
    private static let asyncQueue = DispatchQueue(label: "io.opendata.localstore.asyncwrite", qos: .utility)

    /// 后台合并写：主线程只做值快照捕获与闭包投递，JSON 编码与原子写盘全部在串行后台队列执行。
    /// 高频连续修改会合并为最新一代落盘；带递增代数号，旧快照绝不会晚写覆盖新快照。
    static func saveAsync<T: Encodable>(_ value: T, file: String) {
        installLifecycleFlushIfNeeded()
        asyncState.lock.lock()
        let gen = (asyncState.latestGen[file] ?? 0) + 1
        asyncState.latestGen[file] = gen
        asyncState.pending[file] = {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            return try? encoder.encode(value)
        }
        asyncState.lock.unlock()
        asyncQueue.async { drainPendingAsync(file, forceAll: false) }
    }

    /// App 即将退后台/失活时同步刷净所有未落盘修改，防止 iOS 挂起进程导致丢最近打分/标签/记录。
    static func flushPendingWritesSync() {
        asyncState.lock.lock()
        let files = Array(asyncState.latestGen.keys)
        asyncState.lock.unlock()
        for file in files {
            asyncQueue.sync { drainPendingAsync(file, forceAll: true) }
        }
    }

    private static func drainPendingAsync(_ file: String, forceAll: Bool) {
        while true {
            asyncState.lock.lock()
            guard let gen = asyncState.latestGen[file],
                  gen > (asyncState.writtenGen[file] ?? 0),
                  let makeData = asyncState.pending[file] else {
                asyncState.lock.unlock()
                return
            }
            asyncState.pending.removeValue(forKey: file)
            asyncState.lock.unlock()

            guard let data = makeData() else {
                // H2 修复：编码失败绝不推进 writtenGen，恢复待写闭包供下次 flush 重试（不覆盖期间已排入的更新快照），并退出本轮防死循环
                asyncState.lock.lock()
                if asyncState.pending[file] == nil { asyncState.pending[file] = makeData }
                asyncState.lock.unlock()
                return
            }
            guard writeWithBackup(data, file: file) else {
                asyncState.lock.lock()
                if asyncState.pending[file] == nil { asyncState.pending[file] = makeData }
                asyncState.lock.unlock()
                return
            }
            asyncState.lock.lock()
            asyncState.writtenGen[file] = max(asyncState.writtenGen[file] ?? 0, gen)
            asyncState.lock.unlock()
            if !forceAll { return }
        }
    }

    private static func installLifecycleFlushIfNeeded() {
        asyncState.lock.lock()
        if asyncState.installedLifecycleFlush {
            asyncState.lock.unlock()
            return
        }
        asyncState.installedLifecycleFlush = true
        asyncState.lock.unlock()
        // 通知在调用方（主线程）同步派发；asyncQueue 从不反向同步主线程，无死锁风险。
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { _ in
            LocalStore.flushPendingWritesSync()
        }
    }

    static func writeTemp(_ data: Data, filename: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("OpenDATAExports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = filename.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "-")
        let url = dir.appendingPathComponent(safeName)
        try data.write(to: url, options: .atomic)
        return url
    }
}

struct AppSettings: Codable {
    var isMockMode: Bool = false
    var autoReconnect: Bool = true
    var lastPeripheralID: String = ""
    var weightSource: WeightRegisterSource = .automatic
    var profileFormatOverride: String = "auto"
    var accentName: String = "classic"
    var appearanceMode: String = "system"
    var deepseekBaseURL: String = "https://api.deepseek.com"
    var deepseekModel: String = "deepseek-chat"
    var aiProviderID: String = "deepseek"
    var aiEndpoints: [String: AIEndpointConfig] = [:]
    /// 拍照识豆专用服务商 ID：空字符串表示跟随当前对话服务商。
    var aiVisionProviderID: String = ""
    /// 拍照识豆模型名覆盖：空字符串表示自动用识图服务商的默认视觉模型（跟随对话时则用当前对话模型）。
    var aiVisionModelOverride: String = ""
    var autoDeductBeanAfterBrew: Bool = true
    var autoReviewAfterShot: Bool = false
    var mcpPort: Int = 18765
    var strictReadback: Bool = true
    var maxAutoPressure: Double = 10.5
    var brewTempTolerance: Double = 2.5
    var preDripCompensation: Double = 0.4
    var volumeCeilingMl: Double = 160
    /// 总注水量自动停开关（按机身累计泵水量 mL 自动停萃，跟官方 APP 一致，无需电子秤；默认关闭以免抢占默认液重自停，手动开启后保持勾选）。
    var volumeAutoStopEnabled: Bool = false
    /// 总注水量目标（mL），范围 20~300。
    var volumeAutoStopTargetMl: Double = 60
    /// 定重自动流速前馈补偿开关（按当前流速提前触发换段/停萃，抵消链路与泵惯性延迟）。
    var autoWeightLeadEnabled: Bool = true
    /// 定重额外提前量(g)：正数更提前触发，负数延后，配合自动补偿微调。
    var weightAdvanceG: Double = 0.0
    var autoFlushEnabled: Bool = false
    var autoFlushDelayS: Int = 6
    var keepScreenOnDuringBrew: Bool = true
    var defaultAutonomyRaw: Int = 2
    var beanInput: BeanProfileInput = BeanProfileInput()
    var favorites: [String] = []
    var waterSupplyMode: String = "tank"
    var scaleAutoReconnect: Bool = true
    var lastDirectScaleUUID: String = ""
    var lastDirectScaleName: String = ""
    var lastDirectScaleKindRaw: String = ""
    var lastBridgeScaleName: String = ""

    // 保养提醒与上次保养时间（纯本地提醒，与机身清洁参数读写分离）
    var lastDailyCleanAt: Date? = nil
    var lastDeepCleanAt: Date? = nil
    var dailyCleanReminderOn: Bool = false
    var deepCleanReminderOn: Bool = false
    var dailyCleanIntervalDays: Int = 2
    var deepCleanIntervalDays: Int = 30

    // OpenHOYI-aligned navigation & A-D presets & MCP scopes
    var showBeansInNav: Bool = true
    var showScaleInNav: Bool = true
    var showGrinderInNav: Bool = true
    var presetSlots: [String] = BrewProfile.presets.prefix(4).map { $0.id.uuidString }
    var recentProfileIDs: [String] = []
    var preparedDoseG: Double = 18
    var activeBeanIDString: String = ""
    var defaultBeanIDString: String = ""
    var skipDefaultBeanNextShot: Bool = false
    var curveSmoothingEnabled: Bool = true
    var mcpAllowPropose: Bool = true
    var mcpAllowWriteCurves: Bool = false
    var mcpAllowWriteBeans: Bool = false
    var mcpAllowWriteNotes: Bool = false
    var mcpAllowDisconnect: Bool = false

    init() {}

    var isSupplyMode: Bool { waterSupplyMode == "supply" }
    var aiPreset: AIProviderPreset { AIProviderCatalog.preset(for: aiProviderID) }
    var aiProviderShortTitle: String { aiPreset.shortTitle }

    private var activeAIEndpoint: AIEndpointConfig {
        aiEndpoints[aiProviderID] ?? AIEndpointConfig.fromPreset(aiPreset)
    }

    var aiBaseURL: String {
        get { activeAIEndpoint.baseURL }
        set {
            var ep = activeAIEndpoint
            ep.baseURL = newValue
            aiEndpoints[aiProviderID] = ep
        }
    }

    var aiModel: String {
        get { activeAIEndpoint.model }
        set {
            var ep = activeAIEndpoint
            ep.model = newValue
            aiEndpoints[aiProviderID] = ep
        }
    }

    var aiProtocolKind: String {
        get { activeAIEndpoint.protocolKind }
        set {
            var ep = activeAIEndpoint
            ep.protocolKind = newValue
            aiEndpoints[aiProviderID] = ep
        }
    }

    enum CodingKeys: String, CodingKey {
        case isMockMode, autoReconnect, lastPeripheralID, weightSource, profileFormatOverride
        case accentName, appearanceMode, deepseekBaseURL, deepseekModel, aiProviderID, aiEndpoints, autoReviewAfterShot
        case aiVisionProviderID, aiVisionModelOverride, autoDeductBeanAfterBrew
        case mcpPort, strictReadback, maxAutoPressure, brewTempTolerance, preDripCompensation
        case volumeCeilingMl, defaultAutonomyRaw, beanInput, favorites, autoWeightLeadEnabled, weightAdvanceG
        case volumeAutoStopEnabled, volumeAutoStopTargetMl
        case autoFlushEnabled, autoFlushDelayS, keepScreenOnDuringBrew
        case showBeansInNav, showScaleInNav, showGrinderInNav, presetSlots, recentProfileIDs, preparedDoseG, activeBeanIDString
        case mcpAllowPropose, mcpAllowWriteCurves, mcpAllowWriteBeans, mcpAllowWriteNotes, mcpAllowDisconnect
        case defaultBeanIDString, skipDefaultBeanNextShot, curveSmoothingEnabled
        case waterSupplyMode
        case scaleAutoReconnect, lastDirectScaleUUID, lastDirectScaleName, lastDirectScaleKindRaw, lastBridgeScaleName
        case lastDailyCleanAt, lastDeepCleanAt, dailyCleanReminderOn, deepCleanReminderOn
        case dailyCleanIntervalDays, deepCleanIntervalDays
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        isMockMode = try c.decodeIfPresent(Bool.self, forKey: .isMockMode) ?? d.isMockMode
        autoReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? d.autoReconnect
        lastPeripheralID = try c.decodeIfPresent(String.self, forKey: .lastPeripheralID) ?? d.lastPeripheralID
        weightSource = try c.decodeIfPresent(WeightRegisterSource.self, forKey: .weightSource) ?? d.weightSource
        profileFormatOverride = try c.decodeIfPresent(String.self, forKey: .profileFormatOverride) ?? d.profileFormatOverride
        let rawAccent = try c.decodeIfPresent(String.self, forKey: .accentName) ?? d.accentName
        accentName = OHThemeKey.fromStored(rawAccent).rawValue
        appearanceMode = try c.decodeIfPresent(String.self, forKey: .appearanceMode) ?? d.appearanceMode
        deepseekBaseURL = try c.decodeIfPresent(String.self, forKey: .deepseekBaseURL) ?? d.deepseekBaseURL
        deepseekModel = try c.decodeIfPresent(String.self, forKey: .deepseekModel) ?? d.deepseekModel
        let rawProviderID = try c.decodeIfPresent(String.self, forKey: .aiProviderID) ?? d.aiProviderID
        aiProviderID = AIProviderCatalog.isValidProviderID(rawProviderID) ? rawProviderID : AIProviderCatalog.defaultProviderID
        var loadedAIEndpoints = try c.decodeIfPresent([String: AIEndpointConfig].self, forKey: .aiEndpoints) ?? [:]
        if loadedAIEndpoints["deepseek"] == nil {
            loadedAIEndpoints["deepseek"] = AIEndpointConfig(baseURL: deepseekBaseURL, model: deepseekModel, protocolKind: "openai")
        }
        aiEndpoints = loadedAIEndpoints
        let rawVisionPID = (try c.decodeIfPresent(String.self, forKey: .aiVisionProviderID) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        aiVisionProviderID = rawVisionPID.isEmpty || AIProviderCatalog.isValidProviderID(rawVisionPID) ? rawVisionPID : ""
        aiVisionModelOverride = try c.decodeIfPresent(String.self, forKey: .aiVisionModelOverride) ?? ""
        autoDeductBeanAfterBrew = try c.decodeIfPresent(Bool.self, forKey: .autoDeductBeanAfterBrew) ?? true
        autoReviewAfterShot = try c.decodeIfPresent(Bool.self, forKey: .autoReviewAfterShot) ?? d.autoReviewAfterShot
        mcpPort = try c.decodeIfPresent(Int.self, forKey: .mcpPort) ?? d.mcpPort
        strictReadback = try c.decodeIfPresent(Bool.self, forKey: .strictReadback) ?? d.strictReadback
        maxAutoPressure = try c.decodeIfPresent(Double.self, forKey: .maxAutoPressure) ?? d.maxAutoPressure
        brewTempTolerance = try c.decodeIfPresent(Double.self, forKey: .brewTempTolerance) ?? d.brewTempTolerance
        preDripCompensation = try c.decodeIfPresent(Double.self, forKey: .preDripCompensation) ?? d.preDripCompensation
        volumeCeilingMl = try c.decodeIfPresent(Double.self, forKey: .volumeCeilingMl) ?? d.volumeCeilingMl
        volumeAutoStopEnabled = try c.decodeIfPresent(Bool.self, forKey: .volumeAutoStopEnabled) ?? d.volumeAutoStopEnabled
        volumeAutoStopTargetMl = try c.decodeIfPresent(Double.self, forKey: .volumeAutoStopTargetMl) ?? d.volumeAutoStopTargetMl
        autoWeightLeadEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoWeightLeadEnabled) ?? d.autoWeightLeadEnabled
        weightAdvanceG = try c.decodeIfPresent(Double.self, forKey: .weightAdvanceG) ?? d.weightAdvanceG
        autoFlushEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoFlushEnabled) ?? d.autoFlushEnabled
        autoFlushDelayS = min(15, max(3, try c.decodeIfPresent(Int.self, forKey: .autoFlushDelayS) ?? d.autoFlushDelayS))
        keepScreenOnDuringBrew = try c.decodeIfPresent(Bool.self, forKey: .keepScreenOnDuringBrew) ?? d.keepScreenOnDuringBrew
        defaultAutonomyRaw = try c.decodeIfPresent(Int.self, forKey: .defaultAutonomyRaw) ?? d.defaultAutonomyRaw
        beanInput = try c.decodeIfPresent(BeanProfileInput.self, forKey: .beanInput) ?? d.beanInput
        favorites = try c.decodeIfPresent([String].self, forKey: .favorites) ?? d.favorites
        showBeansInNav = try c.decodeIfPresent(Bool.self, forKey: .showBeansInNav) ?? d.showBeansInNav
        showScaleInNav = try c.decodeIfPresent(Bool.self, forKey: .showScaleInNav) ?? d.showScaleInNav
        showGrinderInNav = try c.decodeIfPresent(Bool.self, forKey: .showGrinderInNav) ?? d.showGrinderInNav
        let loadedSlots = try c.decodeIfPresent([String].self, forKey: .presetSlots) ?? d.presetSlots
        presetSlots = Array((loadedSlots + Array(repeating: "empty", count: 4)).prefix(4))
        recentProfileIDs = try c.decodeIfPresent([String].self, forKey: .recentProfileIDs) ?? d.recentProfileIDs
        preparedDoseG = try c.decodeIfPresent(Double.self, forKey: .preparedDoseG) ?? d.preparedDoseG
        activeBeanIDString = try c.decodeIfPresent(String.self, forKey: .activeBeanIDString) ?? d.activeBeanIDString
        defaultBeanIDString = try c.decodeIfPresent(String.self, forKey: .defaultBeanIDString) ?? d.defaultBeanIDString
        skipDefaultBeanNextShot = try c.decodeIfPresent(Bool.self, forKey: .skipDefaultBeanNextShot) ?? d.skipDefaultBeanNextShot
        curveSmoothingEnabled = try c.decodeIfPresent(Bool.self, forKey: .curveSmoothingEnabled) ?? d.curveSmoothingEnabled
        mcpAllowPropose = try c.decodeIfPresent(Bool.self, forKey: .mcpAllowPropose) ?? d.mcpAllowPropose
        mcpAllowWriteCurves = try c.decodeIfPresent(Bool.self, forKey: .mcpAllowWriteCurves) ?? d.mcpAllowWriteCurves
        mcpAllowWriteBeans = try c.decodeIfPresent(Bool.self, forKey: .mcpAllowWriteBeans) ?? d.mcpAllowWriteBeans
        mcpAllowWriteNotes = try c.decodeIfPresent(Bool.self, forKey: .mcpAllowWriteNotes) ?? d.mcpAllowWriteNotes
        mcpAllowDisconnect = try c.decodeIfPresent(Bool.self, forKey: .mcpAllowDisconnect) ?? d.mcpAllowDisconnect
        waterSupplyMode = try c.decodeIfPresent(String.self, forKey: .waterSupplyMode) ?? d.waterSupplyMode
        scaleAutoReconnect = try c.decodeIfPresent(Bool.self, forKey: .scaleAutoReconnect) ?? d.scaleAutoReconnect
        lastDirectScaleUUID = try c.decodeIfPresent(String.self, forKey: .lastDirectScaleUUID) ?? d.lastDirectScaleUUID
        lastDirectScaleName = try c.decodeIfPresent(String.self, forKey: .lastDirectScaleName) ?? d.lastDirectScaleName
        lastDirectScaleKindRaw = try c.decodeIfPresent(String.self, forKey: .lastDirectScaleKindRaw) ?? d.lastDirectScaleKindRaw
        lastBridgeScaleName = try c.decodeIfPresent(String.self, forKey: .lastBridgeScaleName) ?? d.lastBridgeScaleName
        lastDailyCleanAt = try c.decodeIfPresent(Date.self, forKey: .lastDailyCleanAt)
        lastDeepCleanAt = try c.decodeIfPresent(Date.self, forKey: .lastDeepCleanAt)
        dailyCleanReminderOn = try c.decodeIfPresent(Bool.self, forKey: .dailyCleanReminderOn) ?? d.dailyCleanReminderOn
        deepCleanReminderOn = try c.decodeIfPresent(Bool.self, forKey: .deepCleanReminderOn) ?? d.deepCleanReminderOn
        dailyCleanIntervalDays = try c.decodeIfPresent(Int.self, forKey: .dailyCleanIntervalDays) ?? d.dailyCleanIntervalDays
        deepCleanIntervalDays = try c.decodeIfPresent(Int.self, forKey: .deepCleanIntervalDays) ?? d.deepCleanIntervalDays
    }
}
