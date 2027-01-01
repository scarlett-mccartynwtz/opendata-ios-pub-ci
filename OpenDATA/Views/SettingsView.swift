// Settings categories & Open MCP Scope model adapted from OpenHOYI (GPL-2.0).
import SwiftUI
import OpenDATACore
import UIKit

/// 手动可选机型：DATA-S、LITA BA / BR（国内）与 LA / LR（带热水）全部开放；异常旧记忆机型兜底附加
func machineModelPickerOptions(_ current: WendougeeMachineModel) -> [WendougeeMachineModel] {
    let base = WendougeeMachineModel.userSelectable
    return base.contains(current) ? base : base + [current]
}

/// 三机型直选按钮（不再用下拉 Picker 藏住 L 系机型）：两个 L 机型与 DATA-S 同屏直接可见可点
struct ModelDirectSelectButtons: View {
    let machine: MachineManager
    let onToast: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    private func subLabel(_ m: WendougeeMachineModel) -> String {
        switch m {
        case .dataS: return "变压+变流"
        case .litaBA: return "双泵·变压变流"
        case .litaBR: return "单泵·仅变压"
        case .litaLA: return "双泵·带热水"
        case .litaLR: return "单泵·带热水"
        default: return m.isSinglePump ? "单泵·仅变压" : "双泵·变压变流"
        }
    }

    private func chunks3(_ arr: [WendougeeMachineModel]) -> [[WendougeeMachineModel]] {
        guard !arr.isEmpty else { return [] }
        return stride(from: 0, to: arr.count, by: 3).map { Array(arr[$0 ..< min($0 + 3, arr.count)]) }
    }

