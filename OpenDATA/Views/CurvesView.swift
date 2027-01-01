// Studio (xBloom-style) Curve Library & Detail ported from OpenHOYI CurveFragment.kt
// and CurveRecipePlanView.kt (STUDIO branch, GPL-2.0-only), adapted to DATA-S BrewProfile.
// Native editor & proposal inbox retained from previous version (only user manual save writes library).
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import OpenDATACore

private enum StudioCurveFilter: String, CaseIterable {
    case all = "全部"
    case dark = "深烘"
    case medium = "中烘"
    case light = "浅烘"
    case constant = "恒压"
    case preinfusion = "预浸闷蒸"
    case superBrew = "超萃"

    func matches(_ p: BrewProfile) -> Bool {
        let tag = p.roastTag
        switch self {
        case .all: return true
        case .dark: return tag.contains("深") && !tag.contains("中深")
        case .medium: return tag.contains("中")
        case .light: return tag.contains("浅")
        case .constant: return p.name.contains("恒压") || (p.stages.count == 1 && p.stages.first?.priority == .pressure)
        case .preinfusion: return p.name.contains("预浸") || p.name.contains("闷蒸") || p.name.contains("Bloom") || p.stages.contains(where: { $0.waitAfter >= 6 })
        case .superBrew: return tag.contains("超") || p.name.contains("超萃")
        }
    }
}

private enum StudioCurveSort: String, CaseIterable {
    case recent = "最近使用"
    case name = "名称排序"
    case usage = "使用次数"
    case custom = "我的曲线自定义顺序"
}

@MainActor private func curveCoverStyle(_ p: BrewProfile, model: AppModel) -> (Color, String) {
    let hasFlow = p.stages.contains(where: { $0.priority == .flow })
    if hasFlow { return (Theme.morandiSageGreen, "FLOW") }
    let isCustom = model.userProfiles.contains(where: { $0.id == p.id }) && !BrewProfile.presets.contains(where: { $0.id == p.id })
    if isCustom { return (Theme.morandiWarmOat, "CUSTOM") }
    if p.roastTag.contains("浅") { return (Theme.morandiSoftBlush, "PRESS") }
    if p.roastTag.contains("深") && !p.roastTag.contains("中深") { return (Theme.morandiWarmOat, "PRESS") }
    if p.roastTag.contains("中") { return (Theme.morandiDustyBlue, "PRESS") }
    if p.roastTag.contains("超") { return (Theme.morandiMistLavender, "PRESS") }
    // forSeed equivalent deterministic hash
    let hash = abs(p.id.uuidString.hashValue)
    let palette = Theme.morandiPalette
    return (palette[hash % palette.count], "PRESS")
}

private func curveCategoryLabel(_ p: BrewProfile) -> String {
    if p.roastTag.contains("浅") { return "浅烘" }
    if p.roastTag.contains("超") { return "超萃" }
    if p.roastTag.contains("深") && !p.roastTag.contains("中深") { return "深烘" }
    if p.roastTag.contains("中") { return "中烘" }
    return p.roastTag.isEmpty ? "其它" : p.roastTag
}

private func estimatedStageWaters(_ p: BrewProfile) -> [Double] {
    let durations = p.stages.map { Double(max(1, $0.duration)) }
    let sumD = durations.reduce(0, +)
    // For weight-ending profiles estimate target beverage mass ~= brew water passing through puck (~0.9 coefficient not assumed; use nominal target volume).
    let totalMl = p.finishKind == .volume ? p.finishValue : max(30, p.finishValue * 1.15)
    return durations.map { ($0 / sumD) * totalMl }
}

private func formatAmountMl(_ v: Double) -> String {
    let r = (v * 10).rounded() / 10
    if abs(r - r.rounded()) < 0.05 { return "\(Int(r.rounded())) mL" }
    return String(format: "%.1f mL", r)
}

private func curveRowSubtitle(_ p: BrewProfile) -> String {
    if p.usesRecordingCurve {
        let targetStr = p.finishKind == .weight ? "\(Int(p.finishValue))g" : "\(Int(p.finishValue))mL"
        return "无损手滑轨迹 · 原生连续曲线表 · 目标 \(targetStr)"
    }
    if p.stages.isEmpty { return p.roastTag.isEmpty ? "暂无阶段" : p.roastTag }
    var parts: [String] = []
    // Group consecutive stages by priority into "9.0→8.5 bar" chains
    var i = 0
    while i < p.stages.count {
        let pri = p.stages[i].priority
        var vals: [String] = []
        while i < p.stages.count, p.stages[i].priority == pri {
            let v = pri == .pressure ? p.stages[i].pressure : p.stages[i].flow
            vals.append(String(format: "%.1f", v))
            i += 1
        }
        parts.append(vals.joined(separator: "→") + (pri == .pressure ? " bar" : " mL/s"))
    }
    let targetStr = p.finishKind == .weight
        ? "\(String(format: "%.1f", p.finishValue).replacingOccurrences(of: ".0", with: ""))g"
        : "\(Int(p.finishValue))mL"
    parts.append(targetStr)
    return parts.joined(separator: " · ")
}

