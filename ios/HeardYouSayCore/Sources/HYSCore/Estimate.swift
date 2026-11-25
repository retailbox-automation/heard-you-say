import Foundation

/// One finished sentence of the walkthrough, as text from on-device speech recognition.
/// The text stays on the phone; only checked lines ever leave it (see `CloudLine`).
public struct Sentence: Sendable, Equatable {
    public var id: String
    public var text: String
    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

/// One estimate line heard from the contractor.
public struct LineItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var item: String
    public var scope: String?
    public var qty: Double?
    public var unit: RateUnit
    /// Dollars; for a rate (ft, sq ft, each, hour) the price of one unit.
    public var price: Double
    public var includesMaterial: Bool?
    /// 0…1, computed by code from the guards; below `HYSConfig.cloudConfidenceThreshold` the sentence may go to the cloud.
    public var confidence: Double
    public var sentenceId: String
    /// The contractor confirmed this line on the homeowner's screen.
    public var checked: Bool

    public init(id: String = UUID().uuidString, item: String, scope: String?, qty: Double?, unit: RateUnit, price: Double,
                includesMaterial: Bool?, confidence: Double, sentenceId: String, checked: Bool = false) {
        self.id = id
        self.item = item
        self.scope = scope
        self.qty = qty
        self.unit = unit
        self.price = price
        self.includesMaterial = includesMaterial
        self.confidence = confidence
        self.sentenceId = sentenceId
        self.checked = checked
    }

    enum CodingKeys: String, CodingKey {
        case id, item, scope, qty, unit, price, confidence, checked
        case includesMaterial = "includes_material"
        case sentenceId = "sentence_id"
    }

    /// Line total in cents; nil for a rate whose quantity was not said.
    public var totalCents: Int64? {
        if unit == .lump { return Int64((price * 100).rounded()) }
        guard let qty else { return nil }
        return Int64((price * 100 * qty).rounded())
    }
}

/// A question the homeowner should ask while the contractor is still in the room.
public struct AskNow: Codable, Sendable, Equatable, Identifiable {
    public enum Reason: String, Codable, Sendable {
        case unclearPrice = "unclear_price"
        case implausiblePrice = "implausible_price"
        case priceNotHeard = "price_not_heard"
        case missingQuantity = "missing_quantity"
        case materialUnknown = "material_unknown"
        case notCovered = "not_covered"
        /// A price was heard but no item took it ("$8,500: what is it for?").
        case priceWithoutItem = "price_without_item"
        /// The cloud check read this sentence differently from the phone.
        case cloudDisagrees = "cloud_disagrees"
    }

    public var id: String
    public var item: String
    public var question: String
    public var reason: Reason
    public var suggestedPrice: Double?
    public var sentenceId: String?

    public init(id: String = UUID().uuidString, item: String, question: String, reason: Reason, suggestedPrice: Double? = nil, sentenceId: String? = nil) {
        self.id = id
        self.item = item
        self.question = question
        self.reason = reason
        self.suggestedPrice = suggestedPrice
        self.sentenceId = sentenceId
    }

    enum CodingKeys: String, CodingKey {
        case id, item, question, reason
        case suggestedPrice = "suggested_price"
        case sentenceId = "sentence_id"
    }

    public static func == (a: AskNow, b: AskNow) -> Bool {
        a.item == b.item && a.question == b.question && a.reason == b.reason && a.suggestedPrice == b.suggestedPrice && a.sentenceId == b.sentenceId
    }
}

/// What one sentence produced.
public enum Outcome: Sendable, Equatable {
    case line(LineItem)
    case ask(AskNow)
    /// The homeowner handles it or it is not in the price.
    case excluded(item: String, sentenceId: String)

    public static func == (a: Outcome, b: Outcome) -> Bool {
        switch (a, b) {
        case let (.line(x), .line(y)):
            var y2 = y
            y2.id = x.id
            return x == y2
        case let (.ask(x), .ask(y)): return x == y
        case let (.excluded(i1, s1), .excluded(i2, s2)): return i1 == i2 && s1 == s2
        default: return false
        }
    }
}

public struct EstimateTotals: Sendable, Equatable {
    public var totalCents: Int64
    public var lineCount: Int
    /// Rate lines whose quantity is unknown, so they are not in the total.
    public var unpricedCount: Int
    public init(totalCents: Int64, lineCount: Int, unpricedCount: Int) {
        self.totalCents = totalCents
        self.lineCount = lineCount
        self.unpricedCount = unpricedCount
    }
}

/// One contractor's walkthrough on the homeowner's phone.
public struct Estimate: Sendable, Equatable {
    public var label: String
    public var lines: [LineItem] = []
    public var asks: [AskNow] = []
    public var excluded: [String] = []

    public init(label: String) { self.label = label }

