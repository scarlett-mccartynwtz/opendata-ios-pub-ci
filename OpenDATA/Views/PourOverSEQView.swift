import SwiftUI
import OpenDATACore

/// 手冲 SEQ（≤10 段变温变流）编排 + xBloom 分享链接导入 + 双模式执行页。
/// 入口位于曲线库管理弹窗与设置二级菜单，不改动任何既有详情页样式。
/// 外包装壳：统一复用 AppModel 级共享执行器，使「关弹窗后台继续跑」与「跨页胶囊点回弹窗」在所有 3 个入口行为一致。
struct PourOverSEQView: View {
    var initialProfile: BrewProfile? = nil
    @EnvironmentObject private var model: AppModel

    var body: some View {
        PourOverSEQContentView(initialProfile: initialProfile, runner: model.pourOverRunner)
            .environmentObject(model)
    }
}

private struct PourOverSEQContentView: View {
    var initialProfile: BrewProfile? = nil
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var runner: PourOverSEQRunner

    init(initialProfile: BrewProfile?, runner: PourOverSEQRunner) {
        self.initialProfile = initialProfile
        self._runner = ObservedObject(wrappedValue: runner)
    }

    @State private var mode: String = "machine" // "machine" | "guide"
    @State private var doseG: Double = 15
    @State private var seqName: String = "我的手冲 SEQ"
    @State private var steps: [PourOverStepSpec] = []
    @State private var xbloomLink: String = ""
    @State private var isImporting = false
    @State private var importNotices: [String] = []
    @State private var importError: String? = nil
    @State private var savedToast: String? = nil
    @State private var showHistoryPicker = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if runner.isRunning || runner.isCompleted || runner.errorText != nil {
                    liveRunPanel
                }

