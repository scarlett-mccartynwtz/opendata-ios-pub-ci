import SwiftUI
import OpenDATACore

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @State private var compareA: UUID? = nil
    @State private var compareB: UUID? = nil
    @State private var showCompareSheet = false
    @State private var exportURL: URL? = nil

    private var accent: OHThemeKey { OHThemeKey.fromStored(model.settings.accentName) }

    var body: some View {
        NavigationStack {
            Group {
                if model.shots.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        Image(systemName: "chart.xyaxis.line").font(.system(size: 44)).foregroundStyle(Theme.adaptiveMuted)
                        Text("还没有萃取记录").font(.headline)
                        Text("完成一杯 DATA-S 曲线萃取后，压力/流量/温度与液重采样会自动归档到这里，支持口味复盘与双杯对比。")
                            .font(.caption).foregroundStyle(Theme.adaptiveMuted).multilineTextAlignment(.center).padding(.horizontal, 36)
                        Button("去萃取一杯") { model.openExtraction(profile: model.selectedProfile) }
                            .buttonStyle(.borderedProminent).tint(accent.accent)
                        Spacer()
                    }
                } else {
                    List {
                        Section {
                            HStack {
                                Button {
                                    if model.shots.count >= 2 {
                                        compareA = model.shots[0].id
                                        compareB = model.shots[1].id
                                        showCompareSheet = true
                                    } else { model.showToast("至少需要 2 条萃取记录才能对比") }
                                } label: {
                                    Label("对比两杯萃取", systemImage: "rectangle.split.2x1").font(.caption.bold())
                                }.buttonStyle(.bordered).tint(accent.accent)

                                if let url = model.exportShotsCSVURL() {
                                    ShareLink(item: url) {
                                        Label("导出 CSV", systemImage: "square.and.arrow.up").font(.caption.bold())
                                    }.buttonStyle(.bordered)
                                }
                                Spacer()
                            }
                            .listRowBackground(Color.clear)
                        }

                        ForEach(model.shots) { shot in
                            NavigationLink(value: shot.id) {
                                ShotRowView(shot: shot, accent: accent)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    model.deleteShot(id: shot.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button("再来一杯（复刻方案）") { repeatShot(shot) }
                                Button(role: .destructive) { model.deleteShot(id: shot.id) } label: { Label("删除记录", systemImage: "trash") }
                            }
                        }
                    }
                }
            }
            .background(Theme.pageBg(for: scheme))
            .navigationTitle("萃取历史")
            .navigationDestination(for: UUID.self) { id in ShotDetailView(shotID: id) }
            .sheet(isPresented: $showCompareSheet) {
                ShotCompareSheet(shotIDA: $compareA, shotIDB: $compareB)
            }
        }
    }

    private func repeatShot(_ shot: ShotRecord) {
        model.openExtraction(profile: brewProfileForRepeating(shot))
    }

    private func brewProfileForRepeating(_ s: ShotRecord) -> BrewProfile {
        if s.profileSnapshot.usesRecordingCurve { return s.profileSnapshot }
        let isFree = s.profileName.contains("手滑") || s.profileName.contains("自由")
        if isFree, s.samples.count >= 10 {
            let mode: StagePriority = s.profileName.contains("变流") ? .flow : .pressure
            let pts = s.samples.map { FreeCurvePoint(tMs: Int(($0.time * 1000).rounded()), pressure: $0.pressure, flow: $0.flow, volumeMl: $0.volume, weightG: $0.weight) }
            if let built = FreeCurveLosslessBuilder.build(recording: FreeCurveRecording(mode: mode, points: pts), brewTempC: s.profileSnapshot.brewTempC, name: s.profileName, finishKind: .volume, finishValue: max(30.0, (s.samples.last?.volume ?? 80))) {
                return built
            }
        }
        return s.profileSnapshot
    }
}

