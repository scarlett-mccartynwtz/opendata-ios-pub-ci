import Foundation

public struct RegisterWrite: Equatable, Sendable {
    public let address: Int
    public let values: [Int]
    public let usesSingleFunction: Bool

    public init(address: Int, values: [Int], usesSingleFunction: Bool? = nil) {
        self.address = address
        self.values = values
        self.usesSingleFunction = usesSingleFunction ?? (values.count == 1)
    }

    public func frameData() throws -> Data {
        usesSingleFunction && values.count == 1
            ? try ModbusCodec.writeRegister(address: address, value: values[0])
            : try ModbusCodec.writeRegisters(address: address, values: values)
    }
}

public struct ReadbackBlock: Equatable, Sendable {
    public let address: Int
    public let expected: [Int]
    public init(address: Int, expected: [Int]) { self.address = address; self.expected = expected }
}

public struct ProfilePlan: Sendable {
    public let base: Int
    public let format: ProfileFormat
    public let writes: [RegisterWrite]
    public let readback: [ReadbackBlock]
    public let bindExtraWrite: RegisterWrite?
    public let commitCoil: Int?
    public let usesRecordingTable: Bool

    public init(base: Int, format: ProfileFormat, writes: [RegisterWrite], readback: [ReadbackBlock],
                bindExtraWrite: RegisterWrite?, commitCoil: Int? = nil, usesRecordingTable: Bool = false) {
        self.base = base
        self.format = format
        self.writes = writes
        self.readback = readback
        self.bindExtraWrite = bindExtraWrite
        self.commitCoil = commitCoil
        self.usesRecordingTable = usesRecordingTable
    }
}

public enum ProfileCompiler {
    /// 全链路统一的曲线目标/限幅流量上限（ml/s），与 MCP schema maximum: 10、原生 uploadProfile、曲线编辑器一致。
    /// 单泵机型（LITA BR）不支持变流仍由 capabilities.profileBlocker 统一拦截。
    public static let defaultMaxFlowMlS: Double = 10.0
    public static func format(forFirmware firmware: Int?) -> ProfileFormat {
        guard let f = firmware, f > 0 else { return .legacy }
        return f >= 18706 ? .packed : .legacy
    }

