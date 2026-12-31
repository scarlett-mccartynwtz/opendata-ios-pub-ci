// Extraction Studio portrait layout adapted from OpenHOYI ExtractionFragment.kt (STUDIO branch),
// StudioLiveTelemetryPanel.kt, actionDock & ExtractionNavigationLock (GPL-2.0-only),
// bound to DATA-S MachineManager profile upload / start / stop and shot history.
import SwiftUI
import OpenDATACore

struct BrewPreparationSheet: View {
    var profile: BrewProfile

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager
    @EnvironmentObject private var scale: DirectScaleManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var autoSetTemp = true
    @State private var isStarting = false
    @State private var errorText: String? = nil
    @State private var stageText = ""

    private var scaleSnap: (hasFresh: Bool, age: Double, weight: Double, canTare: Bool) { model.currentScaleSnapshot() }
    private var hasFreshScale: Bool { scaleSnap.hasFresh }
    private var weightNow: Double { scaleSnap.weight }

    private var checks: [SafetyCheck] {
        SafetyGate.evaluate(
            snapshot: SafetySnapshot(
                isConnected: machine.isConnected, isReady: machine.isReady, status: machine.runStatus,
                errorCode: machine.effectiveErrorCode, brewTempC: machine.telemetry.brewTempC,
                targetBrewTempC: machine.config.brewTempTarget, brewBoilerEnabled: machine.config.brewBoilerEnabled,
                pressureBar: machine.telemetry.pressureBar, telemetryAgeS: machine.telemetryAgeSeconds,
                hasFreshScale: hasFreshScale, scaleAgeS: scaleSnap.age,
                scaleWeightG: weightNow, profileUploaded: true, readbackVerified: true
            ),
            profile: profile,
            autonomy: .l2SemiAuto,
            requireReadback: false,
            maxPressureCap: model.settings.maxAutoPressure,
            brewTempToleranceC: model.settings.brewTempTolerance
        )
    }

    private var blockingErrors: [SafetyCheck] {
        BrewSafetyPolicy.blockingIssues(from: checks, autoSetTemp: autoSetTemp,
                                        boilerEnabled: machine.config.brewBoilerEnabled || machine.isMockMode,
                                        machineTargetTempC: machine.config.brewTempTarget,
                                        profileTempC: profile.brewTempC,
                                        actualTempC: machine.telemetry.brewTempC,
                                        toleranceC: model.settings.brewTempTolerance,
                                        machineExecutesNativeStop: machine.machineModel.isLita)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(profile.name).font(.title2.bold()).foregroundColor(Theme.studioInk(scheme))
                        Text(profile.notes.isEmpty ? profile.roastTag : profile.notes).font(.subheadline).foregroundColor(Theme.studioMuted(scheme))
                        HStack(spacing: 14) {
                            metricPill("温度", "\(profile.brewTempC)°C")
                            metricPill(profile.finishKind == .weight ? "目标液重" : "目标水量", "\(Int(profile.finishValue))\(profile.finishKind == .weight ? "g" : "mL")")
                            metricPill("阶段", profile.usesRecordingCurve ? "128点连续" : "\(profile.stages.count)")
                        }
                        StageTargetChart(profile: profile, accent: Theme.studioPrimary(scheme), height: 150)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .studioCardStyle(scheme: scheme)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("萃取前检查").font(.headline).foregroundColor(Theme.studioInk(scheme))
                        ForEach(checks) { c in
                            HStack(spacing: 8) {
                                Image(systemName: c.passed ? "checkmark.circle.fill" : (c.blocking ? "xmark.octagon.fill" : "info.circle.fill"))
                                    .foregroundColor(c.passed ? Theme.readyGreen : (c.blocking ? Theme.stopRed : Color.orange))
                                Text(c.title).font(.subheadline.bold()).foregroundColor(Theme.studioInk(scheme))
                                Spacer()
                                Text(c.detail).font(.caption).foregroundColor(Theme.studioMuted(scheme)).multilineTextAlignment(.trailing).lineLimit(2).frame(minWidth: 122, alignment: .trailing)
                            }
                        }
                    }
                    .padding(14)
                    .studioCardStyle(scheme: scheme)

                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("启动前将冲泡锅炉设为 \(profile.brewTempC)°C（当前 \(machine.config.brewTempTarget)°C）", isOn: $autoSetTemp)
                            .tint(Theme.studioPrimary(scheme)).font(.subheadline)
                        Text(hasFreshScale ? "已检测到新鲜电子秤读数（≤1.5s）：液重终点与 App 辅助停泵保护可用。" : "未检测到新鲜电子秤：按液重结束的曲线已被安全门禁拦截（无秤会跑满全程严重超萃）；请连接电子秤，或改用按体积结束曲线，无秤分段曲线另有泵水量上限保护。")
                            .font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .studioCardStyle(scheme: scheme)

                    if let blocker = machine.capabilities.profileBlocker(profile) {
                        Text(blocker).font(.caption).foregroundColor(.orange)
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warningBg).clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    if let errorText {
                        Text(errorText).font(.caption).foregroundColor(Theme.dangerRed)
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warningBg).clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    Button(action: startBrew) {
                        HStack(spacing: 8) {
                            if isStarting { ProgressView().tint(.white) }
                            Text(isStarting ? (stageText.isEmpty ? "正在下发曲线…" : stageText) : "下发曲线并启动萃取").font(.headline.bold())
                        }
                        .foregroundColor(canStart ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme)).frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(canStart ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canStart)

                    Text("启动前请确认已放好把手与接液杯。萃取过程中底部导航将锁定，随时可按底部红色大键无确认立即停萃。")
                        .font(.caption2).foregroundColor(Theme.studioMuted(scheme)).multilineTextAlignment(.center)
                }
                .padding(16)
            }
            .background(Theme.studioPage(scheme))
            .navigationTitle("萃取准备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(isStarting) } }
            .interactiveDismissDisabled(isStarting)
        }
    }

    private var canStart: Bool { (machine.isConnected || machine.isMockMode) && !isStarting && blockingErrors.isEmpty && machine.capabilities.profileBlocker(profile) == nil }

    private func metricPill(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundColor(Theme.studioMuted(scheme))
            Text(value).font(.subheadline.bold()).foregroundColor(Theme.studioInk(scheme))
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(8).background(Theme.softCard).clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func startBrew() {
        guard canStart else { return }
        isStarting = true
        errorText = nil
        stageText = "准备中"
        Task { @MainActor in
            do {
                try await machine.ensureBrewTemperatureReady(targetC: profile.brewTempC,
                                                             toleranceC: model.settings.brewTempTolerance,
                                                             allowSetTarget: autoSetTemp) { cur in
                    stageText = String(format: "升温至 %d°C（当前 %.1f°C）", profile.brewTempC, cur)
                }
                stageText = "准备电子秤并启动萃取"
                await model.prepareScaleZeroBeforeBrew()
                try await machine.startProfileBrew(profile)
                model.selectedProfileID = profile.id
                model.touchRecentProfile(profile.id)
                model.recordEvent("brew.started", profile.name)
                dismiss()
                model.isExtractionVisible = true
            } catch {
                isStarting = false
                errorText = "启动未完成：\(error.localizedDescription)。曲线未确认回执时机器不会自动开泵；若机器已意外出水请立即点停止。"
            }
        }
    }
}

// MARK: - ExtractionFragment STUDIO Curve Workbench (HOYI 1:1 workbench + DATA official multi-curve features)
struct ExtractionRunningView: View {
    var embeddedInHome: Bool = false
    var onExitEmbedded: (() -> Void)? = nil

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager
    @EnvironmentObject private var scale: DirectScaleManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var hSizeClass

    @State private var startedAt = Date()
    @State private var sawRunning = false
    @State private var finished = false
    @State private var userStopRequested = false
    @State private var startAbortedNoBrew = false
    @State private var stopUnconfirmed = false
    @State private var freeSessionLocked = false
    @State private var dimensionSwitchInFlight = false
    @State private var sessionWasFreeHand = false
    @State private var bodyIdleTicks = 0
    @State private var completedShot: ShotRecord? = nil
    @State private var reviewText = ""
    @State private var isReviewLoading = false
    @State private var stopping = false
    @State private var isStarting = false
    @State private var launchedAt: Date? = nil
    @State private var lastFinishedDuration: Double = 0
    @State private var startStageText = ""
    @State private var startError: String? = nil
    @State private var autoSetTemp = true
    @State private var showBeanSheet = false
    @State private var showManualSheet = false
    @State private var showPressureRampSheet = false
    @State private var showToolsMenu = false
    @State private var showSeriesSheet = false
    @State private var showDoseSheet = false
    @State private var editSlotNumber: Int? = nil
    @State private var overrideProfile: BrewProfile? = nil
    @State private var focusMetric: CurveMetric = .pressure
    @State private var showReferenceOverlay = false

    @AppStorage("opendata.extraction.freehandMode") private var freehandModePref = false
    @State private var fhAutoStop = false
    @State private var fhTargetWeight: Double = 36.0
    @State private var fhSwitchMode: StagePriority = .pressure
    @State private var pendingSwitchTargetMode: StagePriority? = nil
    @State private var pendingSwitchTarget: Double = 0
    @State private var fhDragValue: Double? = nil
    @State private var fhActionBusy = false
    @State private var takeoverInFlight = false
    @State private var savedHandProfileName: String? = nil
    @State private var fhInfoText: String? = nil

    // v0.10.8 默认展示秤重曲线：换新 key 让已存过旧 4 条默认值的老用户也自动升级为 5 条（用户仍可手动开关并记忆）
    @AppStorage("opendata.extraction.visibleMetrics.v2") private var visibleRaw = "pressure,water,flow,temperature,yield"
    @AppStorage("opendata.extraction.fixedAxes") private var fixedAxes = false
    @AppStorage("opendata.extraction.showTargets") private var showTargets = true
    @AppStorage("opendata.extraction.showStageLabels") private var showStageLabels = true
    @AppStorage("opendata.extraction.initialTime") private var initialTime: Double = 40

    private var profile: BrewProfile { overrideProfile ?? model.selectedProfile }
    private var hasMachine: Bool { machine.isConnected || machine.isMockMode }
    private var visibleSet: Set<CurveMetric> {
        let parts = visibleRaw.split(separator: ",").compactMap { CurveMetric(rawValue: String($0)) }
        return parts.isEmpty ? CurveMetric.defaultVisible : Set(parts)
    }
    private func setVisibleSet(_ s: Set<CurveMetric>) {
        let kept = s.isEmpty ? CurveMetric.defaultVisible : s
        let orderedPart = CurveMetric.ordered.filter { kept.contains($0) }
        let extraPart: [CurveMetric] = kept.contains(.pumpFlow) ? [.pumpFlow] : []
        visibleRaw = (orderedPart + extraPart).map { $0.rawValue }.joined(separator: ",")
        if !kept.contains(focusMetric), let first = CurveMetric.ordered.first(where: { kept.contains($0) }) {
            focusMetric = first
        }
    }

    /// 当前是否处于 App 托管双目标限幅曲线会话（机身物理状态为 freeVariable，但 UI 语义按曲线配方会话处理）
    private var isHostCurveSession: Bool { machine.isHostCurveActive }

    /// 切维度/接管重启泵握手期间机身物理上短暂退回 idle 泄压再重启；UI 会话视同连续运行，绝不当作已结束或待机。
    private var benchRunStatus: MachineRunStatus {
        if userStopRequested || stopping { return machine.runStatus }
        // 切维度/接管过渡窗口：机身短暂回 idle 泄压期间保持原运行态呈现，绝不闪回待机
        if machine.isFreeModeTransitioning || dimensionSwitchInFlight || takeoverInFlight {
            return machine.preFreeTransitionStatus != .idle ? machine.preFreeTransitionStatus : .freeVariable
        }
        if isHostCurveSession { return .profile }
        if machine.runStatus == .freeVariable { return .freeVariable }
        // LITA 自由会话状态线圈可能稀疏报 .profile 或 .idle：只要 litaFreeSessionLive 仍有效（由新鲜 1405/1411 泵活看门狗把关）就按手滑运行呈现，
        // 绝不因单拍状态抖动掉回 .idle 触发 0.7s 误结算！
        if machine.litaFreeSessionLive { return .freeVariable }
        return machine.runStatus
    }

    /// 工作台唯一计时口径：运行中与全局 tracker 共用同一开萃零点；停止后冻结在曲线右端（samples.last.time），绝不回跳机身 shotTimeS。
    private func displayElapsed(now: Date = Date()) -> Double {
        let fallback: Double
        if finished || lastFinishedDuration > 0 {
            fallback = lastFinishedDuration
        } else {
            fallback = max(0, now.timeIntervalSince(startedAt))
        }
        return BrewSessionClockPolicy.displayElapsed(
            now: now, sessionStart: model.liveTrackerStartDate,
            lastSampleTime: samples.last?.time ?? 0, isLive: isLiveRunning, fallback: fallback)
    }