private struct ShotRowView: View {
    var shot: ShotRecord
    var accent: OHThemeKey
    private var rowSubtitle: String {
        let dateStr = shot.startedAt.formatted(date: .abbreviated, time: .shortened)
        let b = shot.beanName.trimmingCharacters(in: .whitespaces)
        if !b.isEmpty && b != "当前咖啡豆" && b != "未指定豆" {
            return dateStr + " · " + b
        }
        if shot.doseG > 0 { return dateStr + String(format: " · %.0fg 粉", shot.doseG) }
        return dateStr
    }
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(shot.profileName).font(.subheadline.bold()).lineLimit(1)
                    if shot.isMock { Text("演示").font(.system(size: 9)).padding(.horizontal, 4).background(Color.orange.opacity(0.2)).clipShape(Capsule()) }
                }
                Text(rowSubtitle)
                    .font(.caption).foregroundStyle(Theme.adaptiveMuted)
                Text(shot.yieldIsPumpedEstimate == true
                     ? String(format: "泵水估算 %.0fmL · 时长 %.0fs · 峰值 %.1fbar", shot.measuredYieldG, shot.durationS, shot.peakPressure)
                     : String(format: "出液 %.1fg · 时长 %.0fs · 峰值 %.1fbar", shot.measuredYieldG, shot.durationS, shot.peakPressure))
                    .font(.caption2).foregroundStyle(Theme.adaptiveMuted)
                if !shot.tasteTags.isEmpty {
                    Text(shot.tasteTags.joined(separator: " · ")).font(.caption2).foregroundStyle(accent.accent)
                }
            }
            Spacer()
            if !shot.aiReview.isEmpty { Image(systemName: "sparkles").foregroundStyle(accent.accent).font(.caption) }
        }
    }
}

struct ShotDetailView: View {
    var shotID: UUID
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var aiBusy = false
    @State private var confirmDelete = false
    @State private var showCupLabel = false

    private var shot: ShotRecord? { model.shots.first(where: { $0.id == shotID }) }
    private var accent: OHThemeKey { OHThemeKey.fromStored(model.settings.accentName) }

