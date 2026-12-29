import Foundation

/// Acaia 电子秤手机直连协议实现。
///
/// 协议依据：Acaia Corp. 官方公开的《Acaia Open Protocol》v1.0 规范
/// （Copyright 2026 Acaia Corp., 文档许可 CC BY 4.0）：
/// https://github.com/acaia/AcaiaSDK/blob/main/protocol/acaia-open-protocol.md
///
/// 说明：Acaia Lunar、Pearl、Pearl S、Pyxis、Pyxis 2、Onyx、Cinco、Cosmo、Umbra 等机型
/// 共用同一套 `EF DD` 应用层帧与指令；不同代际的差别只在 GATT 服务组合、型号子项长度
/// （计时器 3/4 字节）、Cinco/Pyxis 小数位来源以及 `PROCHBT` 前缀的心跳需求。
/// 本文件严格按官方规范第 2–7 节实现，不发送规范第 5 节之外的任何指令（遵守第 9 节警告）。

// MARK: - 型号画像（规范第 7 节）

public enum AcaiaModelProfile: String, CaseIterable, Codable, Sendable {
    case cinco
    case cosmo
    case lunar
    case onyx
    case other
    case pearl
    case pearlOrLunar = "pearl_or_lunar"
    case pearlS = "pearl_s"
    case pyxis
    case pyxis2 = "pyxis_2"
    case umbra

    /// 广播名前缀（大写，比较时仅 ASCII 字母忽略大小写、其余字节精确匹配、不做 trim）。
    public var namePrefixes: [String] {
        switch self {
        case .cinco: return ["CINCO"]
        case .cosmo: return ["COSMO"]
        case .lunar: return ["LUNAR-", "ACAIAL"]
        case .onyx: return ["ACAIAM-O"]
        case .other: return ["ACAIAS"]
        case .pearl: return ["PEARL", "ACAIAP"]
        case .pearlOrLunar: return ["INFOS", "PROCHBT"]
        case .pearlS: return ["PEARLS"]
        case .pyxis: return ["PYXIS"]
        case .pyxis2: return ["ACAIAS-P"]
        case .umbra: return ["UMBRA"]
        }
    }

    public var shortTitle: String {
        switch self {
        case .cinco: return "Cinco"
        case .cosmo: return "Cosmo"
        case .lunar: return "Lunar"
        case .onyx: return "Onyx"
        case .other: return "Acaia"
        case .pearl: return "Pearl"
        case .pearlOrLunar: return "Pearl / Lunar"
        case .pearlS: return "Pearl S"
        case .pyxis: return "Pyxis"
        case .pyxis2: return "Pyxis 2"
        case .umbra: return "Umbra"
        }
    }

    /// 计时器子项数据字节数：仅 Onyx 为 4（含状态字节），其余为 3。
    public var timerItemLength: Int { self == .onyx ? 4 : 3 }

    /// 机身按键改变计时器时是否主动发 0x0D 计时器消息（仅 Pyxis2）。
    public var sendsTimerMessages: Bool { self == .pyxis2 }

    /// 是否具备计时器（Umbra / Umbra Duo 以及仅知 `ACAIAS` 前缀的 Umbra 系秤没有计时器）。
    public var hasTimer: Bool { self != .umbra && self != .other }

    /// Cinco 和 Pyxis 的重量子项小数位字节不可靠，小数位取自最近一条状态消息里的单位（6.7）。
    public var readsDecimalPlacesFromStatus: Bool { self == .cinco || self == .pyxis }

    /// 状态消息 payload 中单位字节的位置（payload[0] 为长度字节）；Onyx 不上报单位。
    public var statusUnitIndex: Int? {
        switch self {
        case .onyx: return nil
        case .cosmo, .other, .pyxis2, .umbra: return 4
        case .cinco, .lunar, .pearl, .pearlOrLunar, .pearlS, .pyxis: return 2
        }
    }

    /// 从广播名识别型号：不 trim、不本地化大小写折叠，直接对 UTF-8 字节做 ASCII 大写后最长前缀匹配。
    public init?(advertisedName: String) {
        guard let m = Self.match(advertisedName) else { return nil }
        self = m.model
    }

