import SwiftUI
import UIKit
import OpenDATACore

// 拍照识别豆子 + 自动生成萃取方案：系统相机/相册封装、识图模型设置块、拍照入口弹窗与方案富卡片。

enum PhotoPickerSource: Identifiable {
    case camera
    case library
    var id: Int { self == .camera ? 1 : 2 }
}

struct PhotoCaptureView: UIViewControllerRepresentable {
    let sourceType: UIImagePickerController.SourceType
    let onPicked: (Data) -> Void
    var onDismiss: (() -> Void)? = nil

    @Environment(\.presentationMode) private var presentationMode

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = sourceType
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: PhotoCaptureView
        init(_ parent: PhotoCaptureView) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let picked: Data? = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95)
            parent.onDismiss?()
            if let data = picked {
                parent.onPicked(data)
            }
            parent.presentationMode.wrappedValue.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onDismiss?()
            parent.presentationMode.wrappedValue.dismiss()
        }
    }
}

/// 识图模型配置块：在「拍照识豆弹窗」与「设置 → AI 助手」两处共用。
struct BeanVisionSettingsFields: View {
    var embeddedInForm: Bool = false
    @ObservedObject var model: AppModel
    @ObservedObject var ai: AIAssistant

    @Environment(\.colorScheme) private var scheme
    @State private var keyDraft = ""
    @State private var savedTip = false

    private var resolved: VisionEndpointConfigResolved { ai.resolvedVisionEndpoint(app: model) }

