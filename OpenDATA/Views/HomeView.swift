// Studio (xBloom-style) Home screen ported 1:1 from OpenHOYI HomeFragment.kt (portrait branch),
// MachineHomeView.kt, HomePresetGrid.kt, HomeDirectPresetSlots.kt (GPL-2.0-only), bound to DATA-S.
import SwiftUI
import OpenDATACore

struct HomeView: View {
    var onSelectTab: (OHDest) -> Void

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var hSizeClass

    @State private var showTodayBeanMenu = false
    @State private var slotManageTarget: Int? = nil
    @State private var freeVarMode: StagePriority = .pressure
    @AppStorage("opendata.home.viewMode") private var homeViewMode = "machine"
    @State private var brewPendingTarget: Int? = nil
    @State private var brewStepAnchor: Int? = nil
    @State private var brewStepRunning: Bool = false
    @State private var steamPendingTarget: Int? = nil
    @State private var steamStepAnchor: Int? = nil
    @State private var steamStepRunning: Bool = false

    private var hasMachine: Bool { machine.isConnected || machine.isMockMode }

    private var lastCurveProfile: BrewProfile? {
        model.shots.first?.profileSnapshot
    }

    private var homeModeSwitchBar: some View {
        let isPad = hSizeClass == .regular
        return HStack(spacing: 8) {
            HStack(spacing: 3) {
                Button {
                    homeViewMode = "machine"
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "gauge.medium").font(.system(size: isPad ? 15 : 14, weight: .semibold))
                        Text("机器仪表盘").font(.system(size: isPad ? 15 : 13.5, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundColor(homeViewMode == "machine" ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                    .padding(.horizontal, isPad ? 14 : 12).padding(.vertical, isPad ? 6 : 6)
                    .background(homeViewMode == "machine" ? Theme.studioPrimary(scheme) : Color.clear)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                Button {
                    homeViewMode = "curves"
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform.path.ecg").font(.system(size: isPad ? 15 : 14, weight: .semibold))
                        Text("实时曲线图").font(.system(size: isPad ? 15 : 13.5, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundColor(homeViewMode == "curves" ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                    .padding(.horizontal, isPad ? 14 : 12).padding(.vertical, isPad ? 6 : 6)
                    .background(homeViewMode == "curves" ? Theme.studioPrimary(scheme) : Color.clear)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("homeCurveModeBtn")
            }
            .fixedSize()
            .padding(2)
            .background(Theme.studioCard(scheme))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, isPad ? 28 : 14).padding(.top, isPad ? 10 : 6).padding(.bottom, isPad ? 4 : 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            if homeViewMode == "curves" {
                ExtractionRunningView(embeddedInHome: true, onExitEmbedded: { homeViewMode = "machine" })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                homeModeSwitchBar
                GeometryReader { geo in
                    let isLand = geo.size.width > geo.size.height
                    let isWideLand = isLand && geo.size.height > 520
                    let vTop: CGFloat = isWideLand ? 4 : (isLand ? 2 : 4)
                    let vBot: CGFloat = isWideLand ? 24 : (isLand ? 8 : 16)
                    let sidePad: CGFloat = isLand ? (isWideLand ? 28 : 12) : 22
                    ScrollView {
                        contentBody(size: geo.size, rightSafeInset: geo.safeAreaInsets.trailing)
                            .frame(minHeight: max(0, geo.size.height - vTop - vBot), alignment: isWideLand ? .center : .top)
                            .padding(EdgeInsets(top: vTop, leading: sidePad, bottom: vBot, trailing: sidePad))
                    }
                    .scrollIndicators(isLand ? .hidden : .visible)
                }
                .background(Theme.studioPage(scheme))
            }

            // HomeFragment emergencyStop: 仅在机器首页显示；进入内嵌曲线工作台后由工作台自身固定位置的「立即停止」按钮接管，
            // 避免自由手滑推压跨过 1 bar 时底部 72pt 红条反复插拔把内嵌工作台与超宽滑轨顶移位。
            if machine.isBrewingLikeState && homeViewMode != "curves" {
                Button {
                    Task { @MainActor in do { try await machine.stopBrewing() } catch { model.notifyStopFailure("停止未确认：\(error.localizedDescription)，请再点一次或按机身停止键！") } }
                } label: {
                    Text("立即停止萃取")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 56)
                        .background(Theme.stopRed)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(EdgeInsets(top: 4, leading: 24, bottom: 12, trailing: 24))
                .background(Theme.studioPage(scheme))
            }
        }
        .background(Theme.studioPage(scheme))
        .sheet(isPresented: $showTodayBeanMenu) { TodayBeanMenuSheet(onOpenBeansTab: { showTodayBeanMenu = false; onSelectTab(.beans) }) }
        .onChange(of: machine.isBrewingLikeState) { brewing in
            if brewing { homeViewMode = "curves" }
        }
        .sheet(item: Binding(
            get: { slotManageTarget.map { SlotID(id: $0) } },
            set: { slotManageTarget = $0?.id }
        )) { wrapped in
            SlotManagerSheet(initialSlot: wrapped.id)
        }
    }

    // MARK: Portrait / Landscape (MachineHomeView.kt + HomeLandscapeBudget)
    @ViewBuilder
    private func contentBody(size: CGSize, rightSafeInset: CGFloat = 0) -> some View {
        VStack(spacing: 0) {
            if let err = machine.errorBanner, !err.isEmpty {
                HStack(spacing: 8) {
                    Text(err).font(.caption).foregroundColor(Theme.dangerRed).frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        machine.errorBanner = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(Theme.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭提示")
                }
                .padding(10)
                .background(Theme.warningBg)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.bottom, 6)
            }

            if machine.effectiveErrorCode != 0, let alarm = machine.visibleAlarmText {
                Text(alarm)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.dangerRed)
                    .padding(.bottom, 6)
            } else if machine.isSupplyMode && machine.telemetry.isWaterAlarm {
                Text("上水模式：已屏蔽水箱缺水报警")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Theme.muted)
                    .padding(.bottom, 6)
            }

            if !StudioAdaptiveLayoutPolicy.homePreferPortraitLayout(width: Double(size.width), height: Double(size.height)) {
                landscapeBody(size: size)
            } else {
                portraitBody(size: size, rightSafeInset: rightSafeInset)
            }
        }
    }

    private func portraitBody(size: CGSize, rightSafeInset: CGFloat = 0) -> some View {
        // iPhone Duo 外屏竖屏（右侧竖向状态栏挤占后宽约 370pt、高约 480~540pt）：
        // 窄宽下双锅炉上下全宽叠放绝不挤压目标行，Hero 压缩为横幅，两个锅炉一屏完整可见，预设轻滚即达。
        if StudioAdaptiveLayoutPolicy.homePortraitCompact(width: Double(size.width), height: Double(size.height), rightSafeInset: Double(rightSafeInset)) {
            return AnyView(
                VStack(spacing: 8) {
                    machineHeroView(compact: true)
                        .frame(height: 176)
                        .overlay(alignment: .topTrailing) { todayMenuButton.scaleEffect(0.72).padding(1) }
                    brewBoilerPanel(compact: true)
                    steamBoilerPanel(compact: true)
                    if machine.capabilities.supportsHotWater {
                        machineModeFooter
                    }
                    presetGrid(wide: false)
                        .padding(.top, 2)
                }
            )
        }
        // MachineHomeView.onMeasure portrait: stackBoilers = contentWidthDp < 520; hero 164 / 204
        let innerW = size.width - 44
        let stackBoilers = innerW < 520
        return AnyView(
            VStack(spacing: 0) {
                machineHeroView(compact: false)
                    .frame(height: stackBoilers ? 246 : 254)
                    .overlay(alignment: .topTrailing) {
                        todayMenuButton.padding(4)
                    }
                    .padding(.bottom, 10)

                if stackBoilers {
                    VStack(spacing: 10) {
                        brewBoilerPanel(compact: false)
                        steamBoilerPanel(compact: false)
                    }
                } else {
                    HStack(spacing: 12) {
                        brewBoilerPanel(compact: false)
                        steamBoilerPanel(compact: false)
                    }
                }

                // LITA LA / LR 专属：竖屏保留原版模式底栏并带热水胶囊按钮（DATA-S / BA / BR 不显示，原布局完全不变）
                if machine.capabilities.supportsHotWater {
                    machineModeFooter
                        .padding(.top, 8)
                }
                presetGrid(wide: innerW >= 560)
                    .padding(.top, 8)
            }
        )
    }

    private func landscapeBody(size: CGSize) -> some View {
        // MachineHomeView.onMeasure + HomeLandscapeBudget.widths (compact = shortHome: height <= 520)
        let compact = size.height <= 520
        let pageSide: CGFloat = 12
        let vTop: CGFloat = compact ? 1 : 4
        let vBot: CGFloat = compact ? 8 : 16
        let contentW = max(0, size.width - pageSide * 2)

        // HomeLandscapeBudget.widths: outer / cardPadding / cardGap / imageGap
        let minDial = 180.0
        func fit(outer: CGFloat, pad: CGFloat, gap: CGFloat, imageGap: CGFloat, minImage: CGFloat) -> (outer: CGFloat, cardGap: CGFloat, imageGap: CGFloat, image: CGFloat, stacked: Bool) {
            let available = max(0, contentW - 2 * outer - imageGap)
            let boilerMin = 2 * (minDial + 2 * pad + 4) + gap
            let prefImage = available * 0.39
            let img = min(prefImage, max(0, available - boilerMin))
            return (outer, gap, imageGap, max(0, img), img < minImage)
        }
        let b: (outer: CGFloat, cardGap: CGFloat, imageGap: CGFloat, image: CGFloat, stacked: Bool) = {
            if compact { return fit(outer: 0, pad: 8, gap: 8, imageGap: 8, minImage: 128) }
            let roomy = fit(outer: 0, pad: 16, gap: 14, imageGap: 24, minImage: 220)
            if !roomy.stacked { return roomy }
            return fit(outer: 0, pad: 8, gap: 12, imageGap: 12, minImage: 160)
        }()

        let presetH: CGFloat = compact ? 48 : 72
        let presetGap: CGFloat = compact ? 8 : 12

        if StudioAdaptiveLayoutPolicy.homeCompactLandscapeSideBySide(width: Double(size.width), height: Double(size.height)) {
            // Duo 外屏横保持 82pt 横幅；Duo 内屏横屏过渡框（w>=600，空间充足）放大 Hero 让机器图保持正常可读大小。
            let heroBannerH: CGFloat = size.width >= 600 ? 168 : 82
            return AnyView(
                VStack(spacing: 6) {
                    machineHeroView(compact: true)
                        .frame(height: heroBannerH)
                        .overlay(alignment: .topTrailing) { todayMenuButton.scaleEffect(0.66).padding(1) }
                    HStack(spacing: 8) {
                        brewBoilerPanel(compact: true)
                        steamBoilerPanel(compact: true)
                    }
                    machineModeFooter
                    presetStripLandscape(compact: true)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
            )
        }

        if b.stacked {
            return AnyView(
                VStack(spacing: compact ? 6 : 10) {
                    machineHeroView(compact: compact)
                        .frame(height: compact ? 124 : 180)
                        .overlay(alignment: .topTrailing) { todayMenuButton.padding(4) }
                    HStack(spacing: b.cardGap) {
                        brewBoilerPanel(compact: true)
                        steamBoilerPanel(compact: true)
                    }
                    machineModeFooter
                    presetStripLandscape(compact: compact)
                }
            )
        }

        if !compact {
            // iPad wide landscape: cohesive hero + boilers row with presets tucked right beneath,
            // centered as one unit inside the ScrollView (no vertical gap between boilers and presets).
            let wideContentW = max(0, size.width - 56)
            let heroW = min(340, max(280, wideContentW * 0.32))
            let rowH = min(410, max(340, (size.height - 100) * 0.50))
            return AnyView(
                VStack(spacing: 20) {
                    HStack(alignment: .center, spacing: 24) {
                        machineHeroView(compact: false, wide: true)
                            .frame(width: heroW, height: rowH)
                            .overlay(alignment: .topTrailing) {
                                todayMenuButton.padding(EdgeInsets(top: 2, leading: 0, bottom: 0, trailing: 8))
                            }

                        VStack(spacing: 14) {
                            HStack(spacing: 14) {
                                brewBoilerPanel(compact: false, regular: true)
                                steamBoilerPanel(compact: false, regular: true)
                            }
                            .frame(maxHeight: .infinity)
                            machineModeFooter
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: rowH)

                    presetStripLandscape(compact: false)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 60)
            )
        }

        let heroW = b.image
        let naturalRightH: CGFloat = 167 + 6 + 36
        let minRowH: CGFloat = max(naturalRightH, 200)
        let availRowH = size.height - vTop - vBot - presetGap - presetH
        let rowH = max(minRowH, availRowH)
        let heroH = min(rowH, 380) * 0.99
        let imageGap = b.imageGap
        let cardGap: CGFloat = 8

        return AnyView(
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: imageGap) {
                    machineHeroView(compact: compact)
                        .frame(width: heroW, height: heroH)
                        .overlay(alignment: .topTrailing) { todayMenuButton.padding(2) }

                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        HStack(spacing: cardGap) {
                            brewBoilerPanel(compact: compact)
                            steamBoilerPanel(compact: compact)
                        }
                        machineModeFooter
                            .padding(.top, 6)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity)
                .frame(height: rowH)

                presetStripLandscape(compact: compact)
                    .padding(.top, presetGap)
            }
        )
    }

    // HomeFragment modeGroup (STUDIO shortHome): surface card radius 12, border, 12/3/10/3 padding.
    // Bound to DATA-S real 自由变压/变流 capability (never writes HOYI lever 0x80/0x40 flags).
    private var machineModeFooter: some View {
        let running = machine.isFreeSessionInteractive
        return HStack(spacing: 8) {
            Text("机器模式")
                .font(.system(size: 12, weight: .regular))
                .foregroundColor(Theme.studioMuted(scheme))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Capsule segmented control: 双泵显示 变压/变流；单泵仅显示选中态「变压」，外框 116x30 不变
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.studioPage(scheme))
                if machine.capabilities.supportsFlowControl {
                    GeometryReader { geo in
                        Capsule()
                            .fill(Theme.studioPrimary(scheme))
                            .frame(width: max(0, geo.size.width / 2 - 2.5), height: max(0, geo.size.height - 5))
                            .offset(x: freeVarMode == .flow ? geo.size.width / 2 + 0.5 : 2, y: 2.5)
                            .animation(.easeOut(duration: 0.17), value: freeVarMode)
                    }
                    HStack(spacing: 0) {
                        modeOptionButton("变压", value: .pressure)
                        modeOptionButton("变流", value: .flow)
                    }
                } else {
                    Capsule()
                        .fill(Theme.studioPrimary(scheme))
                        .padding(EdgeInsets(top: 2.5, leading: 2, bottom: 2.5, trailing: 2.5))
                    Text("变压")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(Theme.studioOnPrimary(scheme))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }
            .frame(width: 116, height: 30)

            Button {
                if running {
                    Task { @MainActor in
                        do { try await machine.stopBrewing() } catch {
                            model.notifyStopFailure("停止未确认：\(error.localizedDescription)，请再点一次或按机身停止键！")
                        }
                    }
                } else {
                    let startMode: StagePriority = machine.capabilities.supportsFlowControl ? freeVarMode : .pressure
                    let target = startMode == .pressure ? 6.0 : 3.0
                    if !machine.supportsFreehandSlider {
                        model.showToast(LITAControlPolicy.freehandUnsupportedMessage)
                    } else {
                        model.runAsyncAction("自由模式启动") { try await machine.startFreeVariable(mode: startMode, target: target) }
                    }
                }
            } label: {
                Text(running ? "停止" : "启动")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(running ? Color.white : Theme.studioOnPrimary(scheme))
                    .frame(width: 56, height: 30)
                    .background(running ? Theme.stopRed : Theme.studioPrimary(scheme))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!hasMachine)
            .opacity(hasMachine ? 1 : 0.45)

            if machine.capabilities.supportsHotWater {
                hotWaterCapsuleButton
            }
        }
        .onAppear {
            if !machine.capabilities.supportsFlowControl && freeVarMode == .flow { freeVarMode = .pressure }
        }
        .onChange(of: machine.capabilities.supportsFlowControl) { ok in
            if !ok && freeVarMode == .flow { freeVarMode = .pressure }
        }
        .padding(EdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 10))
        .background(Theme.studioCard(scheme))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }

    /// 电控热水胶囊按钮（仅 LITA LA / LR 显示）：关闭态灰底「热水」，开启态橙底「关水」，与右侧「启动/停止」同一交互语言
    private var hotWaterCapsuleButton: some View {
        let on = machine.hotWaterDispensing
        return Button {
            model.runAsyncAction(on ? "关闭热水" : "开启热水") {
                try await machine.setHotWaterDispensing(!on)
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "drop.fill").font(.system(size: 9.5))
                Text(on ? "关水" : "热水").font(.system(size: 11.5, weight: .medium))
            }
            .foregroundColor(on ? Color.white : Theme.studioInk(scheme))
            .frame(width: 60, height: 30)
            .background(on ? Color.orange : Theme.actionIdleBg(scheme))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!hasMachine)
        .opacity(hasMachine ? 1 : 0.45)
        .accessibilityLabel(on ? "关闭电控热水" : "开启电控热水")
        .accessibilityIdentifier("homeHotWaterButton")
    }

    private func modeOptionButton(_ title: String, value: StagePriority) -> some View {
        let unsupported = (value == .flow && !machine.capabilities.supportsFlowControl)
        return Button {
            guard !unsupported else { return }
            withAnimation(.easeOut(duration: 0.17)) { freeVarMode = value }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(freeVarMode == value ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .opacity(unsupported ? 0.4 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(unsupported)
        .accessibilityHint(unsupported ? "单泵机型仅支持变压" : "")
    }

    // 连续快点 ＋/－ 目标累加 + 乐观即时显示 + 串行下发：避免 runAsyncAction 的 isActionBusy 丢弃连点，
    // 也不会用尚未回读的旧 config 反复算出同一个目标温度。
    private func stepBrewTemp(delta: Int) {
        let base = brewPendingTarget ?? brewStepAnchor ?? machine.config.brewTempTarget
        let nextTarget = min(max(base + delta, 85), 100)
        brewStepAnchor = nextTarget
        brewPendingTarget = nextTarget
        guard !brewStepRunning else { return }
        brewStepRunning = true
        Task { @MainActor in
            defer { brewStepAnchor = nil; brewStepRunning = false }
            while let next = brewPendingTarget {
                brewPendingTarget = nil
                do {
                    try await machine.setBrewTemperature(next)
                } catch {
                    brewPendingTarget = nil
                    model.showToast("设定冲泡温度失败：\(error.localizedDescription)")
                    break
                }
            }
        }
    }

    private func stepSteamTemp(delta: Int) {
        let base = steamPendingTarget ?? steamStepAnchor ?? machine.config.steamTempTarget
        let nextTarget = min(max(base + delta, 105), 140)
        steamStepAnchor = nextTarget
        steamPendingTarget = nextTarget
        guard !steamStepRunning else { return }
        steamStepRunning = true
        Task { @MainActor in
            defer { steamStepAnchor = nil; steamStepRunning = false }
            while let next = steamPendingTarget {
                steamPendingTarget = nil
                do {
                    try await machine.setSteamTemperature(next)
                } catch {
                    steamPendingTarget = nil
                    model.showToast("设定蒸汽温度失败：\(error.localizedDescription)")
                    break
                }
            }
        }
    }

    private func brewBoilerPanel(compact: Bool = false, regular: Bool = false) -> some View {
        StudioBoilerPanel(
            heading: "冲泡锅炉",
            tempC: hasMachine ? machine.telemetry.brewTempC : nil,
            targetC: brewPendingTarget ?? machine.config.brewTempTarget,
            pressureBar: hasMachine ? machine.telemetry.pressureBar : nil,
            boilerOn: machine.config.brewBoilerEnabled,
            enabled: hasMachine,
            onToggle: { on in
                model.runAsyncAction("冲泡锅炉开关", successText: on ? "冲泡锅炉已开启" : "冲泡锅炉已关闭") { try await machine.setBoiler(brewEnabled: on) }
            },
            onStep: { delta in stepBrewTemp(delta: delta) },
            compact: compact,
            regular: regular
        )
    }

    private func steamBoilerPanel(compact: Bool = false, regular: Bool = false) -> some View {
        StudioBoilerPanel(
            heading: "蒸汽锅炉",
            tempC: hasMachine ? machine.telemetry.steamTempC : nil,
            targetC: steamPendingTarget ?? machine.config.steamTempTarget,
            pressureBar: nil,
            boilerOn: machine.config.steamBoilerEnabled,
            enabled: hasMachine,
            onToggle: { on in
                model.runAsyncAction("蒸汽锅炉开关", successText: on ? "蒸汽锅炉开关指令已确认" : nil) { try await machine.setBoiler(steamEnabled: on) }
            },
            onStep: { delta in stepSteamTemp(delta: delta) },
            compact: compact,
            regular: regular
        )
    }

    private func presetGrid(wide: Bool) -> some View {
        if wide {
            return AnyView(
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        presetTile(slot: 1)
                        presetTile(slot: 2)
                        presetTile(slot: 3)
                    }
                    HStack(spacing: 8) {
                        presetTile(slot: 4)
                        if lastCurveProfile != nil { presetLastTile } else { Color.clear.frame(maxWidth: .infinity).frame(height: 1) }
                        Color.clear.frame(maxWidth: .infinity).frame(height: 1)
                    }
                }
            )
        }
        return AnyView(
            VStack(spacing: 5) {
                ForEach([0, 1], id: \.self) { rowIdx in
                    HStack(spacing: 7) {
                        presetTile(slot: rowIdx * 2 + 1)
                        presetTile(slot: rowIdx * 2 + 2)
                    }
                }
                if lastCurveProfile != nil {
                    presetLastTile
                        .padding(.top, 0)
                }
            }
        )
    }

    // HomePresetGrid STUDIO landscape: 4 standalone tiles A–D (showSlots lever=false, showLast=false), spacing 8, two-line label + name
    private func presetStripLandscape(compact: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach(1...4, id: \.self) { s in
                landscapePresetTile(slot: s, compact: compact)
            }
        }
    }

    private func landscapePresetTile(slot: Int, compact: Bool) -> some View {
        let profile = model.profileForSlot(slot)
        let name = profile?.name ?? "选择曲线"
        let letter = model.slotLabel(slot)
        let chipColor: Color = {
            switch slot {
            case 1: return Theme.morandiDustyBlue
            case 2: return Theme.morandiSageGreen
            case 3: return Theme.morandiWarmOat
            default: return Theme.morandiSoftBlush
            }
        }()
        return Button {
            if let p = profile { model.openExtraction(profile: p) } else { onSelectTab(.curves) }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: compact ? 4 : 10) {
                    MorandiChip(text: letter, color: chipColor, fontSize: compact ? 10.5 : 16, size: compact ? 20 : 34, radius: compact ? 6 : 9)
                    if compact {
                        Spacer(minLength: 2)
                    } else {
                        Text(name)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Theme.studioInk(scheme))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    Text("预设 \(letter)")
                        .font(.system(size: compact ? 11 : 13, weight: .medium))
                        .foregroundColor(Theme.studioMuted(scheme))
                        .lineLimit(1)
                }
                if compact {
                    Text(name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Theme.studioInk(scheme))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
                }
            }
            .padding(EdgeInsets(top: compact ? 3 : 14, leading: compact ? 6 : 14, bottom: compact ? 3 : 14, trailing: compact ? 6 : 14))
            .frame(maxWidth: .infinity, minHeight: compact ? 48 : 88, alignment: compact ? .topLeading : .center)
            .studioCardStyle(scheme: scheme, radius: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("绑定曲线到槽位 \(letter)") { slotManageTarget = slot }
            if profile != nil {
                Button("清除此槽位绑定", role: .destructive) { model.bindSlot(slot, profile: nil) }
            }
        }
    }

    // MARK: - Hero (MachineHomeView.createMachineHero STUDIO: VStack [badge, photo weight=1, hint capsule] + radial backdrop)
    private func machineHeroView(compact: Bool, wide: Bool = false) -> some View {
        Button {
            model.presentAIChat()
        } label: {
            Group {
                    if compact && !wide {
                        ZStack {
                            Image(machine.machineModel.heroImageAssetName)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .padding(EdgeInsets(top: 18, leading: 4, bottom: 28, trailing: 4))

                            VStack {
                                HStack {
                                    Text(machine.machineModel.shortBadge)
                                        .font(.system(size: 11, weight: .bold))
                                        .tracking(0.44)
                                        .foregroundColor(Theme.studioMuted(scheme))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                Spacer(minLength: 0)
                            }

                            VStack {
                                Spacer(minLength: 0)
                                Text(machine.machineModel.aiCapsuleTitle)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(Theme.studioInk(scheme))
                                    .padding(.horizontal, 10)
                                    .frame(height: 24)
                                    .background(Theme.studioCard(scheme))
                                    .clipShape(Capsule())
                                    .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
                            }
                        }
                        .padding(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                    } else if !compact && !wide {
                        ZStack {
                            Image(machine.machineModel.heroImageAssetName)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .padding(EdgeInsets(top: 18, leading: 6, bottom: 34, trailing: 6))

                            VStack {
                                HStack {
                                    Text(machine.machineModel.shortBadge)
                                        .font(.system(size: 11, weight: .bold))
                                        .tracking(0.44)
                                        .foregroundColor(Theme.studioMuted(scheme))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                Spacer(minLength: 0)
                            }

                            VStack {
                                Spacer(minLength: 0)
                                Text(machine.machineModel.aiCapsuleTitle)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(Theme.studioInk(scheme))
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background(Theme.studioCard(scheme))
                                    .clipShape(Capsule())
                                    .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
                            }
                        }
                        .padding(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    } else {
                VStack(spacing: 0) {
                    HStack {
                        Text(machine.machineModel.shortBadge)
                            .font(.system(size: wide ? 13 : 11, weight: .bold))
                            .tracking(0.44)
                            .foregroundColor(Theme.studioMuted(scheme))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(height: wide ? 28 : 16)
                    .padding(.bottom, wide ? 2 : 4)

                    Image(machine.machineModel.heroImageAssetName)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Text(machine.machineModel.aiCapsuleTitle)
                        .font(.system(size: wide ? 15 : (compact ? 12 : 14), weight: .medium))
                        .foregroundColor(Theme.studioInk(scheme))
                        .padding(.horizontal, wide ? 14 : (compact ? 10 : 12))
                        .frame(height: wide ? 34 : (compact ? 24 : 30))
                        .background(Theme.studioCard(scheme))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
                        .padding(.top, wide ? 6 : 4)
                }
                .padding(EdgeInsets(
                    top: wide ? 10 : (compact ? 4 : 10),
                    leading: wide ? 16 : (compact ? 8 : 12),
                    bottom: wide ? 12 : (compact ? 4 : 10),
                    trailing: wide ? 16 : (compact ? 8 : 12)
                ))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RadialGradient(
                        gradient: Gradient(stops: scheme == .dark
                            ? [
                                .init(color: Color.white.opacity(0x20 / 255.0), location: 0.0),
                                .init(color: Color.white.opacity(0x08 / 255.0), location: 0.52),
                                .init(color: Color.clear, location: 1.0),
                            ]
                            : [
                                .init(color: Color.white.opacity(0xE0 / 255.0), location: 0.0),
                                .init(color: Color.white.opacity(0x55 / 255.0), location: 0.52),
                                .init(color: Color.white.opacity(0), location: 1.0),
                            ]),
                        center: UnitPoint(x: 0.48, y: 0.52),
                        startRadius: 0,
                        endRadius: 180
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("温豆季 \(machine.machineModel.displayName) 咖啡机示意图，点击打开 \(machine.machineModel.aiName)")
    }

    private var todayMenuButton: some View {
        Button { showTodayBeanMenu = true } label: {
            ZStack {
                Circle()
                    .fill(Theme.studioCard(scheme))
                    .frame(width: 40, height: 40)
                    .opacity(0.72)
                    .shadow(color: Color.black.opacity(0.06), radius: 3, y: 1)
                StudioGlyph(kind: "todayMenu", color: Theme.studioMuted(scheme))
                    .frame(width: 22, height: 22)
            }
            .frame(width: 48, height: 48)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("今日豆单")
    }

    // MARK: - HomePresetGrid (Studio standalone tiles)
    private var presetGrid: some View {
        VStack(spacing: 5) {
            ForEach([0, 1], id: \.self) { rowIdx in
                HStack(spacing: 7) {
                    presetTile(slot: rowIdx * 2 + 1)
                    presetTile(slot: rowIdx * 2 + 2)
                }
            }
            if lastCurveProfile != nil {
                presetLastTile
                    .padding(.top, 0)
            }
        }
    }

    private func presetTile(slot: Int) -> some View {
        let profile = model.profileForSlot(slot)
        let name = profile?.name ?? "选择曲线"
        let letter = model.slotLabel(slot)
        let chipColor: Color = {
            switch slot {
            case 1: return Theme.morandiDustyBlue
            case 2: return Theme.morandiSageGreen
            case 3: return Theme.morandiWarmOat
            default: return Theme.morandiSoftBlush
            }
        }()

        return Button {
            if let p = profile {
                model.openExtraction(profile: p)
            } else {
                onSelectTab(.curves)
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    MorandiChip(text: letter, color: chipColor, fontSize: 12)
                    Text("预设 \(letter)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.studioMuted(scheme))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .lineLimit(1)
                }
                Text(name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.studioInk(scheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.top, 8)
            }
            .padding(EdgeInsets(top: 5, leading: 12, bottom: 8, trailing: 12))
            .frame(maxWidth: .infinity, minHeight: 59, alignment: .topLeading)
            .studioCardStyle(scheme: scheme, radius: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("绑定曲线到槽位 \(letter)") { slotManageTarget = slot }
            if profile != nil {
                Button("清除此槽位绑定", role: .destructive) { model.bindSlot(slot, profile: nil) }
            }
        }
    }

    private var presetLastTile: some View {
        let p = lastCurveProfile
        return Button {
            if let p { model.openExtraction(profile: p) } else { onSelectTab(.curves) }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    MorandiChip(text: "↺", color: Theme.morandiLastChip, fontSize: 13)
                    Text("复用上一杯")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Theme.studioMuted(scheme))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .lineLimit(1)
                }
                Text(p?.name ?? "未配置")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.studioInk(scheme))
                    .lineLimit(1)
                    .padding(.top, 8)
            }
            .padding(EdgeInsets(top: 5, leading: 12, bottom: 8, trailing: 12))
            .frame(maxWidth: .infinity, minHeight: 59, alignment: .topLeading)
            .studioCardStyle(scheme: scheme, radius: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct SlotID: Identifiable {
    let id: Int
}

struct MorandiChip: View {
    let text: String
    let color: Color
    var fontSize: CGFloat = 12
    var size: CGFloat = 26
    var radius: CGFloat = 7

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .bold))
            .foregroundColor(Color(hex: 0x101214, alpha: 0xC8 / 255.0))
            .frame(width: size, height: size)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct TodayBeanMenuSheet: View {
    var onOpenBeansTab: () -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("今日豆单")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundColor(Theme.studioInk(scheme))

                    if let b = model.preparedBean {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(b.name).font(.headline).foregroundColor(Theme.studioInk(scheme))
                            Text("\(b.roaster.isEmpty ? "豆仓" : b.roaster) · \(b.roastLevel) · 余 \(Int(b.remainingGrams))g")
                                .font(.caption).foregroundColor(Theme.studioMuted(scheme))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .studioCardStyle(scheme: scheme)
                    } else {
                        Text("尚未指定本杯咖啡豆").font(.subheadline).foregroundColor(Theme.studioMuted(scheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .studioCardStyle(scheme: scheme)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("选择豆仓批次").font(.subheadline.bold()).foregroundColor(Theme.studioInk(scheme))
                        ForEach(model.beanBatches) { bean in
                            Button {
                                model.prepareBean(bean, doseG: model.settings.preparedDoseG)
                            } label: {
                                HStack {
                                    Text(bean.name).font(.subheadline).foregroundColor(Theme.studioInk(scheme))
                                    Spacer()
                                    if model.preparedBean?.id == bean.id {
                                        Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.studioPrimary(scheme))
                                    }
                                }
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                    .studioCardStyle(scheme: scheme)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("本杯粉量：\(String(format: "%.1f", model.settings.preparedDoseG)) g").font(.subheadline.bold())
                        Slider(value: Binding(get: { model.settings.preparedDoseG }, set: { model.settings.preparedDoseG = $0 }), in: 10...30, step: 0.5)
                            .tint(Theme.studioPrimary(scheme))
                    }
                    .padding(14)
                    .studioCardStyle(scheme: scheme)

                    Button("去豆仓台账管理 ›") { onOpenBeansTab() }
                        .font(.subheadline.bold())
                        .foregroundColor(Theme.studioPrimary(scheme))
                }
                .padding(18)
            }
            .background(Theme.studioPage(scheme))
            .navigationTitle("今日豆单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct SlotManagerSheet: View {
    var initialSlot: Int = 1
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("快捷预设 A–D 绑定（保存在本地 App，不写机器）") {
                    ForEach(1...4, id: \.self) { slot in
                        Picker("预设 \(model.slotLabel(slot))", selection: Binding(
                            get: { model.profileForSlot(slot)?.id.uuidString ?? "empty" },
                            set: { newVal in
                                if newVal == "empty" {
                                    model.bindSlot(slot, profile: nil)
                                } else if let p = model.allProfiles.first(where: { $0.id.uuidString == newVal }) {
                                    model.bindSlot(slot, profile: p)
                                }
                            }
                        )) {
                            Text("空槽").tag("empty")
                            ForEach(SinglePumpVisibilityPolicy.visibleProfiles(model.allProfiles, supportsFlowControl: machine.capabilities.supportsFlowControl)) { p in Text(p.name).tag(p.id.uuidString) }
                        }
                    }
                }
            }
            .navigationTitle("槽位绑定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