    private static func match(_ advertisedName: String) -> (model: AcaiaModelProfile, prefix: String)? {
        let bytes = advertisedName.utf8.map(Self.asciiUppercased)
        var best: (model: AcaiaModelProfile, prefix: String)?
        var bestLen = 0
        for model in Self.allCases {
            for prefix in model.namePrefixes {
                let p = Array(prefix.utf8)
                guard !p.isEmpty, p.count > bestLen, bytes.count >= p.count else { continue }
                if Array(bytes[0..<p.count]) == p {
                    best = (model, prefix)
                    bestLen = p.count
                }
            }
        }
        return best
    }

    private static func asciiUppercased(_ b: UInt8) -> UInt8 {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(b) ? b - 0x20 : b
    }

    /// 只有广播名以 `PROCHBT` 开头（且为已知 Acaia 前缀）的秤才发 2 秒心跳（5.1）。
    public static func needsHeartbeat(advertisedName: String) -> Bool {
        match(advertisedName)?.prefix == "PROCHBT"
    }
}

// MARK: - GATT 服务（规范第 2.2 节）

public struct AcaiaGATTService: Equatable, Sendable {
    public let serviceUUID: String
    public let notifyUUID: String
    public let writeUUID: String

    public init(service: String, notify: String, write: String) {
        self.serviceUUID = canonicalBLEUUID(service).lowercased()
        self.notifyUUID = canonicalBLEUUID(notify).lowercased()
        self.writeUUID = canonicalBLEUUID(write).lowercased()
    }
}

// MARK: - 指令与解码（规范第 3、5、6 节）

public enum AcaiaTimerAction: UInt8, CaseIterable, Sendable {
    case start = 0x00
    case reset = 0x01
    case stop = 0x02
}

public enum AcaiaWeightUnit: String, Equatable, Sendable {
    case grams
    case ounces
}

public struct AcaiaWeightReading: Equatable, Sendable {
    public static let maxDecimalPlaces: UInt8 = 5

    public let rawValue: UInt32
    public let decimalPlaces: UInt8
    public let isStable: Bool
    public let isNegative: Bool

    public init(rawValue: UInt32, decimalPlaces: UInt8, isStable: Bool, isNegative: Bool) {
        self.rawValue = rawValue
        self.decimalPlaces = decimalPlaces
        self.isStable = isStable
        self.isNegative = isNegative
    }

    /// 重量子项本身不带单位字段：小数位 0/1/2 为克，3/4/5 为盎司（6.2）。
    public var unit: AcaiaWeightUnit { decimalPlaces >= 3 ? .ounces : .grams }

    /// 按秤上报单位表达的带符号数值（0 永远不取负号）。
    public var value: Decimal {
        Decimal(sign: (isNegative && rawValue != 0) ? .minus : .plus,
                exponent: -Int(decimalPlaces),
                significand: Decimal(rawValue))
    }

    public func withDecimalPlaces(for statusUnit: AcaiaWeightUnit) -> AcaiaWeightReading {
        AcaiaWeightReading(rawValue: rawValue,
                           decimalPlaces: statusUnit == .ounces ? 4 : 2,
                           isStable: isStable,
                           isNegative: isNegative)
    }

    /// 统一换算为克（App 内 `weightG`、自动去皮、到量停萃、闭环全部按克使用）。
    public var weightG: Double {
        let divisor = pow(10.0, Double(decimalPlaces))
        let magnitude = Double(rawValue) / divisor * (unit == .ounces ? AcaiaScaleCodec.gramsPerOunce : 1.0)
        return (isNegative && rawValue != 0) ? -magnitude : magnitude
    }
}

public struct AcaiaTimerReading: Equatable, Sendable {
    public let minutes: UInt8
    public let seconds: UInt8
    public let tenths: UInt8
    public let state: AcaiaTimerState?

    public init(minutes: UInt8, seconds: UInt8, tenths: UInt8, state: AcaiaTimerState?) {
        self.minutes = minutes
        self.seconds = seconds
        self.tenths = tenths
        self.state = state
    }

    public var elapsedTenths: Int { (Int(minutes) * 60 + Int(seconds)) * 10 + Int(tenths) }
}

public enum AcaiaTimerState: UInt8, Equatable, Sendable {
    case ready = 0
    case running = 1
    case stopped = 2
}

public enum AcaiaEventItem: Equatable, Sendable {
    case weight(AcaiaWeightReading)
    case battery(percent: UInt8)
    case timer(AcaiaTimerReading)
}

public struct AcaiaStatusReading: Equatable, Sendable {
    public let batteryPercent: UInt8
    public let unit: AcaiaWeightUnit?
}

