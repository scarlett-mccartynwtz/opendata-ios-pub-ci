import SwiftUI
import OpenDATACore
import UIKit
import CoreImage
import AVFoundation
import PhotosUI
import Vision

// MARK: - 二维码生成（白底静区 + 最近邻放大，保证锐利好扫）

enum CurveQRImageRenderer {
    static func qrImage(for content: String, side: CGFloat = 420) -> UIImage? {
        guard !content.isEmpty, let data = content.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ci = filter.outputImage, ci.extent.width > 0 else { return nil }
        let ctx = CIContext(options: nil)
        guard let cg = ctx.createCGImage(ci, from: ci.extent) else { return nil }
        let base = UIImage(cgImage: cg)

        let size = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            let inset: CGFloat = (side * 0.08).rounded()
            let inner = side - inset * 2
            let cgCtx = UIGraphicsGetCurrentContext()
            cgCtx?.interpolationQuality = .none
            base.draw(in: CGRect(x: inset, y: inset, width: inner, height: inner))
        }
    }
}

// MARK: - 官方风格曲线分享卡片画布（浅瓷 / 暗夜双主题，对标 OpenHOYI 食谱卡）

enum CurveCardStyle: String, CaseIterable {
    case porcelain
    case obsidian

    var label: String {
        self == .porcelain ? "浅瓷" : "暗夜"
    }

    var bgTop: Color { self == .porcelain ? Color(hex: 0xFCFBF8) : Color(hex: 0x13191D) }
    var bgBottom: Color { self == .porcelain ? Color(hex: 0xF1F4F1) : Color(hex: 0x1B242B) }
    var cardFill: Color { self == .porcelain ? Color(hex: 0xFFFFFF) : Color(hex: 0x1C252C) }
    var kpiFill: Color { self == .porcelain ? Color(hex: 0xF3F6F4) : Color(hex: 0x25313A) }
    var border: Color { self == .porcelain ? Color(hex: 0xE2E8E4) : Color(hex: 0x2E3B45) }
    var ink: Color { self == .porcelain ? Color(hex: 0x13181C) : Color(hex: 0xF1F5F7) }
    var subInk: Color { self == .porcelain ? Color(hex: 0x354047) : Color(hex: 0xC5CFD6) }
    var muted: Color { self == .porcelain ? Color(hex: 0x6A767F) : Color(hex: 0x8E9BA5) }
    var pillFill: Color { self == .porcelain ? Color(hex: 0xE6F3EF) : Color(hex: 0x14394B) }
    var pillInk: Color { self == .porcelain ? Color(hex: 0x0B6A61) : Color(hex: 0x7FD8CE) }
    var pressureLine: Color { self == .porcelain ? Color(hex: 0x0E7C72) : Color(hex: 0x5AC8BE) }
    var flowLine: Color { self == .porcelain ? Color(hex: 0x3A6FD8) : Color(hex: 0x6FA8FF) }
}

struct CurveShareCardCanvas: View {
    let profile: BrewProfile
    let qrImage: UIImage?
    var style: CurveCardStyle = .porcelain
    var includeQR: Bool = true
    var noteText: String = ""

    private let cardWidth: CGFloat = 340

    private var modeBadgeText: String {
        if profile.isPourOverSeq == true { return "手冲 SEQ" }
        if profile.stages.contains(where: { $0.priority == .flow }) { return "变压变流" }
        return "恒压萃取"
    }

    private var totalWaterValue: String {
        if let wm = profile.totalWaterMl, wm > 0 {
            return "\(Int(wm.rounded()))"
        }
        let sum: Double = profile.stages.reduce(0.0) { $0 + ($1.targetWaterMl ?? 0.0) }
        if sum > 0 { return "\(Int(sum.rounded()))" }
        return "—"
    }

    private var targetWeightValue: String {
        let v = profile.finishValue
        return abs(v - v.rounded()) < 0.05 ? "\(Int(v.rounded()))" : String(format: "%.1f", v)
    }

