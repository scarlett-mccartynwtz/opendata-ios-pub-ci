import Foundation
import CoreBluetooth
import UIKit
import OpenDATACore

enum PrinterProtocolKind: String, CaseIterable, Identifiable {
    case escpos = "ESC/POS"
    case supvanT50 = "硕方 T50"

    var id: String { rawValue }
    var subtitle: String {
        switch self {
        case .escpos: return "蓝牙热敏小票机（58mm / 80mm 通用）"
        case .supvanT50: return "硕方 T50 / Katasymbol 标签打印机（7E 5A）"
        }
    }
}

struct PrinterCandidate: Identifiable, Equatable {
    let id: UUID
    var name: String
    var kind: PrinterProtocolKind
    var rssi: Int
}

// MARK: - 曲线杯贴图像绘制（热敏黑白高对比排版 + 真实压力/流速曲线）

enum CupLabelRenderer {
    /// 绘制一张白底黑字的竖版杯贴（像素尺寸 1:1 对应热敏点数，避免缩放模糊）。
    static func render(shot: ShotRecord, widthDots: Int, heightDots: Int, beanRoaster: String? = nil) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: widthDots, height: heightDots), format: format)
        return renderer.image { ctx in
            let rect = CGRect(x: 0, y: 0, width: widthDots, height: heightDots)
            UIColor.white.setFill()
            ctx.fill(rect)

            let s = CGFloat(widthDots) / 384.0
            let ink = UIColor.black
            let darkGray = UIColor(white: 0.25, alpha: 1)
            let grid = UIColor(white: 0.72, alpha: 1)
            let margin = 10 * s
            let contentW = CGFloat(widthDots) - margin * 2
            var y: CGFloat = margin + 6 * s

            // 外边框
            UIColor.black.withAlphaComponent(0.85).setStroke()
            let borderPath = UIBezierPath(rect: rect.insetBy(dx: 3 * s, dy: 3 * s))
            borderPath.lineWidth = 2 * s
            borderPath.stroke()

            func drawCentered(_ text: String, font: UIFont, at yy: CGFloat, color: UIColor = ink, maxLines: Int = 1) -> CGFloat {
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                para.lineBreakMode = maxLines > 1 ? .byWordWrapping : .byTruncatingTail
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
                let bounding = CGRect(x: margin, y: yy, width: contentW, height: 1000)
                let size = (text as NSString).boundingRect(with: bounding.size, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil)
                let h = min(size.height, font.lineHeight * CGFloat(maxLines) + 4)
                (text as NSString).draw(with: CGRect(x: margin, y: yy, width: contentW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], attributes: attrs, context: nil)
                return h
            }

            func drawLeft(_ text: String, font: UIFont, x: CGFloat, at yy: CGFloat, width: CGFloat, color: UIColor = ink) -> CGFloat {
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let size = (text as NSString).size(withAttributes: attrs)
                let h = min(size.height, font.lineHeight + 2)
                (text as NSString).draw(with: CGRect(x: x, y: yy, width: width, height: h), options: [.truncatesLastVisibleLine], attributes: attrs, context: nil)
                return h
            }

            // 顶部品牌小标
            let headerH = drawCentered("OPEN DATA  ·  咖啡萃取杯贴", font: .boldSystemFont(ofSize: 13 * s), at: y, color: darkGray)
            y += headerH + 6 * s
            // 粗分隔线
            ink.setFill()
            ctx.fill(CGRect(x: margin, y: y, width: contentW, height: 3 * s))
            y += 12 * s

            // 豆名/曲线名（大字，最多 2 行）
            let beanTitle = shot.beanName.trimmingCharacters(in: .whitespacesAndNewlines)
            let mainTitle = beanTitle.isEmpty ? shot.profileName : beanTitle
            let titleH = drawCentered(mainTitle, font: .boldSystemFont(ofSize: 26 * s), at: y, maxLines: 2)
            y += titleH + 3 * s
            var sub = [beanRoaster, shot.profileName].compactMap { $0 }.filter { !$0.isEmpty && $0 != mainTitle }.joined(separator: " · ")
            if sub.isEmpty { sub = shot.profileSnapshot.roastTag }
            let subH = drawCentered(sub, font: .systemFont(ofSize: 13 * s), at: y, color: darkGray, maxLines: 1)
            y += subH + 12 * s

            // 2x2 参数块
            let boxGap = 8 * s
            let boxW = (contentW - boxGap) / 2
            let boxH = 46 * s
            let yieldText = shot.measuredYieldG > 0 ? String(format: "%.0f g", shot.measuredYieldG) : "--"
            let ratioText = shot.doseG > 0 && shot.measuredYieldG > 0 ? String(format: "1:%.1f", shot.measuredYieldG / shot.doseG) : "--"
            let avgTemp = shot.samples.isEmpty ? Double(shot.profileSnapshot.brewTempC) : (shot.samples.map { $0.temp }.reduce(0, +) / Double(shot.samples.count))
            let tempText = String(format: "%.0f°C", avgTemp > 1 ? avgTemp : Double(shot.profileSnapshot.brewTempC))
            let items: [(String, String)] = [
                ("粉量 DOSE", String(format: "%.1f g", shot.doseG)),
                ("液重 YIELD", yieldText),
                ("粉水比 RATIO", ratioText),
                ("水温 / 时长", "\(tempText) · \(Int(shot.durationS.rounded()))s")
            ]
            for idx in 0..<4 {
                let col = idx % 2, row = idx / 2
                let bx = margin + CGFloat(col) * (boxW + boxGap)
                let by = y + CGFloat(row) * (boxH + boxGap)
                let r = CGRect(x: bx, y: by, width: boxW, height: boxH)
                darkGray.setStroke()
                let p = UIBezierPath(roundedRect: r, cornerRadius: 4 * s)
                p.lineWidth = 1.2 * s
                p.stroke()
                drawCenteredInRect(items[idx].0, font: .systemFont(ofSize: 10 * s), rect: CGRect(x: bx, y: by + 5 * s, width: boxW, height: 14 * s), color: darkGray)
                drawCenteredInRect(items[idx].1, font: .boldSystemFont(ofSize: 16 * s), rect: CGRect(x: bx, y: by + 21 * s, width: boxW, height: 22 * s), color: ink)
            }
            y += boxH * 2 + boxGap * 2 + 12 * s

            // 曲线区（占剩余高度的一部分，留出底部备注/日期/条码区）
            let reservedBottom: CGFloat = 86 * s
            let chartH = max(90 * s, CGFloat(heightDots) - y - reservedBottom - margin)
            drawCurves(in: CGRect(x: margin, y: y, width: contentW, height: chartH), shot: shot, s: s, ink: ink, grid: grid)
            y += chartH + 8 * s

            // 口味与备注摘要（最多 2 行）
            if !shot.tasteTags.isEmpty {
                let tagStr = "口味：" + shot.tasteTags.joined(separator: " · ")
                y += drawCentered(tagStr, font: .boldSystemFont(ofSize: 13 * s), at: y, maxLines: 1) + 3 * s
            }
            let footerDate = DateFormatter()
            footerDate.dateFormat = "yyyy-MM-dd HH:mm"
            drawCentered(footerDate.string(from: shot.startedAt) + String(format: "  ·  峰值 %.1f bar", shot.peakPressure), font: .systemFont(ofSize: 11 * s), at: y, color: darkGray)
        }
    }

    private static func drawCenteredInRect(_ text: String, font: UIFont, rect: CGRect, color: UIColor) {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
    }

    private static func drawCurves(in rect: CGRect, shot: ShotRecord, s: CGFloat, ink: UIColor, grid: UIColor) {
        UIColor(white: 0.98, alpha: 1).setFill()
        UIBezierPath(rect: rect).fill()
        grid.setStroke()
        let frame = UIBezierPath(rect: rect)
        frame.lineWidth = 1.2 * s
        frame.stroke()

        // 图例区在图表上方
        let legendH = 20 * s
        let plotRect = CGRect(x: rect.minX + 28 * s, y: rect.minY + legendH + 6 * s, width: rect.width - 40 * s, height: rect.height - legendH - 28 * s)
        guard plotRect.height > 20 else { return }

        // 水平网格 + 左侧压力刻度
        for i in 0...4 {
            let yy = plotRect.maxY - CGFloat(i) / 4.0 * plotRect.height
            let path = UIBezierPath()
            path.move(to: CGPoint(x: plotRect.minX, y: yy))
            path.addLine(to: CGPoint(x: plotRect.maxX, y: yy))
            UIColor(white: 0.86, alpha: 1).setStroke()
            path.lineWidth = 0.8 * s
            path.stroke()
            let lbl = "\(i * 3)" // 0..12 bar 刻度
            (lbl as NSString).draw(at: CGPoint(x: rect.minX + 5 * s, y: yy - 7 * s), withAttributes: [.font: UIFont.systemFont(ofSize: 9 * s), .foregroundColor: UIColor.darkGray])
        }

        // 图例
        let pLine = UIBezierPath()
        pLine.move(to: CGPoint(x: plotRect.minX, y: rect.minY + 10 * s))
        pLine.addLine(to: CGPoint(x: plotRect.minX + 22 * s, y: rect.minY + 10 * s))
        ink.setStroke(); pLine.lineWidth = 2.4 * s; pLine.stroke()
        ("压力bar(左)" as NSString).draw(at: CGPoint(x: plotRect.minX + 26 * s, y: rect.minY + 3 * s), withAttributes: [.font: UIFont.systemFont(ofSize: 9 * s), .foregroundColor: ink])

        let fLine = UIBezierPath()
        var legendDash: [CGFloat] = [3 * s, 3 * s]
        legendDash.withUnsafeBufferPointer { fLine.setLineDash($0.baseAddress, count: 2, phase: 0) }
        fLine.move(to: CGPoint(x: plotRect.minX + 100 * s, y: rect.minY + 10 * s))
        fLine.addLine(to: CGPoint(x: plotRect.minX + 122 * s, y: rect.minY + 10 * s))
        fLine.lineWidth = 2.0 * s; fLine.stroke()
        ("流速ml/s(右0~6)" as NSString).draw(at: CGPoint(x: plotRect.minX + 126 * s, y: rect.minY + 3 * s), withAttributes: [.font: UIFont.systemFont(ofSize: 9 * s), .foregroundColor: ink])

        let duration = max(1.0, shot.samples.last?.time ?? shot.durationS)
        func xPos(_ t: Double) -> CGFloat { plotRect.minX + CGFloat(min(1.0, max(0, t / duration))) * plotRect.width }

        // 流速虚线
        if !shot.samples.isEmpty {
            let fp = UIBezierPath()
            for (idx, sample) in shot.samples.enumerated() {
                let pt = CGPoint(x: xPos(sample.time), y: plotRect.maxY - CGFloat(min(1.0, max(0, sample.flow / 6.0))) * plotRect.height)
                if idx == 0 { fp.move(to: pt) } else { fp.addLine(to: pt) }
            }
            UIColor.darkGray.setStroke()
            var dash: [CGFloat] = [4 * s, 3 * s]
            dash.withUnsafeBufferPointer { fp.setLineDash($0.baseAddress, count: 2, phase: 0) }
            fp.lineWidth = 1.6 * s
            fp.stroke()
            fp.setLineDash([], count: 0, phase: 0)
        }

        // 压力实线
        let pp = UIBezierPath()
        let pts: [(Double, Double)] = shot.samples.isEmpty
            ? stride(from: 0.0, through: shot.profileSnapshot.plannedWallDuration, by: 1.0).map { ($0, shot.profileSnapshot.targetPoint(at: $0).pressure) }
            : shot.samples.map { ($0.time, $0.pressure) }
        for (idx, pair) in pts.enumerated() {
            let pt = CGPoint(x: xPos(pair.0), y: plotRect.maxY - CGFloat(min(1.0, max(0, pair.1 / 12.0))) * plotRect.height)
            if idx == 0 { pp.move(to: pt) } else { pp.addLine(to: pt) }
        }
        ink.setStroke()
        pp.lineWidth = 2.4 * s
        pp.stroke()

        // 横轴时间标签
        ("0s" as NSString).draw(at: CGPoint(x: plotRect.minX - 2 * s, y: plotRect.maxY + 5 * s), withAttributes: [.font: UIFont.systemFont(ofSize: 9 * s), .foregroundColor: UIColor.darkGray])
        let endStr = "\(Int(duration.rounded()))s"
        (endStr as NSString).draw(at: CGPoint(x: plotRect.maxX - 24 * s, y: plotRect.maxY + 5 * s), withAttributes: [.font: UIFont.systemFont(ofSize: 9 * s), .foregroundColor: UIColor.darkGray])
    }

    /// 把 UIImage 转成 [UInt32] 的 0xAARRGGBB 像素数组（背景已是不透明白底，字节序精确无预乘偏差）。
    static func argbPixels(from image: UIImage, widthDots: Int, heightDots: Int) -> [UInt32] {
        let count = max(1, widthDots * heightDots)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: count * 4, alignment: 4)
        defer { raw.deallocate() }
        memset(raw, 0xFF, count * 4)
        guard let ctx = CGContext(data: raw, width: widthDots, height: heightDots,
                                  bitsPerComponent: 8, bytesPerRow: widthDots * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return [UInt32](repeating: 0xFFFFFFFF, count: count)
        }
        ctx.interpolationQuality = .high
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: widthDots, height: heightDots))
        UIGraphicsPushContext(ctx)
        image.draw(in: CGRect(x: 0, y: 0, width: widthDots, height: heightDots))
        UIGraphicsPopContext()
        let typed = raw.bindMemory(to: UInt32.self, capacity: count)
        return Array(UnsafeBufferPointer(start: typed, count: count))
    }

    /// ESC/POS 杯贴完整字节块：58mm -> 384 dots 宽，80mm -> 576 dots 宽，竖版直接沿走纸方向输出贴杯。
    static func escPosJob(shot: ShotRecord, widthMm: Int, roaster: String?, autoCut: Bool) -> [Data] {
        let widthDots = widthMm >= 80 ? 576 : 384
        let heightDots = widthMm >= 80 ? 800 : 560
        let img = render(shot: shot, widthDots: widthDots, heightDots: heightDots, beanRoaster: roaster)
        let px = argbPixels(from: img, widthDots: widthDots, heightDots: heightDots)
        let raster = EscPosThermalEncoder.packMonochromeRaster(argb: px, width: widthDots, height: heightDots)
        return EscPosThermalEncoder.encodeEscPosJob(raster: raster, widthDots: widthDots, heightDots: heightDots, feedLines: 5, autoCut: autoCut)
    }

    /// 硕方 T50 杯贴列优先打包位图（widthMm <= 48 对齐打印头，heightMm 沿走纸方向）。
    static func t50Bitmap(shot: ShotRecord, widthMm: Int, heightMm: Int, roaster: String?) -> T50PackedRaster {
        let wDots = min(384, max(160, widthMm * 8))
        let hDots = min(1200, max(120, heightMm * 8))
        let img = render(shot: shot, widthDots: wDots, heightDots: hDots, beanRoaster: roaster)
        let px = argbPixels(from: img, widthDots: wDots, heightDots: hDots)
        return SupvanT50Codec.packColumnMajor(argb: px, width: wDots, height: hDots)
    }
}

