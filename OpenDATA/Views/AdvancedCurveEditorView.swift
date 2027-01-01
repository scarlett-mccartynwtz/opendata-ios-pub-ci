import SwiftUI
import OpenDATACore

// MARK: - 传统 / 高级 双模式（对齐 OpenHOYI 最新版曲线编辑器）

enum CurveEditorMode: String, CaseIterable {
    case traditional
    case advanced

    var label: String { self == .traditional ? "传统" : "高级" }
}

/// 顶部「传统 | 高级」胶囊切换
struct CurveEditorModeSwitch: View {
    @Binding var mode: CurveEditorMode
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(CurveEditorMode.allCases, id: \.self) { m in
                Button {
                    withAnimation(.easeOut(duration: 0.17)) {
                        if mode != m { mode = m }
                    }
                } label: {
                    Text(m.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(mode == m ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(
                            Group {
                                if mode == m {
                                    Capsule().fill(Theme.studioPrimary(scheme))
                                } else {
                                    Color.clear
                                }
                            }
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.studioPage(scheme)))
        .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }
}

/// 通用 N 选一分段胶囊（OpenHOYI 4 段动作选择 / 3 段切段条件选择）
struct AdvSegmentedPicker<Option: Hashable>: View {
    let options: [Option]
    let title: (Option) -> String
    @Binding var selection: Option
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { opt in
                let active = opt == selection
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { selection = opt }
                } label: {
                    Text(title(opt))
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .foregroundColor(active ? Theme.studioOnPrimary(scheme) : Theme.studioInk(scheme))
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            Group {
                                if active {
                                    Capsule().fill(Theme.studioPrimary(scheme))
                                } else {
                                    Color.clear
                                }
                            }
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(Theme.studioCard(scheme)))
        .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }
}

// MARK: - 高级（液重优先）曲线编辑器

struct AdvancedCurveEditorView: View {
    @Binding var spec: AdvancedCurveSpec
    @Binding var tempC: Int
    @Binding var name: String
    @Binding var roastTag: String

    var accent: OHThemeKey
    var supportsFlowControl: Bool
    var supportsHostWeightCut: Bool
    var errors: [String]
    var onSave: () -> Void
    var onSaveUse: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var selectedIndex: Int = 0
    @State private var safetyExpanded: Bool = false

    private let roastChoices = ["浅烘", "中烘", "深烘", "超萃", "通用"]

    private var selectedStage: AdvCurveStage {
        let idx = min(max(0, selectedIndex), max(0, spec.stages.count - 1))
        return spec.stages.isEmpty ? AdvCurveStage(action: .pressureConst, targetTenths: 60, exitType: .weight, exitValue: 3600) : spec.stages[idx]
    }

    private var selectedIdxSafe: Int { min(max(0, selectedIndex), max(0, spec.stages.count - 1)) }

    private var isLastSelected: Bool { selectedIdxSafe == spec.stages.count - 1 }