public struct AcaiaFrame: Equatable, Sendable {
    public let type: UInt8
    public let payload: [UInt8]
}

public enum AcaiaStreamFailure: Equatable, Sendable {
    case checksumMismatch
    case invalidLength
}

public enum AcaiaStreamOutput: Equatable, Sendable {
    case frame(type: UInt8, payload: [UInt8])
    case failure(AcaiaStreamFailure)
}

/// 字节流拆帧器（规范 3.2）：支持跨通知分包、一次多帧、帧前垃圾字节、半包尾 `EF` 保留。
public struct AcaiaStream: Sendable {
    private var buffer: [UInt8] = []
    public init() {}

    public var bufferedByteCount: Int { buffer.count }

    public mutating func reset() { buffer.removeAll(keepingCapacity: true) }

    private enum Step {
        case keep([UInt8])
        case advance([UInt8], AcaiaStreamOutput?)
    }

    public mutating func push(_ data: Data) -> [AcaiaStreamOutput] {
        buffer.append(contentsOf: data)
        var out: [AcaiaStreamOutput] = []
        while true {
            switch step() {
            case .keep(let kept):
                buffer = kept
                return out
            case .advance(let rest, let o):
                buffer = rest
                if let o { out.append(o) }
            }
        }
    }

    private func step() -> Step {
        // 找第一处 EF DD
        var start: Int? = nil
        if buffer.count >= 2 {
            var i = 0
            while i < buffer.count - 1 {
                if buffer[i] == 0xEF && buffer[i + 1] == 0xDD {
                    start = i
                    break
                }
                i += 1
            }
        }
        guard let s = start else {
            return .keep(buffer.last == 0xEF ? [0xEF] : [])
        }
        let candidate = Array(buffer[s...])
        guard candidate.count >= 3 else { return .keep(candidate) }
        let type = candidate[2]
        let length: Int
        if type == 0x0D {
            length = 2
        } else {
            guard type == 0x08 || type == 0x0C else {
                // 未知消息类型：丢弃这两个 header 字节继续找（3.2 步骤 2）
                return .advance(Array(candidate.dropFirst(2)), nil)
            }
            guard candidate.count >= 4 else { return .keep(candidate) }
            let lenByte = candidate[3]
            guard lenByte > 0 else {
                return .advance(Array(candidate.dropFirst(2)), .failure(.invalidLength))
            }
            length = Int(lenByte)
        }
        let total = 5 + length
        guard candidate.count >= total else { return .keep(candidate) }
        let payload = Array(candidate[3..<(3 + length)])
        let c1 = candidate[3 + length]
        let c2 = candidate[4 + length]
        guard AcaiaScaleCodec.checksum(payload) == [c1, c2] else {
            return .advance(Array(candidate.dropFirst(2)), .failure(.checksumMismatch))
        }
        return .advance(Array(candidate.dropFirst(total)), .frame(type: type, payload: payload))
    }
}

public enum AcaiaScaleCodec {
    /// 国际常衡盎司精确换算系数（1 oz = 28.349523125 g）。
    public static let gramsPerOunce: Double = 28.349523125

    /// 官方规范 2.2 的三组 GATT 服务，按官方推荐优先顺序排列（`1820` 优先于 ISSC 与 FE40）。
    /// 连接后由设备实际提供的服务决定使用哪一组，不根据广播名硬选（规范 2.2）。
    public static let services: [AcaiaGATTService] = [
        AcaiaGATTService(service: "1820",
                         notify: "2A80",
                         write: "2A80"),
        AcaiaGATTService(service: "49535343-FE7D-4AE5-8FA9-9FAFD205E455",
                         notify: "49535343-1E4D-4BD9-BA61-23C647249616",
                         write: "49535343-8841-43F4-A8D4-ECBE34729BB3"),
        AcaiaGATTService(service: "0000FE40-CC7A-482A-984A-7F2ED5B3E58F",
                         notify: "0000FE42-8E22-4541-9D4C-21EDAE82ED19",
                         write: "0000FE41-8E22-4541-9D4C-21EDAE82ED19")
    ]

    /// 在给设备已发现的 GATT 服务 UUID 列表中，按官方优先级选出应使用的服务描述。
    public static func preferredService(in offeredServiceUUIDs: [String]) -> AcaiaGATTService? {
        let offered = Set(offeredServiceUUIDs.map { canonicalBLEUUID($0).lowercased() })
        return services.first { offered.contains($0.serviceUUID) }
    }

