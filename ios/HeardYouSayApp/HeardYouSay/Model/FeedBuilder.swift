import Foundation
import HYSCore
import HYSTools

/// Where a sentence is in the router.
enum EntryPhase: Equatable, Sendable {
    /// The phone's model is reading it.
    case parsing
    /// The phone's answer is on screen; the cloud check is still running.
    case checking
    case done
}

/// Who answered a line, shown small next to it.
enum SourceTag: Equatable, Sendable {
    /// The phone's model; nothing was sent.
    case device
    /// The phone's answer, while the cloud check runs.
    case checking
    /// The phone's answer, read the same way by the cloud check.
    case cloudAgreed
    /// The cloud model's answer replaced a weak phone answer.
    case cloud
}

/// One right-hand bubble of the feed.
struct Bubble: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case added, notPriced, ask, excluded }

    var id: String
    var kind: Kind
    var text: String
    /// The sentence's answer has a reason to doubt it: show a "?".
    var needsCheck: Bool = false
    var source: SourceTag?
}

/// Turns the parser's outcomes for one sentence into what the walkthrough screen shows. No line, amount or
/// question is made up here: every bubble is one `Outcome` (an unclear item gives its listing and its question).
enum FeedBuilder {
    static func bubbles(for r: SentenceResult, phase: EntryPhase, firstAdded: Bool) -> [Bubble] {
        let tag = source(r, phase)
        var out: [Bubble] = []
        var first = firstAdded
        for (i, o) in r.outcomes.enumerated() {
            let id = "\(i)"
            switch o {
            case let .line(l):
                let lead = first ? "Added to your estimate ·\n" : "Added · "
                first = false
                out.append(Bubble(id: id, kind: .added, text: "\(lead)\(label(l.item)) · \(amount(l))", needsCheck: r.needsCheck, source: tag))
            case let .ask(a) where a.reason == .unclearPrice:
                out.append(Bubble(id: id + "n", kind: .notPriced, text: "Added · \(label(a.item)) · not priced yet", needsCheck: r.needsCheck, source: tag))
                out.append(Bubble(id: id, kind: .ask, text: askText(a)))
            case let .ask(a):
                out.append(Bubble(id: id, kind: .ask, text: askText(a)))
            case let .excluded(item, _):
                out.append(Bubble(id: id, kind: .excluded, text: "Not in this price · \(label(item))", source: tag))
            }
        }
        return out
    }

    static func source(_ r: SentenceResult, _ phase: EntryPhase) -> SourceTag {
        if case .cloud = r.source { return .cloud }
        if r.cloudChecked { return .cloudAgreed }
        return phase == .checking ? .checking : .device
    }

    /// "$4,200", "60 ft × $3.50 = $210", "$14 a square foot", "no charge".
    static func amount(_ l: LineItem) -> String {
        if l.price == 0 { return "no charge" }
        let rate = Money.format(dollars: l.price)
        guard l.unit != .lump else { return rate }
        if let qty = l.qty, let total = l.totalCents {
            let unit = l.unit == .each ? "×" : "\(l.unit.rawValue) ×"
            return "\(number(qty)) \(unit) \(rate) = \(Money.format(cents: total))"
        }
        return rate + l.unit.phrase
    }

    /// "Ask now: tile — is material included?" from the parser's question ("Tile: …" or the model's own words).
    static func askText(_ a: AskNow) -> String {
        let item = a.item.trimmingCharacters(in: .whitespaces)
        var rest = a.question.trimmingCharacters(in: .whitespaces)
        if let colon = rest.range(of: ": "), rest[..<colon.lowerBound].lowercased() == item.lowercased() {
            rest = String(rest[colon.upperBound...])
        }
        if a.reason == .notCovered { rest = "not mentioned yet" }
        // Lower-case the first word unless it is an abbreviation ("GFCI") or starts with a digit or "$".
        if let f = rest.first, f.isUppercase, rest.dropFirst().first?.isLowercase ?? false {
            rest = f.lowercased() + rest.dropFirst()
        }
        return "Ask now: \(item.lowercased()) — \(rest)"
    }

    /// One card for every required checklist item nobody mentioned by the end of the walkthrough:
    /// "Ask now: permit — not mentioned yet", "Ask now: demo, haul-away, permit — not mentioned yet".
    static func closingText(_ asks: [AskNow]) -> String? {
        guard !asks.isEmpty else { return nil }
        return "Ask now: \(asks.map { $0.item.lowercased() }.joined(separator: ", ")) — not mentioned yet"
    }

    /// Where the contractor said a price (not a measure like "120 feet"), for the yellow marker.
    static func priceRanges(in text: String) -> [Range<String.Index>] {
        SpokenNumber.amounts(in: text).filter { $0.measure == nil }.map(\.range)
    }

    static func label(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    private static func number(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(format: "%g", d)
    }
}