struct CurvesView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme

    @State private var searchText = ""
    @State private var filter: StudioCurveFilter = .all
    @State private var sortMode: StudioCurveSort = .recent
    @State private var customOnly = false
    @State private var showManageDialog = false
    @State private var curveNavPath = NavigationPath()
    @State private var showOrderEditor = false
    @State private var showPourOverSEQ = false
    @State private var machineReadResult: BrewProfile? = nil
    @State private var isReadingMachineSlot = false
    @State private var listWidth: CGFloat = 0
    @State private var showQRScanner = false
    @State private var qrShareProfile: BrewProfile? = nil
    @State private var didAutoOpenDemoDetail = false

    private func openPendingImportedCurveIfNeeded() {
        guard let id = model.curveDetailToOpenID else { return }
        guard model.allProfiles.contains(where: { $0.id == id }) else {
            model.curveDetailToOpenID = nil
            return
        }
        model.curveDetailToOpenID = nil
        pushCurveDetail(id)
    }

    private func pushCurveDetail(_ id: UUID) {
        guard model.allProfiles.contains(where: { $0.id == id }) else {
            model.showToast("这条曲线不在曲线库中")
            return
        }
        filter = .all
        customOnly = false
        searchText = ""
        var p = NavigationPath()
        p.append(id)
        curveNavPath = p
    }

    private var filteredProfiles: [BrewProfile] {
        var list = model.allProfiles.filter { filter.matches($0) }
        if customOnly {
            let userIDs = Set(model.userProfiles.map { $0.id })
            list = list.filter { userIDs.contains($0.id) }
        }
        if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            let q = searchText.lowercased()
            list = list.filter { $0.name.lowercased().contains(q) || $0.roastTag.lowercased().contains(q) || $0.notes.lowercased().contains(q) }
        }
        switch sortMode {
        case .recent:
            let order = model.settings.recentProfileIDs
            var rank: [String: Int] = [:]
            rank.reserveCapacity(order.count)
            for (i, id) in order.enumerated() where rank[id] == nil { rank[id] = i }
            list.sort { a, b in
                let ia = rank[a.id.uuidString] ?? 999
                let ib = rank[b.id.uuidString] ?? 999
                return ia == ib ? a.updatedAt > b.updatedAt : ia < ib
            }
        case .name:
            list.sort { $0.name.localizedCompare($1.name) == .orderedAscending }
        case .usage:
            let counts = model.profileUsageCountMap()
            list.sort { (counts[$0.id] ?? 0) > (counts[$1.id] ?? 0) }
        case .custom:
            let userIDs = Set(model.userProfiles.map { $0.id })
            let byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let orderedUser = model.userProfiles.compactMap { byID[$0.id] }
            let rest = list.filter { !userIDs.contains($0.id) }
            list = orderedUser + rest
        }
        return list
    }

    var body: some View {
        curvesNavigationRoot
    }

    private var curvesNavigationRoot: some View {
        NavigationStack(path: $curveNavPath) {
            curvesRootContent
                .navigationDestination(for: UUID.self) { id in
                    curvesDetailDestination(for: id)
                }
        }
        .confirmationDialog("曲线库管理", isPresented: $showManageDialog, titleVisibility: .visible) {
            manageDialogButtonsPrimary
            manageDialogButtonsSecondary
        }
        .sheet(isPresented: $showOrderEditor) { orderEditorSheetContent }
        .sheet(isPresented: $showPourOverSEQ) { pourOverSEQSheetContent }
        .sheet(isPresented: $showQRScanner) { qrScannerSheetContent }
        .sheet(item: $qrShareProfile) { item in qrShareSheetContent(for: item) }
        .onAppear { handleCurvesAppear() }
        .onChange(of: model.curveDetailToOpenID) { _ in openPendingImportedCurveIfNeeded() }
        .alert("从机身读取到曲线", isPresented: machineReadAlertBinding) {
            machineReadAlertButtons
        } message: {
            machineReadAlertMessage
        }
    }

    private var curvesRootContent: some View {
        let rows = filteredProfiles
        let usageCounts = model.profileUsageCountMap()
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                searchToolsRow
                filterBar.padding(.top, 8)
            }
            .padding(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

            ScrollView {
                if listWidth >= 620 {
                    curvesWideGrid(rows: rows, usageCounts: usageCounts)
                } else {
                    curvesCompactList(rows: rows, usageCounts: usageCounts)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                GeometryReader { g in
                    Color.clear
                        .onAppear { listWidth = g.size.width }
                        .onChange(of: g.size.width) { w in listWidth = w }
                }
            )
        }
        .background(Theme.studioPage(scheme))
        .navigationBarHidden(true)
    }

    private func curvesWideGrid(rows: [BrewProfile], usageCounts: [UUID: Int]) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: listWidth >= 980 ? 3 : 2),
            spacing: 8
        ) {
            if rows.isEmpty {
                curvesEmptyLabel
            } else {
                ForEach(rows) { p in
                    Button {
                        pushCurveDetail(p.id)
                    } label: {
                        curveRow(p, usageCount: usageCounts[p.id] ?? 0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("curve_row_\(p.id.uuidString)")
                }
            }
        }
        .padding(EdgeInsets(top: 4, leading: 16, bottom: 24, trailing: 16))
    }

    private func curvesCompactList(rows: [BrewProfile], usageCounts: [UUID: Int]) -> some View {
        LazyVStack(spacing: 4) {
            if rows.isEmpty {
                curvesEmptyLabel
            } else {
                ForEach(rows) { p in
                    Button {
                        pushCurveDetail(p.id)
                    } label: {
                        curveRow(p, usageCount: usageCounts[p.id] ?? 0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("curve_row_\(p.id.uuidString)")
                }
            }
        }
        .padding(EdgeInsets(top: 4, leading: 16, bottom: 24, trailing: 16))
    }

    private var curvesEmptyLabel: some View {
        Text("没有符合条件的曲线")
            .font(.subheadline)
            .foregroundColor(Theme.studioMuted(scheme))
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func curvesDetailDestination(for id: UUID) -> some View {
        if let p = model.allProfiles.first(where: { $0.id == id }) {
            CurveDetailView(profile: p, onBack: { curveNavPath = NavigationPath() })
        } else {
            VStack(spacing: 14) {
                Text("这条曲线不在当前列表中").font(.headline)
                Button("返回曲线列表") { curveNavPath = NavigationPath() }
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.studioPage(scheme))
        }
    }

    private var manageDialogButtonsPrimary: some View {
        Group {
            Button("新建本地曲线") { openNewProfile() }
            Button("调整我的曲线顺序（自定义排序）") { showOrderEditor = true }
            Button("扫码导入曲线（相机扫码 / 相册识码）") { showQRScanner = true }
            Button("导入曲线 JSON（选文件 / 粘贴）") {
                model.presentCurveImport(text: "", sourceLabel: "曲线库导入")
            }
        }
    }

    private var manageDialogButtonsSecondary: some View {
        Group {
            Button("手冲 SEQ 编排与 xBloom 导入") { showPourOverSEQ = true }
            Button(isReadingMachineSlot ? "正在读取机身曲线…" : "从机身工作槽读取曲线（2048）") { readFromMachineSlot(isBinding: false) }
            Button("从机身绑定槽读取曲线（2560）") { readFromMachineSlot(isBinding: true) }
            Button("待确认提案收件箱") { model.inboxSheetPresented = true }
            Button("取消", role: .cancel) {}
        }
    }

    private var orderEditorSheetContent: some View {
        UserProfileOrderSheet()
    }

    private var pourOverSEQSheetContent: some View {
        PourOverSEQView().environmentObject(model)
    }

    private var qrScannerSheetContent: some View {
        CurveQRScannerSheet(onResult: { raw in
            model.presentCurveImport(text: raw, sourceLabel: "扫码 / 相册二维码导入")
        })
        .environmentObject(model)
    }

    private func qrShareSheetContent(for item: BrewProfile) -> some View {
        CurveQRShareSheet(profile: item).environmentObject(model)
    }

    private func handleCurvesAppear() {
        openPendingImportedCurveIfNeeded()
        #if DEBUG
        if CommandLine.arguments.contains("-DuoDemoQRShare"), qrShareProfile == nil {
            qrShareProfile = model.allProfiles.first
        }
        if CommandLine.arguments.contains("-DuiCurveDetail"), !didAutoOpenDemoDetail, let first = model.allProfiles.first {
            didAutoOpenDemoDetail = true
            pushCurveDetail(first.id)
        }
        #endif
    }

    private var machineReadAlertBinding: Binding<Bool> {
        Binding(get: { machineReadResult != nil }, set: { if !$0 { machineReadResult = nil } })
    }

    private var machineReadAlertButtons: some View {
        Group {
            Button("取消", role: .cancel) { machineReadResult = nil }
            Button("导入到我的曲线库") { importMachineReadCurve() }
        }
    }

    private func importMachineReadCurve() {
        if let p = machineReadResult {
            var saveP = p
            saveP.id = UUID()
            model.saveUserProfile(saveP, select: true)
            model.showToast("已从机身导入「\(saveP.name)」并选中")
        }
        machineReadResultReset()
    }

    private func machineReadResultReset() {
        machineReadResult = nil
    }

    private var machineReadAlertMessage: some View {
        Text(machineReadAlertSummaryText)
    }

    private var machineReadAlertSummaryText: String {
        guard let p = machineReadResult else { return "" }
        let curveKind = p.usesRecordingCurve ? "原生 128 点连续自由曲线表（轨迹平滑插值复刻）" : "\(p.stages.count) 段分段曲线"
        let unit = p.finishKind == .weight ? "g" : "mL"
        let targetVal = Int(p.finishValue)
        return "\(p.name)\n\(curveKind)\n水温 \(p.brewTempC)°C · 目标 \(targetVal)\(unit)\n点击「导入到我的曲线库」后保存，不会自动覆盖原有曲线。"
    }

    // MARK: searchTools + iconOnly actions
    private var searchToolsRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(Theme.studioMuted(scheme))
                    .frame(width: 24, height: 24)
                TextField("搜索曲线", text: $searchText)
                    .font(.system(size: 16))
                    .foregroundColor(Theme.studioInk(scheme))
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
            .background(Theme.studioCard(scheme))
            .clipShape(Capsule())
            .frame(maxWidth: .infinity)

            // iconOnly new (plus)
            Button { openNewProfile() } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundColor(Theme.studioInk(scheme))
                    .frame(width: 48, height: 48)
                    .background(Theme.studioCard(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            // iconOnly AI spark
            Button { model.presentAIChat() } label: {
                StudioGlyph(kind: "spark", color: Theme.studioInk(scheme)).frame(width: 24, height: 24)
                    .frame(width: 48, height: 48)
                    .background(Theme.studioCard(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            // iconOnly manage (sliders)
            Button { showManageDialog = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundColor(Theme.studioInk(scheme))
                    .frame(width: 48, height: 48)
                    .background(Theme.studioCard(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            filterCategoryScroll
            qrScanEntryButton
            sortFilterMenu
        }
    }

    private var filterCategoryScroll: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(StudioCurveFilter.allCases, id: \.self) { f in
                    filterPill(for: f)
                }
            }
        }
    }

    private func filterPill(for f: StudioCurveFilter) -> some View {
        let chosen = filter == f
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { filter = f }
        } label: {
            Text(f.rawValue)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(chosen ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                .padding(.horizontal, 14)
                .frame(minHeight: 38)
                .background(chosen ? Theme.studioPrimary(scheme) : Theme.studioCard(scheme))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var qrScanEntryButton: some View {
        Button { showQRScanner = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 13, weight: .semibold))
                Text("扫码导入")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundColor(Theme.studioOnPrimary(scheme))
            .padding(.horizontal, 10)
            .frame(minHeight: 38)
            .background(Theme.studioPrimary(scheme))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("扫码导入曲线")
    }

    private var sortFilterMenuLabelText: String {
        (customOnly ? "我的 · " : "") + sortMode.rawValue + " ▾"
    }

    private var sortFilterMenu: some View {
        Menu {
            sortOrderSection
            scopeFilterSection
        } label: {
            sortFilterMenuLabel
        }
        .accessibilityLabel("曲线筛选与排序菜单")
    }

    private var sortOrderSection: some View {
        Section("排序方式") {
            ForEach(StudioCurveSort.allCases, id: \.self) { s in
                Button {
                    sortMode = s
                } label: {
                    menuOptionLabel(title: s.rawValue, selected: sortMode == s)
                }
            }
        }
    }

    private var scopeFilterSection: some View {
        Section("范围筛选") {
            Button {
                customOnly = false
            } label: {
                menuOptionLabel(title: "全部曲线", selected: !customOnly)
            }
            Button {
                customOnly = true
            } label: {
                menuOptionLabel(title: "仅看我的曲线", selected: customOnly)
            }
        }
    }

    @ViewBuilder
    private func menuOptionLabel(title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private var sortFilterMenuLabel: some View {
        Text(sortFilterMenuLabelText)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(Theme.studioInk(scheme))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minHeight: 38)
            .background(Theme.studioCard(scheme))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }

    // MARK: Studio list row (cover 50x50 left + marginEnd 12, words weight 1, chevron 16 right)
    private func curveRow(_ p: BrewProfile, usageCount: Int? = nil) -> some View {
        let usage = usageCount ?? model.profileUsageCount(p.id)
        let cs = curveCoverStyle(p, model: model)
        return HStack(alignment: .center, spacing: 0) {
            MorandiCoverBadgeView(color: cs.0, tag: cs.1, count: "\(max(p.stages.count, 1))", cornerRadius: 12, size: 50)
                .padding(.trailing, 12)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 8) {
                    Text(p.name)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(Theme.studioInk(scheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if usage > 0 {
                        Text("使用 \(usage) 次")
                            .font(.system(size: 12))
                            .foregroundColor(Theme.studioMuted(scheme))
                            .lineLimit(1)
                    }
                }
                Text(curveRowSubtitle(p))
                    .font(.system(size: 14))
                    .foregroundColor(Theme.studioMuted(scheme))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Theme.studioMuted(scheme))
                .frame(width: 16, height: 16)
                .padding(.leading, 8)
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        .frame(minHeight: 68)
        .contentShape(Rectangle())
        .contextMenu {
            Button { qrShareProfile = p } label: {
                Label("二维码分享卡片", systemImage: "qrcode")
            }
            if let shareURL = model.cachedProfileShareURL(p) {
                ShareLink(item: shareURL) {
                    Label("分享曲线 JSON", systemImage: "square.and.arrow.up")
                }
            }
            Button {
                model.editorLaunch = EditorLaunch(profile: p)
            } label: {
                Label("编辑曲线参数", systemImage: "square.and.pencil")
            }
            Button {
                model.toggleFavorite(p.id)
            } label: {
                Label(model.isFavorite(p.id) ? "取消收藏" : "收藏曲线", systemImage: model.isFavorite(p.id) ? "star.slash" : "star")
            }
        }
    }

    private func readFromMachineSlot(isBinding: Bool) {
        guard model.machine.isConnected || model.machine.isMockMode else {
            model.showToast("请先连接咖啡机（或开启演示模式）后再从机身读取曲线")
            return
        }
        guard !isReadingMachineSlot else {
            model.showToast("正在读取机身曲线，请稍候…")
            return
        }
        isReadingMachineSlot = true
        model.showToast("正在从机身\(isBinding ? "绑定槽" : "工作槽")读取曲线，请稍候…")
        Task { @MainActor in
            defer { isReadingMachineSlot = false }
            do {
                let p = try await model.machine.readProfileFromMachine(isBinding: isBinding)
                machineReadResult = p
            } catch {
                model.showToast("从机身读取曲线失败：\(error.localizedDescription)")
            }
        }
    }

    private func openNewProfile() {
        let supportsFlow = model.machine.capabilities.supportsFlowControl
        let blank = BrewProfile(
            id: UUID(), name: "新建曲线", notes: "", roastTag: "自定义", brewTempC: 92,
            finishKind: .weight, finishValue: 36,
            stages: [
                BrewStage(label: "预浸", duration: 8, priority: supportsFlow ? .flow : .pressure, pressure: supportsFlow ? 0 : 3.0, flow: supportsFlow ? 3.0 : 0, waitAfter: 0),
                BrewStage(label: "萃取", duration: 22, priority: .pressure, pressure: 8.0, flow: 0, waitAfter: 0),
            ],
            isAI: false
        )
        model.editorLaunch = EditorLaunch(profile: blank)
    }
}

// MARK: - Studio Curve Detail (CurveRecipePlanView STUDIO branch)
struct CurveDetailView: View {
    let profile: BrewProfile
    var onBack: (() -> Void)? = nil

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    private var machine: MachineManager { model.machine }
    @Environment(\.colorScheme) private var scheme
    @State private var planExpanded = true
    @State private var showBindConfirm = false
    @State private var previewFocus: CurveMetric = .pressure
    @State private var showQRShareSheet = false
    @State private var editingStageIndex: Int? = nil
    @State private var showPressureConvertAlert = false
    @State private var localOverride: BrewProfile? = nil

    private var liveProfile: BrewProfile {
        localOverride ?? model.allProfiles.first(where: { $0.id == profile.id }) ?? profile
    }

    var body: some View {
        let p = liveProfile
        let waters = estimatedStageWaters(p)
        let cs = curveCoverStyle(p, model: model)
        let isPreset = BrewProfile.presets.contains(where: { $0.id == p.id })

        VStack(spacing: 0) {
            detailTopBar(p)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Hero (bottomMargin 12)
                    MorandiRecipeHeroView(
                        color: cs.0,
                        eyebrow: (machine.capabilities.supportsFlowControl || cs.1 != "FLOW") ? cs.1 : "PRESS",
                        title: p.name,
                        summary: heroSummary(p, waters: waters),
                        stageCount: max(p.stages.count, 1)
                    )
                    .padding(.bottom, 12)

                    // SpecStrip order: 设定温度 / 总水量上限 / 阶段数 / 目标杯重 (bottomMargin 14)
                    StudioSpecStripView(items: [
                        ("设定温度", "\(p.brewTempC) °C"),
                        ("总水量上限", formatAmountMl(totalWaterMl(p, waters: waters))),
                        ("阶段数", "\(p.stages.count)"),
                        ("目标杯重", p.finishKind == .weight ? String(format: "%.1f g", p.finishValue) : "不使用"),
                    ])
                    .padding(.bottom, 14)

                    // Bar graph (bottomMargin 16)
                    if !p.stages.isEmpty {
                        let maxTarget = p.stages.map { ($0.priority == .flow && machine.capabilities.supportsFlowControl) ? $0.flow : $0.pressure }.max() ?? 1.0
                        let denom = max(maxTarget, 0.1)
                        StudioStageBarGraphView(stages: p.stages.enumerated().map { idx, st in
                            let isFlowStage = st.priority == .flow && machine.capabilities.supportsFlowControl
                            let val = isFlowStage ? st.flow : st.pressure
                            let unit = isFlowStage ? "mL/s" : "bar"
                            return StudioStageBarItem(
                                id: idx,
                                topLabel: String(format: "%.1f %@", val, unit),
                                fraction: val / denom,
                                waterLabel: formatAmountMl(waters.indices.contains(idx) ? waters[idx] : 0),
                                footLabel: String(format: "#%02d", idx + 1)
                            )
                        })
                        .padding(.bottom, 16)
                    }

                    // Collapsible 萃取方案 (collapsed by default)
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { planExpanded.toggle() }
                    } label: {
                        HStack {
                            Text("萃取方案")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundColor(Theme.studioInk(scheme))
                            Spacer()
                            Text(planExpanded ? "收起详情  ▴" : "展开详情  ▾")
                                .font(.system(size: 14))
                                .foregroundColor(Theme.studioMuted(scheme))
                        }
                        .padding(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .studioCardStyle(scheme: scheme, radius: 14)

                    if planExpanded {
                        planBody(p, waters: waters)
                            .padding(.top, 8)
                    }

                    // 执行方式标识（原生分段 / App 托管限幅 / 原生混合忽略限幅）
                    if let badge = DualCurveRouter.executionBadge(DualCurveRouter.plan(for: p, supportsFlowControl: machine.capabilities.supportsFlowControl, supportsLiveFreeSession: machine.supportsLiveFreeSession), supportsLiveFreeSession: machine.supportsLiveFreeSession, hasStageWeights: p.hasStageWeightLimits, hasZeroDurationStage: p.stages.contains { $0.duration <= 0 }) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "slider.horizontal.3").font(.system(size: 14, weight: .semibold))
                                .foregroundColor(badgeColor(for: badge.text))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(badge.text).font(.system(size: 13, weight: .bold)).foregroundColor(Theme.studioInk(scheme))
                                Text(badge.detail).font(.system(size: 11.5)).foregroundColor(Theme.studioMuted(scheme)).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(badgeColor(for: badge.text).opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.top, 14)
                    }

                    // Real time-axis target curve preview (matches live workbench style)
                    ProfileTargetTimelineCard(profile: p, focusMetric: $previewFocus, pressureOnly: !machine.capabilities.supportsFlowControl)
                        .equatable()
                        .padding(.top, 14)
                        .padding(.bottom, 16)

                    Text(profileFootnote(p))
                        .font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                        .padding(.bottom, 20)
                }
                .padding(EdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 16))
            }
            .background(Theme.studioPage(scheme))

            // Bottom CTA bar: 绑定机身按键 + 使用此曲线
            VStack(spacing: 0) {
                Rectangle().fill(Theme.studioBorder(scheme)).frame(height: 1)
                if let blocker = machine.capabilities.profileBlocker(p) {
                    Text(blocker)
                        .font(.caption2).foregroundColor(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.top, 8)
                }
                HStack(spacing: 10) {
                    let bindBlockedByLimit = DualCurveRouter.plan(for: p, supportsFlowControl: machine.capabilities.supportsFlowControl, supportsLiveFreeSession: machine.supportsLiveFreeSession).usesHostExecution
                    Button {
                        if bindBlockedByLimit {
                            model.showToast("含限幅曲线需 App 实时托管控制，不能离线绑定机身按键（机身按键只执行机身段表、不含限幅）。请点「使用此曲线」由 App 启动，或将各段限幅值清零后再绑键。")
                        } else {
                            showBindConfirm = true
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "button.programmable").font(.system(size: 13))
                            Text("绑定机身键").font(.system(size: 14, weight: .medium))
                        }
                        .foregroundColor(Theme.studioInk(scheme))
                        .frame(height: 50)
                        .padding(.horizontal, 14)
                        .background(Theme.studioCard(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.studioBorder(scheme)))
                    }
                    Button {
                        if machine.capabilities.profileBlocker(p) != nil {
                            showPressureConvertAlert = true
                        } else {
                            model.openExtraction(profile: p)
                        }
                    } label: {
                        Text("使用此曲线")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(Theme.studioOnPrimary(scheme))
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(Theme.studioPrimary(scheme))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("detail_use_curve_btn")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(Theme.shellBg(scheme))
            .onAppear {
                if !machine.capabilities.supportsFlowControl { previewFocus = .pressure }
            }
            .onChange(of: machine.capabilities.supportsFlowControl) { ok in
                if !ok { previewFocus = .pressure }
            }
            .confirmationDialog("绑定到机身冲煮物理按键？", isPresented: $showBindConfirm, titleVisibility: .visible) {
                Button("确认绑定「\(p.name)」") {
                    model.runAsyncAction("绑定曲线到机身按键", successText: "已绑定「\(p.name)」，按机身冲煮键即可直接运行") {
                        try await machine.bindProfileToShortcut(p)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("\(machine.machineModel.displayName) 仅支持一条曲线绑定到机身冲煮按键（出厂默认 Constant Pressure）。绑定后按机身物理键即可离线启动该曲线。\(machine.capabilities.supportsFlowControl ? "" : "当前单泵机型不支持绑定流量优先曲线。")")
            }
            .onAppear {
                if !machine.capabilities.supportsFlowControl { previewFocus = .pressure }
                else if p.stages.contains(where: { $0.priority == .pressure }) { previewFocus = .pressure } else { previewFocus = .flow }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 14) {
                    Button { showQRShareSheet = true } label: {
                        Image(systemName: "qrcode")
                            .font(.system(size: 16.5, weight: .medium))
                            .foregroundColor(Theme.studioInk(scheme))
                    }
                    .accessibilityLabel("二维码分享曲线")
                    Button { model.toggleFavorite(p.id) } label: {
                        Image(systemName: model.isFavorite(p.id) ? "star.fill" : "star")
                            .font(.system(size: 17))
                            .foregroundColor(Theme.studioInk(scheme))
                    }
                    Button {
                        model.editorLaunch = EditorLaunch(profile: p)
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 16.5, weight: .medium))
                            .foregroundColor(Theme.studioInk(scheme))
                    }
                    .accessibilityLabel(isPreset ? "另存参数草稿" : "编辑草稿")
                }
            }
        }
        .sheet(isPresented: $showQRShareSheet) {
            CurveQRShareSheet(profile: liveProfile).environmentObject(model)
        }
        .sheet(isPresented: Binding(
            get: { editingStageIndex != nil },
            set: { if !$0 { editingStageIndex = nil } }
        )) {
            if let idx = editingStageIndex, liveProfile.stages.indices.contains(idx) {
                StageQuickEditSheet(profile: liveProfile, stageIndex: idx) { updated in
                    localOverride = updated
                }
                .environmentObject(model)
            }
        }
        .confirmationDialog("当前机型需转换后运行", isPresented: $showPressureConvertAlert, titleVisibility: .visible) {
            Button("转为压力版副本并使用") {
                var cp = SinglePumpVisibilityPolicy.pressureOnlyDraft(liveProfile)
                cp.id = UUID()
                cp.name = liveProfile.name + "（压力版）"
                cp.advanced = nil
                cp.updatedAt = Date()
                model.saveUserProfile(cp, select: true)
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    model.openExtraction(profile: cp)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(machine.capabilities.profileBlocker(liveProfile) ?? "当前曲线含流量主控段，单泵机型可一键转为压力主控副本运行。")
        }
    }

    private func detailTopBar(_ p: BrewProfile) -> some View {
        HStack(spacing: 8) {
            Button { if let onBack = onBack { onBack() } else { dismiss() } } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left").font(.system(size: 14, weight: .bold))
                    Text("曲线库").font(.system(size: 14, weight: .medium))
                }
                .foregroundColor(Theme.studioInk(scheme))
                .padding(.horizontal, 12).frame(minHeight: 40)
                .background(Theme.studioCard(scheme))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail_back_btn")

            Spacer(minLength: 4)

            Button { showQRShareSheet = true } label: {
                Label("分享", systemImage: "square.and.arrow.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.studioInk(scheme))
                    .padding(.horizontal, 11).frame(minHeight: 40)
                    .background(Theme.studioCard(scheme))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail_share_btn")

            Button {
                model.editorLaunch = EditorLaunch(profile: p)
            } label: {
                Label("编辑", systemImage: "square.and.pencil")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.studioOnPrimary(scheme))
                    .padding(.horizontal, 11).frame(minHeight: 40)
                    .background(Theme.studioPrimary(scheme))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail_edit_btn")

            Button { model.toggleFavorite(p.id) } label: {
                Image(systemName: model.isFavorite(p.id) ? "star.fill" : "star")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(model.isFavorite(p.id) ? .orange : Theme.studioInk(scheme))
                    .frame(width: 40, height: 40)
                    .background(Theme.studioCard(scheme))
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Theme.studioBorder(scheme), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收藏曲线")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Theme.studioPage(scheme))
    }

    private func heroSummary(_ p: BrewProfile, waters: [Double]) -> String {
        let isLocalCustom = model.userProfiles.contains(where: { $0.id == p.id }) && !BrewProfile.presets.contains(where: { $0.id == p.id })
        var parts: [String] = [isLocalCustom ? "本地草稿" : curveCategoryLabel(p)]
        parts.append(formatAmountMl(totalWaterMl(p, waters: waters)))
        if p.finishKind == .weight {
            parts.append(String(format: "%.1f g", p.finishValue))
        }
        return parts.joined(separator: " · ")
    }

    private func totalWaterMl(_ p: BrewProfile, waters: [Double]) -> Double {
        waters.reduce(0, +)
    }

    private func planBody(_ p: BrewProfile, waters: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stride(from: 0, to: p.stages.count, by: 2)), id: \.self) { rowStart in
                HStack(alignment: .top, spacing: 12) {
                    stageCard(p, idx: rowStart, water: waters.indices.contains(rowStart) ? waters[rowStart] : 0)
                    if rowStart + 1 < p.stages.count {
                        stageCard(p, idx: rowStart + 1, water: waters.indices.contains(rowStart + 1) ? waters[rowStart + 1] : 0)
                    } else {
                        Color.clear.frame(maxWidth: .infinity, minHeight: 1)
                    }
                }
                .padding(.top, 8)
            }

            Text("水量分配")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Theme.studioMuted(scheme))
                .padding(.top, 16)
            Text("合计 \(formatAmountMl(waters.reduce(0, +)))")
                .font(.system(size: 14))
                .foregroundColor(Theme.studioInk(scheme))
                .padding(.top, 4)

            // Water allocation stacked bar
            let total = max(0.1, waters.reduce(0, +))
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(Array(p.stages.enumerated()), id: \.offset) { idx, st in
                        let w = waters.indices.contains(idx) ? waters[idx] : 0
                        Rectangle()
                            .fill(st.priority == .flow ? Color(hex: 0x087A78) : Color(hex: 0x176BD1))
                            .frame(width: max(0, (geo.size.width - CGFloat(p.stages.count - 1)) * CGFloat(w / total)))
                    }
                }
            }
            .frame(height: 10)
            .padding(.top, 8)
        }
    }

    private func badgeColor(for text: String) -> Color {
        text.contains("忽略") ? Color.orange : Theme.pressureBlue
    }

    private func profileFootnote(_ p: BrewProfile) -> String {
        if !machine.capabilities.supportsFlowControl {
            return "单泵机型仅按压力主控曲线执行：机身按各段压力目标运行，到达目标泵水量自动停泵；按液重时由 App 结合电子秤保护停泵。长虚线为压力目标。"
        }
        let plan = DualCurveRouter.plan(for: p, supportsFlowControl: machine.capabilities.supportsFlowControl, supportsLiveFreeSession: machine.supportsLiveFreeSession)
        switch plan {
        case .hostLimited:
            return "点线为限幅上限，长虚线为主目标。含限幅曲线由 App 实时托管（需保持蓝牙连接、不切调节器连续控制），请点下方「使用此曲线」启动；不能离线绑定机身物理按键。"
        case .nativeMixedLimitsIgnored:
            if !machine.supportsLiveFreeSession { return "LITA 按机身原生分段曲线目标自动执行（压力段与流量段由机身固件逐段切换），App 实时限幅不介入。" }
            return "当前各段主控方向混杂（既有压力主控又有流量主控），点线限幅不会参与运行：机身原生按段自动切换压力/流量调节器，非主控段忽略非主控数值。若想全杯限幅生效，请把各段主控方向统一。"
        case .nativeSingle:
            return "机身原生按泵水量（mL）到达目标自动停泵；按液重模式需连电子秤由 App 辅助保护。实线为开泵后的真实采样，虚线为目标。"
        }
    }

    private func stageCard(_ p: BrewProfile, idx: Int, water: Double) -> some View {
        let st = p.stages[idx]
        let isFlow = st.priority == .flow && machine.capabilities.supportsFlowControl
        let accentColor = isFlow ? Color(hex: 0x087A78) : Color(hex: 0x176BD1)
        let value = isFlow ? st.flow : st.pressure
        let unit = isFlow ? "mL/s" : "bar"

        return Button {
            editingStageIndex = idx
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(format: "%02d  ", idx + 1) + (isFlow ? "流量控制" : "压力控制") + (st.limitShortBadgeText != nil && machine.capabilities.supportsFlowControl ? (isFlow ? "·限压" : "·限流") : ""))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(accentColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    Text(String(format: "%.1f", value))
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(Theme.studioInk(scheme))
                    Text(unit).font(.system(size: 14)).foregroundColor(accentColor)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Theme.studioMuted(scheme))
                }
                Text("阶段注水量  \(formatAmountMl(water))")
                    .font(.system(size: 13))
                    .foregroundColor(accentColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text((st.effectiveStageWeightG.map { String(format: "液重 %.0fg / %ds", $0, st.duration) } ?? "运行 \(Int(st.duration))s") + (st.waitAfter > 0 ? " · 浸泡 \(Int(st.waitAfter))s" : ""))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.studioMuted(scheme))
                Text("点击调整此段")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Theme.studioMuted(scheme))
            }
            .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioCardStyle(scheme: scheme, radius: 14)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("detail_stage_card_\(idx)")
    }
}