    public static func validationErrors(_ profile: BrewProfile, maxPressure: Double = 12.0, maxFlow: Double = ProfileCompiler.defaultMaxFlowMlS) -> [String] {
        let maxPressureSafe = maxPressure.isFinite ? min(max(maxPressure, 0), 1000) : 12.0
        let maxFlowSafe = maxFlow.isFinite ? min(max(maxFlow, 0), 1000) : ProfileCompiler.defaultMaxFlowMlS
        if let wm = profile.totalWaterMl, (!wm.isFinite || wm < 20.0 || wm > 300.0) {
            return ["曲线总注水量目标需在 20–300 mL 之间"]
        }
        if profile.usesRecordingCurve, let rec = profile.recording {
            return recordingValidationErrors(rec: rec, brewTempC: profile.brewTempC, finishKind: profile.finishKind, finishValue: profile.finishValue)
        }
        var issues: [String] = []
        if !maxPressure.isFinite || !maxFlow.isFinite {
            issues.append("压力/流量安全上限参数无效")
        }
        if profile.stages.isEmpty || profile.stages.count > 12 {
            issues.append("阶段数需为 1–12 段")
        }
        if !(75...105).contains(profile.brewTempC) {
            issues.append("设定水温需在 75–105°C 之间（当前 \(profile.brewTempC)°C）")
        }
        if !profile.finishValue.isFinite || profile.finishValue <= 0 {
            issues.append("目标液重/水量必须大于 0")
        } else if profile.finishKind == .weight {
            if profile.finishValue < 5 || profile.finishValue > 200 { issues.append("目标液重需在 5–200 g") }
        } else {
            if profile.finishValue < 20 || profile.finishValue > 250 { issues.append("目标水量需在 20–250 mL") }
        }
        for (i, s) in profile.stages.enumerated() {
            let label = "第 \(i + 1) 段"
            if s.duration < 0 || s.duration > 120 { issues.append("\(label)时间上限需为 0（关闭时间限制，纯按液重）或 1–120 秒整数") }
            if s.waitAfter < 0 || s.waitAfter > 120 { issues.append("\(label)浸泡等待需为 0–120 秒整数") }
            if !s.pressure.isFinite || s.pressure < 0 || s.pressure > maxPressureSafe { issues.append("\(label)压力超出 0–\(Int(maxPressureSafe)) bar") }
            if !s.flow.isFinite || s.flow < 0 || s.flow > maxFlowSafe { issues.append("\(label)流量超出 0–\(Int(maxFlowSafe)) ml/s") }
            if s.priority == .pressure && (s.pressure * 10).rounded() > 255 { issues.append("\(label)压力编码超界") }
            if s.priority == .flow && (s.flow * 10).rounded() > 255 { issues.append("\(label)流量编码超界") }
            if let rs = s.pressureRampStartBar, (!rs.isFinite || rs < 0 || rs > maxPressureSafe) {
                issues.append("\(label)压力斜坡起始压力需在 0–\(Int(maxPressureSafe)) bar")
            }
            if let sw = s.stageWeightG, sw != 0, (!sw.isFinite || sw < 1 || sw > 200) {
                issues.append("\(label)本段液重目标需为 0（不限）或 1–200 g")
            }
        }
        if profile.requiresStageWeightStepper && Set(profile.stages.map { $0.priority }).count > 1 {
            issues.append("已设置本段液重目标或关闭了时间上限：主控方向需统一为全「压力主控」或全「流量主控」（可用上方一键统一），才能由 App 托管跳段")
        }
        if profile.requiresStageWeightStepper {
            // 含纯液重（duration == 0）或阶段液重段：真实时长由秤液重决定，plannedWallDuration 只是预览估算值，不用估算秒数上限限制保存
            if profile.plannedWallDuration < 5 { issues.append("整杯预览时长异常过短") }
        } else if profile.plannedWallDuration < 5 || profile.plannedWallDuration > 180 {
            issues.append("整杯计划总时长需在 5–180 秒")
        }
        return issues
    }

    private static func recordingValidationErrors(rec: FreeCurveRecording, brewTempC: Int, finishKind: FinishKind, finishValue: Double) -> [String] {
        var issues: [String] = []
        let pts = rec.points
        if pts.count < 4 || pts.count > 5000 { issues.append("无损轨迹采样点数量不足（需至少 4 点）") }
        if !(75...105).contains(brewTempC) { issues.append("设定水温需在 75–105°C 之间（当前 \(brewTempC)°C）") }
        if !finishValue.isFinite || finishValue <= 0 {
            issues.append("目标液重/水量必须大于 0")
        } else if finishKind == .weight {
            if finishValue < 5 || finishValue > 200 { issues.append("目标液重需在 5–200 g") }
        } else {
            if finishValue < 5 || finishValue > 300 { issues.append("无损轨迹目标水量需在 5–300 mL") }
        }
        for p in pts {
            if !p.pressure.isFinite || p.pressure < 0 || p.pressure > 12 { issues.append("轨迹压力需在 0–12 bar 之间"); break }
            if !p.flow.isFinite || p.flow < 0 || p.flow > 12 { issues.append("轨迹流量需在 0–12 ml/s 之间"); break }
        }
        let playback = FreeCurveResampler.playbackPoints(rec)
        if playback.count > WDG.fvMaxPoints { issues.append("轨迹超过机身原生表 127 点容量") }
        return issues
    }

