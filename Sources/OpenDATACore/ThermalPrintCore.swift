import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - ESC/POS 1-bit 热敏小票编码（纯字节、无需压缩，兼容 58mm/80mm 热敏机）

public enum EscPosThermalEncoder {
    public static let defaultThreshold = 196
    public static let defaultBandRows = 192

    /// 横向卡片 (width x height) 顺时针旋转 90° 为 (height x width) 后沿纸宽输出。
    public static func rotate90Clockwise(argb: [UInt32], width: Int, height: Int) -> (pixels: [UInt32], width: Int, height: Int) {
        precondition(width > 0 && height > 0 && argb.count == width * height)
        let rw = height
        let rh = width
        var out = [UInt32](repeating: 0xFFFFFFFF, count: argb.count)
        for y in 0..<height {
            let srcRow = y * width
            let dstX = height - 1 - y
            for x in 0..<width {
                out[x * rw + dstX] = argb[srcRow + x]
            }
        }
        return (out, rw, rh)
    }

    public static func packMonochromeRaster(argb: [UInt32], width: Int, height: Int, threshold: Int = defaultThreshold) -> [UInt8] {
        precondition(width > 0 && height > 0 && argb.count == width * height)
        let rowBytes = (width + 7) / 8
        var raster = [UInt8](repeating: 0, count: rowBytes * height)
        for y in 0..<height {
            let srcOffset = y * width
            let dstOffset = y * rowBytes
            for x in 0..<width {
                let px = argb[srcOffset + x]
                let a = Int((px >> 24) & 0xFF)
                let r = Int((px >> 16) & 0xFF)
                let g = Int((px >> 8) & 0xFF)
                let b = Int(px & 0xFF)
                let wr = a == 255 ? r : (r * a + 255 * (255 - a)) / 255
                let wg = a == 255 ? g : (g * a + 255 * (255 - a)) / 255
                let wb = a == 255 ? b : (b * a + 255 * (255 - a)) / 255
                let luma = (wr * 299 + wg * 587 + wb * 114) / 1000
                if luma < threshold {
                    let byteIndex = dstOffset + (x >> 3)
                    let mask: UInt8 = 0x80 >> (x & 7)
                    raster[byteIndex] |= mask
                }
            }
        }
        return raster
    }

    public static func encodeEscPosJob(raster: [UInt8], widthDots: Int, heightDots: Int,
                                       feedLines: Int = 4, autoCut: Bool = true,
                                       maxBandRows: Int = defaultBandRows) -> [Data] {
        precondition(widthDots >= 64 && widthDots <= 2048, "Unsupported widthDots")
        precondition(heightDots >= 1 && heightDots <= 16384, "Unsupported heightDots")
        let rowBytes = (widthDots + 7) / 8
        precondition(raster.count == rowBytes * heightDots, "Raster byte count mismatch")

        var chunks: [Data] = []
        chunks.append(Data([0x1B, 0x40, 0x1B, 0x61, 0x01]))
        var y = 0
        while y < heightDots {
            let rows = min(maxBandRows, heightDots - y)
            var header = Data([0x1D, 0x76, 0x30, 0x00])
            var rbLE = UInt16(rowBytes).littleEndian
            var rLE = UInt16(rows).littleEndian
            withUnsafeBytes(of: &rbLE) { header.append(contentsOf: $0) }
            withUnsafeBytes(of: &rLE) { header.append(contentsOf: $0) }
            let start = y * rowBytes
            header.append(contentsOf: raster[start..<(start + rows * rowBytes)])
            chunks.append(header)
            y += rows
        }
        var trailer = Data()
        if feedLines > 0 {
            trailer.append(contentsOf: [0x1B, 0x64, UInt8(min(16, max(0, feedLines)))])
        }
        if autoCut {
            trailer.append(contentsOf: [0x1D, 0x56, 0x42, 0x00])
        }
        trailer.append(contentsOf: [0x1B, 0x40])
        chunks.append(trailer)
        return chunks
    }
}