struct StageQuickEditSheet: View {
    let profile: BrewProfile
    let stageIndex: Int
    let onSaved: (BrewProfile) -> Void

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var label: String
    @State private var isFlow: Bool
    @State private var pressure: Double
    @State private var flow: Double
    @State private var duration: Double
    @State private var waitAfter: Double
    @State private var errors: [String] = []

    init(profile: BrewProfile, stageIndex: Int, onSaved: @escaping (BrewProfile) -> Void) {
        self.profile = profile
        self.stageIndex = stageIndex
        self.onSaved = onSaved
        let st = profile.stages[stageIndex]
        _label = State(initialValue: st.label)
        _isFlow = State(initialValue: st.priority == .flow)
        _pressure = State(initialValue: max(0.5, st.pressure > 0 ? st.pressure : 8.0))
        _flow = State(initialValue: max(0.5, st.flow > 0 ? st.flow : 3.0))
        _duration = State(initialValue: Double(max(1, st.duration)))
        _waitAfter = State(initialValue: Double(st.waitAfter))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("第 \(stageIndex + 1) 段参数") {
                    TextField("阶段名称", text: $label)
                    if model.machine.capabilities.supportsFlowControl {
                        Picker("主控维度", selection: $isFlow) {
                            Text("压力主控").tag(false)
                            Text("流量主控").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    if isFlow {
                        VStack(alignment: .leading) {
                            Text(String(format: "目标流量：%.1f mL/s", flow))
                            Slider(value: $flow, in: 1.0...10.0, step: 0.1)
                        }
                        VStack(alignment: .leading) {
                            Text(String(format: "限压参考：%.1f bar", pressure))
                            Slider(value: $pressure, in: 0.0...12.0, step: 0.5)
                        }
                    } else {
                        VStack(alignment: .leading) {
                            Text(String(format: "目标压力：%.1f bar", pressure))
                            Slider(value: $pressure, in: 0.5...12.0, step: 0.1)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("运行时间：\(Int(duration)) 秒")
                        Slider(value: $duration, in: 1...120, step: 1)
                    }
                    if stageIndex < profile.stages.count - 1 {
                        VStack(alignment: .leading) {
                            Text("段后浸泡等待：\(Int(waitAfter)) 秒")
                            Slider(value: $waitAfter, in: 0...60, step: 1)
                        }
                    }
                }
                if !errors.isEmpty {
                    Section {
                        ForEach(errors, id: \.self) { e in
                            Text("· " + e).font(.caption).foregroundStyle(.red)
                        }
                    }
                }
                Section {
                    Button("保存此段参数") { saveStage() }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("调整第 \(stageIndex + 1) 段")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func saveStage() {
        guard profile.stages.indices.contains(stageIndex) else { return }
        var updated = profile
        var st = profile.stages[stageIndex]
        st.label = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "阶段 \(stageIndex + 1)" : label
        if isFlow && model.machine.capabilities.supportsFlowControl {
            st.priority = .flow
            st.flow = flow
            st.pressure = pressure
        } else {
            st.priority = .pressure
            st.pressure = pressure
            st.flow = model.machine.capabilities.supportsFlowControl ? st.flow : 0
        }
        st.duration = Int(duration.rounded())
        st.waitAfter = stageIndex < profile.stages.count - 1 ? Int(waitAfter.rounded()) : 0
        updated.stages[stageIndex] = st
        updated.advanced = nil
        updated.updatedAt = Date()
        if BrewProfile.presets.contains(where: { $0.id == updated.id }) || updated.isAI == false && model.userProfiles.contains(where: { $0.id == updated.id }) == false {
            updated.id = UUID()
            if !updated.name.contains("（调）") { updated.name = updated.name + "（调）" }
        }
        let errs = ProfileCompiler.validationErrors(updated, maxPressure: max(10.0, model.settings.maxAutoPressure), maxFlow: 10.0)
        if !errs.isEmpty {
            errors = errs
            return
        }
        model.saveUserProfile(updated, select: true)
        onSaved(updated)
        model.showToast("已保存第 \(stageIndex + 1) 段参数")
        dismiss()
    }
}

struct ProfileEditorView: View, Equatable {
    var launch: EditorLaunch

    static func == (lhs: ProfileEditorView, rhs: ProfileEditorView) -> Bool {
        lhs.launch == rhs.launch
    }

    @EnvironmentObject private var model: AppModel
    private var machine: MachineManager { model.machine }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var draft: BrewProfile
    @State private var saved = false
    @State private var saveErrors: [String] = []
    @State private var uploadStatus = ""

    init(launch: EditorLaunch) {
        self.launch = launch
        var initial = launch.profile
        if let adv = initial.advanced {
            let compiled = adv.compiledStages()
            if !compiled.isEmpty { initial.stages = compiled }
            initial.advanced = nil
            initial.recording = nil
            if !initial.stages.isEmpty { initial.stages[initial.stages.count - 1].waitAfter = 0 }
        }
        _draft = State(initialValue: initial)
    }

    private var accent: OHThemeKey { OHThemeKey.fromStored(model.settings.accentName) }
    private var isPresetSource: Bool { BrewProfile.presets.contains(where: { $0.id == draft.id }) }
    private var draftHasRecording: Bool { draft.usesRecordingCurve }

    private var draftExecPlan: CurveExecutionPlan {
        DualCurveRouter.plan(for: draft, supportsFlowControl: machine.capabilities.supportsFlowControl, supportsLiveFreeSession: machine.supportsLiveFreeSession)
    }

    private var pressurePreviewDraft: BrewProfile {
        machine.capabilities.supportsFlowControl ? draft : SinglePumpVisibilityPolicy.pressureOnlyDraft(draft)
    }

    private var availableTemplatePresets: [BrewProfile] {
        SinglePumpVisibilityPolicy.visibleProfiles(BrewProfile.presets, supportsFlowControl: machine.capabilities.supportsFlowControl)
    }

    private var editorCurvePreview: some View {
        let supportsFlow = machine.capabilities.supportsFlowControl
        let focus: CurveMetric = supportsFlow ? (draft.stages.contains(where: { $0.priority == .flow }) ? .flow : .pressure) : .pressure
        let planForNote: CurveExecutionPlan = supportsFlow ? draftExecPlan : .nativeSingle
        return VStack(alignment: .leading, spacing: 8) {
            ProfileTargetTimelineCard(profile: pressurePreviewDraft, focusMetric: .constant(focus), pressureOnly: !supportsFlow)
                    .equatable()
            Text(supportsFlow
                 ? "虚线为主目标，短点线为限幅上限。每段两个滑块都可调：非主控值 > 0 即设为该段限幅，保持 0 为不限。"
                 : "虚线为压力目标曲线。单泵机型只保留压力主控，按段调整压力（bar）与运行时间。")
                .font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            switch planForNote {
            case .nativeSingle:
                Label(supportsFlow ? "纯单目标曲线：直接下发机身或绑机身按键离线运行。" : "纯压力曲线：可直接下发机身或绑定机身按键运行。",
                      systemImage: "checkmark.circle.fill")
                    .font(.caption2).foregroundStyle(Theme.readyGreen).fixedSize(horizontal: false, vertical: true)
            case .hostLimited(let pri):
                Label(pri == .pressure
                    ? "App 托管 · 定压限流：压力目标为主、超流量上限自动降压。运行时全程锁压力维度由 App 修正目标，需蓝牙在线，不能离线绑机身键（点保存后「用于本杯 →」启动）。"
                    : "App 托管 · 定流限压：流量目标为主、超压力上限自动收流。运行时全程锁流量维度由 App 修正目标，需蓝牙在线，不能离线绑机身键（点保存后「用于本杯 →」启动）。",
                    systemImage: "info.circle.fill")
                    .font(.caption2).foregroundStyle(Theme.pressureBlue).fixedSize(horizontal: false, vertical: true)
            case .nativeMixedLimitsIgnored:
                Label("注意：各段主控方向混杂（有压力主控也有流量主控），点线限幅不会生效——机身原生分段只执行各段主控值。若要全杯限幅生效，请把所有段切为同一主控方向（全压力主控或全流量主控）。",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardStyle()
    }

    var body: some View {
        traditionalEditorBody
            .background(Theme.studioPage(scheme))
            .onAppear {
                normalizeDraftForPressureOnlyIfNeeded()
            }
            .onChange(of: machine.capabilities.supportsFlowControl) { _ in
                normalizeDraftForPressureOnlyIfNeeded()
            }
            .navigationTitle("曲线编辑器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("放弃") { dismiss() } }
            }
    }

    private var traditionalEditorBody: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if launch.sourceProposalID != nil && !saved {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "hand.raised.fill").foregroundColor(accent.accent)
                        Text("这是来自提案的草稿。在这里核对并点击「保存到曲线库」才会入库；在此之前没有改动任何已保存曲线或咖啡机。")
                            .font(.caption).foregroundColor(Color(hex: 0x0D0D0F))
                    }
                    .padding(12).background(accent.selectedBg).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                if draftHasRecording {
                    HStack(spacing: 10) {
                        Text("含无损手滑轨迹：下发使用原生 128 点连续表，分段数值仅作摘要。")
                            .font(.caption).foregroundColor(Theme.studioMuted(scheme))
                        Spacer()
                        Button("转为分段") { draft.recording = nil }
                            .font(.caption.bold()).buttonStyle(.bordered)
                    }
                    .padding(10).background(Theme.softCard).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                if isPresetSource && !saved {
                    Text("正在编辑内置预置曲线：点击保存将自动另存为「我的曲线」，不会修改原预置。")
                        .font(.caption).foregroundColor(Color.orange).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warningBg).clipShape(RoundedRectangle(cornerRadius: 10))
                }

                Menu {
                    ForEach(availableTemplatePresets) { tpl in
                        Button("\(tpl.name)（\(Int(tpl.brewTempC))°C · \(tpl.stages.count)段）") {
                            applyTemplate(tpl)
                        }
                    }
                } label: {
                    HStack {
                        Image(systemName: "doc.on.doc")
                        Text("从内置经典曲线模板快速填充（共 \(availableTemplatePresets.count) 款）")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(Theme.studioInk(scheme))
                    .padding(12)
                    .background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.studioBorder(scheme)))
                }

                VStack(spacing: 10) {
                    HStack { Text("名称").frame(width: 64, alignment: .leading).foregroundColor(Theme.adaptiveMuted); TextField("曲线名称", text: $draft.name).textFieldStyle(.roundedBorder) }
                    HStack { Text("标签").frame(width: 64, alignment: .leading).foregroundColor(Theme.adaptiveMuted); TextField("如：浅烘水洗 / 中深烘", text: $draft.roastTag).textFieldStyle(.roundedBorder) }
                    Stepper("设定水温：\(draft.brewTempC) °C", value: $draft.brewTempC, in: 85...100)
                    Picker("结束方式", selection: $draft.finishKind) {
                        Text("按液重 (g)").tag(FinishKind.weight)
                        Text("按泵水量 (mL)").tag(FinishKind.volume)
                    }.pickerStyle(.segmented)
                    if draft.finishKind == .weight {
                        Text("提示：DATA-S 机身原生按泵水量停泵；按液重停机需要已连接电子秤。").font(.caption2).foregroundColor(.orange)
                    }
                    VStack(alignment: .leading) {
                        Text("目标值：\(Int(draft.finishValue)) \(draft.finishKind == .weight ? "g" : "mL")").font(.subheadline.bold())
                        Slider(value: $draft.finishValue, in: draft.finishKind == .weight ? 10...120 : 20...220, step: 1).tint(Theme.studioPrimary(scheme))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("总注水量 (mL)（需要时打开）", isOn: Binding(
                            get: { (draft.totalWaterMl ?? 0) > 0 },
                            set: { on in draft.totalWaterMl = on ? min(300, max(20, draft.totalWaterMl ?? 60)) : nil }
                        ))
                        .font(.subheadline.bold())
                        if let wm = draft.totalWaterMl, wm > 0 {
                            Text("目标总注水量：\(Int(wm)) mL").font(.subheadline.bold())
                            Slider(value: Binding(get: { draft.totalWaterMl ?? 60 }, set: { draft.totalWaterMl = $0 }), in: 20...300, step: 2)
                                .tint(Theme.studioPrimary(scheme))
                        }
                        Text("跟随本条曲线保存：打开后本条曲线净注水量达到目标自动停泵（与按液重搭配可作双保险）；关闭则不按它停。若同时选了「按泵水量」终点，两者较小者先到先停。")
                            .font(.caption2).foregroundColor(Theme.adaptiveMuted)
                    }
                    HStack(alignment: .top) {
                        Text("备注").frame(width: 64, alignment: .leading).foregroundColor(Theme.adaptiveMuted)
                        TextField("风味思路或调参说明", text: $draft.notes, axis: .vertical).textFieldStyle(.roundedBorder)
                    }
                }
                .font(.subheadline)
                .cardStyle()

                editorCurvePreview

                if machine.capabilities.supportsFlowControl {
                // 一键统一主控方向 + 批量写入限幅（真实预浸流量+萃取压力曲线也能两步配成托管限幅曲线）
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text("统一主控方向").font(.subheadline.bold()).foregroundStyle(Theme.adaptiveMuted)
                        Spacer(minLength: 4)
                        Button("全压力主控") {
                            for i in draft.stages.indices {
                                draft.stages[i].priority = .pressure
                                if draft.stages[i].pressure < 0.1 { draft.stages[i].pressure = 6.0 }
                            }
                            saved = false
                        }
                        .font(.caption.bold()).buttonStyle(.bordered).controlSize(.small).tint(accent.accent)
                        Button("全流量主控") {
                            guard machine.capabilities.supportsFlowControl else { return }
                            for i in draft.stages.indices {
                                draft.stages[i].priority = .flow
                                if draft.stages[i].flow < 0.1 { draft.stages[i].flow = 2.5 }
                            }
                            saved = false
                        }
                        .font(.caption.bold()).buttonStyle(.bordered).controlSize(.small).tint(accent.accent)
                        .disabled(!machine.capabilities.supportsFlowControl)
                    }
                    BatchLimitSlidersEditor(
                        onApplyFlow: { val in
                            for i in draft.stages.indices where draft.stages[i].priority == .pressure {
                                draft.stages[i].flow = (val * 10).rounded() / 10.0
                            }
                            saved = false
                        },
                        onApplyPressure: { val in
                            for i in draft.stages.indices where draft.stages[i].priority == .flow {
                                draft.stages[i].pressure = (val * 10).rounded() / 10.0
                            }
                            saved = false
                        }
                    )
                    Text("「到压力段」把所有压力主控段的流量上限设为左值（0 为清除限流），「到流量段」同理设压力上限；切换主控方向会保留另一维度数值并自动补默认主目标。统一为单一主控方向后限幅才会由 App 托管执行。")
                        .font(.caption2).foregroundStyle(Theme.adaptiveMuted).fixedSize(horizontal: false, vertical: true)
                }
                .cardStyle()
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text("压力主控").font(.subheadline.bold()).foregroundStyle(Theme.adaptiveMuted)
                            Spacer(minLength: 4)
                            Button("全部设为压力段") {
                                draft = SinglePumpVisibilityPolicy.pressureOnlyDraft(draft)
                                saved = false
                            }
                            .font(.caption.bold()).buttonStyle(.bordered).controlSize(.small).tint(accent.accent)
                        }
                        Text("当前为单泵机型，曲线只保留压力目标编辑；换用双泵机型后恢复完整变压/变流编辑。")
                            .font(.caption2).foregroundStyle(Theme.adaptiveMuted).fixedSize(horizontal: false, vertical: true)
                    }
                    .cardStyle()
                }

                ForEach(draft.stages.indices, id: \.self) { idx in
                    StageEditorCard(stage: $draft.stages[idx], index: idx, total: draft.stages.count,
                                    maxPressure: model.settings.maxAutoPressure,
                                    pressureOnly: !machine.capabilities.supportsFlowControl, accent: accent,
                                    onMove: { dir in moveStage(at: idx, by: dir) },
                                    onDelete: { removeStage(at: idx) })
                        .equatable()
                }

                Button { addStage() } label: {
                    Label("添加阶段（\(draft.stages.count)/12）", systemImage: "plus.circle.fill").font(.subheadline.bold()).frame(maxWidth: .infinity).padding(.vertical, 10)
                }
                .buttonStyle(.bordered).tint(Theme.studioPrimary(scheme)).disabled(draft.stages.count >= 12)

                if !saveErrors.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("参数未通过安全校验：").font(.subheadline.bold()).foregroundStyle(Theme.dangerRed)
                        ForEach(saveErrors, id: \.self) { e in Text("· \(e)").font(.caption).foregroundStyle(Theme.dangerRed) }
                    }.cardStyle()
                }