    private var isLiveRunning: Bool {
        BrewSessionSyncPolicy.isLiveRunning(
            stopping: stopping, userStopRequested: userStopRequested, stopUnconfirmed: stopUnconfirmed,
            finished: finished, isStarting: false,
            isTransitioning: machine.isFreeModeTransitioning || dimensionSwitchInFlight || takeoverInFlight,
            isBodyRunning: BrewSessionSyncPolicy.isBodyRunning(runStatus: machine.runStatus, isHostCurveActive: machine.isHostCurveActive) || machine.litaFreeSessionLive,
            bodyIdleTicks: bodyIdleTicks,
            sawRunningOrLocked: sawRunning || freeSessionLocked,
            startupElapsedS: launchedAt.map { Date().timeIntervalSince($0) }
        )
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { timeline in
            GeometryReader { geo in
                let now = timeline.date
                let elapsed = displayElapsed(now: now)
                let isLandscape = geo.size.width > geo.size.height

                Group {
                    switch StudioAdaptiveLayoutPolicy.extractionBenchMode(
                        width: Double(geo.size.width),
                        height: Double(geo.size.height),
                        horizontalRegular: hSizeClass == .regular,
                        rightSafeInset: Double(geo.safeAreaInsets.trailing)
                    ) {
                    case .compactPhoneLandscape:
                        compactLandscapeBench
                    case .outerCompactLandscape:
                        // Duo 外屏横屏等窄横屏：上方全宽曲线+右侧启停，下方全宽手滑大卡与超宽滑轨
                        outerCompactLandscapeBench(elapsed: elapsed, size: geo.size)
                    case .ipadStackedLandscape:
                        // iPad 与 Duo 内屏横屏：萃取曲线在上，手动变压大卡横铺在曲线正下方（滑轨更宽更长）
                        ipadLandscapeBench(elapsed: elapsed)
                    case .classicLandscape:
                        landscapeBench(elapsed: elapsed)
                    case .outerCompactPortrait:
                        // Duo 外屏竖屏：曲线 + 全宽手滑大卡 + 预设一屏同框，滑轨在拇指正中区
                        outerCompactPortraitBench(elapsed: elapsed, size: geo.size)
                    case .widePortrait:
                        // Duo 内屏竖屏（含内屏近方窗口）：曲线弹性高 + 全宽非紧凑手滑大卡 + 启停紧跟卡底一屏呈现
                        widePortraitBench(elapsed: elapsed, size: geo.size)
                    case .phonePortrait:
                        portraitBench(elapsed: elapsed)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Theme.studioPage(scheme))
            }
        }
        .background(Theme.studioPage(scheme).ignoresSafeArea())
        .onDisappear {
            startBrewTask?.cancel()
            startBrewTask = nil
        }
        .onChange(of: model.isExtractionVisible) { vis in
            if !vis {
                startBrewTask?.cancel()
                startBrewTask = nil
            }
        }
        .onAppear {
            bodyIdleTicks = 0
            if BrewSessionSyncPolicy.isBodyRunning(runStatus: machine.runStatus, isHostCurveActive: machine.isHostCurveActive) {
                sawRunning = true
                startedAt = Date().addingTimeInterval(-max(0, machine.telemetry.elapsedSeconds))
            } else {
                // 机身已停但有残压时，仅因残压 >1 bar 不能误判为正在萃取
                sawRunning = false
            }
            ensurePressureOnlySelectionForSinglePump()
        }
        .onChange(of: machine.capabilities.supportsFlowControl) { _ in
            ensurePressureOnlySelectionForSinglePump()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 350_000_000)
                let elapsed = max(0.5, displayElapsed(now: Date()))
                let transitioning = machine.isFreeModeTransitioning || dimensionSwitchInFlight || takeoverInFlight
                let bodyActive = BrewSessionSyncPolicy.isBodyRunning(runStatus: machine.runStatus, isHostCurveActive: machine.isHostCurveActive) || machine.litaFreeSessionLive

                if transitioning {
                    // App 主动发起的切维度/接管过渡：机身退 idle 泄压是正常握手过程，连续运行不归档
                    bodyIdleTicks = 0
                    if machine.runStatus == .freeVariable && !machine.isHostCurveActive {
                        freeSessionLocked = true
                        sessionWasFreeHand = true
                    }
                } else if bodyActive {
                    bodyIdleTicks = 0
                    // 不再在循环里重置 startedAt（计时零点统一由 model.liveTrackerStartDate 在 tracker 开杯时锚定）
                    sawRunning = true
                    launchedAt = nil
                    if finished { finished = false }
                    if machine.isHostCurveActive {
                        freeSessionLocked = false
                        sessionWasFreeHand = false
                    } else if machine.runStatus == .freeVariable || machine.litaFreeSessionLive {
                        freeSessionLocked = true
                        sessionWasFreeHand = true
                    }
                } else {
                    // 机身已停（runStatus 回 .idle 等）且非过渡：不再要求残压 <0.6、不再受 freeSessionLocked 自锁或 >8s 限制
                    bodyIdleTicks += 1
                    if bodyIdleTicks >= BrewSessionSyncPolicy.idleConfirmTicks {
                        let wasInSession = sawRunning || freeSessionLocked || sessionWasFreeHand
                        freeSessionLocked = false
                        if !finished && !stopping && !userStopRequested && !stopUnconfirmed && wasInSession {
                            finishCup(elapsed: elapsed)
                        } else {
                            sawRunning = false
                            sessionWasFreeHand = false
                        }
                    }
                    // 非萃取持续满约 5.6 秒（超过 tracker 5s 宽限）确认本杯真正结束并落盘历史；若中途恢复萃取 bodyIdleTicks 清零不触发
                    if bodyIdleTicks >= 16, bodyIdleTicks < 20 {
                        model.finalizeLiveTrackerSessionNow()
                    }
                }
                let anchorDate = model.liveTrackerStartDate ?? startedAt
                if !machine.isFreeModeTransitioning && completedShot == nil,
                   let s = model.shots.first(where: { $0.endedAt.timeIntervalSince(anchorDate) >= -1 }) {
                    completedShot = s
                    if reviewText.isEmpty { reviewText = s.aiReview }
                    if reviewText.isEmpty {
                        Task { @MainActor in
                            if let t = await model.requestAutoReviewIfNeeded(for: s), !t.isEmpty, reviewText.isEmpty {
                                reviewText = t
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: model.selectedProfileID) { _ in
            if overrideProfile == nil { resetPreviewAfterSwitch(clearSamples: false) }
        }
        .sheet(isPresented: $showManualSheet) { ManualControlSheet() }
        .sheet(isPresented: $showPressureRampSheet) {
            PressureRampEditorSheet(
                machine: machine, model: model, maxPressureBar: model.settings.maxAutoPressure,
                onSaveAndStart: { startPressureRampFromCard() }
            )
        }
        .sheet(isPresented: $showToolsMenu) {
            ExtractionToolsMenuSheet(
                fixedAxes: $fixedAxes, showTargets: $showTargets, showStageLabels: $showStageLabels,
                initialTime: $initialTime, showReferenceOverlay: $showReferenceOverlay,
                hasReference: referenceShot != nil, autoSetTemp: $autoSetTemp,
                onOpenManual: { showToolsMenu = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showManualSheet = true } },
                onBindPhysicalButton: { bindToMachineButton() }
            )
        }
        .sheet(isPresented: $showSeriesSheet) {
            CurveSeriesToggleSheet(visibleSet: Binding(get: { visibleSet }, set: { setVisibleSet($0) }), focusMetric: $focusMetric, samples: samples, profile: profile, flowUnitLabel: model.isCurrentFlowScaleMeasured() ? "g/s" : "mL/s")
                .environmentObject(model)
        }
        .sheet(isPresented: $showDoseSheet) {
            DoseTuneSheet(baseProfile: profile, overrideProfile: $overrideProfile)
        }
        .sheet(isPresented: Binding(get: { editSlotNumber != nil }, set: { if !$0 { editSlotNumber = nil } })) {
            PresetSlotEditSheet(slot: editSlotNumber ?? 1)
        }
        .sheet(isPresented: $showBeanSheet) {
            TodayBeanMenuSheet(onOpenBeansTab: { showBeanSheet = false })
        }
    }

    private var samples: [BrewSample] { model.liveCurveSamples }

    /// 连接/切换为单泵机型（LITA BR）时，工作台当前若停留在变流曲线则自动切到纯压力预设曲线，保证曲线区只留变压。
    private func ensurePressureOnlySelectionForSinglePump() {
        guard !machine.capabilities.supportsFlowControl else { return }
        if let op = overrideProfile, !SinglePumpVisibilityPolicy.isPressureOnlyProfile(op) {
            overrideProfile = nil
        }
        if !SinglePumpVisibilityPolicy.isPressureOnlyProfile(model.selectedProfile) {
            if let fallback = BrewProfile.presets.first(where: { SinglePumpVisibilityPolicy.isPressureOnlyProfile($0) }) {
                model.selectedProfileID = fallback.id
            }
        }
        if fhSwitchMode == .flow { fhSwitchMode = .pressure }
        if focusMetric == .flow, machine.runStatus != .profile, !isLiveRunning {
            focusMetric = .pressure
        }
    }

    private func resetPreviewAfterSwitch(clearSamples: Bool) {
        finished = false
        userStopRequested = false
        stopUnconfirmed = false
        freeSessionLocked = false
        sessionWasFreeHand = false
        bodyIdleTicks = 0
        completedShot = nil
        reviewText = ""
        startError = nil
        sawRunning = false
        launchedAt = nil
        lastFinishedDuration = 0
        startedAt = Date()
        if clearSamples { model.clearLivePreviewSamples() }
    }

    /// 仅在机身确认未运行且非过渡时，清理失败/取消启动残留的会话锁、假运行标记与计时锚点（绝不碰真实运行或正常切维度连续性）。
    private func clearFailedStartSessionFlagsIfIdle() {
        guard !machine.isFreeModeTransitioning, !machine.litaFreeSessionLive, !machine.isHostCurveActive,
              !BrewSessionSyncPolicy.isBodyRunning(runStatus: machine.runStatus, isHostCurveActive: machine.isHostCurveActive) else { return }
        freeSessionLocked = false
        sessionWasFreeHand = false
        sawRunning = false
        bodyIdleTicks = BrewSessionSyncPolicy.idleConfirmTicks
        launchedAt = nil
    }

    // MARK: - 1:1 HOYI header & chart widgets

    private var telemetryBar: some View {
        let curElapsed = displayElapsed()
        let info = activeStageInfo(elapsed: curElapsed)
        let shownElapsed: Int? = (isLiveRunning || finished || !samples.isEmpty) ? Int(max(0, curElapsed)) : nil
        let tempText = hasMachine ? String(format: "%.1f", machine.telemetry.brewTempC) : "--"
        let failedNoBrew = startAbortedNoBrew || (!isLiveRunning && !hasPhysicalBrewEvidence && (startError != nil || finished || userStopRequested))
        return StudioLiveTelemetryPanel(
            elapsedSeconds: shownElapsed,
            pressureBar: machine.telemetry.pressureBar,
            weightText: weightDisplay,
            temperatureText: tempText,
            stageCount: max(1, chartDisplayProfile.stages.count),
            activeStageIndex: info.index,
            stagePhase: failedNoBrew ? .failed : ((finished || userStopRequested) ? .completed : (isLiveRunning ? .running : .idle)),
            stageProgress: info.progress
        )
    }

    private var weightDisplay: String {
        String(format: "%.1f", model.currentBrewDisplayWeight().weight)
    }

    private func activeStageInfo(elapsed: Double) -> (index: Int, progress: Double) {
        let stages = chartDisplayProfile.stages
        guard !stages.isEmpty else { return (0, 0) }
        if machine.isHostCurveActive {
            let idx = min(max(0, machine.hostCurveActiveStageIndex), stages.count - 1)
            let st = stages[idx]
            if let w = st.effectiveStageWeightG, w > 0 {
                return (idx, max(0, min(1, machine.hostCurveStageYieldG / w)))
            }
            return (idx, max(0, min(1, machine.hostCurveStagePumpElapsedS / max(1, st.timelineDurationS))))
        }
        var t = 0.0
        for (i, st) in stages.enumerated() {
            let d = st.timelineDurationS
            if elapsed <= t + d { return (i, max(0, min(1, (elapsed - t) / d))) }
            t += d
            if i < stages.count - 1 {
                let w = Double(max(0, st.waitAfter))
                if elapsed <= t + w { return (i, 1) }
                t += w
            }
        }
        return (stages.count - 1, 1)
    }

    private var chartControlButtons: some View {
        HStack(spacing: 8) {
            Button { showSeriesSheet = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
                    Text("曲线 \(visibleSet.count)/5").font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(Theme.studioInk(scheme))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .studioGlassCapsule(scheme: scheme)
            }
            .accessibilityIdentifier("curveSeriesToggleBtn")

            Button { showToolsMenu = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .semibold))
                    Text("工具").font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(Theme.studioInk(scheme))
                .padding(.horizontal, 13).padding(.vertical, 8)
                .studioGlassCapsule(scheme: scheme)
            }
            .accessibilityIdentifier("extractionToolsBtn")

            if embeddedInHome {
                Button { onExitEmbedded?() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.left").font(.system(size: 11, weight: .semibold))
                        Text("仪表盘").font(.system(size: 12, weight: .medium))
                    }
                    .foregroundColor(Theme.studioMuted(scheme))
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(Theme.studioCard(scheme))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
                }
            } else {
                Button { model.isExtractionVisible = false } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                        .foregroundColor(Theme.studioMuted(scheme))
                        .frame(width: 32, height: 32)
                        .studioGlassCircle(scheme: scheme)
                }
            }
        }
    }

    private var statusCaption: String {
        if startAbortedNoBrew { return "启动未出水" }
        if stopping || userStopRequested || finished { return "已结束" }
        if isHostCurveSession { return "萃取中" }
        if freeSessionLocked || dimensionSwitchInFlight || machine.runStatus == .freeVariable { return "自由手滑中" }
        if machine.isFreeModeTransitioning {
            let pre = machine.preFreeTransitionStatus
            if pre == .freeVariable || effectiveFreehandPref { return "自由手滑中" }
            if pre == .profile || pre == .manual || isLiveRunning { return "萃取中" }
        }
        if benchRunStatus == .freeVariable { return "自由手滑中" }
        if effectiveFreehandPref && !isLiveRunning { return "手滑待开始" }
        if isLiveRunning { return "萃取中" }
        return "目标曲线预览"
    }

    private var curveTitleBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(chartDisplayProfile.name).font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.studioInk(scheme)).lineLimit(1)
                Text("· \(beanCaption)").font(.system(size: 11)).foregroundColor(Theme.studioMuted(scheme)).lineLimit(1)
                Text(statusCaption)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor((statusCaption == "萃取中" || statusCaption == "自由手滑中") ? Theme.readyGreen : Theme.studioMuted(scheme))
                if overrideProfile != nil {
                    Text("已调豆")
                        .font(.system(size: 10, weight: .semibold)).foregroundColor(Theme.pressureBlue)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Theme.pressureBlue.opacity(0.14)).clipShape(Capsule())
                }
                Spacer(minLength: 0)
            }
            legendRow
        }
    }

    private var beanCaption: String {
        if isFreeHandChartContext { return "\(Int(machine.config.brewTempTarget))°C · 手滑模式" }
        let dose = Int(model.settings.preparedDoseG.rounded())
        if let bean = model.preparedBean { return "\(bean.name) · \(dose)g" }
        return "\(Int(profile.brewTempC))°C · \(dose)g"
    }

    private var legendRow: some View {
        HStack(spacing: 11) {
            ForEach(CurveMetric.ordered.filter { visibleSet.contains($0) }) { m in
                Button { focusMetric = m } label: {
                    HStack(spacing: 4) {
                        Circle().fill(m.color(scheme)).frame(width: 7, height: 7)
                        Text(m.title).font(.system(size: 11, weight: focusMetric == m ? .bold : .regular))
                            .foregroundColor(focusMetric == m ? Theme.studioInk(scheme) : Theme.studioMuted(scheme))
                    }
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 4)
            if samples.isEmpty {
                Text(isHostCurveSession ? "虚线=主目标 点线=限幅" : "虚线=目标 实线=实测").font(.system(size: 10)).foregroundColor(Theme.studioMuted(scheme))
            } else {
                Text(String(format: "%.1f %@", model.currentDisplayFlowMlS(), model.isCurrentFlowScaleMeasured() ? "g/s" : "mL/s"))
                    .font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundColor(CurveMetric.flow.color(scheme))
            }
        }
    }

    private func liveCurveChart(height: CGFloat?) -> some View {
        LiveCurveChartView(
            profile: chartDisplayProfile,
            samples: samples,
            visibleMetrics: visibleSet,
            focusMetric: $focusMetric,
            showTargets: showTargets,
            showStageLabels: isFreeHandChartContext ? false : showStageLabels,
            showEndpointLabels: true,
            fixedAxes: fixedAxes,
            initialTimeSeconds: initialTime,
            referenceSamples: showReferenceOverlay ? (referenceShot?.samples ?? []) : [],
            flowUnitLabel: model.isCurrentFlowScaleMeasured() ? "g/s" : "mL/s",
            curveSmoothingEnabled: model.settings.curveSmoothingEnabled,
            height: height ?? 260
        )
        .onChange(of: machine.freeSessionMode) { m in
            if isFreeHandChartContext || machine.runStatus == .freeVariable {
                focusMetric = (m == .flow ? .flow : .pressure)
            }
        }
        .onChange(of: machine.runStatus) { st in
            if st == .freeVariable {
                focusMetric = (machine.freeSessionMode == .flow ? .flow : .pressure)
            }
        }
    }

    private var readoutsRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 14) {
                readoutDot(color: CurveMetric.water.color(scheme), label: String(format: "累计注水 %.1f mL", samples.last?.volume ?? 0))
                readoutDot(color: CurveMetric.flow.color(scheme), label: String(format: "%@ %.1f %@", model.isCurrentFlowScaleMeasured() ? "秤流速" : "泵流量", model.currentDisplayFlowMlS(), model.isCurrentFlowScaleMeasured() ? "g/s" : "mL/s"))
                readoutDot(color: CurveMetric.temperature.color(scheme), label: String(format: "温度 %.1f °C", machine.telemetry.brewTempC))
            }
            if let startError {
                Text(startError).font(.caption2).foregroundColor(Theme.dangerRed).fixedSize(horizontal: false, vertical: true)
            } else if isStarting, !startStageText.isEmpty {
                Text(startStageText).font(.caption2).foregroundColor(Theme.pressureBlue)
            }
        }
    }

    private func readoutDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.system(size: 10.5).monospacedDigit()).foregroundColor(Theme.studioMuted(scheme))
        }
    }

    private var actionButtonsRow: some View {
        HStack(spacing: 10) {
            Button { showDoseSheet = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle").font(.system(size: 12))
                    Text("调豆 \(Int(model.settings.preparedDoseG.rounded()))g").font(.system(size: 13, weight: .medium))
                }
                .foregroundColor(Theme.studioInk(scheme))
                .frame(maxWidth: .infinity).frame(height: 42)
                .background(Theme.studioCard(scheme))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.studioBorder(scheme), lineWidth: 1))
            }
            .accessibilityIdentifier("doseTuneBtn")
            .disabled(isLiveRunning)

            if isLiveRunning || stopping || stopUnconfirmed {
                Button { stopBrewNow() } label: {
                    HStack(spacing: 6) {
                        if stopping { ProgressView().tint(Color.white).scaleEffect(0.8) }
                        Text(stopping ? "停止中…" : (stopUnconfirmed ? "再点停止" : "立即停止")).font(.system(size: 14, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity).frame(height: 42)
                    .background(Theme.stopRed)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("workbenchStopBtn")
            } else if freehandModePref {
                Button {
                    if let blocker = freeHandStartBlocker {
                        model.showToast(blocker)
                    } else {
                        startFreeHandBrew()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isStarting { ProgressView().tint(freeHandStartBlocker == nil ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme)).scaleEffect(0.8) }
                        Image(systemName: "hand.draw.fill").font(.system(size: 12))
                        Text(isStarting ? (startStageText.isEmpty ? "准备中…" : startStageText) : (finished ? "再来一杯自由手滑" : "开始自由手滑"))
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundColor(freeHandStartBlocker == nil ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                    .frame(maxWidth: .infinity).frame(height: 42)
                    .background(freeHandStartBlocker == nil ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isStarting)
                .accessibilityIdentifier("workbenchFreehandStartBtn")
            } else if canStartNow || isStarting {
                Button { startBrew() } label: {
                    HStack(spacing: 6) {
                        if isStarting { ProgressView().tint(Theme.studioOnPrimary(scheme)).scaleEffect(0.8) }
                        Text(isStarting ? (startStageText.isEmpty ? "准备中…" : startStageText) : (finished ? "再来一杯" : "开始萃取")).font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundColor(Theme.studioOnPrimary(scheme))
                    .frame(maxWidth: .infinity).frame(height: 42)
                    .background(Theme.studioPrimary(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isStarting)
                .accessibilityIdentifier("workbenchStartBtn")
            } else {
                Button { model.showToast(startBlockerReason) } label: {
                    Text("开始萃取").font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Theme.studioMuted(scheme))
                        .frame(maxWidth: .infinity).frame(height: 42)
                        .background(Theme.actionIdleBg(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("workbenchStartBtn")
            }
        }
    }

    private var presetStripHorizontal: some View {
        HStack(spacing: 10) {
            ForEach(1...4, id: \.self) { slot in presetQuickCard(slot: slot, compact: true) }
        }
    }

    private func presetQuickCard(slot: Int, compact: Bool) -> some View {
        let p = model.profileForSlot(slot)
        let selected = p?.id == profile.id
        let colors = [Theme.morandiDustyBlue, Theme.morandiSageGreen, Theme.morandiWarmOat, Theme.morandiSoftBlush]
        let letter = model.slotLabel(slot)
        return Button {
            tapPresetSlot(slot: slot, profile: p)
        } label: {
            HStack(spacing: 8) {
                MorandiChip(text: letter, color: colors[(slot - 1) % 4], fontSize: compact ? 12 : 13, size: compact ? 28 : 32, radius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text("预设 \(letter)").font(.system(size: 9.5, weight: .medium)).foregroundColor(Theme.studioMuted(scheme))
                    Text(p?.name ?? "未设置").font(.system(size: compact ? 11.5 : 12.5, weight: .semibold)).foregroundColor(Theme.studioInk(scheme)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { editSlotNumber = slot } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12)).foregroundColor(Theme.studioMuted(scheme))
                        .padding(.horizontal, 4).padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 9).padding(.vertical, compact ? 7 : 10)
            .background(Theme.studioCard(scheme).opacity(selected ? 1 : 0.72))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? Color(hex: 0xA9BCE8) : Theme.studioBorder(scheme), lineWidth: selected ? 1.6 : 1))
        }
        .buttonStyle(.plain)
    }

    private func tapPresetSlot(slot: Int, profile p: BrewProfile?) {
        guard let p else { editSlotNumber = slot; return }
        if isLiveRunning {
            model.showToast("萃取进行中不能切换预设曲线，请先停止")
            return
        }
        model.selectedProfileID = p.id
        model.touchRecentProfile(p.id)
        overrideProfile = nil
        resetPreviewAfterSwitch(clearSamples: true)
    }

    // MARK: - Layouts

    // Compact iPhone landscape: full curve area, zero crowding
    private var compactLandscapeBench: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill((statusCaption == "萃取中" || statusCaption == "自由手滑中") ? Theme.readyGreen : Theme.studioMuted(scheme)).frame(width: 7, height: 7)
                Text(profile.name).font(.system(size: 12.5, weight: .semibold)).foregroundColor(Theme.studioInk(scheme)).lineLimit(1)
                Text(statusCaption).font(.system(size: 10)).foregroundColor(Theme.studioMuted(scheme))
                Spacer(minLength: 4)
                Button { showSeriesSheet = true } label: {
                    Text("曲线 \(visibleSet.count)/5").font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.studioInk(scheme))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Theme.studioCard(scheme)).clipShape(Capsule())
                        .overlay(Capsule().stroke(Theme.studioBorder(scheme)))
                }
                .accessibilityIdentifier("curveSeriesToggleBtn")
                Button { showToolsMenu = true } label: {
                    Text("工具").font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.studioInk(scheme))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Theme.studioCard(scheme)).clipShape(Capsule())
                        .overlay(Capsule().stroke(Theme.studioBorder(scheme)))
                }
                .accessibilityIdentifier("extractionToolsBtn")
                Button {
                    if embeddedInHome { onExitEmbedded?() } else { model.isExtractionVisible = false }
                } label: {
                    Image(systemName: "arrow.left").font(.system(size: 11, weight: .bold)).foregroundColor(Theme.studioMuted(scheme))
                        .frame(width: 26, height: 26).background(Theme.studioCard(scheme)).clipShape(Circle())
                }
            }

            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    legendRow
                    GeometryReader { g in
                        liveCurveChart(height: g.size.height)
                    }
                    HStack(spacing: 10) {
                        readoutDot(color: CurveMetric.pressure.color(scheme), label: String(format: "%.1fbar", machine.telemetry.pressureBar))
                        readoutDot(color: CurveMetric.water.color(scheme), label: String(format: "%.0fmL", max(0, machine.telemetry.volumeMl - (samples.first?.volume ?? 0))))
                        readoutDot(color: CurveMetric.temperature.color(scheme), label: String(format: "%.1f°C", machine.telemetry.brewTempC))
                        if !canStartNow && !isLiveRunning {
                            Text(startBlockerReason).font(.system(size: 9)).foregroundColor(Theme.studioMuted(scheme)).lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                VStack(spacing: 6) {
                    if !machine.isFreeModeTransitioning && benchRunStatus != .freeVariable && benchRunStatus != .profile && benchRunStatus != .manual {
                        extractionModePickerBar(compact: true)
                    }
                    if benchRunStatus == .freeVariable || machine.isFreeModeTransitioning {
                        freehandLiveDeck(compact: true)
                    } else if benchRunStatus == .profile || benchRunStatus == .manual || freehandModePref {
                        freehandTakeoverCard(compact: true)
                    }
                    actionButtonsRowCompact
                    HStack(spacing: 6) {
                        Button { showBeanSheet = true } label: {
                            Text("选豆").font(.system(size: 11, weight: .medium)).foregroundColor(Theme.studioInk(scheme))
                                .frame(maxWidth: .infinity).frame(height: 26)
                                .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.studioBorder(scheme)))
                        }
                        Button { showManualSheet = true } label: {
                            Text("手动").font(.system(size: 11, weight: .medium)).foregroundColor(Theme.studioInk(scheme))
                                .frame(maxWidth: .infinity).frame(height: 26)
                                .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.studioBorder(scheme)))
                        }
                    }
                    HStack {
                        Text("\(Int(profile.brewTempC))°C").font(.system(size: 10)).foregroundColor(Theme.studioMuted(scheme))
                        Spacer()
                        Text("目标 \(Int(profile.finishValue))mL").font(.system(size: 10)).foregroundColor(Theme.studioMuted(scheme))
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: 186)
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 8) {
                ForEach(1...4, id: \.self) { slot in compactSlotPill(slot: slot) }
            }
        }
        .padding(.horizontal, 12).padding(.top, embeddedInHome ? 4 : 8).padding(.bottom, 8)
    }

    private var actionButtonsRowCompact: some View {
        HStack(spacing: 6) {
            if !isLiveRunning && !stopUnconfirmed {
                Button { showDoseSheet = true } label: {
                    Text("调豆\(Int(model.settings.preparedDoseG.rounded()))g").font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(Theme.studioInk(scheme))
                        .frame(height: 34).padding(.horizontal, 8)
                        .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.studioBorder(scheme)))
                }
            }
            if isLiveRunning || stopping || stopUnconfirmed {
                Button { stopBrewNow() } label: {
                    Text(stopping ? "停止中" : (stopUnconfirmed ? "再点停止" : "立即停止")).font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white).frame(maxWidth: .infinity, minHeight: 34)
                        .background(Theme.stopRed).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            } else if freehandModePref {
                Button {
                    if let blocker = freeHandStartBlocker { model.showToast(blocker) } else { startFreeHandBrew() }
                } label: {
                    Text(isStarting ? "准备中" : "开始自由手滑").font(.system(size: 12, weight: .semibold))
                        .foregroundColor(freeHandStartBlocker == nil ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(freeHandStartBlocker == nil ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(isStarting)
            } else {
                Button { if canStartNow { startBrew() } else { model.showToast(startBlockerReason) } } label: {
                    Text(isStarting ? "下发中" : (finished ? "再来一杯" : "开始萃取")).font(.system(size: 12, weight: .semibold))
                        .foregroundColor((canStartNow || isStarting) ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background((canStartNow || isStarting) ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(isStarting)
            }
        }
    }

    private func compactSlotPill(slot: Int) -> some View {
        let p = model.profileForSlot(slot)
        let selected = p?.id == profile.id
        let colors = [Theme.morandiDustyBlue, Theme.morandiSageGreen, Theme.morandiWarmOat, Theme.morandiSoftBlush]
        let letter = model.slotLabel(slot)
        return Button { tapPresetSlot(slot: slot, profile: p) } label: {
            HStack(spacing: 6) {
                MorandiChip(text: letter, color: colors[(slot - 1) % 4], fontSize: 10, size: 20, radius: 5)
                Text(p?.name ?? "未设置").font(.system(size: 10.5, weight: .medium)).foregroundColor(Theme.studioInk(scheme)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(Theme.studioCard(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(selected ? Color(hex: 0xA9BCE8) : Theme.studioBorder(scheme), lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }

    /// iPad 横屏专用工作台：萃取曲线在上、完整手滑大卡固定在曲线正下方（超宽滑轨，滑动精细）；
    /// 右侧固定窄栏只放模式切换、摘要、全宽启停按钮、选豆/手控和预设，右栏宽度恒定不跳变。
    /// 手滑卡待机、开萃、接管、切维度均渲染同一张 compact: false 固定尺寸大卡，绝不换卡、不变高、不移位。
    private func ipadLandscapeBench(elapsed: Double) -> some View {
        let modeLocked = benchRunStatus != .idle || machine.isFreeModeTransitioning
        return VStack(spacing: 8) {
            HStack(spacing: 12) {
                handCompactTelemetryStrip(elapsed: elapsed)
                    .frame(maxWidth: .infinity)
                chartControlButtons
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(height: 48)

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    curveTitleBlock
                    GeometryReader { g in
                        liveCurveChart(height: max(120, g.size.height))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("ipadCurveAboveHandCard")

                    // 萃取线正下方：同一张固定大卡常显，滑轨横向贯穿主列全宽
                    freehandUnifiedCard(compact: false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                VStack(spacing: 10) {
                    extractionModePickerBar(compact: true)
                        .disabled(modeLocked)
                        .opacity(modeLocked ? 0.65 : 1.0)

                    benchSideSummaryCard

                    ipadPrimaryActionButton

                    HStack(spacing: 8) {
                        Button { showDoseSheet = true } label: {
                            Text("调豆").font(.system(size: 12, weight: .medium)).foregroundColor(Theme.studioInk(scheme))
                                .frame(maxWidth: .infinity).frame(height: 32)
                                .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.studioBorder(scheme)))
                        }
                        .buttonStyle(.plain)
                        .disabled(isLiveRunning)
                        Button { showBeanSheet = true } label: {
                            Text("选豆").font(.system(size: 12, weight: .medium)).foregroundColor(Theme.studioInk(scheme))
                                .frame(maxWidth: .infinity).frame(height: 32)
                                .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.studioBorder(scheme)))
                        }
                        .buttonStyle(.plain)
                        .disabled(isLiveRunning)
                        Button { showManualSheet = true } label: {
                            Text("手控").font(.system(size: 12, weight: .medium)).foregroundColor(Theme.studioInk(scheme))
                                .frame(maxWidth: .infinity).frame(height: 32)
                                .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.studioBorder(scheme)))
                        }
                        .buttonStyle(.plain)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("预设槽位快捷切换").font(.system(size: 11, weight: .medium)).foregroundColor(Theme.studioMuted(scheme))
                        ForEach(1...4, id: \.self) { s in presetQuickCard(slot: s, compact: true) }
                    }

                    Spacer(minLength: 0)
                }
                .frame(width: 248)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 14)
        .padding(.top, embeddedInHome ? 2 : 8)
        .padding(.bottom, 10)
    }

    /// iPad 右栏全宽主按钮（与 actionButtonsRow 同一逻辑、同一标识，独占一行保证文字不挤）
    private var ipadPrimaryActionButton: some View {
        Group {
            if isLiveRunning || stopping || stopUnconfirmed {
                Button { stopBrewNow() } label: {
                    HStack(spacing: 6) {
                        if stopping { ProgressView().tint(Color.white).scaleEffect(0.8) }
                        Text(stopping ? "停止中…" : (stopUnconfirmed ? "再点停止" : "立即停止")).font(.system(size: 14, weight: .bold)).lineLimit(1)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(Theme.stopRed)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("workbenchStopBtn")
            } else if freehandModePref {
                Button {
                    if let blocker = freeHandStartBlocker {
                        model.showToast(blocker)
                    } else {
                        startFreeHandBrew()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isStarting { ProgressView().tint(freeHandStartBlocker == nil ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme)).scaleEffect(0.8) }
                        Image(systemName: "hand.draw.fill").font(.system(size: 12))
                        Text(isStarting ? (startStageText.isEmpty ? "准备中…" : startStageText) : (finished ? "再来一杯自由手滑" : "开始自由手滑"))
                            .font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundColor(freeHandStartBlocker == nil ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(freeHandStartBlocker == nil ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isStarting)
                .accessibilityIdentifier("workbenchFreehandStartBtn")
            } else {
                Button { if canStartNow || isStarting { startBrew() } else { model.showToast(startBlockerReason) } } label: {
                    HStack(spacing: 6) {
                        if isStarting { ProgressView().tint(Theme.studioOnPrimary(scheme)).scaleEffect(0.8) }
                        Text(isStarting ? "准备中…" : (finished ? "再来一杯" : "开始萃取")).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundColor(Theme.studioOnPrimary(scheme))
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(canStartNow || isStarting ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isStarting)
                .accessibilityIdentifier("workbenchStartBtn")
            }
        }
    }

    private func landscapeBench(elapsed: Double) -> some View {
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                telemetryBar.frame(maxWidth: 540, alignment: .leading)
                Spacer(minLength: 4)
                chartControlButtons
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    curveTitleBlock
                    GeometryReader { g in
                        liveCurveChart(height: g.size.height)
                    }
                    readoutsRow
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 8) {
                        if machine.isFreeSessionInteractive || machine.isFreeModeTransitioning {
                            benchSideSummaryCard
                            freehandLiveDeck(compact: true)
                            actionButtonsRow
                        } else if benchRunStatus == .profile || benchRunStatus == .manual {
                            benchSideSummaryCard
                            freehandTakeoverCard(compact: true)
                            actionButtonsRow
                        } else {
                            extractionModePickerBar(compact: true)
                            if freehandModePref {
                                freehandUnifiedCard(compact: true)
                            } else {
                                benchSideSummaryCard
                            }
                            actionButtonsRow
                            HStack(spacing: 8) {
                                Button { showBeanSheet = true } label: {
                                    Text("选豆").font(.system(size: 12, weight: .medium)).foregroundColor(Theme.studioInk(scheme))
                                        .frame(maxWidth: .infinity).frame(height: 32)
                                        .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.studioBorder(scheme)))
                                }
                                Button { showManualSheet = true } label: {
                                    Text("手动控制").font(.system(size: 12, weight: .medium)).foregroundColor(Theme.studioInk(scheme))
                                        .frame(maxWidth: .infinity).frame(height: 32)
                                        .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.studioBorder(scheme)))
                                }
                            }
                            if effectiveFreehandPref, let blocker = freeHandStartBlocker {
                                Text(blocker).font(.system(size: 10)).foregroundColor(Theme.studioMuted(scheme)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            } else if !effectiveFreehandPref, !canStartNow, !isLiveRunning {
                                Text(startBlockerReason).font(.system(size: 10)).foregroundColor(Theme.studioMuted(scheme)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .frame(width: 248)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity)

            presetStripHorizontal
        }
        .padding(.horizontal, 14).padding(.top, embeddedInHome ? 2 : 10).padding(.bottom, 10)
    }

    private var benchSideSummaryCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("目标水量").font(.system(size: 10.5)).foregroundColor(Theme.studioMuted(scheme))
                Spacer()
                Text("\(Int(profile.finishValue)) mL").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundColor(Theme.studioInk(scheme))
            }
            HStack {
                Text("水温 / 时长").font(.system(size: 10.5)).foregroundColor(Theme.studioMuted(scheme))
                Spacer()
                Text("\(Int(profile.brewTempC))°C · ~\(Int(profile.plannedWallDuration.rounded()))s").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundColor(Theme.studioInk(scheme))
            }
            HStack {
                Text("压力安全上限").font(.system(size: 10.5)).foregroundColor(Theme.studioMuted(scheme))
                Spacer()
                Text("\(String(format: "%.1f", model.settings.maxAutoPressure)) bar").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundColor(Theme.pressureBlue)
            }
        }
        .padding(10)
        .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }

    private func portraitBench(elapsed: Double) -> some View {
        // 固定骨架：待机、曲线萃取中、手滑接管后共用同一布局与同一高度，接管时框不放大、不移位。
        let modeLocked = benchRunStatus != .idle || machine.isFreeModeTransitioning
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                telemetryBar
                HStack { Spacer(); chartControlButtons.fixedSize(horizontal: true, vertical: false) }
                curveTitleBlock
                liveCurveChart(height: 250)
                readoutsRow
                extractionModePickerBar(compact: true)
                    .disabled(modeLocked)
                    .opacity(modeLocked ? 0.65 : 1.0)
                // 待机、自由手滑待机、曲线运行、接管中、手滑运行统一渲染同一张 0 起步固定尺寸大卡，绝不切换卡片骨架
                freehandUnifiedCard(compact: false)
                actionButtonsRow
                HStack(spacing: 8) {
                    Button { showBeanSheet = true } label: {
                        Text("选豆").font(.caption.weight(.medium)).foregroundColor(Theme.studioInk(scheme))
                            .frame(maxWidth: .infinity).frame(height: 36)
                            .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.studioBorder(scheme)))
                    }
                    .disabled(isLiveRunning)
                    Button { showManualSheet = true } label: {
                        Text("手动定压 / 自由变压").font(.caption.weight(.medium)).foregroundColor(Theme.studioInk(scheme))
                            .frame(maxWidth: .infinity).frame(height: 36)
                            .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.studioBorder(scheme)))
                    }
                }
                if effectiveFreehandPref && !isLiveRunning && benchRunStatus == .idle && !machine.isFreeModeTransitioning {
                    if let blocker = freeHandStartBlocker {
                        Text(blocker).font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                    }
                } else if !effectiveFreehandPref && !canStartNow && !isLiveRunning && !machine.isFreeModeTransitioning {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                        Text(startBlockerReason).font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("预设槽位快捷切换").font(.caption.weight(.semibold)).foregroundColor(Theme.studioMuted(scheme))
                    ForEach(1...4, id: \.self) { s in presetQuickCard(slot: s, compact: false) }
                }
                if let shot = completedShot { reviewSection(shot) }
                Color.clear.frame(height: 24)
            }
            .padding(14)
        }
    }

    // MARK: - iPhone Duo 专属自适应工作台（复用原版组件；普通 iPhone/iPad 尺寸不会进入以下分支）

    /// 紧凑内联启停主按钮（与 ipadPrimaryActionButton 同一逻辑与 accessibilityIdentifier，仅高度/字号可调）；
    /// 每个 Bench 分支内只放一枚启停主按钮，绝不同屏重复。
    private func benchInlineActionButton(height: CGFloat, fontSize: CGFloat = 13) -> some View {
        Group {
            if isLiveRunning || stopping || stopUnconfirmed {
                Button { stopBrewNow() } label: {
                    HStack(spacing: 5) {
                        if stopping { ProgressView().tint(Color.white).scaleEffect(0.75) }
                        Text(stopping ? "停止中…" : (stopUnconfirmed ? "再点停止" : "立即停止")).font(.system(size: fontSize, weight: .bold)).lineLimit(1)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity).frame(height: height)
                    .background(Theme.stopRed)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("workbenchStopBtn")
            } else if freehandModePref {
                Button {
                    if let blocker = freeHandStartBlocker {
                        model.showToast(blocker)
                    } else {
                        startFreeHandBrew()
                    }
                } label: {
                    HStack(spacing: 5) {
                        if isStarting { ProgressView().tint(freeHandStartBlocker == nil ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme)).scaleEffect(0.75) }
                        Image(systemName: "hand.draw.fill").font(.system(size: fontSize - 1))
                        Text(isStarting ? (startStageText.isEmpty ? "准备中…" : startStageText) : (finished ? "再来一杯自由手滑" : "开始自由手滑"))
                            .font(.system(size: fontSize, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundColor(freeHandStartBlocker == nil ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                    .frame(maxWidth: .infinity).frame(height: height)
                    .background(freeHandStartBlocker == nil ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isStarting)
                .accessibilityIdentifier("workbenchFreehandStartBtn")
            } else {
                Button { if canStartNow || isStarting { startBrew() } else { model.showToast(startBlockerReason) } } label: {
                    HStack(spacing: 5) {
                        if isStarting { ProgressView().tint(Theme.studioOnPrimary(scheme)).scaleEffect(0.75) }
                        Text(isStarting ? "准备中…" : (finished ? "再来一杯" : "开始萃取")).font(.system(size: fontSize, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundColor(Theme.studioOnPrimary(scheme))
                    .frame(maxWidth: .infinity).frame(height: height)
                    .background(canStartNow || isStarting ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isStarting)
                .accessibilityIdentifier("workbenchStartBtn")
            }
        }
    }

    private var benchBackCircleButton: some View {
        Button {
            if embeddedInHome { onExitEmbedded?() } else { model.isExtractionVisible = false }
        } label: {
            Image(systemName: "arrow.left").font(.system(size: 11, weight: .bold)).foregroundColor(Theme.studioMuted(scheme))
                .frame(width: 26, height: 26).studioGlassCircle(scheme: scheme)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(embeddedInHome ? "返回机器首页" : "退出萃取工作台")
    }

    /// Duo 外屏竖屏（含右侧竖向状态栏后宽约 370pt、高约 480~540pt）：
    /// 模式切换顶行 + 图例 + 弹性曲线 + 全宽启停按钮（置于手滑卡正上方拇指区）+ 全宽固定手滑大卡一屏同框。
    private func outerCompactPortraitBench(elapsed: Double, size: CGSize) -> some View {
        let modeLocked = benchRunStatus != .idle || machine.isFreeModeTransitioning
        // 固定开销（顶行 32 + 图例约 18 + 启停 34 + 手滑大卡 293 + spacing 4*5=20 + 上下 padding 8）≈ 405pt
        let chartH = max(58.0, min(128.0, Double(size.height) - 405.0))
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    benchBackCircleButton
                    extractionModePickerBar(compact: true)
                        .frame(maxWidth: .infinity)
                        .disabled(modeLocked)
                        .opacity(modeLocked ? 0.65 : 1.0)
                }
                .frame(height: 36)

                legendRow
                liveCurveChart(height: CGFloat(chartH))

                benchInlineActionButton(height: 34, fontSize: 12.5)

                // 待机/运行/接管前后恒为同一张 compact 固定尺寸大卡，滑轨全宽
                freehandUnifiedCard(compact: true)

                HStack(spacing: 6) {
                    ForEach(1...4, id: \.self) { slot in compactSlotPill(slot: slot) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 6)
        }
    }

    /// Duo 外屏横屏（走紧凑左 rail 后可用宽约 470~490pt、高约 410~445pt）：
    /// 上方左曲线+右侧启停/模式/调豆选豆，下方全宽手滑大卡（滑轨宽 >430pt），曲线高按可用高弹性配平。
    private func outerCompactLandscapeBench(elapsed: Double, size: CGSize) -> some View {
        let modeLocked = benchRunStatus != .idle || machine.isFreeModeTransitioning
        // 目标：顶行 28 + 间距6 + Row2（约 106~124）+ 间距6 + 手滑大卡 293 ≤ size.height - 8
        // 留出余量反推曲线图高度
        let chartH = max(56.0, min(104.0, Double(size.height) - 368.0))
        return ScrollView(showsIndicators: false) {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    benchBackCircleButton
                    Circle().fill((statusCaption == "萃取中" || statusCaption == "自由手滑中") ? Theme.readyGreen : Theme.studioMuted(scheme)).frame(width: 7, height: 7)
                    Text(profile.name).font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.studioInk(scheme)).lineLimit(1)
                    Spacer(minLength: 2)
                    Button { showSeriesSheet = true } label: {
                        Text("曲线 \(visibleSet.count)/5").font(.system(size: 10.5, weight: .semibold)).foregroundColor(Theme.studioInk(scheme))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .studioGlassCapsule(scheme: scheme)
                    }
                    .accessibilityIdentifier("curveSeriesToggleBtn")
                    Button { showToolsMenu = true } label: {
                        Text("工具").font(.system(size: 10.5, weight: .semibold)).foregroundColor(Theme.studioInk(scheme))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .studioGlassCapsule(scheme: scheme)
                    }
                    .accessibilityIdentifier("extractionToolsBtn")
                }
                .frame(height: 28)

                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        legendRow
                        liveCurveChart(height: CGFloat(chartH))
                        HStack(spacing: 8) {
                            readoutDot(color: CurveMetric.pressure.color(scheme), label: String(format: "%.1fbar", machine.telemetry.pressureBar))
                            readoutDot(color: CurveMetric.water.color(scheme), label: String(format: "%.0fmL", max(0, machine.telemetry.volumeMl - (samples.first?.volume ?? 0))))
                            readoutDot(color: CurveMetric.temperature.color(scheme), label: String(format: "%.1f°C", machine.telemetry.brewTempC))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)

                    VStack(spacing: 5) {
                        benchInlineActionButton(height: 34, fontSize: 12.5)
                        extractionModePickerBar(compact: true)
                            .disabled(modeLocked)
                            .opacity(modeLocked ? 0.65 : 1.0)
                        HStack(spacing: 5) {
                            Button { showDoseSheet = true } label: {
                                Text("调豆").font(.system(size: 11, weight: .medium)).foregroundColor(Theme.studioInk(scheme))
                                    .frame(maxWidth: .infinity).frame(height: 24)
                                    .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.studioBorder(scheme)))
                            }
                            .buttonStyle(.plain)
                            .disabled(isLiveRunning)
                            Button { showBeanSheet = true } label: {
                                Text("选豆").font(.system(size: 11, weight: .medium)).foregroundColor(Theme.studioInk(scheme))
                                    .frame(maxWidth: .infinity).frame(height: 24)
                                    .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.studioBorder(scheme)))
                            }
                            .buttonStyle(.plain)
                            .disabled(isLiveRunning)
                        }
                    }
                    .frame(width: 158)
                }

                freehandUnifiedCard(compact: true)

                HStack(spacing: 8) {
                    ForEach(1...4, id: \.self) { slot in compactSlotPill(slot: slot) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 8)
        }
    }

    /// Duo 内屏竖屏：曲线（弹性配平高）+ 手滑大卡正下方 + 全宽启停行紧跟手滑卡正下方，一屏完整呈现主交互；
    /// 手滑大卡恒以 compact: false 全宽渲染，绝不随接管状态改变骨架。
    private func widePortraitBench(elapsed: Double, size: CGSize) -> some View {
        let modeLocked = benchRunStatus != .idle || machine.isFreeModeTransitioning
        // 固定开销（顶行 44 + 标题 20 + 读数区 24 + 模式条 36 + 非紧凑手滑大卡 357 + 启停行 42 + 间距 48 + 上下 padding 22）≈ 593pt
        let chartH = max(102.0, min(220.0, Double(size.height) - 594.0))
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    benchBackCircleButton
                    handCompactTelemetryStrip(elapsed: elapsed)
                        .frame(maxWidth: .infinity)
                    chartControlButtons
                        .fixedSize(horizontal: true, vertical: false)
                }
                .frame(height: 44)

                curveTitleBlock
                liveCurveChart(height: CGFloat(chartH))
                readoutsRow

                extractionModePickerBar(compact: true)
                    .disabled(modeLocked)
                    .opacity(modeLocked ? 0.65 : 1.0)

                freehandUnifiedCard(compact: false)
                actionButtonsRow

                VStack(alignment: .leading, spacing: 6) {
                    Text("预设槽位快捷切换").font(.caption.weight(.semibold)).foregroundColor(Theme.studioMuted(scheme))
                    HStack(spacing: 8) {
                        ForEach(1...4, id: \.self) { slot in compactSlotPill(slot: slot) }
                    }
                    HStack(spacing: 8) {
                        Button { showBeanSheet = true } label: {
                            Text("选豆").font(.caption.weight(.medium)).foregroundColor(Theme.studioInk(scheme))
                                .frame(maxWidth: .infinity).frame(height: 34)
                                .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 9))
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.studioBorder(scheme)))
                        }
                        .buttonStyle(.plain)
                        .disabled(isLiveRunning)
                        Button { showManualSheet = true } label: {
                            Text("手动定压 / 自由变压").font(.caption.weight(.medium)).foregroundColor(Theme.studioInk(scheme))
                                .frame(maxWidth: .infinity).frame(height: 34)
                                .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 9))
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.studioBorder(scheme)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
                if let shot = completedShot { reviewSection(shot) }
            }
            .padding(.horizontal, 14)
            .padding(.top, embeddedInHome ? 4 : 8)
            .padding(.bottom, 14)
        }
    }

    private func reviewSection(_ shot: ShotRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本杯回顾").font(.subheadline.bold()).foregroundColor(Theme.studioInk(scheme))
                Spacer()
                Text("\(Int(shot.measuredYieldG.rounded()))g · \(Int(shot.durationS))s").font(.caption.monospacedDigit()).foregroundColor(Theme.studioMuted(scheme))
            }
            Button { Task { await triggerReview(for: shot) } } label: {
                HStack {
                    if isReviewLoading { ProgressView().scaleEffect(0.8) }
                    Text(isReviewLoading ? "AI 正在复盘…" : (reviewText.isEmpty ? "AI 复盘这一杯" : "重新生成复盘")).font(.caption.weight(.semibold))
                }
                .foregroundColor(Theme.pressureBlue)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.pressureBlue.opacity(0.12)).clipShape(Capsule())
            }
            .disabled(isReviewLoading)
            if !reviewText.isEmpty {
                Text(reviewText).font(.caption).foregroundColor(Theme.studioInk(scheme)).fixedSize(horizontal: false, vertical: true)
            }
            if shot.profileName.contains("手滑") || shot.profileName.contains("自由手") {
                Button { saveHandTrajectoryAsProfile(shot) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                        Text(savedHandProfileName ?? "把这次手滑轨迹保存为曲线配方")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.studioInk(scheme))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.actionIdleBg(scheme))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }


    private func handCompactTelemetryStrip(elapsed: Double) -> some View {
        let t = machine.telemetry
        let sec = Int(max(0, displayElapsed()))
        let timeStr = String(format: "%02d:%02d", sec / 60, sec % 60)
        return HStack(spacing: 0) {
            handStatCell(label: "手滑计时", value: timeStr, color: Theme.studioInk(scheme))
            handStatCell(label: "实测压力 bar", value: String(format: "%.1f", t.pressureBar), color: Theme.pressureBlue)
            handStatCell(label: model.isCurrentFlowScaleMeasured() ? "秤流速 g/s" : "泵流量 ml/s", value: String(format: "%.1f", model.currentDisplayFlowMlS()), color: Theme.readyGreen)
            handStatCell(label: "秤重 g", value: weightDisplay, color: Theme.studioInk(scheme))
        }
        .padding(.vertical, 7)
        .background(Theme.studioCard(scheme))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }

    private func handStatCell(label: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.system(size: 9.5)).foregroundColor(Theme.studioMuted(scheme)).lineLimit(1).minimumScaleFactor(0.85)
            Text(value).font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit()).foregroundColor(color).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 自由手滑台（萃取中实时滑动变压/变流）

    private var isFreeSessionActive: Bool { machine.isFreeSessionInteractive }

    private var hasFreshScaleSignal: Bool { model.currentScaleSnapshot().hasFresh }

    private func switchBlockerNow() -> String? {
        FreehandLiveLogic.switchBlockerReason(
            isConnected: machine.isConnected || machine.isMockMode,
            isMockMode: machine.isMockMode,
            isReady: machine.isReady || machine.isMockMode,
            status: machine.runStatus,
            effectiveErrorCode: machine.effectiveErrorCode,
            brewBoilerEnabled: machine.config.brewBoilerEnabled || machine.isMockMode,
            isTransitioning: machine.isFreeModeTransitioning,
            autoStopEnabled: model.freeAutoStopEnabled,
            hasFreshScale: hasFreshScaleSignal
        )
    }

    private var freeHandStartBlocker: String? {
        FreehandLiveLogic.startBlockerReason(
            isConnected: machine.isConnected || machine.isMockMode,
            isMockMode: machine.isMockMode,
            isReady: machine.isReady || machine.isMockMode,
            status: machine.runStatus,
            effectiveErrorCode: machine.effectiveErrorCode,
            brewBoilerEnabled: machine.config.brewBoilerEnabled || machine.isMockMode,
            pressureBar: machine.telemetry.pressureBar,
            autoStopEnabled: fhAutoStop,
            hasFreshScale: hasFreshScaleSignal
        )
    }

    private var freeHandChartName: String {
        let m = pendingSwitchTargetMode ?? (machine.freeSessionMode)
        return "自由手滑 · \(m.label)"
    }

    private var isFreeHandChartContext: Bool {
        if isHostCurveSession { return false }
        if sessionWasFreeHand || freeSessionLocked || machine.runStatus == .freeVariable { return true }
        if machine.isFreeModeTransitioning && machine.preFreeTransitionStatus == .freeVariable { return true }
        return freehandModePref && (isLiveRunning || (!isLiveRunning && machine.runStatus != .profile && machine.runStatus != .manual))
    }

    private var chartDisplayProfile: BrewProfile {
        if isFreeHandChartContext {
            let rawFreeMode = pendingSwitchTargetMode ?? ((benchRunStatus == .freeVariable || machine.isFreeModeTransitioning) ? machine.freeSessionMode : fhSwitchMode)
            let mode: StagePriority = machine.capabilities.supportsFlowControl ? rawFreeMode : .pressure
            let target: Double
            if pendingSwitchTargetMode != nil {
                target = pendingSwitchTarget
            } else if benchRunStatus == .freeVariable || machine.isFreeModeTransitioning {
                target = mode == .pressure ? machine.freeTargetPressure : machine.freeTargetFlow
            } else {
                target = 0.0
            }
            let elapsed = displayElapsed()
            let dur = max(40, Int(elapsed) + 20)
            let st = BrewStage(label: mode.label, duration: dur, priority: mode,
                               pressure: mode == .pressure ? target : 0,
                               flow: mode == .flow ? target : 0)
            let tempC = Int(machine.config.brewTempTarget)
            return BrewProfile(name: freeHandChartName, brewTempC: tempC > 1 ? tempC : 92,
                               finishKind: .volume, finishValue: 200, stages: [st])
        }
        if isHostCurveSession, let hp = machine.activeHostProfile { return hp }
        return profile
    }

    private func extractionModePickerBar(compact: Bool) -> some View {
        HStack(spacing: 4) {
            modePickerButton(title: compact ? "曲线配方" : "曲线配方萃取", selected: !freehandModePref) {
                freehandModePref = false
            }
            modePickerButton(title: compact ? "自由手滑" : "✋ 自由手滑", selected: freehandModePref) {
                freehandModePref = true
            }
        }
        .padding(3)
        .background(Theme.actionIdleBg(scheme))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func modePickerButton(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                .foregroundColor(selected ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                .frame(maxWidth: .infinity).frame(height: 30)
                .background(selected ? Theme.studioPrimary(scheme) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(title)
    }

    private func freehandLiveDeck(compact: Bool) -> some View {
        freehandUnifiedCard(compact: compact)
    }

    private func fhSmallActionBtn(title: String, accentText: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(accentText ?? Theme.studioInk(scheme))
                .frame(maxWidth: .infinity).frame(height: 30)
                .background(Theme.actionIdleBg(scheme))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func fhPresetPill(label: String, target: Double, upper: Double) -> some View {
        let mode = machine.freeSessionMode
        return Button {
            machine.setFreeTargetLive(mode: mode, target: target, userMaxPressureBar: model.settings.maxAutoPressure, immediate: true)
        } label: {
            Text(label)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(Theme.studioInk(scheme))
                .frame(maxWidth: .infinity).frame(height: 28)
                .background(Theme.actionIdleBg(scheme))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func freehandScrubberView(mode: StagePriority, value: Double, upper: Double, measured: Double, height: CGFloat, enabled: Bool, accent: Color, dimWhenDisabled: Bool = true, onDrag: @escaping (Double, Bool) -> Void) -> some View {
        let safeUpper = max(0.1, upper)
        let frac = max(0, min(1, value / safeUpper))
        let mFrac = max(0, min(1, measured / safeUpper))
        return GeometryReader { geo in
            let w = max(1, geo.size.width)
            let thumbD: CGFloat = height * 0.62
            let usableW = max(1, w - thumbD)
            let thumbX = frac * usableW
            let measX = mFrac * usableW
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height * 0.24, style: .continuous)
                    .fill(Theme.actionIdleBg(scheme))
                RoundedRectangle(cornerRadius: height * 0.24, style: .continuous)
                    .fill(accent.opacity(scheme == .dark ? 0.36 : 0.22))
                    .frame(width: thumbX + thumbD * 0.5)
                // Measured indicator bar
                Capsule().fill(Theme.pressureBlue).frame(width: 3.5, height: height * 0.68)
                    .offset(x: measX + thumbD * 0.5 - 1.75)
                // Target thumb
                Circle().fill(Theme.studioPrimary(scheme))
                    .frame(width: thumbD, height: thumbD)
                    .overlay(Circle().stroke(Theme.studioCard(scheme), lineWidth: 2))
                    .shadow(color: Color.black.opacity(0.18), radius: 2, x: 0, y: 1)
                    .offset(x: thumbX)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard enabled else { return }
                        let rel = (v.location.x - thumbD * 0.5) / usableW
                        let val = FreehandLiveLogic.clampTarget(mode: mode, value: Double(rel) * safeUpper, maxPressureBar: model.settings.maxAutoPressure)
                        onDrag(val, true)
                    }
                    .onEnded { v in
                        guard enabled else { return }
                        let rel = (v.location.x - thumbD * 0.5) / usableW
                        let val = FreehandLiveLogic.clampTarget(mode: mode, value: Double(rel) * safeUpper, maxPressureBar: model.settings.maxAutoPressure)
                        onDrag(val, false)
                    }
            )
            .accessibilityIdentifier("freehandScrubber")
            .opacity(enabled || !dimWhenDisabled ? 1.0 : 0.5)
        }
        .frame(height: height)
    }

    private func freehandTakeoverCard(compact: Bool) -> some View {
        freehandUnifiedCard(compact: compact)
    }

    /// 固定尺寸的统一手滑/接管大卡：接管前（曲线萃取中）、接管中、接管后行数与高度完全一致，绝不跳动。
    private func freehandUnifiedCard(compact: Bool) -> some View {
        // 切维度/接管握手期间 runStatus 会短暂退回 idle，用 isFreeModeTransitioning 维持手滑激活态，避免数字掉0、按钮闪灰
        let isHostSess = isHostCurveSession
        let isHandActive = (machine.isFreeSessionInteractive || machine.isFreeModeTransitioning) && !isHostSess
        let isCurveRunning = machine.runStatus == .profile || machine.runStatus == .manual || isHostSess
        let rawMode: StagePriority = pendingSwitchTargetMode ?? (isHostSess ? machine.hostCurvePrimary : (isHandActive ? machine.freeSessionMode : fhSwitchMode))
        let mode: StagePriority = (rawMode == .flow && !machine.capabilities.supportsFlowControl) ? .pressure : rawMode
        let unit = mode == .pressure ? "bar" : "ml/s"
        let upper = mode == .pressure ? FreehandLiveLogic.maxPressureLimit(userMaxPressureBar: model.settings.maxAutoPressure) : FreehandLiveLogic.maxFlowLimit()
        // 变流时的实测流量参考（卡上「实测 ml/s」、滑轨参考标记点、接管前锚点）统一用电子秤出液流速，不用机器泵流量
        let refScaleFlow = model.currentDisplayFlowMlS()
        let measuredVal = mode == .pressure ? machine.telemetry.pressureBar : refScaleFlow
        let secondaryVal = mode == .pressure ? refScaleFlow : machine.telemetry.pressureBar
        let secondaryUnit = mode == .pressure ? (model.isCurrentFlowScaleMeasured() ? "g/s" : "mL/s") : "bar"
        let idleBaseTarget: Double = 0
        let targetVal = fhDragValue ?? (isHostSess ? machine.hostCurveCommandedMain : (isHandActive ? (mode == .pressure ? machine.freeTargetPressure : machine.freeTargetFlow) : (isCurveRunning ? max(0, min(upper, measuredVal)) : idleBaseTarget)))
        let isTrans = machine.isFreeModeTransitioning || fhActionBusy || takeoverInFlight || isStarting

        let statusTitle: String = {
            if isHostSess { return "托管曲线 · \(machine.hostCurvePrimary == .pressure ? "定压限流" : "定流限压")" }
            if isStarting { return "手滑启动中…" }
            if takeoverInFlight { return "手滑接管中…" }
            if machine.isFreeModeTransitioning || fhActionBusy { return "切换模式中…" }
            if isHandActive { return "手滑中 · \(mode == .pressure ? "压力" : "流量")优先\(machine.freeLimitEnabled ? "·限幅开" : "")" }
            if isCurveRunning { return "曲线自动中 · 滑动松手接管" }
            if let info = fhInfoText, info.contains("切换未完成"), machine.runStatus != .freeVariable, !machine.litaFreeSessionLive {
                return "切换未完成 · 可重推手滑或切维度"
            }
            return "自由手滑 · 从 0 推滑即线性调压"
        }()

        let infoLine: String = {
            if isHostSess {
                return machine.hostCurveStatusNote.isEmpty ? "托管曲线运行中：滑动手动可平滑接管，图内点线为限幅上限。" : machine.hostCurveStatusNote
            }
            if !machine.pressureRampStatusNote.isEmpty && (machine.pressureRampEnabled || machine.pressureRampActive) {
                return machine.pressureRampStatusNote
            }
            if let fh = fhInfoText { return fh }
            if isHandActive && machine.freeLimitEnabled {
                if machine.limitEngagedNow {
                    return mode == .pressure
                        ? String(format: "限流介入：已自动收压以守住上限 %.1f ml/s（泵流量 %.1f / 杯口秤流速 %.1f）。", machine.freeFlowLimitMlS, machine.estimatedFlowMlS, model.currentDisplayFlowMlS())
                        : String(format: "限压介入：已自动收流以守住压力上限 %.1f bar（实测压力 %.1f）。", machine.freePressureLimitBar, machine.telemetry.pressureBar)
                }
                return mode == .pressure
                    ? String(format: "限流保护中（上限 %.1f ml/s）：正常推滑控制压力，超流才自动收压。", machine.freeFlowLimitMlS)
                    : String(format: "限压保护中（上限 %.1f bar）：正常推滑控制流量，超压才自动收流。", machine.freePressureLimitBar)
            }
            if isHandActive {
                if mode == .flow && machine.capabilities.supportsFlowControl {
                    return "目标为泵端流量设定(ml/s)，实测处为杯口秤流速参考；推滑轨实时变流，松手保持。"
                }
                return machine.capabilities.supportsFlowControl ? "按住滑轨拖动实时变压/变流，松手保持当前设定目标。" : "按住滑轨拖动实时变压，松手保持当前设定压力。"
            }
            if mode == .flow && !isCurveRunning && machine.capabilities.supportsFlowControl {
                return "从 0 向右推滑轨设定流量目标（泵端 ml/s），实测处显示杯口秤流速作参考。"
            }
            return isCurveRunning ? "按住滑轨推动即可实时接管，压力随手位置线性变化。" : "从 0 向右推滑轨压力随手实时线性上升，左推降压，停在哪保持哪。"
        }()

        return VStack(alignment: .leading, spacing: compact ? 6 : 9) {
            // 1. 标题与维度切换（位置固定）
            HStack(spacing: 6) {
                Circle()
                    .fill(isTrans || ((isHostSess || (isHandActive && machine.freeLimitEnabled)) && machine.limitEngagedNow) ? Color.orange : (isHandActive || isHostSess ? Theme.readyGreen : Theme.pressureBlue))
                    .frame(width: 8, height: 8)
                Text(statusTitle)
                    .font(.system(size: compact ? 11 : 13, weight: .bold))
                    .foregroundColor(Theme.studioInk(scheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                Button {
                    if isHandActive {
                        switchFreeDimension(to: mode == .pressure ? .flow : .pressure)
                    } else {
                        fhDragValue = nil
                        fhSwitchMode = mode == .pressure ? .flow : .pressure
                    }
                } label: {
                    Text(mode == .pressure ? "切为变流" : "切为变压")
                        .font(.system(size: compact ? 10.5 : 12, weight: .semibold))
                        .foregroundColor(Theme.studioInk(scheme))
                        .padding(.horizontal, compact ? 7 : 10)
                        .frame(minHeight: compact ? 22 : 25)
                        .background(Theme.actionIdleBg(scheme))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isTrans || !machine.capabilities.supportsFlowControl)
                .opacity(machine.capabilities.supportsFlowControl ? 1.0 : 0.0)
                .allowsHitTesting(machine.capabilities.supportsFlowControl)
                .accessibilityIdentifier("freehandSwitchModeBtn")
            }

            // 2. 目标大字 + 实测双读数（副读数始终显示，不随 compact/状态增减行）
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f", targetVal))
                    .font(.system(size: compact ? 26 : 32, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundColor(Theme.studioInk(scheme))
                    .frame(minWidth: compact ? 50 : 62, alignment: .leading)
                    .accessibilityIdentifier("freehandTargetValueBig")
                Text(unit)
                    .font(.system(size: compact ? 12 : 14, weight: .semibold))
                    .foregroundColor(Theme.studioMuted(scheme))
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(mode == .pressure
                         ? "实测 \(String(format: "%.1f", measuredVal)) bar"
                         : "\(model.isCurrentFlowScaleMeasured() ? "秤流速" : "泵流量") \(String(format: "%.1f", measuredVal)) \(model.isCurrentFlowScaleMeasured() ? "g/s" : "mL/s")")
                        .font(.system(size: compact ? 10.5 : 12, weight: .semibold).monospacedDigit())
                        .foregroundColor(Theme.pressureBlue)
                    Text("\(mode == .pressure ? (model.isCurrentFlowScaleMeasured() ? "秤流速" : "泵流量") : "压力") \(String(format: "%.1f", secondaryVal)) \(secondaryUnit)")
                        .font(.system(size: compact ? 9.5 : 10).monospacedDigit())
                        .foregroundColor(Theme.studioMuted(scheme))
                }
            }

            // 3. 固定高度大滑轨
            let isLinearStartInFlight = isStarting && freeSessionLocked
            // 手动线性跟手关键：本次线性启动/接管握手期间滑轨手势绝不中断（持续跟手缓存目标），仅切维度/微调忙时锁定
            let scrubberEnabled = !fhActionBusy && !(machine.isFreeModeTransitioning && !isLinearStartInFlight && !takeoverInFlight)
            freehandScrubberView(
                mode: mode, value: targetVal, upper: upper, measured: measuredVal,
                height: compact ? 44 : 56, enabled: scrubberEnabled,
                accent: Theme.pressureBlue, dimWhenDisabled: false,
                onDrag: { v, editing in handleTakeoverDrag(value: v, editing: editing, modeHint: mode) }
            )

            // 4. 微调与归零行（始终存在）
            HStack(spacing: 6) {
                fhSmallActionBtn(title: "−0.5") {
                    applyFreeTargetOrTakeover(mode: mode, target: targetVal - 0.5)
                }
                fhSmallActionBtn(title: "+0.5") {
                    applyFreeTargetOrTakeover(mode: mode, target: targetVal + 0.5)
                }
                fhSmallActionBtn(title: mode == .pressure ? "泄压暂停 0bar" : "停流保持 0ml/s", accentText: Theme.stopRed) {
                    applyFreeTargetOrTakeover(mode: mode, target: 0)
                    if isHandActive {
                        model.showToast("已归零并保持自由手滑模式，随时滑动滑轨即可恢复出水")
                    }
                }
            }
            .disabled(isTrans)
            .opacity(1.0)

            // 5. 快捷预设行（始终存在，点击可直接接管到该预设）
            HStack(spacing: 6) {
                if mode == .pressure {
                    ForEach([3.0, 6.0, 9.0], id: \.self) { pVal in
                        fixedPresetBtn(label: String(format: "%.0f bar", pVal)) {
                            applyFreeTargetOrTakeover(mode: mode, target: pVal)
                        }
                    }
                } else {
                    ForEach([2.0, 4.0, 6.0], id: \.self) { fVal in
                        fixedPresetBtn(label: String(format: "%.0f ml/s", fVal)) {
                            applyFreeTargetOrTakeover(mode: mode, target: fVal)
                        }
                    }
                }
            }
            .disabled(isTrans)
            .opacity(1.0)

            // 5.5 手滑限幅行（常驻固定高度，所有状态行数与行高完全一致；单泵机型不显示限流设定但保留行高占位）
            HStack(spacing: compact ? 5 : 8) {
                if machine.capabilities.supportsFlowControl {
                Button {
                    if machine.machineModel.isLita && !machine.isMockMode {
                        model.showToast("LITA 手滑由机身自由模式直接执行，App 托管「限幅」外环仅 DATA-S 支持，此开关在 LITA 不生效，请注意控制目标压力/流量")
                    } else {
                        machine.freeLimitEnabled.toggle()
                    }
                } label: {
                    HStack(spacing: 2) {
                        Circle().fill(machine.freeLimitEnabled ? Color.white : Theme.studioMuted(scheme)).frame(width: 5, height: 5)
                        Text(mode == .pressure ? "限流" : "限压")
                            .font(.system(size: compact ? 10 : 11.5, weight: .bold))
                    }
                    .foregroundColor(machine.freeLimitEnabled ? Color.white : Theme.studioMuted(scheme))
                    .frame(width: compact ? 42 : 50, height: 24)
                    .background(machine.freeLimitEnabled ? (mode == .pressure ? CurveMetric.flow.color(scheme) : Theme.pressureBlue) : Theme.actionIdleBg(scheme))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("handLimitToggleBtn")

                if mode == .pressure {
                    Slider(
                        value: Binding(get: { machine.freeFlowLimitMlS }, set: { machine.freeFlowLimitMlS = ($0 * 10).rounded() / 10.0 }),
                        in: 0.5...8.0, step: 0.1
                    )
                    .tint(CurveMetric.flow.color(scheme))
                    .frame(minWidth: 36, maxWidth: .infinity)
                    Text(String(format: "≤%.1fml/s", machine.freeFlowLimitMlS))
                        .font(.system(size: compact ? 9.5 : 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(Theme.studioInk(scheme))
                        .frame(width: compact ? 52 : 64, alignment: .trailing)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else {
                    Slider(
                        value: Binding(get: { machine.freePressureLimitBar }, set: { machine.freePressureLimitBar = ($0 * 10).rounded() / 10.0 }),
                        in: 1.0...max(2.0, FreehandLiveLogic.maxPressureLimit(userMaxPressureBar: model.settings.maxAutoPressure)), step: 0.1
                    )
                    .tint(Theme.pressureBlue)
                    .frame(minWidth: 36, maxWidth: .infinity)
                    Text(String(format: "≤%.1fbar", machine.freePressureLimitBar))
                        .font(.system(size: compact ? 9.5 : 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(Theme.studioInk(scheme))
                        .frame(width: compact ? 52 : 64, alignment: .trailing)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                }
            }
            .frame(height: compact ? 30 : 34)
            .disabled(isTrans || !machine.capabilities.supportsFlowControl)
            .opacity(isTrans ? 0.7 : 1.0)
            .allowsHitTesting(machine.capabilities.supportsFlowControl)
            .accessibilityIdentifier("handLimitRowFixed")

            // 5.6 压力斜坡行（常驻固定高度：开关 + 参数摘要 + 执行/停止，所有状态行数与行高完全一致）
            pressureRampRow(compact: compact, isTrans: isTrans, isHandActive: isHandActive, mode: mode)

            // 6. 自动停萃与去皮行（控件占位恒定，不随开关伸缩）
            HStack(spacing: 8) {
                Button {
                    if model.freeAutoStopEnabled {
                        model.freeAutoStopEnabled = false
                    } else {
                        if !hasFreshScaleSignal {
                            model.showToast("未检测到新鲜电子秤读数，请先连接电子秤再开启自动停萃")
                            return
                        }
                        model.freeAutoStopEnabled = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: model.freeAutoStopEnabled ? "checkmark.circle.fill" : "circle")
                            .font(.caption)
                        Text("到液重自动停")
                            .font(.system(size: compact ? 10 : 11.5, weight: .medium))
                    }
                    .foregroundColor(model.freeAutoStopEnabled ? Theme.readyGreen : Theme.studioMuted(scheme))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 2)

                HStack(spacing: 4) {
                    Button { model.freeAutoStopWeightG = max(15.0, model.freeAutoStopWeightG - 5) } label: {
                        Text("−").font(.caption.bold()).foregroundColor(Theme.studioInk(scheme))
                            .frame(width: 20, height: 20).background(Theme.actionIdleBg(scheme)).clipShape(Circle())
                    }.buttonStyle(.plain)
                    Text("\(Int(model.freeAutoStopWeightG))g")
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(model.freeAutoStopEnabled ? Theme.studioInk(scheme) : Theme.studioMuted(scheme))
                        .frame(minWidth: 26)
                    Button { model.freeAutoStopWeightG = min(100.0, model.freeAutoStopWeightG + 5) } label: {
                        Text("+").font(.caption.bold()).foregroundColor(Theme.studioInk(scheme))
                            .frame(width: 20, height: 20).background(Theme.actionIdleBg(scheme)).clipShape(Circle())
                    }.buttonStyle(.plain)
                }

                Button {
                    if scale.isConnected {
                        Task { _ = await model.tareCurrentScale() }
                    } else {
                        model.showToast("请先连接电子秤再执行去皮")
                    }
                } label: {
                    Text("去皮")
                        .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
                        .foregroundColor(scale.isConnected ? Theme.studioInk(scheme) : Theme.studioMuted(scheme))
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(Theme.actionIdleBg(scheme)).clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("电子秤去皮")
            }
            .frame(minHeight: 22)
            .disabled(isTrans || isHostSess)
            .opacity(isHostSess ? 0.55 : 1.0)

            // 7. 固定高度说明框（无论提示出现/消失，高度恒定，绝不撑大卡片）
            Text(infoLine)
                .font(.system(size: compact ? 10 : 11))
                .foregroundColor((fhInfoText != nil || isHostSess || (isHandActive && machine.limitEngagedNow)) ? Theme.pressureBlue : Theme.studioMuted(scheme))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, minHeight: compact ? 24 : 28, maxHeight: compact ? 24 : 28, alignment: .topLeading)
        }
        .padding(compact ? 10 : 12)
        .background(Theme.studioCard(scheme))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.pressureBlue.opacity(isHandActive ? 0.45 : 0.3), lineWidth: 1.2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("freehandUnifiedCard")
    }

    private func pressureRampRow(compact: Bool, isTrans: Bool, isHandActive: Bool, mode: StagePriority) -> some View {
        let cfg = machine.pressureRampConfigSnapshot(maxPressureBar: model.settings.maxAutoPressure)
        let isRamping = machine.pressureRampPhase == .ramping
        let btnText = isRamping ? "停斜坡" : ((isHandActive && mode == .pressure) ? "执行斜坡" : "斜坡开萃")
        return HStack(spacing: compact ? 5 : 8) {
            Button {
                machine.pressureRampEnabled.toggle()
            } label: {
                HStack(spacing: 2) {
                    Circle().fill(machine.pressureRampEnabled ? Color.white : Theme.studioMuted(scheme)).frame(width: 5, height: 5)
                    Text("斜坡")
                        .font(.system(size: compact ? 10 : 11.5, weight: .bold))
                }
                .foregroundColor(machine.pressureRampEnabled ? Color.white : Theme.studioMuted(scheme))
                .frame(width: compact ? 42 : 50, height: 24)
                .background(machine.pressureRampEnabled ? Theme.pressureBlue : Theme.actionIdleBg(scheme))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pressureRampToggleBtn")

            Button {
                showPressureRampSheet = true
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.up.right.and.arrow.down.left")
                        .font(.system(size: compact ? 8.5 : 9.5))
                    Text(cfg.shortSummaryText)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundColor(Theme.studioInk(scheme))
                .padding(.horizontal, compact ? 6 : 9)
                .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
                .background(Theme.actionIdleBg(scheme))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pressureRampParamsBtn")

            Button {
                if isRamping {
                    machine.stopPressureRampKeepTarget()
                } else {
                    startPressureRampFromCard()
                }
            } label: {
                Text(btnText)
                    .font(.system(size: compact ? 10 : 11, weight: .bold))
                    .foregroundColor(isRamping ? Color.white : Theme.studioInk(scheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: compact ? 56 : 66, height: 24)
                    .background(isRamping ? Theme.stopRed : Theme.actionIdleBg(scheme))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isTrans && !isRamping)
            .opacity((isTrans && !isRamping) ? 0.6 : 1.0)
            .accessibilityIdentifier("pressureRampRunBtn")
        }
        .frame(height: compact ? 30 : 34)
    }

    private func startPressureRampFromCard() {
        if !machine.supportsFreehandSlider { notifyLITALiveUnsupported(); return }
        guard !fhActionBusy, !takeoverInFlight else { return }
        let inPressFree = machine.isFreeSessionInteractive && machine.freeSessionMode == .pressure
        if !inPressFree {
            if let blocker = freeHandStartBlocker {
                model.showToast(blocker)
                return
            }
            if finished { resetForNextCup() }
            startAbortedNoBrew = false
            startError = nil
            bodyIdleTicks = 0
            userStopRequested = false
            stopUnconfirmed = false
            freeSessionLocked = true
            sessionWasFreeHand = true
            fhSwitchMode = .pressure
            fhAutoStop = model.freeAutoStopEnabled
            fhTargetWeight = model.freeAutoStopWeightG
            isStarting = true
            startAbortedNoBrew = false
            startStageText = ""
            fhInfoText = nil
        } else {
            fhSwitchMode = .pressure
        }
        Task { @MainActor in
            do {
                if !inPressFree {
                    model.freeAutoStopEnabled = fhAutoStop
                    model.freeAutoStopWeightG = fhTargetWeight
                    await model.prepareScaleZeroBeforeBrew()
                    model.prepareFreshLiveCurveForNextBrew()
                }
                try await machine.startPressureRampFromUI(userMaxPressureBar: model.settings.maxAutoPressure)
                sawRunning = true
                finished = false
                completedShot = nil
                isStarting = false
                startStageText = ""
            } catch {
                isStarting = false
                startStageText = ""
                if !inPressFree { clearFailedStartSessionFlagsIfIdle() }
                if case ModbusProtocolError.cancelled = error {
                    // 用户主动停止打断，静默复位
                } else {
                    model.showToast("压力斜坡启动未完成：\(error.localizedDescription)")
                }
            }
        }
    }

    private func fixedPresetBtn(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(Theme.studioInk(scheme))
                .frame(maxWidth: .infinity).frame(height: 28)
                .background(Theme.actionIdleBg(scheme))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("freehandPreset_\(label)")
    }

    private var effectiveFreehandPref: Bool { freehandModePref && machine.supportsFreehandSlider }
    @State private var lastLitaHandNoticeAt: Date = .distantPast
    private func notifyLITALiveUnsupported() {
        let now = Date()
        guard now.timeIntervalSince(lastLitaHandNoticeAt) > 2.5 else { return }
        lastLitaHandNoticeAt = now
        model.showToast(LITAControlPolicy.freehandUnsupportedMessage)
    }

    private func applyFreeTargetOrTakeover(mode: StagePriority, target: Double) {
        if !machine.supportsFreehandSlider { notifyLITALiveUnsupported(); return }
        if mode == .flow && !machine.capabilities.supportsFlowControl {
            model.showToast("\(machine.machineModel.displayName) 为单泵机型，仅支持变压")
            return
        }
        let clamped = FreehandLiveLogic.clampTarget(mode: mode, value: target, maxPressureBar: model.settings.maxAutoPressure)
        if machine.isFreeSessionInteractive && !machine.isHostCurveActive && !machine.isFreeModeTransitioning {
            machine.setFreeTargetLive(mode: mode, target: clamped, userMaxPressureBar: model.settings.maxAutoPressure, immediate: true)
        } else if machine.runStatus == .profile || machine.runStatus == .manual || machine.isHostCurveActive {
            fhSwitchMode = mode
            performTakeover(mode: mode, target: clamped)
        } else if machine.runStatus == .idle {
            // 待机点预设/±0.5：直接自动开萃手滑，无需先点曲线
            if target <= 0.01 {
                model.showToast("当前已在 0 位：点 +0.5 或向右滑滑轨即可开萃")
                return
            }
            startFreeHandDirect(mode: mode, target: clamped)
        }
    }

    private func handleTakeoverDrag(value: Double, editing: Bool, modeHint: StagePriority? = nil) {
        if !machine.supportsFreehandSlider { notifyLITALiveUnsupported(); return }
        let activeMode = modeHint ?? fhSwitchMode
        if activeMode == .flow && !machine.capabilities.supportsFlowControl { return }
        // 1. 已在自由手滑运行中：推到哪里压力就实时给到哪里（线性跟随手指，松手只是停在当前位置）
        if machine.isFreeSessionInteractive && !machine.isHostCurveActive && !machine.isFreeModeTransitioning {
            machine.setFreeTargetLive(mode: machine.freeSessionMode, target: value, userMaxPressureBar: model.settings.maxAutoPressure, immediate: !editing)
            fhDragValue = editing ? value : nil
            return
        }
        // 2. 线性启动/接管握手进行中：手指继续滑不中断，实时缓存到机器层 pendingLiveFreeTarget，开泵确认瞬间自动追到手指最新位置
        let inLinearHandshake = (isStarting && freeSessionLocked) || (takeoverInFlight && machine.isFreeModeTransitioning)
        if inLinearHandshake {
            let m = takeoverInFlight ? activeMode : fhSwitchMode
            fhDragValue = editing ? value : nil
            machine.setFreeTargetLive(mode: m, target: value, userMaxPressureBar: model.settings.maxAutoPressure, immediate: !editing)
            return
        }
        // 其它过渡（如右上角切维度按钮进行中）：忽略滑轨操作避免打断切换
        if machine.isFreeModeTransitioning || fhActionBusy || takeoverInFlight { return }

        // 3. 待机手动线性变压/变流：从 0 起步，手指向右推离 0 位（≥0.3）立即开泵按当前位置给压，不等松手！
        if machine.runStatus == .idle {
            fhSwitchMode = activeMode
            if value < 0.3 {
                // 还在 0 附近：只本地预览大字，松手回到 0.0；不启动泵
                fhDragValue = editing ? value : nil
                return
            }
            startFreeHandDirect(mode: activeMode, target: value)
            return
        }

        // 4. 曲线运行中（含 App 托管限幅曲线）：手指一推即开始接管到当前位置，同维度接管不停泵直接移交，松手保持
        if machine.runStatus == .profile || machine.runStatus == .manual || machine.isHostCurveActive {
            fhSwitchMode = activeMode
            fhDragValue = value
            performTakeover(mode: activeMode, target: value, fromDrag: true)
        }
    }

    private func performTakeover(mode: StagePriority, target: Double, fromDrag: Bool = false) {
        if !machine.supportsFreehandSlider { notifyLITALiveUnsupported(); return }
        guard !takeoverInFlight else { return }
        if mode == .flow && !machine.capabilities.supportsFlowControl {
            if !fromDrag { model.showToast("\(machine.machineModel.displayName) 为单泵机型，不支持变流") }
            return
        }
        if let blocker = FreehandLiveLogic.switchBlockerReason(
            isConnected: machine.isConnected || machine.isMockMode, isMockMode: machine.isMockMode,
            isReady: machine.isReady || machine.isMockMode, status: machine.runStatus,
            effectiveErrorCode: machine.effectiveErrorCode, brewBoilerEnabled: machine.config.brewBoilerEnabled || machine.isMockMode,
            isTransitioning: machine.isFreeModeTransitioning, autoStopEnabled: false, hasFreshScale: true
        ) {
            fhInfoText = blocker
            if !fromDrag { model.showToast(blocker) }
            return
        }
        takeoverInFlight = true
        Task { @MainActor in
            do {
                try await machine.switchOrTakeOverToFreeSession(mode: mode, target: target, userMaxPressureBar: model.settings.maxAutoPressure)
                if let latest = fhDragValue, machine.freeSessionMode == mode {
                    machine.setFreeTargetLive(mode: mode, target: latest, userMaxPressureBar: model.settings.maxAutoPressure, immediate: true)
                }
                fhDragValue = nil
                takeoverInFlight = false
                freeSessionLocked = true
                sessionWasFreeHand = true
                model.showToast("已切换为自由手滑（\(mode.label)），现在滑动滑杆实时控制")
            } catch {
                takeoverInFlight = false
                fhDragValue = nil
                clearFailedStartSessionFlagsIfIdle()
                if case ModbusProtocolError.cancelled = error {
                    fhInfoText = nil
                } else {
                    fhInfoText = "接管未完成：\(error.localizedDescription)"
                    model.showToast("接管未完成：\(error.localizedDescription)")
                }
            }
        }
    }

    private func switchFreeDimension(to newMode: StagePriority) {
        if !machine.supportsFreehandSlider { notifyLITALiveUnsupported(); return }
        guard !fhActionBusy, !machine.isFreeModeTransitioning else { return }
        if newMode == .flow && !machine.capabilities.supportsFlowControl {
            model.showToast("\(machine.machineModel.displayName) 为单泵机型，仅支持变压")
            return
        }
        if let blocker = switchBlockerNow() {
            fhInfoText = blocker
            model.showToast(blocker)
            return
        }
        fhActionBusy = true
        dimensionSwitchInFlight = true
        freeSessionLocked = true
        sessionWasFreeHand = true
        finished = false
        sawRunning = true
        startError = nil
        startStageText = ""
        fhSwitchMode = newMode
        pendingSwitchTargetMode = newMode
        // 平滑衔接当前工况：切向某维度时优先以当前实测值为起步目标，避免沿用陈旧预设值导致水压/流速猛冲或憋停
        // 切维度起步目标取当前实测基准：压力取当前压力 bar，流量优先取统一秤参考流速、无秤回退 1411 斜率估算泵流量 estimatedFlowMlS。
        // 不用 1422（telemetry.flowMlS 存在 0.97–2.09x 漂移），也不硬编码回跳 6.0 bar / 3.5 ml/s；手指按住滑轨时直接沿用 fhDragValue。
        let refVal: Double
        if newMode == .pressure {
            refVal = machine.telemetry.pressureBar > 0.2 ? machine.telemetry.pressureBar : 0.0
        } else {
            refVal = model.isCurrentFlowScaleMeasured() ? model.currentDisplayFlowMlS() : (machine.estimatedFlowMlS > 0.05 ? machine.estimatedFlowMlS : 0.0)
        }
        let target: Double = FreehandLiveLogic.clampTarget(mode: newMode, value: fhDragValue ?? refVal, maxPressureBar: model.settings.maxAutoPressure)
        pendingSwitchTarget = target
        Task { @MainActor in
            defer {
                fhActionBusy = false
                dimensionSwitchInFlight = false
                pendingSwitchTargetMode = nil
                pendingSwitchTarget = 0
                // 若切换未完成且机器确实已停在待机，再释放会话锁（用户正常点击切换路径绝不到此分支）
                if machine.runStatus != .freeVariable && !machine.litaFreeSessionLive && !machine.isFreeModeTransitioning && !userStopRequested {
                    freeSessionLocked = false
                }
                clearFailedStartSessionFlagsIfIdle()
            }
            do {
                try await machine.switchOrTakeOverToFreeSession(mode: newMode, target: target, userMaxPressureBar: model.settings.maxAutoPressure)
                freeSessionLocked = true
                sessionWasFreeHand = true
                fhInfoText = "已切换为\(newMode == .pressure ? "压力优先（滑 bar 变压）" : "流量优先（滑 ml/s 变流）")"
            } catch {
                if case ModbusProtocolError.cancelled = error {
                    fhInfoText = nil
                } else {
                    fhInfoText = "切换未完成：\(error.localizedDescription)"
                    model.showToast("切换模式未完成：\(error.localizedDescription)")
                }
            }
        }
    }

    private func startFreeHandBrew() {
        if !machine.supportsFreehandSlider { notifyLITALiveUnsupported(); return }
        guard !isStarting, !fhActionBusy else { return }
        if let blocker = freeHandStartBlocker {
            model.showToast(blocker)
            return
        }
        if finished { resetForNextCup() }
        startAbortedNoBrew = false
        startError = nil
        bodyIdleTicks = 0
        userStopRequested = false
        stopUnconfirmed = false
        freeSessionLocked = true
        sessionWasFreeHand = true
        isStarting = true
        startAbortedNoBrew = false
        startError = nil
        startStageText = ""
        fhInfoText = nil
        let mode: StagePriority = machine.capabilities.supportsFlowControl ? fhSwitchMode : .pressure
        // 从 0 起步进入自由模式：开泵初始目标为 0 bar（或 0 ml/s），按住滑轨推离 0 实时线性加压
        let initTarget: Double = 0.0
        Task { @MainActor in
            do {
                model.freeAutoStopEnabled = fhAutoStop
                model.freeAutoStopWeightG = fhTargetWeight
                await model.prepareScaleZeroBeforeBrew()
                model.prepareFreshLiveCurveForNextBrew()
                try await machine.switchOrTakeOverToFreeSession(mode: mode, target: initTarget, userMaxPressureBar: model.settings.maxAutoPressure)
                sawRunning = true
                finished = false
                completedShot = nil
                reviewText = ""
                launchedAt = Date()
                isStarting = false
                startStageText = ""
                fhInfoText = "按住滑轨任意位置左右拖动即可实时\(mode == .pressure ? "变压" : "变流")"
                model.recordEvent("brew.freehand_started", mode.rawValue)
            } catch {
                isStarting = false
                startStageText = ""
                clearFailedStartSessionFlagsIfIdle()
                if case ModbusProtocolError.cancelled = error {
                    // 用户主动停止触发的取消：静默复位，不插红字、不弹误导 Toast
                } else {
                    startError = error.localizedDescription
                    model.showToast("自由手滑启动未完成：\(error.localizedDescription)")
                }
            }
        }
    }

    /// 待机免点曲线直接开萃手滑：由滑轨松手、预设或微调触发，复用自动去皮归零与手滑会话状态复位，不覆盖卡上的到量停萃开关
    private func startFreeHandDirect(mode: StagePriority, target: Double) {
        if !machine.supportsFreehandSlider { notifyLITALiveUnsupported(); return }
        guard !isStarting, !fhActionBusy, !takeoverInFlight, !machine.isFreeModeTransitioning else { return }
        let clamped = FreehandLiveLogic.clampTarget(mode: mode, value: target, maxPressureBar: model.settings.maxAutoPressure)
        if clamped < 0.15 {
            fhDragValue = nil
            model.showToast("目标仍在 0 位，请向右滑滑轨升压后再松手")
            return
        }
        if let blocker = FreehandLiveLogic.startBlockerReason(
            isConnected: machine.isConnected || machine.isMockMode, isMockMode: machine.isMockMode,
            isReady: machine.isReady || machine.isMockMode, status: machine.runStatus,
            effectiveErrorCode: machine.effectiveErrorCode,
            brewBoilerEnabled: machine.config.brewBoilerEnabled || machine.isMockMode,
            pressureBar: machine.telemetry.pressureBar,
            autoStopEnabled: model.freeAutoStopEnabled, hasFreshScale: hasFreshScaleSignal
        ) {
            fhDragValue = nil
            model.showToast(blocker)
            return
        }
        if finished { resetForNextCup() }
        startAbortedNoBrew = false
        startError = nil
        bodyIdleTicks = 0
        userStopRequested = false
        stopUnconfirmed = false
        freeSessionLocked = true
        sessionWasFreeHand = true
        fhSwitchMode = mode
        // 同步到量自动停参数副本，但不改用户在手滑卡上的开关选择
        fhAutoStop = model.freeAutoStopEnabled
        fhTargetWeight = model.freeAutoStopWeightG
        isStarting = true
        startAbortedNoBrew = false
        startError = nil
        // 保持 startStageText 为空，避免下方 readoutsRow 多出文字行把卡片往下顶
        startStageText = ""
        Task { @MainActor in
            do {
                await model.prepareScaleZeroBeforeBrew()
                model.prepareFreshLiveCurveForNextBrew()
                try await machine.switchOrTakeOverToFreeSession(mode: mode, target: clamped, userMaxPressureBar: model.settings.maxAutoPressure)
                sawRunning = true
                finished = false
                completedShot = nil
                reviewText = ""
                launchedAt = Date()
                if let latest = fhDragValue, latest >= 0.15 {
                    machine.setFreeTargetLive(mode: mode, target: latest, userMaxPressureBar: model.settings.maxAutoPressure, immediate: true)
                }
                fhDragValue = nil
                isStarting = false
                startStageText = ""
                fhInfoText = "手滑萃取中：左右滑滑轨实时\(mode == .pressure ? "变压" : "变流")，松手保持当前目标"
                model.recordEvent("brew.freehand_started", mode.rawValue)
            } catch {
                isStarting = false
                startStageText = ""
                fhDragValue = nil
                launchedAt = nil
                clearFailedStartSessionFlagsIfIdle()
                if case ModbusProtocolError.cancelled = error {
                    // 用户主动停止：静默退出，不设 startError、不弹取消 Toast，避免插红字和提示闪
                } else {
                    startError = error.localizedDescription
                    model.showToast("自由手滑启动未完成：\(error.localizedDescription)")
                }
            }
        }
    }

    private func saveHandTrajectoryAsProfile(_ shot: ShotRecord) {
        guard savedHandProfileName == nil else { return }
        let mode: StagePriority = shot.profileName.contains("变流") ? .flow : .pressure
        let rawPts = shot.samples.map { FreeCurvePoint(tMs: Int(($0.time * 1000).rounded()), pressure: $0.pressure, flow: $0.flow, volumeMl: $0.volume, weightG: $0.weight) }
        let f = DateFormatter()
        f.dateFormat = "MMdd-HHmm"
        let name = "手滑曲线 " + f.string(from: shot.startedAt)
        let targetMl = min(250.0, max(20.0, shot.profileSnapshot.finishKind == .volume ? shot.profileSnapshot.finishValue : (shot.samples.last?.volume ?? 80)))
        guard let p = FreeCurveLosslessBuilder.build(recording: FreeCurveRecording(mode: mode, points: rawPts), brewTempC: Int(shot.profileSnapshot.brewTempC), name: name, finishKind: .volume, finishValue: targetMl) else {
            model.showToast("本杯有效采样不足（需至少约 1.5s），暂未生成曲线")
            return
        }
        model.saveUserProfile(p, select: true)
        savedHandProfileName = p.name
        model.showToast("已保存「\(p.name)」为无损原生连续曲线（128 点表，机身平滑复刻，最长保留前 63s）")
    }

    // MARK: - Safety gate & brew control (preserved verbatim semantics)

    private var safetyChecks: [SafetyCheck] {
        let snap = model.currentScaleSnapshot()
        let hasFreshScale = snap.hasFresh
        let weightNow = snap.weight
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
                hasFreshScale: hasFreshScale,
                scaleAgeS: snap.age,
                scaleWeightG: weightNow,
                profileUploaded: true,
                readbackVerified: true
            ),
            profile: profile,
            autonomy: .l2SemiAuto,
            requireReadback: false,
            maxPressureCap: model.settings.maxAutoPressure,
            brewTempToleranceC: model.settings.brewTempTolerance
        )
    }

    private var blockingIssues: [SafetyCheck] {
        BrewSafetyPolicy.blockingIssues(from: safetyChecks, autoSetTemp: autoSetTemp,
                                        boilerEnabled: machine.config.brewBoilerEnabled || machine.isMockMode,
                                        machineTargetTempC: machine.config.brewTempTarget,
                                        profileTempC: profile.brewTempC,
                                        actualTempC: machine.telemetry.brewTempC,
                                        toleranceC: model.settings.brewTempTolerance,
                                        machineExecutesNativeStop: machine.machineModel.isLita)
    }

    private var canStartNow: Bool {
        hasMachine && !isStarting && !isLiveRunning && blockingIssues.isEmpty && machine.capabilities.profileBlocker(profile) == nil
    }

    private var startBlockerReason: String {
        if !hasMachine { return "请先连接咖啡机（或开启演示模式预览）" }
        if let blocker = machine.capabilities.profileBlocker(profile) { return blocker }
        if let first = blockingIssues.first { return "\(first.title)：\(first.detail)" }
        if isStarting { return startStageText.isEmpty ? "正在准备萃取（升温/下发曲线）…" : startStageText }
        return "当前状态不可启动萃取"
    }

    @State private var startBrewTask: Task<Void, Never>? = nil

    private func resetForNextCup() {
        startAbortedNoBrew = false
        startBrewTask?.cancel()
        startBrewTask = nil
        finished = false
        userStopRequested = false
        stopUnconfirmed = false
        freeSessionLocked = false
        sessionWasFreeHand = false
        bodyIdleTicks = 0
        sawRunning = false
        completedShot = nil
        reviewText = ""
        startError = nil
        savedHandProfileName = nil
        fhDragValue = nil
        startedAt = Date()
    }

    /// 本次会话是否有真实物理出水/建压证据（峰值压力 ≥0.5bar 或泵水量增量 ≥3mL 或秤重增量 ≥3g），用于拦截 0 出水假完成。
    private var hasPhysicalBrewEvidence: Bool {
        let peakP = samples.map { $0.pressure }.max() ?? 0
        let dVol = (samples.last?.volume ?? 0) - (samples.first?.volume ?? 0)
        let dWeight = (samples.last?.weight ?? 0) - (samples.first?.weight ?? 0)
        return peakP >= 0.5 || dVol >= 3.0 || dWeight >= 3.0
    }

    private func stopBrewNow() {
        guard !stopping else { return }
        startBrewTask?.cancel()
        startBrewTask = nil
        stopping = true
        userStopRequested = true
        stopUnconfirmed = false
        dimensionSwitchInFlight = false
        freeSessionLocked = false
        bodyIdleTicks = 0
        fhDragValue = nil
        let dur = max(0.5, displayElapsed(now: Date()))
        Task { @MainActor in
            do {
                try await machine.stopBrewing()
                model.finalizeLiveTrackerSessionNow()
                stopping = false
                stopUnconfirmed = false
                freeSessionLocked = false
                sessionWasFreeHand = false
                pendingSwitchTargetMode = nil
                pendingSwitchTarget = 0
                sawRunning = false
                launchedAt = nil
                lastFinishedDuration = max(dur, samples.last?.time ?? 0)
                if !hasPhysicalBrewEvidence {
                    // 全程未建压未出水（如未确认启动/空跑）：即便手动点停止也标「启动未出水」，绝不显示「已完成 n/n 段」
                    startAbortedNoBrew = true
                    machine.noteSilentNoBrew("手动结束时检测全程未建压未出水（hasPhysicalBrewEvidence=false）")
                    finished = false
                    userStopRequested = false
                    return
                }
                finished = true
                let anchorDate = model.liveTrackerStartDate ?? startedAt
                let s = completedShot ?? model.shots.first(where: { $0.endedAt.timeIntervalSince(anchorDate) >= -1 })
                completedShot = s
                if let s {
                    reviewText = s.aiReview
                    if reviewText.isEmpty {
                        let shot = s
                        Task { @MainActor in
                            if let t = await model.requestAutoReviewIfNeeded(for: shot), !t.isEmpty, reviewText.isEmpty {
                                reviewText = t
                            }
                        }
                    }
                }
            } catch {
                // 停止未确认：保持非运行态并给出明确的「再点停止」红色入口，绝不复活运行态也不往 readoutsRow 插红字顶卡片
                stopping = false
                stopUnconfirmed = true
                model.showToast("停泵指令未确认完成：\(error.localizedDescription)。请立即再点一次停止，或按咖啡机机身停止键！")
            }
        }
    }

    private func startBrew() {
        if BrewSafetyPolicy.shouldRouteToPourOverSEQ(profile) {
            model.pourOverLaunchProfile = profile
            return
        }
        if freehandModePref && machine.supportsFreehandSlider {
            startFreeHandBrew()
            return
        }
        guard hasMachine, !isStarting else { return }
        if finished { resetForNextCup() }
        finished = false
        bodyIdleTicks = 0
        sawRunning = false
        userStopRequested = false
        stopUnconfirmed = false
        freeSessionLocked = false
        sessionWasFreeHand = false
        isStarting = true
        startAbortedNoBrew = false
        startError = nil
        startStageText = "准备预热检查…"
        startBrewTask = Task { @MainActor in
            do {
                try await machine.ensureBrewTemperatureReady(targetC: profile.brewTempC,
                                                             toleranceC: model.settings.brewTempTolerance,
                                                             allowSetTarget: autoSetTemp) { cur in
                    startStageText = String(format: "升温至 %d°C（当前 %.1f°C）", profile.brewTempC, cur)
                }
                if Task.isCancelled || userStopRequested {
                    isStarting = false
                    startStageText = ""
                    return
                }
                startStageText = "准备电子秤并下发曲线…"
                await model.prepareScaleZeroBeforeBrew()
                model.prepareFreshLiveCurveForNextBrew()
                if Task.isCancelled || userStopRequested {
                    isStarting = false
                    startStageText = ""
                    return
                }
                try await machine.startProfileBrew(profile)
                model.touchRecentProfile(profile.id)
                model.recordEvent("brew.started", profile.name)
                isStarting = false
                startStageText = ""
                launchedAt = Date()
            } catch {
                if Task.isCancelled || userStopRequested {
                    isStarting = false
                    startStageText = ""
                    return
                }
                isStarting = false
                startStageText = ""
                clearFailedStartSessionFlagsIfIdle()
                startAbortedNoBrew = true
                startError = "启动未完成：\(error.localizedDescription)。曲线未确认回执时机器不会自动开泵；若机器已出水请立即点「立即停止」。"
            }
        }
    }

    private func finishCup(elapsed: Double) {
        guard (!machine.isFreeModeTransitioning && !machine.litaFreeSessionLive) || stopping || userStopRequested else { return }
        // 假完成拦截：全程压力峰值 <0.5 bar、泵水量增量 <3mL、秤重增量 <3g 的会话从未出水（如握手未确认即回滚的空跑墙钟），
        // 不得显示「已完成 · 1/1 段」、不进入复盘；标题与阶段标签明确标记「启动未出水」。
        let peakP = samples.map { $0.pressure }.max() ?? 0
        let dVol = (samples.last?.volume ?? 0) - (samples.first?.volume ?? 0)
        let dWeight = (samples.last?.weight ?? 0) - (samples.first?.weight ?? 0)
        if !stopping && peakP < 0.5 && dVol < 3.0 && dWeight < 3.0 {
            startAbortedNoBrew = true
            machine.noteSilentNoBrew("会话结束拦截假完成：峰值压力=\(peakP)bar，水量增量dVol=\(dVol)mL，秤重增量dWeight=\(dWeight)g 均未达出水阈值")
            finished = false
            userStopRequested = false
            freeSessionLocked = false
            sessionWasFreeHand = false
            sawRunning = false
            launchedAt = nil
            return
        }
        freeSessionLocked = false
        sessionWasFreeHand = false
        sawRunning = false
        guard !finished else { return }
        // 大屏计时立即冻结在曲线右端；历史归档交给 tracker 的 5s 停机宽限（避免短暂停泵误判被拆成两杯）
        lastFinishedDuration = max(0.5, samples.last?.time ?? elapsed)
        finished = true
        let anchorDate = model.liveTrackerStartDate ?? startedAt
        let s = completedShot ?? model.shots.first(where: { $0.endedAt.timeIntervalSince(anchorDate) >= -1 })
        completedShot = s
        if let s {
            reviewText = s.aiReview
            if reviewText.isEmpty {
                let shot = s
                Task { @MainActor in
                    if let t = await model.requestAutoReviewIfNeeded(for: shot), !t.isEmpty, reviewText.isEmpty {
                        reviewText = t
                    }
                }
            }
        }
    }

    private func triggerReview(for shot: ShotRecord) async {
        guard !isReviewLoading else { return }
        isReviewLoading = true
        defer { isReviewLoading = false }
        if let text = await model.requestManualAIReview(for: shot) {
            reviewText = text
        }
    }

    private func bindToMachineButton() {
        model.runAsyncAction("绑定曲线到机身按键", successText: "已绑定「\(profile.name)」到机身冲煮按键") {
            try await machine.bindProfileToShortcut(profile)
        }
    }

    private var referenceShot: ShotRecord? {
        let currentID = completedShot?.id
        return model.shots.filter { $0.samples.count >= 5 && $0.id != currentID }.sorted { $0.startedAt > $1.startedAt }.first
    }
}

// MARK: - Sheet: Curve x/5 selector (HOYI ChartSeriesSelector)
struct CurveSeriesToggleSheet: View {
    @Binding var visibleSet: Set<CurveMetric>
    @Binding var focusMetric: CurveMetric
    var samples: [BrewSample]
    var profile: BrewProfile
    var flowUnitLabel: String = "mL/s"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationView {
            List {
                Section {
                    ForEach(CurveMetric.ordered) { m in
                        HStack(spacing: 12) {
                            Circle().fill(m.color(scheme)).frame(width: 11, height: 11)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.title).font(.subheadline.weight(.medium)).foregroundColor(Theme.studioInk(scheme))
                                Text("单位 " + (m == .flow ? flowUnitLabel : m.unit) + (focusMetric == m ? " · 当前左轴" : ""))
                                    .font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                            }
                            Spacer()
                            Text(liveValueText(m)).font(.caption.monospacedDigit()).foregroundColor(m.color(scheme))
                            Button {
                                focusMetric = m
                            } label: {
                                Image(systemName: focusMetric == m ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(focusMetric == m ? m.color(scheme) : Theme.studioMuted(scheme))
                            }
                            .buttonStyle(.plain)
                            Toggle("", isOn: Binding(
                                get: { visibleSet.contains(m) },
                                set: { on in
                                    var next = visibleSet
                                    if on { next.insert(m) } else {
                                        guard next.count > 1 else { return }
                                        next.remove(m)
                                    }
                                    visibleSet = next
                                }
                            ))
                            .labelsHidden()
                            .tint(Theme.readyGreen)
                        }
                        .contentShape(Rectangle())
                    }
                    Text("点击圆圈可把该项设为左侧主刻度轴；至少保留 1 条曲线。官方规则：虚线为目标曲线，实线为实测曲线。")
                        .font(.caption).foregroundColor(Theme.studioMuted(scheme))
                } header: {
                    Text("显示曲线（即时生效）")
                }
                Section {
                    HStack(spacing: 12) {
                        Circle().fill(CurveMetric.pumpFlow.color(scheme)).frame(width: 11, height: 11)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("泵水流（机器估算）").font(.subheadline.weight(.medium)).foregroundColor(Theme.studioInk(scheme))
                            Text("单位 mL/s · 与流量共用刻度轴 · 不与秤流速混淆").font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { visibleSet.contains(.pumpFlow) },
                            set: { on in
                                var next = visibleSet
                                if on { next.insert(.pumpFlow) } else {
                                    guard next.count > 1 else { return }
                                    next.remove(.pumpFlow)
                                }
                                visibleSet = next
                            }
                        ))
                        .labelsHidden()
                        .tint(Theme.readyGreen)
                    }
                    Toggle("1€ 自适应画线平滑（数字读数保持原始实测）", isOn: $model.settings.curveSmoothingEnabled)
                } header: {
                    Text("OpenHOYI 显示增强")
                }
                Section {
                    Button("恢复默认 5 条（含秤重曲线）") {
                        visibleSet = CurveMetric.defaultVisible
                        focusMetric = .pressure
                    }
                }
            }
            .navigationTitle("显示曲线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }

    private func liveValueText(_ m: CurveMetric) -> String {
        guard let s = samples.last else { return "--" }
        switch m {
        case .pressure: return String(format: "%.1f bar", s.pressure)
        case .flow: return String(format: "%.1f mL/s", s.flow)
        case .pumpFlow: return String(format: "%.1f mL/s", max(0, s.pumpFlow ?? s.flow))
        case .water: return String(format: "%.0f mL", max(0, s.volume - (samples.first?.volume ?? 0)))
        case .temperature: return String(format: "%.1f °C", s.temp)
        case .yield: return String(format: "%.1f g", s.weight)
        }
    }
}

// MARK: - Sheet: Chart Tools
struct ExtractionToolsMenuSheet: View {
    @Binding var fixedAxes: Bool
    @Binding var showTargets: Bool
    @Binding var showStageLabels: Bool
    @Binding var initialTime: Double
    @Binding var showReferenceOverlay: Bool
    var hasReference: Bool
    @Binding var autoSetTemp: Bool
    var onOpenManual: () -> Void
    var onBindPhysicalButton: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject private var machine: MachineManager
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationView {
            List {
                Section("坐标轴与曲线显示") {
                    Toggle("固定坐标轴（压力 0-15 / 温度 80-100）", isOn: $fixedAxes)
                    Toggle("显示目标曲线（官方虚线）", isOn: $showTargets)
                    Toggle("显示阶段标签（#流量 mL/s · 水量）", isOn: $showStageLabels)
                    Picker("初始时间轴（秒）", selection: $initialTime) {
                        Text("30s").tag(30.0)
                        Text("40s").tag(40.0)
                        Text("60s").tag(60.0)
                        Text("90s").tag(90.0)
                        Text("120s").tag(120.0)
                    }
                    if hasReference {
                        Toggle("叠加历史上一杯参考曲线（细虚线）", isOn: $showReferenceOverlay)
                    }
                }
                Section("萃取设置") {
                    Picker("供水模式", selection: Binding(
                        get: { model.settings.waterSupplyMode },
                        set: { v in model.setWaterSupplyMode(v) }
                    )) {
                        Text("水箱模式").tag("tank")
                        Text("上水模式").tag("supply")
                    }
                    if model.settings.isSupplyMode {
                        Text("上水模式运行中：缺水报警已关闭，萃取不会因水箱缺水误报停泵。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Toggle("开泵前自动设定目标水温", isOn: $autoSetTemp)
                    Button {
                        dismiss()
                        onOpenManual()
                    } label: {
                        Label("手动定压 / 自由变压 / 磨豆机控制", systemImage: "slider.horizontal.below.square.filled.and.square")
                    }
                    Button {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            model.isMaintenancePresented = true
                        }
                    } label: {
                        Label("清洁程序与反冲洗保养", systemImage: "sparkles")
                    }
                    Button {
                        dismiss()
                        onBindPhysicalButton()
                    } label: {
                        Label("绑定当前曲线到机身物理按键", systemImage: "button.programmable")
                    }
                    Text(machine.machineModel.isLita
                         ? "当前 \(machine.machineModel.displayName)：固定经典曲线格式。\(machine.capabilities.supportsFlowControl ? "支持变压与变流曲线绑定。" : "单泵仅支持压力曲线绑定。")"
                         : "官方 DATA-S 支持把任意曲线绑定到机身冲煮头按键，绑好后在机器上按一下即可直接运行。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("图表与萃取工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

// MARK: - Sheet: Dose & shot tuning (调豆 xxg)
struct DoseTuneSheet: View {
    var baseProfile: BrewProfile
    @Binding var overrideProfile: BrewProfile?
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var doseG: Double = 18
    @State private var waterMl: Double = 60
    @State private var tempC: Double = 92

    var body: some View {
        NavigationView {
            Form {
                Section("粉量（克）") {
                    HStack {
                        Text("当前粉量").foregroundColor(.secondary)
                        Spacer()
                        Text(String(format: "%.1f g", doseG)).font(.title3.bold().monospacedDigit())
                    }
                    Slider(value: $doseG, in: 12...24, step: 0.5)
                    Text("改粉量后会同步更新「今日豆单」默认粉量，并在下方按比例推荐泵水量。")
                        .font(.caption).foregroundColor(.secondary)
                }
                Section("本次萃取目标与水温") {
                    Stepper(value: $waterMl, in: 20...200, step: 2) {
                        HStack { Text("目标泵水量"); Spacer(); Text("\(Int(waterMl)) mL").monospacedDigit() }
                    }
                    Stepper(value: $tempC, in: 85...100, step: 1) {
                        HStack { Text("目标水温"); Spacer(); Text("\(Int(tempC)) °C").monospacedDigit() }
                    }
                    HStack(spacing: 10) {
                        ForEach([1.8, 2.0, 2.2, 2.5], id: \.self) { r in
                            Button("1:\(String(format: "%.1f", r))") {
                                // Out = r*dose; water in approx out + 1.8*dose absorbed
                                waterMl = (doseG * r + doseG * 1.8).rounded()
                            }
                            .font(.caption.weight(.medium))
                            .buttonStyle(.bordered)
                        }
                    }
                    Text("按粉层吸水约 1.8 mL/g 估算透粉所需泵水量，DATA-S 按实际泵水量自动停泵。")
                        .font(.caption).foregroundColor(.secondary)
                }
                Section {
                    Button("应用到本次萃取（不改曲线库）") {
                        model.settings.preparedDoseG = doseG
                        var p = baseProfile
                        p.finishKind = .volume
                        p.finishValue = waterMl
                        p.brewTempC = Int(tempC.rounded())
                        p.name = baseProfile.name
                        overrideProfile = p
                        dismiss()
                    }
                    if overrideProfile != nil {
                        Button("恢复曲线原始参数", role: .destructive) {
                            overrideProfile = nil
                            dismiss()
                        }
                    }
                    Button("另存为我的新曲线到曲线库") {
                        model.settings.preparedDoseG = doseG
                        var p = baseProfile
                        p.id = UUID()
                        p.finishKind = .volume
                        p.finishValue = waterMl
                        p.brewTempC = Int(tempC.rounded())
                        p.name = "\(baseProfile.name) \(Int(doseG))g"
                        model.saveUserProfile(p, select: true)
                        overrideProfile = nil
                        dismiss()
                    }
                } footer: {
                    Text("提示：「应用到本次」只在本次工作台临时生效；「另存为新曲线」会永久加入曲线库并选中。")
                }
            }
            .navigationTitle("调豆与出杯调整")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .onAppear {
            doseG = model.settings.preparedDoseG
            waterMl = (overrideProfile ?? baseProfile).finishKind == .volume ? (overrideProfile ?? baseProfile).finishValue : max(25, baseProfile.finishValue * 1.5)
            tempC = Double((overrideProfile ?? baseProfile).brewTempC)
        }
    }
}

// MARK: - Sheet: Rebind A/B/C/D slot
struct PresetSlotEditSheet: View {
    let slot: Int
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                Section("选择绑定到预设 \(model.slotLabel(slot)) 的曲线") {
                    ForEach(SinglePumpVisibilityPolicy.visibleProfiles(model.allProfiles, supportsFlowControl: machine.capabilities.supportsFlowControl)) { p in
                        Button {
                            model.bindSlot(slot, profile: p)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(p.name).font(.subheadline.weight(.medium))
                                    Text("\(p.roastTag) · \(Int(p.brewTempC))°C · \(p.stages.count) 段").font(.caption2).foregroundColor(.secondary)
                                }
                                Spacer()
                                if model.profileForSlot(slot)?.id == p.id {
                                    Image(systemName: "checkmark").foregroundColor(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("更换预设槽 \(model.slotLabel(slot))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

private struct FlowTagRow: View {
    let tags: [String]
    let selected: Set<String>
    let onToggle: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tags.prefix(8), id: \.self) { tag in
                    let on = selected.contains(tag)
                    Button { onToggle(tag) } label: {
                        Text(tag)
                            .font(.caption2)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(on ? Theme.studioPrimary(scheme) : Theme.studioCard(scheme))
                            .foregroundColor(on ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: on ? 0 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct ManualControlSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var tab = 0
    @State private var manualSeconds: Double = 4
    @State private var manualBar: Double = 9.0
    @State private var freeMode: StagePriority = .pressure
    @State private var freeTarget: Double = 0.0
    @State private var grindSize: Int = 240
    @State private var grindRPM: Int = 500
    @State private var confirmText: String? = nil
    @State private var isStartingManual = false
    @State private var freeRecording = false
    @State private var freeRecordStart: Date? = nil
    @State private var freeRecordedSamples: [FreehandSample] = []
    @State private var lastRecordedProfile: BrewProfile? = nil
    private let recordTimer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    private var ink: Color { Theme.studioInk(scheme) }
    private var muted: Color { Theme.studioMuted(scheme) }

    private func primaryButton(title: String, icon: String? = nil, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.headline)
            .foregroundColor(Theme.studioOnPrimary(scheme))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Theme.studioPrimary(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1.0 : 0.45)
    }

    private func secondaryButton(title: String, icon: String? = nil, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.subheadline.weight(.medium))
            .foregroundColor(ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(Theme.actionIdleBg(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1.0 : 0.45)
    }

    private var pressurePanel: some View {
        VStack(spacing: 14) {
            VStack(spacing: 16) {
                Text("手动定压萃取").font(.headline).foregroundColor(ink)
                VStack(alignment: .leading, spacing: 6) {
                    Text("时长：\(Int(manualSeconds)) 秒（机身支持 1–60s）").font(.subheadline.bold()).foregroundColor(ink)
                    Slider(value: $manualSeconds, in: 1...60, step: 1).tint(Theme.studioPrimary(scheme))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("压力：\(String(format: "%.1f", manualBar)) bar").font(.subheadline.bold()).foregroundColor(ink)
                    Slider(value: $manualBar, in: 0.5...12.0, step: 0.2).tint(Theme.studioPrimary(scheme))
                }
                primaryButton(title: "开始定压萃取", icon: "play.fill") {
                    if !machine.isConnected {
                        model.showToast("请先连接咖啡机（首页左下「咖啡机」卡片点连接）")
                        return
                    }
                    confirmText = "将在咖啡机上以 \(String(format: "%.1f", manualBar)) bar 运行 \(Int(manualSeconds)) 秒"
                }
            }
            .padding(16)
            .studioCardStyle(scheme: scheme, radius: 14)

            VStack(alignment: .leading, spacing: 10) {
                Text("机身 M 键手动预设").font(.subheadline.bold()).foregroundColor(ink)
                Text("当前机身参数：\(String(format: "%.1f", machine.config.manualBrewTimeS))s / \(String(format: "%.1f", machine.config.manualBrewPressureBar)) bar（寄存器 17/19）。仅保存后不启动，可在机身上用 M 键按此参数运行。")
                    .font(.caption).foregroundColor(muted)
                secondaryButton(title: "仅保存到机身（不启动）", icon: "tray.and.arrow.down", enabled: !model.isActionBusy) {
                    if !machine.isConnected {
                        model.showToast("请先连接咖啡机后再保存机身预设（首页左下「咖啡机」→ 连接）")
                        return
                    }
                    let sec = manualSeconds, bar = manualBar
                    model.runAsyncAction("保存手动预设", successText: "已写入机身手动定压参数（未启动）") {
                        try await machine.saveManualPreset(timeS: sec, pressureBar: bar)
                    }
                }
            }
            .padding(16)
            .studioCardStyle(scheme: scheme, radius: 14)
        }
    }

    private var freePanel: some View {
        VStack(spacing: 14) {
            VStack(spacing: 16) {
                Text(machine.capabilities.supportsFlowControl ? "自由变压 / 变流" : "自由变压").font(.headline).foregroundColor(ink)
                if machine.capabilities.supportsFlowControl {
                Picker("控制维度", selection: $freeMode) {
                    Text("压力优先 (bar)").tag(StagePriority.pressure)
                    Text("流量优先 (ml/s)").tag(StagePriority.flow)
                }
                .pickerStyle(.segmented)
                .disabled(machine.isFreeModeTransitioning)
                .onAppear {
                    if !machine.capabilities.supportsFlowControl && freeMode == .flow { freeMode = .pressure }
                }
                .onChange(of: freeMode) { m in
                    if !machine.supportsFreehandSlider {
                        freeMode = machine.freeSessionMode
                        model.showToast(LITAControlPolicy.freehandUnsupportedMessage)
                        return
                    }
                    if m == .flow && !machine.capabilities.supportsFlowControl {
                        freeMode = .pressure
                        model.showToast("\(machine.machineModel.displayName) 为单泵机型，仅支持变压")
                        return
                    }
                    freeTarget = machine.isFreeSessionInteractive ? (m == .pressure ? max(0.0, machine.telemetry.pressureBar) : max(0.0, model.currentDisplayFlowMlS())) : 0.0
                    guard machine.isFreeSessionInteractive else { return }
                    let blocker = FreehandLiveLogic.switchBlockerReason(
                        isConnected: machine.isConnected || machine.isMockMode, isMockMode: machine.isMockMode,
                        isReady: machine.isReady || machine.isMockMode, status: machine.runStatus,
                        effectiveErrorCode: machine.effectiveErrorCode, brewBoilerEnabled: machine.config.brewBoilerEnabled || machine.isMockMode,
                        isTransitioning: machine.isFreeModeTransitioning, autoStopEnabled: model.freeAutoStopEnabled,
                        hasFreshScale: model.currentScaleSnapshot().hasFresh
                    )
                    if let blocker {
                        model.showToast(blocker)
                        freeMode = machine.freeSessionMode
                        return
                    }
                    Task { @MainActor in
                        do {
                            try await machine.switchOrTakeOverToFreeSession(mode: m, target: freeTarget, userMaxPressureBar: model.settings.maxAutoPressure)
                        } catch {
                            if case ModbusProtocolError.cancelled = error {} else {
                                model.showToast("切换维度未完成：\(error.localizedDescription)")
                            }
                            freeMode = machine.freeSessionMode
                        }
                    }
                }
}

                VStack(alignment: .leading, spacing: 6) {
                    Text("目标值：\(String(format: "%.2f", freeTarget)) \(freeMode == .pressure ? "bar" : "ml/s")")
                        .font(.subheadline.bold()).foregroundColor(ink)
                    Slider(value: Binding(get: { freeTarget }, set: { v in
                        freeTarget = v
                        if !machine.supportsFreehandSlider { return }
                        let m: StagePriority = (freeMode == .flow && !machine.capabilities.supportsFlowControl) ? .pressure : freeMode
                        if machine.isFreeSessionInteractive {
                            machine.setFreeTargetLive(mode: m, target: v, userMaxPressureBar: model.settings.maxAutoPressure, immediate: false)
                        } else if machine.runStatus == .idle && !isStartingManual && v >= 0.3 {
                            startManualFreeLinear(target: v, mode: m)
                        }
                    }), in: freeLower...freeUpper, step: 0.1) { editing in
                        if !editing && machine.isFreeSessionInteractive {
                            machine.setFreeTargetLive(mode: freeMode, target: freeTarget, userMaxPressureBar: model.settings.maxAutoPressure, immediate: true)
                        }
                    }
                    .tint(Theme.studioPrimary(scheme))
                }
                HStack(spacing: 10) {
                    secondaryButton(title: "− 减少") { adjustFreeTarget(-1) }
                    secondaryButton(title: "+ 增加") { adjustFreeTarget(1) }
                }
                if machine.isFreeSessionInteractive {
                    let confirmedLive = machine.isFreeSessionConfirmedLive
                    Button {
                        Task { @MainActor in
                            do { try await machine.stopBrewing() } catch {
                                model.showToast("停止未完成：\(error.localizedDescription)，请按机身键停机")
                            }
                        }
                    } label: {
                        Text(confirmedLive ? "停止自由萃取" : "启动确认中…（点此取消）")
                            .font(.headline)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(confirmedLive ? Theme.stopRed : Theme.studioPrimary(scheme).opacity(0.75))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                    primaryButton(title: "启动自由模式", icon: "play.fill", enabled: !isStartingManual) {
                        if !machine.supportsFreehandSlider {
                            model.showToast(LITAControlPolicy.freehandUnsupportedMessage)
                            return
                        }
                        if !machine.isConnected {
                            model.showToast("请先连接咖啡机（首页左下「咖啡机」卡片点连接）")
                            return
                        }
                        let blk = FreehandLiveLogic.switchBlockerReason(
                            isConnected: machine.isConnected, isMockMode: machine.isMockMode,
                            isReady: machine.isReady, status: machine.runStatus,
                            effectiveErrorCode: machine.effectiveErrorCode, brewBoilerEnabled: machine.config.brewBoilerEnabled,
                            isTransitioning: machine.isFreeModeTransitioning, autoStopEnabled: false, hasFreshScale: true
                        )
                        if let blk { model.showToast(blk); return }
                        let m: StagePriority = machine.capabilities.supportsFlowControl ? freeMode : .pressure
                        let t = freeTarget
                        isStartingManual = true
                        Task { @MainActor in
                            defer { isStartingManual = false }
                            do {
                                try await machine.startFreeVariable(mode: m, target: t)
                                model.showToast("自由\(m == .pressure ? "变压" : "变流")模式已启动")
                            } catch {
                                model.showToast("自由模式启动失败：\(error.localizedDescription)")
                            }
                        }
                    }
                }
            }
            .padding(16)
            .studioCardStyle(scheme: scheme, radius: 14)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("手控轨迹录制为曲线").font(.subheadline.bold()).foregroundColor(ink)
                    Spacer()
                    if freeRecording {
                        Text(String(format: "录制中 %.1fs", recordElapsed)).font(.caption.weight(.semibold)).foregroundColor(.red)
                    }
                }
                Text("点击开始后每 0.25s 采集机器实时压力/流量/累计水量（最长 63s，机身原生曲线表满容量）。建议先启动自由模式，再边萃边调滑杆；停止时无损保存为 128 点原生连续曲线，下次开萃由机身平滑插值原速复刻。")
                    .font(.caption).foregroundColor(muted)
                if !freeRecording {
                    secondaryButton(title: "开始录制", icon: "record.circle") {
                        freeRecordedSamples = []
                        freeRecordStart = Date()
                        freeRecording = true
                    }
                } else {
                    HStack(spacing: 12) {
                        primaryButton(title: "停止并保存曲线", icon: "checkmark.circle.fill") {
                            stopRecording(save: true)
                        }
                        Button("丢弃") { freeRecording = false; freeRecordedSamples = [] }
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(Theme.actionIdleBg(scheme))
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .buttonStyle(.plain)
                    }
                }
                if let saved = lastRecordedProfile {
                    Divider().overlay(Theme.studioBorder(scheme))
                    Text("已保存：\(saved.name)（\(saved.usesRecordingCurve ? "无损原生连续曲线" : "\(saved.stages.count) 段")，目标 \(Int(saved.finishValue))ml）")
                        .font(.caption.weight(.medium)).foregroundColor(ink)
                    secondaryButton(title: "在萃取页打开并运行此曲线", icon: "arrow.right.circle", enabled: machine.isConnected && !model.isActionBusy) {
                        model.openExtraction(profile: saved)
                        dismiss()
                    }
                }
            }
            .padding(16)
            .studioCardStyle(scheme: scheme, radius: 14)
        }
        .onAppear {
            if !machine.capabilities.supportsFlowControl { freeMode = .pressure }
        }
        .onChange(of: machine.capabilities.supportsFlowControl) { ok in
            if !ok { freeMode = .pressure }
        }
    }

    private var freeLower: Double { 0.0 }
    private var freeUpper: Double { freeMode == .pressure ? min(12.0, max(2.0, model.settings.maxAutoPressure)) : 12.0 }

    private func startManualFreeLinear(target: Double, mode: StagePriority) {
        guard !isStartingManual, machine.runStatus == .idle else { return }
        isStartingManual = true
        Task { @MainActor in
            defer { isStartingManual = false }
            do {
                try await machine.startFreeVariable(mode: mode, target: target)
                // 直写最新滑杆位置（不受遥测轮询尚未刷新 runStatus 的影响），并同步实时目标通道
                try? await machine.updateFreeVariableTarget(mode: mode, target: freeTarget)
                machine.setFreeTargetLive(mode: mode, target: freeTarget, userMaxPressureBar: model.settings.maxAutoPressure, immediate: true)
            } catch {
                model.showToast("自由模式启动失败：\(error.localizedDescription)")
            }
        }
    }

    private func adjustFreeTarget(_ dir: Int) {
        let step: Double = 0.5
        freeTarget = min(freeUpper, max(freeLower, freeTarget + Double(dir) * step))
        if machine.isFreeSessionInteractive {
            machine.setFreeTargetLive(mode: freeMode, target: freeTarget, userMaxPressureBar: model.settings.maxAutoPressure, immediate: true)
        }
    }

    private var recordElapsed: Double {
        guard let s = freeRecordStart else { return 0 }
        return Date().timeIntervalSince(s)
    }

    private func handleRecordTick() {
        guard freeRecording, let start = freeRecordStart else { return }
        let t = Date().timeIntervalSince(start)
        let temp = machine.telemetry
        // 保存为可回放泵曲线时保留泵流量目标通道（杯口秤流速含粉饼吸水差，不适合作为泵目标曲线回放）
                freeRecordedSamples.append(FreehandSample(t: t, pressure: temp.pressureBar, flow: temp.flowMlS))
        if t >= 63 {
            stopRecording(save: true)
        }
    }

    private func stopRecording(save: Bool) {
        freeRecording = false
        let samples = freeRecordedSamples
        guard save else { return }
        let f = DateFormatter()
        f.dateFormat = "MMdd-HHmm"
        let name = "手控录制 " + f.string(from: Date())
        let tempC = Int(machine.config.brewTempTarget)
        // 用相邻点流量对时间梯形积分估算累计水量（填充原生表的体积/重量通道）
        var cumVol = 0.0
        var raw: [FreeCurvePoint] = []
        var prevT: Double = 0
        for (idx, s) in samples.enumerated() {
            if idx > 0 { cumVol += max(0, s.flow) * max(0, s.t - prevT) }
            prevT = s.t
            raw.append(FreeCurvePoint(tMs: Int((s.t * 1000).rounded()), pressure: s.pressure, flow: s.flow, volumeMl: cumVol, weightG: cumVol * 0.96))
        }
        guard let profile = FreeCurveLosslessBuilder.build(recording: FreeCurveRecording(mode: freeMode, points: raw), brewTempC: tempC, name: name) else {
            model.showToast("录制有效数据太少（需至少 1.5s 采样），未生成曲线")
            return
        }
        model.saveUserProfile(profile, select: true)
        lastRecordedProfile = profile
        model.showToast("已保存「\(profile.name)」为无损原生连续曲线（128 点表）")
    }

    private var grinderPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("研磨联动（磨豆机）").font(.headline).foregroundColor(ink)
            if machine.connectedGrinderName != nil || machine.isMockMode {
                Text("已连接磨豆机：\(machine.connectedGrinderName ?? "演示磨豆机")").font(.subheadline).foregroundColor(muted)
                VStack(alignment: .leading, spacing: 6) {
                    Text("研磨刻度：\(grindSize)（越小越细）").font(.subheadline.bold()).foregroundColor(ink)
                    Slider(value: Binding(get: { Double(grindSize) }, set: { grindSize = Int($0) }), in: 0...600, step: 5).tint(Theme.studioPrimary(scheme))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("转速：\(grindRPM) RPM").font(.subheadline.bold()).foregroundColor(ink)
                    Slider(value: Binding(get: { Double(grindRPM) }, set: { grindRPM = Int($0) }), in: 200...1000, step: 50).tint(Theme.studioPrimary(scheme))
                }
                primaryButton(title: "研磨单份剂量", icon: "gearshape.2.fill", enabled: machine.isMockMode || machine.grinderStanding != nil) {
                    model.runAsyncAction("研磨启动") { try await machine.runSingleDoseGrinder(size: grindSize, rpm: grindRPM) }
                }
                Text("真机要求磨豆机处于待机状态且桥接已连接。连接方法在「设置 → 咖啡机与安全保护」。")
                    .font(.caption2).foregroundColor(muted)
            } else {
                Text("尚未连接磨豆机").font(.subheadline).foregroundColor(muted)
                secondaryButton(title: "开启机身磨豆机桥接", icon: "antenna.radiowaves.left.and.right") {
                    model.runAsyncAction("开启磨豆机桥接") { try await machine.setGrinderBridgeEnabled(true) }
                }
            }
        }
        .padding(16)
        .studioCardStyle(scheme: scheme, radius: 14)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Picker("模式", selection: $tab) {
                    Text("定压萃取").tag(0)
                    Text(machine.capabilities.supportsFlowControl ? "自由变压/流" : "自由变压").tag(1)
                    Text("磨豆机").tag(2)
                }
                .pickerStyle(.segmented)

                ScrollView {
                    VStack(spacing: 14) {
                        if tab == 0 { pressurePanel }
                        else if tab == 1 { freePanel }
                        else { grinderPanel }
                    }
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(16)
            .background(Theme.studioPage(scheme).ignoresSafeArea())
            .onAppear {
                let ct = machine.config.manualBrewTimeS
                manualSeconds = (1...60).contains(ct) ? ct : 4.0
                let cp = machine.config.manualBrewPressureBar
                manualBar = (0.5...12).contains(cp) ? cp : 9.0
                if machine.isFreeSessionInteractive {
                    freeMode = (!machine.capabilities.supportsFlowControl && machine.freeSessionMode == .flow) ? .pressure : machine.freeSessionMode
                    freeTarget = freeMode == .pressure ? machine.freeTargetPressure : machine.freeTargetFlow
                } else {
                    freeMode = .pressure
                    freeTarget = 0.0
                }
            }
            .navigationTitle("手动与设备控制")
            .navigationBarTitleDisplayMode(.inline)
            .onReceive(recordTimer) { _ in handleRecordTick() }
            .onDisappear { freeRecording = false }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .alert("确认启动手动萃取", isPresented: Binding(get: { confirmText != nil }, set: { if !$0 { confirmText = nil } })) {
                Button("取消", role: .cancel) { confirmText = nil }
                Button("开始") {
                    confirmText = nil
                    guard !isStartingManual else { return }
                    isStartingManual = true
                    let sec = manualSeconds, bar = manualBar
                    Task { @MainActor in
                        do {
                            try await machine.startManualBrew(timeS: sec, pressureBar: bar)
                            isStartingManual = false
                            model.showToast("手动定压已启动（\(String(format: "%.1f", bar)) bar / \(Int(sec))s）")
                            dismiss()
                            model.isExtractionVisible = true
                        } catch {
                            isStartingManual = false
                            model.showToast("手动定压启动失败：\(error.localizedDescription)")
                        }
                    }
                }
            } message: { Text(confirmText ?? "") }
        }
    }
}

private struct PressureRampEditorSheet: View {
    @ObservedObject var machine: MachineManager
    @ObservedObject var model: AppModel
    let maxPressureBar: Double
    var onSaveAndStart: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var startBar: Double = 1.0
    @State private var targetBar: Double = 9.0
    @State private var durationSec: Double = 5.0

    private var ceilingBar: Double { min(12.0, max(4.0, maxPressureBar)) }
    private var previewConfig: PressureRampConfig {
        PressureRampConfig(startBar: startBar, targetBar: targetBar, durationSec: durationSec).normalized(maxPressureBar: ceilingBar)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(previewConfig.directionLabel)：\(String(format: "%.1f", previewConfig.startBar)) → \(String(format: "%.1f", previewConfig.targetBar)) bar")
                            .font(.title3.bold())
                        Text("在 \(previewConfig.durationText) 秒内线性\(previewConfig.directionLabel)，完成后保持目标压力直到手动停萃")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                Section(header: Text("起始压力（bar）")) {
                    HStack {
                        Button { startBar = max(0, startBar - 0.5) } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.borderless)
                        Slider(value: $startBar, in: 0...ceilingBar, step: 0.1)
                        Button { startBar = min(ceilingBar, startBar + 0.5) } label: { Image(systemName: "plus.circle.fill") }
                            .buttonStyle(.borderless)
                        Text(String(format: "%.1f", startBar))
                            .font(.body.monospacedDigit().bold())
                            .frame(width: 40, alignment: .trailing)
                    }
                    Button {
                        let live = machine.telemetry.pressureBar
                        startBar = (min(ceilingBar, max(0, live)) * 10).rounded() / 10
                    } label: {
                        Text("以当前实测压力为起点（\(String(format: "%.1f", machine.telemetry.pressureBar)) bar）")
                            .font(.subheadline)
                    }
                }

                Section(header: Text("目标压力（bar）")) {
                    HStack {
                        Button { targetBar = max(0, targetBar - 0.5) } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.borderless)
                        Slider(value: $targetBar, in: 0...ceilingBar, step: 0.1)
                        Button { targetBar = min(ceilingBar, targetBar + 0.5) } label: { Image(systemName: "plus.circle.fill") }
                            .buttonStyle(.borderless)
                        Text(String(format: "%.1f", targetBar))
                            .font(.body.monospacedDigit().bold())
                            .frame(width: 40, alignment: .trailing)
                    }
                    HStack(spacing: 8) {
                        ForEach([3.0, 6.0, 9.0], id: \.self) { p in
                            Button {
                                targetBar = min(ceilingBar, p)
                            } label: {
                                Text("\(Int(p)) bar")
                                    .font(.caption.bold())
                                    .frame(maxWidth: .infinity).frame(height: 28)
                                    .background(Color.secondary.opacity(0.15))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section(header: Text("渐变时长（秒）")) {
                    HStack {
                        Button { durationSec = max(1, durationSec - 1) } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.borderless)
                        Slider(value: $durationSec, in: 1...PressureRampConfig.maxDurationSec, step: 0.5)
                        Button { durationSec = min(PressureRampConfig.maxDurationSec, durationSec + 1) } label: { Image(systemName: "plus.circle.fill") }
                            .buttonStyle(.borderless)
                        Text("\(previewConfig.durationText)s")
                            .font(.body.monospacedDigit().bold())
                            .frame(width: 44, alignment: .trailing)
                    }
                    HStack(spacing: 8) {
                        ForEach([5.0, 10.0, 15.0, 20.0], id: \.self) { s in
                            Button {
                                durationSec = s
                            } label: {
                                Text("\(Int(s)) 秒")
                                    .font(.caption.bold())
                                    .frame(maxWidth: .infinity).frame(height: 28)
                                    .background(Color.secondary.opacity(0.15))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section(header: Text("一键预设")) {
                    presetRow(title: "低压起步 1 → 9 bar（5 秒升压）", cfg: .preset5s)
                    presetRow(title: "更平缓 1 → 9 bar（10 秒升压）", cfg: .preset10s)
                    presetRow(title: "后段缓降 9 → 4 bar（8 秒降压）", cfg: .presetDown8s)
                    presetRow(title: "预浸渐升 0 → 6 bar（10 秒升压）", cfg: .presetPreinfusion10s)
                }

                Section {
                    Button {
                        saveParams()
                        dismiss()
                    } label: {
                        Text("仅保存参数")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    Button {
                        saveParams()
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            onSaveAndStart()
                        }
                    } label: {
                        Text("保存并立即执行斜坡")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }

                Section(header: Text("不冲突与使用说明")) {
                    Text("1. 开关默认关闭；关闭状态下曲线配方、手动定压和普通手滑完全按原逻辑运行。\n2. 开关打开后：若正在压力手滑会立即按设定渐变；若未在压力手滑，点手滑卡上的「斜坡开萃」按钮执行。\n3. 斜坡过程中手推滑杆、按 ±0.5 或点 3/6/9 bar 快捷档，斜坡立即让位给手动，不停泵。\n4. 渐变结束后保持目标压力；关闭斜坡开关或点「停斜坡」即可保持当前压力交还手滑。\n5. LITA 自由模式机身 60 秒会自动结束，因此斜坡时长上限设为 50 秒。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("压力斜坡设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        saveParams()
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            let c = machine.pressureRampConfigSnapshot(maxPressureBar: maxPressureBar)
            startBar = c.startBar
            targetBar = c.targetBar
            durationSec = c.durationSec
        }
    }

    @ViewBuilder
    private func presetRow(title: String, cfg: PressureRampConfig) -> some View {
        Button {
            startBar = min(ceilingBar, cfg.startBar)
            targetBar = min(ceilingBar, cfg.targetBar)
            durationSec = cfg.durationSec
        } label: {
            HStack {
                Text(title).foregroundColor(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func saveParams() {
        machine.updatePressureRampParams(startBar: startBar, targetBar: targetBar, durationSec: durationSec, maxPressureBar: maxPressureBar)
    }
}