// MARK: - CoreBluetooth 打印传输（独立于咖啡机/秤/磨豆机，绝不在萃取时抢链路）

private final class PrinterBLETransport: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onDiscover: ((PrinterCandidate) -> Void)?
    var onReady: ((Bool) -> Void)? // true = 已连接就绪
    var onDisconnected: (() -> Void)?

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var active: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var pendingServices = 0
    private var isReady = false
    private var rxLock = NSLock()
    private var rxBytes: [UInt8] = []
    var kind: PrinterProtocolKind = .escpos

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: DispatchQueue.main, options: nil)
    }

    var isScanning: Bool { central.isScanning }

    func startScan(kind: PrinterProtocolKind?) {
        guard central.state == .poweredOn else { onReady?(false); return }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        _ = kind
    }

    func stopScan() {
        if central.isScanning { central.stopScan() }
    }

    func connect(id: UUID, kind: PrinterProtocolKind) {
        guard central.state == .poweredOn else { return }
        stopScan()
        guard let p = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        disconnect()
        self.kind = kind
        active = p
        p.delegate = self
        writeChar = nil
        isReady = false
        clearRx()
        central.connect(p, options: nil)
    }

    func disconnect() {
        stopScan()
        isReady = false
        writeChar = nil
        if let p = active {
            p.delegate = nil
            central.cancelPeripheralConnection(p)
        }
        active = nil
    }

    private func clearRx() {
        rxLock.lock()
        rxBytes.removeAll()
        rxLock.unlock()
    }

    private func appendRx(_ data: Data) {
        rxLock.lock()
        rxBytes.append(contentsOf: data)
        if rxBytes.count > 32768 { rxBytes = Array(rxBytes.suffix(16384)) }
        rxLock.unlock()
    }

    /// 读取下一段 BLE notify 字节（带超时，不阻塞主线程事件循环）。
    func readNext(timeoutSeconds: TimeInterval) async -> Data? {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
            if Task.isCancelled { return nil }
            rxLock.lock()
            if !rxBytes.isEmpty {
                let out = Data(rxBytes)
                rxBytes.removeAll()
                rxLock.unlock()
                return out
            }
            rxLock.unlock()
        }
        return nil
    }

    func writeFragmented(_ data: Data, fragmentSize: Int, interDelayMs: UInt64) async -> Bool {
        guard let p = active, let c = writeChar, p.state == .connected else { return false }
        var offset = 0
        let size = max(20, fragmentSize)
        while offset < data.count {
            if Task.isCancelled || p.state != .connected { return false }
            let end = min(offset + size, data.count)
            let piece = Data(data[offset..<end])
            if c.properties.contains(.write) {
                writeInFlight = true
                p.writeValue(piece, for: c, type: .withResponse)
                // 等待 didWriteValueFor 回调完成（超时 1s 兜底）
                let deadline = Date().addingTimeInterval(1.0)
                while writeInFlight {
                    if Date() > deadline || p.state != .connected { return p.state == .connected }
                    try? await Task.sleep(nanoseconds: 4_000_000)
                }
            } else {
                while !p.canSendWriteWithoutResponse {
                    try? await Task.sleep(nanoseconds: 8_000_000)
                    if p.state != .connected { return false }
                }
                p.writeValue(piece, for: c, type: .withoutResponse)
                // 仅在还有下一片时等待片间间隔（末片不空睡），参数单位为毫秒（ms -> ns 乘 1_000_000）
                if interDelayMs > 0, end < data.count {
                    try? await Task.sleep(nanoseconds: interDelayMs * 1_000_000)
                }
            }
            offset = end
        }
        return true
    }

    private var writeInFlight = false

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {}

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "未知设备"
        peripherals[peripheral.identifier] = peripheral
        guard PrinterManager.isLikelyPrinterName(name) else { return }
        let advKind = PrinterManager.inferProtocolKind(name: name, advUUIDs: (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map { $0.uuidString } ?? [])
        onDiscover?(PrinterCandidate(id: peripheral.identifier, name: name, kind: advKind, rssi: RSSI.intValue))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if active === peripheral { isReady = false; onDisconnected?() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if active === peripheral {
            isReady = false
            writeChar = nil
            onDisconnected?()
        }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === active else { return }
        let services = peripheral.services ?? []
        pendingServices = services.count
        if services.isEmpty { onReady?(false); return }
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === active, !isReady else { return }
        let chars = service.characteristics ?? []
        // 写特征：优先 .write（支持硬件流控回调），其次 .writeWithoutResponse
        let writeCandidates = chars.filter { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) }
        if writeChar == nil || (!writeChar!.properties.contains(.write) && writeCandidates.contains(where: { $0.properties.contains(.write) })) {
            writeChar = writeCandidates.first(where: { $0.properties.contains(.write) }) ?? writeCandidates.first
        }
        // 硕方/串口特征避免误写纯控制服务：排除常见 HID/Battery 无关项（以上已只挑含 write 属性的特征）
        for c in chars where c.properties.contains(.notify) || c.properties.contains(.indicate) {
            peripheral.setNotifyValue(true, for: c)
        }
        pendingServices = max(0, pendingServices - 1)
        if pendingServices == 0, let wc = writeChar {
            isReady = true
            let mtu = peripheral.maximumWriteValueLength(for: wc.properties.contains(.write) ? .withResponse : .withoutResponse)
            _ = mtu
            onReady?(true)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let data = characteristic.value { appendRx(data) }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        writeInFlight = false
    }

    var maxWritePayload: Int {
        guard let p = active, let c = writeChar else { return 64 }
        let len = p.maximumWriteValueLength(for: c.properties.contains(.write) ? .withResponse : .withoutResponse)
        return max(20, len)
    }

    func writeRawWait(_ data: Data) async -> Bool {
        await writeFragmented(data, fragmentSize: max(20, min(maxWritePayload, 128)), interDelayMs: 10)
    }
}