                if saved {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack { Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.readyGreen); Text("已保存到我的曲线库").font(.headline.bold()) }
                        Text("下一步你可以直接下发到咖啡机，或进入本杯萃取流程：").font(.caption).foregroundStyle(Theme.adaptiveMuted)
                        HStack(spacing: 10) {
                            Button(draftExecPlan.usesHostExecution ? "托管说明" : "下发到工作槽") {
                                if draft.stages.contains(where: { $0.duration <= 0 }) && !machine.supportsLiveFreeSession {
                                    model.showToast("时间上限为 0 的纯液重分段 LITA 不支持。请把各段运行时间改为大于 0 秒后再下发（本段液重目标可由 App 按原秒数兼容运行并保留整杯终点保护）。")
                                } else if draft.requiresStageWeightStepper && !machine.supportsLiveFreeSession {
                                    model.showToast("下发到机身工作槽会按各段设定秒数写入（机身不存本段液重跳段）；若直接点「用于本杯」启动，App 会在 LITA 上按原段秒数运行并保留整杯终点保护。")
                                } else if draftExecPlan.usesHostExecution {
                                    model.showToast(draft.requiresStageWeightStepper
                                        ? "含液重跳段/纯液重（时间 0）分段的曲线由 App 实时托管按秤跳段，写入机身工作槽不会带跳段逻辑。请直接点右侧「用于本杯 →」由 App 启动。"
                                        : "含限幅曲线由 App 托管执行，单纯写入机身工作槽不会带限幅逻辑。请直接点右侧「用于本杯 →」由 App 启动。")
                                } else {
                                    model.runAsyncAction("下发曲线") {
                                        _ = try await machine.uploadProfile(draft)
                                    }
                                }
                            }
                            .buttonStyle(.bordered).tint(accent.accent).disabled(!machine.isConnected)
                            Button("用于本杯 →") {
                                let toOpen = draft
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    model.openExtraction(profile: toOpen)
                                }
                            }.buttonStyle(.borderedProminent).tint(Theme.studioPrimary(scheme))
                        }
                        if !uploadStatus.isEmpty { Text(uploadStatus).font(.caption).foregroundStyle(Theme.adaptiveMuted) }
                    }
                    .cardStyle()
                }

                Button(action: saveTapped) {
                    Text("保存到曲线库").font(.headline.bold()).foregroundColor(Theme.studioOnPrimary(scheme))
                        .frame(maxWidth: .infinity).padding(.vertical, 14).background(Theme.studioPrimary(scheme)).clipShape(RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain)
            }
            .padding(14)
        }
    }

    private func addStage() {
        guard draft.stages.count < 12 else { return }
        draft.stages.append(BrewStage(label: "阶段 \(draft.stages.count + 1)", duration: 6, priority: .pressure, pressure: 8.0, flow: 0, waitAfter: 0))
        for i in draft.stages.indices { draft.stages[i].waitAfter = i == draft.stages.count - 1 ? 0 : draft.stages[i].waitAfter }
        saved = false
    }

    private func removeStage(at index: Int) {
        guard draft.stages.count > 1, draft.stages.indices.contains(index) else { return }
        draft.stages.remove(at: index)
        draft.stages[draft.stages.count - 1].waitAfter = 0
        saved = false
    }

    private func moveStage(at index: Int, by delta: Int) {
        let target = index + delta
        guard draft.stages.indices.contains(index), draft.stages.indices.contains(target) else { return }
        draft.stages.swapAt(index, target)
        draft.stages[draft.stages.count - 1].waitAfter = 0
        saved = false
    }

    private func normalizeDraftForPressureOnlyIfNeeded() {
        guard !machine.capabilities.supportsFlowControl else { return }
        let normalized = SinglePumpVisibilityPolicy.pressureOnlyDraft(draft)
        if normalized != draft { draft = normalized }
    }

    private func applyTemplate(_ tpl: BrewProfile) {
        // Keep user's current name (or adopt template name if still default/empty), fill technique fields
        draft.stages = tpl.stages
        draft.brewTempC = tpl.brewTempC
        draft.finishKind = tpl.finishKind
        draft.finishValue = tpl.finishValue
        draft.totalWaterMl = tpl.totalWaterMl
        draft.roastTag = tpl.roastTag
        draft.notes = tpl.notes
        draft.autoLink = false
        if draft.name.isEmpty || draft.name == "未命名曲线" { draft.name = tpl.name + " 副本" }
        normalizeDraftForPressureOnlyIfNeeded()
        saved = false
        model.showToast("已套用「\(tpl.name)」参数模板，可继续微调后保存")
    }

    private func saveTapped() {
        normalizeDraftForPressureOnlyIfNeeded()
        draft.advanced = nil
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名曲线" : draft.name
        if draft.stages.last != nil { draft.stages[draft.stages.count - 1].waitAfter = 0 }
        let errs = ProfileCompiler.validationErrors(draft, maxPressure: max(10.0, model.settings.maxAutoPressure), maxFlow: 10.0)
        if !errs.isEmpty { saveErrors = errs; return }
        saveErrors = []
        if isPresetSource { draft.id = UUID(); draft.isAI = false }
        model.saveUserProfile(draft, select: true)
        if let pid = launch.sourceProposalID { model.completeProposalSource(pid) }
        saved = true
        uploadStatus = "已保存到本地库，尚未下发到机器。"
    }
}

