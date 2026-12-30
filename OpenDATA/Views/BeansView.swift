import SwiftUI
import OpenDATACore

struct BeansView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showAdd = false
    @State private var ledgerBatch: BeanBatch? = nil
    @State private var detailBatchID: UUID? = nil

    private var accent: OHThemeKey { OHThemeKey.fromStored(model.settings.accentName) }

    private var sortedBatches: [BeanBatch] {
        model.beanBatches.sorted { a, b in a.isPinned != b.isPinned ? a.isPinned : a.createdAt > b.createdAt }
    }

    var body: some View {
        NavigationStack {
            List {
                if model.preparedBean != nil {
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("本杯正在使用").font(.caption.bold()).foregroundStyle(accent.accent)
                                Text("\(model.preparedBean?.name ?? "") · 粉量 \(Int(model.settings.preparedDoseG))g").font(.subheadline.bold())
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 4) {
                                Button("取消准备") { model.prepareBean(nil) }.font(.caption)
                                if model.settings.skipDefaultBeanNextShot {
                                    Text("已跳过下一杯默认豆").font(.caption2).foregroundStyle(.orange)
                                }
                            }
                        }
                    }
                }

                if !model.settings.defaultBeanIDString.isEmpty {
                    Section {
                        HStack {
                            Label("默认豆已启用：\(model.beanBatches.first(where: { $0.id.uuidString == model.settings.defaultBeanIDString })?.name ?? "—")", systemImage: "star.circle.fill")
                                .font(.caption).foregroundStyle(accent.accent)
                            Spacer()
                            if !model.settings.skipDefaultBeanNextShot {
                                Button("下一杯跳过") { model.skipDefaultBeanForNextShot() }.font(.caption)
                            }
                        }
                    } footer: {
                        Text("默认豆在未指定豆时会自动绑定用于萃取与扣豆；单次跳过一杯后自动恢复。台账会记录扣豆来源。")
                    }
                }

                Section {
                    if sortedBatches.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("豆仓还是空的").font(.headline)
                            Text("手动添加豆袋信息，或让 DATA.AI 帮你整理豆袋文字生成入库草稿（不会未经确认自动入库）。")
                                .font(.caption).foregroundStyle(Theme.muted)
                            Button("让 AI 整理豆袋入库草稿") { model.presentAIChat(prompt: OHAIPolicy.templates[0].prompt) }
                                .font(.caption.bold()).buttonStyle(.bordered).tint(accent.accent)
                        }.padding(.vertical, 6)
                    }
                    ForEach(sortedBatches) { b in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(b.name).font(.headline)
                                if b.isPinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(accent.accent) }
                                if model.settings.defaultBeanIDString == b.id.uuidString { Text("默认豆").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(accent.accent.opacity(0.14)).foregroundStyle(accent.accent).clipShape(Capsule()) }
                                Spacer()
                                Text(b.restStatusText()).font(.caption2).foregroundStyle(accent.accent)
                            }
                            Text([b.roaster, b.origin, b.process, b.roastLevel].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(Theme.muted)
                            if !b.flavorNotes.isEmpty { Text("风味：\(b.flavorNotes)").font(.caption2).foregroundStyle(Theme.muted) }
                            HStack {
                                Text("剩余 \(Int(b.remainingGrams)) g / 每份 \(Int(b.doseGrams)) g").font(.caption.bold())
                                Spacer()
                                Button("详情") { detailBatchID = b.id }.font(.caption)
                                Button("出入库") { ledgerBatch = b }.font(.caption)
                                Button(model.preparedBean?.id == b.id ? "已准备" : "准备本杯") {
                                    model.prepareBean(b, doseG: b.doseGrams)
                                }
                                .font(.caption).buttonStyle(.bordered).tint(accent.accent)
                            }
                        }
                        .padding(.vertical, 4)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { model.deleteBeanBatch(id: b.id) } label: { Label("删除", systemImage: "trash") }
                            Button { var c = b; c.isPinned.toggle(); model.saveBeanBatch(c) } label: { Label("置顶", systemImage: "pin") }.tint(.orange)
                        }
                    }
                } header: {
                    HStack { Text("咖啡豆批次 (\(model.beanBatches.count))"); Spacer(); Button("今日豆单") { model.activeBeanBarVisible = true }.font(.caption.weight(.semibold)); Button("＋ 新增") { model.beanFormDraft = BeanBatch(name: "") } }
                }
            }
            .navigationTitle("豆子库存")
            .sheet(item: $ledgerBatch) { b in StockAdjustSheet(batch: b) }
            .sheet(isPresented: Binding(get: { detailBatchID != nil }, set: { if !$0 { detailBatchID = nil } })) {
                if let id = detailBatchID { BeanDetailBentoSheet(batchID: id) }
            }
        }
    }
}