    private var targetWeightUnit: String {
        profile.finishKind == .weight ? "g" : "mL"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBlock
            kpiRow
            curveChartCard
            stagesListBlock
            if !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                noteBlock
            }
            footerBlock
        }
        .padding(14)
        .background(
            LinearGradient(
                colors: [style.bgTop, style.bgBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(style.border, lineWidth: 1)
        )
        .frame(width: cardWidth)
    }

    private var headerBlock: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("RECIPE PROFILE · OPENDATA")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(style.muted)
                Text(profile.name.isEmpty ? "未命名曲线" : profile.name)
                    .font(.system(size: 21, weight: .bold))
                    .foregroundColor(style.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Text(modeBadgeText)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(style.pillInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(style.pillFill)
                .clipShape(Capsule())
        }
        .padding(.bottom, 10)
    }

    private var kpiRow: some View {
        HStack(spacing: 8) {
            kpiTile(value: "\(profile.brewTempC)", unit: "°C", title: "水温")
            kpiTile(value: targetWeightValue, unit: targetWeightUnit, title: profile.finishKind == .weight ? "目标液重" : "目标水量")
            kpiTile(value: totalWaterValue, unit: totalWaterValue == "—" ? "" : "ml", title: "总水量上限")
        }
        .padding(.bottom, 10)
    }

    private func kpiTile(value: String, unit: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10))
                .foregroundColor(style.muted)
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 20, weight: .bold).monospacedDigit())
                    .foregroundColor(style.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(style.muted)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 58)
        .background(style.kpiFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var curveChartCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("目标曲线")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(style.muted)
                Spacer()
                HStack(spacing: 10) {
                    legendItem(color: style.pressureLine, label: "压力")
                    if profile.stages.contains(where: { $0.priority == .flow }) {
                        legendItem(color: style.flowLine, label: "流量")
                    }
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ForEach(1..<4, id: \.self) { i in
                        Rectangle()
                            .fill(style.border)
                            .frame(height: 0.6)
                            .position(x: geo.size.width / 2, y: geo.size.height * CGFloat(i) / 4.0)
                    }
                    pressureAreaPath(in: geo.size)
                        .fill(style.pressureLine.opacity(0.12))
                    pressureStepPath(in: geo.size)
                        .stroke(style.pressureLine, style: StrokeStyle(lineWidth: 2.2, lineJoin: .round))
                    if profile.stages.contains(where: { $0.priority == .flow }) {
                        flowStepPath(in: geo.size)
                            .stroke(style.flowLine, style: StrokeStyle(lineWidth: 1.6, dash: [4, 3]))
                    }
                    HStack(spacing: 0) {
                        ForEach(Array(profile.stages.enumerated()), id: \.offset) { idx, _ in
                            Text("\(idx + 1)")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundColor(style.muted)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(height: 86)
        }
        .padding(10)
        .background(style.kpiFill)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.bottom, 10)
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.system(size: 9)).foregroundColor(style.muted)
        }
    }

    private func pressureStepPath(in size: CGSize) -> Path {
        stepPath(in: size, useFlow: false)
    }

    private func flowStepPath(in size: CGSize) -> Path {
        stepPath(in: size, useFlow: true)
    }

    private func stepPath(in size: CGSize, useFlow: Bool) -> Path {
        var path = Path()
        let stages = profile.stages
        guard !stages.isEmpty else { return path }
        let plotH = size.height - 14
        let totalSec: Double = stages.map { Double(max(1, $0.duration)) }.reduce(0, +)
        let maxP = max(10.0, stages.map { $0.pressure }.max() ?? 10.0)
        let maxF = max(6.0, stages.map { $0.flow }.max() ?? 6.0)
        var curX: CGFloat = 0
        for (idx, st) in stages.enumerated() {
            let w = size.width * CGFloat(Double(max(1, st.duration)) / totalSec)
            let val = useFlow ? min(1.0, max(0.0, st.flow / maxF)) : min(1.0, max(0.0, st.pressure / maxP))
            let y = plotH * (1.0 - CGFloat(val)) + 4
            if idx == 0 {
                path.move(to: CGPoint(x: 0, y: y))
            } else {
                path.addLine(to: CGPoint(x: curX, y: y))
            }
            path.addLine(to: CGPoint(x: min(size.width, curX + w), y: y))
            curX += w
        }
        return path
    }

    private func pressureAreaPath(in size: CGSize) -> Path {
        var path = stepPath(in: size, useFlow: false)
        path.addLine(to: CGPoint(x: size.width, y: size.height - 10))
        path.addLine(to: CGPoint(x: 0, y: size.height - 10))
        path.closeSubpath()
        return path
    }

    private var stagesListBlock: some View {
        VStack(spacing: 0) {
            ForEach(Array(profile.stages.prefix(8).enumerated()), id: \.offset) { idx, st in
                HStack(spacing: 8) {
                    Text(String(format: "%02d", idx + 1))
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundColor(style.pillInk)
                        .frame(width: 24, height: 20)
                        .background(style.pillFill)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    Text(st.label.isEmpty ? (st.priority == .flow ? "流量段" : "压力段") : st.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(style.subInk)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(stageValueText(st))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(style.ink)
                    Text(stageTimeText(st, isLast: idx == profile.stages.count - 1))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(style.muted)
                        .frame(minWidth: 34, alignment: .trailing)
                }
                .padding(.vertical, 4)
            }
            if profile.stages.count > 8 {
                Text("其余 \(profile.stages.count - 8) 段已完整写入二维码与链接")
                    .font(.system(size: 10))
                    .foregroundColor(style.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 3)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(style.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(style.border, lineWidth: 1))
    }

    private func stageValueText(_ st: BrewStage) -> String {
        if st.priority == .flow {
            return String(format: "%.1f mL/s", st.flow)
        }
        return String(format: "%.1f bar", st.pressure)
    }

    private func stageTimeText(_ st: BrewStage, isLast: Bool) -> String {
        if let wg = st.effectiveStageWeightG {
            return String(format: "%.0fg", wg)
        }
        return "\(Int(st.duration))s"
    }

    private var noteBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("冲煮备注")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(style.muted)
            Text(noteText)
                .font(.system(size: 11))
                .foregroundColor(style.subInk)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.kpiFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.top, 8)
    }

    private var footerBlock: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("OpenDATA · 咖啡萃取配方")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(style.ink)
                Text(includeQR ? "扫码或粘贴口令链接一键导入" : "OpenHOYI 兼容配方 · 链接导入")
                    .font(.system(size: 9))
                    .foregroundColor(style.muted)
            }
            Spacer(minLength: 6)
            if includeQR, let qr = qrImage {
                Image(uiImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 54, height: 54)
                    .padding(3)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(style.border, lineWidth: 0.8))
            } else {
                Text("RECIPE")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(1.5)
                    .foregroundColor(style.pillInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(style.pillFill)
                    .clipShape(Capsule())
            }
        }
        .padding(.top, 10)
    }
}