    public mutating func apply(_ outcomes: [Outcome]) {
        for o in outcomes {
            switch o {
            case let .line(l): lines.append(l)
            case let .ask(a): asks.append(a)
            case let .excluded(item, _): excluded.append(item)
            }
        }
    }

    public var totals: EstimateTotals {
        var cents: Int64 = 0
        var unpriced = 0
        for l in lines {
            if let t = l.totalCents { cents += t } else { unpriced += 1 }
        }
        return EstimateTotals(totalCents: cents, lineCount: lines.count, unpricedCount: unpriced)
    }

    /// Lines the contractor confirmed, stripped of anything that points back to what was said.
    public func cloudLines() -> [CloudLine] {
        lines.filter(\.checked).map(CloudLine.init)
    }

    public func cloudBid() -> CloudBid {
        let c = cloudLines()
        let open = openItems(besides: c)
        return CloudBid(label: label, lines: c, totalCents: c.compactMap(\.totalCents).reduce(0, +), open: open.isEmpty ? nil : open)
    }

    /// Questions that mean "the contractor named this work but gave no firm amount".
    static let notPricedReasons: Set<AskNow.Reason> = [.unclearPrice, .implausiblePrice, .priceNotHeard, .cloudDisagrees]

    /// Items named without a confirmed amount, and items the contractor said are not in his price: by name only, so
    /// the evening comparison can pair them instead of calling them "not mentioned". An excluded item stays excluded.
    func openItems(besides confirmed: [CloudLine]) -> [OpenItem] {
        let priced = Set(confirmed.map { norm($0.item) })
        var order: [String] = []
        var byKey: [String: OpenItem] = [:]
        func add(_ name: String, _ status: OpenItem.Status) {
            let key = norm(name)
            guard !key.isEmpty, !priced.contains(key) else { return }
            if byKey[key] != nil {
                if status == .excluded { byKey[key]?.status = .excluded }
                return
            }
            order.append(key)
            byKey[key] = OpenItem(id: "open-\(order.count)", item: name.trimmingCharacters(in: .whitespaces), status: status)
        }
        // A cloud question about a sentence that also gave a line is about that line, not another piece of work.
        let sentencesWithLines = Set(lines.map(\.sentenceId))
        for a in asks where Self.notPricedReasons.contains(a.reason) {
            if a.reason == .cloudDisagrees, let s = a.sentenceId, sentencesWithLines.contains(s) { continue }
            add(a.item, .notPriced)
        }
        for x in excluded { add(x, .excluded) }
        return order.compactMap { byKey[$0] }
    }
}

/// An item named without an amount (`not_priced`: asked, unclear, a range) or left out of the contractor's price
/// (`excluded`). Only the name leaves the phone.
public struct OpenItem: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable {
        case notPriced = "not_priced"
        case excluded
    }

    public var id: String
    public var item: String
    public var status: Status
}

/// The only shape a line has when it leaves the phone: no sentence text, no sentence id, no audio.
public struct CloudLine: Codable, Sendable, Equatable {
    public var id: String
    public var item: String
    public var scope: String?
    public var qty: Double?
    public var unit: RateUnit
    public var price: Double
    public var includesMaterial: Bool?
    public var totalCents: Int64?

    init(_ l: LineItem) {
        id = l.id
        item = l.item
        scope = l.scope
        qty = l.qty
        unit = l.unit
        price = l.price
        includesMaterial = l.includesMaterial
        totalCents = l.totalCents
    }

    enum CodingKeys: String, CodingKey {
        case id, item, scope, qty, unit, price
        case includesMaterial = "includes_material"
        case totalCents = "total_cents"
    }
}

public struct CloudBid: Codable, Sendable, Equatable {
    public var label: String
    public var lines: [CloudLine]
    public var totalCents: Int64
    /// Items named without an amount or excluded (nil when there are none).
    public var open: [OpenItem]?

    enum CodingKeys: String, CodingKey {
        case label, lines, open
        case totalCents = "total_cents"
    }
}

public enum Money {
    /// "$4,200", "$8.50", "$1,062.50": whole dollars without cents.
    public static func format(cents: Int64) -> String {
        let neg = cents < 0
        let a = abs(cents)
        let dollars = a / 100, rest = a % 100
        var digits = String(dollars)
        var grouped = ""
        while digits.count > 3 {
            grouped = "," + digits.suffix(3) + grouped
            digits.removeLast(3)
        }
        grouped = digits + grouped
        let s = rest == 0 ? "$\(grouped)" : String(format: "$%@.%02lld", grouped, rest)
        return neg ? "-" + s : s
    }

    public static func format(dollars: Double) -> String {
        guard dollars.isFinite, abs(dollars) < 1e12 else { return "—" }
        return format(cents: Int64((dollars * 100).rounded()))
    }
}