    var body: some View {
        let v = resolved
        VStack(alignment: .leading, spacing: 10) {
            Text("拍照识豆模型（视觉模型）")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(Theme.studioInk(scheme))
            Text("只负责「看豆袋照片、读出豆子信息」；生成萃取曲线仍用你当前对话模型。Key 按服务商分开保存在本机 Keychain，互不影响。")
                .font(.caption)
                .foregroundColor(Theme.studioMuted(scaledScheme))

            Picker("识图模型来源", selection: providerSelection) {
                Text("跟随当前对话模型（\(model.settings.aiProviderShortTitle)）").tag("")
                ForEach(BeanVisionPolicy.visionPresets) { vp in
                    Text(vp.title).tag(vp.providerID)
                }
            }
            .pickerStyle(.menu)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.studioSurface(scheme))
            .cornerRadius(8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(BeanVisionPolicy.visionPresets) { vp in
                        Button {
                            model.settings.aiVisionProviderID = vp.providerID
                            model.settings.aiVisionModelOverride = vp.model
                            keyDraft = ""
                            savedTip = false
                        } label: {
                            Text(vp.title)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(v.providerID == vp.providerID && !v.followsChat ? Theme.accent(model.settings.accentName).opacity(0.16) : Theme.studioSurface(scheme))
                                .foregroundColor(Theme.studioInk(scheme))
                                .cornerRadius(12)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            TextField("识图模型名（留空自动用推荐视觉模型）", text: $model.settings.aiVisionModelOverride)
                .font(.caption)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .padding(8)
                .background(Theme.studioSurface(scheme))
                .cornerRadius(8)

            Text("当前识图将调用：\(v.providerLabel) · \(v.model)\(v.followsChat ? "（跟随对话）" : "")")
                .font(.caption2)
                .foregroundColor(Theme.studioMuted(scheme))

            if v.followsChat {
                HStack(spacing: 8) {
                    Circle()
                        .fill(v.apiKey.isEmpty ? Color.orange : Color.green)
                        .frame(width: 8, height: 8)
                    Text(v.apiKey.isEmpty ? "对话模型尚未填 API Key" : "复用当前对话模型已保存的 API Key")
                        .font(.caption)
                        .foregroundColor(Theme.studioMuted(scheme))
                }
                if BeanVisionPolicy.looksLikeTextOnlyModel(v.model) {
                    Text("注意：当前对话模型「\(v.model)」多为纯文本模型（如 DeepSeek 官方对话），直接拍照可能被接口拒绝。点上方任一视觉预设切换识图模型并填该家 Key 即可，对话仍可继续用 DeepSeek。")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            } else {
                let stored = ai.getAPIKey(for: v.providerID)
                let keyReused = stored.isEmpty && !v.apiKey.isEmpty
                HStack(spacing: 8) {
                    Circle()
                        .fill(!stored.isEmpty || keyReused ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(!stored.isEmpty ? "已保存 \(v.providerLabel) 专属 Key" : (keyReused ? "将复用同网关当前对话 Key" : "尚未填写 \(v.providerLabel) 的 API Key"))
                        .font(.caption)
                        .foregroundColor(Theme.studioMuted(scheme))
                }
                HStack(spacing: 8) {
                    SecureField(presetKeyPlaceholder(for: v.providerID), text: $keyDraft)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .padding(8)
                        .background(Theme.studioSurface(scheme))
                        .cornerRadius(8)
                    Button("保存") {
                        let trimmed = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        ai.saveAPIKey(trimmed, for: v.providerID)
                        keyDraft = ""
                        savedTip = true
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.studioPrimary(scheme))
                    .foregroundColor(Theme.studioOnPrimary(scheme))
                    .cornerRadius(8)
                    .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if savedTip {
                    Text("已保存识图 Key，可以拍照识豆了。")
                        .font(.caption2)
                        .foregroundColor(.green)
                }
            }
        }
        .padding(embeddedInForm ? 0 : 12)
        .background(embeddedInForm ? Color.clear : Theme.studioCard(scheme))
        .cornerRadius(embeddedInForm ? 0 : 12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(embeddedInForm ? Color.clear : Theme.studioBorder(scheme), lineWidth: 1))
    }

    private var scaledScheme: ColorScheme { scheme }

    private var providerSelection: Binding<String> {
        Binding(
            get: { model.settings.aiVisionProviderID },
            set: { newValue in
                model.settings.aiVisionProviderID = newValue
                model.settings.aiVisionModelOverride = ""
                keyDraft = ""
                savedTip = false
            }
        )
    }

    private func presetKeyPlaceholder(for pid: String) -> String {
        if pid.isEmpty { return "输入 API Key" }
        return AIProviderCatalog.preset(for: pid).keyPlaceholder
    }
}

/// 拍照识豆弹窗：可先预览确认照片清晰，再一键识别并按豆出萃取方案。
struct BeanPhotoSheet: View {
    @ObservedObject var model: AppModel
    @ObservedObject var ai: AIAssistant
    @Environment(\.colorScheme) private var scheme
    @Environment(\.presentationMode) private var presentationMode

    @State private var pickedData: Data? = nil
    @State private var extraNote = ""
    @State private var pickerSource: PhotoPickerSource? = nil
    @State private var showVisionConfig = false

    private var cameraAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("📷 拍豆袋 → 自动出萃取方案")
                            .font(.headline)
                            .foregroundColor(Theme.studioInk(scheme))
                        Text("对准豆袋正面标签拍一张（看清豆名、烘焙度、处理法、风味描述）。识别后自动出专属曲线，不用手输；你也可以先点「豆子入库」确认保存。")
                            .font(.caption)
                            .foregroundColor(Theme.studioMuted(scheme))
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.studioCard(scheme))
                    .cornerRadius(12)

                    if let data = pickedData, let ui = UIImage(data: data) {
                        VStack(spacing: 10) {
                            Image(uiImage: ui)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 260)
                                .cornerRadius(10)
                            HStack(spacing: 12) {
                                if cameraAvailable {
                                    Button("重拍") { pickerSource = .camera }
                                        .font(.subheadline)
                                }
                                Button("换相册图片") { pickerSource = .library }
                                    .font(.subheadline)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .background(Theme.studioCard(scheme))
                        .cornerRadius(12)
                    } else {
                        HStack(spacing: 12) {
                            if cameraAvailable {
                                Button { pickerSource = .camera } label: {
                                    VStack(spacing: 8) {
                                        Image(systemName: "camera.fill").font(.title2)
                                        Text("拍照").font(.subheadline.weight(.semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 24)
                                    .background(Theme.studioCard(scheme))
                                    .foregroundColor(Theme.studioInk(scheme))
                                    .cornerRadius(12)
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.studioBorder(scheme), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                            Button { pickerSource = .library } label: {
                                VStack(spacing: 8) {
                                    Image(systemName: "photo.on.rectangle.angled").font(.title2)
                                    Text("相册选图").font(.subheadline.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                                .background(Theme.studioCard(scheme))
                                .foregroundColor(Theme.studioInk(scheme))
                                .cornerRadius(12)
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.studioBorder(scheme), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("补充要求（可选）").font(.caption.weight(.medium)).foregroundColor(Theme.studioMuted(scheme))
                        TextField("例如：想做美式 / 偏甜不酸 / 粉量20g（留空按包装粉液比）", text: $extraNote)
                            .font(.subheadline)
                            .padding(10)
                            .background(Theme.studioCard(scheme))
                            .cornerRadius(10)
                    }

                    let v = ai.resolvedVisionEndpoint(app: model)
                    if !v.apiKey.isEmpty && !v.model.isEmpty {
                        Text("识图使用：\(v.providerLabel) · \(v.model)")
                            .font(.caption)
                            .foregroundColor(Theme.studioMuted(scheme))
                    } else {
                        Text("识图模型还没填好 API Key，展开下方「识图模型设置」选一个视觉模型填 Key 即可（对话模型保持原样）。")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    DisclosureGroup(isExpanded: $showVisionConfig) {
                        BeanVisionSettingsFields(model: model, ai: ai)
                            .padding(.top, 6)
                    } label: {
                        Text("识图模型设置（\(v.providerLabel)）")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(Theme.studioInk(scheme))
                    }

                    Button {
                        guard let data = pickedData else { return }
                        let note = extraNote
                        presentationMode.wrappedValue.dismiss()
                        Task { await ai.recognizeBeanAndGeneratePlan(imageData: data, extraNote: note) }
                    } label: {
                        HStack {
                            Spacer()
                            Text(ai.isSending ? "AI 正在处理中…" : (pickedData == nil ? "请先拍照或从相册选图" : "✦ 识别豆子并生成萃取方案"))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .padding(.vertical, 13)
                        .background(pickedData != nil && !ai.isSending ? Theme.studioPrimary(scheme) : Theme.studioMuted(scheme).opacity(0.3))
                        .foregroundColor(pickedData != nil && !ai.isSending ? Theme.studioOnPrimary(scheme) : Theme.studioMuted(scheme))
                        .cornerRadius(12)
                    }
                    .buttonStyle(.plain)
                    .disabled(pickedData == nil || ai.isSending)
                }
                .padding(16)
            }
            .background(Theme.studioPage(scheme))
            .navigationTitle("拍照识豆出方案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { presentationMode.wrappedValue.dismiss() }
                }
            }
            .sheet(item: $pickerSource) { src in
                PhotoCaptureView(sourceType: src == .camera ? .camera : .photoLibrary) { data in
                    pickedData = data
                    if !ai.resolvedVisionEndpoint(app: model).apiKey.isEmpty {
                        // 若已配置识图 Key，默认在配置面板收起；否则自动展开方便补 Key
                    } else {
                        showVisionConfig = true
                    }
                }
            }
        }
    }
}

/// 对话流里的「拍照识豆 + 专属萃取方案」富卡片。
struct BeanPlanChatCard: View {
    let entry: AIChatEntry
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let b = entry.beanDraft {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("🫘 豆子档案").font(.caption.weight(.bold)).foregroundColor(Theme.studioMuted(scheme))
                        Spacer()
                        Text(b.roastLevel)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Theme.accent(model.settings.accentName).opacity(0.15))
                            .cornerRadius(6)
                    }
                    Text(b.name).font(.subheadline.weight(.semibold)).foregroundColor(Theme.studioInk(scheme))
                    if !b.roaster.isEmpty || !b.origin.isEmpty {
                        Text([b.roaster, b.origin].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundColor(Theme.studioMuted(scheme))
                    }
                    if !b.process.isEmpty {
                        Text("处理法：\(b.process)\(b.variety.isEmpty ? "" : " · \(b.variety)")")
                            .font(.caption).foregroundColor(Theme.studioMuted(scheme))
                    }
                    Text("风味：\(b.flavorNotes)").font(.caption).foregroundColor(Theme.studioInk(scheme))
                    Text("建议粉量 \(Int(b.doseGrams))g · 养豆目标 \(b.restTargetDays) 天 · 净含量 \(Int(b.remainingGrams))g")
                        .font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                    if let g = entry.planGrindAdvice, !g.isEmpty {
                        Text("研磨参考：\(g)").font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.studioSurface(scheme))
                .cornerRadius(10)
            }

            if let p = entry.planProfile {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(p.name).font(.subheadline.weight(.bold)).foregroundColor(Theme.studioInk(scheme))
                        Spacer()
                        Text("\(p.brewTempC)°C").font(.caption.weight(.semibold)).foregroundColor(Theme.studioInk(scheme))
                    }
                    Text("目标 \(Int(p.finishValue)) \(p.finishKind == .weight ? "g 液重" : "mL 泵水") · \(p.stages.count) 段")
                        .font(.caption).foregroundColor(Theme.studioMuted(scheme))

                    StageSparkline(profile: p, color: Theme.accent(model.settings.accentName), height: 54)

                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(p.stages.enumerated()), id: \.offset) { _, s in
                            HStack(spacing: 6) {
                                Text(s.label).font(.caption2.weight(.medium)).foregroundColor(Theme.studioInk(scheme)).frame(width: 70, alignment: .leading).lineLimit(1)
                                Text("\(s.duration)s").font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                                Spacer()
                                Text(s.priority == .flow ? "\(String(format: "%.1f", s.flow)) ml/s" : "\(String(format: "%.1f", s.pressure)) bar")
                                    .font(.caption2.weight(.medium)).foregroundColor(Theme.studioInk(scheme))
                                if s.waitAfter > 0 {
                                    Text("+浸\(s.waitAfter)s").font(.caption2).foregroundColor(Theme.studioMuted(scheme))
                                }
                            }
                        }
                    }
                    if let meta = entry.planMeta, !meta.isEmpty {
                        Text(meta).font(.caption2).foregroundColor(Theme.studioMuted(scheme)).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        if let b = entry.beanDraft {
                            Button("豆子入库") {
                                closeChatThen { model.beanFormDraft = b }
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(Theme.studioSurface(scheme)).foregroundColor(Theme.studioInk(scheme)).cornerRadius(8)
                        }
                        Button("编辑器改存") {
                            closeChatThen {
                                model.editorLaunch = EditorLaunch(profile: p, sourceProposalID: nil)
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Theme.studioSurface(scheme)).foregroundColor(Theme.studioInk(scheme)).cornerRadius(8)

                        Button("用它冲 ›") {
                            let bean = entry.beanDraft
                            closeChatThen {
                                if let b = bean {
                                    model.settings.beanInput.beanName = b.name
                                    model.settings.beanInput.roastLevel = BeanVisionPolicy.roastLevelEnum(for: b.roastLevel)
                                    model.settings.beanInput.process = BeanVisionPolicy.processEnum(for: b.process)
                                    model.settings.beanInput.doseG = b.doseGrams
                                    model.settings.preparedDoseG = b.doseGrams
                                }
                                model.selectedProfileID = p.id
                                model.openExtraction(profile: p)
                                model.showToast("已载入「\(p.name)」到工作台，确认后可手动开泵")
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Theme.studioPrimary(scheme)).foregroundColor(Theme.studioOnPrimary(scheme)).cornerRadius(8)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.studioSurface(scheme))
                .cornerRadius(10)
            }

            Text("以上仅为草稿，未经你确认不会自动入库，也不会自动启动机器。")
                .font(.caption2).foregroundColor(Theme.studioMuted(scheme))
        }
    }

    private func closeChatThen(_ action: @escaping () -> Void) {
        model.isAIChatPresented = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            action()
        }
    }
}