    var body: some View {
        Group {
            if let s = shot {
                ScrollView {
                    VStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(s.profileName).font(.title2.bold())
                            Text(s.startedAt.formatted(date: .long, time: .standard)).font(.caption).foregroundStyle(Theme.adaptiveMuted)
                            if let meta = beanMetaLine(s) { Text(meta).font(.caption).foregroundStyle(Theme.adaptiveMuted) }
                            HStack(spacing: 10) {
                                statBox(s.yieldIsPumpedEstimate == true ? "泵水估算" : "液重",
                                        s.yieldIsPumpedEstimate == true ? String(format: "%.0fmL", s.measuredYieldG) : String(format: "%.1fg", s.measuredYieldG))
                                statBox("时长", String(format: "%.0fs", s.durationS))
                                statBox("峰值压力", String(format: "%.1fbar", s.peakPressure))
                            }
                            ShotReplayCurveChart(shot: s, fallbackScaleFlow: model.isCurrentFlowScaleMeasured())
                        }.cardStyle()

                        VStack(alignment: .leading, spacing: 10) {
                            Text("口味反馈与评分").font(.headline)
                            HStack {
                                ForEach(1...5, id: \.self) { star in
                                    Image(systemName: star <= s.rating ? "star.fill" : "star").foregroundStyle(Color.orange)
                                        .onTapGesture { model.updateShotMeta(id: s.id, rating: star) }
                                }
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76))], spacing: 6) {
                                ForEach(TasteFeedback.quickTags, id: \.self) { tag in
                                    Button { toggleTag(tag, shot: s) } label: {
                                        Text(tag).font(.caption).padding(.horizontal, 8).padding(.vertical, 5).frame(maxWidth: .infinity)
                                            .background(s.tasteTags.contains(tag) ? accent.selectedBg : Theme.softCard)
                                            .foregroundStyle(s.tasteTags.contains(tag) ? accent.accent : Theme.ink).clipShape(Capsule())
                                    }.buttonStyle(.plain)
                                }
                            }
                        }.cardStyle()

                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("AI 复盘评价").font(.headline)
                                Spacer()
                                Button(s.aiReview.isEmpty ? "生成复盘" : "重新生成") {
                                    aiBusy = true
                                    Task { _ = await model.requestManualAIReview(for: s); aiBusy = false }
                                }.font(.caption.bold()).disabled(aiBusy || !model.ai.hasAPIKey)
                            }
                            if aiBusy { ProgressView() }
                            if !s.aiReview.isEmpty {
                                Text(s.aiReview).font(.subheadline).foregroundStyle(Color.primary)
                            } else {
                                Text(model.ai.hasAPIKey ? "点击右上角生成 AI 复盘，模型将读取这一杯的精确采样曲线。" : "在「设置 → AI 助手」选择服务商并填入 API Key 后可用 AI 复盘。")
                                    .font(.caption).foregroundStyle(Theme.adaptiveMuted)
                            }
                            HStack(spacing: 10) {
                                Button("打开复盘草稿") {
                                    model.reviewDraftLaunch = ReviewDraftLaunch(shotID: s.id, initialText: s.aiReview, initialRating: s.rating, initialTags: s.tasteTags)
                                }.font(.caption).buttonStyle(.bordered)
                                Button("让 AI 对比/建议") {
                                    model.presentAIChat(prompt: OHAIPolicy.templates[2].prompt, shotID: s.id)
                                }.font(.caption).buttonStyle(.bordered).tint(accent.accent)
                            }
                        }.cardStyle()

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("原始参数与备注").font(.headline)
                                Spacer()
                                Button("调整参数…") {
                                    model.reviewDraftLaunch = ReviewDraftLaunch(shotID: s.id, initialText: s.aiReview, initialRating: s.rating, initialTags: s.tasteTags)
                                }.font(.caption).foregroundStyle(accent.accent)
                            }
                            Text("研磨/冲煮笔记：\(s.notes.isEmpty ? "暂无" : s.notes)").font(.caption).foregroundStyle(Theme.adaptiveMuted)
                            let p = s.profileSnapshot
                            if true {
                                Text(p.usesRecordingCurve
                                     ? "水温 \(p.brewTempC)°C · 目标 \(Int(p.finishValue))\(p.finishKind == .weight ? "g" : "mL") · 无损手滑轨迹"
                                     : "水温 \(p.brewTempC)°C · 目标 \(Int(p.finishValue))\(p.finishKind == .weight ? "g" : "mL") · \(p.stages.count) 阶段").font(.caption).foregroundStyle(Theme.adaptiveMuted)
                            Text("计量来源：\(s.yieldIsPumpedEstimate == true ? "未连电子秤，出液量按机器泵水累计差值估算(mL)" : "电子秤实称净液重(g)")；流速口径：\(((s.flowIsScaleMeasured ?? model.isCurrentFlowScaleMeasured()) ? "电子秤出液流速(g/s)" : "机器泵端流量(mL/s)"))")
                                .font(.caption2).foregroundStyle(Theme.adaptiveMuted).fixedSize(horizontal: false, vertical: true)
                            }
                        }.cardStyle()

                        VStack(spacing: 10) {
                            Button {
                                let target = profileForRepeat(s)
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    model.openExtraction(profile: target)
                                }
                            } label: {
                                Label("再来一杯（按此杯参数开萃）", systemImage: "arrow.clockwise")
                                    .font(.subheadline.bold()).frame(maxWidth: .infinity).padding(.vertical, 12)
                                    .foregroundColor(Theme.studioOnPrimary(scheme)).background(Theme.studioPrimary(scheme)).clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            HStack(spacing: 12) {
                                if let shareURL = model.cachedProfileShareURL(profileForRepeat(s)) {
                                    ShareLink(item: shareURL) {
                                        Label("分享曲线参数", systemImage: "square.and.arrow.up").font(.caption.weight(.medium)).frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.bordered)
                                }
                                Button(role: .destructive) {
                                    confirmDelete = true
                                } label: {
                                    Label("删除此条记录", systemImage: "trash").font(.caption.weight(.medium)).frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                            }
                            if let note = BeanDialInNote.from(doseG: s.doseG, yieldG: s.measuredYieldG, yieldIsVolumeEstimate: s.yieldIsPumpedEstimate == true, durationS: s.durationS, rating: s.rating, grindNote: s.grindNoteForNoteCard, nextAdjustment: s.nextAdjustmentForNoteCard) {
                                BeanDialInNoteCard(note: note, accentColor: OHThemeKey.fromStored(model.settings.accentName).accent)
                            }
                            Button {
                                showCupLabel = true
                            } label: {
                                Label("生成曲线杯贴 / 蓝牙打印（小票机 · 硕方 T50）", systemImage: "tag")
                                    .font(.caption.weight(.semibold)).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }.cardStyle()
                    }.padding(14)
                }
            } else { Text("记录不存在") }
        }
        .background(Theme.adaptivePageBg)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showCupLabel) {
            if let s = shot { CupLabelSheet(shot: s).environmentObject(model) }
        }
        .alert("删除这条萃取记录？", isPresented: $confirmDelete) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                model.deleteShot(id: shotID)
                dismiss()
            }
        } message: {
            Text("删除后将从本机萃取历史中移除，不可恢复。需要留档可先「分享曲线参数」。")
        }
    }

    @Environment(\.colorScheme) private var scheme

    private func profileForRepeat(_ s: ShotRecord) -> BrewProfile {
        if s.profileSnapshot.usesRecordingCurve { return s.profileSnapshot }
        let isFree = s.profileName.contains("手滑") || s.profileName.contains("自由")
        if isFree, s.samples.count >= 10 {
            let mode: StagePriority = s.profileName.contains("变流") ? .flow : .pressure
            let pts = s.samples.map { FreeCurvePoint(tMs: Int(($0.time * 1000).rounded()), pressure: $0.pressure, flow: $0.flow, volumeMl: $0.volume, weightG: $0.weight) }
            if let built = FreeCurveLosslessBuilder.build(recording: FreeCurveRecording(mode: mode, points: pts), brewTempC: s.profileSnapshot.brewTempC, name: s.profileName, finishKind: .volume, finishValue: max(30.0, (s.samples.last?.volume ?? 80))) {
                return built
            }
        }
        return s.profileSnapshot
    }

    private func beanMetaLine(_ s: ShotRecord) -> String? {
        var parts: [String] = []
        let b = s.beanName.trimmingCharacters(in: .whitespaces)
        if !b.isEmpty && b != "当前咖啡豆" && b != "未指定豆" { parts.append("豆子：\(b)") }
        if s.doseG > 0 { parts.append(String(format: "粉量 %.1fg", s.doseG)) }
        if s.doseG > 0 && s.measuredYieldG > 0 { parts.append(String(format: "粉水比 1:%.2f", s.measuredYieldG / s.doseG)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func statBox(_ title: String, _ val: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(Theme.muted)
            Text(val).font(.subheadline.bold()).foregroundStyle(Theme.ink)
        }.frame(maxWidth: .infinity).padding(8).background(Theme.softCard).clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func toggleTag(_ tag: String, shot: ShotRecord) {
        var tags = shot.tasteTags
        if tags.contains(tag) { tags.removeAll { $0 == tag } } else { tags.append(tag) }
        model.updateShotFeedback(id: shot.id, tags: tags, note: shot.notes)
    }
}

struct ReviewDraftSheet: View {
    var launch: ReviewDraftLaunch
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var rating = 0
    @State private var tags: Set<String> = []
    @State private var notes = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("复盘草稿（确认保存后才写入萃取记录）") {
                    TextEditor(text: $text).frame(minHeight: 120)
                    HStack {
                        Text("评分")
                        Spacer()
                        ForEach(1...5, id: \.self) { i in
                            Image(systemName: i <= rating ? "star.fill" : "star").foregroundStyle(Color.orange).onTapGesture { rating = i }
                        }
                    }
                }
                Section("口味标签") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 80))]) {
                        ForEach(TasteFeedback.quickTags, id: \.self) { t in
                            Text(t).font(.caption).padding(6).frame(maxWidth: .infinity)
                                .background(tags.contains(t) ? Theme.selectedSoft : Color(uiColor: .secondarySystemGroupedBackground))
                                .clipShape(Capsule())
                                .onTapGesture { if tags.contains(t) { tags.remove(t) } else { tags.insert(t) } }
                        }
                    }
                }
                Section("补充调整备注") {
                    TextField("如：下次研磨调细 1 格 / 预浸延长 3s", text: $notes)
                }
            }
            .navigationTitle("复盘编辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        model.updateShotReview(id: launch.shotID, text: text)
                        model.updateShotMeta(id: launch.shotID, rating: rating, tags: Array(tags), notes: notes.isEmpty ? nil : notes)
                        if let pid = launch.sourceProposalID { model.completeProposalSource(pid) }
                        model.showToast("复盘草稿已保存")
                        dismiss()
                    }
                }
            }
            .onAppear {
                let s = model.shots.first(where: { $0.id == launch.shotID })
                text = launch.initialText.isEmpty ? (s?.aiReview ?? "") : launch.initialText
                rating = launch.initialRating > 0 ? launch.initialRating : (s?.rating ?? 0)
                tags = Set(launch.initialTags.isEmpty ? (s?.tasteTags ?? []) : launch.initialTags)
                notes = s?.notes ?? ""
            }
        }
    }
}