struct StockAdjustSheet: View {
    var batch: BeanBatch
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var delta: Double = 18
    @State private var isAdd = false

    var body: some View {
        NavigationStack {
            Form {
                Section("调整 \(batch.name) 库存") {
                    Picker("类型", selection: $isAdd) { Text("消耗/萃取扣减").tag(false); Text("补充/新入").tag(true) }.pickerStyle(.segmented)
                    Stepper("克数：\(Int(delta)) g", value: $delta, in: 5...2000, step: 5)
                }
                if !model.beanLedger.filter({ $0.batchId == batch.id }).isEmpty {
                    Section("最近台账") {
                        ForEach(model.beanLedger.filter { $0.batchId == batch.id }.prefix(8)) { e in
                            HStack { Text("\(e.kind)").font(.caption); Text(e.sourceLabel).font(.caption2).foregroundStyle(Theme.muted); Spacer(); Text(String(format: "%+.1fg", e.deltaGrams)).font(.caption.bold()) }
                        }
                    }
                }
            }
            .navigationTitle("豆量出入库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") { model.adjustBeanStock(id: batch.id, delta: isAdd ? delta : -delta); dismiss() }
                }
            }
        }
    }
}

struct BeanFormSheet: View {
    var initialBean: BeanBatch
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var b = BeanBatch(name: "")
    @State private var roastDate = Date()
    @State private var hasRoastDate = false
    @State private var priceText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("基础信息") {
                    TextField("豆名（必填）", text: $b.name)
                    TextField("烘焙商", text: $b.roaster)
                    TextField("产国 / 产区 / 庄园", text: $b.origin)
                    TextField("处理法（如水洗、日晒、厌氧蜜处理）", text: $b.process)
                    TextField("豆种（如瑰夏、铁皮卡）", text: $b.variety)
                    Picker("烘焙度", selection: $b.roastLevel) {
                        ForEach(["极浅烘", "浅烘", "浅中烘", "中烘", "中深烘", "深烘"], id: \.self) { Text($0).tag($0) }
                    }
                }
                Section("日期与养豆") {
                    Toggle("填写烘焙日期", isOn: $hasRoastDate)
                    if hasRoastDate { DatePicker("烘焙日期", selection: $roastDate, displayedComponents: .date) }
                    Stepper("目标养豆天数：\(b.restTargetDays) 天", value: $b.restTargetDays, in: 0...45)
                }
                Section("库存与冲煮") {
                    Stepper("入库总克数：\(Int(b.remainingGrams)) g", value: $b.remainingGrams, in: 0...3000, step: 10)
                    Stepper("单杯粉量：\(Int(b.doseGrams)) g", value: $b.doseGrams, in: 8...30, step: 0.5)
                    TextField("风味描述", text: $b.flavorNotes)
                    TextField("研磨参考备注", text: $b.grindNote)
                    TextField("价格（元，选填）", text: $priceText).keyboardType(.decimalPad)
                }
            }
            .navigationTitle("豆子入库 / 编辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存入库") {
                        guard !b.name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        b.roastDate = hasRoastDate ? roastDate : nil
                        b.price = Double(priceText)
                        model.saveBeanBatch(b)
                        // Clear any matching bean proposal from inbox
                        for p in model.inboxProposals where p.kind == .beanEntry && p.bean?.id == b.id {
                            model.dismissProposalFromInbox(p)
                        }
                        model.consumePreparedDoseIfNeeded()
                        dismiss()
                    }.disabled(b.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                b = initialBean
                hasRoastDate = initialBean.roastDate != nil
                if let d = initialBean.roastDate { roastDate = d }
                if let pr = initialBean.price { priceText = String(pr) }
            }
        }
    }
}