    private static func buildRecordingPlan(profile: BrewProfile, rec: FreeCurveRecording, isBinding: Bool,
                                           format: ProfileFormat,
                                           finishOverride: (kind: FinishKind, value: Double)?,
                                           isLita: Bool = false) throws -> ProfilePlan {
        let effKind = finishOverride?.kind ?? profile.finishKind
        let effValue = finishOverride?.value ?? profile.finishValue
        let issues = recordingValidationErrors(rec: rec, brewTempC: profile.brewTempC, finishKind: effKind, finishValue: effValue)
        guard issues.isEmpty else { throw ModbusProtocolError.invalidArgument(issues.joined(separator: "；")) }
        let targetInt = Int(effValue.rounded())
        guard targetInt > 0, targetInt <= 65535 else { throw ModbusProtocolError.invalidArgument("目标值超出寄存器范围") }

        let pts = FreeCurveResampler.playbackPoints(rec)
        guard !pts.isEmpty else { throw ModbusProtocolError.invalidArgument("无损轨迹重采样为空") }
        let last = pts[pts.count - 1]
        let isWeight = effKind == .weight

        // 严格对齐 GeeFlow WendougeeProfileCompiler.buildFreeVariableWrites 的四通道补尾规则
        var pressureArr: [Int] = []
        var flowArr: [Int] = []
        var volumeArr: [Int] = []
        var weightArr: [Int] = []
        for index in 0..<WDG.fvTableSize {
            let pt = index < pts.count ? pts[index] : last
            pressureArr.append(Int((pt.pressure * 10).rounded()))
            flowArr.append(Int((pt.flow * 10).rounded()))
            if index == WDG.fvTableSize - 1 {
                volumeArr.append(Int(last.volumeMl.rounded()))
            } else {
                volumeArr.append(index < pts.count ? Int(pts[index].volumeMl.rounded()) : 0)
            }
            if index == WDG.fvTableSize - 1 {
                weightArr.append(isWeight ? targetInt : Int(last.weightG.rounded()))
            } else {
                weightArr.append(Int((index < pts.count ? pts[index].weightG : last.weightG).rounded()))
            }
        }

        let channels = [pressureArr, volumeArr, weightArr, flowArr]
        var writes: [RegisterWrite] = []
        var readback: [ReadbackBlock] = []
        var chunkIndex = 0
        for ch in channels {
            let firstHalf = Array(ch[0..<WDG.fvHalfCount])
            let secondHalf = Array(ch[WDG.fvHalfCount..<WDG.fvTableSize])
            for half in [firstHalf, secondHalf] {
                let addr = WDG.freeVarBankBases[chunkIndex]
                let rw = RegisterWrite(address: addr, values: half, usesSingleFunction: false)
                writes.append(rw)
                readback.append(ReadbackBlock(address: addr, expected: half))
                chunkIndex += 1
            }
        }

        let modeRegister = isBinding ? WDG.boundProfileModeRegister : WDG.profileModeRegister
        let keyOffset = modeRegister - WDG.profileModeRegister
        let controlWrites = [
            RegisterWrite(address: WDG.freeVarFinishCondBase + keyOffset, values: [isWeight ? 0 : 1], usesSingleFunction: false),
            RegisterWrite(address: modeRegister, values: [WDG.recordingProfileMode], usesSingleFunction: false),
            RegisterWrite(address: WDG.fvControlModeBase + keyOffset, values: [rec.mode == .flow ? 1 : 0], usesSingleFunction: true),
            RegisterWrite(address: WDG.fvTargetValueBase + keyOffset, values: [targetInt], usesSingleFunction: true),
            RegisterWrite(address: WDG.fvAutoLinkBase + keyOffset, values: [profile.autoLink ? 1 : 0], usesSingleFunction: true),
            RegisterWrite(address: WDG.fvTableEndsRegister, values: [WDG.fvTableEndsValue], usesSingleFunction: false),
        ]
        for rw in controlWrites {
            writes.append(rw)
            readback.append(ReadbackBlock(address: rw.address, expected: rw.values))
        }

        let bindExtra = isBinding ? RegisterWrite(address: WDG.bindProfileRegister, values: [1], usesSingleFunction: false) : nil
        // LITA 官方自由变压激活序列直接 reg 87 + coil 150，不发送 DATA-S 的提交线圈脉冲（158/159 在 LITA 未证实）。
        let commitCoil = isLita ? nil : (isBinding ? WDG.coilProfileCommitBound : WDG.coilProfileCommitWorking)
        return ProfilePlan(base: isBinding ? WDG.profileBoundBase : WDG.profileWorkingBase,
                           format: format, writes: writes, readback: readback,
                           bindExtraWrite: bindExtra, commitCoil: commitCoil, usesRecordingTable: true)
    }

