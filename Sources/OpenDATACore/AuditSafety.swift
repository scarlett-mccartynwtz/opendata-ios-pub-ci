import Foundation

/// 审查修复纯逻辑（下沉 Core 便于单测直接覆盖）：
/// 收件箱去重限容、部分字段合并、覆盖确认与损坏文件隔离命名。
public enum AuditSafety {
    public static let proposalInboxLimit = 50

    /// 插入新提案：同 key 旧提案去重（新提案置顶），总长度不超过 limit（下限 1）。
    public static func boundedProposalInbox<T>(_ existing: [T], inserting item: T, key: (T) -> String, limit: Int = proposalInboxLimit) -> [T] {
        let cap = Swift.max(1, limit)
        let k = key(item)
        var result: [T] = [item]
        for old in existing where key(old) != k {
            if result.count >= cap { break }
            result.append(old)
        }
        return result
    }

    /// 仅合并调用方显式提供的键，未提供字段保持原值（修复 upsert 用默认值抹掉未传字段）。
    public static func mergeProvidedFields<V>(_ base: [String: V], overrides: [String: V]) -> [String: V] {
        base.merging(overrides) { _, new in new }
    }

    /// 持久化解码失败时的隔离文件名（保留原文件字节，绝不被下一次默认值保存静默覆盖）。
    public static func quarantinedFilename(original: String, timestamp: Int) -> String {
        "\(original).corrupt-\(timestamp)"
    }
}
