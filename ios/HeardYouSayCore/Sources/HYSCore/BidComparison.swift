import Foundation

/// One match the cloud model proposed: which line of bid A goes with which line of bid B.
public struct BidPair: Codable, Sendable, Equatable {
    public var item: String?
    public var aId: String?
    public var bId: String?

    public init(item: String?, aId: String?, bId: String?) {
        self.item = item
        self.aId = aId
        self.bId = bId
    }

    enum CodingKeys: String, CodingKey {
        case item
        case aId = "a_id"
        case bId = "b_id"
    }
}

/// One row of the side-by-side table. Amounts are line totals in dollars, filled in by code.
public struct ComparisonRow: Codable, Sendable, Equatable {
    public var item: String
    public var bidA: Double?
    public var bidB: Double?
    /// "A" or "B": the contractor who did not name this work at all (named without an amount is not missing).
    public var missingIn: String?
    /// The contractor said it is not in his price (true or nil).
    public var excludedA: Bool?
    public var excludedB: Bool?

    public init(item: String, bidA: Double?, bidB: Double?, missingIn: String?, excludedA: Bool? = nil, excludedB: Bool? = nil) {
        self.item = item
        self.bidA = bidA
        self.bidB = bidB
        self.missingIn = missingIn
        self.excludedA = excludedA
        self.excludedB = excludedB
    }

    enum CodingKeys: String, CodingKey {
        case item
        case bidA = "bid_a"
        case bidB = "bid_b"
        case missingIn = "missing_in"
        case excludedA = "excluded_a"
        case excludedB = "excluded_b"
    }
}

public struct Comparison: Codable, Sendable, Equatable {
    public var labelA: String
    public var labelB: String
    public var rows: [ComparisonRow]
    /// Sum of priced lines; rate lines whose quantity was not said are not in it (see `unpricedA/B`).
    public var totalA: Double
    public var totalB: Double
    public var unpricedA: Int
    public var unpricedB: Int

    enum CodingKeys: String, CodingKey {
        case rows
        case labelA = "label_a"
        case labelB = "label_b"
        case totalA = "total_a"
        case totalB = "total_b"
        case unpricedA = "unpriced_a"
        case unpricedB = "unpriced_b"
    }
}

/// The cloud pairing call: item names and units in, JSON `{pairs:[{item, a_id?, b_id?}]}` out.
/// Production: Firebase AI Logic, Gemini only (../HYSFirebase `FirebasePairingModel`).
public protocol PairingModel: Sendable {
    var name: String { get }
    func pairJSON(prompt: String, system: String) async throws -> Data
}

public struct CompareResult: Sendable, Equatable {
    public var comparison: Comparison
    public var model: String
    /// Things the code corrected in the model answer (unknown ids, double use, nothing matched).
    public var problems: [String]
}

/// Evening comparison of two bids. Port of web/core/src/compare.ts (both run shared/fixtures/compare.json):
/// the model sees item names and units, never prices or speech, and only says which line of bid A matches
/// which line of bid B. Rows, totals and counts are computed here from the bids.
public enum BidComparison {
    public static let promptVersion = 2

    /// Word for word the web core's COMPARE_SYSTEM (a test compares both with the shared fixture).
    public static let system = """
    You match the lines of two home-renovation bids for the same job.
    Each line has an id, an item name, and a pricing unit. Pair a line of bid A with the line of bid B that covers the same work
    ("vanity and top" ~ "vanity", "demo and haul-away" ~ "demo"). A line with no counterpart gets a pair with only one id.
    Use every id at most once. Give each pair a short neutral item name. Do not invent ids.
    """

    public static func prompt(_ a: CloudBid, _ b: CloudBid) -> String {
        func describe(_ bid: CloudBid) -> String {
            (bid.lines.map { l in
                let scope = (l.scope ?? "").isEmpty ? "" : " (\(l.scope!))"
                return "- id \(l.id): \(l.item)\(scope), unit \(l.unit.rawValue)"
            } + (bid.open ?? []).map { "- id \($0.id): \($0.item), no amount" }).joined(separator: "\n")
        }
        return "Bid A (\(a.label)):\n\(describe(a))\n\nBid B (\(b.label)):\n\(describe(b))"
    }