struct BeanDetailBentoSheet: View {
    var batchID: UUID
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var accent: OHThemeKey { OHThemeKey.fromStored(model.settings.accentName) }

    private func estimate(for b: BeanBatch) -> BeanCupEstimate {
        let lastBrewDose = model.shots.first(where: { $0.beanName == b.name && !$0.isMock && $0.doseG >= 3 })?.doseG
        let lastLedgerDose = model.beanLedger.first(where: { $0.batchId == b.id && $0.deltaGrams < 0 }).map { abs($0.deltaGrams) }
        let addedSum = model.beanLedger.filter { $0.batchId == b.id && $0.deltaGrams > 0 }.reduce(0.0) { $0 + $1.deltaGrams }
        let initG = max(b.remainingGrams, addedSum > 0 ? addedSum : b.remainingGrams)
        let isPourOver = b.brewStyle.localizedCaseInsensitiveContains("手冲") || b.brewStyle.localizedCaseInsensitiveContains("pour")
        return BeanCupEstimateCalculator.compute(remainingGrams: b.remainingGrams, initialGrams: initG, beanDoseG: b.doseGrams,
                                                 isPourOverStyle: isPourOver, lastBrewDoseG: lastBrewDose, lastLedgerConsumeG: lastLedgerDose)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let b = model.beanBatches.first(where: { $0.id == batchID }) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            BeanCupEstimateBentoCard(estimate: estimate(for: b), batchName: b.name, accentColor: accent.accent, scheme: scheme)
                            VStack(alignment: .leading, spacing: 8) {
                                Text(b.name).font(.title3.bold())
                                Text([b.roaster, b.origin, b.process, b.roastLevel].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(Theme.muted)
                                Text("库存 \(Int(b.remainingGrams))g · 默认粉量 \(Int(b.doseGrams))g · \(b.restStatusText())").font(.caption)
                                if !b.grindNote.isEmpty {
                                    Text("研磨记录：\(b.grindNote)").font(.caption).foregroundStyle(accent.accent)
                                }
                            }.padding(14).frame(maxWidth: .infinity, alignment: .leading).cardStyle()

                            if let last = model.shots.first(where: { $0.beanName == b.name && !$0.isMock }),
                               let note = BeanDialInNote.from(doseG: last.doseG, yieldG: last.measuredYieldG,
                                                            yieldIsVolumeEstimate: last.yieldIsPumpedEstimate == true,
                                                            durationS: last.durationS, rating: last.rating,
                                                            grindNote: last.grindNoteForNoteCard ?? (b.grindNote.isEmpty ? nil : b.grindNote),
                                                            nextAdjustment: last.nextAdjustmentForNoteCard) {
                                BeanDialInNoteCard(note: note, accentColor: accent.accent)
                            }

                            HStack(spacing: 10) {
                                Button(model.settings.defaultBeanIDString == b.id.uuidString ? "取消默认豆" : "设为默认豆") {
                                    model.setDefaultBean(model.settings.defaultBeanIDString == b.id.uuidString ? nil : b)
                                }
                                .buttonStyle(.bordered).tint(accent.accent)

                                Button("准备本杯") {
                                    model.prepareBean(b, doseG: b.doseGrams)
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent).tint(accent.accent)
                            }
                        }.padding(14)
                    }
                } else {
                    Text("豆子已删除").foregroundStyle(Theme.muted)
                }
            }
            .navigationTitle("豆详情与杯数预估")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