    /// 校验和只覆盖 payload：奇数位下标字节求和与偶数位下标字节求和（3）。
    public static func checksum(_ payload: [UInt8]) -> [UInt8] {
        var even: UInt8 = 0
        var odd: UInt8 = 0
        for (i, b) in payload.enumerated() {
            if i % 2 == 0 { even &+= b } else { odd &+= b }
        }
        return [even, odd]
    }

    public static func frame(type: UInt8, payload: [UInt8]) -> Data {
        Data([0xEF, 0xDD, type] + payload + checksum(payload))
    }

    // MARK: 指令（仅第 5 节列出的指令，全部 ≤ 20 字节）

    public static var heartbeat: Data { frame(type: 0x00, payload: [0x02, 0x00]) }
    public static var identify: Data { frame(type: 0x0B, payload: Array("012345678901234".utf8)) }

    public static func intervalByte(seconds: Double, unit: Double) -> UInt8 {
        let u = (seconds / unit).rounded()
        guard u >= 1 else { return 1 }
        return u >= Double(UInt8.max) ? UInt8.max : UInt8(u)
    }

    /// Notification request 默认间隔：重量每 0.1s、电量每 20s、计时每 0.5s。
    public static var notificationRequest: Data {
        notificationRequestCommand(weight: 0x01, battery: 0x02, timer: 0x05)
    }

    public static func notificationRequestCommand(weight: UInt8, battery: UInt8, timer: UInt8) -> Data {
        frame(type: 0x0C, payload: [0x09, 0x00, weight, 0x01, battery, 0x02, timer, 0x03, 0x04])
    }

    public static var tare: Data { frame(type: 0x04, payload: [0x00]) }
    public static var statusRequest: Data { frame(type: 0x06, payload: [0x00]) }

    public static func timerCommand(_ action: AcaiaTimerAction, counter: UInt8 = 0) -> Data {
        frame(type: 0x0D, payload: [counter, action.rawValue])
    }

    // MARK: 消息解码（6.1–6.5）

    /// 解析 0x0C 事件 payload（首字节为包含自身的 payload 长度）。
    /// 未知 id、不完整数据或小数位 > 5 时停止读取该条消息并保留已读出的项；`0x08` 按键项与 `0x0B` 确认项按固定长度跳过。
    public static func eventItems(in payload: [UInt8], timerLength: Int) -> [AcaiaEventItem] {
        guard let lengthByte = payload.first else { return [] }
        let end = min(payload.count, Int(lengthByte))
        guard end > 1 else { return [] }
        var pos = 1
        var items: [AcaiaEventItem] = []
        while pos < end {
            let id = payload[pos]
            let dataSize: Int
            switch id {
            case 0x05: dataSize = 6
            case 0x06: dataSize = 1
            case 0x07:
                // 计时项至少 3 字节（分/秒/十分位），timerLength 非法或小于 3 时停止读取，防 d[0..2] 越界崩溃
                guard timerLength >= 3 else { return items }
                dataSize = timerLength
            case 0x08: dataSize = 1
            case 0x0B: dataSize = 2
            default:
                // 未知 id：长度未知，停止并保留已读项（6.1）
                return items
            }
            let start = pos + 1
            guard dataSize >= 0, start + dataSize <= end, start + dataSize <= payload.count else {
                return items
            }
            let d = Array(payload[start..<(start + dataSize)])
            pos = start + dataSize
            switch id {
            case 0x05:
                let decimals = d[4]
                guard decimals <= AcaiaWeightReading.maxDecimalPlaces else { return items }
                let raw = UInt32(d[0]) | (UInt32(d[1]) << 8) | (UInt32(d[2]) << 16) | (UInt32(d[3]) << 24)
                let flags = d[5]
                items.append(.weight(AcaiaWeightReading(rawValue: raw,
                                                        decimalPlaces: decimals,
                                                        isStable: flags & 0x01 == 0,
                                                        isNegative: flags & 0x02 != 0)))
            case 0x06:
                items.append(.battery(percent: d[0]))
            case 0x07:
                let state = d.count > 3 ? AcaiaTimerState(rawValue: d[3]) : nil
                items.append(.timer(AcaiaTimerReading(minutes: d[0], seconds: d[1], tenths: d[2], state: state)))
            default:
                // 0x08 / 0x0B 跳过但不中断
                break
            }
        }
        return items
    }

