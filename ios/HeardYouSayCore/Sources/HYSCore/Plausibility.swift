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

    public static let `default` = PlausibilityRules(ranges: [
        .ft: PriceRange(min: 0.5, max: 150),
        .sqft: PriceRange(min: 0.5, max: 150),
        .each: PriceRange(min: 0, max: 20_000),
        .hour: PriceRange(min: 15, max: 300),
        .lump: PriceRange(min: 0, max: 250_000),
    ])

    func range(_ unit: RateUnit, item: String) -> PriceRange {
        items[item.lowercased()]?[unit.rawValue] ?? ranges[unit] ?? PriceRange(min: 0, max: .infinity)
    }

    public func check(price: Double, unit: RateUnit, qty: Double?, item: String) -> PlausibilityVerdict {
        let r = range(unit, item: item)
        if !r.contains(price) {
            let guess = (price / 100 * 100).rounded() / 100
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
