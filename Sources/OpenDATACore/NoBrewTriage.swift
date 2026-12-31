import Foundation

/// 「能连上但不出水」专项诊断输入（纯数据，不触碰蓝牙；便于 Core 单测）。
public struct NoBrewTriageInput {
    public var isConnected: Bool = false
    public var isReady: Bool = false
    public var machineModelRaw: String = ""
    public var machineDisplayName: String = ""
    public var isLitaModel: Bool = false
    public var isSinglePump: Bool = false
    public var modelIsUncertain: Bool = false
    public var deviceName: String = ""
    public var firmware: Int? = nil
    public var effectiveFormatDesc: String = ""
    public var reg15: Int? = nil
    public var mode1465: Int? = nil
    public var alarm1406: Int? = nil
    public var mTimeReg17: Int? = nil
    public var mPressReg19: Int? = nil
    public var standbyTempReg14: Int? = nil
    public var brewTempC: Double = 0
    public var brewTargetC: Int = 0
    public var boilerEnabled: Bool = true
    public var uploadSummary: String = ""
    public var lastStartSummary: String = ""
    public init() {}
}

public enum NoBrewTriage {
    private static func fmt1(_ v: Double) -> String { String(format: "%.1f", v) }

    public static func parsePeakPressure(_ s: String) -> Double? {
        guard let r = s.range(of: "压峰") else { return nil }
        let tail = s[r.upperBound...]
        var num = ""
        for ch in tail {
            if ch.isNumber || ch == "." { num.append(ch) } else { break }
        }
        return Double(num)
    }

