import SwiftUI
import UIKit
import UniformTypeIdentifiers
import OpenDATACore

/// 曲线 JSON 统一导入面板：支持多选文件（放宽 UTType 防置灰）、剪贴板、文本粘贴与实时预览确认
struct CurveImportSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var textInput: String = ""
    @State private var didLoadInitial = false
    @State private var showFileImporter = false
    @State private var fileNotes: [String] = []
    @State private var showQRScanner = false

    private static let allowedTypes: [UTType] = [.json, .text, .plainText, .data]

    private var livePreview: CurveImportPreview? {
        guard !textInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return CurveImportParser.preview(from: textInput)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 来源与两个主入口按钮
                        if !model.curveImportSourceLabel.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text")
                                Text(model.curveImportSourceLabel)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .font(.caption)
                            .foregroundColor(Theme.studioMuted(scheme))
                        }

                        HStack(spacing: 10) {
                            Button {
                                showFileImporter = true
                            } label: {
                                Label("选择 .json 文件", systemImage: "folder.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .foregroundColor(Theme.studioOnPrimary(scheme))
                                    .background(Theme.studioPrimary(scheme))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)

                            Button {
                                readFromPasteboard()
                            } label: {
                                Label("读取剪贴板", systemImage: "doc.on.clipboard")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .foregroundColor(Theme.studioInk(scheme))
                                    .background(Theme.studioCard(scheme))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.studioBorder(scheme), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            showQRScanner = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "qrcode.viewfinder").font(.body.weight(.semibold))
                                Text("扫码导入（相机扫码 / 相册选二维码）").font(.subheadline.weight(.semibold))
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.studioMuted(scheme))
                            }
                            .foregroundColor(Theme.studioInk(scheme))
                            .padding(.horizontal, 14)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Theme.studioCard(scheme))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.studioBorder(scheme), lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Text("支持曲线二维码分享链接（opendata://curve）、OpenHOYI 曲线分享二维码 / 链接、iOS / 安卓 OpenDATA 曲线 JSON 与完整备份；原 JSON 导入全部保留。")
                            .font(.caption2)
                            .foregroundColor(Theme.studioMuted(scheme))
                            .fixedSize(horizontal: false, vertical: true)

                        if !fileNotes.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(fileNotes, id: \.self) { note in
                                    Text(note)
                                        .font(.caption2)
                                        .foregroundColor(Color.orange)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }

                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $textInput)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(minHeight: 90, maxHeight: 140)
                                .padding(4)
                                .background(Theme.studioCard(scheme))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.studioBorder(scheme), lineWidth: 1))
                            if textInput.isEmpty {
                                Text("在此粘贴 JSON 或曲线分享链接，也可点上方「扫码导入」…")
                                    .font(.caption)
                                    .foregroundColor(Theme.studioMuted(scheme))
                                    .padding(.leading, 12)
                                    .padding(.top, 14)
                                    .allowsHitTesting(false)
                            }
                        }

                        previewSection
                    }
                    .padding(16)
                }

                // 底部固定确认栏
                let count = livePreview?.candidates.count ?? 0
                let canImport = count > 0
                VStack(spacing: 6) {
                    Button {
                        confirmImport()
                    } label: {
                        Text(canImport ? "确认导入 \(count) 条曲线" : "请先选择文件或粘贴有效曲线 JSON")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .foregroundColor(canImport ? .white : Theme.studioMuted(scheme))
                            .background(canImport ? Theme.studioPrimary(scheme) : Theme.studioCard(scheme))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canImport)

                    Text("导入后生成独立副本，不覆盖现有曲线，也不会改动当前已选用的萃取曲线。")
                        .font(.caption2)
                        .foregroundColor(Theme.studioMuted(scheme))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.studioPage(scheme))
            }
            .background(Theme.studioPage(scheme))
            .navigationTitle("导入曲线（JSON / 二维码）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(Theme.studioPrimary(scheme))
                }
            }
            .onAppear {
                if !didLoadInitial {
                    didLoadInitial = true
                    textInput = model.curveImportInitialText
                }
            }