    public static func batteryPercent(in statusPayload: [UInt8]) -> UInt8? {
        guard statusPayload.count > 1 else { return nil }
        return statusPayload[1] & 0x7F
    }

    public static func unit(in statusPayload: [UInt8], at index: Int) -> AcaiaWeightUnit? {
        guard index >= 0, statusPayload.indices.contains(index) else { return nil }
        let v = statusPayload[index] & 0x7F
        return (v == 1 || v == 5) ? .ounces : .grams
    }

    public static func statusReading(in payload: [UInt8], unitIndex: Int?) -> AcaiaStatusReading? {
        guard let b = batteryPercent(in: payload) else { return nil }
        return AcaiaStatusReading(batteryPercent: b, unit: unitIndex.flatMap { unit(in: payload, at: $0) })
    }
}

// MARK: - 会话状态机（规范第 4 节，纯逻辑可单测）

public enum AcaiaSessionOutput: Equatable, Sendable {
    case send(Data)
    case weight(AcaiaWeightReading)
    case battery(Int)
    case lost
}

/// 纯时间参数驱动的连接会话逻辑：
/// 1.（可选）`PROCHBT` 秤先发心跳并每 2s 重复；
/// 2. 立即发 IDENTIFY，150ms 后发 notification request；
/// 3. 若 1s 内未收到任何有效帧，每 1s 重发 IDENTIFY + 150ms 后 notification request，直到秤回消息；
/// 4. 首次 notification request 后 200ms 补发一次 status request（5.6 官方允许），立即拿到电量/单位（Cinco、Pyxis 换算克必需）；
/// 5. 任意有效帧刷新活性时间，连续 5s 无有效帧判连接丢失（4 节 liveness）。
public struct AcaiaSessionCore: Sendable {
    public static let heartbeatIntervalMs = 2_000
    public static let notificationRequestDelayMs = 150
    public static let identifyRetryIntervalMs = 1_000
    public static let livenessTimeoutMs = 5_000
    public static let statusRequestDelayMs = 200

    private let model: AcaiaModelProfile
    private let sendsHeartbeat: Bool
    private var stream = AcaiaStream()
    private var started = false
    public private(set) var isClosed = false
    private var lastFrameAtMs = 0
    private var notificationRequestAtMs: Int?
    private var nextIdentifyAtMs: Int?
    private var nextHeartbeatAtMs: Int?
    private var statusRequestAtMs: Int?
    private var scheduledInitialStatus = false
    public private(set) var statusUnit: AcaiaWeightUnit = .grams
    public private(set) var receivedValidFrameCount: Int = 0

    public init(model: AcaiaModelProfile, sendsHeartbeat: Bool = false) {
        self.model = model
        self.sendsHeartbeat = sendsHeartbeat
    }

    public mutating func start(nowMs: Int) -> [AcaiaSessionOutput] {
        guard !started, !isClosed else { return [] }
        started = true
        lastFrameAtMs = nowMs
        var cmds: [Data] = []
        if sendsHeartbeat {
            cmds.append(AcaiaScaleCodec.heartbeat)
            nextHeartbeatAtMs = nowMs + Self.heartbeatIntervalMs
        }
        cmds.append(AcaiaScaleCodec.identify)
        notificationRequestAtMs = nowMs + Self.notificationRequestDelayMs
        nextIdentifyAtMs = nowMs + Self.identifyRetryIntervalMs
        return cmds.map(AcaiaSessionOutput.send)
    }

    public mutating func receive(_ data: Data, nowMs: Int) -> [AcaiaSessionOutput] {
        guard started, !isClosed else { return [] }
        let outputs = stream.push(data)
        var hasValidFrame = false
        var events: [AcaiaSessionOutput] = []
        for o in outputs {
            guard case .frame(let type, let payload) = o else { continue }
            hasValidFrame = true
            receivedValidFrameCount += 1
            switch type {
            case 0x0C:
                for item in AcaiaScaleCodec.eventItems(in: payload, timerLength: model.timerItemLength) {
                    switch item {
                    case .weight(let w):
                        events.append(.weight(model.readsDecimalPlacesFromStatus ? w.withDecimalPlaces(for: statusUnit) : w))
                    case .battery(let pct):
                        events.append(.battery(Int(pct)))
                    case .timer:
                        break
                    }
                }
            case 0x08:
                if let sr = AcaiaScaleCodec.statusReading(in: payload, unitIndex: model.statusUnitIndex) {
                    if let u = sr.unit { statusUnit = u }
                    events.append(.battery(Int(sr.batteryPercent)))
                }
            default:
                break
            }
        }
        if hasValidFrame {
            lastFrameAtMs = nowMs
            nextIdentifyAtMs = nil
        }
        return events
    }

