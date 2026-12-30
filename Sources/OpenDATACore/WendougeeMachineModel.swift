import Foundation

// MARK: - 温豆季联合版：机型族与能力矩阵（DATA-S / LITA BA / LITA LA / LITA BR / LITA LR）
// 依据 GeeFlow SupportedDevice、LitaCapabilitiesTest、LitaSinglePumpTest、
// WendougeeHotWaterControl、WendougeeFirmware.supportsAgileRing 与 WendougeeProfileFormat 交叉核对：
// - DATA-S：变压/变流全支持；固件 >= 18706 走 Packed，否则 Legacy；无 LITA 拨环；无 1631 电控热水。
// - LITA BA（双泵）：变压/变流全支持；固定 Legacy；固件 >= 212 支持拨环；无电控热水。
// - LITA LA（双泵·带热水）：冲煮/曲线/泵控能力与 BA 完全一致（LitaCapabilitiesTest 证实仅多热水能力），额外支持 1631 电控热水出水。
// - LITA BR（单泵）：仅变压（手滑/曲线/录制回放均限压力维度）；固定 Legacy；固件 >= 212 支持拨环；无电控热水。
// - LITA LR（单泵·带热水）：泵控/单泵门控与 BR 完全一致，额外支持 1631 电控热水出水。

public enum WendougeeMachineFamily: String, Codable, Sendable, Equatable {
    case data
    case lita
}

public enum WendougeeMachineModel: String, Codable, CaseIterable, Sendable, Equatable {
    case dataS = "dataS"
    case litaBA = "litaBA"
    case litaBR = "litaBR"
    case litaLA = "litaLA"
    case litaLR = "litaLR"

    /// 用户可手动选择的机型：DATA-S、LITA BA / LA / BR / LR（顺序对齐 GeeFlow SupportedDevice.all()）。
    public static let userSelectable: [WendougeeMachineModel] = [.dataS, .litaBA, .litaLA, .litaBR, .litaLR]

    public var family: WendougeeMachineFamily { self == .dataS ? .data : .lita }
    public var isLita: Bool { family == .lita }
    /// 是否单泵（仅压力维度可调，不支持变流控制）。BR / LR 为单泵。
    public var isSinglePump: Bool { self == .litaBR || self == .litaLR }

    /// 首页 Hero 左上角徽标
    public var shortBadge: String { family == .data ? "DATA" : "LITA" }
    /// 首页 Hero 底部 AI 胶囊文案前缀
    public var aiCapsuleTitle: String { family == .data ? "DATA.AI ↗" : "LITA.AI ↗" }
    public var aiName: String { family == .data ? "DATA.AI" : "LITA.AI" }
    /// iOS Assets 与 Android drawable 共用的机型图片资源名
    public var heroImageAssetName: String { family == .data ? "data_machine" : "lita_machine" }

    /// 标准短名称
    public var displayName: String {
        switch self {
        case .dataS: return "DATA-S"
        case .litaBA: return "LITA BA"
        case .litaBR: return "LITA BR"
        case .litaLA: return "LITA LA"
        case .litaLR: return "LITA LR"
        }
    }

    /// 选择器友好名称（明确区分双/单泵与是否带热水出水）
    public var pickerLabel: String {
        switch self {
        case .dataS: return "DATA-S"
        case .litaBA: return "LITA BA（双泵）"
        case .litaLA: return "LITA LA（双泵·带热水）"
        case .litaBR: return "LITA BR（单泵）"
        case .litaLR: return "LITA LR（单泵·带热水）"
        }
    }

    /// 仅对广播名中明确写出型号后缀的情况给出确定机型。
    /// 注意：`WDG_Data_xxxx` / `Wendougee_xxxx` 在 LITA BA/BR 上同样可能出现，绝不据此武断判为 DATA-S。
    public static func infer(explicitFrom name: String) -> WendougeeMachineModel? {
        let norm = name.uppercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let ns = NSRange(norm.startIndex..<norm.endIndex, in: norm)
        func match(_ pattern: String) -> Bool {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return false }
            return re.firstMatch(in: norm, options: [], range: ns) != nil
        }
        if match("\\bLITA\\s+LA\\b") { return .litaLA }
        if match("\\bLITA\\s+BA\\b") { return .litaBA }
        if match("\\bLITA\\s+BR\\b") { return .litaBR }
        if match("\\bLITA\\s+LR\\b") { return .litaLR }
        if match("\\bDATA\\s*S\\b") { return .dataS }
        return nil
    }

    /// 仅供展示扫描提示的机型族倾向（广播名能看出来族，但看不出具体子型号时 familyHint 给出族）
    public static func familyHint(from name: String) -> WendougeeMachineFamily? {
        if let explicit = infer(explicitFrom: name) { return explicit.family }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("lita") { return .lita }
        return nil
    }

    /// 综合「记忆值 / 明确广播名 / 族提示」给出建议机型与是否需要用户留意确认（isUncertain=true 表示是按族/默认猜的）。
    public static func suggested(peripheralID: String, name: String, rememberedRaw: String? = nil) -> (model: WendougeeMachineModel, isUncertain: Bool) {
        if let raw = rememberedRaw, let saved = WendougeeMachineModel(rawValue: raw) {
            return (saved, false)
        }
        if let explicit = infer(explicitFrom: name) {
            return (explicit, false)
        }
        if familyHint(from: name) == .lita {
            return (.litaBA, true)
        }
        return (.dataS, true)
    }
}

public struct WendougeeModelCapabilities: Equatable, Sendable {
    public var model: WendougeeMachineModel
    public var firmwareVersion: Int?