private struct StageEditorCard: View, Equatable {
    @Binding var stage: BrewStage
    var index: Int
    var total: Int
    var maxPressure: Double
    var pressureOnly: Bool = false
    var accent: OHThemeKey

    /// 仅比较决定卡片外观与数值的属性；闭包捕获的是稳定下标与 State 存储引用，无需触发整卡重绘
    static func == (lhs: StageEditorCard, rhs: StageEditorCard) -> Bool {
        lhs.stage == rhs.stage
            && lhs.index == rhs.index
            && lhs.total == rhs.total
            && lhs.maxPressure == rhs.maxPressure
            && lhs.pressureOnly == rhs.pressureOnly
            && lhs.accent == rhs.accent
    }
    var onMove: (Int) -> Void
    var onDelete: () -> Void

    private var isLast: Bool { index == total - 1 }

    private func applyRampPreset(startBar: Double, targetBar: Double, seconds: Int) {
        stage.pressureRampEnabled = true
        stage.pressureRampStartBar = startBar
        stage.pressure = targetBar
        stage.duration = seconds
    }

    private var limValueOnly: Double { stage.priority == .pressure ? stage.flow : stage.pressure }

    private var stageSummaryLine: String {
        if pressureOnly { return String(format: "压力目标：%.1f bar", stage.pressure) }
        if let lim = stage.limitReadableText {
            _ = lim
            return stage.priority == .pressure
                ? String(format: "定压限流：%.1f bar 目标，超 %.1f ml/s 自动收压", stage.pressure, limValueOnly)
                : String(format: "定流限压：%.1f ml/s 目标，超 %.1f bar 自动收流", stage.flow, limValueOnly)
        }
        return stage.priority == .pressure ? "纯压力目标（未设限流）" : "纯流量目标（未设限压）"
    }

