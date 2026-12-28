import SwiftUI
import OpenDATACore

/// 二级设置页：蓝牙杯贴打印机（独立 BLE 通道，不占用/干扰咖啡机与电子秤连接）
struct PrinterSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var printer = PrinterManager.shared

    var body: some View {
        Form {
            Section {
                Picker("打印机协议", selection: $printer.selectedKind) {
                    ForEach(PrinterProtocolKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    Text(printer.selectedKind.subtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Theme.ink)
                    Text(printer.selectedKind == .escpos
                         ? "适用市面常见 58/80mm 便携蓝牙热敏小票机。若你的打印机原本连『趣打印/汉印/佳博』等官方 App，请先在那边断开再在这里连接。"
                         : "适用硕方 Supvan T50 / Katasymbol 标签打印机（协议帧 7E 5A）。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.muted)
                }
                .padding(.vertical, 4)
            } header: {
                Label("打印机类型", systemImage: "printer")
            }

            Section {
                if printer.isConnected {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.readyGreen)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(printer.connectedName).font(.system(size: 15, weight: .semibold))
                            Text("蓝牙已连接").font(.system(size: 11)).foregroundColor(Theme.muted)
                        }
                        Spacer()
                        Button("断开") { printer.disconnect() }
                            .font(.system(size: 13, weight: .medium))
                    }
                } else {
                    HStack {
                        if printer.isScanning {
                            Button("停止扫描") { printer.stopScan() }
                        } else {
                            Button { printer.startScan() } label: {
                                Label("扫描附近打印机", systemImage: "dot.radiowaves.left.and.right")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.ink)
                        }
                        Spacer()
                        Text("自动过滤非打印设备").font(.system(size: 11)).foregroundColor(Theme.muted)
                    }

                    if !printer.candidates.isEmpty {
                        ForEach(printer.candidates) { c in
                            Button {
                                printer.selectedKind = c.kind
                                printer.connect(candidate: c)
                            } label: {
                                HStack {
                                    Image(systemName: c.kind == .supvanT50 ? "tag.fill" : "printer.fill")
                                        .foregroundColor(Theme.muted)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(c.name).font(.system(size: 14, weight: .medium)).foregroundColor(Theme.ink)
                                        Text("\(c.kind.rawValue) · 信号 \(c.rssi) dBm").font(.system(size: 11)).foregroundColor(Theme.muted)
                                    }
                                    Spacer()
                                    Text("连接").font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.ink)
                                }
                            }
                        }
                    }
                }

                if !printer.statusMessage.isEmpty {
                    Text(printer.statusMessage)
                        .font(.system(size: 12))
                        .foregroundColor(printer.statusMessage.contains("完成") || printer.statusMessage.contains("已连接") ? Theme.readyGreen : Theme.muted)
                }
            } header: {
                Label("设备扫描与连接", systemImage: "antenna.radiowaves.left.and.right")
            } footer: {
                Text("打印机使用独立的蓝牙通道，扫描只持续最多 25 秒；已内置过滤咖啡机(DATA/Wendougee)、电子秤(Acaia/Timemore)、磨豆机(BOOKOO/Motto/DF54)等特征名，不会抢占萃取蓝牙链路。")
            }

            if printer.selectedKind == .escpos {
                Section {
                    Picker("小票纸宽度", selection: $printer.receiptWidthMm) {
                        Text("58 mm（杯贴常用）").tag(58)
                        Text("80 mm（宽纸高清）").tag(80)
                    }
                    Toggle("打印后自动切纸", isOn: $printer.autoCutEnabled)
                } header: {
                    Label("ESC/POS 纸张参数", systemImage: "doc")
                }
            } else {
                Section {
                    HStack {
                        Text("标签宽度")
                        Spacer()
                        Picker("标签宽度", selection: $printer.labelWidthMm) {
                            ForEach([30, 40, 50], id: \.self) { Text("\($0) mm").tag($0) }
                        }
                        .labelsHidden()
                    }
                    HStack {
                        Text("标签高度")
                        Spacer()
                        Picker("标签高度", selection: $printer.labelHeightMm) {
                            ForEach([40, 50, 60, 70, 80], id: \.self) { Text("\($0) mm").tag($0) }
                        }
                        .labelsHidden()
                    }
                    Toggle("无芯片标签纸兼容模式", isOn: $printer.noChipPaperMode)
                    Text("未使用官方带 RFID 芯片标签纸时保持开启：App 会自动向标签机写入对应尺寸的合成参数再打印。发送前强制自检 LZMA 解压一致性，绝不向机器发送未验证压缩块。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.muted)
                } header: {
                    Label("硕方 T50 标签参数", systemImage: "tag")
                }
            }

            Section {
                Button {
                    Task { await printer.printSelfTest() }
                } label: {
                    HStack {
                        if printer.isPrinting {
                            ProgressView().padding(.trailing, 6)
                            Text(printer.progressText.isEmpty ? "正在打印…" : printer.progressText)
                        } else {
                            Image(systemName: "printer.fill")
                            Text(printer.isConnected ? "打印一张测试曲线杯贴" : "连接后可打印测试杯贴")
                        }
                    }
                }
                .disabled(!printer.isConnected || printer.isPrinting)

            } header: {
                Label("试打验证", systemImage: "checkmark.seal")
            }
        }
        .navigationTitle("杯贴打印机")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 历史记录 / 冲煮详情页弹出的「生成曲线杯贴」面板