// MARK: - 打印机管理器

@MainActor
final class PrinterManager: ObservableObject {
    static let shared = PrinterManager()

    @Published var candidates: [PrinterCandidate] = []
    @Published var isScanning = false
    @Published var isConnected = false
    @Published var connectedName = ""
    @Published var selectedKind: PrinterProtocolKind = .escpos
    @Published var isPrinting = false
    @Published var progressText = ""
    @Published var statusMessage = ""

    // 纸张参数持久化
    @Published var receiptWidthMm: Int = UserDefaults.standard.object(forKey: "printer.receiptWidthMm") as? Int ?? 58 {
        didSet { UserDefaults.standard.set(receiptWidthMm, forKey: "printer.receiptWidthMm") }
    }
    @Published var labelWidthMm: Int = UserDefaults.standard.object(forKey: "printer.labelWidthMm") as? Int ?? 40 {
        didSet { UserDefaults.standard.set(labelWidthMm, forKey: "printer.labelWidthMm") }
    }
    @Published var labelHeightMm: Int = UserDefaults.standard.object(forKey: "printer.labelHeightMm") as? Int ?? 60 {
        didSet { UserDefaults.standard.set(labelHeightMm, forKey: "printer.labelHeightMm") }
    }
    @Published var noChipPaperMode: Bool = UserDefaults.standard.object(forKey: "printer.noChipMode") == nil ? true : UserDefaults.standard.bool(forKey: "printer.noChipMode") {
        didSet { UserDefaults.standard.set(noChipPaperMode, forKey: "printer.noChipMode") }
    }
    @Published var autoCutEnabled: Bool = UserDefaults.standard.object(forKey: "printer.autoCut") == nil ? true : UserDefaults.standard.bool(forKey: "printer.autoCut") {
        didSet { UserDefaults.standard.set(autoCutEnabled, forKey: "printer.autoCut") }
    }