    private var stageWeightHelpText: String {
        let nextDesc = isLast ? "本杯完成并自动停泵" : (stage.waitAfter > 0 ? "先浸泡 \(stage.waitAfter)s 再进下一段" : "立即切到下一段参数萃取")
        let wOpt = stage.effectiveStageWeightG
        if stage.duration <= 0 {
            if let w = wOpt {
                return "纯液重模式（时间上限已关闭）：本段出液增加 \(Int(w))g → \(nextDesc)，不按时长跳段；秤失联满 15s 自动安全停泵（需连接电子秤，DATA-S 托管执行）。"
            }
            return "时间上限已设为 0 且未填液重目标：两者均未限定时将按 45s 安全上限推进本段。建议下方填写本段液重目标，实现纯按液重跳段。"
        }
        if let w = wOpt {
            return "本段出液增加 \(Int(w))g 或运行满 \(stage.duration)s（谁先到算谁）→ \(nextDesc)。把时间上限设为 0 可关闭时间限制，纯按液重跳段。"
        }
        return "仅按运行秒数推进本段；填写液重后由 App 按电子秤净增液重控制（需连接电子秤，DATA-S 托管执行）。把时间上限设为 0 可关闭时间限制，纯按液重跳段。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("阶段 \(index + 1)").font(.subheadline.bold()).foregroundStyle(accent.accent)
                TextField("阶段名称", text: $stage.label).font(.subheadline).textFieldStyle(.roundedBorder).frame(maxWidth: 130)
                Spacer()
                Button { onMove(-1) } label: { Image(systemName: "chevron.up") }.disabled(index == 0)
                Button { onMove(1) } label: { Image(systemName: "chevron.down") }.disabled(isLast)
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }.disabled(total <= 1)
            }
            .foregroundStyle(Theme.adaptiveMuted)

            if pressureOnly {
                HStack {
                    Text("压力主控 (bar)").font(.caption.bold()).foregroundStyle(accent.accent)
                    Spacer()
                }
                .frame(minHeight: 30)
            } else {
            Picker("主控方向", selection: Binding(
                get: { stage.priority },
                set: { newPri in
                    stage.priority = newPri
                    // 切换主控方向保留另一维度数值作为限幅（一键互换主/限），仅在原值为 0 时给可用默认主目标
                    if newPri == .pressure {
                        if stage.pressure < 0.1 { stage.pressure = 6.0 }
                    } else {
                        if stage.flow < 0.1 { stage.flow = 2.5 }
                    }
                    if stage.duration <= 0 { stage.duration = 5 }
                }
            )) {
                Text("压力主控 (bar)").tag(StagePriority.pressure)
                Text("流量主控 (ml/s)").tag(StagePriority.flow)
            }.pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(pressureOnly || stage.priority == .pressure ? "主目标 · 压力" : "限幅 · 压力上限（0 为不限）")
                    Spacer()
                    Text(String(format: "%.1f bar", stage.pressure))
                        .font(.subheadline.bold())
                        .foregroundStyle(pressureOnly || stage.priority == .pressure ? accent.accent : (stage.pressure > 0.05 ? Color.orange : Theme.adaptiveMuted))
                }.font(.caption)
                Slider(value: $stage.pressure, in: 0...min(maxPressure, 10.5), step: 0.1)
                    .tint(pressureOnly || stage.priority == .pressure ? accent.accent : Color.orange)
            }

            if !pressureOnly {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(stage.priority == .pressure ? "限幅 · 流量上限（0 为不限）" : "主目标 · 流量")
                    Spacer()
                    Text(String(format: "%.1f ml/s", stage.flow))
                        .font(.subheadline.bold())
                        .foregroundStyle(stage.priority == .flow ? accent.accent : (stage.flow > 0.05 ? Color.orange : Theme.adaptiveMuted))
                }.font(.caption)
                Slider(value: $stage.flow, in: 0...ProfileCompiler.defaultMaxFlowMlS, step: 0.1)
                    .tint(stage.priority == .flow ? accent.accent : Color.orange)
            }
}

            HStack(spacing: 8) {
                Text(stageSummaryLine)
                    .font(.caption2)
                    .foregroundStyle(stage.activeLimitValue != nil ? Color.orange : Theme.adaptiveMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                if !pressureOnly && stage.activeLimitValue != nil {
                    Button("清零限幅") {
                        if stage.priority == .pressure { stage.flow = 0 } else { stage.pressure = 0 }
                    }
                    .font(.caption2.bold())
                    .buttonStyle(.borderless)
                    .foregroundStyle(accent.accent)
                }
            }
            .frame(minHeight: 20, alignment: .leading)

            HStack(spacing: 12) {
                Stepper(value: $stage.duration, in: 0...120) {
                    Text(stage.duration <= 0 ? "时间上限已关闭（0 = 纯按液重）" : "运行 \(stage.duration)s（时间上限）")
                }
                .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
            }

            // 压力斜坡（缓升 / 缓降）：仅压力主控阶段显示；开关默认关闭，不影响原曲线
            if stage.priority == .pressure {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { stage.pressureRampEnabled ?? false },
                        set: { on in
                            stage.pressureRampEnabled = on
                            if on {
                                if stage.pressureRampStartBar == nil { stage.pressureRampStartBar = 1.0 }
                                if stage.duration < 2 { stage.duration = 5 }
                                if stage.pressure < 0.1 { stage.pressure = 9.0 }
                            }
                        }
                    )) {
                        HStack(spacing: 6) {
                            Text("压力斜坡（缓升 / 缓降）").font(.caption.bold())
                            if stage.effectivePressureRampEnabled {
                                Text(stage.pressureRampSummaryText)
                                    .font(.caption2).foregroundStyle(Theme.adaptiveMuted)
                            }
                        }
                    }
                    .tint(accent.accent)

                    if stage.pressureRampEnabled ?? false {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("起始压力")
                                Spacer()
                                Text(String(format: "%.1f bar", stage.effectivePressureRampStartBar))
                                    .font(.subheadline.bold()).foregroundStyle(accent.accent)
                            }.font(.caption)
                            Slider(value: Binding(
                                get: { stage.effectivePressureRampStartBar },
                                set: { stage.pressureRampStartBar = ($0 * 10).rounded() / 10 }
                            ), in: 0...min(maxPressure, 12.0), step: 0.1)
                                .tint(accent.accent)
                            HStack {
                                Text("终点压力 = 上方主目标压力")
                                Spacer()
                                Text("渐变用时 = 上方运行秒数")
                            }
                            .font(.caption2).foregroundStyle(Theme.adaptiveMuted)
                        }

                        HStack(spacing: 6) {
                            Button("1→9 · 5秒") { applyRampPreset(startBar: 1.0, targetBar: 9.0, seconds: 5) }
                            Button("1→9 · 10秒") { applyRampPreset(startBar: 1.0, targetBar: 9.0, seconds: 10) }
                            Button("9→4 · 8秒") { applyRampPreset(startBar: 9.0, targetBar: 4.0, seconds: 8) }
                        }
                        .font(.caption2.bold())
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(accent.accent)

                        if stage.duration > 0 {
                            Text("在 \(stage.duration) 秒内，压力从 \(String(format: "%.1f", stage.effectivePressureRampStartBar)) bar \(stage.pressureRampDirectionText)到 \(String(format: "%.1f", stage.pressure)) bar。机身原生曲线按每秒微段下发执行；DATA-S 托管限幅运行时连续平滑输出。")
                                .font(.caption2).foregroundStyle(Theme.adaptiveMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("请把上方运行秒数设为大于 0 秒，斜坡按该秒数推进。")
                                .font(.caption2).foregroundStyle(Color.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            // 本段液重限制（除时间外的第二个限制：本段秤液重增量达到设定克重即提前跳段，0 为不限）
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("本段液重目标（g，0 为不限）")
                    Spacer()
                    Text((stage.effectiveStageWeightG ?? 0) > 0 ? String(format: "%.0f g", stage.effectiveStageWeightG ?? 0) : "不限")
                        .font(.subheadline.bold())
                        .foregroundStyle((stage.effectiveStageWeightG ?? 0) > 0 ? Theme.pressureBlue : Theme.adaptiveMuted)
                }.font(.caption)
                Slider(value: Binding(
                    get: { stage.stageWeightG ?? 0 },
                    set: { stage.stageWeightG = $0 < 0.5 ? nil : $0 }
                ), in: 0...100, step: 1)
                    .tint(Theme.pressureBlue)
                Text(stageWeightHelpText)
                    .font(.caption2).foregroundStyle(Theme.adaptiveMuted).fixedSize(horizontal: false, vertical: true)
            }

            if isLast {
                Text("末段浸泡等待固定为 0 秒（安全规则）").font(.caption2).foregroundStyle(Theme.adaptiveMuted)
            } else {
                Stepper("段后浸泡/等待 \(stage.waitAfter) 秒", value: $stage.waitAfter, in: 0...60).font(.caption)
            }
        }
        .cardStyle()

    }
}