    /// LITA 真机防溢出校验：段表 time 与 await 字会被固件乘以 1000 存入 16 位寄存器（最大 65535ms ≈ 65s），
    /// 若编译后的 Legacy 写入计划中任一段时长或段间浸泡超过 65 秒则返回第几段（1 起），未超返回 nil。
    /// DATA-S 不使用此限制（DATA-S 上限 120s 保持不变）。
    public static func litaOverflowStageNumber(in plan: ProfilePlan) -> Int? {
        let stageWrites = plan.writes.filter { $0.address >= plan.base + 8 && $0.values.count == 6 }
        for (idx, w) in stageWrites.enumerated() {
            let dur = w.values[0]
            let wait = w.values[3]
            if dur > LITAControlPolicy.litaMaxStageSeconds || wait > LITAControlPolicy.litaMaxStageSeconds || dur < 0 || wait < 0 {
                return idx + 1
            }
        }
        return nil
    }

    public static func buildPlan(profile: BrewProfile, isBinding: Bool = false,
                                 format: ProfileFormat,
                                 finishOverride: (kind: FinishKind, value: Double)? = nil,
                                 isLita: Bool = false,
                                 litaScaleAssisted: Bool = false,
                                 litaDoseG: Double = 20.0) throws -> ProfilePlan {
        let format: ProfileFormat = isLita ? .legacy : format
        if isLita, profile.usesRecordingCurve, let rec = profile.recording {
            // LITA 不使用 DATA-S 的 bank/356 录制表地址，转写为机身原生 Legacy 分段曲线
            var conv = profile
            conv.recording = nil
            conv.stages = LITAControlPolicy.legacyStages(from: rec)
            let fv = finishOverride?.value ?? profile.finishValue
            let effKind = finishOverride?.kind ?? profile.finishKind
            conv.finishKind = effKind
            conv.finishValue = effKind == .weight ? min(200.0, max(5.0, fv)) : min(250.0, max(20.0, fv))
            return try buildPlan(profile: conv, isBinding: isBinding, format: .legacy, finishOverride: nil, isLita: true, litaScaleAssisted: litaScaleAssisted, litaDoseG: litaDoseG)
        }
        if profile.usesRecordingCurve, let rec = profile.recording {
            return try buildRecordingPlan(profile: profile, rec: rec, isBinding: isBinding, format: format, finishOverride: finishOverride, isLita: isLita)
        }
        let issues = validationErrors(profile)
        guard issues.isEmpty else { throw ModbusProtocolError.invalidArgument(issues.joined(separator: "；")) }

        let base = isBinding ? WDG.profileBoundBase : WDG.profileWorkingBase
        let modeAddress = isLita ? WDG.profileModeRegister : (isBinding ? WDG.boundProfileModeRegister : WDG.profileModeRegister)
        let requestedWeight = (finishOverride?.kind ?? profile.finishKind) == .weight
        let finishValue = finishOverride?.value ?? profile.finishValue
        // LITA 原生 1412/1415 克重计数在萃取中不更新（LitaLite / LitaPatch 实测），机身按 g 停机不可靠；
        // LITA 一律以水量模式下发（header[0]=1 + reg87=2，与官方 HCI 抓包一致），液重目标折算「补偿粉饼吸水的泵端水量 mL」作 1411 硬件保险丝：
        // 有新鲜电子秤时 AppModel 按目标克重提前停泵，1411 保险丝留足余量绝不抢跑；无秤时按 g+2×doseG 近似。DATA-S 保持原语义完全不变。
        let isWeight = isLita ? LITAControlPolicy.litaNativeUsesWeightHeader : requestedWeight
        let targetInt = (isLita && requestedWeight)
            ? Int(LITAControlPolicy.curveWeightFuseMl(forWeightG: finishValue, scaleAssisted: litaScaleAssisted, doseG: litaDoseG).rounded())
            : Int(finishValue.rounded())
        guard targetInt > 0, targetInt <= 65535 else {
            throw ModbusProtocolError.invalidArgument("目标值超出寄存器范围")
        }

        let header: [Int]
        switch format {
        case .legacy:
            header = [
                isWeight ? 0 : 1,
                1, 1, 1,
                isWeight ? 0 : targetInt,
                isWeight ? targetInt : 0,
                profile.autoLink ? 1 : 0
            ]
        case .packed:
            // Native timed stages: pressureMode(4) + timedStageMode(16) + hasWeight(256)
            let flags = (isWeight ? 0 : 1) | 4 | 16 | 256 | (profile.autoLink ? 512 : 0)
            header = [flags, isWeight ? 0 : targetInt, isWeight ? targetInt : 0, 0, 0, 0, 0, 0]
        }

        var writes: [RegisterWrite] = [RegisterWrite(address: base, values: header, usesSingleFunction: false)]
        var readback: [ReadbackBlock] = [ReadbackBlock(address: base, expected: header)]

        let nativeStages = expandedNativeProfileStages(for: profile)
        for (i, s) in nativeStages.enumerated() {
            let isLast = i == nativeStages.count - 1
            let isFlow = s.priority == .flow
            let p10 = isFlow ? 0 : Int((s.pressure * 10.0).rounded())
            let f10 = isFlow ? Int((s.flow * 10.0).rounded()) : 0
            let values: [Int]
            switch format {
            case .legacy:
                values = [max(1, s.duration), p10, f10, isLast ? 0 : s.waitAfter, isLast ? 1 : 0, isFlow ? 1 : 0]
            case .packed:
                guard (0...255).contains(p10), (0...255).contains(f10) else {
                    throw ModbusProtocolError.invalidArgument("压缩曲线压力/流量编码需为单字节")
                }
                values = [p10 | (f10 << 8), (isLast ? 1 : 0) | (isFlow ? 2 : 0), 0, max(1, s.duration), isLast ? 0 : s.waitAfter, 0, 0, 0, 0]
            }
            let address = base + 8 + i * 9
            writes.append(RegisterWrite(address: address, values: values, usesSingleFunction: false))
            readback.append(ReadbackBlock(address: address, expected: values))
        }

        // DATA-S 原生定时阶段模式 real_mode = 2（GeeFlow DATA-S 实测路径）；
        // LITA 按目标类型严格区分：水量目标 2（流量变压）、液重目标 3（称重变压）。
        let modeWord = LITAControlPolicy.stageRealMode(isWeight: isWeight, isLita: isLita)
        writes.append(RegisterWrite(address: modeAddress, values: [modeWord], usesSingleFunction: true))
        // LITA 的 reg 87 写入已由 FC06 回显确认，且激活瞬间紧贴 coil 150 前再写一次；部分固件对 87 的 FC03 读回行为未证实，故 LITA 不对 87 做 FC03 强校验。
        if !isLita {
            readback.append(ReadbackBlock(address: modeAddress, expected: [modeWord]))
        }

        var bindExtra: RegisterWrite? = nil
        if isBinding && !isLita {
            // reg 30 为 DATA-S 一键绑定标志，LITA 上语义未证实，禁止写入 LITA
            bindExtra = RegisterWrite(address: WDG.bindProfileRegister, values: [1], usesSingleFunction: false)
        }
        return ProfilePlan(base: base, format: format, writes: writes, readback: readback, bindExtraWrite: bindExtra)
    }
}