// MARK: - 曲线分享工作台（对标 OpenHOYI CurveShareActivity，精简不臃肿）

struct CurveQRShareSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let profile: BrewProfile

    @AppStorage("curve_share_card_style") private var styleRaw: String = CurveCardStyle.porcelain.rawValue
    @State private var includeQR: Bool = true
    @State private var includeNote: Bool = false
    @State private var noteText: String = ""
    @State private var qrImage: UIImage? = nil
    @State private var showActivitySheet = false
    @State private var activityItems: [Any] = []
    @State private var showFullPreview = false
    @State private var moreExpanded = false
    @State private var detailExpanded = false
    @State private var savedFeedback = false

    private var cardStyle: CurveCardStyle {
        CurveCardStyle(rawValue: styleRaw) ?? .porcelain
    }

    private var effectiveNote: String {
        includeNote ? String(noteText.prefix(120)) : ""
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    previewHeader
                    cardPreview
                    styleSection
                    contentSection
                    Divider()
                        .padding(.vertical, 14)
                    primaryActions
                    moreDisclosure
                    Text("对方可用相机或本 App 曲线页「扫码导入」扫描卡片上的二维码，也可直接粘贴你复制的口令链接导入。兼容 OpenHOYI 官方分享格式。")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                        .padding(.bottom, 24)
                }
                .padding(.horizontal, 16)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("分享曲线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showActivitySheet) {
                ActivityShareSheet(activityItems: activityItems)
            }
            .sheet(isPresented: $showFullPreview) {
                fullPreviewSheet
            }
            .onAppear {
                if noteText.isEmpty { noteText = String(profile.notes.prefix(120)) }
                let link = CurveQRShareCodec.encodeShareURL(profile: profile)
                qrImage = CurveQRImageRenderer.qrImage(for: link, side: 420)
            }
        }
    }

    private var previewHeader: some View {
        HStack {
            Text("成品实时预览 · 点击看大图")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Spacer()
            Text("\(cardStyle.label) · \(includeQR ? "含二维码" : "无二维码")")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var cardPreview: some View {
        CurveShareCardCanvas(
            profile: profile,
            qrImage: qrImage,
            style: cardStyle,
            includeQR: includeQR,
            noteText: effectiveNote
        )
        .shadow(color: Color.black.opacity(0.08), radius: 12, x: 0, y: 6)
        .frame(maxWidth: .infinity)
        .onTapGesture { showFullPreview = true }
        .accessibilityIdentifier("share_card_preview")
    }

    private var styleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("卡片风格")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.top, 14)
            HStack(spacing: 10) {
                styleButton(for: .porcelain, swatchTop: Color(hex: 0xFCFBF8), swatchBottom: Color(hex: 0xE6F3EF))
                styleButton(for: .obsidian, swatchTop: Color(hex: 0x1C252C), swatchBottom: Color(hex: 0x58A6FF))
            }
        }
    }

    private func styleButton(for target: CurveCardStyle, swatchTop: Color, swatchBottom: Color) -> some View {
        let selected = cardStyle == target
        return Button {
            styleRaw = target.rawValue
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(LinearGradient(colors: [swatchTop, swatchBottom], startPoint: .top, endPoint: .bottom))
                    .frame(width: 24, height: 24)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                Text(target.label)
                    .font(.system(size: 14, weight: selected ? .semibold : .medium))
                    .foregroundColor(.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(Theme.accent(model.settings.accentName))
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? Theme.accent(model.settings.accentName) : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(target == .porcelain ? "share_style_porcelain" : "share_style_obsidian")
    }

    private var contentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("展示内容")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.top, 14)
            HStack(spacing: 10) {
                toggleChip(title: "导入二维码", icon: "qrcode", on: $includeQR)
                    .accessibilityIdentifier("share_chip_qr")
                toggleChip(title: "冲煮备注", icon: "text.alignleft", on: $includeNote)
                    .accessibilityIdentifier("share_chip_note")
            }
            if includeNote {
                VStack(alignment: .trailing, spacing: 4) {
                    TextField("例如：适合浅烘水洗 · 18g粉 · 28s 出杯", text: $noteText, axis: .vertical)
                        .font(.system(size: 13))
                        .lineLimit(2...4)
                        .padding(10)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .onChange(of: noteText) { val in
                            if val.count > 120 {
                                noteText = String(val.prefix(120))
                            }
                        }
                    Text("\(noteText.count)/120")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private func toggleChip(title: String, icon: String, on: Binding<Bool>) -> some View {
        Button {
            on.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            .foregroundColor(on.wrappedValue ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(on.wrappedValue ? Theme.accent(model.settings.accentName) : Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var primaryActions: some View {
        VStack(spacing: 10) {
            Button {
                shareCardImage()
            } label: {
                Label("分享配方卡片", systemImage: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(Theme.accent(model.settings.accentName))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("share_action_card")

            HStack(spacing: 10) {
                Button {
                    saveCardToAlbum()
                } label: {
                    Label(savedFeedback ? "已保存" : "存相册", systemImage: savedFeedback ? "checkmark" : "arrow.down.to.line")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("share_action_save_album")

                Button {
                    copyPassphrase()
                } label: {
                    Label("复制口令链接", systemImage: "link")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("share_action_copy_link")
            }
        }
    }

    private var moreDisclosure: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { moreExpanded.toggle() }
            } label: {
                HStack {
                    Text("更多方式 / 专业输出")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                    Spacer()
                    Image(systemName: moreExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("share_more_toggle")

            if moreExpanded {
                VStack(spacing: 8) {
                    if let url = model.cachedProfileShareURL(profile) {
                        ShareLink(item: url) {
                            Label("直接分享 JSON 文件", systemImage: "doc.badge.arrow.up")
                                .font(.system(size: 13))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(11)
                                .background(Color(uiColor: .secondarySystemGroupedBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    Button {
                        detailExpanded.toggle()
                    } label: {
                        Label(detailExpanded ? "收起完整参数" : "查看完整参数详情", systemImage: "list.bullet.rectangle")
                            .font(.system(size: 13))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(11)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    if detailExpanded {
                        Text(fullDetailText())
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.bottom, 4)
            }
        }
    }

    private var fullPreviewSheet: some View {
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 20) {
                    CurveShareCardCanvas(
                        profile: profile,
                        qrImage: qrImage,
                        style: cardStyle,
                        includeQR: includeQR,
                        noteText: effectiveNote
                    )
                    .scaleEffect(1.04)
                    .padding(.top, 48)
                    Button("关闭大图") { showFullPreview = false }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.18))
                        .clipShape(Capsule())
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 40)
            }
        }
    }

    private func fullDetailText() -> String {
        var lines: [String] = ["\(profile.name) · \(Int(profile.brewTempC))°C · \(targetSummaryText())"]
        for (i, st) in profile.stages.enumerated() {
            let v = st.priority == .flow ? String(format: "%.1f mL/s", st.flow) : String(format: "%.1f bar", st.pressure)
            lines.append("第\(i + 1)段 \(st.label)：\(v) · \(Int(st.duration))s" + (st.waitAfter > 0 ? " + 浸\(Int(st.waitAfter))s" : ""))
        }
        return lines.joined(separator: "\n")
    }

    private func targetSummaryText() -> String {
        profile.finishKind == .weight
            ? String(format: "目标液重 %.0fg", profile.finishValue)
            : String(format: "目标泵水量 %.0fmL", profile.finishValue)
    }

    @MainActor
    private func renderCardImage() -> UIImage? {
        let link = CurveQRShareCodec.encodeShareURL(profile: profile)
        let qr = CurveQRImageRenderer.qrImage(for: link, side: 540) ?? qrImage
        let canvas = CurveShareCardCanvas(
            profile: profile,
            qrImage: qr,
            style: cardStyle,
            includeQR: includeQR,
            noteText: effectiveNote
        )
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 3.0
        return renderer.uiImage
    }

    private func shareCardImage() {
        if let img = renderCardImage() {
            activityItems = [img]
            showActivitySheet = true
        } else {
            activityItems = [CurveQRShareCodec.shareMessage(profile: profile)]
            showActivitySheet = true
        }
    }

    private func saveCardToAlbum() {
        guard let img = renderCardImage() else {
            model.showToast("卡片生成中，请稍后再试")
            return
        }
        UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
        savedFeedback = true
        model.showToast("配方卡片已保存到相册")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            savedFeedback = false
        }
    }

    private func copyPassphrase() {
        UIPasteboard.general.string = CurveQRShareCodec.shareMessage(profile: profile)
        model.showToast("口令链接已复制，对方粘贴即可导入")
    }
}

// MARK: - 相册识码（Vision 优先 + CoreImage 兜底，识别率拉满）

enum AlbumQRDecoder {
    static func decodeStrings(from image: UIImage) -> [String] {
        var found: [String] = []

        if let cg = image.cgImage {
            let req = VNDetectBarcodesRequest()
            req.symbologies = [.qr]
            let handler = VNImageRequestHandler(cgImage: cg, orientation: cgOrientation(image.imageOrientation), options: [:])
            if let _ = try? handler.perform([req]), let results = req.results {
                for obs in results {
                    if let payload = obs.payloadStringValue, !payload.isEmpty {
                        found.append(payload)
                    }
                }
            }
        }

        if found.isEmpty, let ciImg = CIImage(image: image) {
            let ctx = CIContext()
            let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: ctx, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
            let features = detector?.features(in: ciImg) ?? []
            for case let qr as CIQRCodeFeature in features {
                if let msg = qr.messageString, !msg.isEmpty {
                    found.append(msg)
                }
            }
        }

        // 去重保序
        var uniq: [String] = []
        for s in found where !uniq.contains(s) {
            uniq.append(s)
        }
        return uniq
    }

    private static func cgOrientation(_ o: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch o {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}

// MARK: - 相机实时扫码底层（UIViewControllerRepresentable）

struct QRCodeCameraPreview: UIViewControllerRepresentable {
    @Binding var torchOn: Bool
    let onDetected: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerViewController {
        let vc = ScannerViewController()
        vc.onDetected = onDetected
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerViewController, context: Context) {
        uiViewController.onDetected = onDetected
        uiViewController.setTorch(torchOn)
    }

}

final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var isConfigured = false
    private var lastFireTime: TimeInterval = 0
    var onDetected: ((String) -> Void)?
    private var torchEnabled = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSessionIfNeeded()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        NotificationCenter.default.addObserver(self, selector: #selector(handleCameraAuthorizedNotification), name: Notification.Name("OpenDATACameraAuthorized"), object: nil)
        configureAndStartSessionIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        configureAndStartSessionIfNeeded()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleCameraAuthorizedNotification() {
        DispatchQueue.main.async { [weak self] in
            self?.configureAndStartSessionIfNeeded()
        }
    }

    private func configureAndStartSessionIfNeeded() {
        configureSessionIfNeeded()
        startSession()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
        setTorch(false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    private func configureSessionIfNeeded() {
        guard !isConfigured else { return }
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        session.beginConfiguration()
        if session.canAddInput(input) { session.addInput(input) }
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
        }
        session.commitConfiguration()

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        previewLayer = layer
        isConfigured = true
    }

    func startSession() {
        guard isConfigured, !session.isRunning else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    func stopSession() {
        guard session.isRunning else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.stopRunning()
        }
    }

    func setTorch(_ on: Bool) {
        guard torchEnabled != on || on else { return }
        torchEnabled = on
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            if on {
                try? device.setTorchModeOn(level: 0.6)
            } else {
                device.torchMode = .off
            }
            device.unlockForConfiguration()
        } catch {
            // 忽略设备不支持手电筒时的异常
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        let now = Date().timeIntervalSince1970
        guard now - lastFireTime > 1.5 else { return }
        for obj in metadataObjects {
            guard let code = obj as? AVMetadataMachineReadableCodeObject,
                  code.type == .qr, let raw = code.stringValue, !raw.isEmpty else { continue }
            lastFireTime = now
            onDetected?(raw)
            break
        }
    }
}

// MARK: - 统一扫码弹窗（相机实时扫 + 相册选图识码 + 手电筒 + 粘贴兜底）

struct CurveQRScannerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// 识别到有效二维码字符串后的回调（组件内部会先关闭扫码弹窗，动画结束后触发回调）
    let onResult: (String) -> Void

    @State private var torchOn = false
    @State private var cameraDenied = false
    @State private var pickedItem: PhotosPickerItem? = nil
    @State private var multiResults: [String] = []
    @State private var lastPayload: String = ""
    @State private var hintText = "将二维码放入取景框内，自动识别"
    @State private var hasTriggered = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Color.black.ignoresSafeArea(edges: .top)

                    if cameraDenied {
                        VStack(spacing: 14) {
                            Image(systemName: "camera.fill.badge.ellipsis")
                                .font(.system(size: 42))
                                .foregroundStyle(.white.opacity(0.7))
                            Text("相机权限未开启")
                                .font(.headline).foregroundStyle(.white)
                            Text("可前往设置开启相机权限，或直接点下方「相册选二维码」识别曲线二维码图片")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                            Button("前往系统设置") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 20).padding(.vertical, 9)
                            .background(Color.white.opacity(0.2))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                        }
                    } else {
                        QRCodeCameraPreview(torchOn: $torchOn) { raw in
                            handleScanned(raw, autoClose: true)
                        }
                        // 取景框四角装饰
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Color.white.opacity(0.92), lineWidth: 2.5)
                            .frame(width: 236, height: 236)
                            .background(Color.clear)
                            .shadow(color: Color.black.opacity(0.35), radius: 2)
                    }

                    VStack {
                        Spacer()
                        Text(hintText)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(Color.black.opacity(0.5))
                            .clipShape(Capsule())
                            .padding(.bottom, 22)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 360)
                .clipped()

                VStack(spacing: 12) {
                    if !multiResults.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("图片中识别到 \(multiResults.count) 个二维码，请选择：")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.muted)
                            ForEach(0..<multiResults.count, id: \.self) { idx in
                                let item = multiResults[idx]
                                Button {
                                    finishAndCallback(item)
                                } label: {
                                    HStack {
                                        Text("码 \(idx + 1)：\(shortPreview(item))")
                                            .font(.caption)
                                            .lineLimit(1)
                                            .foregroundStyle(Color.primary)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                                    }
                                    .padding(10)
                                    .background(Color(uiColor: .secondarySystemBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                    }

                    HStack(spacing: 10) {
                        PhotosPicker(selection: $pickedItem, matching: .images, photoLibrary: .shared()) {
                            Label("相册选二维码", systemImage: "photo.on.rectangle")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Theme.accent(model.settings.accentName))
                                .foregroundStyle(Color.white)
                                .clipShape(Capsule())
                        }

                        Button {
                            torchOn.toggle()
                        } label: {
                            Label(torchOn ? "关灯" : "手电筒", systemImage: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .background(Color(uiColor: .secondarySystemBackground))
                                .foregroundStyle(Color.primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)

                    Button {
                        if let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
                            handleScanned(str, autoClose: true)
                        } else {
                            model.showToast("剪贴板为空，请先复制曲线分享链接")
                        }
                    } label: {
                        Label("粘贴剪贴板里的分享链接", systemImage: "doc.on.clipboard")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 10)
                }
                .padding(.top, 16)
                .background(Color(uiColor: .systemBackground))
            }
            .navigationTitle("扫码导入曲线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                requestCameraAccess()
            }
            .onChange(of: pickedItem) { item in
                handlePickedPhotoItem(item)
            }
        }
    }

    private func handlePickedPhotoItem(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task { @MainActor in
            await decodeSelectedPhoto(item)
        }
    }

    @MainActor
    private func decodeSelectedPhoto(_ item: PhotosPickerItem) async {
        let data = try? await item.loadTransferable(type: Data.self)
        guard let imgData = data, let img = UIImage(data: imgData) else {
            model.showToast("未能读取该图片")
            pickedItem = nil
            return
        }
        let codes = AlbumQRDecoder.decodeStrings(from: img)
        pickedItem = nil
        if codes.isEmpty {
            hintText = "未在这张图里识别到二维码，换一张更清晰的试试"
            model.showToast("未识别到二维码")
            multiResults = []
        } else if codes.count == 1 {
            handleScanned(codes[0], autoClose: true)
        } else {
            multiResults = codes
        }
    }

    private func requestCameraAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraDenied = false
            NotificationCenter.default.post(name: Notification.Name("OpenDATACameraAuthorized"), object: nil)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    cameraDenied = !granted
                    if granted {
                        NotificationCenter.default.post(name: Notification.Name("OpenDATACameraAuthorized"), object: nil)
                    }
                }
            }
        default:
            cameraDenied = true
        }
    }

    private func handleScanned(_ raw: String, autoClose: Bool) {
        guard !hasTriggered else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if autoClose {
            // 轻微去抖：同一个结果在 sheet 关闭前不重复触发
            if trimmed == lastPayload { return }
            lastPayload = trimmed
            finishAndCallback(trimmed)
        } else {
            multiResults = [trimmed]
        }
    }

    private func finishAndCallback(_ raw: String) {
        hasTriggered = true
        torchOn = false
        dismiss()
        let copied = raw
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            onResult(copied)
        }
    }

    private func shortPreview(_ s: String) -> String {
        String(s.prefix(60))
    }
}