    /// Reads the model's pairs leniently: entries that are not objects are skipped, non-string fields are dropped.
    public static func pairs(fromJSON data: Data) -> [BidPair] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["pairs"] as? [Any] else { return [] }
        return raw.compactMap { p in
            guard let q = p as? [String: Any] else { return nil }
            return BidPair(item: q["item"] as? String, aId: q["a_id"] as? String, bId: q["b_id"] as? String)
        }
    }

    /// A line with an amount, or an item named without one / excluded.
    enum Entry {
        case line(CloudLine)
        case open(OpenItem)

        var id: String {
            switch self {
            case let .line(l): l.id
            case let .open(o): o.id
            }
        }
        var item: String {
            switch self {
            case let .line(l): l.item
            case let .open(o): o.item
            }
        }
        var dollars: Double? {
            if case let .line(l) = self { return l.totalCents.map { Double($0) / 100 } }
            return nil
        }
        var excluded: Bool {
            if case let .open(o) = self { return o.status == .excluded }
            return false
        }
    }

    static func entries(_ bid: CloudBid) -> [Entry] { bid.lines.map(Entry.line) + (bid.open ?? []).map(Entry.open) }

    public static func buildRows(_ a: CloudBid, _ b: CloudBid, pairs: [BidPair]) -> (rows: [ComparisonRow], problems: [String]) {
        let byA = Dictionary(entries(a).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byB = Dictionary(entries(b).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var usedA = Set<String>(), usedB = Set<String>()
        var problems: [String] = []
        var rows: [ComparisonRow] = []

        func row(_ item: String, _ ea: Entry?, _ eb: Entry?) -> ComparisonRow {
            ComparisonRow(item: item, bidA: ea?.dollars, bidB: eb?.dollars, missingIn: ea == nil ? "A" : eb == nil ? "B" : nil,
                          excludedA: ea?.excluded == true ? true : nil, excludedB: eb?.excluded == true ? true : nil)
        }

        func take(_ side: String, _ id: String?) -> Entry? {
            guard let id, !id.isEmpty else { return nil }
            let line = side == "a" ? byA[id] : byB[id]
            guard let line else {
                problems.append("unknown \(side)_id \(id)")
                return nil
            }
            let fresh = side == "a" ? usedA.insert(id).inserted : usedB.insert(id).inserted
            guard fresh else {
                problems.append("\(side)_id \(id) used twice")
                return nil
            }
            return line
        }
        for p in pairs {
            let la = take("a", p.aId)
            let lb = take("b", p.bId)
            guard la != nil || lb != nil else { continue }
            let named = p.item?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            rows.append(row(!named.isEmpty ? named : (la?.item ?? lb!.item), la, lb))
        }
        for e in entries(a) where !usedA.contains(e.id) { rows.append(row(e.item, e, nil)) }
        for e in entries(b) where !usedB.contains(e.id) { rows.append(row(e.item, nil, e)) }
        return (rows, problems)
    }

    public static func comparison(_ a: CloudBid, _ b: CloudBid, rows: [ComparisonRow]) -> Comparison {
        func total(_ bid: CloudBid) -> Double { Double(bid.lines.reduce(Int64(0)) { $0 + ($1.totalCents ?? 0) }) / 100 }
        func unpriced(_ bid: CloudBid) -> Int { bid.lines.filter { $0.totalCents == nil }.count }
        return Comparison(labelA: a.label, labelB: b.label, rows: rows, totalA: total(a), totalB: total(b),
                          unpricedA: unpriced(a), unpricedB: unpriced(b))
    }

    /// One cloud call; a model failure is thrown, not hidden behind an empty table.
    public static func compare(_ a: CloudBid, _ b: CloudBid, model: some PairingModel) async throws -> CompareResult {
        let answer = try await model.pairJSON(prompt: prompt(a, b), system: system)
        let pairs = pairs(fromJSON: answer)
        let built = buildRows(a, b, pairs: pairs)
        var problems = built.problems
        if pairs.isEmpty { problems.append("model matched no lines") }
        return CompareResult(comparison: comparison(a, b, rows: built.rows), model: model.name, problems: problems)
    }
}
