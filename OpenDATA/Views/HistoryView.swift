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
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(shot.profileName).font(.subheadline.bold()).lineLimit(1)
                    if shot.isMock { Text("演示").font(.system(size: 9)).padding(.horizontal, 4).background(Color.orange.opacity(0.2)).clipShape(Capsule()) }
                }
                Text(shot.startedAt.formatted(date: .abbreviated, time: .shortened) + (shot.beanName.isEmpty ? "" : " · " + shot.beanName))
                    .font(.caption).foregroundStyle(Theme.adaptiveMuted)
                Text(String(format: "出液 %.1fg · 时长 %.0fs · 峰值 %.1fbar", shot.measuredYieldG, shot.durationS, shot.peakPressure))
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
                            HStack(spacing: 10) {
                                statBox("液重", String(format: "%.1fg", s.measuredYieldG))
                                statBox("时长", String(format: "%.0fs", s.durationS))
                                statBox("峰值压力", String(format: "%.1fbar", s.peakPressure))
                            }
                            CurveChartView(profile: s.profileSnapshot, samples: s.samples, showTargets: false, showWeight: true, compact: false, height: 220)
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
                                     ? "水温 \(p.brewTempC)°C · 目标 \(Int(p.finishValue))\(p.finishKind == .weight ? "g" : "mL") · 原生 128 点无损轨迹"
                                     : "水温 \(p.brewTempC)°C · 目标 \(Int(p.finishValue))\(p.finishKind == .weight ? "g" : "mL") · \(p.stages.count) 阶段").font(.caption).foregroundStyle(Theme.adaptiveMuted)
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
                            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                                let maxT = max(a.samples.last?.time ?? 0, b.samples.last?.time ?? 0, 10) * 1.04
                                let frac = Double((g.location.x - 26) / max(20, plotWidth - 50))
                                cursorTime = min(maxT, max(0, frac * maxT))
                            })
                        Text("蓝线＝杯 A 压力 · 橙实线＝杯 B 压力 · 绿线＝A 液重 · 橙虚线＝B 液重（按住拖动对齐同一秒）")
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