    @ViewBuilder
    private func modelChip(_ m: WendougeeMachineModel) -> some View {
        let sel = machine.machineModel == m
        Button {
            machine.setActiveModelForCurrent(m)
            onToast("当前机型已设为 \(m.pickerLabel)")
        } label: {
            VStack(spacing: 3) {
                Text(m.displayName)
                    .font(.system(size: 14, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(subLabel(m))
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundColor(sel ? Theme.studioOnPrimary(scheme) : Theme.studioInk(scheme))
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background(sel ? Theme.studioPrimary(scheme) : Theme.studioCard(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(sel ? Color.clear : Theme.studioBorder(scheme), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        let opts = machineModelPickerOptions(machine.machineModel)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("当前机型").font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.studioInk(scheme))
                Spacer()
                Text("点选切换并记忆").font(.system(size: 11)).foregroundColor(Theme.studioMuted(scheme))
            }
            VStack(spacing: 8) {
                ForEach(Array(chunks3(opts).enumerated()), id: \.offset) { _, rowOpts in
                    HStack(spacing: 8) {
                        ForEach(rowOpts, id: \.self) { m in
                            modelChip(m)
                        }
                        if rowOpts.count < 3 {
                            ForEach(0 ..< (3 - rowOpts.count), id: \.self) { _ in
                                Color.clear
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 56)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager
    @EnvironmentObject private var scale: DirectScaleManager
    @EnvironmentObject private var grinder: DirectGrinderManager
    @EnvironmentObject private var mcp: LocalMCPServer
    @EnvironmentObject private var ai: AIAssistant

    @State private var apiKeyInput = ""
    @State private var showKeyPlaintext = false
    @State private var showAIAdvanced = false
    @State private var showClearKeyConfirm = false
    @FocusState private var aiFieldFocus: AIField?
    @State private var testingAI = false
    @State private var aiTestResult = ""
    @State private var aiConfiguredIDs: Set<String> = []

    private enum AIField: Hashable { case key, model, url }

    private var capabilitySummaryText: String {
        let base = machine.capabilities.supportsFlowControl ? "变压 + 变流" : "单泵 · 仅变压"
        return machine.capabilities.supportsHotWater ? base + " · 带热水" : base
    }
    @State private var mcpEnabled = UserDefaults.standard.bool(forKey: "mcpEnabled")
    @State private var grinderBridgeOn = false
    @State private var diagURL: URL? = nil
    @State private var isExportingDiag = false
    @State private var diagShareItem: DiagShareItem? = nil
    @State private var showClearShotsConfirm = false
    @State private var showClosedLoopSheet = false
    @State private var selectedSettingsCategory: SettingsCategoryFilter = .all
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                settingsNavigationShell {
            Form {
                if selectedSettingsCategory == .all || selectedSettingsCategory == .appearance {
                Section {
                    Picker("外观模式", selection: $model.settings.appearanceMode) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }
                    HStack(spacing: 12) {
                        ForEach(OHThemeKey.allCases, id: \.self) { key in
                            Button { model.settings.accentName = key.rawValue } label: {
                                VStack(spacing: 5) {
                                    Circle().fill(key.accent).frame(width: 30, height: 30)
                                        .overlay(Circle().stroke(model.settings.accentName == key.rawValue ? Color.primary : Color.clear, lineWidth: 2).padding(-4))
                                    Text(key.title).font(.caption2)
                                }.frame(maxWidth: .infinity)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.vertical, 6)
                    Toggle("底部导航显示「豆子」", isOn: $model.settings.showBeansInNav)
                    Toggle("导航显示「秤」", isOn: $model.settings.showScaleInNav)
                    Toggle("导航显示「磨豆机」", isOn: $model.settings.showGrinderInNav)
                } header: {
                    Label("外观与导航", systemImage: "paintpalette").font(.subheadline.bold())
                }
                }
                if selectedSettingsCategory == .all || selectedSettingsCategory == .brew {
                Section {
                    Button {
                        showClosedLoopSheet = true
                    } label: {
                        HStack {
                            Label("跨杯自动闭环调参（L1 / L2 / L3）", systemImage: "arrow.triangle.2.circlepath")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    .foregroundStyle(Color.primary)
                    Picker("新闭环默认自主等级", selection: $model.settings.defaultAutonomyRaw) {
                        Text("L1 仅建议").tag(1)
                        Text("L2 半自动（默认）").tag(2)
                        Text("L3 全自动（需秤）").tag(3)
                    }
                    Text("曲线画线平滑开关在「萃取工作台 → 显示曲线 → OpenHOYI 显示增强」中，此处不再重复。")
                        .font(.caption2).foregroundStyle(Theme.muted)
                } header: {
                    Label("萃取进阶与闭环", systemImage: "slider.horizontal.below.rectangle").font(.subheadline.bold())
                }
                }
                if selectedSettingsCategory == .all || selectedSettingsCategory == .device {
                Section {
                    HStack {
                        Text("咖啡机状态").font(.subheadline)
                        Spacer()
                        Text(machine.isConnected ? (machine.isMockMode ? "演示模式" : "已连接") : "未连接").font(.caption).foregroundStyle(Theme.muted)
                    }
                    ModelDirectSelectButtons(machine: machine, onToast: { msg in model.showToast(msg) })
                    HStack {
                        Text("当前机型能力").font(.subheadline)
                        Spacer()
                        Text(capabilitySummaryText)
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    if machine.modelIsUncertain {
                        Text("广播名未明确区分 DATA / LITA，当前机型为推测值；若识别不对请手动选一次，会自动按机器 MAC/UUID 记忆。")
                            .font(.caption2).foregroundStyle(.orange)
                    }
                    Toggle("演示模式（模拟当前机型运行）", isOn: Binding(
                        get: { model.settings.isMockMode },
                        set: { v in model.settings.isMockMode = v; machine.setMockMode(v) }
                    ))
                    Toggle("自动重连上次咖啡机", isOn: $model.settings.autoReconnect)
                    Toggle("电子秤断开后自动重连", isOn: $model.settings.scaleAutoReconnect)
                    Picker("曲线协议格式覆盖", selection: $model.settings.profileFormatOverride) {
                        Text("自动（按固件判断）").tag("auto")
                        Text("经典格式").tag("legacy")
                        Text("新版压缩格式").tag("packed")
                    }
                    .disabled(machine.machineModel.isLita)
                    if machine.machineModel.isLita {
                        Text("LITA 固定使用经典 Legacy 曲线格式（GeeFlow 协议一致），自动锁定。")
                            .font(.caption2).foregroundStyle(Theme.muted)
                    }
                    VStack(alignment: .leading) {
                        Text("自动压力硬上限：\(String(format: "%.1f", model.settings.maxAutoPressure)) bar").font(.subheadline)
                        Slider(value: $model.settings.maxAutoPressure, in: 5...10.5, step: 0.5)
                    }
                    HStack { Text("水温容差（±°C）"); Spacer(); Stepper("\(String(format: "%.1f", model.settings.brewTempTolerance))", value: $model.settings.brewTempTolerance, in: 0.1...5, step: 0.1) }
                    HStack { Text("无秤液重曲线泵水量上限（mL）"); Spacer(); Stepper("\(Int(model.settings.volumeCeilingMl))", value: $model.settings.volumeCeilingMl, in: 60...200, step: 5) }
                    Toggle("定重自动提前补偿（按流速预估停泵延迟）", isOn: $model.settings.autoWeightLeadEnabled)
                    HStack {
                        Text("定重额外提前量")
                        Spacer()
                        Text(model.settings.weightAdvanceG == 0 ? "0.0g（标准）" : String(format: "%+.1fg", model.settings.weightAdvanceG))
                            .foregroundStyle(Theme.muted)
                    }
                    Slider(value: $model.settings.weightAdvanceG, in: -5...10, step: 0.5)
                    Text("液重自停与秤屏/大字使用同一锁定零点；自动前馈补偿停泵链路与余液滴落，偏差可用上方额外提前量微调。按总注水量（mL）停泵请在「曲线编辑器 → 总注水量 (mL)」按曲线开启，无需电子秤，跟随曲线保存，此处不再重复。")
                        .font(.caption2).foregroundStyle(Theme.muted)
                    Toggle("萃取与手滑时屏幕常亮", isOn: $model.settings.keepScreenOnDuringBrew)
                    if !machine.machineModel.isLita {
                        Toggle("萃取后自动冲水降温", isOn: $model.settings.autoFlushEnabled)
                        if model.settings.autoFlushEnabled {
                            Stepper("冲水倒计时 \(model.settings.autoFlushDelayS) 秒", value: $model.settings.autoFlushDelayS, in: 3...15, step: 1)
                            Text("单杯萃取结束回到待机后倒计时，按 4 秒 / 2.5 bar 低压冲水（结束后自动恢复机身 M 键原参数），可点屏幕顶部胶囊随时取消；连杯闭环与清洁后不会触发。")
                                .font(.caption2).foregroundStyle(Theme.muted)
                        }
                    }

                    Toggle("全速加热（关闭为脉冲加热）", isOn: Binding(
                        get: { machine.config.heatingModeFullSpeed },
                        set: { v in model.runAsyncAction("设置加热模式") { try await machine.setHeatingFullSpeed(v) } }
                    ))
                    if machine.capabilities.supportsAgileRing {
                        Toggle("智能拨环（LITA 拨环，reg 28）", isOn: Binding(
                            get: { machine.config.agileRingEnabled ?? false },
                            set: { v in model.runAsyncAction("设置智能拨环") { try await machine.setAgileRingEnabled(v) } }
                        ))
                    }
                    Picker("供水模式", selection: Binding(
                        get: { model.settings.waterSupplyMode },
                        set: { v in model.setWaterSupplyMode(v) }
                    )) {
                        Text("水箱模式").tag("tank")
                        Text("上水模式").tag("supply")
                    }
                    .pickerStyle(.segmented)

                    Toggle("缺水报警保护（官方参数）", isOn: Binding(
                        get: { model.settings.isSupplyMode ? false : machine.config.waterAlarmEnabled },
                        set: { v in model.runAsyncAction("设置缺水报警") { try await machine.setWaterAlarmEnabled(v) } }
                    ))
                    .disabled(model.settings.isSupplyMode)

                    Button {
                        model.isMaintenancePresented = true
                    } label: {
                        Label("清洁程序与反冲洗保养（官方清洁参数/提醒/记录）", systemImage: "sparkles")
                            .font(.subheadline)
                    }

                    NavigationLink {
                        BrewSafetyCheckSettingsView()
                            .environmentObject(model)
                            .environmentObject(machine)
                    } label: {
                        Label("萃取前检查（安全自检）", systemImage: "checklist")
                            .font(.subheadline)
                    }

                    Toggle("机身桥接磨豆机（仅 BGM_/Milo）", isOn: Binding(
                        get: { grinderBridgeOn },
                        set: { v in grinderBridgeOn = v; model.runAsyncAction("桥接开关") { try await machine.setGrinderBridgeEnabled(v) } }
                    ))
                    if !machine.foundGrinderNames.isEmpty {
                        ForEach(machine.foundGrinderNames, id: \.self) { name in
                            HStack { Text(name).font(.caption); Spacer(); Button("连接") { model.runAsyncAction("连接磨豆机") { try await machine.connectMachineScale(named: name) } }.font(.caption).buttonStyle(.bordered) }
                        }
                    } else if grinderBridgeOn {
                        Button("扫描磨豆机") { model.runAsyncAction("扫描磨豆机") { try await machine.scanMachineGrinders() } }.font(.caption)
                    }
                } header: {
                    Label("咖啡机与安全保护", systemImage: "slider.horizontal.3").font(.subheadline.bold())
                } footer: {
                    Text(model.settings.isSupplyMode
                         ? "当前为上水模式（外接水桶/净水器供水）：已自动关闭缺水报警保护，并屏蔽 E1 缺水与 E8 水位异常报警，不再触发缺水停萃。切回水箱模式将自动恢复缺水报警。"
                         : "官方锅炉参数 5.2：全速加热升温快，脉冲加热更平稳；缺水报警开启后，触发缺水仍允许应急出水 150mL 再停泵保护。")
                }
                }
                if selectedSettingsCategory == .all || selectedSettingsCategory == .device {
                Section {
                    NavigationLink {
                        GrinderView(pushedInNavigation: true)
                            .environmentObject(model)
                            .environmentObject(grinder)
                    } label: {
                        HStack {
                            Label("磨豆机控制台与连接（BOOKOO Motto80）", systemImage: "gearshape.2").font(.subheadline)
                            Spacer()
                            Text(grinder.isDemoMode ? "演示中" : (grinder.isConnected ? "已连接" : "未连接"))
                                .font(.caption)
                                .foregroundStyle(grinder.isConnected || grinder.isDemoMode ? Theme.readyGreen : Theme.muted)
                        }
                    }
                    Text("扫描、连接、断开与研磨参数统一在磨豆机控制台内操作，此处不再重复。Motto80 用手机蓝牙直连，可与 BOOKOO 秤和咖啡机同时连接。")
                        .font(.caption2).foregroundStyle(Theme.muted)
                } header: {
                    Label("磨豆机", systemImage: "gearshape.2").font(.subheadline.bold())
                }
                }
                if selectedSettingsCategory == .all || selectedSettingsCategory == .bean {
                Section {
                    Button {
                        model.activeBeanBarVisible = true
                    } label: {
                        Label("今日豆单 / DATA BAR（莫兰迪豆卡与下杯提醒）", systemImage: "cup.and.saucer")
                            .font(.subheadline)
                    }
                    NavigationLink {
                        PourOverSEQView().environmentObject(model)
                    } label: {
                        Label("手冲 SEQ 编排与 xBloom 配方导入", systemImage: "drop.triangle")
                            .font(.subheadline)
                    }
                    NavigationLink {
                        PrinterSettingsView().environmentObject(model)
                    } label: {
                        Label("曲线杯贴打印机（小票机 / 硕方 T50）", systemImage: "printer")
                            .font(.subheadline)
                    }
                } header: {
                    Label("豆单、手冲与杯贴", systemImage: "sparkles")
                } footer: {
                    Text("有效出杯自动扣豆（冲洗/极短记录不误扣）；选豆自动带出默认曲线，并可依据上次口感给出下杯调参提醒。")
                }
                }
                if selectedSettingsCategory == .all || selectedSettingsCategory == .bean {
                Section {
                    Toggle("萃取后自动扣减当前豆余量", isOn: $model.settings.autoDeductBeanAfterBrew)
                        .tint(Theme.accent(model.settings.accentName))
                } header: {
                    Label("豆子库存联动", systemImage: "scalemass")
                } footer: {
                    Text("使用指定豆或默认豆萃取时，出杯后按开萃锁定的本杯粉量自动扣除对应豆子余量（手动提前停杯也扣；冲洗/清洁/演示/空放不扣）。可在「豆子库存」页查看实时开关与台账来源。")
                }
                }
                if selectedSettingsCategory == .all || selectedSettingsCategory == .ai {
                Section {
                    // 1. 选择服务商（2 列网格一屏看全，绿点表示已保存 Key）
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("1. 选择服务商")
                                .font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                            Spacer(minLength: 0)
                            Circle().fill(Theme.readyGreen).frame(width: 7, height: 7)
                            Text("已存 Key").font(.caption2).foregroundStyle(Theme.muted)
                        }
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                            ForEach(AIProviderCatalog.presets) { p in
                                providerChip(p)
                            }
                        }
                        Text(model.settings.aiPreset.note)
                            .font(.caption2).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // 2. 填写 API Key（获取链接在旁，粘贴/显隐方便，输入即自动保存不丢字）
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("2. 填写 API Key")
                                .font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                            Spacer(minLength: 0)
                            if !model.settings.aiPreset.helpURL.isEmpty, let helpURL = URL(string: model.settings.aiPreset.helpURL) {
                                Link("去官网获取 Key ↗", destination: helpURL).font(.caption)
                            }
                        }

                        HStack(spacing: 8) {
                            Group {
                                if showKeyPlaintext {
                                    TextField(model.settings.aiPreset.keyPlaceholder, text: $apiKeyInput)
                                        .focused($aiFieldFocus, equals: .key)
                                } else {
                                    SecureField(model.settings.aiPreset.keyPlaceholder, text: $apiKeyInput)
                                        .focused($aiFieldFocus, equals: .key)
                                }
                            }
                            .font(.body.monospaced())
                            .autocapitalization(.none)
                            .disableAutocorrection(true)

                            if !apiKeyInput.isEmpty {
                                Button { showKeyPlaintext.toggle() } label: {
                                    Image(systemName: showKeyPlaintext ? "eye.slash" : "eye")
                                        .font(.subheadline).foregroundStyle(Theme.muted)
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                            }
                            if UIPasteboard.general.hasStrings {
                                Button {
                                    let clip = UIPasteboard.general.string ?? ""
                                    apiKeyInput = clip
                                    applyKeyInputToKeychain()
                                    aiFieldFocus = nil
                                    model.showToast(clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "剪贴板为空" : "已粘贴并自动保存 Key")
                                } label: {
                                    Text("粘贴").font(.caption.weight(.medium)).foregroundColor(accentTint)
                                        .padding(.horizontal, 9).padding(.vertical, 5)
                                        .background(accentTint.opacity(0.12)).clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Color.gray.opacity(0.08)).clipShape(RoundedRectangle(cornerRadius: 10))
                        .onChange(of: apiKeyInput) { _ in
                            applyKeyInputToKeychain()
                        }

                        HStack(spacing: 6) {
                            if model.ai.hasAPIKey {
                                Image(systemName: "checkmark.circle.fill").font(.caption2).foregroundColor(Theme.readyGreen)
                                Text(apiKeyInput.isEmpty ? "原 Key 仍保留在钥匙串（尾号 \(apiKeySuffix)），输入新 Key 即替换" : "已自动保存到钥匙串（尾号 \(apiKeySuffix)）")
                                    .font(.caption2).foregroundColor(Theme.readyGreen)
                                Spacer(minLength: 0)
                                Button("清除 Key") { showClearKeyConfirm = true }
                                    .font(.caption2).buttonStyle(.plain).foregroundStyle(Theme.dangerRed)
                            } else if !apiKeyInput.isEmpty {
                                Text("正在输入…")
                                    .font(.caption2).foregroundStyle(Theme.muted)
                                Spacer(minLength: 0)
                            } else {
                                Text("粘贴或输入后自动保存到本机钥匙串")
                                    .font(.caption2).foregroundStyle(Theme.muted)
                                Spacer(minLength: 0)
                            }
                        }
                    }

                    // 3. 选择模型（胶囊全部平铺换行展示，不藏进横向滚动）
                    VStack(alignment: .leading, spacing: 8) {
                        Text("3. 选择模型")
                            .font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                        TextField("", text: $model.settings.aiModel,
                                  prompt: Text(model.settings.aiPreset.model.isEmpty ? "必填：输入模型 ID，如 deepseek-chat / gpt-4o" : "模型名称：可手填，或点下方推荐模型").font(.callout))
                            .focused($aiFieldFocus, equals: .model)
                            .autocapitalization(.none).disableAutocorrection(true)
                            .font(.callout.monospaced())
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(Color.gray.opacity(0.08)).clipShape(RoundedRectangle(cornerRadius: 10))

                        if !model.settings.aiPreset.models.isEmpty {
                            AIChipFlow(spacing: 6) {
                                ForEach(model.settings.aiPreset.models, id: \.self) { m in
                                    let selected = model.settings.aiModel == m
                                    Button {
                                        model.settings.aiModel = m
                                    } label: {
                                        Text(m)
                                            .font(.caption2.monospaced())
                                            .padding(.horizontal, 10).padding(.vertical, 6)
                                            .background(selected ? accentTint : Color.gray.opacity(0.12))
                                            .foregroundColor(selected ? Color.white : Color.primary)
                                            .clipShape(Capsule())
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // 4. 接口地址与协议（普通服务商默认折叠；自定义接口自动展开）
                    DisclosureGroup(isExpanded: $showAIAdvanced) {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("接口协议", selection: $model.settings.aiProtocolKind) {
                                Text("OpenAI 兼容").tag("openai")
                                Text("Anthropic Claude").tag("anthropic")
                            }
                            .pickerStyle(.segmented)

                            TextField("API Base URL", text: $model.settings.aiBaseURL,
                                      prompt: Text("https://api.example.com/v1"))
                                .focused($aiFieldFocus, equals: .url)
                                .keyboardType(.URL).autocapitalization(.none).disableAutocorrection(true)
                                .font(.callout.monospaced())
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .background(Color.gray.opacity(0.08)).clipShape(RoundedRectangle(cornerRadius: 10))

                            Text("支持根域名、…/v1 或完整 /chat/completions、/v1/messages 地址（/responses 结尾会自动转为 chat/completions）。火山方舟模型名须填控制台 ep- 接入点 ID；Kimi 官方请填 https://api.moonshot.cn/v1 。")
                                .font(.caption2).foregroundStyle(Theme.muted)
                                .fixedSize(horizontal: false, vertical: true)

                            if model.settings.aiProviderID != "custom" {
                                HStack {
                                    Spacer(minLength: 0)
                                    Button("恢复官方默认接口与模型") {
                                        let p = model.settings.aiPreset
                                        model.settings.aiBaseURL = p.baseURL
                                        model.settings.aiModel = p.model
                                        model.settings.aiProtocolKind = p.protocolKind.rawValue
                                        model.showToast("已恢复 \(p.shortTitle) 默认接口与模型")
                                    }
                                    .font(.caption).buttonStyle(.bordered)
                                }
                            }
                        }
                        .padding(.top, 8)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.settings.aiProviderID == "custom" ? "接口地址与协议（自定义接口必填）" : "接口地址与协议（高级，默认无需改）")
                                .font(.subheadline)
                            Text(model.settings.aiBaseURL.isEmpty ? "尚未填写 Base URL" : model.settings.aiBaseURL)
                                .font(.caption2.monospaced()).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                    }

                    // 5. 测试连接主按钮与结果反馈
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            runAITest()
                        } label: {
                            HStack(spacing: 8) {
                                if testingAI {
                                    ProgressView().tint(.white)
                                }
                                Text(testingAI ? "正在测试 \(model.settings.aiProviderShortTitle)…" : "测试连接")
                                    .font(.body.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity).frame(height: 40)
                        }
                        .buttonStyle(.borderedProminent).tint(accentTint)

                        if !aiTestResult.isEmpty {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: aiTestResult.contains("连接成功") ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.caption).foregroundColor(aiTestResult.contains("连接成功") ? Theme.readyGreen : Theme.dangerRed)
                                Text(aiTestResult)
                                    .font(.caption)
                                    .foregroundColor(aiTestResult.contains("连接成功") ? Theme.readyGreen : Theme.dangerRed)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    DisclosureGroup("拍照识豆模型（视觉模型，免手输识别豆袋）") {
                        BeanVisionSettingsFields(embeddedInForm: true, model: model, ai: ai)
                            .padding(.vertical, 4)
                    }

                    Toggle("萃取完成后自动请求 AI 复盘（需已配置 Key）", isOn: $model.settings.autoReviewAfterShot)
                    Text("隐私说明：开启 AI 后，你的提问、相关曲线文档、所选历史采样摘要会发送至你选择的 \(model.settings.aiPreset.title) 服务器；不会自动把聊天记录写入机器。各服务商的 Key 按服务商分开保存在本机 iOS 钥匙串中，切换服务商互不影响。")
                        .font(.caption2).foregroundStyle(Theme.muted)
                } header: {
                    Label("AI 助手（DATA.AI）", systemImage: "sparkles").font(.subheadline.bold())
                }
                .id("aiProviderSection")
                }
                if selectedSettingsCategory == .all || selectedSettingsCategory == .ai {
                Section {
                    Toggle("开启 Open MCP 局域网服务", isOn: Binding(
                        get: { mcpEnabled },
                        set: { v in
                            mcpEnabled = v
                            UserDefaults.standard.set(v, forKey: "mcpEnabled")
                            if v { mcp.start(port: model.settings.mcpPort) } else { mcp.stop() }
                        }
                    ))
                    if mcp.isRunning {
                        HStack { Text("端点"); Spacer(); Text(mcp.endpointText).font(.caption.monospaced()).textSelection(.enabled) }
                        HStack { Text("Token"); Spacer(); Text(String(mcp.token.prefix(10)) + "…").font(.caption.monospaced()) }
                        Button("复制 Token 到剪贴板") { UIPasteboard.general.string = mcp.token; model.showToast("Token 已复制") }
                        Button("重新生成 Token") { mcp.regenerateToken(); model.showToast("已生成新 Token，请同步更新客户端配置") }
                        Text("已服务请求 \(mcp.requestsServed) 次 · \(mcp.statusText)").font(.caption2).foregroundStyle(Theme.muted)
                    }
                    Picker("监听端口", selection: $model.settings.mcpPort) {
                        ForEach([18765, 18766, 19090, 8765], id: \.self) { p in Text(String(p)).tag(p) }
                    }.disabled(mcp.isRunning)
                    Text("客户端 MCP 配置参考：{\"mcpServers\":{\"opendata\":{\"url\":\"\(mcp.endpointText.isEmpty ? "http://手机IP:18765/mcp" : mcp.endpointText)\",\"headers\":{\"Authorization\":\"Bearer <Token>\"}}}}")
                        .font(.caption2.monospaced()).foregroundStyle(Theme.muted)

                    Text("Scope 授权范围").font(.caption.bold()).foregroundStyle(Theme.muted)
                    Toggle("propose：提交曲线/豆子/复盘提案（仅进收件箱）", isOn: $model.settings.mcpAllowPropose)
                    Toggle("write:curves：直接写本地自定义曲线草稿库（不动机器）", isOn: $model.settings.mcpAllowWriteCurves)
                    Toggle("write:notes：直接更新历史复盘备注与评分", isOn: $model.settings.mcpAllowWriteNotes)
                    Toggle("write:beans：修改本地豆仓与准备粉量", isOn: $model.settings.mcpAllowWriteBeans)
                    Toggle("disconnect：允许断开蓝牙链路（不含停萃指令）", isOn: $model.settings.mcpAllowDisconnect)

                    Text("与 OpenHOYI 一致的安全红线：Open MCP 不提供启动萃取、停止萃取或修改锅炉加热开关/温度的工具。提案必须进待确认收件箱，由你在 App 原生界面确认。")
                        .font(.caption2).foregroundStyle(Theme.dangerRed)
                } header: {
                    Label("Open MCP 外部工具接入", systemImage: "network").font(.subheadline.bold())
                }
                }
                if selectedSettingsCategory == .all || selectedSettingsCategory == .about {
                Section {
                    Button {
                        guard !isExportingDiag else { return }
                        isExportingDiag = true
                        Task { @MainActor in
                            do {
                                let url = try await machine.exportDiagnostics()
                                diagURL = url
                                diagShareItem = DiagShareItem(url: url)
                            } catch {
                                model.showToast("生成诊断文件失败：\(error.localizedDescription)")
                            }
                            isExportingDiag = false
                        }
                    } label: {
                        HStack {
                            Label(isExportingDiag ? "正在采集寄存器与日志…" : "生成并分享「不出水诊断」文件", systemImage: "square.and.arrow.up")
                            Spacer()
                            if isExportingDiag { ProgressView() }
                        }
                    }
                    .disabled(isExportingDiag)
                    Text("远程排查「不出水」专用：先连上咖啡机复现一次不出水（等出现失败提示或约 15 秒后再回来点），点上方按钮会直接弹出分享面板，选微信把 .txt 文件发给开发者即可。文件内含机型识别、固件与寄存器回执、脉冲参数、最近启动失败记录与 Modbus 收发帧，比截图完整得多。")
                        .font(.caption2).foregroundStyle(Theme.muted)
                    if let url = diagURL {
                        ShareLink(item: url) { Label("重新分享刚生成的诊断文件", systemImage: "doc.share") }
                    }
                    Link("DATA-S 协议参考：Wendougee SDK", destination: URL(string: "https://github.com/Wendougee/wendougee-sdk")!)
                    Link("OpenHOYI 开源原型（GPL-2.0）", destination: URL(string: "https://github.com/boolean93/openhoyi")!)
                    Link("BOOKOO Motto80 官方 BLE 协议（MIT）", destination: URL(string: "https://github.com/BooKooCode/OpenSource")!)
                    Link("Acaia Open Protocol 官方规范与 SDK", destination: URL(string: "https://github.com/acaia/AcaiaSDK")!)
                    HStack {
                        Text("版本").font(.subheadline)
                        Spacer()
                        Text("\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.12.20") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "88")) · Studio UI").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Text("本 App 基于 OpenHOYI（GPL-2.0-only）的界面、图标、表盘、提示词与工具/权限架构移植并适配温豆季 DATA-S，非 OpenHOYI 或温豆季官方出品。协议实现参考公开开源社区资料，尚未经你的真机全面回归，请先使用演示模式和小粉量测试。")
                        .font(.caption2).foregroundStyle(Theme.muted)
                } header: {
                    Label("诊断、来源与关于", systemImage: "doc.text.magnifyingglass").font(.subheadline.bold())
                }
                }
            }
            .navigationTitle("设置")
            .sheet(isPresented: $showClosedLoopSheet) {
                NavigationStack {
                    ClosedLoopView()
                        .environmentObject(model)
                        .environmentObject(model.closedLoop)
                        .environmentObject(machine)
                }
            }
            .sheet(item: $diagShareItem) { item in
                ActivityShareSheet(activityItems: [item.url])
            }
            .tint(Color(uiColor: UIColor { trait in
                trait.userInterfaceStyle == .dark
                    ? UIColor(red: 0x6E / 255, green: 0xB4 / 255, blue: 1.0, alpha: 1)
                    : UIColor(red: 0x11 / 255, green: 0x11 / 255, blue: 0x13 / 255, alpha: 1)
            }))
            .onAppear {
                mcpEnabled = UserDefaults.standard.bool(forKey: "mcpEnabled")
                grinderBridgeOn = (machine.integrationFlags & 0x01) != 0
                model.ai.app = model
                model.ai.refreshKeyState()
                refreshAIKeyStatus()
                loadCurrentProviderKey()
                handleAIScrollRequest(proxy: proxy)
            }
            .onChange(of: machine.integrationFlags) { flags in
                grinderBridgeOn = (flags & 0x01) != 0
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opendata.openAISettings"))) { _ in
                loadCurrentProviderKey()
                handleAIScrollRequest(proxy: proxy)
            }
            .confirmationDialog("确定清除 \(model.settings.aiProviderShortTitle) 已保存的 API Key？", isPresented: $showClearKeyConfirm, titleVisibility: .visible) {
                Button("清除 Key", role: .destructive) {
                    model.ai.saveAPIKey("")
                    apiKeyInput = ""
                    aiTestResult = ""
                    refreshAIKeyStatus()
                    model.showToast("已清除当前服务商 Key")
                }
                Button("取消", role: .cancel) {}
            }
                }
            }
        }
    }

    // MARK: - OpenHOYI 式一/二/三级设置菜单索引（一级分类 → 二级 Section 分组 → 三级参数行）

    private var isWideSettingsLayout: Bool {
        horizontalSizeClass == .regular
    }

    @ViewBuilder
    private func settingsNavigationShell<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            if !isWideSettingsLayout {
                settingsCategoryCapsuleBar
            }
            HStack(spacing: 0) {
                if isWideSettingsLayout {
                    settingsCategorySidebar
                        .frame(width: 164)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                    Divider()
                }
                VStack(spacing: 0) {
                    content()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var settingsCategoryCapsuleBar: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(SettingsCategoryFilter.allCases) { cat in
                        let chosen = selectedSettingsCategory == cat
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                selectedSettingsCategory = cat
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: cat.iconName)
                                    .font(.system(size: 12, weight: .medium))
                                Text(cat.rawValue)
                                    .font(.system(size: 12.5, weight: chosen ? .semibold : .medium))
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 34)
                            .background(chosen ? Theme.accent(model.settings.accentName) : Color(uiColor: .secondarySystemGroupedBackground))
                            .foregroundStyle(chosen ? Color.white : Color.primary)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
            Divider().opacity(0.5)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var settingsCategorySidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                Text("设置分类")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 12)
                    .padding(.top, 14)
                    .padding(.bottom, 6)
                ForEach(SettingsCategoryFilter.allCases) { cat in
                    let chosen = selectedSettingsCategory == cat
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            selectedSettingsCategory = cat
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: cat.iconName)
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: 20)
                            Text(cat.rawValue)
                                .font(.system(size: 13.5, weight: chosen ? .semibold : .regular))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(chosen ? Theme.accent(model.settings.accentName).opacity(0.12) : Color.clear)
                        .foregroundStyle(chosen ? Theme.accent(model.settings.accentName) : Color.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 20)
            }
            .padding(.horizontal, 8)
        }
    }

    private var accentTint: Color { Theme.accent(model.settings.accentName) }

    private var apiKeySuffix: String {
        let key = model.ai.getAPIKey()
        return key.count <= 4 ? key : String(key.suffix(4))
    }

    private func refreshAIKeyStatus() {
        var ids = Set<String>()
        for p in AIProviderCatalog.presets where model.ai.hasAPIKey(for: p.id) {
            ids.insert(p.id)
        }
        aiConfiguredIDs = ids
    }

    /// 切换服务商：先改 providerID 再回填该家已存 Key（此时 getAPIKey() 已是新家的值，不会误写覆盖）
    private func selectProvider(_ p: AIProviderPreset) {
        if model.settings.aiProviderID != p.id {
            model.settings.aiProviderID = p.id
        }
        loadCurrentProviderKey()
        aiTestResult = ""
        showAIAdvanced = (p.id == "custom")
        model.ai.refreshKeyState()
        refreshAIKeyStatus()
    }

    private func loadCurrentProviderKey() {
        apiKeyInput = model.ai.getAPIKey()
        aiFieldFocus = nil
        if model.settings.aiProviderID == "custom" {
            showAIAdvanced = true
        }
    }

    /// 仅当输入了非空且与当前已存 Key 不同步的文本时写入钥匙串；清空输入框不删除已存 Key（删除走「清除 Key」确认）
    private func applyKeyInputToKeychain() {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != model.ai.getAPIKey() else { return }
        model.ai.saveAPIKey(trimmed)
        refreshAIKeyStatus()
    }

    private func runAITest() {
        applyKeyInputToKeychain()
        aiFieldFocus = nil
        guard model.ai.hasAPIKey else {
            aiTestResult = "请先填写或粘贴 API Key（可点上方「去官网获取 Key」申请）。"
            return
        }
        guard !model.settings.aiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showAIAdvanced = true
            aiTestResult = "请先填写 API Base URL 接口地址。"
            return
        }
        guard !model.settings.aiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            aiTestResult = "请先填写或点选一个模型名称后再测试。"
            return
        }
        testingAI = true
        aiTestResult = ""
        Task { @MainActor in
            let r = await model.testAIConnection()
            aiTestResult = r
            testingAI = false
        }
    }

    private func handleAIScrollRequest(proxy: ScrollViewProxy) {
        guard UserDefaults.standard.bool(forKey: "opendata.pendingAISectionScroll") else { return }
        UserDefaults.standard.set(false, forKey: "opendata.pendingAISectionScroll")
        selectedSettingsCategory = .ai
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            withAnimation {
                proxy.scrollTo("aiProviderSection", anchor: .top)
            }
        }
    }

    @ViewBuilder
    private func providerChip(_ p: AIProviderPreset) -> some View {
        let isCur = model.settings.aiProviderID == p.id
        let configured = aiConfiguredIDs.contains(p.id)
        Button {
            selectProvider(p)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(configured ? Theme.readyGreen : Color.gray.opacity(0.35))
                    .frame(width: 7, height: 7)
                Text(p.shortTitle)
                    .font(.caption.weight(isCur ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if p.id == "custom" {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 9)).opacity(0.75)
                }
            }
            .frame(maxWidth: .infinity).frame(height: 32)
            .background(isCur ? accentTint : Color.gray.opacity(0.11))
            .foregroundColor(isCur ? Color.white : Color.primary)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// 简单自适应流式布局（iOS 16 兼容）：模型胶囊按宽度自动换行全部展示
private struct AIChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowH + spacing
                rowH = 0
            }
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
        return CGSize(width: width, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowH + spacing
                rowH = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}


// MARK: - 设置二级菜单：萃取前安全自检（只读查看，不启动机器）
struct BrewSafetyCheckSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager

    private var selectedCurve: BrewProfile {
        model.allProfiles.first(where: { $0.id == model.selectedProfileID }) ?? model.selectedProfile
    }

    private var checks: [SafetyCheck] {
        let snap = model.currentScaleSnapshot()
        return SafetyGate.evaluate(
            snapshot: SafetySnapshot(
                isConnected: machine.isConnected || machine.isMockMode,
                isReady: machine.isReady || machine.isMockMode,
                status: machine.runStatus,
                errorCode: machine.effectiveErrorCode,
                brewTempC: machine.telemetry.brewTempC,
                targetBrewTempC: machine.config.brewTempTarget,
                brewBoilerEnabled: machine.config.brewBoilerEnabled || machine.isMockMode,
                pressureBar: machine.telemetry.pressureBar,
                telemetryAgeS: machine.telemetryAgeSeconds,
                hasFreshScale: snap.hasFresh,
                scaleAgeS: snap.age,
                scaleWeightG: snap.weight,
                profileUploaded: true,
                readbackVerified: true
            ),
            profile: selectedCurve,
            autonomy: .l2SemiAuto,
            requireReadback: false,
            maxPressureCap: model.settings.maxAutoPressure,
            brewTempToleranceC: model.settings.brewTempTolerance
        )
    }

    private var blockCount: Int { checks.filter { !$0.passed && $0.blocking }.count }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { _ in
            Form {
                Section {
                    Picker("检查目标曲线", selection: Binding(
                        get: { model.selectedProfileID },
                        set: { model.selectedProfileID = $0 }
                    )) {
                        ForEach(SinglePumpVisibilityPolicy.visibleProfiles(model.allProfiles, supportsFlowControl: machine.capabilities.supportsFlowControl)) { p in
                            Text(p.name).tag(p.id)
                        }
                    }
                    HStack {
                        Text("咖啡机").font(.subheadline)
                        Spacer()
                        Text(machine.isMockMode ? "演示模式" : (machine.isConnected ? "已连接 · \(String(format: "%.0f", machine.telemetry.brewTempC))°C" : "未连接"))
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    HStack {
                        Text("电子秤").font(.subheadline)
                        Spacer()
                        let snap = model.currentScaleSnapshot()
                        Text(snap.hasFresh ? "读数新鲜 \(String(format: "%.1f", snap.weight)) g" : "未连接 / 读数非新鲜")
                            .font(.caption).foregroundStyle(snap.hasFresh ? Theme.readyGreen : Theme.muted)
                    }
                } header: {
                    Text("自检对象与设备状态")
                }

                Section {
                    ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: c.passed ? "checkmark.circle.fill" : (c.blocking ? "xmark.circle.fill" : "exclamationmark.circle.fill"))
                                .foregroundStyle(c.passed ? Theme.readyGreen : (c.blocking ? Color.red : Color.orange))
                                .font(.system(size: 18))
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(c.title).font(.subheadline)
                                Text(c.detail).font(.caption).foregroundStyle(Theme.muted)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HStack {
                        Text("萃取前检查结果")
                        Spacer()
                        Text(blockCount == 0 ? "无阻塞项" : "\(blockCount) 项阻塞")
                            .font(.caption).foregroundStyle(blockCount == 0 ? Theme.readyGreen : Color.red)
                    }
                } footer: {
                    Text("此页面仅用于查看萃取前状态自检，不会向咖啡机下发曲线或启动萃取。正式萃取请进入萃取工作台；启动时仍会强制执行安全门禁保护（缺水/故障拦截、无秤按液重防超萃等）。")
                }
            }
            .navigationTitle("萃取前检查")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}


private struct DiagShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = vc.view
        return vc
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// 设置页一级分类索引（与 Form 内原 Section 一一映射，分类仅为视图筛选，不复制不改动原业务逻辑）
private enum SettingsCategoryFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case device = "设备与机器"
    case brew = "萃取与冲煮"
    case bean = "豆子与手冲"
    case ai = "AI 与工具"
    case appearance = "外观与导航"
    case about = "维护与关于"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .device: return "slider.horizontal.3"
        case .brew: return "slider.horizontal.below.rectangle"
        case .bean: return "cup.and.saucer"
        case .ai: return "sparkles"
        case .appearance: return "paintpalette"
        case .about: return "gearshape.2"
        }
    }
}
