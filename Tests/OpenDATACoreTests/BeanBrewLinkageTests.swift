import XCTest
@testable import OpenDATACore

final class BeanBrewLinkageTests: XCTestCase {

    private let beans: [(id: String, name: String)] = [
        ("b1", "耶加雪菲 科契尔"),
        ("b2", "耶加雪菲 科契尔"), // 同名不同批次
        ("b3", "巴西 喜拉多"),
        ("def", "哥伦比亚 瑰夏")
    ]

    func testLockedBeanIDBeatsDuplicateName() {
        // 用户点了 b2 去萃取，即使 b1 排在前面或 shotBeanName 相同，也必须锁定扣 b2
        let r = BeanBrewLinkage.resolveTargetBean(
            lockedBeanID: "b2", activeBeanID: "b1", defaultBeanID: "def",
            skipDefault: false, shotBeanName: "耶加雪菲 科契尔", beans: beans
        )
        XCTAssertEqual(r?.beanID, "b2")
        XCTAssertEqual(r?.source, .manualBean)
        XCTAssertFalse(r?.fromDefault ?? true)
    }

    func testActiveAndDefaultBeanFallback() {
        let active = BeanBrewLinkage.resolveTargetBean(
            lockedBeanID: "", activeBeanID: "b3", defaultBeanID: "def",
            skipDefault: false, shotBeanName: "", beans: beans
        )
        XCTAssertEqual(active?.beanID, "b3")

        let def = BeanBrewLinkage.resolveTargetBean(
            lockedBeanID: "", activeBeanID: "", defaultBeanID: "def",
            skipDefault: false, shotBeanName: "", beans: beans
        )
        XCTAssertEqual(def?.beanID, "def")
        XCTAssertEqual(def?.source, .defaultBean)
        XCTAssertTrue(def?.fromDefault ?? false)
    }

    func testDuplicateNameWithoutBindingDoesNotGuess() {
        // 未绑定豆且豆仓有两包同名豆：宁可不扣也不乱扣批次
        let ambiguous = BeanBrewLinkage.resolveTargetBean(
            lockedBeanID: "", activeBeanID: "", defaultBeanID: "",
            skipDefault: false, shotBeanName: "耶加雪菲 科契尔", beans: beans
        )
        XCTAssertNil(ambiguous)

        // 唯一同名豆可以兜底
        let unique = BeanBrewLinkage.resolveTargetBean(
            lockedBeanID: "", activeBeanID: "", defaultBeanID: "",
            skipDefault: false, shotBeanName: "巴西 喜拉多", beans: beans
        )
        XCTAssertEqual(unique?.beanID, "b3")
    }

    func testBrewConsumptionConditionCatchesRealBrewAndRejectsFlush() {
        // 正常意式 25s / 9bar / 36g 液重 -> 扣
        XCTAssertTrue(BeanBrewLinkage.shouldDeductForBrew(profileName: "浅烘 SOE", durationS: 25, peakPressureBar: 9, netYieldG: 36, hasScaleSignal: true, isPourOver: false, isMock: false))
        // 手动提前停在 12s / 5.5bar / 22g（旧逻辑可能因其它阈值漏扣）-> 扣
        XCTAssertTrue(BeanBrewLinkage.shouldDeductForBrew(profileName: "手动定压（中断）", durationS: 12, peakPressureBar: 5.5, netYieldG: 22, hasScaleSignal: true, isPourOver: false, isMock: false))
        // 无秤纯机器流量计但建压 20s -> 扣
        XCTAssertTrue(BeanBrewLinkage.shouldDeductForBrew(profileName: "变压浓缩", durationS: 20, peakPressureBar: 8.5, netYieldG: 0, hasScaleSignal: false, isPourOver: false, isMock: false))
        // 冲洗 20s 无压力 -> 不扣
        XCTAssertFalse(BeanBrewLinkage.shouldDeductForBrew(profileName: "自动冲洗冲水", durationS: 20, peakPressureBar: 0.9, netYieldG: 80, hasScaleSignal: true, isPourOver: false, isMock: false))
        // 名字没写冲洗但纯低压放水 -> 不扣
        XCTAssertFalse(BeanBrewLinkage.shouldDeductForBrew(profileName: "手动萃取", durationS: 30, peakPressureBar: 0.6, netYieldG: 120, hasScaleSignal: true, isPourOver: false, isMock: false))
        // 演示记录与幽灵 1s 误触 -> 不扣
        XCTAssertFalse(BeanBrewLinkage.shouldDeductForBrew(profileName: "演示", durationS: 30, peakPressureBar: 9, netYieldG: 36, hasScaleSignal: true, isPourOver: false, isMock: true))
        XCTAssertFalse(BeanBrewLinkage.shouldDeductForBrew(profileName: "点动", durationS: 2, peakPressureBar: 5, netYieldG: 3, hasScaleSignal: true, isPourOver: false, isMock: false))
    }

    func testDeductGramsAndPartialRemainingConsistency() {
        // 按本杯设定粉量（如用户把 18g 的豆调成 20g 粉碗，就扣 20g）
        let normal = BeanBrewLinkage.resolveDeductGrams(brewDoseG: 20, shotDoseG: 20, beanDoseG: 18, remainingGrams: 150)
        XCTAssertEqual(normal.targetGrams, 20, accuracy: 0.01)
        XCTAssertEqual(normal.actualGrams, 20, accuracy: 0.01)

        // 本杯粉量缺失时回落到豆子默认粉量
        let fallbackBean = BeanBrewLinkage.resolveDeductGrams(brewDoseG: 0, shotDoseG: 0, beanDoseG: 19, remainingGrams: 100)
        XCTAssertEqual(fallbackBean.actualGrams, 19, accuracy: 0.01)

        // 余量只剩 12g：实际只扣 12g 并清零，台账记 12g 而不是 18g
        let partial = BeanBrewLinkage.resolveDeductGrams(brewDoseG: 18, shotDoseG: 18, beanDoseG: 18, remainingGrams: 12)
        XCTAssertEqual(partial.targetGrams, 18, accuracy: 0.01)
        XCTAssertEqual(partial.actualGrams, 12, accuracy: 0.01)

        // 余量为 0：不再产生 0g 台账
        let empty = BeanBrewLinkage.resolveDeductGrams(brewDoseG: 18, shotDoseG: 18, beanDoseG: 18, remainingGrams: 0)
        XCTAssertEqual(empty.actualGrams, 0, accuracy: 0.001)
    }
}