struct ProposalInboxView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if model.inboxProposals.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "tray").font(.system(size: 44)).foregroundStyle(Theme.adaptiveMuted)
                    Text("暂无待确认的提案").font(.headline).foregroundStyle(Theme.studioInk(scheme))
                    Text("DATA.AI 或 Open MCP 生成的曲线、豆子入库、复盘草稿都会先进入这里，只有你确认并原生保存后才会生效。")
                        .font(.caption).foregroundStyle(Theme.studioMuted(scheme)).multilineTextAlignment(.center).padding(.horizontal, 32)
                    Spacer()
                }
            } else {
                List {
                    ForEach(model.inboxProposals) { prop in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(prop.title).font(.subheadline.bold())
                                Spacer()
                                Text(prop.source).font(.caption2).foregroundStyle(Theme.adaptiveMuted)
                            }
                            Text(prop.summary).font(.caption).foregroundStyle(Theme.adaptiveMuted)
                            HStack(spacing: 12) {
                                Button("去确认") { dismiss(); open(prop) }
                                    .buttonStyle(.borderedProminent).tint(Color(hex: 0x111113)).font(.caption)
                                Button("忽略", role: .destructive) { model.dismissProposalFromInbox(prop) }
                                    .font(.caption)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .navigationTitle("待确认提案收件箱")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } } }
    }

    private func open(_ prop: InboxProposal) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            self.model.openProposalInNativeEditor(prop)
        }
    }
}