struct ShotCompareSheet: View {
    @Binding var shotIDA: UUID?
    @Binding var shotIDB: UUID?
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var cursorTime: Double? = nil
    @State private var plotWidth: CGFloat = 320

    private var a: ShotRecord? { model.shots.first(where: { $0.id == shotIDA }) }
    private var b: ShotRecord? { model.shots.first(where: { $0.id == shotIDB }) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    HStack(spacing: 12) {
                        Picker("第一杯", selection: $shotIDA) {
                            ForEach(model.shots) { s in Text(s.profileName).tag(s.id as UUID?) }
                        }
                        Picker("第二杯", selection: $shotIDB) {
                            ForEach(model.shots) { s in Text(s.profileName).tag(s.id as UUID?) }
                        }
                    }
                    if let a, let b {
                        CurveChartView(profile: a.profileSnapshot, samples: a.samples, showTargets: false, showWeight: true, compact: false, height: 220, compareSamples: b.samples, compareCursorTime: cursorTime)
                            .background(GeometryReader { geo in
                                Color.clear
                                    .onAppear { plotWidth = geo.size.width }
                                    .onChange(of: geo.size.width) { plotWidth = $0 }
                            })
                            .contentShape(Rectangle())
                            .gesture(
                                LongPressGesture(minimumDuration: 0.22)
                                    .sequenced(before: DragGesture(minimumDistance: 0))
                                    .onChanged { value in
                                        guard case .second(true, let drag?) = value else { return }
                                        let maxT = max(a.samples.last?.time ?? 0, b.samples.last?.time ?? 0, 10) * 1.04
                                        let frac = Double((drag.location.x - 26) / max(20, plotWidth - 50))
                                        cursorTime = min(maxT, max(0, frac * maxT))
                                    }
                                    .onEnded { _ in cursorTime = nil }
                            )
                        Text("蓝线＝杯 A 压力 · 橙实线＝杯 B 压力 · 绿线＝A 液重 · 橙虚线＝B 液重（长按后拖动对齐同一秒，松手清除）")
                            .font(.caption2).foregroundStyle(Theme.adaptiveMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let ct = cursorTime {
                            compareCursorCard(a: a, b: b, t: ct)
                        }
                        let d = ShotDeltaSummary.between(a, b)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("差值汇总（B − A）").font(.subheadline.bold())
                            HStack(spacing: 10) {
                                deltaBox("Δ 液重", String(format: "%+.1f g", d.deltaYieldG))
                                deltaBox("Δ 时长", String(format: "%+.1f s", d.deltaDurationS))
                            }
                            HStack(spacing: 10) {
                                deltaBox("Δ 峰值压力", String(format: "%+.2f bar", d.deltaPeakPressure))
                                deltaBox("Δ 平均压力", String(format: "%+.2f bar", d.deltaAvgPressure))
                            }
                        }
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading).cardStyle()
                        HStack(spacing: 12) {
                            compareCol("杯 A", a)
                            compareCol("杯 B", b)
                        }
                        Button("让 AI 分析两杯差异与口感原因") {
                            model.presentAIChat(prompt: OHAIPolicy.templates[3].prompt)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent).tint(Theme.accent(model.settings.accentName))
                    }
                }.padding(16)
            }
            .navigationTitle("两杯萃取对比")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } } }
        }
    }

    private func sampleAt(_ t: Double, in arr: [BrewSample]) -> BrewSample? {
        guard let first = arr.first, let last = arr.last else { return nil }
        if t <= first.time { return first }
        if t >= last.time { return last }
        for i in 1..<arr.count where arr[i].time >= t {
            let s0 = arr[i - 1], s1 = arr[i]
            let span = s1.time - s0.time
            if span <= 0.0001 { return s1 }
            let r = (t - s0.time) / span
            var out = s0
            out.time = t
            out.pressure = s0.pressure + (s1.pressure - s0.pressure) * r
            out.flow = s0.flow + (s1.flow - s0.flow) * r
            out.weight = s0.weight + (s1.weight - s0.weight) * r
            out.temp = s0.temp + (s1.temp - s0.temp) * r
            out.volume = s0.volume + (s1.volume - s0.volume) * r
            return out
        }
        return last
    }

    private func compareCursorCard(a: ShotRecord, b: ShotRecord, t: Double) -> some View {
        let sa = sampleAt(t, in: a.samples)
        let sb = sampleAt(t, in: b.samples)
        let pa = sa?.pressure ?? 0, pb = sb?.pressure ?? 0
        let wa = sa?.weight ?? 0, wb = sb?.weight ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            Text(String(format: "游标对齐 t = %.1fs（松手保留，重新拖动更新）", t)).font(.caption.bold())
            Text(String(format: "A：%.2f bar / %.1f g    B：%.2f bar / %.1f g", pa, wa, pb, wb)).font(.caption.monospacedDigit())
            Text(String(format: "此刻差值：压力 %+.2f bar · 液重 %+.1f g", pb - pa, wb - wa)).font(.caption.monospacedDigit()).foregroundStyle(Theme.adaptiveMuted)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).cardStyle()
    }

    private func deltaBox(_ title: String, _ val: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2).foregroundStyle(Theme.adaptiveMuted)
            Text(val).font(.subheadline.bold().monospacedDigit())
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.softCard).clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func compareCol(_ title: String, _ s: ShotRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.bold())
            Text(s.profileName).font(.caption).foregroundStyle(Theme.adaptiveMuted)
            Text("液重 \(String(format: "%.1f", s.measuredYieldG))g").font(.caption)
            Text("时长 \(String(format: "%.0f", s.durationS))s").font(.caption)
            Text("峰值 \(String(format: "%.1f", s.peakPressure))bar").font(.caption)
            Text("标签：\(s.tasteTags.joined(separator: "、"))").font(.caption2).foregroundStyle(Theme.adaptiveMuted)
        }.frame(maxWidth: .infinity, alignment: .leading).cardStyle()
    }
}


