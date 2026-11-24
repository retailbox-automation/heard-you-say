import Foundation

/// One thing a complete bid should cover. Before the visit the cloud builds the list for the job
/// ("guest bath remodel, keep the tub"); `Checklist.bathroomFallback` is the offline stand-in.
public struct ChecklistItem: Codable, Sendable, Equatable {
    public var item: String
    public var aliases: [String]
    public var required: Bool
    public var covered: Bool
    /// The homeowner handles it / it is not in this contractor's price.
    public var owner: Bool
    /// Ask whether material is included when the line does not say.
    public var materialMatters: Bool

    public init(item: String, aliases: [String] = [], required: Bool, covered: Bool = false, owner: Bool = false, materialMatters: Bool = false) {
        self.item = item
        self.aliases = aliases.isEmpty ? [item] : aliases
        self.required = required
        self.covered = covered
        self.owner = owner
        self.materialMatters = materialMatters
    }

    enum CodingKeys: String, CodingKey {
        case item, aliases, required, covered, owner
        case materialMatters = "material_matters"
    }

    func matches(_ name: String) -> Bool {
        let n = " \(norm(name)) "
        return ([item] + aliases).contains { a in
            let na = norm(a)
            return !na.isEmpty && (n.contains(" \(na) ") || n.contains(" \(na)s ") || " \(na) ".contains(n))
        }
    }
}

public enum TickStatus: String, Codable, Sendable {
    case covered, owner
}

public struct Checklist: Codable, Sendable, Equatable {
    public var items: [ChecklistItem]

    public init(items: [ChecklistItem]) { self.items = items }

    public func item(_ name: String) -> ChecklistItem? {
        items.first { norm($0.item) == norm(name) } ?? items.first { $0.matches(name) }
    }

    /// Marks items covered by heard lines.
    public mutating func cover(with lines: [LineItem]) {
        for i in items.indices where lines.contains(where: { items[i].matches($0.item) }) {
            items[i].covered = true
        }
    }

    /// Called by the `tick_checklist` tool. Returns false when no item matches.
    @discardableResult
    public mutating func tick(item name: String, status: TickStatus) -> Bool {
        guard let i = items.firstIndex(where: { $0.matches(name) }) else { return false }
        switch status {
        case .covered: items[i].covered = true
        case .owner: items[i].owner = true
        }
        return true
    }

    /// Questions to ask before the contractor leaves, in checklist order.
    public func askNow(lines: [LineItem]) -> [AskNow] {
        var out: [AskNow] = []
        for c in items where !c.owner {
            let label = c.item.prefix(1).uppercased() + c.item.dropFirst()
            if c.covered {
                let matching = lines.filter { c.matches($0.item) }
                if c.materialMatters, !matching.isEmpty, matching.allSatisfy({ $0.includesMaterial == nil }) {
                    out.append(AskNow(item: c.item, question: "\(label): is material included?", reason: .materialUnknown))
                }
            } else if c.required {
                out.append(AskNow(item: c.item, question: "\(label): is it in the price?", reason: .notCovered))
            }
        }
        return out
    }

    /// Offline stand-in for a bathroom remodel when the cloud checklist is not available.
    public static let bathroomFallback = Checklist(items: [
        ChecklistItem(item: "demo", aliases: ["demo", "demolition", "tear out", "tear-out"], required: true),
        ChecklistItem(item: "haul-away", aliases: ["haul-away", "haul away", "haul", "dumpster", "debris", "disposal"], required: true),
        ChecklistItem(item: "permit", aliases: ["permit", "permits", "inspection"], required: true),
        ChecklistItem(item: "plumbing", aliases: ["plumbing", "rough-in", "rough in", "valve", "drain"], required: true),
        ChecklistItem(item: "vanity", aliases: ["vanity", "sink", "top"], required: true, materialMatters: true),
        ChecklistItem(item: "toilet", aliases: ["toilet", "commode"], required: true, materialMatters: true),
        ChecklistItem(item: "tub or shower", aliases: ["tub", "shower", "surround", "shower pan", "glass"], required: true, materialMatters: true),
        ChecklistItem(item: "tile", aliases: ["tile", "backsplash", "grout"], required: true, materialMatters: true),
        ChecklistItem(item: "electrical", aliases: ["electrical", "fan", "outlet", "gfci", "lights", "lighting"], required: true),
    ])
}
