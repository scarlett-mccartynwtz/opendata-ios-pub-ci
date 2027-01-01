import Foundation

public struct BeanBrewTargetResolution: Equatable, Sendable {
    public let beanID: String
    public let fromDefault: Bool
    public let label: String
    public let source: LedgerSource

    public init(beanID: String, fromDefault: Bool, label: String, source: LedgerSource) {
        self.beanID = beanID
        self.fromDefault = fromDefault
        self.label = label
        self.source = source
    }
}

/// 豆仓「用这颗豆萃取 → 自动按本杯粉量扣减这颗豆余量」联动策略（纯逻辑，双端对齐）。
/// 解决旧逻辑按名称猜豆导致重名扣错/空名漏扣、手动提前停杯漏扣、余量不足台账对不上余额的问题。
public enum BeanBrewLinkage {

    /// 目标豆优先级：1) 开萃会话锁定的豆 ID  2) 当前 activeBeanID  3) 未跳过的默认豆 ID  4) 豆仓唯一同名豆（重名绝不猜，防扣错批次）。
    public static func resolveTargetBean(
        lockedBeanID: String,
        activeBeanID: String,
        defaultBeanID: String,
        skipDefault: Bool,
        shotBeanName: String,
        beans: [(id: String, name: String)]
    ) -> BeanBrewTargetResolution? {
        let validIDs = Set(beans.map { $0.id })
        if !lockedBeanID.isEmpty && validIDs.contains(lockedBeanID) {
            let fromDef = !defaultBeanID.isEmpty && lockedBeanID == defaultBeanID && lockedBeanID != activeBeanID
            return BeanBrewTargetResolution(
                beanID: lockedBeanID,
                fromDefault: fromDef,
                label: fromDef ? "默认豆" : "本杯用豆",
                source: fromDef ? .defaultBean : .manualBean
            )
        }

        let res = DefaultBeanPolicy.resolve(
            activeID: activeBeanID,
            defaultID: defaultBeanID,
            skipDefaultNextShot: skipDefault,
            validIDs: validIDs
        )
        if !res.beanID.isEmpty {
            return BeanBrewTargetResolution(
                beanID: res.beanID,
                fromDefault: res.fromDefault,
                label: res.label,
                source: res.fromDefault ? .defaultBean : .manualBean
            )
        }

        let clean = shotBeanName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            let matches = beans.filter { $0.name == clean }
            if matches.count == 1, let only = matches.first {
                return BeanBrewTargetResolution(beanID: only.id, fromDefault: false, label: "记录同名豆", source: .manualBean)
            }
        }
        return nil
    }

    /// 是否真实消耗了咖啡粉（排除演示与冲洗/清洗/清洁/放水；正常出杯含手动提前停，只要建压出液即算消耗）。
    public static func shouldDeductForBrew(
        profileName: String,
        durationS: Double,
        peakPressureBar: Double,
        netYieldG: Double,
        hasScaleSignal: Bool,
        isPourOver: Bool,
        isMock: Bool
    ) -> Bool {
        if isMock { return false }
        for word in ["冲洗", "清洗", "清洁", "洗冲", "冲水", "放水"] where profileName.contains(word) {
            return false
        }
        if isPourOver {
            if hasScaleSignal { return durationS >= 15 && netYieldG >= 25 }
            return durationS >= 25
        }
        if durationS < 6 || peakPressureBar < 1.5 { return false }
        if hasScaleSignal && netYieldG < 5.0 { return false }
        return true
    }

    /// 计算应扣克数：优先本杯设定粉量（brewDoseG），其次记录粉量（shotDoseG），再其次该豆默认粉量（beanDoseG）。
    /// actualGrams 以当前余量封顶，确保台账 delta 与豆仓余额变动严格一致，不会把余量扣成负数后仍记全额。
    public static func resolveDeductGrams(
        brewDoseG: Double,
        shotDoseG: Double,
        beanDoseG: Double,
        remainingGrams: Double
    ) -> (targetGrams: Double, actualGrams: Double) {
        let candidates = [brewDoseG, shotDoseG, beanDoseG, 18.0]
        let raw = candidates.first(where: { $0 >= 3.0 && $0 <= 80.0 }) ?? 18.0
        let target = (raw * 10).rounded() / 10
        let rem = max(0, remainingGrams)
        let actual = (min(target, rem) * 10).rounded() / 10
        return (target, actual > 0.04 ? actual : 0)
    }
}