// MARK: - 历史复盘完整曲线图（压力 + 流速(g/s或mL/s) + 出液量/泵水量 + 水温，带图例与精确量程）

private struct ShotReplayCurveChart: View {
    var shot: ShotRecord
    var fallbackScaleFlow: Bool

    @State private var showPressure = true
    @State private var showFlow = true
    @State private var showYield = true
    @State private var showTemp = true

    private var samples: [BrewSample] { shot.samples }
    private var flowUsesScale: Bool { shot.flowIsScaleMeasured ?? fallbackScaleFlow }
    private var flowUnit: String { flowUsesScale ? "g/s" : "mL/s" }
    private var yieldUsesWaterMl: Bool { shot.yieldIsPumpedEstimate == true }

    private func yieldValue(_ s: BrewSample, baseVol: Double) -> Double {
        yieldUsesWaterMl ? max(0, s.volume - baseVol) : max(0, s.weight)
    }

    private var maxDuration: Double { max(1.0, samples.last?.time ?? shot.durationS) }
    private var peakP: Double { max(1, samples.map { $0.pressure }.max() ?? shot.peakPressure) }
    private var pressureAxisMax: Double { max(12.0, (peakP / 3.0).rounded(.up) * 3.0) }
    private var peakFlow: Double { samples.map { $0.flow }.max() ?? shot.peakFlow }
    private var flowAxisMax: Double { max(flowUsesScale ? 4.0 : 4.0, (peakFlow * 1.15).rounded(.up)) }
    private var baseVolume: Double { samples.first?.volume ?? 0 }
    private var yieldAxisMax: Double { max(10.0, (samples.map { yieldValue($0, baseVol: baseVolume) }.max() ?? 1) * 1.12) }
    private var avgFlow: Double {
        guard !samples.isEmpty else { return 0 }
        return samples.map { $0.flow }.reduce(0, +) / Double(samples.count)
    }
    private var tempMin: Double {
        let vals = samples.map { $0.temp }.filter { $0 > 5 }
        return vals.isEmpty ? 80 : max(0, (vals.min() ?? 80) - 4)
    }
    private var tempMax: Double {
        let vals = samples.map { $0.temp }.filter { $0 > 5 }
        return vals.isEmpty ? 100 : min(110, (vals.max() ?? 96) + 3)
    }