    public static func evaluate(_ i: NoBrewTriageInput) -> [String] {
        var out: [String] = []
        if !i.isConnected {
            out.append("【连接】导出时咖啡机未处于蓝牙连接状态。若客户刚才是连着的，请确认导出前不要断开，并看收发追踪里是否有大量 TIMEOUT（蓝牙断流）。")
            return out
        }
        // 1. 机型错配（LITA 被当 DATA-S 下发会完全不出水）
        let nameLower = i.deviceName.lowercased()
        if !i.isLitaModel {
            if nameLower.contains("lita") {
                out.append("【高概率·机型错配】当前识别为 \(i.machineDisplayName)（非 LITA），但蓝牙设备名「\(i.deviceName)」明确含 LITA！LITA 被按 DATA-S 协议下发曲线/线圈时表现为连接正常、读温正常但不出水。请立即在「设备连接」手动选回对应 LITA 机型。")
            } else if i.modelIsUncertain || nameLower.hasPrefix("wdg") {
                out.append("【需核对·机型确认】当前使用机型为 \(i.machineDisplayName)（modelIsUncertain=\(i.modelIsUncertain)，广播名「\(i.deviceName)」为 WDG 通用名或自动推测）。如果这台机器实际是 LITA BA，却停在 DATA-S 模式，会完全不出水！请手动点选一次 LITA BA 后再试。")
            }
        } else if i.modelIsUncertain {
            out.append("【提示·机型推测】当前 LITA 子型号由 App 推测（modelIsUncertain=true，机型 \(i.machineDisplayName)，广播名「\(i.deviceName)」）。请确认与机身铭牌型号一致（BA 双泵 / BR 单泵 / LA 双泵热水 / LR 单泵热水），错选 BA/BR 不会直接不出水，但会变流能力不符。")
        }
        // 2. reg 15 卡在自由模式
        if let r15 = i.reg15, r15 >= 4 {
            out.append("【高概率·reg15 卡在自由模式】实时回读机身 reg 15 = \(r15)（自由模式准备态，非普通 0）。此时普通曲线 150 与部分机型的启动会被忽略，甚至机身物理 M 键也像失灵。建议断电重启机身 30 秒（或用 App 的自由模式恢复流程清回 0）后再试曲线启动。")
        }
        // 3. 报警（注意 LITA 按启动键可能清掉报警，所以既看实时 1406 也看失败快照里的报警记录）
        if let al = i.alarm1406, al != 0 {
            out.append("【高概率·机身当前报警】1406 报警寄存器实时回读 = \(al)（非 0）。LITA 有故障报警时按下启动常常只是「清除故障」，并不会出水！先按机身按键/断电处理缺水 E1、加热超时 E2 等报警。")
        }
        if i.lastStartSummary.contains("报警") || i.lastStartSummary.contains("报1406") {
            out.append("【重要·启动瞬间存在报警记录】历史启动快照/错误里出现了报警字样：\(i.lastStartSummary.prefix(160))。LITA 报缺水/故障时按启动只清故障不出水（客户会描述为「点了没反应、不出水」）。")
        }
        // 4. 锅炉/水温门禁
        if !i.boilerEnabled {
            out.append("【高概率·冲泡锅炉未开启】配置中冲泡锅炉开关为关闭（brewBoilerEnabled=false），冷萃保护会拦截开泵（DATA-S reg6）。LITA 不映射 reg6/7，若此为 LITA 请检查机型是否错配。")
        }
        if i.brewTempC > 0.5 {
            let diff = Double(i.brewTargetC) - i.brewTempC
            if diff >= 5.0 && (i.lastStartSummary.contains("温度") || i.lastStartSummary.contains("预热") || diff >= 10.0) {
                out.append("【中概率·水温未达启动门禁】当前冲泡水温 \(fmt1(i.brewTempC))°C，目标 \(i.brewTargetC)°C（差 \(fmt1(diff))°C）。若 App 或机身有温度容差门禁，未达标前开泵会被拦截或一直等待预热（看启动记录是否卡在等待水温超时）。")
            }
        }
        if let f = i.firmware {
            let fmtDesc = i.effectiveFormatDesc.isEmpty ? "未知" : i.effectiveFormatDesc
            if i.isLitaModel {
                var litaNote = "【固件与曲线格式确认】LITA 固件 fw = \(f)，生效格式 = \(fmtDesc)。LITA 全系（含 22419）固定使用经典 Legacy 段表格式，显示「经典格式」是正常的（名称里的 <18706 只是历史命名，LITA 不走 Packed 格式）。"
                if f == 22419 {
                    litaNote += " 该机为已实测固件 fw22419：重点看诊断中 ①reg15 是否残留 ≥4；②150 脉冲后钟是否只走约 0.2s 就冻结（长按去抖特征）；③启动瞬间是否触发缺水/故障报警清除而不出水。"
                }
                out.append(litaNote)
            } else {
                if f >= 18706 && fmtDesc.contains("经典") {
                    out.append("【中概率·DATA-S 曲线格式被手动改错】DATA-S 固件 fw = \(f)（>=18706 应走新版压缩 Packed 格式），当前生效格式为「\(fmtDesc)」。请在设置里把「曲线协议格式覆盖」改回「自动」。")
                } else if f < 18706 && fmtDesc.contains("压缩") {
                    out.append("【中概率·DATA-S 曲线格式被手动改错】DATA-S 旧固件 fw = \(f)（<18706 应走经典 Legacy 格式），当前生效格式为「\(fmtDesc)」。请在设置里把「曲线协议格式覆盖」改回「自动」。")
                } else {
                    out.append("【固件信息】机身固件 fw = \(f)，当前曲线格式 = \(fmtDesc)（与 DATA-S 固件段匹配）。")
                }
            }
        }
        // 5. 脉冲已发出但未起泵 / 收到回执但钟不走
        let last = i.lastStartSummary
        if last.contains("p150") || last.contains("p157") || last.contains("154") || last.contains("脉冲") {
            let pk = parsePeakPressure(last) ?? 0
            if pk < 0.5 {
                out.append("【高概率·触发脉冲已发但机身未起泵】脉冲指令已收到机身回执，但压力峰值仅 \(fmt1(pk)) bar（钟与压力几乎没动）。按概率排查：①段表激活目标为 0（看快照末尾「头[...]」里水量/重量目标字段是否为 0，以及格式是否与固件匹配）；②150/157 脉冲宽度不在该固件去抖窗口（看快照里 hold/total ms，total 落在长按窗会导致松手 0.2s 内自停）；③reg15 / 1465 模式位未在正确状态（看快照 r15 与 m1465）；④机器水路/拨杆/智能拨环在物理上未处于萃取位。")
            } else {
                out.append("【线索·曾短暂建压后未持续】记录到压力峰值 \(fmt1(pk)) bar，说明泵曾动作。若是「出一两秒就停」，重点看下方遥测时间线：是否报 1406 故障、是否触发目标液重/水量自动停萃、或长按去抖导致脉冲松手即停。")
            }
        }
        // 6. Modbus 超时/通信异常
        if last.localizedCaseInsensitiveContains("超时") || last.localizedCaseInsensitiveContains("timeout") || last.contains("异常帧") {
            out.append("【高概率·Modbus 通信无回执/异常帧】最近一次失败记录包含超时或协议异常。请直接看下方「Modbus 关键收发追踪」的最后 5~15 行：最后一笔 `TX →` 后面如果跟着 `TIMEOUT/FAIL` 而没有对应 `RX ←`，那一帧的 FC/地址就是机身没回应的指令（常见于该固件不支持该寄存器、FC10 写入过长被固件拒收、或脉冲期间被后台轮询干扰）。")
        }
        // 7. M 档时间上限（仅对机身 M 键 / 154 原生手动泵生效）
        if let r17 = i.mTimeReg17, r17 >= 0 && r17 < 20 {
            out.append("【补充·机身 M 档时间上限偏小】reg 17 = \(r17)（单位 0.1 秒，约 \(fmt1(Double(r17)/10.0)) 秒），reg 19 = \(i.mPressReg19.map(String.init) ?? "?")。如果客户按的是机身物理 M 键或 App 原生 M 档 154，开泵到点会自动停，看起来像「点一下不出水/只动一下」。注：OpenDATA 内手动定压已改用曲线 150 不受 reg17 限制。")
        }
        if i.uploadSummary.contains("验证失败") || i.uploadSummary.contains("不一致") {
            out.append("【线索·最近一次曲线上传校验未过】上传摘要：\(i.uploadSummary)。写进去的曲线若未通过逐字读回验证，机身可能没拿到有效表头/段表，150 触发后自然不动作。")
        }
        if i.lastStartSummary.isEmpty {
            out.append("【操作提示·当前没有历史失败启动记录】本次导出只包含静态状态与通信日志。请让客户保持连接：①到萃取台点开始萃取复现「不出水」；②等出现失败提示（或等约 15 秒）后；③再回到本页点「导出不抽水诊断」。这样文件第 4/5/7 节才会包含开泵瞬间的脉冲回执与寄存器快照。")
        }
        return out
    }
}