    private let transport = PrinterBLETransport()
    private var scanStopTask: Task<Void, Never>?
    private var lastCandidateIDs: Set<UUID> = []
    private var suppressDiscoveryAfterReady = false

    private init() {
        transport.onDiscover = { [weak self] c in
            Task { @MainActor in
                guard let self, !self.suppressDiscoveryAfterReady else { return }
                if let idx = self.candidates.firstIndex(where: { $0.id == c.id }) {
                    self.candidates[idx] = c
                } else {
                    self.candidates.insert(c, at: 0)
                    self.candidates.sort { $0.rssi > $1.rssi }
                }
            }
        }
        transport.onReady = { [weak self] ok in
            Task { @MainActor in
                guard let self else { return }
                self.isConnected = ok
                if ok {
                    self.isScanning = false
                    if self.connectedName.isEmpty { self.connectedName = "蓝牙打印机" }
                    self.statusMessage = "已连接 \(self.connectedName)（\(self.selectedKind.rawValue)）"
                } else if self.connectedName.isEmpty {
                    self.statusMessage = "连接失败或未发现可用串口特征，请重试"
                }
            }
        }
        transport.onDisconnected = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isConnected = false
                self.isPrinting = false
                self.progressText = ""
                self.statusMessage = "打印机已断开"
            }
        }
    }

    nonisolated static func isLikelyPrinterName(_ name: String) -> Bool {
        let n = name.lowercased()
        // 严格排除咖啡机/秤/磨豆机等已知外设，杜绝误连抢蓝牙
        let banned = ["wendingji", "wendougee", "wdg_", "data-", "data_", "timemore", "bookoo", "motto", "df54", "df64", "acaia", "fellow", "felicita", "decnt", "dyc", "nexus", "espresso", "tare", "luna", "airbean"]
        if banned.contains(where: { n.contains($0) }) { return false }
        let allow = ["t50", "supvan", "katasymbol", "printer", "print", "pos", "mpt", "xp-", "xprinter", "rongta", "gp-", "gprinter", "hprt", "niimbot", "phomemo", "peripage", "58mm", "80mm", "thermal", "mtp", "bt-p", "bk-", "zd-", "print-"]
        return allow.contains(where: { n.contains($0) })
    }

    nonisolated static func inferProtocolKind(name: String, advUUIDs: [String] = []) -> PrinterProtocolKind {
        let n = name.lowercased()
        if n.contains("t50") || n.contains("supvan") || n.contains("katasymbol") || n.contains("t80") {
            return .supvanT50
        }
        _ = advUUIDs
        return .escpos
    }

    func startScan() {
        candidates.removeAll()
        lastCandidateIDs.removeAll()
        suppressDiscoveryAfterReady = false
        isScanning = true
        statusMessage = "正在扫描附近的蓝牙小票机 / 硕方标签机（25 秒自动停止）…"
        transport.startScan(kind: nil)
        scanStopTask?.cancel()
        scanStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.stopScan()
            if self.candidates.isEmpty { self.statusMessage = "未发现打印设备：请确认打印机已开机且未被手机系统蓝牙或其它 App 独占连接" }
        }
    }

    func stopScan() {
        transport.stopScan()
        isScanning = false
        scanStopTask?.cancel()
        scanStopTask = nil
    }

    func connect(candidate: PrinterCandidate) {
        stopScan()
        connectedName = candidate.name
        selectedKind = candidate.kind
        lastCandidateIDs = [candidate.id]
        suppressDiscoveryAfterReady = true
        isConnected = false
        statusMessage = "正在连接 \(candidate.name)…"
        transport.connect(id: candidate.id, kind: candidate.kind)
        // 连接超时保护（20 秒未就绪自动提示）
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, !self.isConnected, !Task.isCancelled else { return }
            self.transport.disconnect()
            self.statusMessage = "连接超时：若在手机系统蓝牙里已配对硕方/小票机，请先在 App 内连接（或忽略设备后重试）"
        }
    }

    func disconnect() {
        transport.disconnect()
        isConnected = false
        statusMessage = "已断开打印机连接"
    }

    // MARK: - 硕方指令辅助

    private func sendCommandAndAwait(cmd: Int, param1: Int = 0, param2: Int = 0, timeoutMs: Int = 4000, retry: Bool = true) async throws -> Data {
        let attempts = retry ? 2 : 1
        var accumulator = SupvanT50Codec.FrameAccumulator()
        let frame = SupvanT50Codec.buildCommandFrame(cmd: cmd, param1: param1, param2: param2)
        for _ in 1...attempts {
            _ = accumulator
            accumulator.clear()
            _ = await transport.writeRawWait(frame)
            let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
            while Date() < deadline {
                let remaining = max(0.05, deadline.timeIntervalSince(Date()))
                guard let chunk = await transport.readNext(timeoutSeconds: min(0.4, remaining)) else { continue }
                let frames = accumulator.push(Array(chunk))
                for f in frames where SupvanT50Codec.validateResponse(f, expectedCmd: cmd) {
                    return f
                }
            }
        }
        throw NSError(domain: "Printer", code: 1, userInfo: [NSLocalizedDescriptionKey: "硕方指令 0x\(String(cmd, radix: 16)) 无响应"])
    }

    private func queryT50Status() async throws -> T50PrinterStatus {
        let f = try await sendCommandAndAwait(cmd: SupvanT50Codec.cmdInquirySta)
        guard let s = SupvanT50Codec.parseStatusFrame(f) else {
            throw NSError(domain: "Printer", code: 2, userInfo: [NSLocalizedDescriptionKey: "硕方状态回包格式异常"])
        }
        return s
    }

    private func pollStatusUntil(timeoutSeconds: TimeInterval, allowNoChipRw: Bool,
                                 predicate: (T50PrinterStatus) throws -> Bool) async throws -> T50PrinterStatus {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while true {
            if Task.isCancelled { throw CancellationError() }
            let s = try await queryT50Status()
            if let err = s.blockingErrorText(allowNoChipRw: allowNoChipRw) {
                throw NSError(domain: "Printer", code: 3, userInfo: [NSLocalizedDescriptionKey: err])
            }
            if try predicate(s) { return s }
            if Date() > deadline {
                throw NSError(domain: "Printer", code: 4, userInfo: [NSLocalizedDescriptionKey: "等待打印机状态超时"])
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    // MARK: - 对外打印接口

    func printShot(_ shot: ShotRecord) async {
        guard !isPrinting else { return }
        guard isConnected else {
            statusMessage = "请先连接蓝牙打印机"
            return
        }
        isPrinting = true
        progressText = "准备曲线杯贴…"
        statusMessage = ""
        defer { isPrinting = false; progressText = "" }

        do {
            if selectedKind == .escpos {
                try await printEscPos(shot: shot)
            } else {
                try await printSupvanT50(shot: shot)
            }
            statusMessage = "杯贴打印完成 ✓"
        } catch is CancellationError {
            statusMessage = "打印已取消"
        } catch {
            statusMessage = "打印未完成：\(error.localizedDescription)"
        }
    }

    func printSelfTest() async {
        guard !isPrinting else { return }
        guard isConnected else { statusMessage = "请先连接蓝牙打印机"; return }
        isPrinting = true
        defer { isPrinting = false }
        do {
            let demo = makeSampleShot()
            if selectedKind == .escpos {
                try await printEscPos(shot: demo)
            } else {
                try await printSupvanT50(shot: demo)
            }
            statusMessage = "测试杯贴打印完成 ✓"
        } catch {
            statusMessage = "测试打印失败：\(error.localizedDescription)"
        }
    }

    private func makeSampleShot() -> ShotRecord {
        let p = BrewProfile(name: "经典变压浓缩 · 打印测试", notes: "", roastTag: "中烘", brewTempC: 92,
                            finishKind: .weight, finishValue: 36, stages: [BrewStage(label: "主萃", duration: 25, priority: .pressure, pressure: 9)])
        let samples = stride(from: 0.0, through: 28.0, by: 0.25).map { t -> BrewSample in
            let pressure = t < 3 ? t * 1.5 : min(9.2, 4.5 + (t - 3) * 0.9)
            let flow = max(0.2, 4.2 - t * 0.08)
            return BrewSample(seq: Int(t * 4), time: t, machineTime: t, pressure: pressure, flow: flow,
                              weight: min(36, t * 1.35), volume: t * 1.6, temp: 92)
        }
        return ShotRecord(startedAt: Date(), endedAt: Date(), profileId: p.id, profileName: p.name,
                          profileSnapshot: p, beanName: "OPEN DATA 测试豆", doseG: 18, targetYieldG: 36,
                          measuredYieldG: 36, durationS: 28, peakPressure: 9.2, avgPressure: 8.4, peakFlow: 4.2,
                          samples: samples, tasteTags: ["均衡", "坚果可可"], rating: 5, notes: "打印自检样张", aiReview: "", isMock: false)
    }

    private func printEscPos(shot: ShotRecord) async throws {
        progressText = "正在发送 ESC/POS 位图到 \(receiptWidthMm)mm 小票机…"
        let chunks = CupLabelRenderer.escPosJob(shot: shot, widthMm: receiptWidthMm, roaster: nil, autoCut: autoCutEnabled)
        let mtu = transport.maxWritePayload
        // 杂牌 BLE 小票机若仅支持 withoutResponse，用稍保守 24ms 间隔防止撑爆串口环形缓冲
        for chunk in chunks {
            if Task.isCancelled { throw CancellationError() }
            var offset = 0
            let pieceSize = max(20, min(mtu, 128))
            while offset < chunk.count {
                let end = min(offset + pieceSize, chunk.count)
                let piece = Data(chunk[offset..<end])
                // 单片下发后在片间由外层控制 24ms 间隔（修复 24_000ms=24s 放大千倍延时）
                _ = await transport.writeFragmented(piece, fragmentSize: pieceSize, interDelayMs: 0)
                offset = end
                if offset < chunk.count {
                    try? await Task.sleep(nanoseconds: 24_000_000)
                }
            }
        }
    }

    private func printSupvanT50(shot: ShotRecord) async throws {
        progressText = "硕方 T50 握手与读取耗材信息…"
        // 1. 握手状态与名称（最多重试 3 次）
        var statusOk = false
        for _ in 1...3 {
            if let f = try? await sendCommandAndAwait(cmd: SupvanT50Codec.cmdInquirySta, timeoutMs: 1500, retry: false),
               SupvanT50Codec.parseStatusFrame(f) != nil {
                statusOk = true
                break
            }
        }
        guard statusOk else {
            throw NSError(domain: "Printer", code: 10, userInfo: [NSLocalizedDescriptionKey: "未收到硕方 T50 状态应答：请确认连接的协议类型选择为「硕方 T50」，且小票机不要误选此协议"])
        }

        // 2. 检查压缩引擎可用性（在开始出纸前检查，避免废标签纸！）
        let raster = CupLabelRenderer.t50Bitmap(shot: shot, widthMm: labelWidthMm, heightMm: labelHeightMm, roaster: nil)
        let buffers = SupvanT50Codec.splitIntoPrintBuffers(raster: raster, marginTopDots: 8, marginBottomDots: 8, density: 8)
        progressText = "正在压缩标签位图并进行自检解码验证…"
        guard let page = SupvanLZMA1.compressPage(buffers: buffers, maxGroupBuffers: 4) else {
            throw NSError(domain: "Printer", code: 11, userInfo: [NSLocalizedDescriptionKey: "当前系统 LZMA 压缩引擎不可用或自检未通过，已取消发送（未出纸）。请改用「保存杯贴图片」或 ESC/POS 小票机。"])
        }

        // 3. 读取耗材 / 无芯片纸合成 RFID
        var allowNoChipRw = noChipPaperMode
        if let matFrame = try? await sendCommandAndAwait(cmd: SupvanT50Codec.cmdReturnMat, timeoutMs: 3000, retry: false),
           let media = SupvanT50Codec.parseMaterial(matFrame, fallbackWidthMm: labelWidthMm, fallbackHeightMm: labelHeightMm) {
            if case .noChip = media, noChipPaperMode {
                progressText = "检测到无芯片标签纸，正在写入兼容尺寸参数…"
                let record = SupvanT50Codec.buildSyntheticRfidRecord(widthMm: labelWidthMm, heightMm: labelHeightMm, gapMm: 3)
                if let _ = try? await sendCommandAndAwait(cmd: SupvanT50Codec.cmdSetRfidData, param1: record.count, timeoutMs: 3000, retry: false) {
                    let dataFrames = SupvanT50Codec.buildDataFrames(payload: record)
                    try await sendDataFramesNoAck(dataFrames)
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            } else if case .rfid(let w, let h, _, _) = media {
                // 若真实 RFID 纸与界面尺寸不同，按纸张真实尺寸仍可用（当前已按界面尺寸渲染，保持一致由用户选择）
                _ = w; _ = h
            }
        }
        allowNoChipRw = allowNoChipRw || noChipPaperMode

        // 4. 打印一份
        progressText = "检查标签机就绪状态…"
        let check = try await sendCommandAndAwait(cmd: SupvanT50Codec.cmdCheckDevice)
        guard SupvanT50Codec.validateResponse(check, expectedCmd: SupvanT50Codec.cmdCheckDevice) else {
            throw NSError(domain: "Printer", code: 12, userInfo: [NSLocalizedDescriptionKey: "标签机 CHECK_DEVICE 拒绝"])
        }
        _ = try await pollStatusUntil(timeoutSeconds: 6, allowNoChipRw: allowNoChipRw) { !$0.deviceBusy && !$0.printing }

        try await sendCommandAndAwait(cmd: SupvanT50Codec.cmdStartPrint, param1: 0, retry: false)
        var jobStarted = true
        do {
            _ = try await pollStatusUntil(timeoutSeconds: 6, allowNoChipRw: allowNoChipRw) { $0.printing }
            for (idx, block) in page.blocks.enumerated() {
                if Task.isCancelled { throw CancellationError() }
                progressText = "正在传输第 \(idx + 1)/\(page.blocks.count) 数据块…"
                _ = try await pollStatusUntil(timeoutSeconds: 15, allowNoChipRw: allowNoChipRw) { s in
                    if !s.printing && !s.deviceBusy { return true }
                    return !s.bufFull
                }
                let frames = SupvanT50Codec.buildDataFrames(payload: block)
                _ = try await sendCommandAndAwait(cmd: SupvanT50Codec.cmdNextZippedBulk, param1: SupvanT50Codec.dataFrameLen, param2: frames.count)
                try await sendDataFramesNoAck(frames)
                try? await Task.sleep(nanoseconds: 20_000_000)
                _ = try await sendCommandAndAwait(cmd: SupvanT50Codec.cmdBufFull, param1: block.count, param2: page.speed)
            }
            progressText = "正在走纸成型…"
            let finalS = try await pollStatusUntil(timeoutSeconds: 60, allowNoChipRw: allowNoChipRw) { !$0.printing && !$0.deviceBusy }
            if finalS.bufFull {
                throw NSError(domain: "Printer", code: 13, userInfo: [NSLocalizedDescriptionKey: "打印结束但缓冲区仍有残留数据，请检查纸张"])
            }
            jobStarted = false
        } catch {
            if jobStarted {
                _ = try? await sendCommandAndAwait(cmd: SupvanT50Codec.cmdStopPrint, timeoutMs: 1500, retry: false)
            }
            throw error
        }
    }

    private func sendDataFramesNoAck(_ frames: [Data]) async throws {
        // BLE GATT：不等单帧数据 ack（上游验证），每片 <= min(MTU-3,128)B 且 10ms 间隔
        for frame in frames {
            if Task.isCancelled { throw CancellationError() }
            _ = await transport.writeRawWait(frame)
        }
    }
}
