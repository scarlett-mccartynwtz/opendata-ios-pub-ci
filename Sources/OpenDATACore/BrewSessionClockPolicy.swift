import Foundation

/// 萃取计时与曲线时间轴的统一时钟策略（纯逻辑，可单测）。
///
/// 设计目标（修复「萃取时间乱跳」）：
/// - 计时读数与 `liveCurveSamples` 的 `BrewSample.time` 使用同一个 `trackerStart` 零点：
///   运行中 = `now - sessionStart`；停止后冻结在最后一个样本的 `time`（即曲线右边缘位置），绝不回跳到机身 `shotTimeS` 寄存器。
/// - 机器运行状态位短暂跳变 / 切变压变流停泵停顿（< 5 秒）不拆杯、不重置 `trackerStart`、不清曲线样本。
/// - 连续非萃取超过宽限拍数（默认 25 拍 × 0.2s = 5s）才归档结束 tracker 会话；显式开新杯通过 `forceFreshStart` 立即另起新会话。
public enum BrewSessionClockPolicy {
    public static let nonBrewGraceTicks: Int = 25
    /// 非过渡态持续非萃取达到该拍数（8 拍 × 0.2s = 1.6s）后再次进入萃取，判定为停泵后重新按机身键开新杯。
    /// 切变压/变流过渡期由 isTransitioning 兜底不拆杯；Modbus 单拍/数拍状态位抖动不足 8 拍不误拆。
    public static let restartSplitNonBrewTicks: Int = 8

    public static func shouldSplitForNonBrewGap(nonBrewTicks: Int, isTransitioning: Bool) -> Bool {
        !isTransitioning && nonBrewTicks >= restartSplitNonBrewTicks
    }

    public static func shouldStartNewSession(inBrewMode: Bool,
                                             trackerActive: Bool,
                                             forceFreshStart: Bool) -> Bool {
        inBrewMode && (!trackerActive || forceFreshStart)
    }

    public static func nextNonBrewTicks(current: Int, isTransitioning: Bool) -> Int {
        isTransitioning ? 0 : max(0, current) + 1
    }

    public static func shouldArchiveOnNonBrew(nonBrewTicks: Int, isTransitioning: Bool) -> Bool {
        !isTransitioning && nonBrewTicks >= nonBrewGraceTicks
    }

    public static func displayElapsed(now: Date,
                                      sessionStart: Date?,
                                      lastSampleTime: Double,
                                      isLive: Bool,
                                      fallback: Double) -> Double {
        if isLive, let s = sessionStart, s.timeIntervalSince1970 > 0 {
            return max(0, now.timeIntervalSince(s))
        }
        if lastSampleTime.isFinite && lastSampleTime > 0 {
            return lastSampleTime
        }
        return max(0, fallback.isFinite ? fallback : 0)
    }
}
