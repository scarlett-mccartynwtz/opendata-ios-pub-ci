import Foundation

public enum CurveQRShareError: LocalizedError {
    case truncated
    case badCRC
    case invalidFormat(String)
    case unsupportedVersion(Int)
    case invalidUTF8

    public var errorDescription: String? {
        switch self {
        case .truncated: return "二维码数据不完整或被截断"
        case .badCRC: return "二维码数据校验失败（CRC 不匹配）"
        case .invalidFormat(let m): return "曲线分享格式无效：\(m)"
        case .unsupportedVersion(let v): return "该二维码使用了更新的分享协议 v\(v)，请升级 App 后重试"
        case .invalidUTF8: return "曲线名称字符编码无效"
        }
    }
}

/// 曲线二维码 / 短链接紧凑编解码器（纯 Foundation，无 UIKit 依赖）。
/// - 自有协议：byte[0] = 0x4F ('O' for OpenDATA)，保留意式压力/流量、压力斜坡、段液重、
///   手冲 SEQ（水量/水温/模式）以及手滑无损轨迹（≤48 点含压力/流量/累计水量/液重）。
/// - 外层链接：opendata://curve#<base64url>（二维码点阵稀疏、易扫）。
/// - 兼容导入：OpenHOYI 官方分享链接 / 深链 / 裸 base64url 分享码（v1 单曲线、v2 手冲编排与多段组、v3 液重优先曲线），
///   以及聊天消息内嵌链接；所有解码结果统一回灌 CurveImportParser.previewJSON 走同一套安全校验。
public enum CurveQRShareCodec {
    public static let ownMagic: UInt8 = 0x4F
    public static let ownLinkPrefix = "opendata://curve#"
    public static let maxPayloadChars = 2400

    // MARK: - CRC-16/CCITT-FALSE & Base64URL（与 OpenHOY 字节级一致）

    public static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt32 = 0xFFFF
        for b in bytes {
            crc ^= UInt32(b) << 8
            for _ in 0..<8 {
                if (crc & 0x8000) != 0 {
                    crc = ((crc << 1) ^ 0x1021) & 0xFFFF
                } else {
                    crc = (crc << 1) & 0xFFFF
                }
            }
        }
        return UInt16(crc & 0xFFFF)
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func base64URLDecode(_ s: String) -> Data? {
        var base = s.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base.count % 4
        if rem == 1 { return nil }
        if rem > 0 { base += String(repeating: "=", count: 4 - rem) }
        return Data(base64Encoded: base)
    }