// MARK: - 硕方 T50 `7E 5A` 协议纯字节编解码器（逐字节对齐 OpenHOYI Supvan7E5ACodec）

public struct T50PackedRaster: Equatable, Sendable {
    public var data: [UInt8]
    public var feedColumns: Int
    public var bytesPerLine: Int
}

public struct T50PrinterStatus: Equatable, Sendable {
    public var bufFull = false
    public var labelRwError = false
    public var labelEnd = false
    public var labelModeError = false
    public var rollNotSeated = false
    public var ribbonEnd = false
    public var lowBattery = false
    public var deviceBusy = false
    public var headTempHigh = false
    public var coverOpen = false
    public var usbInserted = false
    public var printing = false
    public var labelNotInstalled = false
    public var charging = false
    public var printCount = 0
    public var batteryVolts: Double? = nil

    public init() {}

    public func blockingErrorText(allowNoChipRw: Bool) -> String? {
        if coverOpen { return "硕方标签机顶盖未合上，请合盖后重试" }
        if headTempHigh { return "硕方标签机打印头过热，请稍候片刻再打印" }
        if labelEnd || labelNotInstalled { return "硕方标签机缺纸或未装入标签纸卷" }
        if rollNotSeated { return "硕方标签纸卷未安装到位，请重新装纸" }
        if labelModeError { return "硕方标签纸类型与机器当前标签模式不匹配" }
        if labelRwError && !allowNoChipRw { return "标签纸 RFID 校验未通过（若是第三方无芯片纸卷，请开启「无芯片纸兼容模式」后重试）" }
        return nil
    }
}

public enum T50MediaInfo: Equatable, Sendable {
    case rfid(widthMm: Int, heightMm: Int, typeCode: Int, remaining: Int?)
    case noChip(widthMm: Int, heightMm: Int)
}

public enum SupvanT50Codec {
    public static let magic1: UInt8 = 0x7E
    public static let magic2: UInt8 = 0x5A
    public static let cmdOffset = 7
    public static let cmdFrameLen = 16
    public static let frameHeaderLen = 4
    public static let btStatusOffset = 14
    public static let btStatusMinLen = 20
    public static let btRespHeaderLen = 22

    public static let cmdBufFull = 0x10
    public static let cmdInquirySta = 0x11
    public static let cmdCheckDevice = 0x12
    public static let cmdStartPrint = 0x13
    public static let cmdStopPrint = 0x14
    public static let cmdRdDevName = 0x16
    public static let cmdReadRev = 0x17
    public static let cmdPaperSkip = 0x2E
    public static let cmdReturnMat = 0x30
    public static let cmdNextZippedBulk = 0x5C
    public static let cmdSetRfidData = 0x5D
    public static let cmdReadFwVer = 0xC5

    public static let printBufSize = 4096
    public static let printBufHeader = 14
    public static let maxBufData = 4074
    public static let maxCompressedBlock = 4096
    public static let dataPayloadSize = 500
    public static let dataFrameLen = 512
    public static let headWidthDots = 384
    public static let headBytesPerLine = 48

    public static func checksum16(_ bytes: [UInt8], from: Int = 0, to: Int? = nil) -> Int {
        let end = min(to ?? bytes.count, bytes.count)
        guard from >= 0, from < end else { return 0 }
        var sum = 0
        for i in from..<end { sum += Int(bytes[i]) }
        return sum & 0xFFFF
    }

    public static func buildCommandFrame(cmd: Int, param1: Int = 0, param2: Int = 0) -> Data {
        var pkt = [UInt8](repeating: 0, count: cmdFrameLen)
        pkt[0] = magic1
        pkt[1] = magic2
        pkt[2] = 0x0C
        pkt[3] = 0x00
        pkt[4] = 0x10
        pkt[5] = 0x01
        pkt[6] = 0xAA
        pkt[cmdOffset] = UInt8(cmd & 0xFF)
        pkt[10] = 0x00
        pkt[11] = 0x01
        pkt[12] = UInt8(param1 & 0xFF)
        pkt[13] = UInt8((param1 >> 8) & 0xFF)
        pkt[14] = UInt8(param2 & 0xFF)
        pkt[15] = UInt8((param2 >> 8) & 0xFF)
        let chk = checksum16(pkt, from: 10, to: cmdFrameLen)
        pkt[8] = UInt8(chk & 0xFF)
        pkt[9] = UInt8((chk >> 8) & 0xFF)
        return Data(pkt)
    }