    var body: some View {
        VStack(spacing: 12) {
            headerRow
            chipsRow
            bentoGrid
            previewCard
            stageStrip
            focusedStageCard
            if !errors.isEmpty { errorCard }
            executionHint
            bottomBar
            if !supportsHostWeightCut && spec.requiresScale {
                Text("当前机型（LITA）无法由 App 托管按分段液重热切：保存后按上方安全时长顺序执行，整杯液重目标仍生效。")
                    .font(.caption2).foregroundStyle(Color.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: 头部（名称 + 编辑笔 + 仅 App 徽标）

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 4) {
                TextField("曲线名称", text: $name)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.studioInk(scheme))
                    .textFieldStyle(.plain)
                    .lineLimit(1)
                Image(systemName: "pencil")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.studioMuted(scheme))
            }
            Spacer(minLength: 4)
            Text("仅 App")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.studioMuted(scheme))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Capsule().fill(Theme.studioCard(scheme)))
                .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
        }
    }

    private var chipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(roastChoices, id: \.self) { r in
                        Button(r) { roastTag = r }
                    }
                } label: {
                    chipLabel(roastTag.isEmpty ? "烘焙度" : roastTag, chevron: true)
                }
                Menu {
                    ForEach(AdvancedCurveSpec.templates, id: \.id) { tpl in
                        Button("\(tpl.name)（\(tpl.temperatureC)°C · \(tpl.spec.stages.count)段）") {
                            spec = tpl.spec
                            tempC = tpl.temperatureC
                            roastTag = tpl.category
                            selectedIndex = 0
                            safetyExpanded = false
                        }
                    }
                } label: {
                    chipLabel("套用模板", chevron: true)
                }
                Text("高级 · 液重优先")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.studioMuted(scheme))
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(Capsule().fill(Theme.studioCard(scheme)))
                    .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
            }
        }
    }

    private func chipLabel(_ text: String, chevron: Bool) -> some View {
        HStack(spacing: 4) {
            Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.studioInk(scheme))
            if chevron {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.studioMuted(scheme))
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(Capsule().fill(Theme.studioCard(scheme)))
        .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }

    // MARK: 四宫格摘要

    private var finalTargetCell: (title: String, value: String, unit: String) {
        guard let last = spec.stages.last else { return ("本杯目标", "—", "") }
        switch last.exitType {
        case .weight:
            return ("本杯目标", String(format: "%.1f", Double(last.exitValue) / 100.0), "g")
        case .time:
            return ("末段时长", "\(last.exitValue)", "s")
        case .water:
            return ("末段注水", String(format: "%.0f", Double(last.exitValue) / 10.0), "mL")
        }
    }

    private var bentoGrid: some View {
        let target = finalTargetCell
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                bentoTile(title: "设定温度") {
                    HStack(spacing: 6) {
                        Image(systemName: "minus").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.studioMuted(scheme))
                            .onTapGesture { tempC = max(85, tempC - 1) }
                        Text("\(tempC)").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.studioInk(scheme))
                        Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.studioMuted(scheme))
                            .onTapGesture { tempC = min(100, tempC + 1) }
                        Text("°C").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.studioMuted(scheme))
                    }
                }
                bentoTile(title: "阶段数") {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(spec.stages.count)").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.studioInk(scheme))
                        Text("/ \(AdvancedCurveSpec.maxStages) 段").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.studioMuted(scheme))
                    }
                }
            }
            HStack(spacing: 8) {
                bentoTile(title: "切段方式") {
                    Text(spec.cutModeText).font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.studioInk(scheme))
                }
                bentoTile(title: target.title) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(target.value).font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.studioInk(scheme))
                        Text(target.unit).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.studioMuted(scheme))
                    }
                }
            }
        }
    }

    private func bentoTile<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.studioMuted(scheme))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.studioCard(scheme)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }

    // MARK: 曲线预览（阶段示意）

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("曲线预览").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.studioInk(scheme))
                Spacer()
                Text("点击选段").font(.system(size: 11)).foregroundStyle(Theme.studioMuted(scheme))
            }
            GeometryReader { geo in
                AdvCurvePreviewCanvas(spec: spec, selectedIndex: selectedIdxSafe, scheme: scheme)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onEnded { value in
                                guard !spec.stages.isEmpty else { return }
                                let w = geo.size.width / CGFloat(spec.stages.count)
                                let idx = Int(max(0, value.location.x) / max(1, w))
                                selectedIndex = min(spec.stages.count - 1, max(0, idx))
                                safetyExpanded = false
                            }
                    )
            }
            .frame(height: 150)
            stageLegendRow
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.studioCard(scheme)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }

    private var stageLegendRow: some View {
        HStack(spacing: 12) {
            legendDot(Theme.pressureBlue, "恒压/跟随")
            legendDot(Theme.flowTeal, "恒流")
            legendDot(Theme.studioMuted(scheme), "闷蒸")
        }
    }

    private func legendDot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 10.5)).foregroundStyle(Theme.studioMuted(scheme))
        }
    }

    // MARK: 阶段胶囊条

    private var stageStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(spec.stages.enumerated()), id: \.offset) { idx, st in
                    stagePill(idx: idx, stage: st)
                }
                Button {
                    addStage()
                } label: {
                    Text("+ 加段")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.studioInk(scheme))
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(Capsule().fill(Theme.studioCard(scheme)))
                        .overlay(Capsule().stroke(Theme.studioBorder(scheme), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(spec.stages.count >= AdvancedCurveSpec.maxStages)
            }
            .padding(.vertical, 2)
        }
    }

    private func stagePill(idx: Int, stage st: AdvCurveStage) -> some View {
        let active = idx == selectedIdxSafe
        let actionColor: Color = st.action.isFlow ? Theme.flowTeal : (st.action.isBloom ? Theme.studioMuted(scheme) : Theme.pressureBlue)
        return Button {
            selectedIndex = idx
            safetyExpanded = false
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Circle().fill(active ? Color.white : actionColor).frame(width: 6, height: 6)
                    Text(String(format: "#%02d", idx + 1))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(active ? Color.white.opacity(0.75) : Theme.studioMuted(scheme))
                    if idx == spec.stages.count - 1 {
                        Text("停").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(active ? Color.black.opacity(0.8) : Theme.studioMuted(scheme))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(active ? Color.white.opacity(0.85) : Theme.studioPage(scheme)))
                    }
                }
                Text("\(st.action.label) \(st.action.isBloom ? "" : st.targetText) · \(st.exitBadgeText)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(active ? Theme.studioOnPrimary(scheme) : Theme.studioInk(scheme))
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 14).fill(active ? Theme.studioPrimary(scheme) : Theme.studioCard(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14).stroke(active ? Color.clear : Theme.studioBorder(scheme), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: 本段详情卡

    private var focusedStageCard: some View {
        let idx = selectedIdxSafe
        let st = selectedStage
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("第 \(idx + 1) / \(spec.stages.count) 段")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.studioInk(scheme))
                Spacer()
                Button("复制本段") { duplicateSelected() }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.studioInk(scheme))
                    .disabled(spec.stages.count >= AdvancedCurveSpec.maxStages)
                Text("·").foregroundStyle(Theme.studioMuted(scheme))
                Button("删除本段") { deleteSelected() }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dangerRed)
                    .disabled(spec.stages.count <= 1)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("本段动作").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.studioMuted(scheme))
                AdvSegmentedPicker(options: AdvStageAction.allCases, title: { $0.label },
                                   selection: Binding(get: { selectedStage.action }, set: { changeAction($0) }))
                Text(selectedStage.action.metaText).font(.system(size: 11)).foregroundStyle(Theme.studioMuted(scheme))
            }

            if selectedStage.action.isBloom {
                Text("停水静置闷蒸：水泵暂停且不泄压，按设定时长自动进入下一段。")
                    .font(.system(size: 12)).foregroundStyle(Theme.studioMuted(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                heroStepper(st: selectedStage, idx: idx)
            }

            Divider().overlay(Theme.studioBorder(scheme))

            VStack(alignment: .leading, spacing: 8) {
                Text(isLastSelected ? "满足以下条件结束萃取" : "满足以下条件切入下一段")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.studioMuted(scheme))
                AdvSegmentedPicker(options: AdvExitType.allCases, title: { $0.label },
                                   selection: Binding(get: { selectedStage.exitType }, set: { changeExitType($0) }))
                exitValueStepper(st: selectedStage, idx: idx)
                Text(exitHintText(st: selectedStage))
                    .font(.system(size: 11)).foregroundStyle(Theme.studioMuted(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }

            safetyRow(st: selectedStage, idx: idx)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.studioCard(scheme)))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.studioBorder(scheme), lineWidth: 1))
    }

    private func heroStepper(st: AdvCurveStage, idx: Int) -> some View {
        let isFlow = st.action == .flow
        let value = Double(st.targetTenths) / 10.0
        let rangeText = isFlow ? "1.0–10.0 mL/s" : "1.0–12.0 bar"
        return VStack(spacing: 6) {
            HStack(spacing: 18) {
                StepRoundButton(systemName: "minus") { stepTarget(idx: idx, delta: -1) }
                VStack(spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(String(format: "%.1f", value))
                            .font(.system(size: 42, weight: .heavy, design: .rounded))
                            .foregroundStyle(Theme.studioInk(scheme))
                            .monospacedDigit()
                        Text(isFlow ? "mL/s" : "bar")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.studioMuted(scheme))
                    }
                    Text("目标\(isFlow ? "流速" : "压力")（\(rangeText)）")
                        .font(.system(size: 11)).foregroundStyle(Theme.studioMuted(scheme))
                }
                StepRoundButton(systemName: "plus") { stepTarget(idx: idx, delta: 1) }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func exitValueStepper(st: AdvCurveStage, idx: Int) -> some View {
        let valueText: String
        let labelText: String
        switch st.exitType {
        case .weight:
            valueText = String(format: "%.1f g", Double(st.exitValue) / 100.0)
            labelText = isLastSelected ? "本杯目标出液重（达到即停）" : "累计出液重达到"
        case .time:
            valueText = "\(st.exitValue) s"
            labelText = st.action.isBloom ? "闷蒸静置时长" : "本段持续时长"
        case .water:
            valueText = String(format: "%.0f mL", Double(st.exitValue) / 10.0)
            labelText = "本段注水量"
        }
        return HStack(spacing: 10) {
            Text(labelText).font(.system(size: 12)).foregroundStyle(Theme.studioMuted(scheme))
            Spacer(minLength: 4)
            StepRoundButton(systemName: "minus", size: 30) { stepExit(idx: idx, delta: -1) }
            Text(valueText)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.studioInk(scheme)).monospacedDigit()
                .frame(minWidth: 74)
            StepRoundButton(systemName: "plus", size: 30) { stepExit(idx: idx, delta: 1) }
        }
    }

    private func exitHintText(st: AdvCurveStage) -> String {
        switch st.exitType {
        case .weight:
            if isLastSelected { return "末段出液重即本杯自动停机目标，避免双重冲突" }
            if st.isFirstDropWeight { return "≤ 2.0g 作为首滴/见液触发，润湿后自动转入主萃取" }
            let prev = spec.previousWeightExitBefore(index: selectedIdxSafe)
            return String(format: "累计出液重自动大于前段（最低 %.1f g）", Double(prev) / 100.0 + 0.5)
        case .time:
            return "按开放时间推进：DATA‑S / LITA 机身原生分段计时。"
        case .water:
            return "DATA‑S / LITA 无分段水量传感器：按目标流速折算为时长执行。"
        }
    }

    // MARK: 安全兜底

    private func safetyRow(st: AdvCurveStage, idx: Int) -> some View {
        let custom = st.safetyTimeoutS != nil || st.safetyWaterMl != nil
        let timeout = spec.effectiveSafetyTimeoutS(index: idx)
        let water = spec.effectiveSafetyWaterMl(index: idx)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { safetyExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("安全兜底：超时 \(timeout)s / 上限 \(water)mL（\(custom ? "已微调" : "自动兜底")） · 微调")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.studioMuted(scheme))
                    Image(systemName: safetyExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.studioMuted(scheme))
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            if safetyExpanded {
                HStack {
                    Text("单段安全超时").font(.system(size: 12)).foregroundStyle(Theme.studioMuted(scheme))
                    Spacer()
                    StepRoundButton(systemName: "minus", size: 28) { stepSafetyTimeout(idx: idx, delta: -5) }
                    Text("\(timeout) s").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.studioInk(scheme)).frame(minWidth: 50)
                    StepRoundButton(systemName: "plus", size: 28) { stepSafetyTimeout(idx: idx, delta: 5) }
                }
                HStack {
                    Text("单段安全水量上限").font(.system(size: 12)).foregroundStyle(Theme.studioMuted(scheme))
                    Spacer()
                    StepRoundButton(systemName: "minus", size: 28) { stepSafetyWater(idx: idx, delta: -5) }
                    Text("\(water) mL").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.studioInk(scheme)).frame(minWidth: 56)
                    StepRoundButton(systemName: "plus", size: 28) { stepSafetyWater(idx: idx, delta: 5) }
                }
                Button("恢复自动推算") { resetSafety(idx: idx) }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.studioInk(scheme))
            }
        }
    }

    private var errorCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(errors, id: \.self) { e in
                Text("· \(e)").font(.system(size: 12)).foregroundStyle(Theme.dangerRed)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.dangerRed.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.dangerRed.opacity(0.35), lineWidth: 1))
    }

    private var executionHint: some View {
        let note: String
        if spec.requiresScale {
            note = supportsHostWeightCut
                ? "液重优先曲线由 App 实时监听电子秤按液重切段（DATA‑S 托管），开萃需连接电子秤并保持蓝牙在线；不能写入机身拨杆离线运行。"
                : "液重优先曲线需 App 托管按液重切段：LITA 真机不支持分段液重热切，将按安全时长顺序执行。"
        } else {
            note = "按时间/水量切段：可下发机身原生分段执行（无需电子秤）。"
        }
        return Text(note)
            .font(.system(size: 11.5)).foregroundStyle(Theme.studioMuted(scheme))
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Button(action: onSave) {
                Text("保存")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.studioInk(scheme))
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.studioCard(scheme)))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.studioBorder(scheme), lineWidth: 1))
            }
            .buttonStyle(.plain)
            Button(action: onSaveUse) {
                Text("保存并使用 →")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.studioOnPrimary(scheme))
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.studioPrimary(scheme)))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 编辑操作

    private func mutateStage(idx: Int, _ transform: (inout AdvCurveStage) -> Void) {
        guard spec.stages.indices.contains(idx) else { return }
        var copy = spec
        transform(&copy.stages[idx])
        spec = copy.normalized()
    }

    private func changeAction(_ action: AdvStageAction) {
        let idx = selectedIdxSafe
        mutateStage(idx: idx) { st in
            st.action = action
            switch action {
            case .bloom:
                st.targetTenths = 0
                st.exitType = .time
                if st.exitValue < 1 || st.exitValue > 120 { st.exitValue = 18 }
            case .flow:
                if st.targetTenths < 10 || st.targetTenths > 100 { st.targetTenths = 25 }
            case .pressureConst, .pressureFollow:
                if st.targetTenths < 10 || st.targetTenths > 120 { st.targetTenths = 60 }
            }
        }
    }

    private func changeExitType(_ type: AdvExitType) {
        let idx = selectedIdxSafe
        let prev = spec.previousWeightExitBefore(index: idx)
        mutateStage(idx: idx) { st in
            if st.action.isBloom && type != .time { return }
            st.exitType = type
            switch type {
            case .weight:
                st.exitValue = max(prev + 50, st.isFirstDropWeight ? 150 : 3000)
            case .time:
                st.exitValue = 18
            case .water:
                st.exitValue = 200
            }
        }
    }

    private func stepTarget(idx: Int, delta: Int) {
        mutateStage(idx: idx) { st in
            let isFlow = st.action == .flow
            let maxT = isFlow ? 100 : 120
            st.targetTenths = min(maxT, max(10, st.targetTenths + delta))
        }
    }

    private func stepExit(idx: Int, delta: Int) {
        mutateStage(idx: idx) { st in
            switch st.exitType {
            case .weight:
                st.exitValue = min(AdvancedCurveSpec.maxWeightExitHG, max(AdvancedCurveSpec.minWeightExitHG, st.exitValue + delta * 50))
            case .time:
                st.exitValue = min(AdvancedCurveSpec.maxTimeExitS, max(AdvancedCurveSpec.minTimeExitS, st.exitValue + delta))
            case .water:
                st.exitValue = min(AdvancedCurveSpec.maxWaterExitTenths, max(AdvancedCurveSpec.minWaterExitTenths, st.exitValue + delta * 10))
            }
        }
    }

    private func stepSafetyTimeout(idx: Int, delta: Int) {
        let cur = spec.effectiveSafetyTimeoutS(index: idx)
        mutateStage(idx: idx) { st in
            st.safetyTimeoutS = min(AdvancedCurveSpec.maxSafetyTimeoutS, max(AdvancedCurveSpec.minSafetyTimeoutS, cur + delta))
        }
    }

    private func stepSafetyWater(idx: Int, delta: Int) {
        let cur = spec.effectiveSafetyWaterMl(index: idx)
        mutateStage(idx: idx) { st in
            st.safetyWaterMl = min(AdvancedCurveSpec.maxSafetyWaterMl, max(AdvancedCurveSpec.minSafetyWaterMl, cur + delta))
        }
    }

    private func resetSafety(idx: Int) {
        mutateStage(idx: idx) { st in
            st.safetyTimeoutS = nil
            st.safetyWaterMl = nil
        }
    }

    private func addStage() {
        guard spec.stages.count < AdvancedCurveSpec.maxStages else { return }
        var copy = spec
        let prev = copy.stages.last
        let action: AdvStageAction = (prev?.action == .flow || copy.primaryMode == .flow) ? .flow : .pressureConst
        let lastExit = prev?.exitType == .weight ? (prev?.exitValue ?? 0) : copy.finalTargetWeightHundredthsGram
        let newStage = AdvCurveStage(name: "", action: action,
                                     targetTenths: action == .flow ? 25 : 90,
                                     exitType: .weight,
                                     exitValue: min(AdvancedCurveSpec.maxWeightExitHG, max(lastExit + 500, 500)))
        copy.stages.append(newStage)
        spec = copy.normalized()
        selectedIndex = spec.stages.count - 1
        safetyExpanded = false
    }

    private func duplicateSelected() {
        guard spec.stages.count < AdvancedCurveSpec.maxStages else { return }
        let idx = selectedIdxSafe
        var copy = spec
        var clone = copy.stages[idx]
        if clone.exitType == .weight {
            clone.exitValue = min(AdvancedCurveSpec.maxWeightExitHG, clone.exitValue + 500)
        }
        copy.stages.insert(clone, at: idx + 1)
        spec = copy.normalized()
        selectedIndex = idx + 1
        safetyExpanded = false
    }

    private func deleteSelected() {
        guard spec.stages.count > 1 else { return }
        let idx = selectedIdxSafe
        var copy = spec
        copy.stages.remove(at: idx)
        spec = copy.normalized()
        selectedIndex = min(idx, spec.stages.count - 1)
        safetyExpanded = false
    }
}

