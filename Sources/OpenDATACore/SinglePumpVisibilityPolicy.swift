import Foundation

/// 单泵机型（如 LITA BR）界面收敛纯逻辑：连接/选中单泵时不显示变流控制入口，曲线界面只留压力（变压）。
/// 重要约束：绝不原地改写用户持久化曲线库，只过滤「界面展示列表」与归一化「正在编辑的草稿副本」；
/// 切回双泵（DATA-S / LITA BA）后用户原有的变流曲线完整保留、自动恢复显示。
public enum SinglePumpVisibilityPolicy {
    /// 是否为纯压力主控曲线（无流量主控段、非流量录制手滑轨迹、非机器变流 SEQ）。
    /// 与 LITA BR 的 capabilities.profileBlocker == nil 判定完全等价。
    public static func isPressureOnlyProfile(_ p: BrewProfile) -> Bool {
        if p.usesRecordingCurve, let rec = p.recording, rec.mode == .flow {
            return false
        }
        if p.isPourOverSeq == true, (p.pourOverMode ?? "machine") == "machine" {
            return false
        }
        if p.stages.contains(where: { $0.priority == .flow }) {
            return false
        }
        return true
    }

    /// 界面可选/可见曲线列表：支持变流时原样返回；不支持变流时只返回纯压力曲线。
    public static func visibleProfiles(_ all: [BrewProfile], supportsFlowControl: Bool) -> [BrewProfile] {
        guard !supportsFlowControl else { return all }
        return all.filter { isPressureOnlyProfile($0) }
    }

    /// 归一化编辑草稿副本为纯压力曲线：
    /// - 所有段 priority = .pressure，flow = 0（同时清除限流副目标，只留变压）；
    /// - 原本为压力主控且数值有效的压力值保持不变；流量主控段或无效压力值给温和默认 6.0 bar，上限夹到 10.5 bar；
    /// - 流量手滑录制轨迹移除（压力手滑轨迹保留）；机器变流 SEQ 草稿转为手动壶冲引导（guide）。
    public static func pressureOnlyDraft(_ source: BrewProfile) -> BrewProfile {
        var copy = source
        if copy.usesRecordingCurve, let rec = copy.recording, rec.mode == .flow {
            copy.recording = nil
        }
        for i in copy.stages.indices {
            let wasFlow = copy.stages[i].priority == .flow
            copy.stages[i].priority = .pressure
            var pVal = copy.stages[i].pressure
            if !pVal.isFinite || pVal < 0.1 {
                pVal = wasFlow ? 6.0 : 3.0
            }
            copy.stages[i].pressure = min(10.5, max(0.5, pVal))
            copy.stages[i].flow = 0
        }
        if copy.isPourOverSeq == true, (copy.pourOverMode ?? "machine") == "machine" {
            copy.pourOverMode = "guide"
        }
        // 高级（液重优先）曲线：单泵机型把恒流段折算为恒压 6.0 bar，并重新编译阶段保持与 advanced 数据一致
        if let adv = copy.advanced, adv.hasFlow {
            let converted = AdvancedCurveSpec(stages: adv.stages.map { st in
                var s = st
                if s.action == .flow {
                    s.action = .pressureConst
                    s.targetTenths = 60
                }
                return s
            })
            var rewritten = copy
            converted.apply(to: &rewritten)
            copy = rewritten
        }
        return copy
    }
}