// MARK: - Real target curve preview on time axis (used by curve detail & editor)
struct ProfileTargetTimelineCard: View, Equatable {
    var profile: BrewProfile
    @Binding var focusMetric: CurveMetric
    var pressureOnly: Bool = false

    static func == (lhs: ProfileTargetTimelineCard, rhs: ProfileTargetTimelineCard) -> Bool {
        lhs.profile == rhs.profile
            && lhs.pressureOnly == rhs.pressureOnly
            && lhs.focusMetric == rhs.focusMetric
    }
    @Environment(\.colorScheme) private var scheme

    private var effectiveProfile: BrewProfile {
        pressureOnly ? SinglePumpVisibilityPolicy.pressureOnlyDraft(profile) : profile
    }
    private var effectiveFocus: Binding<CurveMetric> {
        Binding(
            get: { pressureOnly ? .pressure : focusMetric },
            set: { newVal in if !pressureOnly { focusMetric = newVal } }
        )
    }
    private var hasPressure: Bool { effectiveProfile.stages.contains(where: { $0.pressure > 0 }) }
    private var hasFlow: Bool { !pressureOnly && effectiveProfile.stages.contains(where: { $0.flow > 0 }) }
    private var hasLimitLine: Bool {
        if pressureOnly { return false }
        return effectiveProfile.stages.contains { ($0.priority == .pressure && $0.flow >= DualCurveRouter.minimumLimitValue) || ($0.priority == .flow && $0.pressure >= DualCurveRouter.minimumLimitValue) }
    }
    private var visible: Set<CurveMetric> {
        var s: Set<CurveMetric> = []
        if hasPressure { s.insert(.pressure) }
        if hasFlow { s.insert(.flow) }
        if s.isEmpty { s = [.pressure] }
        return s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("时间轴目标曲线").font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.studioInk(scheme))
                Spacer()
                Text("总时长 ~\(String(format: "%.1f", profile.plannedWallDuration))s").font(.caption2.monospacedDigit()).foregroundColor(Theme.studioMuted(scheme))
            }
            HStack(spacing: 12) {
                if hasPressure {
                    Button { focusMetric = .pressure } label: {
                        HStack(spacing: 4) {
                            Circle().fill(CurveMetric.pressure.color(scheme)).frame(width: 7, height: 7)
                            Text("压力目标 (bar)").font(.caption).foregroundColor(focusMetric == .pressure ? Theme.studioInk(scheme) : Theme.studioMuted(scheme))
                        }
                    }.buttonStyle(.plain)
                }
                if hasFlow {
                    Button { focusMetric = .flow } label: {
                        HStack(spacing: 4) {
                            Circle().fill(CurveMetric.flow.color(scheme)).frame(width: 7, height: 7)
                            Text("流量目标 (mL/s)").font(.caption).foregroundColor(focusMetric == .flow ? Theme.studioInk(scheme) : Theme.studioMuted(scheme))
                        }
                    }.buttonStyle(.plain)
                }
                if hasLimitLine {
                    HStack(spacing: 4) {
                        Circle().fill(Color.orange).frame(width: 6, height: 6)
                        Text("点线=限幅").font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                    }
                }
                Spacer()
            }
            LiveCurveChartView(
                profile: effectiveProfile,
                samples: [],
                visibleMetrics: visible,
                focusMetric: effectiveFocus,
                showTargets: true,
                showStageLabels: true,
                showEndpointLabels: false,
                fixedAxes: false,
                initialTimeSeconds: max(40, Double(effectiveProfile.plannedWallDuration) + 8),
                referenceSamples: [],
                height: 205
            )
            Text(pressureOnly ? "横轴为真实萃取时间轴（含关泵浸泡段）：长虚线为压力目标，实线为开泵后实测压力。" : (hasLimitLine ? "横轴为真实萃取时间轴（含关泵浸泡段）：长虚线=主目标，短点线=限幅上限，实线=开泵后实测。" : "横轴为真实萃取时间轴（含关泵浸泡段），开泵后实测曲线将以实线叠加。"))
                .font(.caption2).foregroundColor(Theme.studioMuted(scheme))
        }
        .padding(14)
        .studioCardStyle(scheme: scheme)
    }
}

private struct UserProfileOrderSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            Group {
                if model.userProfiles.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "square.stack.3d.up.slash").font(.system(size: 34)).foregroundStyle(Theme.adaptiveMuted)
                        Text("暂无自定义曲线").font(.headline)
                        Text("在曲线详情中编辑或保存曲线后，即可在此自由拖拽调整它们的显示顺序。")
                            .font(.caption).foregroundStyle(Theme.adaptiveMuted).multilineTextAlignment(.center).padding(.horizontal, 28)
                    }
                } else {
                    List {
                        Section {
                            ForEach(model.userProfiles) { p in
                                rowView(p)
                            }
                            .onMove { source, dest in model.moveUserProfiles(from: source, to: dest) }
                        } header: {
                            Text("上下拖动或点箭头调整顺序，自动保存")
                        } footer: {
                            Text("选择排序方式为「我的曲线自定义顺序」时，自定义曲线将按此顺序排在曲线库最前面。")
                        }
                    }
                    .environment(\.editMode, .constant(.active))
                }
            }
            .navigationTitle("自定义曲线排序")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }

    private func rowView(_ p: BrewProfile) -> some View {
        let amount = p.finishKind == .weight ? "\(Int(p.finishValue))g" : "\(Int(p.finishValue))ml"
        let summary = "\(p.stages.count) 段 · \(p.brewTempC)°C · \(amount)"
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.subheadline.weight(.medium))
                Text(summary).font(.caption).foregroundStyle(Theme.adaptiveMuted)
            }
            Spacer()
            Button { moveOne(p.id, delta: -1) } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            Button { moveOne(p.id, delta: 1) } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
        }
    }

    private func moveOne(_ id: UUID, delta: Int) {
        guard let idx = model.userProfiles.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + delta
        guard target >= 0 && target < model.userProfiles.count else { return }
        let item = model.userProfiles.remove(at: idx)
        model.userProfiles.insert(item, at: target)
    }
}

/// 批量限流/限压滑杆独立持有临时输入状态：
/// 拖动滑杆时只重绘本小组件，不再触发整个曲线编辑器、12 张阶段卡与预览曲线图每帧重建；
/// 只有点“到压力段 / 到流量段”按钮时才一次性写入 draft（与原交互完全一致）。
private struct BatchLimitSlidersEditor: View {
    let onApplyFlow: (Double) -> Void
    let onApplyPressure: (Double) -> Void

    @State private var batchFlowLimit: Double = 3.0
    @State private var batchPressureLimit: Double = 9.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("限流").font(.caption.bold()).frame(width: 26, alignment: .leading)
                Slider(value: $batchFlowLimit, in: 0...ProfileCompiler.defaultMaxFlowMlS, step: 0.1).tint(Theme.pressureBlue)
                Text(String(format: "%.1f", batchFlowLimit)).font(.caption.monospacedDigit()).frame(width: 26)
                Button("到压力段") { onApplyFlow(batchFlowLimit) }
                    .font(.caption.bold()).buttonStyle(.bordered).controlSize(.small)
            }
            HStack(spacing: 8) {
                Text("限压").font(.caption.bold()).frame(width: 26, alignment: .leading)
                Slider(value: $batchPressureLimit, in: 0...10.0, step: 0.1).tint(Color.orange)
                Text(String(format: "%.1f", batchPressureLimit)).font(.caption.monospacedDigit()).frame(width: 26)
                Button("到流量段") { onApplyPressure(batchPressureLimit) }
                    .font(.caption.bold()).buttonStyle(.bordered).controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