.sheet(isPresented: $showQRScanner) {
    CurveQRScannerSheet(onResult: { raw in
        textInput = raw
        fileNotes = ["已从二维码 / 分享链接识别内容，请在下方确认预览"]
    })
    .environmentObject(model)
}
.onChange(of: model.curveImportInitialText) { newValue in
    if !newValue.isEmpty && newValue != textInput { textInput = newValue }
}
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: Self.allowedTypes, allowsMultipleSelection: true) { result in
                handleFileResult(result)
            }
        }
    }

    @ViewBuilder
    private var previewSection: some View {
        if let pv = livePreview {
            if let err = pv.parseError {
                VStack(alignment: .leading, spacing: 6) {
                    Label("暂时无法识别为曲线 JSON", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Color.red)
                    Text(err)
                        .font(.caption)
                        .foregroundColor(Color.red.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("识别到 \(pv.candidates.count) 条可导入曲线" + (pv.rejected.isEmpty ? "" : "，\(pv.rejected.count) 条未通过"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.studioInk(scheme))

                    if pv.isFullBackup {
                        Text("检测到完整备份文件：此处仅导入其中的曲线，不会改动你的豆仓库存与冲煮历史。")
                            .font(.caption2)
                            .foregroundColor(Theme.studioPrimary(scheme))
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.studioPrimary(scheme).opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    ForEach(Array(pv.candidates.enumerated()), id: \.offset) { _, cand in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(cand.profile.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(Theme.studioInk(scheme))
                            let unit = cand.profile.finishKind == .weight ? "g" : "mL"
                            Text("\(cand.profile.roastTag) · \(cand.profile.isPourOverSeq == true ? "手冲" : "意式") · \(cand.profile.brewTempC)°C · 目标 \(Int(cand.profile.finishValue))\(unit) · \(cand.profile.stages.count) 段")
                                .font(.caption)
                                .foregroundColor(Theme.studioMuted(scheme))
                            ForEach(Array(cand.warnings.prefix(2).enumerated()), id: \.offset) { _, w in
                                Text("• " + w)
                                    .font(.caption2)
                                    .foregroundColor(Color.orange)
                            }
                            if cand.warnings.count > 2 {
                                Text("• 另有 \(cand.warnings.count - 2) 条适配说明已写入曲线备注")
                                    .font(.caption2)
                                    .foregroundColor(Color.orange)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.studioCard(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    ForEach(Array(pv.rejected.prefix(5).enumerated()), id: \.offset) { _, r in
                        Text("✕ \(r.label)：\(r.reason)")
                            .font(.caption2)
                            .foregroundColor(Color.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // ==================== 文件与剪贴板读取 ====================

    private func handleFileResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            var jsonRoots: [Any] = []
            var notes: [String] = []
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                do {
                    let data = try Data(contentsOf: url)
                    if access { url.stopAccessingSecurityScopedResource() }
                    if let rawText = String(data: data, encoding: .utf8), CurveQRShareCodec.previewIfSharedInput(rawText) != nil {
                        textInput = rawText
                        notes.append("文件「\(url.lastPathComponent)」包含曲线分享链接，已载入下方预览")
                        continue
                    }
                    // 去掉 BOM 与 markdown 包裹尝试解析根 JSON
                    if let root = tryParseAnyJSON(from: data) {
                        jsonRoots.append(root)
                    } else {
                        notes.append("文件「\(url.lastPathComponent)」不是有效的 JSON，已跳过")
                    }
                } catch {
                    if access { url.stopAccessingSecurityScopedResource() }
                    notes.append("文件「\(url.lastPathComponent)」读取失败：\(error.localizedDescription)")
                }
            }
            fileNotes = notes
            if jsonRoots.count == 1, urls.count == 1, let data = try? JSONSerialization.data(withJSONObject: jsonRoots[0], options: [.prettyPrinted]) {
                textInput = String(decoding: data, as: UTF8.self)
            } else if !jsonRoots.isEmpty, let data = try? JSONSerialization.data(withJSONObject: jsonRoots, options: [.prettyPrinted]) {
                textInput = String(decoding: data, as: UTF8.self)
            }
        case .failure(let error):
            let ns = error as NSError
            // 用户主动取消不报错
            if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return }
            fileNotes = ["文件选择失败：\(error.localizedDescription)"]
        }
    }

    private func tryParseAnyJSON(from data: Data) -> Any? {
        var clean = data
        if clean.count >= 3, clean[clean.startIndex] == 0xEF, clean[clean.startIndex + 1] == 0xBB, clean[clean.startIndex + 2] == 0xBF {
            clean = clean.subdata(in: (clean.startIndex + 3)..<clean.endIndex)
        }
        if let obj = try? JSONSerialization.jsonObject(with: clean, options: [.fragmentsAllowed]) {
            return obj
        }
        // 若含 markdown 围栏或前后杂文本，提取首个平衡块
        let text = String(data: clean, encoding: .utf8) ?? String(decoding: clean, as: UTF8.self)
        let pv = CurveImportParser.preview(from: text)
        if let cleanData = pv.cleanJSONData, let obj = try? JSONSerialization.jsonObject(with: cleanData, options: [.fragmentsAllowed]) {
            return obj
        }
        return nil
    }

    private func readFromPasteboard() {
        if let str = UIPasteboard.general.string, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            textInput = str
            fileNotes = []
        } else {
            model.showToast("剪贴板为空，请先复制曲线 JSON 文本")
        }
    }

    private func confirmImport() {
        guard let pv = livePreview, !pv.candidates.isEmpty else { return }
        let drafts = pv.candidates.map { $0.profile }
        let saved = model.confirmImportCurves(drafts)
        guard !saved.isEmpty else {
            model.showToast("导入失败，请重试")
            return
        }
        // 通知曲线库切到详情页展示刚导入曲线；RootView 的 sheet onDismiss 会切 Tab 到曲线库
        if let first = saved.first {
            model.curveDetailToOpenID = first.id
        }
        dismiss()
        model.showToast(saved.count == 1 ? "已导入曲线「\(saved[0].name)」" : "已导入 \(saved.count) 条曲线")
    }
}
