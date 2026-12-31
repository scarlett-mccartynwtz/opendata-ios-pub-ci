import SwiftUI
import OpenDATACore

/// 温豆季 DATA-S 清洁与保养中心（对齐官方 E-Bar 清洁参数、一键清洁/反冲洗、保养提醒与维护记录）。
/// 协议依据 GeeFlow 真机实现：寄存器 0（冲水 0.1s）、1（间歇 0.1s）、2（次数）FC10 写单字，线圈 155 点动启停。
struct MaintenanceView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    @State private var editTime: Double = 4.0
    @State private var editStandby: Double = 0.0
    @State private var editCount: Int = 1
    @State private var didLoadInitialParams = false
    @State private var confirmDeepClean = false
    @State private var confirmOverwritePreset = false
    @State private var pendingOverwrite: (time: Double, standby: Double, count: Int)? = nil
    @State private var cleanStartedAt: Date? = nil
    @State private var cleanExpectedSec: Double = 0
    @State private var confirmClearLogs = false

    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private var connected: Bool { machine.isConnected || machine.isMockMode }

    private var customValidationMessage: String? {
        CleaningProgramLogic.validationMessage(timeS: editTime, standbyS: editStandby, count: editCount)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    statusBanner
                    if machine.runStatus == .cleaning || (cleanStartedAt != nil && cleanExpectedSec > 0) {
                        activeCleaningCard
                    }
                    quickCleanSection
                    customParamsSection
                    reminderSection
                    maintenanceLogSection
                }
                .padding(16)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.studioPage(scheme).ignoresSafeArea())
            .navigationTitle("清洁与保养")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                if !didLoadInitialParams {
                    editTime = machine.config.cleaningTimeS
                    editStandby = machine.config.cleaningStandbyS
                    editCount = machine.config.cleaningCount
                    didLoadInitialParams = true
                }
                if connected, !machine.isMockMode {
                    model.runAsyncAction("读取机身清洁参数") {
                        _ = try await machine.refreshConfig(timeout: 1.5)
                        await MainActor.run {
                            editTime = machine.config.cleaningTimeS
                            editStandby = machine.config.cleaningStandbyS
                            editCount = machine.config.cleaningCount
                        }
                    }
                }
            }
            .alert("确认开始深度清洁（反冲洗）？", isPresented: $confirmDeepClean) {
                Button("取消", role: .cancel) {}
                Button("确认启动") {
                    let p = CleaningProgramLogic.deepDefault
                    launchTemporaryCleaning(kind: "deep", timeS: Int(p.timeS), standbyS: Int(p.standbyS), count: Int(p.count), label: "深度清洁")
                }
            } message: {
                Text("请先在冲煮头手柄安装盲碗并加入适量咖啡机清洁粉。本次临时按冲水 \(Int(CleaningProgramLogic.deepDefault.timeS))s / 间歇 \(Int(CleaningProgramLogic.deepDefault.standbyS))s × \(Int(CleaningProgramLogic.deepDefault.count)) 次执行，清洁结束后会自动恢复机身原清洁参数；结束后建议再执行一次日常清水冲洗。")
            }
            .alert("确认保存并启动自定义清洁？", isPresented: $confirmOverwritePreset) {
                Button("取消", role: .cancel) { pendingOverwrite = nil }
                Button("保存并启动") {
                    if let p = pendingOverwrite {
                        launchCleaning(kind: "custom", timeS: p.time, standbyS: p.standby, count: p.count, writeFirst: true, label: "自定义清洁")
                    }
                    pendingOverwrite = nil
                }
            } message: {
                if let p = pendingOverwrite {
                    Text("将写入机身清洁参数并立即启动：冲水 \(Int(p.time))s / 间歇 \(Int(p.standby))s × \(p.count) 次。请确认手柄已安装盲碗并加入清洁粉。")
                } else {
                    Text("将保存自定义清洁参数并启动，请确认已安装盲碗。")
                }
            }
            .alert("确认清空全部保养记录？", isPresented: $confirmClearLogs) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) { model.clearMaintenanceLogs() }
            } message: {
                Text("本地保养历史记录将被清除，此操作不可撤销（不会修改咖啡机机身参数）。")
            }
        }
    }

    // MARK: - 1. 状态与连接横幅

    private var statusBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle()
                    .fill(machine.isReady ? Color.green : (connected ? Color.orange : Color.gray))
                    .frame(width: 9, height: 9)
                Text(machine.isMockMode ? "演示模式" : (machine.isReady ? "DATA 已连接就绪" : (machine.isConnected ? "连接中…" : "未连接咖啡机")))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.studioInk(scheme))
                Spacer()
                Text("状态：\(machine.runStatus.label)")
                    .font(.caption)
                    .foregroundColor(Theme.studioMuted(scheme))
            }
            HStack(spacing: 8) {
                Label(model.settings.isSupplyMode ? "上水模式（缺水报警已关闭）" : "水箱模式",
                      systemImage: model.settings.isSupplyMode ? "drop.circle.fill" : "tank.fill")
                    .font(.caption)
                    .foregroundColor(Theme.studioMuted(scheme))
                Spacer()
                if !connected {
                    Button("去连接咖啡机") {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            model.isQuickConnectPresented = true
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.studioPrimary(scheme))
                }
            }
            Text("提示：清洁与深度反冲洗期间请不要萃取。若官方温豆季 E-Bar 正在连接机器，蓝牙会被独占，请先彻底退出官方 App。")
                .font(.caption2)
                .foregroundColor(Theme.studioMuted(scheme))
        }
        .padding(14)
        .studioCardStyle(scheme: scheme, radius: 14)
    }

    private var activeCleaningCard: some View {
        TimelineView(.periodic(from: Date(), by: 1.0)) { context in
            let elapsed = cleanStartedAt.map { context.date.timeIntervalSince($0) } ?? 0
            let progress = cleanExpectedSec > 0 ? min(1.0, elapsed / cleanExpectedSec) : 0
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.title3.weight(.bold))
                        .foregroundColor(.orange)
                    Text(machine.runStatus == .cleaning ? "咖啡机正在执行清洁循环" : "清洁程序运行计时中")
                        .font(.headline)
                        .foregroundColor(Theme.studioInk(scheme))
                    Spacer()
                    Button("停止清洁") {
                        model.runAsyncAction("停止清洁", successText: "已发送停止清洁指令") {
                            try await machine.stopCleaningIfActive()
                            await MainActor.run { cleanStartedAt = nil }
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.red)
                    .clipShape(Capsule())
                }
                if cleanExpectedSec > 0 {
                    ProgressView(value: progress)
                        .tint(.orange)
                    Text(String(format: "预计总时长 %.0f 秒，已进行 %.0f 秒（进度为本地估算，停止以机身水泵声为准）", cleanExpectedSec, min(elapsed, cleanExpectedSec)))
                        .font(.caption2)
                        .foregroundColor(Theme.studioMuted(scheme))
                }
            }
            .padding(14)
            .background(Theme.studioCard(scheme))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.orange.opacity(0.6), lineWidth: 1.5))
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    // MARK: - 2. 一键清洁（机身当前参数 / 日常 / 深度）

    private var quickCleanSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("一键清洁").font(.headline).foregroundColor(Theme.studioInk(scheme))
                Spacer()
                Text("机身当前：\(String(format: "%.1f", machine.config.cleaningTimeS))s / 停 \(String(format: "%.1f", machine.config.cleaningStandbyS))s × \(machine.config.cleaningCount)")
                    .font(.caption2)
                    .foregroundColor(Theme.studioMuted(scheme))
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                cleanActionTile(title: "冲煮头快冲", subtitle: "不改参数，用机身设定", detail: "冲水 \(String(format: "%.1f", machine.config.cleaningTimeS))s × \(machine.config.cleaningCount)", icon: "drop.fill", color: .blue) {
                    guard connected else { model.showToast("请先连接咖啡机"); return }
                    model.runAsyncAction("冲煮头快冲", successText: "已点动启动冲煮头快冲") {
                        try await machine.startCleaningProgram(timeS: machine.config.cleaningTimeS,
                                                               standbyS: machine.config.cleaningStandbyS,
                                                               count: machine.config.cleaningCount,
                                                               writeSettingsFirst: false)
                        await MainActor.run {
                            cleanStartedAt = Date()
                            cleanExpectedSec = (machine.config.cleaningTimeS + machine.config.cleaningStandbyS) * Double(machine.config.cleaningCount)
                            _ = model.recordMaintenanceLog(kind: "quick", timeS: machine.config.cleaningTimeS,
                                                           standbyS: machine.config.cleaningStandbyS,
                                                           count: machine.config.cleaningCount, note: "使用机身原参数一键冲洗")
                        }
                    }
                }

                cleanActionTile(title: "日常清水冲洗", subtitle: "冲 5s · 停 5s × 3", detail: "临时参数 · 结束自动恢复原设置", icon: "sparkles", color: .green) {
                    launchTemporaryCleaning(kind: "daily", timeS: 5, standbyS: 5, count: 3, label: "日常清洁")
                }

                cleanActionTile(title: "深度清洁反冲洗", subtitle: "冲 10s · 停 10s × 5", detail: "需盲碗 + 清洁粉", icon: "flame.fill", color: .orange) {
                    guard connected else { model.showToast("请先连接咖啡机"); return }
                    confirmDeepClean = true
                }
            }

            if machine.runStatus != .idle && machine.runStatus != .unknown {
                Text("当前机器正在「\(machine.runStatus.label)」，清洁启动按钮已锁定。如需更换清洁参数，请先完成或停止当前运行。")
                    .font(.caption2)
                    .foregroundColor(.orange)
            }
        }
        .padding(14)
        .studioCardStyle(scheme: scheme, radius: 14)
    }

    private func cleanActionTile(title: String, subtitle: String, detail: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        let locked = machine.runStatus != .idle && machine.runStatus != .unknown
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon).foregroundColor(color)
                    Text(title).font(.subheadline.weight(.semibold)).foregroundColor(Theme.studioInk(scheme))
                    Spacer()
                }
                Text(subtitle).font(.caption).foregroundColor(Theme.studioMuted(scheme))
                Text(detail).font(.caption2.weight(.medium)).foregroundColor(color)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(scheme == .dark ? 0.13 : 0.08))
            .clipShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .disabled(!connected || model.isActionBusy || locked)
        .opacity(!connected || locked ? 0.5 : 1.0)
    }

    // MARK: - 3. 清洁参数读写（寄存器 0/1/2）

    private var customParamsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("清洁程序参数（对应机身参数 0 / 1 / 2）")
                .font(.headline)
                .foregroundColor(Theme.studioInk(scheme))

            VStack(spacing: 10) {
                paramSliderRow(title: "单次冲水时间", value: $editTime, range: 1...60, step: 0.5, unit: "s", regText: "寄存器 0 = \(Int((editTime * 10).rounded()))")
                paramSliderRow(title: "间歇停止时间", value: $editStandby, range: 0...60, step: 0.5, unit: "s", regText: "寄存器 1 = \(Int((editStandby * 10).rounded()))")
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("循环次数").font(.subheadline).foregroundColor(Theme.studioInk(scheme))
                        Text("寄存器 2 = \(editCount)（整数）").font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                    }
                    Spacer()
                    Stepper(value: $editCount, in: CleaningProgramLogic.countRange) {
                        Text("\(editCount) 次").font(.subheadline.weight(.semibold)).foregroundColor(Theme.studioInk(scheme))
                    }
                    .frame(maxWidth: 180)
                }
            }

            if let msg = customValidationMessage {
                Text(msg).font(.caption).foregroundColor(.orange)
            }

            HStack(spacing: 10) {
                Button {
                    guard connected, !machine.isMockMode else { model.showToast("演示模式显示当前模拟参数"); return }
                    model.runAsyncAction("读取清洁参数", successText: "已从机身读取最新清洁参数") {
                        let c = try await machine.refreshConfig(timeout: 1.5)
                        await MainActor.run {
                            editTime = c.cleaningTimeS
                            editStandby = c.cleaningStandbyS
                            editCount = c.cleaningCount
                        }
                    }
                } label: {
                    Label("读取参数", systemImage: "arrow.down.circle")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .foregroundColor(Theme.studioInk(scheme))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Theme.actionIdleBg(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!connected || model.isActionBusy)

                Button {
                    guard connected else { model.showToast("请先连接咖啡机"); return }
                    model.runAsyncAction("保存清洁参数", successText: "清洁参数已写入机身（未启动）") {
                        try await machine.setCleaningSettings(timeS: editTime, standbyS: editStandby, count: editCount)
                    }
                } label: {
                    Text("仅保存不启动")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(Theme.studioInk(scheme))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Theme.actionIdleBg(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!connected || model.isActionBusy || customValidationMessage != nil || (machine.runStatus != .idle && machine.runStatus != .unknown))
                .opacity(!connected || customValidationMessage != nil ? 0.5 : 1.0)

                Button {
                    guard connected else { model.showToast("请先连接咖啡机"); return }
                    pendingOverwrite = (editTime, editStandby, editCount)
                    confirmOverwritePreset = true
                } label: {
                    Text("保存并启动")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.studioOnPrimary(scheme))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Theme.studioPrimary(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!connected || model.isActionBusy || customValidationMessage != nil || (machine.runStatus != .idle && machine.runStatus != .unknown))
                .opacity(!connected || customValidationMessage != nil ? 0.5 : 1.0)
            }
        }
        .padding(14)
        .studioCardStyle(scheme: scheme, radius: 14)
    }

    private func paramSliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, unit: String, regText: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline).foregroundColor(Theme.studioInk(scheme))
                Spacer()
                Text(String(format: "%.1f %@", value.wrappedValue, unit)).font(.subheadline.weight(.semibold)).foregroundColor(Theme.studioInk(scheme))
            }
            Slider(value: value, in: range, step: step)
            Text(regText).font(.caption2).foregroundColor(Theme.studioMuted(scheme))
        }
    }

    // MARK: - 4. 保养提醒

    private func reminderStatusText(days: Int) -> (String, Color) {
        if days < 0 { return ("已逾期 \(-days) 天，建议尽快清洁", .red) }
        if days == 0 { return ("今天到期，建议安排清洁", .orange) }
        if days <= 2 { return ("还剩 \(days) 天到期", .orange) }
        return ("还剩 \(days) 天到期", .green)
    }

    private var reminderSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("保养提醒").font(.headline).foregroundColor(Theme.studioInk(scheme))

            VStack(spacing: 8) {
                Toggle("日常清水冲洗提醒", isOn: Binding(
                    get: { model.settings.dailyCleanReminderOn },
                    set: { on in
                        model.settings.dailyCleanReminderOn = on
                        if on && model.settings.lastDailyCleanAt == nil { model.settings.lastDailyCleanAt = Date() }
                    }
                ))
                .foregroundColor(Theme.studioInk(scheme))
                if model.settings.dailyCleanReminderOn {
                    Stepper("间隔 \(model.settings.dailyCleanIntervalDays) 天提醒一次", value: Binding(
                        get: { model.settings.dailyCleanIntervalDays },
                        set: { model.settings.dailyCleanIntervalDays = min(60, max(1, $0)) }
                    ), in: 1...60)
                    .font(.caption)
                    .foregroundColor(Theme.studioMuted(scheme))
                    let days = MaintenanceReminderLogic.daysRemaining(lastDone: model.settings.lastDailyCleanAt, intervalDays: model.settings.dailyCleanIntervalDays, now: Date())
                    let info = reminderStatusText(days: days)
                    HStack {
                        Text(info.0).font(.caption.weight(.medium)).foregroundColor(info.1)
                        Spacer()
                        Button("跳过本次") { model.skipMaintenanceReminder(deep: false) }
                            .font(.caption)
                    }
                }
            }

            Divider()

            VStack(spacing: 8) {
                Toggle("深度清洁（反冲洗）提醒", isOn: Binding(
                    get: { model.settings.deepCleanReminderOn },
                    set: { on in
                        model.settings.deepCleanReminderOn = on
                        if on && model.settings.lastDeepCleanAt == nil { model.settings.lastDeepCleanAt = Date() }
                    }
                ))
                .foregroundColor(Theme.studioInk(scheme))
                if model.settings.deepCleanReminderOn {
                    Stepper("间隔 \(model.settings.deepCleanIntervalDays) 天提醒一次", value: Binding(
                        get: { model.settings.deepCleanIntervalDays },
                        set: { model.settings.deepCleanIntervalDays = min(365, max(1, $0)) }
                    ), in: 1...365)
                    .font(.caption)
                    .foregroundColor(Theme.studioMuted(scheme))
                    let days = MaintenanceReminderLogic.daysRemaining(lastDone: model.settings.lastDeepCleanAt, intervalDays: model.settings.deepCleanIntervalDays, now: Date())
                    let info = reminderStatusText(days: days)
                    HStack {
                        Text(info.0).font(.caption.weight(.medium)).foregroundColor(info.1)
                        Spacer()
                        Button("跳过本次") { model.skipMaintenanceReminder(deep: true) }
                            .font(.caption)
                    }
                }
            }

            Text("计时保存在本机。执行日常清洁会刷新日常计时；执行深度反冲洗会同时刷新日常和深度计时（深洁已包含冲煮头冲洗）。")
                .font(.caption2)
                .foregroundColor(Theme.studioMuted(scheme))
        }
        .padding(14)
        .studioCardStyle(scheme: scheme, radius: 14)
    }

    // MARK: - 5. 本地维护记录

    private var maintenanceLogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("维护记录（\(model.maintenanceLogs.count)）")
                    .font(.headline)
                    .foregroundColor(Theme.studioInk(scheme))
                Spacer()
                if !model.maintenanceLogs.isEmpty {
                    Button("清空") { confirmClearLogs = true }
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            if model.maintenanceLogs.isEmpty {
                Text("暂无清洁维护记录。在本页或手控页成功启动一次清洁程序后，会自动记录参数与时间。")
                    .font(.caption)
                    .foregroundColor(Theme.studioMuted(scheme))
                    .padding(.vertical, 6)
            } else {
                ForEach(model.maintenanceLogs.prefix(30)) { entry in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(entry.kindLabel)
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(entry.kind == "deep" ? .orange : Theme.studioPrimary(scheme))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((entry.kind == "deep" ? Color.orange : Theme.studioPrimary(scheme)).opacity(0.12))
                                    .clipShape(Capsule())
                                Text(dateFormatter.string(from: entry.startedAt))
                                    .font(.caption2)
                                    .foregroundColor(Theme.studioMuted(scheme))
                            }
                            Text(entry.kind == "autoFlush"
                                 ? "低压冲水降温 \(Int(entry.timeS))s\(entry.note.isEmpty ? "" : " · \(entry.note)")"
                                 : "冲水 \(String(format: "%.1f", entry.timeS))s · 间歇 \(String(format: "%.1f", entry.standbyS))s · 循环 \(entry.count) 次\(entry.note.isEmpty ? "" : " · \(entry.note)")")
                                .font(.caption)
                                .foregroundColor(Theme.studioInk(scheme))
                        }
                        Spacer()
                        Button {
                            model.maintenanceLogs.removeAll { $0.id == entry.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(Theme.studioMuted(scheme))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 4)
                    if entry.id != model.maintenanceLogs.prefix(30).last?.id { Divider() }
                }
            }
        }
        .padding(14)
        .studioCardStyle(scheme: scheme, radius: 14)
    }

    // MARK: - 统一启动与记录

    private func launchCleaning(kind: String, timeS: Double, standbyS: Double, count: Int, writeFirst: Bool, label: String) {
        guard connected else { model.showToast("请先连接咖啡机"); return }
        model.runAsyncAction(label, successText: "\(label)已启动") {
            try await machine.startCleaningProgram(timeS: timeS, standbyS: standbyS, count: count, writeSettingsFirst: writeFirst)
            await MainActor.run {
                cleanStartedAt = Date()
                cleanExpectedSec = (timeS + standbyS) * Double(count)
                _ = model.recordMaintenanceLog(kind: kind, timeS: timeS, standbyS: standbyS, count: count)
                editTime = timeS
                editStandby = standbyS
                editCount = count
            }
        }
    }

    /// 快捷预设冲洗：临时改写参数并在清洁结束自动恢复机身原参数（不覆盖用户机身存储）
    private func launchTemporaryCleaning(kind: String, timeS: Int, standbyS: Int, count: Int, label: String) {
        guard connected else { model.showToast("请先连接咖啡机"); return }
        model.runAsyncAction(label, successText: "\(label)已启动（完成后恢复机身原清洁参数）") {
            try await machine.runCleaningWithTempSettings(timeS: timeS, standbyS: standbyS, count: count)
            await MainActor.run {
                cleanStartedAt = Date()
                cleanExpectedSec = Double(timeS + standbyS) * Double(count)
                _ = model.recordMaintenanceLog(kind: kind, timeS: Double(timeS), standbyS: Double(standbyS), count: count, note: "临时参数，结束后恢复原设置")
            }
        }
    }
}