    public static func buildPrintBuffer(imageChunk: [UInt8], bytesPerLine: Int, colsInBuf: Int,
                                        pageStart: Bool, pageEnd: Bool, printEnd: Bool,
                                        marginTopDots: Int, marginBottomDots: Int, density: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: printBufSize)
        var b0 = 0
        if pageStart { b0 |= 0x02 }
        if pageEnd { b0 |= 0x04 }
        if printEnd { b0 |= 0x08 }
        let black = min(15, max(0, density))
        let b1 = (black << 2) | (1 << 6)
        buf[2] = UInt8(b0)
        buf[3] = UInt8(b1 & 0xFF)
        buf[4] = UInt8(colsInBuf & 0xFF)
        buf[5] = UInt8((colsInBuf >> 8) & 0xFF)
        buf[6] = UInt8(bytesPerLine & 0xFF)
        buf[7] = 0
        let mt = min(900, max(1, marginTopDots))
        let mb = min(900, max(1, marginBottomDots))
        buf[8] = UInt8(mt & 0xFF)
        buf[9] = UInt8((mt >> 8) & 0xFF)
        buf[10] = UInt8(mb & 0xFF)
        buf[11] = UInt8((mb >> 8) & 0xFF)
        buf[12] = UInt8(black)
        buf[13] = 0

