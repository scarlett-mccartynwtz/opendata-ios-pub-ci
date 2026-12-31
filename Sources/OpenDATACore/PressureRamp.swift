import Foundation

public enum PressureRampPhase: String, Codable, Sendable {
    case off
    case armed
    case ramping
    case holding

    public var isActive: Bool { self == .ramping || self == .holding }
}

public struct PressureRampConfig: Equatable, Codable, Sendable {
    public var startBar: Double
    public var targetBar: Double
    public var durationSec: Double

    public init(startBar: Double = 1.0, targetBar: Double = 9.0, durationSec: Double = 5.0) {
        self.startBar = startBar
        self.targetBar = targetBar
        self.durationSec = durationSec
    }

    public static let minBar: Double = 0.0
    public static let maxBar: Double = 12.0
    public static let minDurationSec: Double = 1.0
    /// LITA 自由模式机身 60 秒会自动结束，留出安全余量取上限 50 秒
    public static let maxDurationSec: Double = 50.0

    public static var preset5s: PressureRampConfig { PressureRampConfig(startBar: 1.0, targetBar: 9.0, durationSec: 5.0) }
    public static var preset10s: PressureRampConfig { PressureRampConfig(startBar: 1.0, targetBar: 9.0, durationSec: 10.0) }
    public static var presetDown8s: PressureRampConfig { PressureRampConfig(startBar: 9.0, targetBar: 4.0, durationSec: 8.0) }
    public static var presetPreinfusion10s: PressureRampConfig { PressureRampConfig(startBar: 0.0, targetBar: 6.0, durationSec: 10.0) }

    public var isRising: Bool { targetBar >= startBar }
    public var directionLabel: String { isRising ? "升压" : "降压" }

    public func normalized(maxPressureBar: Double = maxBar) -> PressureRampConfig {
        let ceiling = min(Self.maxBar, max(Self.minBar, maxPressureBar.isFinite ? maxPressureBar : Self.maxBar))
        let s = Self.round1(min(ceiling, max(Self.minBar, startBar.isFinite ? startBar : 0)))
        let t = Self.round1(min(ceiling, max(Self.minBar, targetBar.isFinite ? targetBar : 9)))
        let dRaw = durationSec.isFinite ? durationSec : 5
        let dClamped = min(Self.maxDurationSec, max(Self.minDurationSec, dRaw))
        let d = (dClamped * 2.0).rounded() / 2.0
        return PressureRampConfig(startBar: s, targetBar: t, durationSec: min(Self.maxDurationSec, max(Self.minDurationSec, d)))
    }

    public func progress(at elapsed: TimeInterval) -> Double {
        guard durationSec > 0, elapsed.isFinite else { return 1 }
        return min(1.0, max(0.0, elapsed / durationSec))
    }

    public func targetBar(at elapsed: TimeInterval) -> Double {
        let p = progress(at: elapsed)
        return startBar + (targetBar - startBar) * p
    }

    public var durationText: String {
        abs(durationSec - durationSec.rounded()) < 0.001 ? String(Int(durationSec.rounded())) : String(format: "%.1f", durationSec)
    }

    public var summaryText: String {
        String(format: "%.1f→%.1f bar · %@秒", startBar, targetBar, durationText)
    }

    public var shortSummaryText: String {
        String(format: "%.1f→%.1f · %@s", startBar, targetBar, durationText)
    }

    private static func round1(_ v: Double) -> Double { (v * 10.0).rounded() / 10.0 }
}