                // 模式与粉量卡
                VStack(alignment: .leading, spacing: 12) {
                    Text("冲煮模式").font(.system(size: 15, weight: .bold)).foregroundColor(Theme.ink)
                    Picker("模式", selection: $mode) {
                        if model.machine.capabilities.supportsFlowControl {
                            Text("机器变流自动手冲").tag("machine")
                        }
                        Text("手动壶冲 App 引导").tag("guide")
                    }
                    .pickerStyle(.segmented)
                    .disabled(runner.isRunning)
                    .onAppear {
                        if !model.machine.supportsLiveFreeSession || !model.machine.capabilities.supportsFlowControl {
                            if mode == "machine" { mode = "guide" }
                        }
                    }
                    .onChange(of: mode) { m in
                        if m == "machine" && !model.machine.supportsLiveFreeSession {
                            mode = "guide"
                            model.showToast(LITAControlPolicy.seqAutoUnsupportedMessage)
                        } else if m == "machine" && !model.machine.capabilities.supportsFlowControl {
                            mode = "guide"
                            model.showToast("\(model.machine.machineModel.displayName) 为单泵机型，不支持机器变流自动手冲，已切换为手动壶冲引导")
                        }
                    }
                    .onChange(of: model.machine.capabilities.supportsFlowControl) { ok in
                        if !ok && mode == "machine" { mode = "guide" }
                    }

                    Text(mode == "machine"
                         ? "通过机身自由变流按段目标水量精准切流、按段设定水温（段间浸泡暂停进水）。支持最多 10 段、相邻水温平滑过渡。按机身停止键会立即结束且不自动重启（需双泵机型）。"
                         : "不控制咖啡机水泵，只按你的注水量/时间提示每段水量与水温。连接蓝牙电子秤后可自动识别每段水量并推进。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.muted)

                    HStack {
                        Text("咖啡粉量").font(.system(size: 14, weight: .medium))
                        Spacer()
                        Stepper(value: $doseG, in: 5...40, step: 1) {
                            Text(String(format: "%.0f g", doseG))
                                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        }
                        .fixedSize()
                    }
                    .disabled(runner.isRunning)

                    HStack {
                        summaryPill(title: "总水量", value: "\(totalWaterMl) ml")
                        summaryPill(title: "粉水比", value: String(format: "1:%.1f", doseG > 0 ? Double(totalWaterMl) / doseG : 0))
                        summaryPill(title: "段数", value: "\(steps.count) 段")
                    }

                    TextField("配方名称", text: $seqName)
                        .textFieldStyle(.plain)
                        .padding(10)
                        .background(Theme.adaptivePageBg)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .font(.system(size: 14, weight: .medium))
                        .disabled(runner.isRunning)
                }
                .padding(16)
                .background(Theme.softCard)
                .clipShape(RoundedRectangle(cornerRadius: 18))

                // xBloom 分享导入卡
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("导入 xBloom 分享配方", systemImage: "link.badge.plus")
                            .font(.system(size: 15, weight: .bold))
                        Spacer()
                        if isImporting { ProgressView() }
                    }
                    Text("支持 xBloom 分享链接（?id=... 或整段分享文案）以及 collective.xbloom.com/recipe/数字 链接。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.muted)

                    TextField("粘贴 xBloom 分享链接或文案…", text: $xbloomLink, axis: .vertical)
                        .lineLimit(2...4)
                        .font(.system(size: 12))
                        .padding(10)
                        .background(Theme.adaptivePageBg)
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                    Button {
                        importXBloom()
                    } label: {
                        HStack {
                            Spacer()
                            if isImporting { ProgressView().tint(.white).padding(.trailing, 6) }
                            Text(isImporting ? "正在解析并拉取配方…" : "拉取并转换为 SEQ")
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                        }
                        .padding(.vertical, 10)
                        .background(Theme.ink)
                        .foregroundColor(Color(uiColor: .systemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(isImporting || xbloomLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || runner.isRunning)

                    if let err = importError {
                        Text(err).font(.system(size: 12, weight: .medium)).foregroundColor(Theme.stopRed)
                    }
                    ForEach(importNotices, id: \.self) { n in
                        HStack(alignment: .top, spacing: 6) {
                            Text("•").foregroundColor(Theme.morandiWarmOat)
                            Text(n).font(.system(size: 11)).foregroundColor(Theme.muted)
                        }
                    }
                }
                .padding(16)
                .background(Theme.softCard)
                .clipShape(RoundedRectangle(cornerRadius: 18))

                // 内置灵感模板
                VStack(alignment: .leading, spacing: 10) {
                    Text("灵感起手模板").font(.system(size: 15, weight: .bold))
                    Text("基于手冲经典思路重组的 DATA-S 手冲变温段，点击载入后仍可自由增删调整。")
                        .font(.system(size: 11)).foregroundColor(Theme.muted)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(PourOverSEQLogic.starterProfiles) { tpl in
                                Button {
                                    loadProfileIntoEditor(tpl, setName: true)
                                } label: {
                                    Text(tpl.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(Theme.adaptivePageBg)
                                        .clipShape(Capsule())
                                        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .disabled(runner.isRunning)
                            }
                        }
                    }
                    Button {
                        showHistoryPicker = true
                    } label: {
                        Label("从已有本地曲线复制水量生成 SEQ", systemImage: "square.stack.3d.up")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .disabled(runner.isRunning)
                }
                .padding(16)
                .background(Theme.softCard)
                .clipShape(RoundedRectangle(cornerRadius: 18))

                // 段编排列表
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("分段编排（\(steps.count)/10）").font(.system(size: 15, weight: .bold))
                        Spacer()
                        if hasLargeTempJump {
                            Button {
                                let raw = steps.map { $0.temperatureC }
                                let smoothed = PourOverSEQLogic.smoothTemperatures(raw).temps
                                for idx in steps.indices { steps[idx].temperatureC = smoothed[idx] }
                            } label: {
                                Text("平滑水温差 ≤5°C").font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    let issues = PourOverSEQLogic.validationIssues(steps: steps)
                    ForEach(issues, id: \.self) { msg in
                        Text(msg).font(.system(size: 11)).foregroundColor(Theme.warningBorder)
                    }

                    ForEach(steps.indices, id: \.self) { idx in
                        if idx < steps.count { stepEditorRow(idx: idx) }
                    }

                    Button {
                        addStep()
                    } label: {
                        HStack {
                            Image(systemName: "plus.circle.fill")
                            Text(steps.count >= 10 ? "已达 10 段上限" : "添加一段（当前 \(steps.count) 段）")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                    }
                    .disabled(steps.count >= 10 || runner.isRunning)
                }
                .padding(16)
                .background(Theme.softCard)
                .clipShape(RoundedRectangle(cornerRadius: 18))

                // 操作按钮
                HStack(spacing: 12) {
                    Button {
                        saveAsProfile()
                    } label: {
                        Text("保存到曲线库")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.ink, lineWidth: 1.2))
                    }
                    .disabled(runner.isRunning)

                    Button {
                        startSEQ()
                    } label: {
                        Text(runner.isRunning ? "正在手冲中…" : "开始手冲 SEQ")
                            .font(.system(size: 15, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(runner.isRunning ? Theme.muted : Theme.ink)
                            .foregroundColor(Color(uiColor: .systemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(runner.isRunning)
                }

                if let toast = savedToast {
                    Text(toast).font(.system(size: 12, weight: .medium)).foregroundColor(Theme.readyGreen)
                }
            }
            .padding(16)
            .padding(.bottom, 30)
        }
        .background(Theme.adaptivePageBg)
        .navigationTitle("手冲 SEQ")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if steps.isEmpty {
                if let launch = initialProfile, !PourOverSEQLogic.steps(from: launch).isEmpty {
                    loadProfileIntoEditor(launch, setName: true)
                    if !model.machine.supportsLiveFreeSession { mode = "guide" }
                    else if let m = launch.pourOverMode { mode = m }
                } else if runner.isRunning, let rp = runner.profile {
                    loadProfileIntoEditor(rp, setName: true)
                    mode = runner.mode
                    doseG = runner.doseG
                } else if let p = PourOverSEQLogic.starterProfiles.first {
                    loadProfileIntoEditor(p, setName: true)
                } else {
                    steps = [
                        PourOverStepSpec(label: "闷蒸", volumeMl: 45, temperatureC: 93, flowMlS: 3.5, restAfterSeconds: 30),
                        PourOverStepSpec(label: "第二段", volumeMl: 75, temperatureC: 92, flowMlS: 4.0, restAfterSeconds: 15),
                        PourOverStepSpec(label: "第三段", volumeMl: 80, temperatureC: 91, flowMlS: 4.0, restAfterSeconds: 0)
                    ]
                    seqName = "浅烘三段手冲"
                }
                if runner.isRunning {
                    doseG = runner.doseG
                } else if initialProfile == nil {
                    doseG = model.preparedBean?.doseGrams ?? model.settings.beanInput.doseG
                }
            }
            if !model.machine.supportsLiveFreeSession, mode == "machine" { mode = "guide" }
        }
        .onDisappear {
            // 机器自动 SEQ（"machine"）由共享 runner 托管在后台继续执行（带 480s 超时熔断、锅炉门禁与失败确认停泵），
            // 关闭弹窗不再停水；手动壶冲引导（"guide"）依赖本页计时提醒，关窗即收尾。
            if runner.isRunning, mode != "machine" {
                runner.stop(cancelOnly: false)
                model.pourOverLogContext?.endedAt = Date()
            }
        }
        .onReceive(runner.$isRunning) { running in
            if !running, model.pourOverLogContext != nil {
                model.pourOverLogContext?.endedAt = Date()
            }
        }
        .sheet(isPresented: $showHistoryPicker) {
            NavigationStack {
                List(SinglePumpVisibilityPolicy.visibleProfiles(model.allProfiles, supportsFlowControl: model.machine.capabilities.supportsFlowControl)) { p in
                    Button {
                        copyWaterFromProfile(p)
                        showHistoryPicker = false
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.name).font(.system(size: 14, weight: .medium)).foregroundColor(Theme.ink)
                            Text("\(p.stages.count) 段 · 约 \(Int(p.plannedWallDuration))s").font(.system(size: 11)).foregroundColor(Theme.muted)
                        }
                    }
                }
                .navigationTitle("选择参考曲线")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("取消") { showHistoryPicker = false }
                    }
                }
            }
        }
    }

    // MARK: - 子视图

    private var totalWaterMl: Int { steps.reduce(0) { $0 + $1.volumeMl } }

    private var hasLargeTempJump: Bool {
        guard steps.count >= 2 else { return false }
        for i in 1..<steps.count {
            if abs(steps[i].temperatureC - steps[i - 1].temperatureC) > PourOverSEQLogic.maxAdjacentTempDiffC { return true }
        }
        return false
    }

    private func summaryPill(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundColor(Theme.ink)
            Text(title).font(.system(size: 10)).foregroundColor(Theme.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Theme.adaptivePageBg)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func stepEditorRow(idx: Int) -> some View {
        let step = steps[idx]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("第 \(idx + 1) 段" + (idx == 0 ? " · 闷蒸/首段" : ""))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Theme.ink)
                Spacer()
                if steps.count > 1 {
                    Button {
                        guard !runner.isRunning else { return }
                        steps.remove(at: idx)
                    } label: {
                        Image(systemName: "minus.circle").foregroundColor(Theme.muted)
                    }
                    .buttonStyle(.plain)
                    .disabled(runner.isRunning)
                }
            }

            HStack {
                Text("水量").font(.system(size: 12)).foregroundColor(Theme.muted).frame(width: 34, alignment: .leading)
                Stepper(value: bindingVolume(idx), in: 2...800, step: 5) {
                    Text("\(step.volumeMl) ml").font(.system(size: 13, weight: .semibold).monospacedDigit())
                }
            }

            HStack {
                Text("水温").font(.system(size: 12)).foregroundColor(Theme.muted).frame(width: 34, alignment: .leading)
                Stepper(value: bindingTemp(idx), in: Double(PourOverSEQLogic.minTempC)...Double(PourOverSEQLogic.maxTempC), step: 1) {
                    Text("\(step.temperatureC)°C").font(.system(size: 13, weight: .semibold).monospacedDigit())
                }
            }

            if mode == "machine" && !model.machine.capabilities.supportsFlowControl {
                Text("\(model.machine.machineModel.displayName) 为单泵机型，机器变流自动手冲不可用，请使用手动壶冲引导。")
                    .font(.caption).foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if mode == "machine" {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("流速").font(.system(size: 12)).foregroundColor(Theme.muted).frame(width: 34, alignment: .leading)
                            Stepper(value: bindingFlow(idx), in: 1.5...10.0, step: 0.5) {
                                Text(String(format: "%.1f ml/s", step.flowMlS)).font(.system(size: 13, weight: .semibold).monospacedDigit())
                            }
                        }
                    }
                }
            }

            HStack {
                Text("浸泡").font(.system(size: 12)).foregroundColor(Theme.muted).frame(width: 34, alignment: .leading)
                Stepper(value: bindingRest(idx), in: 0...180, step: 5) {
                    Text(idx == steps.count - 1 ? "末段免浸泡" : "\(step.restAfterSeconds) s")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                }
                .disabled(idx == steps.count - 1)
            }
        }
        .padding(12)
        .background(Theme.adaptivePageBg)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var liveRunPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle()
                    .fill(runner.isRunning ? Theme.readyGreen : (runner.isCompleted ? Theme.readyGreen : Theme.morandiWarmOat))
                    .frame(width: 10, height: 10)
                Text(runner.isRunning ? (runner.isResting ? "浸泡中" : "正在注水") : (runner.isCompleted ? "手冲完成" : "SEQ 状态"))
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                if runner.isRunning {
                    Text("第 \(min(runner.currentStepIndex + 1, max(1, runner.steps.count))) 段")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.muted)
                }
            }

            Text(runner.statusText.isEmpty ? runner.errorText ?? "" : runner.statusText)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(runner.errorText != nil ? Theme.stopRed : Theme.ink)

            if runner.isRunning, let cur = runner.currentStep {
                VStack(spacing: 6) {
                    HStack {
                        Text("本段水量 \(Int(runner.deliveredInStepMl.rounded())) / \(cur.volumeMl) ml")
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        Spacer()
                        Text("\(runner.currentTempC)°C")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(Theme.morandiDustyBlue)
                    }
                    ProgressView(value: min(1.0, runner.deliveredInStepMl / max(1.0, Double(cur.volumeMl))))
                        .tint(Theme.morandiDustyBlue)
                    if runner.isResting {
                        Text("剩余浸泡 \(runner.remainingRestSeconds) 秒").font(.system(size: 12, weight: .medium))
                    }
                }
            }

            if runner.isRunning {
                HStack(spacing: 10) {
                    Button {
                        runner.advanceManually()
                    } label: {
                        Text("跳过/下一段").font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 10)
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
                    }
                    Button {
                        runner.stop()
                        model.pourOverLogContext?.endedAt = Date()
                    } label: {
                        Text("停止 SEQ").font(.system(size: 13, weight: .bold)).frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(Theme.stopRed.opacity(0.14))
                            .foregroundColor(Theme.stopRed)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.softCard)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.readyGreen.opacity(runner.isRunning ? 0.5 : 0.2), lineWidth: 1))
    }

    // MARK: - 状态绑定辅助

    private func bindingVolume(_ idx: Int) -> Binding<Double> {
        Binding(get: { steps.indices.contains(idx) ? Double(steps[idx].volumeMl) : 0 },
                set: { v in guard steps.indices.contains(idx) else { return }; steps[idx].volumeMl = Int(v.rounded()) })
    }
    private func bindingTemp(_ idx: Int) -> Binding<Double> {
        Binding(get: { steps.indices.contains(idx) ? Double(steps[idx].temperatureC) : 90 },
                set: { v in guard steps.indices.contains(idx) else { return }; steps[idx].temperatureC = Int(v.rounded()) })
    }
    private func bindingFlow(_ idx: Int) -> Binding<Double> {
        Binding(get: { steps.indices.contains(idx) ? steps[idx].flowMlS : 0 },
                set: { v in guard steps.indices.contains(idx) else { return }; steps[idx].flowMlS = v })
    }
    private func bindingRest(_ idx: Int) -> Binding<Double> {
        Binding(get: { steps.indices.contains(idx) ? Double(steps[idx].restAfterSeconds) : 0 },
                set: { raw in
                    guard steps.indices.contains(idx) else { return }
                    let v = Int(raw.rounded())
                    steps[idx].restAfterSeconds = (v == 0) ? 0 : max(PourOverSEQLogic.minSettleSeconds, v)
                })
    }

    // MARK: - 动作

    private func loadProfileIntoEditor(_ p: BrewProfile, setName: Bool) {
        let s = PourOverSEQLogic.steps(from: p)
        guard !s.isEmpty else { return }
        steps = s
        if setName {
            seqName = p.name
            if p.isPourOverSeq == true, let poMode = p.pourOverMode {
                mode = poMode
            }
        }
        savedToast = nil
    }

    private func copyWaterFromProfile(_ p: BrewProfile) {
        let count = min(10, max(3, p.stages.count))
        var arr: [PourOverStepSpec] = []
        let tempsRaw: [Int] = (0..<count).map { i in
            let frac = Double(i) / Double(max(1, count - 1))
            return Int((94.0 - frac * 3.0).rounded())
        }
        let temps = PourOverSEQLogic.smoothTemperatures(tempsRaw).temps
        let share = totalWaterMl / max(1, count)
        for i in 0..<count {
            arr.append(PourOverStepSpec(label: "第\(i + 1)段", volumeMl: max(30, share), temperatureC: temps[i],
                                        flowMlS: 4.0, restAfterSeconds: (i == 0 ? 30 : (i == count - 1 ? 0 : 15))))
        }
        steps = arr
    }

    private func addStep() {
        guard steps.count < PourOverSEQLogic.maxSteps else { return }
        let last = steps.last
        let next = PourOverStepSpec(label: "第\(steps.count + 1)段",
                                    volumeMl: last?.volumeMl ?? 40,
                                    temperatureC: last?.temperatureC ?? 92,
                                    flowMlS: last?.flowMlS ?? 4.0,
                                    restAfterSeconds: 0)
        if !steps.isEmpty {
            steps[steps.count - 1].restAfterSeconds = 15
        }
        steps.append(next)
    }

    private func currentProfileForRun() -> BrewProfile {
        // 确保末段 rest=0 并满足全部物理边界
        var clean = steps
        if !clean.isEmpty { clean[clean.count - 1].restAfterSeconds = 0 }
        return PourOverSEQLogic.buildProfile(name: seqName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "手冲 SEQ" : seqName,
                                             doseG: doseG, mode: mode, steps: clean,
                                             extraNote: "手冲 SEQ（\(clean.count) 段）")
    }

    private func saveAsProfile() {
        let p = currentProfileForRun()
        model.saveUserProfile(p, select: true)
        savedToast = "已保存「\(p.name)」到本地曲线库 ✓"
    }

    private func startSEQ() {
        savedToast = nil
        if mode == "machine" && !model.machine.supportsLiveFreeSession {
            mode = "guide"
            model.showToast(LITAControlPolicy.seqAutoUnsupportedMessage)
            return
        }
        let p = currentProfileForRun()
        if !model.userProfiles.contains(where: { $0.id == p.id }) {
            model.saveUserProfile(p, select: false)
        }
        model.pourOverLogContext = AppModel.PourOverLogContext(profile: p, doseG: doseG, startedAt: Date(), endedAt: nil)
        runner.start(profile: p, doseG: doseG, mode: mode, machine: model.machine) { [weak model] in
            guard let model else { return (false, 0) }
            let s = model.currentScaleSnapshot()
            return (s.hasFresh, s.weight)
        }
    }

    private func importXBloom() {
        let input = xbloomLink
        isImporting = true
        importError = nil
        importNotices = []
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let imported = try await XBloomImporter.importFromLink(input)
                loadProfileIntoEditor(imported.profile, setName: true)
                seqName = imported.profile.name
                if let dg = imported.doseG, dg >= 5, dg <= 40 {
                    doseG = dg
                }
                mode = (model.machine.supportsLiveFreeSession && model.machine.capabilities.supportsFlowControl) ? "machine" : "guide" // 双泵支持变流手滑才默认机器 SEQ，否则回退引导模式
                importNotices = imported.notices
                model.saveUserProfile(imported.profile, select: false)
                savedToast = "已导入并保存「\(imported.profile.name)」到曲线库 ✓"
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}