/// Modbus RTU 帧文字摘要（用于环形收发追踪，长度短、一眼看出功能码/地址/参数）。
public enum ModbusFrameSummary {
    public static func describe(_ data: Data) -> String {
        let bytes = [UInt8](data)
        let hexAll = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        guard bytes.count >= 4 else { return "短帧 len=\(bytes.count) [\(hexAll)]" }
        let fc = Int(bytes[1])
        let addr = Int(bytes[2]) << 8 | Int(bytes[3])
        var argStr = ""
        if (fc == 0x05 || fc == 0x06) && bytes.count >= 6 {
            let val = Int(bytes[4]) << 8 | Int(bytes[5])
            argStr = fc == 0x05 ? (val == 0xFF00 ? "ON" : (val == 0 ? "OFF" : "val=\(val)")) : "val=\(val)"
        } else if fc == 0x03 || fc == 0x01 {
            if bytes.count >= 6 {
                let cnt = Int(bytes[4]) << 8 | Int(bytes[5])
                argStr = "count=\(cnt)"
            }
        } else if fc == 0x10 {
            if bytes.count >= 7 {
                let cnt = Int(bytes[4]) << 8 | Int(bytes[5])
                argStr = "writeCount=\(cnt)"
            } else {
                argStr = "FC10-echo/resp"
            }
        } else {
            argStr = "echo/data len=\(bytes.count)"
        }
        // 异常响应：功能码最高位为 1（如 0x85/0x83/0x90）
        if (fc & 0x80) != 0 && bytes.count >= 5 {
            return "EXCEPTION fc=\(String(format: "0x%02X", fc)) errCode=\(bytes[2]) | [\(hexAll)]"
        }
        return "FC=\(fc) addr=\(addr) \(argStr) | [\(hexAll.count > 140 ? String(hexAll.prefix(140)) + "…" : hexAll)]"
    }

    /// 是否属于后台高频遥测轮询读（FC03 且起始地址在遥测区 1400..1424、读长度为 20 或 22 字）。
    /// 注意：启动握手对 1404 读 8 字的轻量探针（count=8）必须保留追踪！
    public static func isBackgroundTelemetryPoll(_ data: Data) -> Bool {
        let b = [UInt8](data)
        guard b.count >= 6, b[1] == 0x03 else { return false }
        let addr = Int(b[2]) << 8 | Int(b[3])
        let cnt = Int(b[4]) << 8 | Int(b[5])
        return (1400...1424).contains(addr) && (cnt == 20 || cnt == 22)
    }
}

/// 线程安全纯内存 Modbus 收发环形缓冲（不在通信线程做磁盘 IO / 网络请求）。
public final class ModbusTraceRing: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var items: [String] = []
    private let formatter: DateFormatter

    public init(capacity: Int = 400) {
        self.capacity = max(20, capacity)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        self.formatter = f
    }

    public func add(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        items.append("\(formatter.string(from: Date())) \(text)")
        if items.count > capacity {
            items.removeFirst(items.count - capacity)
        }
    }

    public func lines() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

public struct StartAttemptRecord: Codable, Equatable, Sendable {
    public var timeISO: String
    public var entry: String
    public var profileSummary: String
    public var ok: Bool
    public var detail: String
    public init(timeISO: String, entry: String, profileSummary: String, ok: Bool, detail: String) {
        self.timeISO = timeISO; self.entry = entry; self.profileSummary = profileSummary; self.ok = ok; self.detail = detail
    }
}

public enum StartAttemptStore {
    public static let key = "opendata.nobrew.startAttempts.v1"

    public static func load() -> [StartAttemptRecord] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let arr = try? JSONDecoder().decode([StartAttemptRecord].self, from: d) else { return [] }
        return arr
    }

    public static func append(_ record: StartAttemptRecord) {
        var arr = load()
        arr.append(record)
        if arr.count > 10 { arr.removeFirst(arr.count - 10) }
        if let d = try? JSONEncoder().encode(arr) {
            UserDefaults.standard.set(d, forKey: key)
        }
    }
}
