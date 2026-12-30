import Foundation

public struct BeanBatch: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var roaster: String
    public var origin: String
    public var process: String
    public var variety: String
    public var roastLevel: String
    public var brewStyle: String
    public var roastDate: Date?
    public var purchaseDate: Date?
    public var restTargetDays: Int
    public var remainingGrams: Double
    public var doseGrams: Double
    public var price: Double?
    public var flavorNotes: String
    public var grindNote: String
    public var isPinned: Bool
    public var createdAt: Date
    /// 豆子绑定的默认曲线 UUID 字符串（选豆后自动带出该曲线，nil 表示未绑定）。
    public var defaultCurveIdString: String?

    public init(id: UUID = UUID(), name: String, roaster: String = "", origin: String = "", process: String = "",
                variety: String = "", roastLevel: String = "浅烘", brewStyle: String = "意式",
                roastDate: Date? = nil, purchaseDate: Date? = nil, restTargetDays: Int = 7,
                remainingGrams: Double = 200, doseGrams: Double = 18, price: Double? = nil,
                flavorNotes: String = "", grindNote: String = "", isPinned: Bool = false, createdAt: Date = Date(),
                defaultCurveIdString: String? = nil) {
        self.id = id
        self.name = name
        self.roaster = roaster
        self.origin = origin
        self.process = process
        self.variety = variety
        self.roastLevel = roastLevel
        self.brewStyle = brewStyle
        self.roastDate = roastDate
        self.purchaseDate = purchaseDate
        self.restTargetDays = restTargetDays
        self.remainingGrams = remainingGrams
        self.doseGrams = doseGrams
        self.price = price
        self.flavorNotes = flavorNotes
        self.grindNote = grindNote
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.defaultCurveIdString = defaultCurveIdString
    }

    public func restDays(now: Date = Date()) -> Int? {
        guard let roastDate else { return nil }
        let sec = now.timeIntervalSince(roastDate)
        return max(0, Int(floor(sec / 86400)))
    }

    public func restStatusText(now: Date = Date()) -> String {
        guard let d = restDays(now: now) else { return "未填烘焙日" }
        return d < restTargetDays ? "养豆第 \(d) 天" : "赏味第 \(d - restTargetDays + 1) 天"
    }

    public func consuming(_ grams: Double) -> BeanBatch {
        var copy = self
        copy.remainingGrams = max(0, remainingGrams - max(0, grams))
        return copy
    }
}

public struct BeanLedgerEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var batchId: UUID
    public var batchName: String
    public var kind: String
    public var deltaGrams: Double
    public var note: String
    public var date: Date
    /// 台账来源归因（LedgerSource raw），nil 为历史旧记录。
    public var source: String?

    public init(id: UUID = UUID(), batchId: UUID, batchName: String, kind: String, deltaGrams: Double,
                note: String = "", date: Date = Date(), source: String? = nil) {
        self.id = id
        self.batchId = batchId
        self.batchName = batchName
        self.kind = kind
        self.deltaGrams = deltaGrams
        self.note = note
        self.date = date
        self.source = source
    }
}
