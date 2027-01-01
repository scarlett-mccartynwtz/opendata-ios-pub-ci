import SwiftUI
import OpenDATACore

// 豆仓专属：新增/编辑豆子表单里的拍照识豆填表卡，以及「按这颗豆 AI 生成意式萃取方案」预览绑定弹窗。
// 纯识豆回填与意式方案生成均走 model.ai 的非对话方法，不写入 DATA.AI 聊天记录。

/// 把 RecognizedBeanInfo 填进 BeanBatch（保留原 id / 置顶 / 默认曲线绑定；未识别到的字段尽量保留用户已填值）
func applyRecognizedBeanToBatch(_ info: RecognizedBeanInfo, into draft: BeanBatch) -> BeanBatch {
    var out = draft
    let cleanName = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleanName.isEmpty { out.name = cleanName }
    if !info.roaster.isEmpty { out.roaster = info.roaster }
    if !info.origin.isEmpty { out.origin = info.origin }
    if !info.process.isEmpty { out.process = info.process }
    if !info.variety.isEmpty { out.variety = info.variety }
    if !info.roastLevel.isEmpty { out.roastLevel = info.roastLevel }
    if !info.flavorNotes.isEmpty { out.flavorNotes = info.flavorNotes }
    if info.remainingGrams > 0 { out.remainingGrams = info.remainingGrams }
    if info.doseGrams >= 5 { out.doseGrams = info.doseGrams }
    if info.restTargetDays >= 1 { out.restTargetDays = info.restTargetDays }
    if !info.grindAdvice.isEmpty { out.grindNote = info.grindAdvice }
    out.brewStyle = info.brewStyle.isEmpty ? "意式" : info.brewStyle
    if let d = BeanVisionPolicy.parseISODate(info.roastDateISO) {
        out.roastDate = d
    }
    return out
}

/// 可嵌入 SwiftUI Form Section 或普通卡片的「拍照识豆填入」组件
struct BeanFormVisionCard: View {
    @EnvironmentObject private var model: AppModel
    @Binding var draft: BeanBatch
    var onRoastDateChanged: ((Date?) -> Void)? = nil
    var onCompleted: ((RecognizedBeanInfo) -> Void)? = nil

    @State private var photoSource: PhotoPickerSource? = nil
    @State private var isRecognizing = false
    @State private var successText = ""
    @State private var errorText = ""
    @State private var showVisionSettings = false

    private var accent: Color { Theme.accent(model.settings.accentName) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "camera.viewfinder").font(.subheadline.weight(.semibold)).foregroundStyle(accent)
                Text("拍照识别豆子 · 免手输填入").font(.subheadline.weight(.semibold))
                Spacer()
                Button(showVisionSettings ? "收起识图设置" : "识图模型设置") {
                    withAnimation { showVisionSettings.toggle() }
                }
                .font(.caption2).foregroundStyle(Theme.muted)
            }

            Text("拍豆袋正面或豆卡标签，AI 自动识别豆名、烘焙商、产区、处理法、烘焙度、烘焙日期、净含量与风味填入下方；核对无误后再点保存入库。")
                .font(.caption).foregroundStyle(Theme.muted)

            HStack(spacing: 10) {
                Button {
                    photoSource = .camera
                } label: {
                    Label("拍照识别", systemImage: "camera.fill").font(.caption.bold()).frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent).tint(accent)
                .disabled(isRecognizing || !UIImagePickerController.isSourceTypeAvailable(.camera))

                Button {
                    photoSource = .library
                } label: {
                    Label("相册选图", systemImage: "photo.on.rectangle").font(.caption.bold()).frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.bordered).tint(accent)
                .disabled(isRecognizing)
            }

            if isRecognizing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在识别豆袋信息…（一般 3–10 秒）").font(.caption).foregroundStyle(Theme.muted)
                }
            }
            if !successText.isEmpty {
                Text("✓ \(successText)").font(.caption).foregroundStyle(.green)
            }
            if !errorText.isEmpty {
                Text(errorText).font(.caption).foregroundStyle(.orange)
            }
            if showVisionSettings {
                BeanVisionSettingsFields(embeddedInForm: true, model: model, ai: model.ai)
                    .padding(.top, 4)
            }
        }
        .sheet(item: $photoSource) { src in
            PhotoCaptureView(
                sourceType: src == .camera ? .camera : .photoLibrary,
                onPicked: { data in recognize(from: data) },
                onDismiss: { photoSource = nil }
            )
        }
    }

    private func recognize(from data: Data) {
        isRecognizing = true
        errorText = ""
        successText = ""
        Task {
            do {
                let info = try await model.ai.recognizeBeanInfoOnly(from: data)
                await MainActor.run {
                    isRecognizing = false
                    draft = applyRecognizedBeanToBatch(info, into: draft)
                    onRoastDateChanged?(draft.roastDate)
                    successText = "已识别「\(info.name)」（\(info.roastLevel)\(info.process.isEmpty ? "" : " · \(info.process)")），字段已自动填入。"
                    onCompleted?(info)
                }
            } catch {
                await MainActor.run {
                    isRecognizing = false
                    errorText = error.localizedDescription
                }
            }
        }
    }
}