struct CupLabelSheet: View {
    let shot: ShotRecord
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var printer = PrinterManager.shared
    @State private var previewImage: UIImage? = nil
    @State private var pngFileURL: URL? = nil
    @State private var showPrinterSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    // 预览卡片
                    VStack(spacing: 10) {
                        if let img = previewImage {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 420)
                                .background(Color.white)
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.black.opacity(0.12), lineWidth: 1))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)
                        } else {
                            ProgressView().frame(height: 300)
                        }
                        Text(previewSizeCaption)
                            .font(.system(size: 11))
                            .foregroundColor(Theme.muted)
                    }
                    .padding(16)
                    .background(Theme.softCard)
                    .clipShape(RoundedRectangle(cornerRadius: 18))

                    // 协议与纸张快捷选择
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("打印机类型").font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Picker("协议", selection: $printer.selectedKind) {
                                Text("ESC/POS 小票机").tag(PrinterProtocolKind.escpos)
                                Text("硕方 T50").tag(PrinterProtocolKind.supvanT50)
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        }

                        if printer.selectedKind == .escpos {
                            HStack {
                                Text("纸宽").font(.system(size: 13)).foregroundColor(Theme.muted)
                                Picker("纸宽", selection: $printer.receiptWidthMm) {
                                    Text("58mm").tag(58)
                                    Text("80mm").tag(80)
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 150)
                            }
                        } else {
                            HStack {
                                Text("标签尺寸").font(.system(size: 13)).foregroundColor(Theme.muted)
                                Spacer()
                                Picker("宽", selection: $printer.labelWidthMm) {
                                    ForEach([30, 40, 50], id: \.self) { Text("\($0)mm").tag($0) }
                                }
                                .frame(width: 85)
                                Picker("高", selection: $printer.labelHeightMm) {
                                    ForEach([40, 50, 60, 70, 80], id: \.self) { Text("\($0)mm").tag($0) }
                                }
                                .frame(width: 85)
                            }
                        }
                    }
                    .padding(16)
                    .background(Theme.softCard)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .onChange(of: printer.selectedKind) { _ in rebuildPreview() }
                    .onChange(of: printer.receiptWidthMm) { _ in rebuildPreview() }
                    .onChange(of: printer.labelWidthMm) { _ in rebuildPreview() }
                    .onChange(of: printer.labelHeightMm) { _ in rebuildPreview() }

                    // 打印与分享操作
                    VStack(spacing: 10) {
                        if printer.isConnected {
                            Button {
                                Task { await printer.printShot(shot) }
                            } label: {
                                HStack {
                                    if printer.isPrinting { ProgressView().tint(.white).padding(.trailing, 6) }
                                    else { Image(systemName: "printer.fill") }
                                    Text(printer.isPrinting ? (printer.progressText.isEmpty ? "正在打印…" : printer.progressText) : "蓝牙打印曲线杯贴")
                                        .font(.system(size: 15, weight: .semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Theme.ink)
                                .foregroundColor(Color(uiColor: .systemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                            }
                            .disabled(printer.isPrinting)
                        } else {
                            Button {
                                showPrinterSettings = true
                            } label: {
                                Label("连接蓝牙打印机后直打（当前未连接）", systemImage: "printer.badge.exclamationmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(Theme.ink)
                                    .foregroundColor(Color(uiColor: .systemBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                            }
                        }

                        if !printer.statusMessage.isEmpty {
                            Text(printer.statusMessage)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(printer.statusMessage.contains("完成") ? Theme.readyGreen : Theme.muted)
                                .multilineTextAlignment(.center)
                        }

                        if let url = pngFileURL {
                            ShareLink(item: url, preview: SharePreview("曲线杯贴 - \(shot.beanName.isEmpty ? shot.profileName : shot.beanName)", image: Image(uiImage: previewImage ?? UIImage()))) {
                                HStack {
                                    Image(systemName: "square.and.arrow.up")
                                    Text("导出 / 分享杯贴图片（可直接存相册或发给标签 App）")
                                        .font(.system(size: 13, weight: .medium))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.border, lineWidth: 1))
                            }
                        }
                    }

                    Text("提示：杯贴包含真实萃取压力曲线（实线，左轴 0~12 bar）与流速曲线（虚线，右轴 0~6 ml/s）、粉量/液重/粉水比/水温与日期。打印时若机器正在运行萃取，本功能使用独立蓝牙通道，不会向咖啡机发送任何指令。")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.muted)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background(Theme.adaptivePageBg)
            .navigationTitle("曲线杯贴")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showPrinterSettings) {
                NavigationStack {
                    PrinterSettingsView()
                        .environmentObject(model)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("完成") { showPrinterSettings = false }
                            }
                        }
                }
            }
            .onAppear { rebuildPreview() }
        }
    }

    private var previewSizeCaption: String {
        if printer.selectedKind == .escpos {
            return "ESC/POS 位图预览 · \(printer.receiptWidthMm)mm 纸宽（含 \(printer.receiptWidthMm >= 80 ? 576 : 384) 像素打印宽度）"
        }
        return "硕方 T50 标签预览 · \(printer.labelWidthMm) × \(printer.labelHeightMm) mm"
    }

    private func rebuildPreview() {
        if printer.selectedKind == .escpos {
            let w = printer.receiptWidthMm >= 80 ? 576 : 384
            let h = printer.receiptWidthMm >= 80 ? 800 : 560
            previewImage = CupLabelRenderer.render(shot: shot, widthDots: w, heightDots: h)
        } else {
            let w = min(384, max(160, printer.labelWidthMm * 8))
            let h = min(1200, max(120, printer.labelHeightMm * 8))
            previewImage = CupLabelRenderer.render(shot: shot, widthDots: w, heightDots: h)
        }
        if let img = previewImage, let data = img.pngData() {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("OpenDATA_CupLabel_\(shot.id.uuidString.prefix(8)).png")
            try? data.write(to: url, options: .atomic)
            pngFileURL = url
        }
    }
}
