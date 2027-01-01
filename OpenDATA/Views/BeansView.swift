import SwiftUI
import OpenDATACore

struct BeansView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showAdd = false
    @State private var ledgerBatch: BeanBatch? = nil
    @State private var detailBatchID: UUID? = nil
    @State private var planBatch: BeanBatch? = nil
    @State private var quickPhotoSource: PhotoPickerSource? = nil
    @State private var quickPhotoLoading = false
    @State private var quickPhotoError = ""
    @State private var showDeletedBeans = false

    private var accent: OHThemeKey { OHThemeKey.fromStored(model.settings.accentName) }

    private var sortedBatches: [BeanBatch] {
        model.beanBatches.sorted { a, b in a.isPinned != b.isPinned ? a.isPinned : a.createdAt > b.createdAt }
    }

    var body: some View {
        NavigationStack {
            List {
                if let last = model.lastDeletedBeanBatch {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .foregroundStyle(accent.accent)
                            Text("已删除「\(last.name)」")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Button("撤销") { model.undoLastDeletedBean() }
                                .font(.caption.bold())
                                .buttonStyle(.borderedProminent)
                                .tint(accent.accent)
                            Button {
                                model.lastDeletedBeanBatch = nil
                            } label: {
                                Image(systemName: "xmark").font(.caption2).foregroundStyle(Theme.muted)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !model.deletedBeanBatches.isEmpty {
                    Section {
                        Button {
                            showDeletedBeans = true
                        } label: {
                            HStack {
                                Label("最近删除（\(model.deletedBeanBatches.count)）", systemImage: "clock.arrow.circlepath")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.primary)
                                Spacer()
                                Text("可恢复").font(.caption2).foregroundStyle(Theme.muted)
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }

                if let pb = model.preparedBean {
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("本杯正在使用").font(.caption.bold()).foregroundStyle(accent.accent)
                                Text("\(pb.name) · 粉量 \(Int(model.settings.preparedDoseG))g").font(.subheadline.bold())
                                Text("开萃后按此粉量自动扣减 \(pb.name)").font(.caption2).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 6) {
                                Button("用它冲 ›") { model.brewWithBean(pb) }
                                    .font(.caption.bold()).buttonStyle(.borderedProminent).tint(accent.accent)
                                Button("取消准备") { model.prepareBean(nil) }.font(.caption2).foregroundStyle(Theme.muted)
                            }
                        }
                        if model.settings.skipDefaultBeanNextShot {
                            Text("已跳过下一杯默认豆（出杯后自动恢复）").font(.caption2).foregroundStyle(.orange)
                        }
                    }
                }

                Section {
                    Toggle(isOn: $model.settings.autoDeductBeanAfterBrew) {
                        Label("萃取后自动扣减当前豆余量", systemImage: "scalemass")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(accent.accent)
                } footer: {
                    Text("开启后：使用指定豆或默认豆萃取，按开萃时锁定的本杯粉量自动扣除对应批次余量（手动提前停杯也会扣；冲洗/清洁/演示/空放水不扣）。台账按实际扣量记账，同批重名豆也不会扣错。")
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
                    // 快捷拍照入库：拍完自动识别并弹出已填好的「豆子入库」表单供确认保存
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Button {
                                quickPhotoSource = .camera
                            } label: {
                                Label("拍豆袋入库新豆", systemImage: "camera.fill").font(.caption.bold())
                                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                            }
                            .buttonStyle(.borderedProminent).tint(accent.accent)
                            .disabled(quickPhotoLoading || !UIImagePickerController.isSourceTypeAvailable(.camera))

                            Button {
                                quickPhotoSource = .library
                            } label: {
                                Label("相册识豆", systemImage: "photo.on.rectangle").font(.caption.bold())
                            }
                            .buttonStyle(.bordered).tint(accent.accent)
                            .disabled(quickPhotoLoading)
                        }
                        if quickPhotoLoading {
                            HStack(spacing: 6) {
                                ProgressView().scaleEffect(0.85)
                                Text("正在识别豆袋并预填表单…").font(.caption2).foregroundStyle(Theme.muted)
                            }
                        }
                        if !quickPhotoError.isEmpty {
                            Text(quickPhotoError).font(.caption2).foregroundStyle(.orange)
                        }
                    }

                    if sortedBatches.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("豆仓还是空的").font(.headline)
                            Text("点上方「拍豆袋入库新豆」自动识别填入，或点右上「＋ 新增」在表单里手动填写/拍照识别（保存前都会让你确认）。")
                                .font(.caption).foregroundStyle(Theme.muted)
                        }.padding(.vertical, 6)
                    }
                    ForEach(sortedBatches) { b in
                        VStack(alignment: .leading, spacing: 8) {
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

                            HStack(spacing: 8) {
                                Label("意式 18g 约 \(max(0, Int(floor(b.remainingGrams / 18.0)))) 杯", systemImage: "cup.and.saucer")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(accent.accent.opacity(0.08))
                                    .foregroundStyle(accent.accent)
                                    .clipShape(Capsule())
                                Label("手冲 15g 约 \(max(0, Int(floor(b.remainingGrams / 15.0)))) 杯", systemImage: "drop")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(Color.blue.opacity(0.07))
                                    .foregroundStyle(Color.blue)
                                    .clipShape(Capsule())
                                Spacer(minLength: 0)
                            }
                            HStack {
                                Text("剩余 \(Int(b.remainingGrams)) g / 每份 \(String(format: "%.1f", b.doseGrams)) g").font(.caption.bold())
                                Spacer()
                                Button("详情") { detailBatchID = b.id }.font(.caption)
                                Button("出入库") { ledgerBatch = b }.font(.caption)
                                Button(model.preparedBean?.id == b.id ? "已准备" : "准备本杯") {
                                    model.prepareBean(b, doseG: b.doseGrams)
                                }
                                .font(.caption).buttonStyle(.bordered).tint(accent.accent)
                            }

                            HStack(spacing: 8) {
                                Button {
                                    planBatch = b
                                } label: {
                                    Label("AI 意式方案", systemImage: "sparkles").font(.caption.bold())
                                        .frame(maxWidth: .infinity).padding(.vertical, 3)
                                }
                                .buttonStyle(.bordered).tint(accent.accent)

                                Button {
                                    model.brewWithBean(b)
                                } label: {
                                    Text("用它冲 ›").font(.caption.bold())
                                        .frame(maxWidth: .infinity).padding(.vertical, 3)
                                }
                                .buttonStyle(.borderedProminent).tint(accent.accent)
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
            .sheet(item: $ledgerBatch) { b in StockAdjustSheet(batch: b).environmentObject(model) }
            .sheet(isPresented: $showDeletedBeans) {
                DeletedBeansSheet().environmentObject(model)
            }
            .sheet(isPresented: Binding(get: { detailBatchID != nil }, set: { if !$0 { detailBatchID = nil } })) {
                if let id = detailBatchID { BeanDetailBentoSheet(batchID: id).environmentObject(model) }
            }
            .sheet(item: $planBatch) { b in BeanEspressoPlanSheet(draftBean: b).environmentObject(model) }
            .sheet(item: $quickPhotoSource) { src in
                PhotoCaptureView(
                    sourceType: src == .camera ? .camera : .photoLibrary,
                    onPicked: { data in runQuickRecognize(from: data) },
                    onDismiss: { quickPhotoSource = nil }
                )
            }
        }
    }

    private func runQuickRecognize(from data: Data) {
        quickPhotoLoading = true
        quickPhotoError = ""
        Task {
            do {
                let info = try await model.ai.recognizeBeanInfoOnly(from: data)
                await MainActor.run {
                    quickPhotoLoading = false
                    let prefilled = applyRecognizedBeanToBatch(info, into: BeanBatch(name: info.name))
                    // 等相机 sheet 完全收起后再弹 RootView 上的 BeanFormSheet，避免 sheet 冲突被吞
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        model.beanFormDraft = prefilled
                    }
                }
            } catch {
                await MainActor.run {
                    quickPhotoLoading = false
                    quickPhotoError = error.localizedDescription
                }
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
    @State private var planDraftBean: BeanBatch? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    BeanFormVisionCard(draft: $b, onRoastDateChanged: { d in
                        hasRoastDate = d != nil
                        if let d { roastDate = d }
                    })
                }
                Section("基础信息") {
                    TextField("豆名（必填）", text: $b.name)
                    TextField("烘焙商", text: $b.roaster)
                    TextField("产国 / 产区 / 庄园", text: $b.origin)
                    TextField("处理法（如水洗、日晒、厌氧蜜处理）", text: $b.process)
                    TextField("豆种（如瑰夏、铁皮卡）", text: $b.variety)
                    Picker("烘焙度", selection: $b.roastLevel) {
                        ForEach(["极浅烘", "浅烘", "中浅烘", "浅中烘", "中烘", "中深烘", "深烘", "发酵处理", "低因"], id: \.self) { Text($0).tag($0) }
                    }
                }
                Section("日期与养豆") {
                    Toggle("填写烘焙日期", isOn: $hasRoastDate)
                    if hasRoastDate { DatePicker("烘焙日期", selection: $roastDate, displayedComponents: .date) }
                    Stepper("目标养豆天数：\(b.restTargetDays) 天", value: $b.restTargetDays, in: 0...45)
                }
                Section("库存与冲煮") {
                    Stepper("入库总克数：\(Int(b.remainingGrams)) g", value: $b.remainingGrams, in: 0...3000, step: 10)
                    Stepper("单杯粉量：" + String(format: "%.1f", b.doseGrams) + " g", value: $b.doseGrams, in: 8...30, step: 0.5)
                    TextField("风味描述", text: $b.flavorNotes)
                    TextField("研磨参考备注", text: $b.grindNote)
                    TextField("价格（元，选填）", text: $priceText).keyboardType(.decimalPad)
                }
                Section {
                    Button {
                        var snapshot = b
                        snapshot.roastDate = hasRoastDate ? roastDate : nil
                        snapshot.price = Double(priceText)
                        planDraftBean = snapshot
                    } label: {
                        Label("AI 根据当前豆子生成意式萃取方案", systemImage: "sparkles")
                            .font(.subheadline.weight(.semibold))
                    }
                    .disabled(b.name.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text("按当前表单的烘焙度、处理法与风味生成意式曲线；可绑定为该豆默认曲线或直接「用它冲」。若豆子尚未保存，会在首次保存曲线绑定时自动一起入库。")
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
                        dismiss()
                    }.disabled(b.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .sheet(item: $planDraftBean) { draft in
                BeanEspressoPlanSheet(draftBean: draft, onCloseOuter: { dismiss() }).environmentObject(model)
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
    @State private var planForDetail: BeanBatch? = nil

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
                            BeanCupEstimateBentoCard(estimate: estimate(for: b), batchName: b.name, accentColor: accent.accent, scheme: scheme, remainingGrams: b.remainingGrams)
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
                                .buttonStyle(.bordered).tint(accent.accent)
                            }

                            VStack(spacing: 8) {
                                Button {
                                    planForDetail = b
                                } label: {
                                    Label("AI 根据此豆生成意式萃取方案", systemImage: "sparkles")
                                        .font(.subheadline.bold()).frame(maxWidth: .infinity).padding(.vertical, 5)
                                }
                                .buttonStyle(.borderedProminent).tint(accent.accent)

                                Button {
                                    dismiss()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                        model.brewWithBean(b)
                                    }
                                } label: {
                                    Text("用它冲 ›（出杯自动扣 \(String(format: "%.1f", b.doseGrams))g）")
                                        .font(.subheadline.bold()).frame(maxWidth: .infinity).padding(.vertical, 5)
                                }
                                .buttonStyle(.borderedProminent).tint(.green)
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
            .sheet(item: $planForDetail) { draft in
                BeanEspressoPlanSheet(draftBean: draft).environmentObject(model)
            }
        }
    }
}


/// 最近删除列表：支持一键恢复回豆仓，或二次确认彻底删除
private struct DeletedBeansSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var purgeConfirmID: UUID? = nil

    var body: some View {
        NavigationStack {
            List {
                if model.deletedBeanBatches.isEmpty {
                    Section {
                        Text("最近删除为空").font(.subheadline).foregroundStyle(Theme.muted)
                    }
                } else {
                    Section {
                        ForEach(model.deletedBeanBatches) { b in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(b.name).font(.subheadline.weight(.semibold))
                                    Text("剩余 \(Int(b.remainingGrams)) g · \([b.roastLevel, b.roaster].filter { !$0.isEmpty }.joined(separator: " · "))")
                                        .font(.caption2).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                Button("恢复") {
                                    model.restoreDeletedBeanBatch(id: b.id)
                                }
                                .font(.caption.bold())
                                .buttonStyle(.borderedProminent)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    purgeConfirmID = b.id
                                } label: {
                                    Label("彻底删除", systemImage: "trash.slash")
                                }
                            }
                        }
                    } footer: {
                        Text("最近删除最多保留最近 30 个豆批次；恢复后原出入库台账完整保留。左滑「彻底删除」才会永久移除该批次。")
                    }
                }
            }
            .navigationTitle("最近删除")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog("确定彻底删除这个豆批次？", isPresented: Binding(
                get: { purgeConfirmID != nil },
                set: { if !$0 { purgeConfirmID = nil } }
            ), titleVisibility: .visible) {
                Button("彻底删除（不可恢复）", role: .destructive) {
                    if let id = purgeConfirmID {
                        model.purgeDeletedBeanBatch(id: id)
                    }
                    purgeConfirmID = nil
                }
                Button("取消", role: .cancel) { purgeConfirmID = nil }
            } message: {
                Text("彻底删除后该批次将从最近删除中永久移除，豆仓余量不会恢复。")
            }
        }
    }
}