/// 豆子库存：AI 根据指定豆子生成意式萃取方案（曲线预览 + 绑定默认曲线 + 用它冲）
struct BeanEspressoPlanSheet: View {
    var draftBean: BeanBatch
    /// 从「豆子入库/编辑」表单内弹出时，用于在「用它冲」前联动关闭外层表单
    var onCloseOuter: (() -> Void)? = nil

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var workingBean: BeanBatch = BeanBatch(name: "")
    @State private var plan: BrewProfile? = nil
    @State private var meta: String = ""
    @State private var grindAdvice: String = ""
    @State private var extraNote: String = ""
    @State private var loading = false
    @State private var actionTip: String? = nil
    @State private var savedCurveID: UUID? = nil
    @State private var generation = 0

    private var accent: Color { Theme.accent(model.settings.accentName) }

    private var isBeanInStock: Bool {
        model.beanBatches.contains(where: { $0.id == workingBean.id })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 豆档案摘要卡
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(workingBean.name.isEmpty ? "未命名豆子" : workingBean.name).font(.headline)
                            Spacer()
                            Text(isBeanInStock ? "已在豆仓" : "新豆草稿（首次保存自动入库）")
                                .font(.caption2).foregroundStyle(isBeanInStock ? accent : .orange)
                        }
                        Text([workingBean.roastLevel, workingBean.process, workingBean.roaster, workingBean.origin].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(Theme.muted)
                        if !workingBean.flavorNotes.isEmpty {
                            Text("风味：\(workingBean.flavorNotes)").font(.caption).foregroundStyle(Theme.muted)
                        }
                        Text("默认粉量 \(String(format: "%.1f", workingBean.doseGrams))g · 库存 \(Int(workingBean.remainingGrams))g")
                            .font(.caption.weight(.medium)).foregroundStyle(accent)
                    }
                    .padding(12).background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 14))

                    // 补充要求 + 重新生成
                    VStack(alignment: .leading, spacing: 8) {
                        Text("补充口味偏好（选填）").font(.caption.bold()).foregroundStyle(Theme.muted)
                        HStack(spacing: 8) {
                            TextField("如：做奶咖醇厚些 / 美式清爽甜感高", text: $extraNote)
                                .textFieldStyle(.roundedBorder)
                                .disabled(loading)
                            Button(loading ? "生成中…" : (plan == nil ? "生成方案" : "重新生成")) {
                                runGenerate()
                            }
                            .font(.caption.bold()).buttonStyle(.bordered).tint(accent)
                            .disabled(loading || workingBean.name.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        Text("使用当前对话模型（\(model.settings.aiModel)）按烘焙度、处理法与风味设计意式曲线；纯文本模型也能生成。不自动开泵。")
                            .font(.caption2).foregroundStyle(Theme.muted)
                    }

                    if loading {
                        VStack(spacing: 10) {
                            ProgressView().scaleEffect(1.15)
                            Text("AI 正在根据「\(workingBean.name)」的烘焙度与风味设计意式曲线…")
                                .font(.caption).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 30)
                    } else if let p = plan {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(p.name).font(.subheadline.bold())
                                Spacer()
                                Text(p.roastTag).font(.caption2).foregroundStyle(accent)
                            }
                            StageSparkline(profile: p, color: accent, height: 44)
                            HStack(spacing: 12) {
                                Label("\(p.brewTempC)°C", systemImage: "thermometer.medium")
                                Label(p.finishKind == .weight ? "液重 \(Int(p.finishValue))g" : "泵水 \(Int(p.finishValue))mL",
                                      systemImage: p.finishKind == .weight ? "scalemass" : "drop")
                                Text("粉量 \(String(format: "%.1f", workingBean.doseGrams))g")
                            }
                            .font(.caption.weight(.medium)).foregroundStyle(Theme.studioInk(scheme))

                            VStack(spacing: 4) {
                                ForEach(p.stages) { s in
                                    HStack(spacing: 6) {
                                        Circle().fill(accent).frame(width: 6, height: 6)
                                        Text(s.label).font(.caption.weight(.medium)).lineLimit(1)
                                        Spacer()
                                        Text("\(s.duration)s").font(.caption2).foregroundStyle(Theme.muted)
                                        Text(s.priority == .flow
                                             ? String(format: "%.1f ml/s", s.flow)
                                             : String(format: "%.1f bar", s.pressure))
                                            .font(.caption.bold())
                                            .frame(width: 64, alignment: .trailing)
                                        if s.waitAfter > 0 {
                                            Text("停\(s.waitAfter)s").font(.caption2).foregroundStyle(Theme.muted)
                                        }
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                            .padding(10).background(Theme.studioPage(scheme)).clipShape(RoundedRectangle(cornerRadius: 10))

                            if !meta.isEmpty {
                                Text(meta).font(.caption).foregroundStyle(Theme.studioInk(scheme)).fixedSize(horizontal: false, vertical: true)
                            }
                            if !grindAdvice.isEmpty {
                                Text("研磨参考：\(grindAdvice)").font(.caption).foregroundStyle(accent)
                            }

                            if let tip = actionTip {
                                Text(tip).font(.caption.weight(.medium)).foregroundStyle(.green)
                            }

                            VStack(spacing: 10) {
                                Button {
                                    bindDefaultCurveOnly()
                                } label: {
                                    Text(savedCurveID != nil ? "✓ 已保存并绑定为该豆默认曲线（点此同步最新修改）" : "保存曲线并绑定为该豆默认曲线")
                                        .font(.subheadline.bold()).frame(maxWidth: .infinity).padding(.vertical, 6)
                                }
                                .buttonStyle(.borderedProminent).tint(accent)

                                HStack(spacing: 10) {
                                    Button("仅存入曲线库") {
                                        saveCurveOnly()
                                    }
                                    .font(.caption).buttonStyle(.bordered)

                                    Button {
                                        brewWithPlan()
                                    } label: {
                                        Text("用它冲 ›").font(.subheadline.bold()).frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.borderedProminent).tint(.green)
                                }
                            }
                            Text("「用它冲」会先保存豆子与曲线、绑定为该豆默认曲线并进入萃取确认页，由你确认状态后手动开泵；出杯后按本杯粉量自动扣减这颗豆余量。")
                                .font(.caption2).foregroundStyle(Theme.muted)
                        }
                        .padding(12).background(Theme.studioCard(scheme)).clipShape(RoundedRectangle(cornerRadius: 14))
                    } else {
                        Text("点上方「生成方案」开始为这颗豆设计意式萃取曲线。")
                            .font(.caption).foregroundStyle(Theme.muted).padding(.vertical, 12)
                    }
                }
                .padding(14)
            }
            .background(Theme.studioPage(scheme))
            .navigationTitle("AI 意式萃取方案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .onAppear {
                if workingBean.name.isEmpty {
                    workingBean = draftBean
                    if workingBean.doseGrams < 5 { workingBean.doseGrams = 18 }
                }
                if plan == nil, !workingBean.name.isEmpty {
                    runGenerate()
                }
            }
        }
    }

    private func runGenerate() {
        guard !loading else { return }
        loading = true
        actionTip = nil
        generation += 1
        let beanSnapshot = workingBean
        let noteSnapshot = extraNote
        Task {
            let res = await model.ai.generateEspressoPlanForBean(beanSnapshot, extraNote: noteSnapshot)
            await MainActor.run {
                self.plan = res.profile
                self.meta = res.meta
                if let g = res.grindAdvice, !g.isEmpty { self.grindAdvice = g }
                self.savedCurveID = nil
                self.loading = false
            }
        }
    }

    /// 把当前方案曲线存入曲线库（同一方案幂等复用），并写入豆子的 defaultCurveIdString + 入库保存豆子。
    @discardableResult
    private func persistCurveAndBindBean() -> (bean: BeanBatch, curve: BrewProfile)? {
        guard let p = plan else { return nil }
        if let cid = savedCurveID,
           let existing = model.userProfiles.first(where: { $0.id == cid }) ?? model.allProfiles.first(where: { $0.id == cid }),
           model.beanBatches.contains(where: { $0.id == workingBean.id }) {
            var b = workingBean
            b.defaultCurveIdString = existing.id.uuidString
            model.saveBeanBatch(b)
            workingBean = b
            model.selectedProfileID = existing.id
            return (b, existing)
        }
        let res = model.saveAndBindBeanPlanCurve(draftBean: workingBean, curve: p)
        savedCurveID = res.profile.id
        workingBean = res.bean
        return (res.bean, res.profile)
    }

    private func bindDefaultCurveOnly() {
        guard persistCurveAndBindBean() != nil else { return }
        model.prepareBean(workingBean, doseG: workingBean.doseGrams, applyCurveSelection: false)
        if let cid = savedCurveID { model.selectedProfileID = cid }
        actionTip = "✓ 已保存到曲线库、绑定为「\(workingBean.name)」的默认曲线并设为本杯用豆；下次选这颗豆自动带出这条曲线。"
    }

    private func saveCurveOnly() {
        guard let p = plan else { return }
        if let cid = savedCurveID, model.allProfiles.contains(where: { $0.id == cid }) {
            actionTip = "✓ 这条方案已在曲线库中，无需重复保存。"
            return
        }
        var toSave = p
        if model.allProfiles.contains(where: { $0.id == toSave.id }) { toSave.id = UUID() }
        model.saveUserProfile(toSave, select: false)
        savedCurveID = toSave.id
        actionTip = "✓ 已保存到曲线库（未改动该豆当前默认曲线绑定）。"
    }

    private func brewWithPlan() {
        guard let (bean, curve) = persistCurveAndBindBean() else { return }
        // 记录豆与默认曲线绑定后，出萃取页交由 brewWithBean 选默认曲线（即刚绑定的曲线）
        dismiss()
        onCloseOuter?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            model.brewWithBean(bean)
            model.selectedProfileID = curve.id
        }
    }
}
