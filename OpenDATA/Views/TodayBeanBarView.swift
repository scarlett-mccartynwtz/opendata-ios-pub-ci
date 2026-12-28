import SwiftUI
import OpenDATACore

/// 口感调参提醒浮层卡（豆单内与全局顶层共用）：只展示建议，需用户主动点击才微调曲线并去冲，绝不自动开泵。
struct DialInPromptCardView: View {
    let prompt: DialInPromptItem
    @EnvironmentObject private var model: AppModel

    private var adjustedTemp: Int {
        Int(min(105, max(75, prompt.baseTempC + Double(prompt.advice.suggestedTempDeltaC))).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(Theme.morandiDustyBlue)
                VStack(alignment: .leading, spacing: 1) {
                    Text("下杯调参提醒 · \(prompt.beanName)")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(Theme.ink)
                        .lineLimit(1)
                    if !prompt.advice.sourceShotSummary.isEmpty {
                        Text(prompt.advice.sourceShotSummary)
                            .font(.system(size: 11))
                            .foregroundColor(Theme.muted)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    model.pendingDialInPrompt = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(Theme.muted)
                }
                .buttonStyle(.plain)
            }

            Text(prompt.advice.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Theme.ink)

            VStack(alignment: .leading, spacing: 5) {
                ForEach(prompt.advice.bullets.prefix(3), id: \.self) { b in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•").foregroundColor(Theme.morandiDustyBlue)
                        Text(b).font(.system(size: 12)).foregroundColor(Theme.ink.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if prompt.advice.suggestedTempDeltaC != 0 {
                Text("建议水温：\(Int(prompt.baseTempC.rounded()))°C → \(adjustedTemp)°C（原曲线保留，另存微调副本）")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.morandiDustyBlue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.morandiDustyBlue.opacity(0.12))
                    .clipShape(Capsule())
            }

            HStack(spacing: 10) {
                Button {
                    model.pendingDialInPrompt = nil
                } label: {
                    Text("忽略，按原方案")
                        .font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Theme.adaptivePageBg)
                        .foregroundColor(Theme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                Button {
                    model.activeBeanBarVisible = false
                    model.acceptDialInPrompt(prompt)
                } label: {
                    Text(prompt.advice.suggestedTempDeltaC == 0 ? "按此去冲这杯" : "按建议微调去冲")
                        .font(.system(size: 13, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Theme.ink)
                        .foregroundColor(Color(uiColor: .systemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding(18)
        .background(Theme.softCard)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .shadow(color: Color.black.opacity(0.18), radius: 24, y: 10)
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Theme.border.opacity(0.5), lineWidth: 1))
        .padding(20)
    }
}

/// 全屏豆单「今日豆单 / DATA BAR」：莫兰迪陶瓷卡陈列豆仓，点选自动带出 defaultCurveId，可绑定默认曲线，
/// 并在有历史口感信号时浮出下杯调参提醒。入口在豆库页与设置二级菜单。
struct TodayBeanBarView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    var onOpenBeanInventory: (() -> Void)? = nil

    @State private var bindingCurveForBean: BeanBatch? = nil

    private let ceramicColors: [Color] = [
        Theme.morandiDustyBlue,
        Theme.morandiSageGreen,
        Theme.morandiWarmOat,
        Theme.morandiSoftBlush,
        Theme.morandiMistLavender
    ]

    private var sortedBeans: [BeanBatch] {
        model.beanBatches.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned && !b.isPinned }
            return a.createdAt > b.createdAt
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        // DATA BAR 标题区
                        VStack(alignment: .leading, spacing: 6) {
                            Text("DATA BAR")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .tracking(4)
                                .foregroundColor(Theme.muted)
                            Text("今日豆单")
                                .font(.system(size: 38, weight: .black, design: .serif))
                                .foregroundColor(Theme.ink)
                            Text("先选豆，再定杯。点选豆卡即带出默认曲线与下杯调参策略。")
                                .font(.system(size: 13))
                                .foregroundColor(Theme.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 10)

                        // 当前主理豆 Hero 卡
                        if let cur = model.preparedBean {
                            heroCard(for: cur)
                                .padding(.horizontal, 20)
                        }

                        // 莫兰迪陶瓷豆卡网格
                        HStack {
                            Text("豆仓在架（\(sortedBeans.count)）")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(Theme.ink)
                            Spacer()
                            Button {
                                openInventory()
                            } label: {
                                Text("管理豆库 ›")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(Theme.muted)
                            }
                        }
                        .padding(.horizontal, 20)

                        if sortedBeans.isEmpty {
                            emptyStateCard.padding(.horizontal, 20)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 235), spacing: 14)], spacing: 14) {
                                ForEach(Array(sortedBeans.enumerated()), id: \.element.id) { idx, bean in
                                    ceramicBeanCard(bean: bean, color: ceramicColors[idx % ceramicColors.count])
                                }
                            }
                            .padding(.horizontal, 20)
                        }

                        // 常用直达入口（二级功能聚合，不挤工作台）
                        VStack(spacing: 10) {
                            NavigationLink {
                                PourOverSEQView().environmentObject(model)
                            } label: {
                                HStack {
                                    Image(systemName: "drop.circle.fill").foregroundColor(Theme.morandiDustyBlue)
                                    Text("手冲 SEQ 编排 / 导入 xBloom 配方")
                                        .font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.ink)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.system(size: 12)).foregroundColor(Theme.muted)
                                }
                                .padding(16)
                                .background(Theme.softCard)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                PrinterSettingsView().environmentObject(model)
                            } label: {
                                HStack {
                                    Image(systemName: "printer.fill").foregroundColor(Theme.morandiSageGreen)
                                    Text("连接杯贴打印机（小票机 / 硕方 T50）")
                                        .font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.ink)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.system(size: 12)).foregroundColor(Theme.muted)
                                }
                                .padding(16)
                                .background(Theme.softCard)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 36)
                    }
                }

                // 下杯调参提醒浮层（盖在豆单之上，选豆后立即看得到）
                if let prompt = model.pendingDialInPrompt {
                    ZStack {
                        Color.black.opacity(0.28)
                            .ignoresSafeArea()
                            .onTapGesture { model.pendingDialInPrompt = nil }
                        VStack {
                            Spacer()
                            DialInPromptCardView(prompt: prompt)
                                .environmentObject(model)
                        }
                    }
                    .transition(.opacity)
                    .zIndex(99)
                }
            }
            .background(Theme.adaptivePageBg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.activeBeanBarVisible = false
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundColor(Theme.muted)
               .accessibilityLabel("关闭今日豆单")
                    }
                }
            }
            .sheet(item: $bindingCurveForBean) { bean in
                DefaultCurveBindingSheet(bean: bean)
                    .environmentObject(model)
            }
        }
    }

    // MARK: - 子视图

    private func heroCard(for b: BeanBatch) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("当前主理豆 · IN THE HOPPER")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundColor(Color(red: 0.25, green: 0.24, blue: 0.2).opacity(0.8))
                Spacer()
                Text(b.restStatusText(now: Date()))
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.5))
                    .clipShape(Capsule())
            }

            Text(b.name)
                .font(.system(size: 28, weight: .heavy, design: .serif))
                .foregroundColor(Color(red: 0.16, green: 0.15, blue: 0.14))

            let meta = [b.roaster, b.origin, b.process, b.roastLevel].filter { !$0.isEmpty }.joined(separator: " · ")
            if !meta.isEmpty {
                Text(meta).font(.system(size: 12, weight: .medium)).foregroundColor(Color(red: 0.26, green: 0.24, blue: 0.22))
            }

            if !b.flavorNotes.isEmpty {
                Text(b.flavorNotes)
                    .font(.system(size: 14, weight: .medium, design: .serif))
                    .foregroundColor(Color(red: 0.22, green: 0.2, blue: 0.18))
                    .lineLimit(2)
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("余量 / 单杯").font(.system(size: 10)).foregroundColor(Color.black.opacity(0.55))
                    Text("\(Int(b.remainingGrams))g / \(Int(b.doseGrams))g")
                        .font(.system(size: 15, weight: .bold).monospacedDigit())
                        .foregroundColor(Color(red: 0.16, green: 0.15, blue: 0.14))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("默认曲线").font(.system(size: 10)).foregroundColor(Color.black.opacity(0.55))
                    Text(boundCurveName(for: b))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color(red: 0.16, green: 0.15, blue: 0.14))
                        .lineLimit(1)
                }
            }

            HStack(spacing: 10) {
                Button {
                    brewWithBean(b)
                } label: {
                    Text("用它冲这杯")
                        .font(.system(size: 14, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color(red: 0.16, green: 0.15, blue: 0.14))
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                Button {
                    bindingCurveForBean = b
                } label: {
                    Text("改默认曲线")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.55))
                        .foregroundColor(Color(red: 0.16, green: 0.15, blue: 0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding(20)
        .background(
            LinearGradient(colors: [Theme.morandiWarmOat.opacity(0.95), Theme.morandiSageGreen.opacity(0.78)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 26))
        .shadow(color: Color.black.opacity(0.08), radius: 14, y: 6)
    }

    private func ceramicBeanCard(bean b: BeanBatch, color: Color) -> some View {
        let isPrepared = model.preparedBean?.id == b.id
        let textMain = Color(red: 0.17, green: 0.16, blue: 0.15)
        let textSub = Color(red: 0.30, green: 0.28, blue: 0.26)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                selectBean(b)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(b.roaster.isEmpty ? "COFFEE BEAN" : b.roaster.uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(textSub)
                            .lineLimit(1)
                        Spacer()
                        if b.isPinned {
                            Image(systemName: "pin.fill").font(.system(size: 10)).foregroundColor(textSub)
                        }
                        Text(restBadge(b))
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.45))
                            .clipShape(Capsule())
                    }

                    Text(b.name)
                        .font(.system(size: 22, weight: .bold, design: .serif))
                        .foregroundColor(textMain)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 52, alignment: .topLeading)

                    let sub = [b.origin, b.process, b.roastLevel].filter { !$0.isEmpty }.joined(separator: " · ")
                    Text(sub.isEmpty ? b.brewStyle : sub)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(textSub)
                        .lineLimit(1)

                    if !b.flavorNotes.isEmpty {
                        Text(b.flavorNotes)
                            .font(.system(size: 12, design: .serif))
                            .foregroundColor(textMain.opacity(0.85))
                            .lineLimit(2)
                            .frame(minHeight: 32, alignment: .topLeading)
                    }

                    HStack {
                        Text("余 \(Int(b.remainingGrams))g")
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                        Spacer()
                        Text("\(Int(b.doseGrams))g/杯")
                            .font(.system(size: 11))
                            .foregroundColor(textSub)
                    }
                    .foregroundColor(textMain)
                }
            }
            .buttonStyle(.plain)

            Divider().background(textMain.opacity(0.15))

            HStack(spacing: 8) {
                Button {
                    selectBean(b)
                } label: {
                    Text(isPrepared ? "已选为主理豆" : "选它备豆")
                        .font(.system(size: 12, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(isPrepared ? Color(red: 0.16, green: 0.15, blue: 0.14) : Color.white.opacity(0.55))
                        .foregroundColor(isPrepared ? .white : textMain)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    bindingCurveForBean = b
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.55))
                        .foregroundColor(textMain)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("绑定默认曲线")
            }
        }
        .padding(16)
        .background(
            LinearGradient(colors: [color.opacity(0.92), color.opacity(0.72)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(isPrepared ? Color.white.opacity(0.9) : Color.white.opacity(0.25), lineWidth: isPrepared ? 2.5 : 1)
        )
        .shadow(color: color.opacity(0.28), radius: 10, y: 5)
    }

    private var emptyStateCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "cup.and.saucer")
                .font(.system(size: 44))
                .foregroundColor(Theme.morandiSageGreen)
            Text("豆仓还没有咖啡豆")
                .font(.system(size: 17, weight: .bold))
            Text("录入你的咖啡豆批次后，这里会生成莫兰迪陶瓷豆单卡；设置默认曲线后选豆自动带出，冲完自动扣豆。")
                .font(.system(size: 12))
                .foregroundColor(Theme.muted)
                .multilineTextAlignment(.center)
            Button("去录入第一支豆") { openInventory() }
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Theme.ink)
                .foregroundColor(Color(uiColor: .systemBackground))
                .clipShape(Capsule())
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(Theme.softCard)
        .clipShape(RoundedRectangle(cornerRadius: 22))
    }

    // MARK: - 逻辑

    private func restBadge(_ b: BeanBatch) -> String {
        if let days = b.restDays(now: Date()) {
            return days >= 0 ? "养豆 \(days) 天" : "烘焙今日"
        }
        return "现货"
    }

    private func boundCurveName(for b: BeanBatch) -> String {
        if let cidStr = b.defaultCurveIdString, let cid = UUID(uuidString: cidStr),
           let p = model.allProfiles.first(where: { $0.id == cid }) {
            return p.name
        }
        return "未绑定（跟随当前）"
    }

    private func selectBean(_ b: BeanBatch) {
        model.prepareBean(b, doseG: b.doseGrams)
    }

    private func brewWithBean(_ b: BeanBatch) {
        model.prepareBean(b, doseG: b.doseGrams)
        model.activeBeanBarVisible = false
        dismiss()
        let target: BrewProfile = {
            if let cidStr = b.defaultCurveIdString, let cid = UUID(uuidString: cidStr),
               let p = model.allProfiles.first(where: { $0.id == cid }),
               model.machine.capabilities.profileBlocker(p) == nil {
                return p
            }
            if model.machine.capabilities.profileBlocker(model.selectedProfile) == nil {
                return model.selectedProfile
            }
            return BrewProfile.presets.first(where: { model.machine.capabilities.profileBlocker($0) == nil }) ?? model.selectedProfile
        }()
        // 进入萃取工作台准备页（openExtraction 只切 UI 不自动开泵；若已有下杯调参浮层，先弹建议）
        if model.pendingDialInPrompt != nil { return }
        model.openExtraction(profile: target)
    }

    private func openInventory() {
        model.activeBeanBarVisible = false
        dismiss()
        onOpenBeanInventory?()
    }
}

