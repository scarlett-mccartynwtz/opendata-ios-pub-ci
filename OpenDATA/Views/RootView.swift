// Outer shell ported 1:1 from OpenHOYI TaskPageFrame.kt, TaskShellStatusView.kt,
// TaskNavigationView.kt, TaskNavigationModel.kt in STUDIO mode (GPL-2.0-only).
import SwiftUI
import OpenDATACore

enum OHDest: String, CaseIterable {
    case home, curves, history, beans, scale, grinder, settings

    var label: String {
        switch self {
        case .home: return "首页"
        case .curves: return "曲线"
        case .history: return "历史"
        case .beans: return "豆子"
        case .scale: return "秤" // task_scale_bottom_tab in BOTTOM mode
        case .grinder: return "磨豆机"
        case .settings: return "设置"
        }
    }

    var iconName: String {
        switch self {
        case .home: return "nav_home"
        case .curves: return "nav_curves"
        case .history: return "nav_history"
        case .beans: return "nav_beans"
        case .scale: return "nav_scale"
        case .grinder: return "nav_grinder"
        case .settings: return "nav_settings"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager
    @EnvironmentObject private var scale: DirectScaleManager
    @EnvironmentObject private var grinder: DirectGrinderManager
    @Environment(\.colorScheme) private var scheme

    @State private var destination: OHDest = .home
    @State private var showOnboarding = false
    @State private var showMachineConnect = false
    @State private var showQuickDeviceSheet = false
    @State private var quickSheetDetent: PresentationDetent = .large
    @AppStorage("opendata.home.viewMode") private var homeViewMode = "machine"

    @ViewBuilder
    private var crossPageActivityPills: some View {
        let isBrewRunning = machine.runStatus == .profile || machine.runStatus == .manual || machine.runStatus == .freeVariable || machine.isFreeModeTransitioning || machine.isBrewingLikeState
        let embeddedBenchOpen = (destination == .home && homeViewMode == "curves")
        if machine.linkRecoveryStage > 0 {
            HStack(spacing: 8) {
                Image(systemName: "antenna.radiowaves.left.and.right").foregroundColor(.blue).font(.caption)
                Text("蓝牙链路自恢复中（Stage \(machine.linkRecoveryStage)/3）· 萃取保持不归档")
                    .font(.caption.weight(.semibold)).foregroundColor(Theme.studioInk(scheme))
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Theme.studioCard(scheme).opacity(0.97))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.blue.opacity(0.6), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.15), radius: 8, x: 0, y: 3)
            .allowsHitTesting(false)
        } else if (isBrewRunning || model.pourOverRunner.isRunning), !model.isExtractionVisible, !embeddedBenchOpen {
            Button {
                if model.pourOverRunner.isRunning, let rp = model.pourOverRunner.profile {
                    model.pourOverLaunchProfile = rp
                } else {
                    model.isExtractionVisible = true
                }
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(Theme.readyGreen).frame(width: 8, height: 8)
                    if model.pourOverRunner.isRunning {
                        Text("手冲 SEQ 进行中 · \(Int(max(0, model.pourOverRunner.totalDeliveredMl).rounded())) ml · 点按查看")
                            .font(.caption.weight(.semibold)).foregroundColor(Theme.studioInk(scheme))
                    } else {
                        Text("萃取进行中 · \(String(format: "%.1f", machine.telemetry.pressureBar)) bar · \(Int(max(0, model.currentBrewDisplayWeight().weight).rounded()))g · 点按返回大屏")
                            .font(.caption.weight(.semibold)).foregroundColor(Theme.studioInk(scheme))
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.studioCard(scheme).opacity(0.98))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Theme.readyGreen.opacity(0.75), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 3)
            }
            .buttonStyle(.plain)
        } else if machine.isConnected, !isBrewRunning, machine.config.brewBoilerEnabled,
                  machine.telemetry.brewTempC > 30, abs(machine.telemetry.brewTempC - Double(machine.config.brewTempTarget)) > 2.5,
                  !model.isExtractionVisible, !embeddedBenchOpen {
            HStack(spacing: 8) {
                Circle().fill(Color.orange).frame(width: 8, height: 8)
                Text("锅炉预热中 \(Int(machine.telemetry.brewTempC.rounded()))°C → 目标 \(machine.config.brewTempTarget)°C")
                    .font(.caption.weight(.semibold)).foregroundColor(Theme.studioInk(scheme))
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Theme.studioCard(scheme).opacity(0.96))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.orange.opacity(0.55), lineWidth: 1))
            .allowsHitTesting(false)
        }
    }

    private var visibleDests: [OHDest] {
        var list: [OHDest] = [.home, .curves, .history]
        if model.settings.showBeansInNav { list.append(.beans) }
        if model.settings.showScaleInNav { list.append(.scale) }
        if model.settings.showGrinderInNav { list.append(.grinder) }
        list.append(.settings)
        return list
    }

    var body: some View {
        GeometryReader { geo in
            let useRail = StudioLayoutPolicy.useRail(size: geo.size)
            let useSideNav = StudioAdaptiveLayoutPolicy.shouldUseTrailingSideNav(
                width: Double(geo.size.width),
                height: Double(geo.size.height),
                rightSafeInset: Double(geo.safeAreaInsets.trailing)
            )
            Group {
                if useRail {
                    // TaskPageFrame RAIL branch: HStack [left rail (nav top + shellStatus bottom), pageContent]
                    HStack(spacing: 0) {
                        railBar(size: geo.size)
                        pageContent
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.studioPage(scheme))
                    }
                    .background(Theme.shellBg(scheme))
                } else if useSideNav {
                    // Duo 外屏竖屏：移除底部横向 tab 栏，主内容直通底部；导航移到右侧竖向状态栏下方空白区
                    VStack(spacing: 0) {
                        shellStatusBar
                        pageContent
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.studioPage(scheme))
                    }
                    .background(Theme.shellBg(scheme))
                } else {
                    // TaskPageFrame BOTTOM branch: shellStatusBar + pageContent + bottomBar
                    VStack(spacing: 0) {
                        shellStatusBar
                        pageContent
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.studioPage(scheme))
                        bottomBar
                    }
                    .background(Theme.shellBg(scheme))
                }
            }
            .overlay(alignment: .topLeading) {
                if useSideNav {
                    let itemWidth: CGFloat = 52
                    let itemHeight: CGFloat = 46
                    let itemSpacing: CGFloat = 4
                    let hPad: CGFloat = 6
                    let railW = itemWidth + hPad * 2
                    let count = CGFloat(visibleDests.count)
                    let totalH = count * itemHeight + max(0, count - 1) * itemSpacing + hPad * 2
                    let xPos = geo.size.width + (geo.safeAreaInsets.trailing - railW) / 2
                    let yPos = max(170, geo.size.height - 36 - totalH)
                    sideGlassNav(itemWidth: itemWidth, itemHeight: itemHeight, itemSpacing: itemSpacing, hPad: hPad)
                        .frame(width: railW, height: totalH)
                        .offset(x: xPos, y: yPos)
                        .zIndex(30)
                }
            }
        }
        .background(Theme.shellBg(scheme).ignoresSafeArea())
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                crossPageActivityPills
                if let secs = model.autoFlushCountdownRemaining {
                    Button {
                        model.cancelAutoFlushCountdown()
                        model.showToast("已取消本次自动冲水降温")
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "drop.triangle.fill").foregroundColor(.orange).font(.caption)
                            Text("自动冲水降温倒计时 \(secs)s · 点按取消")
                                .font(.caption.weight(.semibold)).foregroundColor(Theme.studioInk(scheme))
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Theme.studioCard(scheme).opacity(0.97))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.orange.opacity(0.7), lineWidth: 1))
                        .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 3)
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
                if let toast = model.toastText, !toast.isEmpty {
                    Text(toast)
                        .font(.caption.weight(.medium)).foregroundColor(.white).multilineTextAlignment(.center)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Color.black.opacity(0.86)).clipShape(Capsule())
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .padding(.top, 52)
        }
        .sheet(isPresented: $model.isAIChatPresented) { AIChatView() }
        .sheet(item: $model.editorLaunch) { launch in NavigationStack { ProfileEditorView(launch: launch).equatable() } }
        .sheet(item: $model.beanFormDraft) { bean in BeanFormSheet(initialBean: bean) }
        .sheet(item: $model.reviewDraftLaunch) { launch in ReviewDraftSheet(launch: launch) }
        .sheet(isPresented: $model.inboxSheetPresented) { NavigationStack { ProposalInboxView() } }
        .sheet(isPresented: $showMachineConnect) { MachineConnectSheet() }
        .sheet(isPresented: $showQuickDeviceSheet) { quickDeviceSheet }
        .sheet(isPresented: $model.isQuickConnectPresented) { MachineConnectSheet() }
        .sheet(isPresented: $model.isMaintenancePresented) { MaintenanceView() }
        .sheet(isPresented: $model.isManualControlPresented) { ManualControlSheet() }
        .sheet(isPresented: $model.curveImportSheetPresented, onDismiss: {
            model.curveImportInitialText = ""
            model.curveImportSourceLabel = ""
            if model.curveDetailToOpenID != nil {
                if destination == .home {
                    if homeViewMode != "curves" { destination = .curves }
                } else if destination != .curves {
                    destination = .curves
                }
            }
        }) {
            CurveImportSheet().environmentObject(model)
        }
        .onOpenURL { url in
            model.handleOpenedCurveFileURL(url)
        }
        .sheet(item: $model.pourOverLaunchProfile) { launch in NavigationStack { PourOverSEQView(initialProfile: launch) }.environmentObject(model) }
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView {
                UserDefaults.standard.set(true, forKey: "opendata.oh.onboarded")
                showOnboarding = false
            }
        }
        .fullScreenCover(isPresented: $model.activeBeanBarVisible) {
            TodayBeanBarView(onOpenBeanInventory: { destination = .beans })
                .environmentObject(model)
        }
        .overlay(alignment: .bottom) {
            if let prompt = model.pendingDialInPrompt, !model.activeBeanBarVisible, !model.isExtractionVisible {
                ZStack {
                    Color.black.opacity(0.22)
                        .ignoresSafeArea()
                        .onTapGesture { model.pendingDialInPrompt = nil }
                    VStack {
                        Spacer()
                        DialInPromptCardView(prompt: prompt)
                            .environmentObject(model)
                    }
                }
                .transition(.opacity)
            }
        }
        .onAppear {
            model.bootstrapOnAppear()
            let launchArgs = ProcessInfo.processInfo.arguments
            if launchArgs.contains("-DuoDemo") {
                // 仅供 CI 模拟器多姿态截图验证使用：自动进入演示模式与指定页，正常用户启动不会触发
                UserDefaults.standard.set(true, forKey: "opendata.oh.onboarded")
                showOnboarding = false
                if !machine.isMockMode {
                    model.settings.isMockMode = true
                    machine.setMockMode(true)
                }
                UserDefaults.standard.set("machine", forKey: "opendata.home.viewMode")
                if launchArgs.contains("-DuoDemoBench") {
                    model.isExtractionVisible = true
                } else if launchArgs.contains("-DuoDemoHomeBench") {
                    model.isExtractionVisible = false
                    destination = .home
                    UserDefaults.standard.set("curves", forKey: "opendata.home.viewMode")
                } else if launchArgs.contains("-DuoDemoCurves") {
                    model.isExtractionVisible = false
                    destination = .curves
                } else if launchArgs.contains("-DuoDemoHistory") {
                    model.isExtractionVisible = false
                    destination = .history
                }
            } else {
                showOnboarding = !UserDefaults.standard.bool(forKey: "opendata.oh.onboarded")
            }
        }
        .onChange(of: model.settings.showBeansInNav) { v in if !v && destination == .beans { destination = .home } }
        .onChange(of: model.settings.showScaleInNav) { v in if !v && destination == .scale { destination = .home } }
        .onChange(of: model.settings.showGrinderInNav) { v in if !v && destination == .grinder { destination = .home } }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("opendata.openAISettings"))) { _ in
            model.isAIChatPresented = false
            if !model.isExtractionVisible {
                destination = .settings
            }
        }
    }

    private var pageContent: some View {
        RootPageContent(
            destination: $destination,
            isExtractionVisible: model.isExtractionVisible,
            extractionSessionID: model.extractionSessionID
        )
        .equatable()
    }

    // MARK: TaskNavigationMode.RAIL (TaskPageFrame.kt + TaskNavigationView STUDIO rail)
    private func railBar(size: CGSize) -> some View {
        let compact = StudioLayoutPolicy.isPhoneLandscapeHeight(size: size)
        let w = StudioLayoutPolicy.railWidth(size: size)
        let count = visibleDests.count
        // TaskLayoutPolicy.phoneLandscapeRailNavGapDp: decorative gutters yield first, min touch height preserved
        let itemH: CGFloat = compact ? 48 : 54
        let statusReserve: CGFloat = compact ? 75 : 300
        let maxGap: CGFloat = compact ? 8 : 8
        let navGap: CGFloat = {
            if !compact { return 7 }
            guard count > 0 else { return 0 }
            let navBudget = max(0, size.height - statusReserve)
            let g = (navBudget - CGFloat(count) * itemH) / CGFloat(count + 1)
            return min(maxGap, max(0, g))
        }()

        return VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: navGap) {
                    ForEach(visibleDests, id: \.self) { item in
                        let activeDest: OHDest = model.isExtractionVisible ? .home : destination
                        let isActive = activeDest == item
                        let tint = isActive ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme)
                        Button {
                            tapDestination(item)
                        } label: {
                            Group {
                                if compact {
                                    // 64pt 窄图标 RAIL：仅显示图标并居中，触控面积保持 ≥40pt，避免文字挤压横向空间
                                    StudioNavIcon(dest: item, color: tint)
                                        .frame(width: 20, height: 20)
                                        .frame(width: 46, height: 38)
                                } else {
                                    VStack(spacing: 3) {
                                        StudioNavIcon(dest: item, color: tint)
                                            .frame(width: 20, height: 20)
                                        Text(item.label)
                                            .font(.system(size: 13, weight: isActive ? .bold : .medium))
                                            .foregroundColor(tint)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .frame(maxWidth: compact ? nil : .infinity)
                            .frame(height: itemH)
                            .background(
                                Capsule().fill(isActive ? Theme.studioPrimary(scheme) : Color.clear)
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(EdgeInsets(top: compact ? 6 : 12, leading: compact ? 4 : 14, bottom: compact ? 6 : 8, trailing: compact ? 4 : 14))
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity)

            if compact {
                // 64pt 窄图标 RAIL 底部状态胶囊：点击仍打开设备快捷弹窗
                compactRailMiniStatusCard
                    .padding(EdgeInsets(top: 2, leading: 5, bottom: 6, trailing: 5))
            } else {
                VStack(spacing: 8) {
                    railMachineCard(compact: false)
                    railScaleCard(compact: false)
                    railGrinderCard(compact: false)
                }
                .padding(EdgeInsets(top: 4, leading: 14, bottom: 20, trailing: 14))
            }
        }
        .frame(width: w)
        .frame(maxHeight: .infinity)
        .background(Theme.shellBg(scheme))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.studioBorder(scheme)).frame(width: 1)
        }
    }

    /// 底部 / 侧边导航点击：仅机身真实运行中才拦截切页；待机或启动失败已复位时允许退出工作台并切换页面。
    private func tapDestination(_ item: OHDest) {
        if model.isExtractionVisible {
            let bodyRunning = BrewSessionSyncPolicy.isBodyRunning(runStatus: machine.runStatus, isHostCurveActive: machine.isHostCurveActive)
                || machine.litaFreeSessionLive || machine.isBrewingLikeState
            if bodyRunning {
                model.showToast("萃取进行中，暂不可切换页面")
                return
            }
            model.isExtractionVisible = false
        }
        destination = item
    }

    /// 顶部卡片「休眠 / 唤醒」：LITA 不写 DATA-S 的 reg6/7（fw22419 会静默丢弃 FC06 导致超时），改弹友好指引。
    private func tapBoilerPowerButton(brewOn: Bool) {
        if machine.machineModel.isLita && !machine.isMockMode {
            model.showToast("LITA 锅炉休眠/唤醒请在机身触控面板操作（本 App 顶栏可直接断开蓝牙连接）")
            return
        }
        model.runAsyncAction("切换锅炉加热") {
            try await machine.setBoiler(brewEnabled: !brewOn, steamEnabled: brewOn ? false : nil)
        }
    }

    private func tapDisconnectMachine() {
        Task { @MainActor in
            await machine.disconnectGracefullyForUser()
            model.showToast("已断开咖啡机蓝牙，通道已释放，可打开官方 App 连接")
        }
    }

    private var compactRailMiniStatusCard: some View {
        let brewOn = machine.config.brewBoilerEnabled
        let mColor: Color = machine.isConnected && machine.isReady
            ? ((machine.machineModel.isLita || brewOn) ? Theme.readyGreen : Color.orange)
            : (machine.isConnected ? Color.orange : Theme.studioMuted(scheme))
        let scaleBridgeLinked = machine.connectedScaleName != nil || model.bridgeScaleLinkActive
        let sOn = scale.isConnected || scaleBridgeLinked || scale.isDemoScale
        return Button { showQuickDeviceSheet = true } label: {
            VStack(spacing: 6) {
                HStack(spacing: 3) {
                    Text("机").font(.system(size: 10, weight: .medium)).foregroundColor(Theme.shellInk(scheme))
                    Circle().fill(mColor).frame(width: 6, height: 6)
                }
                HStack(spacing: 3) {
                    Text("秤").font(.system(size: 10, weight: .medium)).foregroundColor(Theme.shellInk(scheme))
                    Circle().fill(sOn ? Theme.readyGreen : Theme.studioMuted(scheme)).frame(width: 6, height: 6)
                }
            }
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(Theme.studioCard(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("设备连接状态")
    }

    private var compactSummaryCard: some View {
        let brewOn = machine.config.brewBoilerEnabled
        let mStatus: String = !machine.isConnected ? "未连接" : (machine.isReady ? ((machine.machineModel.isLita && !machine.isMockMode) ? "已连接" : (brewOn ? "待机" : "已休眠")) : "连接中")
        let scaleBridgeLinked = machine.connectedScaleName != nil || model.bridgeScaleLinkActive
        let scaleBridgeToggle = (machine.integrationFlags & 0x04) != 0
        let scaleOn = scale.isConnected || scaleBridgeLinked || scale.isDemoScale
        let sStatus: String = {
            if scale.isDemoScale { return "演示秤" }
            if scale.isConnected {
                if let b = scale.batteryPercent { return "电量 \(b)%" }
                return "已连接"
            }
            if scaleBridgeLinked { return "机身桥接" }
            if scaleBridgeToggle { return "桥接未连秤" }
            return "未连接"
        }()

        return Button {
            showQuickDeviceSheet = true
        } label: {
            VStack(spacing: 0) {
                Text("咖啡机")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Theme.shellInk(scheme))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 13)
                Text(mStatus)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(Theme.studioMuted(scheme))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 13)
                Rectangle()
                    .fill(Theme.studioBorder(scheme))
                    .frame(height: 1)
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                Text("电子秤")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Theme.shellInk(scheme))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 13)
                Text(sStatus)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(scaleOn ? Theme.readyGreen : Theme.studioMuted(scheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, minHeight: 13)
            }
            .padding(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
            .background(Theme.studioCard(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("设备连接状态")
    }

    private var quickDeviceSheet: some View {
        let mConn = machine.isConnected
        let mReady = machine.isReady
        let mDot: Color = mConn && mReady ? Theme.readyGreen : (mConn ? Color.orange : Theme.studioMuted(scheme))
        let mStatus: String = !mConn ? "未连接" : (mReady ? "已连接" : "连接中")

        let scaleBridgeLinked = machine.connectedScaleName != nil || model.bridgeScaleLinkActive
        let scaleBridgeToggle = (machine.integrationFlags & 0x04) != 0
        let scaleOn = scale.isConnected || scaleBridgeLinked || scale.isDemoScale
        let scaleDot: Color = scaleOn ? Theme.readyGreen : Theme.studioMuted(scheme)
        let scaleStatus: String = scale.isDemoScale ? "演示秤" : (scale.isConnected ? "已连接" : (scaleBridgeLinked ? "机身桥接" : (scaleBridgeToggle ? "桥接未连秤" : "未连接")))

        let grinderOn = grinder.isConnected || grinder.isDemoMode
        let grinderDot: Color = grinderOn ? Theme.readyGreen : Theme.studioMuted(scheme)
        let grinderStatus = grinder.isDemoMode ? "演示磨豆机" : (grinder.isConnected ? "已连接" : "未连接")

        return NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        quickDeviceGridCard(title: "咖啡机", dotColor: mDot, status: mStatus, buttonTitle: mConn ? "断开连接" : "连接咖啡机", primaryButton: !mConn) {
                            if mConn {
                                tapDisconnectMachine()
                            } else {
                                showQuickDeviceSheet = false
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 380_000_000)
                                    showMachineConnect = true
                                }
                            }
                        }
                        quickDeviceGridCard(title: "电子秤", dotColor: scaleDot, status: scaleStatus, buttonTitle: scaleOn ? "断开" : "连接") {
                            if scaleOn {
                                if scale.isConnected || scale.isDemoScale { scale.disconnect() }
                                if scaleBridgeLinked && machine.isConnected {
                                    model.runAsyncAction("断开桥接秤") { try await machine.disconnectMachineScale() }
                                }
                            } else {
                                showQuickDeviceSheet = false
                                destination = .scale
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 200_000_000)
                                    scale.startScan()
                                }
                            }
                        }
                    }

                    HStack(alignment: .top, spacing: 10) {
                        quickDeviceGridCard(title: "磨豆机", dotColor: grinderDot, status: grinderStatus, buttonTitle: grinderOn ? "断开" : "连接") {
                            if grinderOn {
                                grinder.disconnect()
                            } else {
                                showQuickDeviceSheet = false
                                destination = .grinder
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 200_000_000)
                                    grinder.startScan()
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("实时刀盘间距")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(Theme.studioInk(scheme))
                                .lineLimit(1)
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(grinderOn ? "\(grinder.periodInfo?.bladeGap ?? 0)" : "--")
                                    .font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                                    .foregroundColor(Theme.studioInk(scheme))
                                Text("µm").font(.system(size: 11, weight: .medium)).foregroundColor(Theme.studioMuted(scheme))
                                Spacer(minLength: 0)
                            }
                            Spacer(minLength: 0)
                            Button {
                                showQuickDeviceSheet = false
                                destination = .grinder
                            } label: {
                                Text("打开控制台")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(Theme.studioOnPrimary(scheme))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 34)
                                    .background(Theme.studioPrimary(scheme))
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
                        .background(Theme.studioCard(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    HStack(spacing: 10) {
                        Button {
                            showQuickDeviceSheet = false
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 380_000_000)
                                model.isMaintenancePresented = true
                            }
                        } label: {
                            Text("清洁与保养")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(Theme.studioInk(scheme))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(Theme.actionIdleBg(scheme))
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button {
                            showQuickDeviceSheet = false
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 380_000_000)
                                model.isManualControlPresented = true
                            }
                        } label: {
                            Text("手动定压/录制")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(Theme.studioInk(scheme))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(Theme.actionIdleBg(scheme))
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        ModelDirectSelectButtons(machine: machine, onToast: { msg in model.showToast(msg) })
                        HStack {
                            Text("机型能力").font(.caption).foregroundColor(Theme.studioMuted(scheme))
                            Spacer()
                            Text("\(machine.capabilities.supportsFlowControl ? "变压 + 变流" : "单泵 · 仅变压") · \(machine.effectiveFormat.label)")
                                .font(.caption).foregroundColor(Theme.studioInk(scheme))
                        }
                        if machine.capabilities.supportsAgileRing {
                            Toggle("智能拨环（reg 28）", isOn: Binding(
                                get: { machine.config.agileRingEnabled ?? false },
                                set: { v in model.runAsyncAction("设置拨环") { try await machine.setAgileRingEnabled(v) } }
                            ))
                            .font(.subheadline)
                            .tint(Theme.studioPrimary(scheme))
                        }
                        if machine.capabilities.supportsHotWater {
                            Toggle("电控热水出水（reg 1631）", isOn: Binding(
                                get: { machine.hotWaterDispensing },
                                set: { v in model.runAsyncAction(v ? "开启热水" : "关闭热水") { try await machine.setHotWaterDispensing(v) } }
                            ))
                            .font(.subheadline)
                            .tint(Theme.studioPrimary(scheme))
                        }
                    }
                    .padding(12)
                    .background(Theme.actionIdleBg(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Button {
                        let wasConn = machine.isConnected
                        if wasConn {
                            showQuickDeviceSheet = false
                            tapDisconnectMachine()
                        } else {
                            showQuickDeviceSheet = false
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 380_000_000)
                                showMachineConnect = true
                            }
                        }
                    } label: {
                        Text(machine.isConnected ? "断开咖啡机连接（释放给官方 App）" : "连接咖啡机")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(machine.isConnected ? Color.red : Theme.studioInk(scheme))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Theme.actionIdleBg(scheme))
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Text(machine.machineModel.isLita
                         ? "LITA 蓝牙为单主机通道：本 App 连接期间官方 App 无法同时连接。点「断开咖啡机连接」立即释放通道，手动断开后本 App 不会自动重连抢回；LITA 锅炉休眠/唤醒请在机身触控面板操作（DATA-S 机型保留 App 内休眠开关）。"
                         : "若需切换去官方 App 连接，请先点上方「断开咖啡机连接」释放蓝牙通道，手动断开后不会自动重连。")
                        .font(.caption)
                        .foregroundColor(Theme.studioMuted(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        showQuickDeviceSheet = false
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            destination = .settings
                        }
                    } label: {
                        Text("设备设置")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Theme.studioInk(scheme))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Theme.actionIdleBg(scheme))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .background(Theme.studioPage(scheme))
            .navigationTitle("设备连接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showQuickDeviceSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $quickSheetDetent)
        .presentationDragIndicator(.visible)
        .onAppear { quickSheetDetent = .large }
    }

    // 弹窗专用双列网格卡：比左轨窄卡字号更大、高度对齐、文字不换行重叠
    private func quickDeviceGridCard(title: String, dotColor: Color, status: String, buttonTitle: String,
                                     primaryButton: Bool = false, onButton: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(dotColor).frame(width: 7, height: 7)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.studioInk(scheme))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(status)
                .font(.system(size: 12))
                .foregroundColor(Theme.studioMuted(scheme))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            Button(action: onButton) {
                Text(buttonTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(primaryButton ? Theme.studioOnPrimary(scheme) : Theme.studioInk(scheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(primaryButton ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
        .background(Theme.studioCard(scheme))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // 左轨底部状态卡：标题行（点+名称）→ 独立状态行 → 整宽操作按钮行，杜绝状态字与按钮挤一行
    private func railDeviceCard(title: String, dotColor: Color, status: String,
                                buttonTitle: String, compact: Bool = false,
                                onTapTitle: @escaping () -> Void,
                                onAction: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            Button(action: onTapTitle) {
                HStack(spacing: 5) {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                    Text(title)
                        .font(.system(size: compact ? 11 : 12.5, weight: .semibold))
                        .foregroundColor(Theme.shellInk(scheme))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(status)
                .font(.system(size: compact ? 9 : 11))
                .foregroundColor(Theme.studioMuted(scheme))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 11)

            Button(action: onAction) {
                Text(buttonTitle)
                    .font(.system(size: compact ? 10 : 12, weight: .medium))
                    .foregroundColor(Theme.shellInk(scheme))
                    .frame(maxWidth: .infinity)
                    .frame(height: compact ? 22 : 28)
                    .background(Theme.actionIdleBg(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(compact ? 6 : 10)
        .background(Theme.studioCard(scheme))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func railMachineCard(compact: Bool = false) -> some View {
        let brewOn = machine.config.brewBoilerEnabled
        let dotColor: Color = machine.isConnected && machine.isReady ? Theme.readyGreen : (machine.isConnected ? Color.orange : Theme.studioMuted(scheme))
        let litaPanelOnly = machine.machineModel.isLita && !machine.isMockMode
        let statusText: String = !machine.isConnected ? "未连接" : (machine.isReady ? (litaPanelOnly ? "已连接" : (brewOn ? "待机加热" : "已休眠")) : "连接中")
        let btnTitle: String = machine.isConnected ? (litaPanelOnly ? "断开" : (brewOn ? "休眠" : "唤醒")) : "连接"
        return railDeviceCard(title: "咖啡机", dotColor: dotColor, status: statusText, buttonTitle: btnTitle, compact: compact, onTapTitle: {
            showQuickDeviceSheet = true
        }, onAction: {
            if machine.isConnected {
                if litaPanelOnly {
                    tapDisconnectMachine()
                } else {
                    tapBoilerPowerButton(brewOn: brewOn)
                }
            } else {
                showMachineConnect = true
            }
        })
    }

    private func railScaleCard(compact: Bool = false) -> some View {
        let scaleBridgeToggle = (machine.integrationFlags & 0x04) != 0
        let scaleBridgeLinked = machine.connectedScaleName != nil || model.bridgeScaleLinkActive
        let scaleOn = scale.isConnected || scaleBridgeLinked || scale.isDemoScale
        let statusText: String = scale.isDemoScale ? "演示秤已连" : (scale.isConnected ? "已连接" : (scaleBridgeLinked ? "机身桥接" : (scaleBridgeToggle ? "桥接未连秤" : "未连接")))
        return railDeviceCard(title: "电子秤", dotColor: scaleOn ? Theme.readyGreen : Theme.studioMuted(scheme), status: statusText,
                              buttonTitle: scaleOn ? "断开" : "连接", compact: compact, onTapTitle: {
            destination = .scale
        }, onAction: {
            if scaleOn {
                if scale.isConnected || scale.isDemoScale { scale.disconnect() }
                if scaleBridgeLinked && machine.isConnected {
                    model.runAsyncAction("断开桥接秤") { try await machine.disconnectMachineScale() }
                }
            } else {
                destination = .scale
                scale.startScan()
            }
        })
    }

    private func railGrinderCard(compact: Bool = false) -> some View {
        let on = grinder.isConnected || grinder.isDemoMode
        let statusText: String = grinder.isDemoMode ? "演示磨豆机" : (grinder.isConnected ? (grinder.periodInfo.map { "\($0.bladeGap) µm" } ?? "已连接") : "未连接")
        return railDeviceCard(title: "磨豆机", dotColor: on ? Theme.readyGreen : Theme.studioMuted(scheme), status: statusText,
                              buttonTitle: on ? "断开" : "连接", compact: compact, onTapTitle: {
            showQuickDeviceSheet = false
            destination = .grinder
        }, onAction: {
            if on {
                grinder.disconnect()
            } else {
                showQuickDeviceSheet = false
                destination = .grinder
                grinder.startScan()
            }
        })
    }

    private var railGrinderStatusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("实时刀盘间距")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Theme.shellInk(scheme))
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text((grinder.isConnected || grinder.isDemoMode) ? "\(grinder.periodInfo?.bladeGap ?? 0)" : "--")
                    .font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundColor(Theme.shellInk(scheme))
                Text("µm").font(.system(size: 11, weight: .medium)).foregroundColor(Theme.studioMuted(scheme))
            }
            Spacer(minLength: 0)
            Button {
                showQuickDeviceSheet = false
                destination = .grinder
            } label: {
                Text("打开控制台")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Theme.studioOnPrimary(scheme))
                    .frame(maxWidth: .infinity).frame(height: 25)
                    .background(Theme.studioPrimary(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(7)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .background(Theme.studioCard(scheme))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: TaskShellStatusView (BOTTOM mode: two horizontal card groups)
    private var shellStatusBar: some View {
        let brewOn = machine.config.brewBoilerEnabled
        let machineDotColor: Color = machine.isConnected && machine.isReady ? Theme.readyGreen : (machine.isConnected ? Color.orange : Theme.studioMuted(scheme))
        let machineStatus: String = !machine.isConnected ? "未连接" : (machine.isReady ? ((machine.machineModel.isLita && !machine.isMockMode) ? "已连接" : (brewOn ? "待机" : "已休眠")) : "连接中")

        let scaleBridgeLinked = machine.connectedScaleName != nil || model.bridgeScaleLinkActive
        let scaleBridgeToggle = (machine.integrationFlags & 0x04) != 0
        let scaleOn = scale.isConnected || scaleBridgeLinked || scale.isDemoScale
        let scaleStatus: String = scale.isDemoScale ? "演示秤" : (scale.isConnected ? "已连接" : (scaleBridgeLinked ? "机身桥接" : (scaleBridgeToggle ? "桥接未连秤" : "未连接")))

        return HStack(spacing: 8) {
            // Coffee group
            HStack(spacing: 6) {
                Button { showQuickDeviceSheet = true } label: {
                    VStack(spacing: 1) {
                        Text("咖啡机")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Theme.shellInk(scheme))
                        HStack(spacing: 4) {
                            Circle().fill(machineDotColor).frame(width: 6, height: 6)
                            Text(machineStatus)
                                .font(.system(size: 13))
                                .foregroundColor(Theme.studioMuted(scheme))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if machine.isConnected {
                    if machine.machineModel.isLita && !machine.isMockMode {
                        shellActionButton(title: "断开", icon: "disconnect") {
                            tapDisconnectMachine()
                        }
                    } else {
                        shellActionButton(title: brewOn ? "休眠" : "唤醒", icon: brewOn ? "moon" : "spark") {
                            tapBoilerPowerButton(brewOn: brewOn)
                        }
                    }
                } else {
                    shellActionButton(title: machine.isMockMode ? "连接中" : "连接", icon: "retry") {
                        if machine.isMockMode { return }
                        showMachineConnect = true
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Theme.studioCard(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Scale group
            HStack(spacing: 6) {
                Button { destination = .scale } label: {
                    VStack(spacing: 1) {
                        Text("电子秤")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Theme.shellInk(scheme))
                        HStack(spacing: 4) {
                            Circle().fill(scaleOn ? Theme.readyGreen : Theme.studioMuted(scheme)).frame(width: 6, height: 6)
                            Text(scaleStatus)
                                .font(.system(size: 13))
                                .foregroundColor(Theme.studioMuted(scheme))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if scaleOn {
                    shellActionButton(title: "断开", icon: "disconnect") {
                        if scale.isConnected || scale.isDemoScale { scale.disconnect() }
                        if scaleBridgeLinked && machine.isConnected {
                            model.runAsyncAction("断开桥接秤") { try await machine.disconnectMachineScale() }
                        }
                    }
                } else {
                    shellActionButton(title: "连接", icon: "retry") {
                        destination = .scale
                        scale.startScan()
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Theme.studioCard(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
        .background(Theme.shellBg(scheme))
    }

    private func shellActionButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                StudioGlyph(kind: icon, color: Theme.shellInk(scheme)).frame(width: 17, height: 17)
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
            }
            .foregroundColor(Theme.shellInk(scheme))
            .padding(.horizontal, 7)
            .frame(minHeight: 40)
            .background(Theme.actionIdleBg(scheme))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: Duo 外屏右侧竖向液态玻璃导航胶囊（参考竖向悬浮胶囊：外层玻璃胶囊 + 选中项交互染色玻璃块）
    private func sideGlassNav(itemWidth: CGFloat, itemHeight: CGFloat, itemSpacing: CGFloat, hPad: CGFloat) -> some View {
        let content = VStack(spacing: itemSpacing) {
            ForEach(visibleDests, id: \.self) { item in
                let activeDest: OHDest = model.isExtractionVisible ? .home : destination
                let isActive = activeDest == item
                Button {
                    tapDestination(item)
                } label: {
                    sideNavItemLabel(item: item, isActive: isActive, itemWidth: itemWidth, itemHeight: itemHeight)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.label)
                .accessibilityIdentifier("duoSideNav_\(item.rawValue)")
            }
        }
        .padding(hPad)
        return sideGlassNavContainer(content: content)
    }

    @ViewBuilder
    private func sideGlassNavContainer<Content: View>(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 6) {
                content
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            }
        } else {
            content
                .background(Theme.studioCard(scheme))
                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 4)
        }
    }

    @ViewBuilder
    private func sideNavItemLabel(item: OHDest, isActive: Bool, itemWidth: CGFloat, itemHeight: CGFloat) -> some View {
        let tint = isActive ? Theme.studioOnPrimary(scheme) : Theme.studioInk(scheme)
        let base = VStack(spacing: 3) {
            StudioNavIcon(dest: item, color: tint).frame(width: 19, height: 19)
            Text(item.label)
                .font(.system(size: 9.5, weight: isActive ? .bold : .medium))
                .foregroundColor(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(width: itemWidth, height: itemHeight)
        if #available(iOS 26.0, *) {
            if isActive {
                base
                    .glassEffect(.regular.tint(Theme.shellInk(scheme)).interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            } else {
                base
                    .glassEffect(.identity, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        } else {
            base
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(isActive ? Theme.shellInk(scheme) : Color.clear)
                )
        }
    }

    // MARK: TaskNavigationView STUDIO BOTTOM (active: #111113 bg radius 14 + #FFFFFF icon/label)
    private var bottomBar: some View {
        Group {
            if #available(iOS 26.0, *) {
                liquidGlassBottomBar
            } else {
                classicBottomBar
            }
        }
    }

    @ViewBuilder
    private var liquidGlassBottomBar: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 2) {
                    ForEach(visibleDests, id: \.self) { item in
                        let activeDest: OHDest = model.isExtractionVisible ? .home : destination
                        let isActive = activeDest == item
                        let tint = isActive ? Theme.studioOnPrimary(scheme) : Theme.studioInk(scheme)
                        Button {
                            tapDestination(item)
                        } label: {
                            liquidGlassBottomItemLabel(item: item, isActive: isActive, tint: tint)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(5)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            }
            .padding(.horizontal, 10)
            .padding(EdgeInsets(top: 3, leading: 0, bottom: 2, trailing: 0))
            .background(Color.clear)
        } else {
            classicBottomBar
        }
    }

    @ViewBuilder
    private func liquidGlassBottomItemLabel(item: OHDest, isActive: Bool, tint: Color) -> some View {
        let base = VStack(spacing: 2) {
            StudioNavIcon(dest: item, color: tint).frame(width: 20, height: 20)
            Text(item.label)
                .font(.system(size: 10.5, weight: isActive ? .bold : .medium))
                .foregroundColor(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 44)
        if #available(iOS 26.0, *) {
            if isActive {
                base
                    .padding(.horizontal, 2)
                    .glassEffect(.regular.tint(Theme.shellInk(scheme)).interactive(), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            } else {
                base
                    .glassEffect(.identity, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            }
        } else {
            base
        }
    }

    private var classicBottomBar: some View {
        HStack(spacing: 0) {
            ForEach(visibleDests, id: \.self) { item in
                let activeDest: OHDest = model.isExtractionVisible ? .home : destination
                let isActive = activeDest == item
                let tint = isActive ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme)
                Button {
                    tapDestination(item)
                } label: {
                    VStack(spacing: 2) {
                        StudioNavIcon(dest: item, color: tint).frame(width: 20, height: 20)
                        Text(item.label)
                            .font(.system(size: 11, weight: isActive ? .bold : .medium))
                            .foregroundColor(tint)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(isActive ? Theme.shellInk(scheme) : Color.clear)
                    )
                    .padding(.horizontal, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
        .background(Theme.shellBg(scheme))
    }
}

struct MachineConnectSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var machine: MachineManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if machine.discovered.isEmpty {
                        Text(machine.isMockMode ? "当前处于演示模式（设置里可关闭演示模式以连接真机）" : "正在扫描附近的温豆季 DATA / LITA…")
                            .font(.subheadline).foregroundColor(Theme.studioMuted(scheme))
                    }
                    ForEach(machine.discovered) { dev in
                        let resolved = machine.resolvedModel(for: dev)
                        HStack(spacing: 10) {
                            Button {
                                // 所见即所得：连接即确认当前行显示的机型，并按该机器 MAC/UUID 永久记住
                                machine.chooseModel(resolved.model, for: dev)
                                machine.connect(peripheralID: dev.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Theme.actionIdleBg(scheme))
                                        Image(resolved.model.heroImageAssetName)
                                            .resizable().scaledToFit()
                                            .padding(3)
                                    }
                                    .frame(width: 44, height: 44)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(dev.name.isEmpty ? resolved.model.displayName : dev.name)
                                            .font(.subheadline.weight(.medium)).foregroundColor(Theme.studioInk(scheme))
                                            .lineLimit(1)
                                        Text("RSSI \(dev.rssi) dBm · \(dev.shortID)")
                                            .font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                                        if resolved.isUncertain {
                                            Text("广播名未含型号，暂按 \(resolved.model.displayName)；连接后按固件核对，点右侧可指定")
                                                .font(.caption2).foregroundColor(.orange).lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)

                            Menu {
                                ForEach(WendougeeMachineModel.userSelectable, id: \.self) { m in
                                    Button {
                                        machine.chooseModel(m, for: dev)
                                    } label: {
                                        Label(m.pickerLabel, systemImage: m == resolved.model ? "checkmark" : "circle")
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(resolved.model.displayName)
                                        .font(.caption2.bold())
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 8, weight: .bold))
                                }
                                .foregroundColor(Theme.studioInk(scheme))
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .background(Theme.selectedSoft).clipShape(Capsule())
                            }
                        }
                    }
                } footer: {
                    Text("支持 DATA-S 与 LITA（BA / BR / LA / LR）直连，无需系统配对。部分机器广播名同为 WDG_Data_xxx 时，右侧胶囊可切换机型；点行连接即记住该机型，之后自动连接与首页图标都会按此机型显示。连接前请彻底退出官方 E-Bar / GeeFlow，蓝牙一对一独占。")
                }
            }
            .navigationTitle("连接咖啡机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { machine.stopScan(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("重新扫描") { machine.startScan(expanded: true) }
                }
            }
            .onAppear { machine.startScan(expanded: true) }
            .onDisappear { machine.stopScan() }
        }
    }
}

struct OnboardingView: View {
    var onDone: () -> Void
    @State private var acknowledged = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ZStack(alignment: .topLeading) {
                    RadialGradient(colors: [Color.white, Color(hex: 0xF2F2EF)], center: .center, startRadius: 8, endRadius: 160)
                    VStack(spacing: 0) {
                        HStack {
                            Text("DATA").font(.system(size: 11, weight: .bold)).foregroundColor(Theme.studioMuted(scheme))
                            Spacer()
                        }
                        Image("data_machine").resizable().scaledToFit().frame(maxHeight: 110)
                    }
                    .padding(12)
                }
                .frame(height: 150)
                .background(Theme.studioCard(scheme))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                Text("OpenDATA").font(.system(size: 32, weight: .bold)).foregroundColor(Theme.studioInk(scheme))
                Text("温豆季 DATA-S · Studio 极简界面").font(.subheadline).foregroundColor(Theme.studioMuted(scheme))

                VStack(alignment: .leading, spacing: 10) {
                    Label("DATA.AI 与 Open MCP 只能读取状态、生成提案，绝不直接启动机器。", systemImage: "sparkles")
                    Label("所有提案只在你打开原生编辑器并手动点「保存」后入库；下发咖啡机需你确认并校验回执。", systemImage: "hand.raised")
                    Label("萃取页底部导航锁定，红色「立即停止」键无需二次确认；离开萃取页后首页底部仍保留停止键。", systemImage: "exclamationmark.triangle")
                    Label("第三方协议依据公开开源社区整理，尚未在你的 DATA-S 真机全面验证，首次建议先跑演示模式或空载小水量测试。", systemImage: "checkmark.shield")
                }
                .font(.caption).foregroundColor(Theme.studioInk(scheme)).padding(14)
                .studioCardStyle(scheme: scheme, radius: 14)

                Toggle("我已了解安全边界与开源协议（GPL-2.0）说明", isOn: $acknowledged)
                    .font(.subheadline.bold()).tint(Theme.studioPrimary(scheme)).foregroundColor(Theme.studioInk(scheme))

                Button(action: onDone) {
                    Text("进入 App").font(.system(size: 18, weight: .bold))
                        .foregroundColor(acknowledged ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                        .frame(maxWidth: .infinity).frame(height: 54)
                        .background(acknowledged ? Theme.studioPrimary(scheme) : Theme.actionIdleBg(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!acknowledged)
            }
            .padding(20)
        }
        .background(Theme.studioPage(scheme))
    }
}

/// 仅关心目标页面与萃取大屏可见性的稳定宿主：
/// RootView 因机器遥测 / 直连秤高频刷新 body 时，只要导航与萃取会话未变就跳过整棵页面子树重算。
private struct RootPageContent: View, Equatable {
    @Binding var destination: OHDest
    let isExtractionVisible: Bool
    let extractionSessionID: UUID

    static func == (lhs: RootPageContent, rhs: RootPageContent) -> Bool {
        lhs.destination == rhs.destination
            && lhs.isExtractionVisible == rhs.isExtractionVisible
            && lhs.extractionSessionID == rhs.extractionSessionID
    }

    var body: some View {
        if isExtractionVisible {
            ExtractionRunningView()
                .id(extractionSessionID)
        } else {
            switch destination {
            case .home: HomeView(onSelectTab: { destination = $0 })
            case .curves: CurvesView()
            case .history: HistoryView()
            case .beans: BeansView()
            case .scale: ScaleView()
            case .grinder: GrinderView()
            case .settings: SettingsView()
            }
        }
    }
}