    public init(model: WendougeeMachineModel, firmwareVersion: Int? = nil) {
        self.model = model
        self.firmwareVersion = firmwareVersion
    }

    public var family: WendougeeMachineFamily { model.family }

    /// 是否支持自由变压（DATA-S / LITA 全系均支持）
    public var supportsPressureControl: Bool { true }

    /// 是否支持自由变流与变流曲线下发（DATA-S、LITA BA、LITA LA 双泵支持；LITA BR、LITA LR 单泵不支持）
    public var supportsFlowControl: Bool { !model.isSinglePump }

    /// 是否支持电控热水出水（0x065F = 1631）：仅 LITA LA / LR 配置热水阀；DATA-S / BA / BR 均无此配置，统一关闭
    public var supportsHotWater: Bool { model == .litaLA || model == .litaLR }

    /// 是否支持智能拨环（reg 28）：仅 LITA 且固件 >= 212
    public var supportsAgileRing: Bool { model.isLita && (firmwareVersion ?? 0) >= 212 }

    /// 曲线编码格式：LITA 全部固定 Legacy；DATA-S 沿用固件 >=18706 Packed 规则（尊重用户显式覆盖）
    public func profileFormat(overrideRaw: String = "auto") -> ProfileFormat {
        guard model == .dataS else { return .legacy }
        switch overrideRaw {
        case "legacy": return .legacy
        case "packed": return .packed
        default: return ProfileCompiler.format(forFirmware: firmwareVersion)
        }
    }

    /// 曲线下发/启动前的机型能力硬门禁。返回 nil 表示当前机型可执行。
    public func profileBlocker(_ profile: BrewProfile) -> String? {
        if supportsFlowControl { return nil }
        let name = model.displayName
        if profile.usesRecordingCurve, let rec = profile.recording {
            if rec.mode == .flow {
                return "\(name) 为单泵机型，仅支持压力手滑轨迹，不能下发流量优先的无损轨迹。"
            }
            return nil
        }
        if profile.isPourOverSeq == true, (profile.pourOverMode ?? "machine") == "machine" {
            return "\(name) 为单泵机型，不支持机器自动变流手冲，请使用「手动壶冲引导」模式。"
        }
        let flowCount = profile.stages.filter { $0.priority == .flow }.count
        if flowCount > 0 {
            return "\(name) 为单泵机型，仅支持压力优先曲线；当前曲线含 \(flowCount) 个流量优先段。可查看/编辑曲线，或改为压力优先后再下发。"
        }
        return nil
    }

    /// 曲线库列表用：简短不可执行原因标签（nil 表示可执行）
    public func shortBlockerLabel(_ profile: BrewProfile) -> String? {
        profileBlocker(profile) != nil ? "单泵限变压" : nil
    }
}

public enum WendougeeMachineMemory {
    private static let mapKey = "opendata.union.modelByDevice.v1"
    private static let lastModelKey = "opendata.union.lastModel.v1"

    /// 稳定 key：优先 MAC 后缀（跨 iOS 外设 UUID 变化仍有效），否则用 peripheral UUID。
    public static func deviceKey(peripheralID: String, name: String) -> String {
        if let mac = WendougeeDiscovery.macSuffix(name) {
            return "mac:" + mac
        }
        return "uuid:" + peripheralID
    }

    public static func rememberedModel(peripheralID: String, name: String, defaults: UserDefaults = .standard) -> WendougeeMachineModel? {
        let dict = defaults.dictionary(forKey: mapKey) as? [String: String] ?? [:]
        if let mac = WendougeeDiscovery.macSuffix(name), let raw = dict["mac:" + mac], let m = WendougeeMachineModel(rawValue: raw) {
            return m
        }
        let key = deviceKey(peripheralID: peripheralID, name: name)
        if let raw = dict[key], let m = WendougeeMachineModel(rawValue: raw) { return m }
        return nil
    }

    public static func remember(_ model: WendougeeMachineModel, peripheralID: String, name: String, defaults: UserDefaults = .standard) {
        var dict = defaults.dictionary(forKey: mapKey) as? [String: String] ?? [:]
        dict[deviceKey(peripheralID: peripheralID, name: name)] = model.rawValue
        if let mac = WendougeeDiscovery.macSuffix(name) { dict["mac:" + mac] = model.rawValue }
        defaults.set(dict, forKey: mapKey)
        defaults.set(model.rawValue, forKey: lastModelKey)
    }

    public static func lastModel(defaults: UserDefaults = .standard) -> WendougeeMachineModel {
        guard let raw = defaults.string(forKey: lastModelKey), let m = WendougeeMachineModel(rawValue: raw) else { return .dataS }
        return m
    }

    public static func remember(key: String, model: WendougeeMachineModel, defaults: UserDefaults = .standard) {
        var dict = defaults.dictionary(forKey: mapKey) as? [String: String] ?? [:]
        dict[key] = model.rawValue
        defaults.set(dict, forKey: mapKey)
        defaults.set(model.rawValue, forKey: lastModelKey)
    }

    public static func rememberedModel(forKey key: String, defaults: UserDefaults = .standard) -> WendougeeMachineModel? {
        let dict = defaults.dictionary(forKey: mapKey) as? [String: String] ?? [:]
        guard let raw = dict[key] else { return nil }
        return WendougeeMachineModel(rawValue: raw)
    }

    public static func saveLastModel(_ model: WendougeeMachineModel, defaults: UserDefaults = .standard) {
        defaults.set(model.rawValue, forKey: lastModelKey)
    }
}