/// 绑定/解绑豆的默认曲线（写 defaultCurveIdString 并持久化，不影响其它参数）
struct DefaultCurveBindingSheet: View {
    let bean: BeanBatch
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                unbindSection
                curvePickSection
            }
            .navigationTitle("绑定「\(bean.name)」默认曲线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var unbindSection: some View {
        Section {
            Button {
                apply(nil)
            } label: {
                HStack {
                    Text("不绑定（选豆保持当前选中曲线）").foregroundColor(Theme.ink)
                    Spacer()
                    if isUnbound {
                        Image(systemName: "checkmark").foregroundColor(Theme.readyGreen)
                    }
                }
            }
        } footer: {
            Text("绑定后：在「今日豆单」或豆库点「准备本杯」会自动选中该曲线（不会自动开泵）；外部 MCP 也可通过 bind_bean_default_curve 安全修改。")
        }
    }

    @ViewBuilder
    private var curvePickSection: some View {
        Section("选择默认曲线") {
            ForEach(SinglePumpVisibilityPolicy.visibleProfiles(model.allProfiles, supportsFlowControl: model.machine.capabilities.supportsFlowControl)) { p in
                curveRow(p)
            }
        }
    }

    private var isUnbound: Bool {
        guard let s = bean.defaultCurveIdString else { return true }
        return s.isEmpty
    }

    private func curveRow(_ p: BrewProfile) -> some View {
        let firstPrio = p.stages.first?.priority ?? .pressure
        let prioText = firstPrio == .pressure ? "变压优先" : "变流优先"
        let subText = "\(p.stages.count) 段 · \(p.brewTempC)°C · \(prioText)"
        let selected = bean.defaultCurveIdString == p.id.uuidString
        return Button {
            apply(p)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(p.name).font(.system(size: 14, weight: .medium)).foregroundColor(Theme.ink)
                    Text(subText).font(.system(size: 11)).foregroundColor(Theme.muted)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.readyGreen)
                }
            }
        }
    }

    private func apply(_ p: BrewProfile?) {
        var copy = bean
        copy.defaultCurveIdString = p?.id.uuidString
        model.saveBeanBatch(copy)
        dismiss()
    }
}