    private func legendChip(title: String, value: String, color: Color, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Circle().fill(on ? color : Color.gray.opacity(0.35)).frame(width: 7, height: 7)
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(on ? Theme.ink : Theme.adaptiveMuted)
                Text(value).font(.system(size: 10)).foregroundStyle(Theme.adaptiveMuted)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(on ? color.opacity(0.10) : Color.gray.opacity(0.06))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .leading)], alignment: .leading, spacing: 6) {
                legendChip(title: "压力", value: String(format: "%.1fbar", peakP), color: Theme.pressureBlue, on: showPressure) { showPressure.toggle() }
                legendChip(title: "流速", value: String(format: "%.1f%@", peakFlow, flowUnit), color: Color.orange, on: showFlow) { showFlow.toggle() }
                legendChip(title: yieldUsesWaterMl ? "泵水量" : "液重",
                           value: yieldUsesWaterMl ? String(format: "%.0fmL", yieldAxisMax / 1.12) : String(format: "%.1fg", yieldAxisMax / 1.12),
                           color: Theme.waterGreen, on: showYield) { showYield.toggle() }
                legendChip(title: "水温", value: String(format: "%.0f°C", Double(shot.profileSnapshot.brewTempC)), color: Color.purple, on: showTemp) { showTemp.toggle() }
            }

            Canvas { ctx, size in
                let leftPad: CGFloat = 26
                let rightPad: CGFloat = 34
                let topPad: CGFloat = 10
                let bottomPad: CGFloat = 22
                let w = max(1, size.width - leftPad - rightPad)
                let h = max(1, size.height - topPad - bottomPad)
                let totalH = topPad + h
                let maxT = maxDuration
                func xAt(_ t: Double) -> CGFloat { leftPad + CGFloat(max(0, min(1, t / maxT))) * w }
                func yPressure(_ v: Double) -> CGFloat { totalH - CGFloat(max(0, min(1, v / pressureAxisMax))) * h }
                func yFlow(_ v: Double) -> CGFloat { totalH - CGFloat(max(0, min(1, v / flowAxisMax))) * h }
                func yYield(_ v: Double) -> CGFloat { totalH - CGFloat(max(0, min(1, v / yieldAxisMax))) * h }
                func yTemp(_ v: Double) -> CGFloat {
                    let span = max(1, tempMax - tempMin)
                    return totalH - CGFloat(max(0, min(1, (v - tempMin) / span))) * h
                }

                // 网格与压力左轴刻度
                for step in stride(from: 0.0, through: pressureAxisMax, by: 3.0) {
                    let y = yPressure(step)
                    var grid = Path()
                    grid.move(to: CGPoint(x: leftPad, y: y))
                    grid.addLine(to: CGPoint(x: leftPad + w, y: y))
                    ctx.stroke(grid, with: .color(Theme.chartGrid.opacity(0.8)), lineWidth: 0.7)
                    ctx.draw(ctx.resolve(Text(String(format: "%.0f", step)).font(.system(size: 9)).foregroundColor(Theme.adaptiveMuted)),
                             at: CGPoint(x: leftPad / 2, y: y), anchor: .center)
                }
                // 右侧流速刻度（0 / 中值 / 峰值量程）
                for ratio in [0.0, 0.5, 1.0] {
                    let fv = flowAxisMax * ratio
                    let y = totalH - CGFloat(ratio) * h
                    ctx.draw(ctx.resolve(Text(String(format: "%.0f", fv)).font(.system(size: 9)).foregroundColor(Color.orange.opacity(0.85))),
                             at: CGPoint(x: leftPad + w + rightPad / 2, y: y), anchor: .center)
                }

                let totalDur = max(0.01, samples.last?.time ?? maxT)
                func drawLine(ctx: inout GraphicsContext, color: Color, width: CGFloat, dash: [CGFloat] = [], point: (BrewSample) -> (CGFloat, CGFloat)?) {
                    guard samples.count > 1 else { return }
                    var path = Path()
                    var started = false
                    for s in samples {
                        if let (px, py) = point(s) {
                            let pt = CGPoint(x: px, y: py)
                            if !started { path.move(to: pt); started = true } else { path.addLine(to: pt) }
                        }
                    }
                    ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash))
                }

                // 压力目标虚线（若有曲线快照目标参考意义则叠加浅色虚线，不喧宾夺主）
                drawLine(ctx: &ctx, color: Theme.waterGreen, width: 1.6) { s in
                    guard showYield else { return nil }
                    return (xAt(s.time), yYield(yieldValue(s, baseVol: baseVolume)))
                }
                drawLine(ctx: &ctx, color: Color.purple.opacity(0.75), width: 1.2, dash: [3, 3]) { s in
                    guard showTemp, s.temp > 5 else { return nil }
                    return (xAt(s.time), yTemp(s.temp))
                }
                drawLine(ctx: &ctx, color: Color.orange, width: 1.5) { s in
                    guard showFlow else { return nil }
                    return (xAt(s.time), yFlow(max(0, s.flow)))
                }
                drawLine(ctx: &ctx, color: Theme.pressureBlue, width: 2.2) { s in
                    guard showPressure else { return nil }
                    return (xAt(s.time), yPressure(s.pressure))
                }

                // 时间轴
                let timeLabelY = topPad + h + 12
                ctx.draw(ctx.resolve(Text("0s").font(.system(size: 9)).foregroundColor(Theme.adaptiveMuted)),
                         at: CGPoint(x: leftPad + 8, y: timeLabelY), anchor: .center)
                ctx.draw(ctx.resolve(Text(String(format: "%.0fs", totalDur / 2)).font(.system(size: 9)).foregroundColor(Theme.adaptiveMuted)),
                         at: CGPoint(x: leftPad + w / 2, y: timeLabelY), anchor: .center)
                ctx.draw(ctx.resolve(Text(String(format: "%.0fs", totalDur)).font(.system(size: 9)).foregroundColor(Theme.adaptiveMuted)),
                         at: CGPoint(x: leftPad + w - 10, y: timeLabelY), anchor: .center)
            }
            .frame(height: 230)
            .background(Theme.softCard.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            Text("量程：左轴压力 0–\(Int(pressureAxisMax)) bar · 右轴流速 0–\(String(format: "%.1f", flowAxisMax)) \(flowUnit) · \(yieldUsesWaterMl ? "泵水量满幅" : "液重满幅") 0–\(String(format: "%.1f", yieldAxisMax)) \(yieldUsesWaterMl ? "mL" : "g") · 水温 \(String(format: "%.0f", tempMin))–\(String(format: "%.0f", tempMax))°C（点击上方胶囊可显隐单条曲线）")
                .font(.system(size: 10)).foregroundStyle(Theme.adaptiveMuted).fixedSize(horizontal: false, vertical: true)

            let pList = samples.map { $0.pressure }
            let avgP = pList.isEmpty ? shot.avgPressure : pList.reduce(0, +) / Double(pList.count)
            Text(String(format: "均值压力 %.2f bar · 平均流速 %.2f %@ · 峰值流速 %.2f %@",
                        avgP, avgFlow, flowUnit, peakFlow, flowUnit))
                .font(.caption2).foregroundStyle(Theme.adaptiveMuted)
            Text(yieldUsesWaterMl
                 ? String(format: "计量方式：无秤泵水估算（%dmL 为本杯泵端累计净增水量）", Int(shot.measuredYieldG.rounded()))
                 : String(format: "计量方式：电子秤实称净出液（峰值液重 %.1fg）", samples.map { $0.weight }.max() ?? shot.measuredYieldG))
                .font(.caption2).foregroundStyle(Theme.adaptiveMuted)
        }
    }
}