// MARK: - 小部件

struct StepRoundButton: View {
    let systemName: String
    var size: CGFloat = 38
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(Theme.studioInk(scheme))
                .frame(width: size, height: size)
                .background(Circle().fill(Theme.studioPage(scheme)))
                .overlay(Circle().stroke(Theme.studioBorder(scheme), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 曲线预览画布（阶段示意图）

struct AdvCurvePreviewCanvas: View {
    let spec: AdvancedCurveSpec
    let selectedIndex: Int
    let scheme: ColorScheme

    var body: some View {
        Canvas { ctx, size in
            let stages = spec.stages
            guard !stages.isEmpty else { return }
            let n = stages.count
            let segW = size.width / CGFloat(n)
            let top: CGFloat = 26
            let bottom: CGFloat = 34
            let chartH = max(10, size.height - top - bottom)
            // 基线
            var baseline = Path()
            baseline.move(to: CGPoint(x: 0, y: top + chartH))
            baseline.addLine(to: CGPoint(x: size.width, y: top + chartH))
            ctx.stroke(baseline, with: .color(Theme.studioBorder(scheme)), style: StrokeStyle(lineWidth: 1))

            for (i, st) in stages.enumerated() {
                let x0 = CGFloat(i) * segW
                let midX = x0 + segW / 2
                let active = i == selectedIndex
                let frac: CGFloat
                let color: Color
                switch st.action {
                case .flow:
                    frac = CGFloat(st.targetTenths) / 100.0
                    color = Theme.flowTeal
                case .pressureConst, .pressureFollow:
                    frac = CGFloat(st.targetTenths) / 120.0
                    color = Theme.pressureBlue
                case .bloom:
                    frac = 0.08
                    color = Theme.studioMuted(scheme)
                }
                let barW = max(6, segW * 0.36)
                let barH = max(4, chartH * min(1.0, max(0.04, frac)))
                let rect = CGRect(x: midX - barW / 2, y: top + chartH - barH, width: barW, height: barH)
                let path = Path(roundedRect: rect, cornerRadius: barW / 2)
                if st.action.isBloom {
                    ctx.fill(path, with: .color(color.opacity(0.25)))
                    ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                } else {
                    ctx.fill(path, with: .color(color.opacity(active ? 1.0 : 0.55)))
                }
                if st.action == .pressureFollow {
                    // 跟随：顶部加一条小横线示意缓变
                    var cap = Path()
                    cap.move(to: CGPoint(x: rect.minX + 2, y: rect.minY - 4))
                    cap.addLine(to: CGPoint(x: rect.maxX - 2, y: rect.minY - 4))
                    ctx.stroke(cap, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                }
                // 段间分隔线
                if i > 0 {
                    var sep = Path()
                    sep.move(to: CGPoint(x: x0, y: top))
                    sep.addLine(to: CGPoint(x: x0, y: top + chartH))
                    ctx.stroke(sep, with: .color(Theme.studioBorder(scheme)), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                }
                // 顶部编号
                let idxText = Text(String(format: "#%02d", i + 1))
                    .font(.system(size: 10, weight: active ? .bold : .medium, design: .monospaced))
                    .foregroundColor(active ? Theme.studioInk(scheme) : Theme.studioMuted(scheme))
                ctx.draw(idxText, at: CGPoint(x: midX, y: 10), anchor: .center)
                // 底部切段值
                let exitText: String
                switch st.exitType {
                case .weight: exitText = String(format: "%.1fg", Double(st.exitValue) / 100.0)
                case .time: exitText = "\(st.exitValue)s"
                case .water: exitText = String(format: "%.0fmL", Double(st.exitValue) / 10.0)
                }
                let valText = Text(exitText)
                    .font(.system(size: 10, weight: active ? .bold : .regular))
                    .foregroundColor(active ? Theme.studioInk(scheme) : Theme.studioMuted(scheme))
                ctx.draw(valText, at: CGPoint(x: midX, y: size.height - 12), anchor: .center)
            }
        }
    }
}
