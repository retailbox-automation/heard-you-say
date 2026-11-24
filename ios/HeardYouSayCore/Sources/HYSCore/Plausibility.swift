import Foundation

public struct PriceRange: Codable, Sendable, Equatable {
    public var min: Double
    public var max: Double
    public init(min: Double, max: Double) {
        self.min = min
        self.max = max
    }
    func contains(_ v: Double) -> Bool { v >= min && v <= max }
}

public enum PlausibilityVerdict: Sendable, Equatable {
    case ok
    /// Out of range. `suggestion` is set when a known speech error explains it
    /// ("eight-fifty a foot" heard as "850 a foot" → $8.50).
    case implausible(suggestion: Double?)
}

/// Price ranges per unit (and optional per item). Values come from Remote Config `plausibility_rules`.
public struct PlausibilityRules: Sendable, Equatable {
    public var ranges: [RateUnit: PriceRange]
    /// Lowercased item name → unit raw value → range.
    public var items: [String: [String: PriceRange]]

    public init(ranges: [RateUnit: PriceRange], items: [String: [String: PriceRange]] = [:]) {
        self.ranges = ranges
        self.items = items
    }

    /// Generic ranges per unit, plus tighter ranges for cheap work by keyword: a ×100 speech error
    /// ("one-fifty a square foot" heard as "150") stays inside the generic range for paint or underlayment.
    /// Must equal remoteconfig.template.json and web/core DEFAULT_CONFIG (tests on both sides).
    public static let `default` = PlausibilityRules(ranges: [
        .ft: PriceRange(min: 0.5, max: 150),
        .sqft: PriceRange(min: 0.5, max: 150),
        .each: PriceRange(min: 0, max: 5000),
        .hour: PriceRange(min: 15, max: 300),
        .lump: PriceRange(min: 0, max: 250_000),
    ], items: [
        "paint": ["sq ft": PriceRange(min: 0.3, max: 15), "ft": PriceRange(min: 0.3, max: 15)],
        "primer": ["sq ft": PriceRange(min: 0.3, max: 15), "ft": PriceRange(min: 0.3, max: 15)],
        "stain": ["sq ft": PriceRange(min: 0.3, max: 15), "ft": PriceRange(min: 0.3, max: 15)],
        "baseboard": ["ft": PriceRange(min: 0.5, max: 30)],
        "base shoe": ["ft": PriceRange(min: 0.5, max: 30)],
        "quarter round": ["ft": PriceRange(min: 0.5, max: 30)],
        "trim": ["ft": PriceRange(min: 0.5, max: 30)],
        "molding": ["ft": PriceRange(min: 0.5, max: 30)],
        "moulding": ["ft": PriceRange(min: 0.5, max: 30)],
        "casing": ["ft": PriceRange(min: 0.5, max: 30)],
        "caulk": ["ft": PriceRange(min: 0.3, max: 15)],
        "underlayment": ["sq ft": PriceRange(min: 0.1, max: 5)],
        "house wrap": ["sq ft": PriceRange(min: 0.1, max: 5)],
        "housewrap": ["sq ft": PriceRange(min: 0.1, max: 5)],
        "insulation": ["sq ft": PriceRange(min: 0.3, max: 10)],
        "sod": ["sq ft": PriceRange(min: 0.2, max: 5)],
        "drywall": ["sq ft": PriceRange(min: 0.5, max: 15)],
    ])

    func range(_ unit: RateUnit, item: String) -> PriceRange {
        itemRange(unit, item: item) ?? ranges[unit] ?? PriceRange(min: 0, max: .infinity)
    }

    /// An item key applies when its words appear in the item name in order as whole words, allowing plural and
    /// verb endings ("baseboard" → "Baseboards", "paint" → "Interior painting"). Among keys with a range for
    /// this unit, the one with the most words wins, then the longer key, then the alphabetically first.
    func itemRange(_ unit: RateUnit, item: String) -> PriceRange? {
        let words = norm(item).split(separator: " ").map(String.init)
        var best: (key: String, n: Int, range: PriceRange)?
        for (key, perUnit) in items {
            guard let r = perUnit[unit.rawValue] else { continue }
            let kw = norm(key).split(separator: " ").map(String.init)
            guard !kw.isEmpty, Self.contains(words, kw) else { continue }
            if let b = best, (b.n, b.key.count) > (kw.count, key.count) || ((b.n, b.key.count) == (kw.count, key.count) && b.key < key) { continue }
            best = (key, kw.count, r)
        }
        return best?.range
    }

    static func contains(_ words: [String], _ key: [String]) -> Bool {
        guard words.count >= key.count else { return false }
        return (0...(words.count - key.count)).contains { i in
            zip(words[i..<(i + key.count)], key).allSatisfy { w, k in w == k || ["s", "es", "ing", "ed"].contains { w == k + $0 } }
        }
    }

    public func check(price: Double, unit: RateUnit, qty: Double?, item: String) -> PlausibilityVerdict {
        let r = range(unit, item: item)
        if !r.contains(price) {
            let guess = price.rounded() / 100  // same as web/core: Math.round(price) / 100
            if unit.readsPairAsCents, price > r.max, r.contains(guess) { return .implausible(suggestion: guess) }
            return .implausible(suggestion: nil)
        }
        if unit != .lump, let qty, price * qty > range(.lump, item: item).max { return .implausible(suggestion: nil) }
        return .ok
    }
}

extension PlausibilityRules: Codable {
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// JSON shape: {"ft":{"min":0.5,"max":150}, "sq ft":{…}, …, "items":{"permit":{"lump":{…}}}}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        var ranges: [RateUnit: PriceRange] = [:]
        for u in RateUnit.allCases {
            ranges[u] = try c.decode(PriceRange.self, forKey: Key(u.rawValue))
        }
        let items = try c.decodeIfPresent([String: [String: PriceRange]].self, forKey: Key("items")) ?? [:]
        self.init(ranges: ranges, items: items)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        for (u, r) in ranges { try c.encode(r, forKey: Key(u.rawValue)) }
        try c.encode(items, forKey: Key("items"))
    }
}