        let copyLen = min(imageChunk.count, printBufSize - printBufHeader)
        if copyLen > 0 {
            buf[printBufHeader..<(printBufHeader + copyLen)] = imageChunk[0..<copyLen]
        }
        let dataEnd = min(colsInBuf * bytesPerLine + printBufHeader, printBufSize)
        var chk = 0
        for j in 2..<printBufHeader { chk += Int(buf[j]) }
        var strideIdx = 255
        while strideIdx < dataEnd {
            chk += Int(buf[strideIdx])
            strideIdx += 256
        }
        buf[0] = UInt8(chk & 0xFF)
        buf[1] = UInt8((chk >> 8) & 0xFF)
        return buf
    }

    public static func splitIntoPrintBuffers(raster: T50PackedRaster, marginTopDots: Int = 8,
                                             marginBottomDots: Int = 8, density: Int = 8) -> [[UInt8]] {
        let bpl = max(1, raster.bytesPerLine)
        let maxCols = max(1, maxBufData / bpl)
        let printableCols = max(0, raster.feedColumns - marginTopDots - marginBottomDots)
        var chunks: [(Int, Int)] = []
        var startCol = 0
        while startCol < printableCols {
            let count = min(maxCols, printableCols - startCol)
            chunks.append((startCol, count))
            startCol += count
        }
        if chunks.isEmpty { chunks.append((0, 0)) }
        let lastIdx = chunks.count - 1
        return chunks.enumerated().map { idx, pair in
            let (colOffset, count) = pair
            let srcStart = (marginTopDots + colOffset) * bpl
            let srcEnd = min(srcStart + count * bpl, raster.data.count)
            let slice: [UInt8] = (srcStart >= 0 && srcStart < srcEnd) ? Array(raster.data[srcStart..<srcEnd]) : []
            return buildPrintBuffer(imageChunk: slice, bytesPerLine: bpl, colsInBuf: count,
                                    pageStart: idx == 0, pageEnd: idx == lastIdx, printEnd: idx == lastIdx,
                                    marginTopDots: marginTopDots, marginBottomDots: marginBottomDots, density: density)
        }
    }

    public static func calcSpeed(avgCompressedBytesPerBuffer: Int) -> Int {
        let steps = [(3000, 10), (2800, 15), (2500, 20), (2000, 25), (1500, 40), (1000, 45), (500, 55)]
        for (threshold, speed) in steps where avgCompressedBytesPerBuffer > threshold { return speed }
        return 60
    }

    public static func buildDataFrames(payload: [UInt8]) -> [Data] {
        precondition(!payload.isEmpty)
        let totalPackets = (payload.count + dataPayloadSize - 1) / dataPayloadSize
        precondition(totalPackets <= 255)
        var frames: [Data] = []
        for i in 0..<totalPackets {
            var frame = [UInt8](repeating: 0, count: dataFrameLen)
            frame[0] = magic1
            frame[1] = magic2
            frame[2] = 0xFC
            frame[3] = 0x01
            frame[4] = 0x10
            frame[5] = 0x02
            frame[6] = 0xAA
            frame[7] = 0xBB
            frame[10] = UInt8(i & 0xFF)
            frame[11] = UInt8(totalPackets & 0xFF)
            let srcOffset = i * dataPayloadSize
            let copyLen = min(payload.count - srcOffset, dataPayloadSize)
            for k in 0..<copyLen { frame[12 + k] = payload[srcOffset + k] }
            let chk = checksum16(frame, from: 10, to: dataFrameLen)
            frame[8] = UInt8(chk & 0xFF)
            frame[9] = UInt8((chk >> 8) & 0xFF)
            frames.append(Data(frame))
        }
        return frames
    }

    public static func buildSyntheticRfidRecord(widthMm: Int, heightMm: Int, gapMm: Int = 3,
                                                typeWireCode: Int = 1, catalogueCode: Int = 30000,
                                                remainingCount: Int = 480) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 80)
        let code = max(0, catalogueCode)
        let digits = Array(String(code)).map { Int(String($0)) ?? 0 }
        for idx in 0..<7 {
            let hi = (idx * 2 < digits.count) ? digits[idx * 2] : 0
            let lo = (idx * 2 + 1 < digits.count) ? digits[idx * 2 + 1] : 0
            buf[idx] = UInt8((hi << 4) | lo)
        }
        let f = 16
        putU16(buf, f + 8, catalogueCode)
        buf[f + 10] = UInt8(typeWireCode & 0xFF)
        buf[f + 11] = UInt8(min(widthMm, 50))
        buf[f + 12] = UInt8(min(heightMm, 120))
        buf[f + 13] = 1
        buf[f + 14] = UInt8(gapMm & 0xFF)
        buf[f + 15] = 0
        putU32(buf, f + 16, remainingCount)
        putU16(buf, f + 20, typeWireCode == 12 ? 1800 : 1700)
        putU16(buf, f + 22, typeWireCode == 12 ? 1300 : 1200)
        buf[f + 53] = 2
        return buf
    }

    public static func validateResponse(_ frame: Data, expectedCmd: Int) -> Bool {
        frame.count > cmdOffset && frame[0] == magic1 && frame[1] == magic2 && Int(frame[cmdOffset]) == (expectedCmd & 0xFF)
    }

    public static func parseStatusFrame(_ frame: Data) -> T50PrinterStatus? {
        guard validateResponse(frame, expectedCmd: cmdInquirySta), frame.count >= btStatusMinLen else { return nil }
        let b0 = frame[btStatusOffset]
        let b1 = frame[btStatusOffset + 1]
        let b2 = frame[btStatusOffset + 2]
        let b3 = frame[btStatusOffset + 3]
        var s = T50PrinterStatus()
        s.bufFull = (b0 & 0x01) != 0
        s.labelRwError = (b0 & 0x02) != 0
        s.labelEnd = (b0 & 0x04) != 0
        s.labelModeError = (b0 & 0x08) != 0
        s.rollNotSeated = (b0 & 0x10) != 0
        s.ribbonEnd = (b0 & 0x20) != 0
        s.lowBattery = (b0 & 0x40) != 0
        s.deviceBusy = (b1 & 0x04) != 0
        s.headTempHigh = (b1 & 0x08) != 0
        s.coverOpen = (b2 & 0x08) != 0
        s.usbInserted = (b2 & 0x10) != 0
        s.printing = (b2 & 0x40) != 0
        s.labelNotInstalled = (b3 & 0x01) != 0
        s.charging = (b3 & 0x80) != 0
        s.printCount = getU16(Array(frame), btStatusOffset + 4)
        if frame.count >= 26 {
            let mv = getU16(Array(frame), 24)
            if mv > 0 { s.batteryVolts = Double(mv) / 1000.0 }
        }
        return s
    }

    public static func parseDeviceNameFrame(_ frame: Data) -> String? {
        guard validateResponse(frame, expectedCmd: cmdRdDevName), frame.count >= btRespHeaderLen + 1 else { return nil }
        let bytes = Array(frame)
        let payloadLen = getU16(bytes, 2)
        let dataLen = min(max(payloadLen - 18, 0), bytes.count - btRespHeaderLen)
        guard dataLen > 0 else { return nil }
        var chars: [Character] = []
        for i in 0..<dataLen {
            let c = bytes[btRespHeaderLen + i]
            if c == 0 { break }
            if c >= 0x20 && c <= 0x7E { chars.append(Character(UnicodeScalar(c))) }
        }
        let str = String(chars).trimmingCharacters(in: .whitespaces)
        return str.isEmpty ? nil : str
    }

    public static func parseMaterial(_ frame: Data, fallbackWidthMm: Int = 40, fallbackHeightMm: Int = 60) -> T50MediaInfo? {
        guard validateResponse(frame, expectedCmd: cmdReturnMat), frame.count >= btRespHeaderLen + 21 else { return nil }
        let b = Array(frame)
        let p = btRespHeaderLen
        var hasNonZeroUUID = false
        for i in 0..<7 where b[p + i] != 0 { hasNonZeroUUID = true }
        let widthMm = Int(b[p + 18])
        let heightMm = Int(b[p + 19])
        let rawGap = Int(b[p + 20])
        let gapMm = rawGap > 8 ? 3 : rawGap
        let hasRealChip = hasNonZeroUUID && (20...50).contains(widthMm) && (15...150).contains(heightMm)
        if !hasRealChip {
            return .noChip(widthMm: fallbackWidthMm, heightMm: fallbackHeightMm)
        }
        let paperType = Int(b[p + 17])
        _ = gapMm
        let remaining: Int? = frame.count >= p + 25 ? Int(getU32(b, p + 21)) : nil
        return .rfid(widthMm: widthMm, heightMm: heightMm, typeCode: paperType, remaining: remaining)
    }

    /// 列优先 LSB-first 打包（LSB 对 printhead dot 0..7），支持跨打印头镜像与居中裁剪/补白。
    public static func packColumnMajor(argb: [UInt32], width: Int, height: Int,
                                       headWidthDots: Int = headWidthDots, mirrorAcrossHead: Bool = true,
                                       threshold: Int = 196) -> T50PackedRaster {
        let bpl = max(1, headWidthDots / 8)
        let usableDots = bpl * 8
        let offset = Int(floor(Double(usableDots - width) / 2.0))
        var out = [UInt8](repeating: 0, count: height * bpl)
        for y in 0..<height {
            let rowBase = y * width
            let colBase = y * bpl
            for x in 0..<width {
                let px = argb[rowBase + x]
                let a = Int((px >> 24) & 0xFF)
                let r = Int((px >> 16) & 0xFF)
                let g = Int((px >> 8) & 0xFF)
                let b = Int(px & 0xFF)
                let wr = a == 255 ? r : (r * a + 255 * (255 - a)) / 255
                let wg = a == 255 ? g : (g * a + 255 * (255 - a)) / 255
                let wb = a == 255 ? b : (b * a + 255 * (255 - a)) / 255
                let luma = (wr * 299 + wg * 587 + wb * 114) / 1000
                if luma >= threshold { continue }
                let orientedX = mirrorAcrossHead ? (width - 1 - x) : x
                let headDot = orientedX + offset
                if headDot >= 0 && headDot < usableDots {
                    let byteIndex = colBase + (headDot >> 3)
                    out[byteIndex] |= UInt8(1 << (headDot & 7))
                }
            }
        }
        return T50PackedRaster(data: out, feedColumns: height, bytesPerLine: bpl)
    }

    private static func getU16(_ b: [UInt8], _ offset: Int) -> Int {
        Int(b[offset]) | (Int(b[offset + 1]) << 8)
    }
    private static func getU32(_ b: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(b[offset]) | (UInt32(b[offset + 1]) << 8) | (UInt32(b[offset + 2]) << 16) | (UInt32(b[offset + 3]) << 24)
    }
    private static func putU16(_ b: inout [UInt8], _ offset: Int, _ value: Int) {
        b[offset] = UInt8(value & 0xFF)
        b[offset + 1] = UInt8((value >> 8) & 0xFF)
    }
    private static func putU32(_ b: inout [UInt8], _ offset: Int, _ value: Int) {
        b[offset] = UInt8(value & 0xFF)
        b[offset + 1] = UInt8((value >> 8) & 0xFF)
        b[offset + 2] = UInt8((value >> 16) & 0xFF)
        b[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    /// 分包重组器：处理 BLE Notify 任意分片、跨包 0x7E 边界与噪声重同步。
    public struct FrameAccumulator: Sendable {
        private var pending: [UInt8] = []
        public init() {}

        public mutating func clear() { pending.removeAll() }

        public mutating func push(_ chunk: [UInt8]) -> [Data] {
            if chunk.isEmpty { return [] }
            var buf = pending
            buf.append(contentsOf: chunk)
            var out: [Data] = []
            var i = 0
            while i < buf.count {
                while i + 1 < buf.count && !(buf[i] == SupvanT50Codec.magic1 && buf[i + 1] == SupvanT50Codec.magic2) { i += 1 }
                if i + 1 >= buf.count {
                    if i < buf.count && buf[i] == SupvanT50Codec.magic1 { break }
                    i = buf.count
                    break
                }
                if i + SupvanT50Codec.frameHeaderLen > buf.count { break }
                let totalLen = SupvanT50Codec.frameHeaderLen + getU16(buf, i + 2)
                if totalLen < 8 || totalLen > 2048 { i += 1; continue }
                if i + totalLen > buf.count { break }
                out.append(Data(buf[i..<(i + totalLen)]))
                i += totalLen
            }
            pending = i < buf.count ? Array(buf[i..<buf.count]) : []
            return out
        }
    }
}

// MARK: - 硕方 LZMA1 "alone" 压缩（liblzma LZMA_FILTER_LZMA1EXT：8KiB 字典、无 EOPM、压缩后立即自检解码验证）

public enum SupvanLZMA1 {
    public static let dictSizeBytes: UInt32 = 8192
    public static let aloneHeaderLen = 13

    private struct CAPI {
        typealias PresetFn = @convention(c) (UnsafeMutableRawPointer, UInt32) -> UInt8
        typealias EncodeFn = @convention(c) (UnsafeRawPointer, UnsafeRawPointer?, UnsafeRawPointer?, Int, UnsafeMutableRawPointer?, UnsafeMutablePointer<Int>, Int) -> UInt32
        typealias DecodeFn = @convention(c) (UnsafeRawPointer, UnsafeRawPointer?, UnsafeRawPointer?, UnsafeMutablePointer<Int>, Int, UnsafeMutableRawPointer?, UnsafeMutablePointer<Int>, Int) -> UInt32

        let handle: UnsafeMutableRawPointer?
        let preset: PresetFn?
        let encode: EncodeFn?
        let decode: DecodeFn?

        static func load() -> CAPI {
            #if canImport(Darwin)
            let candidates = ["/usr/lib/liblzma.5.dylib", "liblzma.5.dylib", "/usr/lib/liblzma.dylib"]
            #else
            let candidates = ["liblzma.so.5", "liblzma.so"]
            #endif
            var h: UnsafeMutableRawPointer? = nil
            for path in candidates {
                h = dlopen(path, RTLD_NOW)
                if h != nil { break }
            }
            guard let handle = h else { return CAPI(handle: nil, preset: nil, encode: nil, decode: nil) }
            let p: PresetFn? = dlsym(handle, "lzma_lzma_preset").map { unsafeBitCast($0, to: PresetFn.self) }
            let e: EncodeFn? = dlsym(handle, "lzma_raw_buffer_encode").map { unsafeBitCast($0, to: EncodeFn.self) }
            let d: DecodeFn? = dlsym(handle, "lzma_raw_buffer_decode").map { unsafeBitCast($0, to: DecodeFn.self) }
            return CAPI(handle: handle, preset: p, encode: e, decode: d)
        }
    }

    private static let api = CAPI.load()

    /// LZMA_FILTER_LZMA1EXT = 0x4000000000000002
    private static let filterLZMA1Ext: UInt64 = 0x4000000000000002

    public static var isRuntimeAvailable: Bool { api.preset != nil && api.encode != nil && api.decode != nil }

    /// 在 128 字节 8 对齐缓冲区中写入 liblzma 的 lzma_options_lzma（LP64 布局，精确偏移）。
    private static func makeOptionsBuffer(extFlags: UInt32, uncompressedSize: Int) -> UnsafeMutableRawPointer? {
        guard let preset = api.preset else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: 128, alignment: 8)
        memset(raw, 0, 128)
        _ = preset(raw, 6) // 初始化合法 preset 与保留字段

        func writeU32(_ offset: Int, _ v: UInt32) {
            raw.advanced(by: offset).storeBytes(of: v, as: UInt32.self)
        }
        writeU32(0, dictSizeBytes)          // dict_size = 8192
        // offset 8..16 preset_dict 已由 preset 置 nil，offset 16 preset_dict_size = 0，再显式确保：
        raw.advanced(by: 8).storeBytes(of: UInt64(0), as: UInt64.self)
        writeU32(16, 0)                    // preset_dict_size = 0
        writeU32(20, 3)                    // lc = 3
        writeU32(24, 0)                    // lp = 0
        writeU32(28, 2)                    // pb = 2
        writeU32(32, 2)                    // mode = LZMA_MODE_NORMAL (2)
        writeU32(36, 128)                  // nice_len = 128
        writeU32(40, 0x14)                 // mf = LZMA_MF_BT4 (0x14)
        writeU32(44, 0)                    // depth = 0（自动）
        writeU32(48, extFlags)             // ext_flags：编码 0（无 EOPM）；解码 0（严格校验无 EOPM）
        writeU32(52, UInt32(uncompressedSize & 0xFFFFFFFF)) // ext_size_low（解码器校验精确长度）
        writeU32(56, UInt32((uncompressedSize >> 32) & 0xFFFFFFFF)) // ext_size_high
        return raw
    }

    private static func makeFilterArray(optionsPtr: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer {
        let raw = UnsafeMutableRawPointer.allocate(byteCount: 32, alignment: 8)
        memset(raw, 0, 32)
        raw.storeBytes(of: filterLZMA1Ext, as: UInt64.self)
        raw.advanced(by: 8).storeBytes(of: UInt(bitPattern: optionsPtr), as: UInt.self)
        raw.advanced(by: 16).storeBytes(of: UInt64.max, as: UInt64.self) // LZMA_VLI_UNKNOWN terminator
        raw.advanced(by: 24).storeBytes(of: UInt64(0), as: UInt64.self)
        return raw
    }

    /// 编码为无 EOPM 的纯 LZMA1 负载流（不带 13 字节头），并立即用严格解码器解压比对字节一致。
    public static func encodeVerifiedRawPayload(_ input: [UInt8]) -> [UInt8]? {
        guard isRuntimeAvailable, let encode = api.encode, let decode = api.decode else { return nil }
        if input.isEmpty { return nil }
        guard let encOpts = makeOptionsBuffer(extFlags: 0, uncompressedSize: input.count) else { return nil }
        defer { encOpts.deallocate() }
        guard let encFilters = Optional(makeFilterArray(optionsPtr: encOpts)) else { return nil }
        defer { encFilters.deallocate() }

        let outCap = max(65536, input.count * 2 + 1024)
        let outBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: outCap)
        defer { outBuf.deallocate() }
        var outPos = 0

        let ret: UInt32 = input.withUnsafeBytes { inRaw in
            encode(encFilters, nil, inRaw.baseAddress, input.count, outBuf, &outPos, outCap)
        }
        guard ret == 0, outPos > 0 else { return nil }

        // 自检解码验证：确保这串字节能被同参数解码器严格还原且无 EOPM 残留
        guard let decOpts = makeOptionsBuffer(extFlags: 0, uncompressedSize: input.count) else { return nil }
        defer { decOpts.deallocate() }
        let decFilters = makeFilterArray(optionsPtr: decOpts)
        defer { decFilters.deallocate() }
        let decOutCap = input.count + 256
        let decOut = UnsafeMutablePointer<UInt8>.allocate(capacity: decOutCap)
        defer { decOut.deallocate() }
        var inPos = 0
        var decOutPos = 0
        let rawPtr = UnsafeRawPointer(outBuf)
        let actualDecRet: UInt32 = decode(decFilters, nil, rawPtr, &inPos, outPos, decOut, &decOutPos, decOutCap)
        guard (actualDecRet == 0 || actualDecRet == 1), decOutPos == input.count else { return nil }
        let decoded = Array(UnsafeBufferPointer(start: decOut, count: decOutPos))
        guard decoded == input else { return nil }

        return Array(UnsafeBufferPointer(start: outBuf, count: outPos))
    }

    /// 生成完整 13 字节 `.lzma` alone 流（0x5D + dict 8192 LE + exact uncompressed size LE64）。
    public static func compressAlone(_ input: [UInt8]) -> [UInt8]? {
        guard let rawPayload = encodeVerifiedRawPayload(input) else { return nil }
        var out: [UInt8] = [0x5D]
        var dictLE = dictSizeBytes.littleEndian
        var sizeLE = UInt64(input.count).littleEndian
        withUnsafeBytes(of: &dictLE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &sizeLE) { out.append(contentsOf: $0) }
        out.append(contentsOf: rawPayload)
        return out
    }

    public struct CompressedPage: Sendable {
        public var blocks: [[UInt8]]
        public var speed: Int
    }

    /// 分组压缩（每组最多 4 个 4096B 打印缓冲拼一起压缩到 ≤4096B，对齐上游 compressBuffersGrouped 与速度表）。
    public static func compressPage(buffers: [[UInt8]], maxGroupBuffers: Int = 4) -> CompressedPage? {
        guard !buffers.isEmpty else { return nil }
        var blocks: [[UInt8]] = []
        var pageSpeed = 60
        var index = 0
        while index < buffers.count {
            var take = min(max(1, maxGroupBuffers), buffers.count - index)
            var compressed: [UInt8]? = nil
            while take >= 1 {
                var combined: [UInt8] = []
                combined.reserveCapacity(take * SupvanT50Codec.printBufSize)
                for k in 0..<take { combined.append(contentsOf: buffers[index + k]) }
                if let c = compressAlone(combined), c.count <= SupvanT50Codec.maxCompressedBlock {
                    compressed = c
                    break
                }
                take -= 1
            }
            guard let c = compressed else { return nil }
            let blockSpeed = SupvanT50Codec.calcSpeed(avgCompressedBytesPerBuffer: c.count / max(1, take))
            if blockSpeed < pageSpeed { pageSpeed = blockSpeed }
            blocks.append(c)
            index += take
        }
        return CompressedPage(blocks: blocks, speed: pageSpeed)
    }
}