    public mutating func advance(nowMs: Int) -> [AcaiaSessionOutput] {
        guard started, !isClosed else { return [] }
        if nowMs - lastFrameAtMs >= Self.livenessTimeoutMs {
            isClosed = true
            return [.lost]
        }
        var cmds: [Data] = []
        if let d = nextIdentifyAtMs, nowMs >= d {
            cmds.append(AcaiaScaleCodec.identify)
            notificationRequestAtMs = nowMs + Self.notificationRequestDelayMs
            nextIdentifyAtMs = nowMs + Self.identifyRetryIntervalMs
        }
        if let d = notificationRequestAtMs, nowMs >= d {
            notificationRequestAtMs = nil
            cmds.append(AcaiaScaleCodec.notificationRequest)
            if !scheduledInitialStatus {
                scheduledInitialStatus = true
                statusRequestAtMs = nowMs + Self.statusRequestDelayMs
            }
        }
        if let d = statusRequestAtMs, nowMs >= d {
            statusRequestAtMs = nil
            cmds.append(AcaiaScaleCodec.statusRequest)
        }
        if let d = nextHeartbeatAtMs, nowMs >= d {
            nextHeartbeatAtMs = nowMs + Self.heartbeatIntervalMs
            cmds.append(AcaiaScaleCodec.heartbeat)
        }
        return cmds.map(AcaiaSessionOutput.send)
    }
}

// MARK: - 流速估算（Acaia 只推重量，按滑动窗口最小二乘斜率估算 ml/s）

public struct AcaiaFlowEstimator: Sendable {
    public var windowSec: TimeInterval
    public var minSpanSec: TimeInterval
    public private(set) var latestFlowMlS: Double = 0

    private var points: [(t: TimeInterval, w: Double)] = []
    private var ema: Double?

    public init(windowSec: TimeInterval = 0.8, minSpanSec: TimeInterval = 0.2) {
        self.windowSec = max(0.3, windowSec)
        self.minSpanSec = max(0.08, min(minSpanSec, self.windowSec))
    }

    public mutating func reset() {
        points.removeAll(keepingCapacity: true)
        ema = nil
        latestFlowMlS = 0
    }

    public mutating func addSample(time: TimeInterval, weightG: Double) -> Double {
        guard time.isFinite, weightG.isFinite else { return latestFlowMlS }
        if let last = points.last {
            if time < last.t - 0.05 {
                reset()
            } else if time <= last.t {
                return latestFlowMlS
            }
            // 皮重清零 / 大幅取走容器（如 >5g 瞬时下跌）会让差分出现假的负流速尖峰：窗口重新起算
            if weightG < last.w - 5.0 {
                points.removeAll(keepingCapacity: true)
                ema = nil
            }
        }
        points.append((t: time, w: weightG))
        let cutoff = time - windowSec
        while points.count > 2, let first = points.first, first.t < cutoff {
            points.removeFirst()
        }
        guard let first = points.first, let last = points.last else { return 0 }
        let span = last.t - first.t
        guard span >= minSpanSec, points.count >= 3 else { return latestFlowMlS }

        let n = Double(points.count)
        let tMean = points.reduce(0.0) { $0 + $1.t } / n
        let wMean = points.reduce(0.0) { $0 + $1.w } / n
        var num = 0.0
        var den = 0.0
        for p in points {
            num += (p.t - tMean) * (p.w - wMean)
            den += (p.t - tMean) * (p.t - tMean)
        }
        guard den > 1e-6 else { return latestFlowMlS }
        var slope = num / den
        // 出液流速非负：取走容器/放杯回液导致的负斜率不输出为负流速
        if slope < 0 || abs(slope) < 0.05 { slope = 0 }
        let alpha = 0.5
        let next = ema.map { $0 + alpha * (slope - $0) } ?? slope
        ema = max(0, next)
        latestFlowMlS = max(0, next)
        return latestFlowMlS
    }
}
