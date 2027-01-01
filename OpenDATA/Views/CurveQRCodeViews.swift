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

// MARK: - 曲线分享卡片画布（屏幕展示与 ImageRenderer 出图共用）

struct CurveShareCardCanvas: View {
    let profile: BrewProfile
    let qrImage: UIImage?
    var qrSide: CGFloat = 204

    private var cardWidth: CGFloat { 340 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "qrcode")
                        .font(.system(size: 12, weight: .bold))
                    Text("曲线配方卡")
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.07))
                .clipShape(Capsule())

                Spacer()

                Text("温豆季 · OpenDATA")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.secondary)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(profile.name)
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Color.black)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(CurveQRShareCodec.summaryLine(for: profile))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.secondary)
            }

            HStack(spacing: 8) {
                metricBox(title: "水温", value: "\(profile.brewTempC)°C")
                metricBox(title: profile.finishKind == .weight ? "目标液重" : "目标水量",
                          value: finishValueText)
                metricBox(title: "阶段 / 类型", value: segmentLabel)
            }

            HStack {
                Spacer(minLength: 0)
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white)
                        .frame(width: qrSide + 20, height: qrSide + 20)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.black.opacity(0.08), lineWidth: 1)
                        )
                    if let qr = qrImage {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: qrSide, height: qrSide)
                    } else {
                        ProgressView()
                            .frame(width: qrSide, height: qrSide)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)

            VStack(spacing: 3) {
                Text("微信扫一扫 / App「曲线 → 扫码导入」")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.black)
                Text("支持曲线二维码识别一键导入 · 也可长按识别分享链接")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(20)
        .frame(width: cardWidth)
        .background(
            LinearGradient(
                colors: [Color(red: 0.985, green: 0.984, blue: 0.98), Color(red: 0.95, green: 0.95, blue: 0.94)],
                startPoint: .top, endPoint: .bottom
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private var finishValueText: String {
        let u = profile.finishKind == .weight ? "g" : "mL"
        if profile.finishKind == .weight {
            let v = profile.finishValue.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(profile.finishValue)) : String(format: "%.1f", profile.finishValue)
            return "\(v)\(u)"
        }
        return "\(Int(profile.finishValue.rounded()))\(u)"
    }

    private var segmentLabel: String {
        if profile.usesRecordingCurve { return "手滑轨迹" }
        return "\(profile.stages.count) 段" + (profile.isPourOverSeq == true ? "手冲" : "")
    }

    private func metricBox(title: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.secondary)
            Text(value)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(Color.black)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - 曲线二维码分享弹窗

struct CurveQRShareSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let profile: BrewProfile

    @State private var qrImage: UIImage? = nil
    @State private var showActivitySheet = false
    @State private var activityItems: [Any] = []
    @State private var savedToast = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    CurveShareCardCanvas(profile: profile, qrImage: qrImage, qrSide: 186)
                        .shadow(color: Color.black.opacity(0.10), radius: 16, x: 0, y: 8)
                        .padding(.top, 10)

                    VStack(spacing: 10) {
                        Button {
                            renderAndShareCard()
                        } label: {
                            Label("分享二维码卡片图", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Theme.accent(model.settings.accentName))
                                .foregroundStyle(Color.white)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        HStack(spacing: 10) {
                            Button {
                                saveToAlbum()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: savedToast ? "checkmark.circle.fill" : "arrow.down.to.line.compact")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(savedToast ? "已保存" : "存相册")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(Color.primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color(uiColor: .secondarySystemBackground))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                UIPasteboard.general.string = CurveQRShareCodec.shareMessage(profile: profile)
                                model.showToast("已复制分享文案与导入链接")
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text("复制链接")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(Color.primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color(uiColor: .secondarySystemBackground))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        if let jsonURL = model.cachedProfileShareURL(profile) {
                            ShareLink(item: jsonURL) {
                                Label("分享完整 JSON 原文件（含完整备注）", systemImage: "doc.badge.arrow.up")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 4)
                            }
                        }
                    }
                    .padding(.horizontal, 20)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("导入方式：")
                            .font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted)
                        Text("对方用微信扫一扫识别后打开链接，或在本 App「曲线」页点「扫码导入」扫描/选择这张图片，即可弹出预览确认导入。原 JSON 导入不受影响。")
                            .font(.caption2)
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
            }
            .background(Theme.adaptivePageBg.ignoresSafeArea())
            .navigationTitle("二维码分享曲线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showActivitySheet) {
                ActivityShareSheet(activityItems: activityItems)
            }
            .onAppear {
                let link = CurveQRShareCodec.encodeShareURL(profile: profile)
                qrImage = CurveQRImageRenderer.qrImage(for: link, side: 480)
            }
        }
    }

    @MainActor
    private func renderCardImage() -> UIImage? {
        let link = CurveQRShareCodec.encodeShareURL(profile: profile)
        let qr = CurveQRImageRenderer.qrImage(for: link, side: 620) ?? qrImage
        let canvas = CurveShareCardCanvas(profile: profile, qrImage: qr, qrSide: 236)
            .padding(24)
            .background(Color.white)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 3.0
        return renderer.uiImage
    }

    private func renderAndShareCard() {
        if let img = renderCardImage() {
            activityItems = [img, CurveQRShareCodec.shareMessage(profile: profile)]
            showActivitySheet = true
        } else {
            activityItems = [CurveQRShareCodec.shareMessage(profile: profile)]
            showActivitySheet = true
        }
    }

    private func saveToAlbum() {
        guard let img = renderCardImage() else {
            model.showToast("卡片生成中，请稍后再试")
            return
        }
        UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
        savedToast = true
        model.showToast("曲线二维码卡片已保存到相册")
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