public enum ProfileShareCodec {
    private struct Envelope: Codable {
        var format: String
        var version: Int
        var profile: BrewProfile
    }

    public static func encode(_ profile: BrewProfile, pretty: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try encoder.encode(Envelope(format: "OpenDATA.Profile", version: 1, profile: profile))
    }

    public static func decode(_ data: Data) throws -> BrewProfile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let env = try? decoder.decode(Envelope.self, from: data) {
            return env.profile
        }
        if let direct = try? decoder.decode(BrewProfile.self, from: data) {
            return direct
        }
        // 兼容仅给曲线字段的最小 JSON（AI/外部工具常用）。
        let value = try JSONValue.parse(data)
        return try profile(from: value)
    }

    public static func profile(from value: JSONValue) throws -> BrewProfile {
        if let profileObj = value["profile"] { return try self.profile(from: profileObj) }
        guard value.objectValue != nil else {
            throw ModbusProtocolError.invalidArgument("配方 JSON 必须是对象")
        }
        let name = value["name"]?.stringValue ?? "AI 配方"
        let roast = value["roastTag"]?.stringValue ?? value["roast"]?.stringValue ?? "通用"
        let temp = value["brewTempC"]?.intValue ?? value["temperature"]?.intValue ?? 93
        let kindRaw = value["finishKind"]?.stringValue ?? value["targetType"]?.stringValue ?? "weight"
        let kind: FinishKind = (kindRaw == "volume" || kindRaw == "flow" || kindRaw == "ml") ? .volume : .weight
        let finish = value["finishValue"]?.doubleValue ?? value["targetYieldG"]?.doubleValue ?? value["targetWeight"]?.doubleValue ?? 36
        guard let stageArray = value["stages"]?.arrayValue, !stageArray.isEmpty, stageArray.count <= 12 else {
            throw ModbusProtocolError.invalidArgument("stages 需包含 1–12 段")
        }
        var stages: [BrewStage] = []
        for (idx, item) in stageArray.enumerated() {
            let p = item["priority"]?.stringValue ?? (item["flow"]?.doubleValue ?? 0 > 0 ? "flow" : "pressure")
            let priority: StagePriority = (p.lowercased().contains("flow") || p == "流量") ? .flow : .pressure
            let dur = item["duration"]?.intValue ?? InputSafety.safeInt(item["durationS"]?.doubleValue, default: 10)
            let pressure = InputSafety.finiteDouble(item["pressure"]?.doubleValue ?? item["pressureBar"]?.doubleValue, default: 0)
            let flow = InputSafety.finiteDouble(item["flow"]?.doubleValue ?? item["flowMlS"]?.doubleValue ?? item["flowMlPerSec"]?.doubleValue, default: 0)
            let wait = item["waitAfter"]?.intValue ?? InputSafety.safeInt(item["wait"]?.doubleValue ?? item["soak"]?.doubleValue, default: 0)
            let sw = item["stageWeightG"]?.doubleValue ?? item["stageWeight"]?.doubleValue ?? item["stageYieldG"]?.doubleValue
            stages.append(BrewStage(label: item["label"]?.stringValue ?? "阶段\(idx + 1)",
                                    duration: dur, priority: priority, pressure: pressure, flow: flow, waitAfter: wait,
                                    stageWeightG: sw))
        }
        return BrewProfile(name: name, notes: value["notes"]?.stringValue ?? value["reason"]?.stringValue ?? "",
                           roastTag: roast, brewTempC: temp, finishKind: kind, finishValue: finish,
                           autoLink: value["autoLink"]?.boolValue ?? false, stages: stages, isAI: true)
    }
}

