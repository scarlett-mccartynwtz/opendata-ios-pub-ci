import Foundation

/// 外部输入（AI / MCP JSON、文本或寄存器解析字典）安全转换与校验工具。
/// 防止 NaN / ±Infinity / 1e300 在 `Int(Double)` 转换时触发运行时 trap，或绕过 `<`/`>` 比较。
public enum InputSafety {
    public static let maxSafeExactIntDouble: Double = 9_007_199_254_740_991 // 2^53 - 1

    /// 仅接受有限 Double，非有限回退 def。
    public static func finiteDouble(_ value: Double?, default def: Double) -> Double {
        guard let v = value, v.isFinite else { return def.isFinite ? def : 0 }
        return v
    }

    /// 从 Any / NSNumber / String 读取有限 Double（字符串 "nan"/"inf" 也拒绝）。
    public static func finiteDouble(from any: Any?, default def: Double) -> Double {
        if let n = any as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return def }
        if let d = any as? Double { return d.isFinite ? d : def }
        if let n = any as? NSNumber {
            let d = n.doubleValue
            return d.isFinite ? d : def
        }
        if let s = any as? String, let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite { return d }
        return def
    }

    /// 防崩溃整数转换：夹在 ±2^53 精确整数范围内再取 Int，绝不溢出 trap；非有限回退 def。
    public static func safeInt(_ value: Double?, default def: Int = 0) -> Int {
        guard let v = value, v.isFinite else { return def }
        let r = min(max(v.rounded(), -maxSafeExactIntDouble), maxSafeExactIntDouble)
        return Int(r)
    }

    /// 先按业务区间 [lo, hi] 收敛再转 Int（lo/hi 本身在 Int 精确范围内时绝不 trap）。
    public static func safeInt(_ value: Double?, default def: Int, min lo: Int, max hi: Int) -> Int {
        guard lo <= hi else { return lo }
        guard let v = value, v.isFinite else { return Swift.min(Swift.max(def, lo), hi) }
        if v <= Double(lo) { return lo }
        if v >= Double(hi) { return hi }
        let i = Int(v.rounded())
        return Swift.min(Swift.max(i, lo), hi)
    }

    public static func safeInt(from any: Any?, default def: Int, min lo: Int, max hi: Int) -> Int {
        if let n = any as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return Swift.min(Swift.max(def, lo), hi) }
        if let i = any as? Int {
            if i <= lo { return lo }
            if i >= hi { return hi }
            return i
        }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return Swift.min(Swift.max(def, lo), hi) }
            return safeInt(n.doubleValue, default: def, min: lo, max: hi)
        }
        if let d = any as? Double { return safeInt(d, default: def, min: lo, max: hi) }
        if let s = any as? String { return safeInt(Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), default: def, min: lo, max: hi) }
        return Swift.min(Swift.max(def, lo), hi)
    }

    /// 恒定时间 Token 比较（长度差异与字节差异合并进同一 diff 标志，不提前短路）。
    public static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        var diff: UInt = UInt(ab.count ^ bb.count)
        let n = Swift.max(ab.count, bb.count)
        guard n > 0 else { return true }
        for i in 0..<n {
            let x: UInt = i < ab.count ? UInt(ab[i]) : 0
            let y: UInt = i < bb.count ? UInt(bb[i]) : 0
            diff |= (x ^ y)
        }
        return diff == 0
    }
}