    private static func stripInvisible(_ raw: String) -> String {
        let bad: Set<UInt32> = [0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2060, 0xFEFF, 0x00AD]
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars where !bad.contains(scalar.value) {
            out.append(Character(scalar))
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, v.isFinite ? v : lo))
    }

    private static func utf8Prefix(_ s: String, maxBytes: Int) -> Data {
        let raw = Data(s.utf8)
        if raw.count <= maxBytes { return raw }
        var slice = raw.prefix(maxBytes)
        while !slice.isEmpty, String(data: Data(slice), encoding: .utf8) == nil {
            slice = slice.dropLast()
        }
        return Data(slice)
    }

    // MARK: - 字节读写器

    private struct Writer {
        var buf: [UInt8] = []
        mutating func u8(_ v: Int) { buf.append(UInt8(min(255, max(0, v)))) }
        mutating func u16(_ v: Int) {
            let u = max(0, min(65535, v))
            buf.append(UInt8((u >> 8) & 0xFF))
            buf.append(UInt8(u & 0xFF))
        }
        mutating func i16(_ v: Int) { u16(v & 0xFFFF) }
        mutating func bytes(_ d: Data) { buf.append(contentsOf: d) }
    }

    private struct Reader {
        let bytes: [UInt8]
        var pos: Int = 0
        var limit: Int = 0
        init(_ bytes: [UInt8]) {
            self.bytes = bytes
            self.limit = bytes.count
        }
        mutating func need(_ n: Int) throws {
            guard n >= 0, pos >= 0, pos + n <= limit else { throw CurveQRShareError.truncated }
        }
        mutating func u8() throws -> Int {
            try need(1)
            let v = Int(bytes[pos]); pos += 1; return v
        }
        mutating func u16() throws -> Int {
            try need(2)
            let v = (Int(bytes[pos]) << 8) | Int(bytes[pos + 1]); pos += 2; return v
        }
        mutating func i16() throws -> Int {
            let v = try u16()
            return v >= 0x8000 ? v - 0x10000 : v
        }
        mutating func skip(_ n: Int) throws { try need(n); pos += n }
        mutating func utf8(byteLen: Int) throws -> String {
            try need(byteLen)
            guard byteLen > 0 else { return "" }
            let slice = Data(bytes[pos..<(pos + byteLen)])
            pos += byteLen
            guard let s = String(data: slice, encoding: .utf8) else { throw CurveQRShareError.invalidUTF8 }
            return s
        }
    }

    // MARK: - 自有协议编码（公开主入口）

    public static func encodeShareURL(profile: BrewProfile) -> String {
        guard let frame = try? encodeOwnFrame(profile: profile), !frame.isEmpty else { return "" }
        return ownLinkPrefix + base64URLEncode(frame)
    }

    public static func encodeSharePayload(profile: BrewProfile) -> String {
        guard let frame = try? encodeOwnFrame(profile: profile), !frame.isEmpty else { return "" }
        return base64URLEncode(frame)
    }

    public static func summaryLine(for profile: BrewProfile) -> String {
        let isWeight = profile.finishKind == .weight
        let unit = isWeight ? "g" : "mL"
        let finishText = isWeight ? String(format: "%.1f", profile.finishValue).replacingOccurrences(of: ".0", with: "") : "\(Int(profile.finishValue.rounded()))"
        if profile.usesRecordingCurve {
            return "\(profile.brewTempC)°C · 手滑轨迹 · 目标 \(finishText)\(unit)"
        }
        let mode = profile.isPourOverSeq == true ? "手冲" : "意式"
        return "\(profile.brewTempC)°C · \(mode) · 目标 \(finishText)\(unit) · \(profile.stages.count) 段"
    }

    public static func shareMessage(profile: BrewProfile) -> String {
        let link = encodeShareURL(profile: profile)
        return "【曲线分享】\(profile.name)\n\(summaryLine(for: profile))\n温豆季联合版 / OpenDATA 扫码或复制链接即可导入：\n\(link)"
    }

    private static func encodeOwnFrame(profile: BrewProfile) throws -> Data {
        var w = Writer()
        let isSeq = profile.isPourOverSeq == true
        let useRecording = profile.usesRecordingCurve && !isSeq
        w.u8(Int(ownMagic))

        var flags = 0
        if profile.finishKind == .volume { flags |= 0x01 }
        if isSeq { flags |= 0x02 }
        if profile.pourOverMode == "machine" { flags |= 0x04 }
        let totalW = profile.totalWaterMl ?? 0
        let hasTotalWater = totalW >= 20 && totalW <= 300
        if hasTotalWater { flags |= 0x08 }
        if useRecording { flags |= 0x10 }
        w.u8(flags)

        w.u8(Int(clamp(Double(profile.brewTempC), 75, 105).rounded()))
        let finishMax = profile.finishKind == .weight ? 200.0 : 250.0
        let finishMin = profile.finishKind == .weight ? 5.0 : 20.0
        w.u16(Int((clamp(profile.finishValue, finishMin, finishMax) * 10.0).rounded()))
        w.u16(hasTotalWater ? Int((clamp(totalW, 20, 300) * 10.0).rounded()) : 0)

        let roastD = utf8Prefix(profile.roastTag, maxBytes: 24)
        w.u8(roastD.count); w.bytes(roastD)
        let nameD = utf8Prefix(profile.name.isEmpty ? "曲线" : profile.name, maxBytes: 60)
        w.u8(nameD.count); w.bytes(nameD)
        let notesFlat = profile.notes.replacingOccurrences(of: "\n", with: " ")
        let notesD = profile.notes.count <= 20 ? utf8Prefix(notesFlat, maxBytes: 40) : Data()
        w.u8(notesD.count); w.bytes(notesD)

        if useRecording, let rec = profile.recording {
            let pts = downsamplePoints(rec.points, target: 48)
            w.u8(0)
            w.u8(rec.mode == .flow ? 1 : 0)
            w.u8(pts.count)
            for p in pts {
                w.u16(p.tMs)
                w.u8(Int((clamp(p.pressure, 0, 12) * 10.0).rounded()))
                w.u8(Int((clamp(p.flow, 0, 10) * 10.0).rounded()))
                w.u8(Int(clamp(p.volumeMl, 0, 250).rounded()))
                w.u8(Int(clamp(p.weightG, 0, 250).rounded()))
            }
        } else {
            let stages = Array(profile.stages.prefix(12))
            w.u8(stages.count)
            for s in stages {
                var sf = 0
                if s.priority == .flow { sf |= 0x01 }
                let sw: Double? = (s.stageWeightG ?? 0) >= 1.0 ? min(200.0, s.stageWeightG!) : nil
                if sw != nil { sf |= 0x02 }
                let hasRamp = (s.pressureRampEnabled == true) && s.priority == .pressure
                if hasRamp { sf |= 0x04 }
                let stTemp = s.tempC.map { clamp($0, 75, 105).rounded() }
                if stTemp != nil { sf |= 0x08 }
                let tw: Double? = (s.targetWaterMl ?? 0) >= 5 ? min(300.0, s.targetWaterMl!) : nil
                if tw != nil { sf |= 0x10 }
                w.u8(sf)
                w.u8(Int(clamp(Double(s.duration), 0, 120)))
                w.u8(Int(clamp(Double(s.waitAfter), 0, 120)))
                w.u8(Int((clamp(s.pressure, 0, 12) * 10.0).rounded()))
                w.u8(Int((clamp(s.flow, 0, 10) * 10.0).rounded()))
                if let v = sw { w.u16(Int((v * 10.0).rounded())) }
                if hasRamp { w.u8(Int((clamp(s.pressureRampStartBar ?? 1, 0, 12) * 10.0).rounded())) }
                if let t = stTemp { w.u8(Int(t)) }
                if let t = tw { w.u16(Int((t * 10.0).rounded())) }
                let lbl = utf8Prefix(s.label, maxBytes: 24)
                w.u8(lbl.count); w.bytes(lbl)
            }
        }

        var out = Data(w.buf)
        let crc = crc16(w.buf)
        out.append(UInt8((Int(crc) >> 8) & 0xFF))
        out.append(UInt8(Int(crc) & 0xFF))
        return out
    }

    private static func downsamplePoints(_ pts: [FreeCurvePoint], target: Int) -> [FreeCurvePoint] {
        guard !pts.isEmpty else { return [] }
        let clean = pts.map {
            FreeCurvePoint(
                tMs: Int(clamp(Double($0.tMs), 0, 63000)),
                pressure: clamp($0.pressure, 0, 12),
                flow: clamp($0.flow, 0, 10),
                volumeMl: clamp($0.volumeMl, 0, 250),
                weightG: clamp($0.weightG, 0, 250)
            )
        }.sorted { $0.tMs < $1.tMs }
        if clean.count <= target {
            var res: [FreeCurvePoint] = []
            var last = -1
            for var p in clean {
                if p.tMs <= last { p.tMs = last + 1 }
                guard p.tMs <= 63000 else { break }
                res.append(p); last = p.tMs
            }
            return res
        }
        var out: [FreeCurvePoint] = []
        var last = -1
        for i in 0..<target {
            let idx = i * (clean.count - 1) / max(1, target - 1)
            var p = clean[idx]
            if p.tMs <= last { p.tMs = last + 1 }
            guard p.tMs <= 63000 else { break }
            out.append(p); last = p.tMs
        }
        return out
    }

    // MARK: - 文本识别与预览主入口（CurveImportParser 直接调用）

    public static func previewIfSharedInput(_ rawText: String) -> CurveImportPreview? {
        let text = stripInvisible(rawText)
        guard !text.isEmpty, text.count <= 20000 else { return nil }

        // 1) OpenDATA 专属链接（支持整段消息内嵌）
        if let ownLink = firstLinkMatch(in: text, pattern: #"opendata://curve#?[A-Za-z0-9_-]+"#) {
            guard let payload = extractLinkPayload(fromExact: ownLink) else {
                return fail("OpenDATA 曲线链接缺少有效的分享码")
            }
            return decodeOwnPayloadToPreview(payload, sourceNote: "通过曲线分享二维码 / 链接导入")
        }

        // 2) OpenHOYI 官方分享链接 / 深链
        if let ohLink = firstLinkMatch(in: text, pattern: #"(?:https?://boolean93\.github\.io/openhoyi/curve(?:/index\.html|/)?(?:\?[^#\s（）()\[\]【】「」《》〈〉、，。；：！？&]*&)*#(?:[cd]=)?[A-Za-z0-9_-]+|https?://boolean93\.github\.io/openhoyi/curve(?:/index\.html|/)?\?(?:[^#\s（）()\[\]【】「」《》〈〉、，。；：！？&]+&)*(?:[cd])=[A-Za-z0-9_-]+|openhoyi://curve(?:/|\?[^#\s（）()\[\]【】「」《》〈〉、，。；：！？]*)?#?(?:[cd]=)?[A-Za-z0-9_-]+)"#) {
            guard let payload = extractLinkPayload(fromExact: ohLink) else {
                return fail("OpenHOYI 曲线链接缺少有效的分享码")
            }
            return decodeOpenHOYIPayloadToPreview(payload, sourceNote: "来自 OpenHOYI 分享二维码 / 链接")
        }

        // 3) 含 JSON 结构的文本直接走原 JSON 解析器
        if text.contains("{") || text.contains("[") { return nil }

        // 4) 裸 Base64URL 分享码（自己复制的二维码纯内容，支持 c= / d= 前缀）
        var candidate = text.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        let lower = candidate.lowercased()
        if lower.hasPrefix("c=") || lower.hasPrefix("d=") { candidate = String(candidate.dropFirst(2)) }
        if candidate.hasPrefix("#") { candidate = String(candidate.dropFirst()) }
        guard isValidBase64URL(candidate), candidate.count >= 16, candidate.count <= maxPayloadChars,
              let raw = base64URLDecode(candidate), raw.count >= 6 else {
            return nil
        }
        let bytes = Array(raw)
        let crcOK = Int(crc16(Array(bytes.dropLast(2)))) == (Int(bytes[bytes.count - 2]) << 8 | Int(bytes[bytes.count - 1]))
        guard crcOK else { return nil }
        switch bytes[0] {
        case ownMagic:
            return decodeOwnPayloadToPreview(candidate, sourceNote: "通过曲线分享码导入")
        case 1, 2, 3:
            return decodeOpenHOYIPayloadToPreview(candidate, sourceNote: "通过 OpenHOYI 分享码导入")
        default:
            return nil
        }
    }

    private static func isValidBase64URL(_ s: String) -> Bool {
        !s.isEmpty && s.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
    }

    private static func firstLinkMatch(in text: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var s = ns.substring(with: m.range)
        let trailing = CharacterSet(charactersIn: ".,;:!?)]}>\"'。，；：！？）】」》、")
        while let last = s.unicodeScalars.last, trailing.contains(last) {
            s.removeLast()
        }
        return s
    }

    private static func extractLinkPayload(fromExact urlString: String) -> String? {
        guard let comps = URLComponents(string: urlString) else { return nil }
        if let frag = comps.fragment, !frag.isEmpty {
            var f = frag
            let lf = f.lowercased()
            if lf.hasPrefix("d=") || lf.hasPrefix("c=") { f = String(f.dropFirst(2)) }
            let clean = f.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
            if isValidBase64URL(clean), clean.count <= maxPayloadChars { return clean }
        }
        for item in comps.queryItems ?? [] {
            if item.name.lowercased() == "d" || item.name.lowercased() == "c", let v = item.value {
                let clean = v.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
                if isValidBase64URL(clean), !clean.isEmpty, clean.count <= maxPayloadChars { return clean }
            }
        }
        return nil
    }

    private static func fail(_ msg: String) -> CurveImportPreview {
        CurveImportPreview(candidates: [], rejected: [], parseError: msg)
    }

    private static func previewFromJSONObjects(_ dicts: [[String: Any]], parseNote: String, extraWarnings: [String] = []) -> CurveImportPreview {
        do {
            let data = try JSONSerialization.data(withJSONObject: dicts, options: [])
            guard let str = String(data: data, encoding: .utf8) else { return fail("编码转换失败") }
            return CurveImportParser.previewJSON(from: str)
        } catch {
            return fail("曲线转换异常：\(error.localizedDescription)")
        }
    }

    // MARK: - 自有协议解码

    private static func decodeOwnPayloadToPreview(_ payload: String, sourceNote: String) -> CurveImportPreview {
        guard let raw = base64URLDecode(payload) else { return fail("分享码 Base64 解码失败") }
        let allBytes = Array(raw)
        do {
            let obj = try decodeOwnJSON(fromFrame: allBytes, sourceNote: sourceNote)
            return previewFromJSONObjects([obj], parseNote: sourceNote)
        } catch let e as CurveQRShareError {
            return fail(e.localizedDescription)
        } catch {
            return fail("曲线解析失败：\(error.localizedDescription)")
        }
    }

    private static func decodeOwnJSON(fromFrame allBytes: [UInt8], sourceNote: String) throws -> [String: Any] {
        guard allBytes.count >= 8 else { throw CurveQRShareError.truncated }
        let body = Array(allBytes.dropLast(2))
        let expectedCRC = Int(allBytes[allBytes.count - 2]) << 8 | Int(allBytes[allBytes.count - 1])
        guard Int(crc16(body)) == expectedCRC else { throw CurveQRShareError.badCRC }
        guard body.first == ownMagic else { throw CurveQRShareError.invalidFormat("非 OpenDATA 曲线标识") }

        var rd = Reader(body)
        _ = try rd.u8() // magic
        let flags = try rd.u8()
        let finishIsVolume = (flags & 0x01) != 0
        let isSeq = (flags & 0x02) != 0
        let pourModeMachine = (flags & 0x04) != 0
        let hasTotalWater = (flags & 0x08) != 0
        let hasRecording = (flags & 0x10) != 0

        let tempC = try rd.u8()
        let finishRaw16 = try rd.u16()
        let finishValue = Double(finishRaw16) / 10.0
        let totalWater16 = try rd.u16()
        let totalWater = Double(totalWater16) / 10.0
        let roastLen = try rd.u8()
        let roastTag = try rd.utf8(byteLen: roastLen)
        let nameLen = try rd.u8()
        let name = try rd.utf8(byteLen: nameLen)
        let notesLen = try rd.u8()
        let notes = try rd.utf8(byteLen: notesLen)

        let stageCount = try rd.u8()
        var stageDicts: [[String: Any]] = []
        for _ in 0..<stageCount {
            let sf = try rd.u8()
            let duration = try rd.u8()
            let waitAfter = try rd.u8()
            let _rdTmp0 = try rd.u8()
            let pressure = Double(_rdTmp0) / 10.0
            let _rdTmp1 = try rd.u8()
            let flow = Double(_rdTmp1) / 10.0
            var dict: [String: Any] = [
                "duration": duration,
                "waitAfter": waitAfter,
                "pressure": pressure,
                "flow": flow,
                "priority": (sf & 0x01) != 0 ? "flow" : "pressure"
            ]
            if (sf & 0x02) != 0 {
            let _rdTmp2 = try rd.u16()
                dict["stageWeightG"] = Double(_rdTmp2) / 10.0
            }
            if (sf & 0x04) != 0 {
                dict["pressureRampEnabled"] = true
            let _rdTmp3 = try rd.u8()
                dict["pressureRampStartBar"] = Double(_rdTmp3) / 10.0
            }
            if (sf & 0x08) != 0 {
                dict["tempC"] = try rd.u8()
            }
            if (sf & 0x10) != 0 {
            let _rdTmp4 = try rd.u16()
                dict["targetWaterMl"] = Double(_rdTmp4) / 10.0
            }
            let lblLen = try rd.u8()
            dict["label"] = try rd.utf8(byteLen: lblLen)
            stageDicts.append(dict)
        }

        var root: [String: Any] = [
            "name": name.isEmpty ? "分享曲线" : name,
            "notes": notes.isEmpty ? sourceNote : notes,
            "roastTag": roastTag,
            "brewTempC": tempC,
            "finishKind": finishIsVolume ? "volume" : "weight",
            "finishValue": finishValue,
            "isPourOverSeq": isSeq
        ]
        if isSeq {
            root["pourOverMode"] = pourModeMachine ? "machine" : "guide"
            if hasTotalWater, totalWater > 0 { root["totalWaterMl"] = totalWater }
        }

        if hasRecording {
            let recMode = try rd.u8()
            let recCount = try rd.u8()
            var pts: [[String: Any]] = []
            for _ in 0..<recCount {
                let tMs = try rd.u16()
            let _rdTmp5 = try rd.u8()
                let p = Double(_rdTmp5) / 10.0
            let _rdTmp6 = try rd.u8()
                let f = Double(_rdTmp6) / 10.0
                let v = try rd.u8()
                let w = try rd.u8()
                pts.append(["tMs": tMs, "pressure": p, "flow": f, "volumeMl": v, "weightG": w])
            }
            guard rd.pos == rd.limit else { throw CurveQRShareError.invalidFormat("尾部数据异常") }
            root["stages"] = [[String: Any]]()
            root["recording"] = ["mode": recMode == 1 ? "flow" : "pressure", "points": pts]
        } else {
            guard rd.pos == rd.limit else { throw CurveQRShareError.invalidFormat("段数据长度不符") }
            root["stages"] = stageDicts
        }
        return root
    }

    // MARK: - OpenHOYI 解码兼容（v1 / v2 / v3）

    private static func decodeOpenHOYIPayloadToPreview(_ payload: String, sourceNote: String) -> CurveImportPreview {
        guard let raw = base64URLDecode(payload) else { return fail("OpenHOYI 分享码 Base64 解码失败") }
        let bytes = Array(raw)
        do {
            guard bytes.count >= 4 else { throw CurveQRShareError.truncated }
            let body = Array(bytes.dropLast(2))
            let crc = Int(bytes[bytes.count - 2]) << 8 | Int(bytes[bytes.count - 1])
            guard Int(crc16(body)) == crc else { throw CurveQRShareError.badCRC }
            let ver = body[0]
            switch ver {
            case 1:
                let d = try decodeOpenHOYIV1Body(body)
                let p = mapOpenHOYIV1ToJSON(d, sourceNote: sourceNote)
                return previewFromJSONObjects([p], parseNote: sourceNote, extraWarnings: d.warnings)
            case 2:
                let res = try decodeOpenHOYIV2Body(body, sourceNote: sourceNote)
                return previewFromJSONObjects(res.profiles, parseNote: sourceNote, extraWarnings: res.warnings)
            case 3:
                let res = try decodeOpenHOYIV3Body(body)
                return previewFromJSONObjects([res.dict], parseNote: sourceNote, extraWarnings: res.warnings)
            default:
                throw CurveQRShareError.unsupportedVersion(Int(ver))
            }
        } catch let e as CurveQRShareError {
            return fail("OpenHOYI 二维码：" + e.localizedDescription)
        } catch {
            return fail("OpenHOYI 曲线解析失败：\(error.localizedDescription)")
        }
    }

    private struct OHV1Stage {
        let targetTenths: Int
        let waterTenthsMl: Int
    }
    private struct OHV1Config {
        let variableFlowLogic: Bool
        let firstSegmentFlowMode: Bool
        let preinfusionSec: Int
        let firstDurationSec: Int
    }
    private struct OHV1Decoded {
        let name: String
        let tempC: Int
        let targetHundredthsGram: Int
        let totalWaterLimitMl: Int?
        let modeBits: Int // 0 PRESSURE, 1 FLOW, 2 FLOW_RAW
        let stageCount: Int
        let config: OHV1Config?
        let stages: [OHV1Stage]
        let warnings: [String]
    }

    private static func decodeOpenHOYIV1Body(_ bytes: [UInt8]) throws -> OHV1Decoded {
        var rd = Reader(bytes)
        guard bytes.count >= 10 else { throw CurveQRShareError.truncated }
        let ver = try rd.u8()
        guard ver == 1 else { throw CurveQRShareError.invalidFormat("内嵌 v1 标识错误") }
        let flags1 = try rd.u8()
        let schema = flags1 & 0x03
        guard schema >= 1 && schema <= 3 else { throw CurveQRShareError.invalidFormat("不支持的 schema") }
        let modeBits = (flags1 >> 2) & 0x03
        guard modeBits <= 2 else { throw CurveQRShareError.invalidFormat("未知的控制模式") }
        let stageCount = ((flags1 >> 4) & 0x03) + 1
        let hasLimit = (flags1 & 0x40) != 0
        let hasUuid = (flags1 & 0x80) != 0
        if hasUuid { try rd.skip(16) }
        let tempC = try rd.u8()
        let targetHG = try rd.u16()
        var totalWaterLimit: Int? = nil
        if hasLimit {
            totalWaterLimit = try rd.u16()
        }
        if schema == 1 && hasLimit { throw CurveQRShareError.invalidFormat("schema 1 不允许携带总水量上限") }
        if schema == 2 && !hasLimit { throw CurveQRShareError.invalidFormat("schema 2 必须携带总水量上限") }
        var config: OHV1Config? = nil
        if schema == 3 {
            let cf = try rd.u8()
            if (cf & 0xF8) != 0 { throw CurveQRShareError.invalidFormat("配置位无效") }
            let pre = try rd.u8()
            let fdur = try rd.u8()
            _ = try rd.i16() // 补偿克重（折算进备注提示，不直接改目标量以免误导）
            config = OHV1Config(variableFlowLogic: (cf & 0x02) != 0,
                                firstSegmentFlowMode: (cf & 0x04) != 0,
                                preinfusionSec: pre, firstDurationSec: fdur)
        }
        let writeCount = schema == 3 ? 4 : stageCount
        var stages: [OHV1Stage] = []
        for i in 0..<writeCount {
            let t = try rd.u8()
            let w = try rd.u16()
            if i < stageCount { stages.append(OHV1Stage(targetTenths: t, waterTenthsMl: w)) }
        }
        let nameLen = try rd.u16()
        guard nameLen > 0, nameLen <= 300 else { throw CurveQRShareError.invalidFormat("名称长度无效") }
        let name = try rd.utf8(byteLen: nameLen)
        guard rd.pos == rd.limit else { throw CurveQRShareError.invalidFormat("尾部多余字节") }
        var warns: [String] = []
        if modeBits == 2 { warns.append("原曲线为机身只读流量模式（FLOW_RAW），导入后按普通流量优先段映射") }
        if config != nil && tempC < 75 { warns.append("原水温低于 75°C，已收敛到机身上限安全温度范围") }
        return OHV1Decoded(name: name, tempC: tempC, targetHundredthsGram: targetHG,
                           totalWaterLimitMl: totalWaterLimit, modeBits: modeBits,
                           stageCount: stageCount, config: config, stages: stages, warnings: warns)
    }

    private static func mapOpenHOYIV1ToJSON(_ d: OHV1Decoded, sourceNote: String, stageLabelPrefix: String = "", extraWaitAfter: Int = 0) -> [String: Any] {
        var stageDicts: [[String: Any]] = []
        for (i, st) in d.stages.prefix(12).enumerated() {
            let isFlow: Bool
            if let cfg = d.config {
                isFlow = cfg.variableFlowLogic && (i > 0 || cfg.firstSegmentFlowMode)
            } else {
                isFlow = (d.modeBits == 1 || d.modeBits == 2)
            }
            let val = Double(st.targetTenths) / 10.0
            let waterMl = Double(st.waterTenthsMl) / 10.0
            let effectiveRate = max(1.5, isFlow ? val : 2.5)
            let estDur: Int = {
                if i == 0, let cfg = d.config, cfg.firstDurationSec > 0 { return min(120, cfg.firstDurationSec) }
                return Int(min(120.0, max(3.0, (waterMl / effectiveRate).rounded(.up))))
            }()
            var sd: [String: Any] = [
                "label": "\(stageLabelPrefix.isEmpty ? "段\(i + 1)" : stageLabelPrefix)\(stageLabelPrefix.isEmpty ? "" : "·\(i + 1)")",
                "duration": estDur,
                "waitAfter": min(120, extraWaitAfter),
                "priority": isFlow ? "flow" : "pressure",
                "pressure": isFlow ? 0.0 : clamp(val, 0.5, 12.0),
                "flow": isFlow ? clamp(val, 0.1, 10.0) : 0.0
            ]
            if waterMl >= 5.0 {
                // OpenHOYI 段按目标水量推进，近似映射为本段液重上限（先到为准）+ 估算秒数兜底
                sd["stageWeightG"] = clamp(waterMl, 5, 200)
            }
            stageDicts.append(sd)
        }

        let finishG = clamp(Double(d.targetHundredthsGram) / 100.0, 5, 200)
        var notes = "由 OpenHOYI 曲线二维码导入；原段注水量已近似映射为液重目标，可在详情页微调"
        if let cfg = d.config, cfg.preinfusionSec > 0 {
            notes += "（含原预浸 \(cfg.preinfusionSec)s）"
        }
        var root: [String: Any] = [
            "name": d.name.isEmpty ? "OpenHOYI 曲线" : String(d.name.prefix(30)),
            "notes": notes,
            "roastTag": "通用",
            "brewTempC": Int(clamp(Double(d.tempC), 75, 105)),
            "finishKind": "weight",
            "finishValue": finishG,
            "isPourOverSeq": false,
            "stages": stageDicts
        ]
        if let lim = d.totalWaterLimitMl, lim >= 20, lim <= 300 {
            root["totalWaterMl"] = lim
        }
        return root
    }

    private static func readOptionalU8(_ rd: inout Reader, enabled: Bool) throws -> Int? {
        guard enabled else { return nil }
        return try rd.u8()
    }

    private static func decodeOpenHOYIV2Body(_ bytes: [UInt8], sourceNote: String) throws -> (profiles: [[String: Any]], warnings: [String]) {
        var rd = Reader(bytes)
        _ = try rd.u8() // ver 2
        let seqFlags = try rd.u8()
        if (seqFlags & 0xFE) != 0 { throw CurveQRShareError.invalidFormat("v2 seqFlags 无效") }
        let isCustomGroup = (seqFlags & 0x01) != 0
        let targetHG = try rd.u16()
        let nameLen = try rd.u16()
        guard nameLen > 0, nameLen <= 300 else { throw CurveQRShareError.invalidFormat("v2 名称长度无效") }
        let name = try rd.utf8(byteLen: nameLen)

        if !isCustomGroup {
            // AUTO_POUR 手冲编排
            let apFlags = try rd.u8()
            if (apFlags & 0xF8) != 0 {
                throw CurveQRShareError.invalidFormat("v2 手冲参数标志位无效")
            }
            let pours = try rd.u8()
            let waterPerPourMl = try rd.u8()
            let hasFirstPour = (apFlags & 0x01) != 0
            let firstPourRaw = try readOptionalU8(&rd, enabled: hasFirstPour)
            let flowTenths = try rd.u8()
            let cycleEverySec = try rd.u8()
            let firstCycleSec = try readOptionalU8(&rd, enabled: (apFlags & 0x02) != 0)
            let startTempC = try rd.u8()
            let laterTempC = try readOptionalU8(&rd, enabled: (apFlags & 0x04) != 0)
            let changeAtPour = try rd.u8()
            let doseTenths = try rd.u16()
            guard rd.pos == rd.limit else { throw CurveQRShareError.invalidFormat("v2 尾部长度不符") }
            guard (2...10).contains(pours) else { throw CurveQRShareError.invalidFormat("注水段数超出 2..10") }

            var stages: [[String: Any]] = []
            var totalWaterMl = 0.0
            for i in 0..<pours {
                let rawW: Int = (i == 0 ? firstPourRaw : nil) ?? waterPerPourMl
                let safeW = max(20.0, Double(rawW))
                totalWaterMl += safeW
                let flowVal = clamp(Double(flowTenths) / 10.0, 1.0, 10.0)
                let dur = Int(min(120.0, max(3.0, (safeW / flowVal).rounded(.up))))
                let cycle: Int = (i == 0 ? firstCycleSec : nil) ?? cycleEverySec
                let waitAfter = max(0, min(120, cycle - dur))
                let useLater = (laterTempC != nil) && ((i + 1) >= max(1, changeAtPour))
                let temp = useLater ? (laterTempC ?? startTempC) : startTempC
                stages.append([
                    "label": "第\(i + 1)段注水",
                    "duration": dur,
                    "waitAfter": waitAfter,
                    "priority": "flow",
                    "pressure": 0.0,
                    "flow": flowVal,
                    "tempC": Double(clamp(Double(temp), 75, 105)),
                    "targetWaterMl": safeW
                ])
            }
            let pDict: [String: Any] = [
                "name": name,
                "notes": "由 OpenHOYI 手冲二维码导入（粉量约 \(String(format: "%.1f", Double(doseTenths) / 10.0))g，总注水约 \(Int(totalWaterMl))ml；默认映射为 App 引导模式，可在确认后按需切换）",
                "roastTag": "手冲",
                "brewTempC": Int(clamp(Double(startTempC), 75, 105)),
                "finishKind": "volume",
                "finishValue": min(250, max(20, (Double(targetHG) / 100.0).rounded())),
                "isPourOverSeq": true,
                "pourOverMode": "guide",
                "totalWaterMl": min(300, max(20, (totalWaterMl).rounded())),
                "stages": stages
            ]
            return ([pDict], ["OpenHOYI 自动手冲曲线已映射为 App 手冲 SEQ（默认引导注水，不自动开泵）"])
        } else {
            // CUSTOM_GROUP 多步曲线组：合并为一条分段曲线（取前 12 段），并注明原始分组信息
            let groupRepeat = max(1, try rd.u8())
            let stepCount = max(1, try rd.u8())
            var mergedStages: [[String: Any]] = []
            var mergedNote = "由 OpenHOYI 多曲线组导入（共 \(groupRepeat) 组 × \(stepCount) 步，合并前 12 段预览）"
            var tempCVal = 93
            var firstTempFound = false
            for sIdx in 0..<stepCount {
                let repeatCount = max(1, try rd.u8())
                let restAfterSec = try rd.u8()
                let stepNameLen = try rd.u16()
                let stepName = try rd.utf8(byteLen: stepNameLen)
                let bodyLen = try rd.u16()
                try rd.need(bodyLen)
                let innerBytes = Array(rd.bytes[rd.pos..<(rd.pos + bodyLen)])
                rd.pos += bodyLen
                let v1 = try decodeOpenHOYIV1Body(innerBytes)
                if !firstTempFound { tempCVal = v1.tempC; firstTempFound = true }
                let jBase = mapOpenHOYIV1ToJSON(v1, sourceNote: sourceNote)
                if let arr = jBase["stages"] as? [[String: Any]] {
                    let cappedRepeat = min(repeatCount, max(1, 12 - mergedStages.count))
                    for r in 0..<cappedRepeat {
                        for st in arr {
                            if mergedStages.count >= 12 { break }
                            var copy = st
                            copy["waitAfter"] = min(120, (copy["waitAfter"] as? Int ?? 0) + restAfterSec)
                            copy["label"] = String("\(stepName.isEmpty ? "组" : stepName)\(repeatCount > 1 ? "\(r + 1)" : "")".prefix(20))
                            mergedStages.append(copy)
                        }
                        if mergedStages.count >= 12 { break }
                    }
                }
                if sIdx == 0 { mergedNote += "；首步「\(stepName)」" }
            }
            guard rd.pos == rd.limit else { throw CurveQRShareError.invalidFormat("v2 自定义组尾部异常") }
            let pDict: [String: Any] = [
                "name": String(name.prefix(30)),
                "notes": mergedNote,
                "roastTag": "通用",
                "brewTempC": Int(clamp(Double(tempCVal), 75, 105)),
                "finishKind": "weight",
                "finishValue": clamp(Double(targetHG) / 100.0, 5, 200),
                "isPourOverSeq": false,
                "stages": mergedStages
            ]
            return ([pDict], ["OpenHOYI 多步曲线组为机身连续执行编排，已映射为合并后的分段曲线"])
        }
    }


    private static func decodeOpenHOYIV3Body(_ bytes: [UInt8]) throws -> (dict: [String: Any], warnings: [String]) {
        var rd = Reader(bytes)
        let ver = try rd.u8()
        guard ver == 3 else { throw CurveQRShareError.invalidFormat("内嵌 v3 标识错误") }
        let flags = try rd.u8()
        if (flags & 0xFC) != 0 { throw CurveQRShareError.invalidFormat("v3 flags 含未知位") }
        if (flags & 0x01) != 0 { try rd.skip(16) }
        let tempC = try rd.u8()
        let targetHG = try rd.u16()
        let compensation = try rd.i16()
        var category: Int? = nil
        if (flags & 0x02) != 0 {
            let cidx = try rd.u8()
            guard cidx >= 0, cidx < 4 else { throw CurveQRShareError.invalidFormat("v3 烘焙分类索引无效") }
            category = cidx
        }
        let stageCount = try rd.u8()
        guard stageCount >= 1, stageCount <= 20 else { throw CurveQRShareError.invalidFormat("v3 段数超出 1..20") }

        // 按官方 AdvancedCurveProfile 线格式先完整读取全部段字节，再截取前 12 段映射
        var decodedStages: [[String: Any]] = []
        var prevCumWeightG = 0.0
        for idx in 0..<stageCount {
            let packed = try rd.u8()
            let actionCode = packed & 0x07
            let exitCode = (packed >> 3) & 0x07
            let hasTimeout = (packed & 0x40) != 0
            let hasWater = (packed & 0x80) != 0
            let targetTenths = try rd.u8()
            let exitValue = try rd.u16()
            var safetyTimeout: Int? = nil
            var safetyWater: Int? = nil
            if hasTimeout { safetyTimeout = try rd.u8() }
            if hasWater { safetyWater = try rd.u16() }
            let stNameLen = try rd.u8()
            guard stNameLen <= 120 else { throw CurveQRShareError.invalidFormat("v3 段名称过长") }
            let stName = try rd.utf8(byteLen: stNameLen)
            guard (0...3).contains(actionCode), (0...2).contains(exitCode) else {
                throw CurveQRShareError.invalidFormat("v3 段动作或结束条件码无效")
            }

            let isFlow = (actionCode == 2)
            let isBloom = (actionCode == 3)
            let flowVal = isFlow ? clamp(Double(targetTenths) / 10.0, 0.1, 10.0) : 0.0
            // 浸泡段官方 targetTenths 为 0（无压浸润），映射为 1bar 低压浸润避免被清洗器保底抬到 3bar
            let pressVal = isFlow ? 0.0 : (isBloom ? 1.0 : clamp(Double(targetTenths) / 10.0, 0.5, 12.0))
            let rateForEst = isFlow ? max(1.0, flowVal) : 2.5

            var duration = 10
            var weightLimit: Double? = nil
            if exitCode == 1 { // TIME（秒）
                duration = Int(clamp(Double(exitValue), 1, 120))
            } else if exitCode == 0 { // WEIGHT（0.01g 累计出液重 → 差值转本段液重增量）
                let cumG = clamp(Double(exitValue) / 100.0, 0.5, 200.0)
                let deltaG = max(1.0, cumG - prevCumWeightG)
                prevCumWeightG = cumG
                if idx < stageCount - 1 && idx < 12 {
                    weightLimit = clamp(deltaG, 1.0, 200.0)
                }
                duration = Int(min(120.0, max(1.0, (deltaG / rateForEst).rounded(.up))))
            } else { // WATER（0.1mL 段水量）
                let waterMl = Double(exitValue) / 10.0
                if idx < stageCount - 1 && idx < 12 {
                    weightLimit = clamp(waterMl, 1.0, 200.0)
                }
                duration = Int(min(120.0, max(1.0, (waterMl / rateForEst).rounded(.up))))
            }

            if idx < 12 {
                var label = stName.isEmpty ? (isBloom ? "浸泡\(idx + 1)" : "段\(idx + 1)") : stName
                if isBloom && !label.contains("浸") { label = "浸泡·\(label)" }
                var sd: [String: Any] = [
                    "label": String(label.prefix(20)),
                    "duration": duration,
                    "waitAfter": 0,
                    "priority": isFlow ? "flow" : "pressure",
                    "pressure": pressVal,
                    "flow": flowVal
                ]
                if let w = weightLimit { sd["stageWeightG"] = w }
                decodedStages.append(sd)
            }
            _ = (safetyTimeout, safetyWater)
        }

        let nameLen = try rd.u16()
        guard nameLen >= 1, nameLen <= 300 else { throw CurveQRShareError.invalidFormat("v3 名称长度无效") }
        let name = try rd.utf8(byteLen: nameLen)
        guard rd.pos == rd.limit else { throw CurveQRShareError.invalidFormat("v3 尾部长度不符") }

        let catNames = ["深烘", "中烘", "浅烘", "超萃"]
        var roastTag = "通用"
        if let c = category, c >= 0, c < catNames.count { roastTag = catNames[c] }

        var warnList = ["来自 OpenHOYI 液重优先（v3）曲线：累计液重切分已换算为本段液重目标，末段按整机液重目标截停"]
        if stageCount > 12 { warnList.append("原曲线共 \(stageCount) 段，超过上限已保留前 12 段") }
        if compensation != 0 { warnList.append("原曲线含重量补偿设定，未直接叠加到出杯目标以免误导") }

        let root: [String: Any] = [
            "name": String(name.prefix(30)),
            "notes": "由 OpenHOYI v3 高级曲线二维码导入（原重量补偿参数仅作参考）",
            "roastTag": roastTag,
            "brewTempC": Int(clamp(Double(tempC), 75, 105)),
            "finishKind": "weight",
            "finishValue": clamp(Double(targetHG) / 100.0, 5, 200),
            "isPourOverSeq": false,
            "stages": decodedStages
        ]
        return (root, warnList)
    }
}