private extension Array {
    func at(_ i: Int) -> Element? { (i >= 0 && i < count) ? self[i] : nil }
}

public extension ProfileCompiler {
    /// 把从机身 2048/2560 工作区（或 128 点自由曲线内存区）读回的字数组还原为 BrewProfile
    static func decodeWorkingProfile(words: [Int], modeValue: Int?, format: ProfileFormat,
                                     name: String, isBinding: Bool = false,
                                     banks: [Int: [Int]]? = nil,
                                     paramRegs: [Int: Int]? = nil) -> BrewProfile? {
        let modeReg = isBinding ? WDG.boundProfileModeRegister : WDG.profileModeRegister
        let effMode = modeValue ?? (paramRegs?[modeReg] ?? nil)
        let keyOffset = isBinding ? 1 : 0

        if effMode == WDG.recordingProfileMode {
            guard let banks = banks else { return nil }
            for base in WDG.freeVarBankBases {
                guard let arr = banks[base], arr.count >= WDG.fvHalfCount else { return nil }
            }
            func joined(_ pair: Int) -> [Int] { (banks[WDG.freeVarBankBases[pair * 2]] ?? []) + (banks[WDG.freeVarBankBases[pair * 2 + 1]] ?? []) }
            let pArr = joined(0)
            let vArr = joined(1)
            let wArr = joined(2)
            let fArr = joined(3)
            guard pArr.count >= WDG.fvTableSize, fArr.count >= WDG.fvTableSize else { return nil }

            let isFlow = (paramRegs?[WDG.fvControlModeBase + keyOffset] ?? 0) == 1
            let mode: StagePriority = isFlow ? .flow : .pressure
            let isWeight = (paramRegs?[WDG.freeVarFinishCondBase + keyOffset] ?? 1) == 0
            let target = paramRegs?[WDG.fvTargetValueBase + keyOffset] ?? 36
            let autoLink = (paramRegs?[WDG.fvAutoLinkBase + keyOffset] ?? 0) != 0

            // 机身表固定 128 槽：取前 127 个网格点（对应 63 秒容量），目标由机身按目标重量/水量停
            var pts: [FreeCurvePoint] = []
            for i in 0..<WDG.fvMaxPoints {
                pts.append(FreeCurvePoint(tMs: i * 500,
                                          pressure: max(0, min(12, Double(pArr[i]) / 10.0)),
                                          flow: max(0, min(12, Double(fArr[i]) / 10.0)),
                                          volumeMl: max(0, Double(vArr[i])),
                                          weightG: max(0, Double(wArr[i]))))
            }
            let rec = FreeCurveRecording(mode: mode, points: pts)
            let finishKind: FinishKind = isWeight ? .weight : .volume
            let fv: Double = target > 0 ? Double(target) : (isWeight ? 36.0 : 80.0)
            guard let built = FreeCurveLosslessBuilder.build(recording: rec, brewTempC: 93,
                                                            name: name, finishKind: finishKind, finishValue: fv) else { return nil }
            var out = built
            out.autoLink = autoLink
            out.notes = "从机身\(isBinding ? "绑定槽" : "工作槽")反向读取（原生连续曲线表）"
            return out
        }

        // 分段模式解码：优先按 header 特征判断 Legacy / Packed
        guard words.count >= 17 else { return nil }
        let isLegacyHeader = words.at(1) == 1 && words.at(2) == 1 && words.at(3) == 1
        let isLegacy = isLegacyHeader || (modeValue == nil && format == .legacy && words.at(3) == 1)
        let isWeight: Bool
        let target: Int
        let autoLink: Bool
        if isLegacy {
            isWeight = (words.at(0) ?? 1) == 0
            target = isWeight ? (words.at(5) ?? 36) : (words.at(4) ?? 60)
            autoLink = (words.at(6) ?? 0) != 0
        } else {
            let flags = words.at(0) ?? 0
            isWeight = (flags & 1) == 0
            target = isWeight ? (words.at(2) ?? 36) : (words.at(1) ?? 60)
            autoLink = (flags & 512) != 0
        }

        var stages: [BrewStage] = []
        for i in 0..<12 {
            let off = 8 + i * 9
            guard let w0 = words.at(off), let w1 = words.at(off + 1) else { break }
            let dur: Int
            let p10: Int
            let f10: Int
            let wait: Int
            let isLast: Bool
            let isFlow: Bool
            if isLegacy {
                dur = w0
                p10 = w1
                f10 = words.at(off + 2) ?? 0
                wait = words.at(off + 3) ?? 0
                isLast = (words.at(off + 4) ?? 0) == 1
                isFlow = (words.at(off + 5) ?? 0) == 1 || (p10 == 0 && f10 > 0)
            } else {
                p10 = w0 & 0xFF
                f10 = (w0 >> 8) & 0xFF
                isLast = (w1 & 1) != 0
                isFlow = (w1 & 2) != 0 || (p10 == 0 && f10 > 0)
                dur = words.at(off + 3) ?? 0
                wait = words.at(off + 4) ?? 0
            }
            if dur <= 0 || dur > 600 || p10 > 255 || f10 > 255 || (p10 == 0 && f10 == 0) { break }
            stages.append(BrewStage(label: "阶段\(stages.count + 1)", duration: dur,
                                    priority: isFlow ? .flow : .pressure,
                                    pressure: Double(p10) / 10.0, flow: Double(f10) / 10.0,
                                    waitAfter: isLast ? 0 : max(0, wait)))
            if isLast { break }
        }
        guard !stages.isEmpty else { return nil }
        let safeTarget = target > 0 ? target : 36
        return BrewProfile(name: name,
                           notes: "从机身\(isBinding ? "绑定槽" : "工作槽")反向读取（分段曲线）",
                           brewTempC: 93,
                           finishKind: isWeight ? .weight : .volume,
                           finishValue: Double(safeTarget), autoLink: autoLink, stages: stages)
    }
}
