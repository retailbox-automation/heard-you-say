import Foundation
import FoundationModels
import HYSCore

/// Collects what the model did for one sentence. The model only copies words; when the sentence is
/// done, `outcomes(rules:)` hands everything to `LineBuilder`, where numbers and checks are code.
public actor SentenceCollector {
    public let sentence: Sentence
    public private(set) var checklist: Checklist?
    private var spans: [ModelSpan] = []

    public init(sentence: Sentence, checklist: Checklist? = nil) {
        self.sentence = sentence
        self.checklist = checklist
    }

    /// A second call for the same item replaces the first (the model corrected itself).
    func add(_ s: ModelSpan) -> String {
        let key = TextMatch.flat(s.item)
        spans.removeAll { TextMatch.flat($0.item) == key }
        spans.append(s)
        if s.kind == .excluded { checklist?.tick(item: s.item, status: .owner) }
        if !s.priceWords.isEmpty, !TextMatch.sentence(sentence.text, contains: s.priceWords) {
            return "The words '\(s.priceWords)' are not in the sentence. Call add_line_item again with the price words copied exactly."
        }
        return "noted"
    }

    func set(_ list: [ModelSpan]) {
        for s in list { _ = add(s) }
    }

    func tick(item: String, status: TickStatus) -> String {
        checklist?.tick(item: item, status: status)
        if status == .owner { return add(ModelSpan(kind: .excluded, item: item, scope: nil, priceWords: "", unit: .lump, qtyWords: "", question: nil)) }
        return "noted"
    }

    public func outcomes(rules: PlausibilityRules) -> [Outcome] {
        LineBuilder(rules: rules).outcomes(sentence: sentence, spans: spans)
    }
}

private extension String {
    var nilIfBlank: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

/// `add_line_item`: one priced piece of work, with the price words copied from the sentence.
/// The arguments are those of variant A4 of the core measurement (the default `tools_span`).
public struct AddLineItem: Tool {
    public let name = "add_line_item"
    public let description = "Add one priced line to the estimate when the contractor states a price for a piece of work."
    let collector: SentenceCollector

    public init(collector: SentenceCollector) { self.collector = collector }

    @Generable
    public struct Arguments {
        @Guide(description: "Short name of the work or item")
        public var item: String
        @Guide(description: "The exact words of the FINAL price copied from the sentence, do not convert to digits (after a correction like 'no, make it', copy only the final price)")
        public var price_words: String
        @Guide(description: "Pricing basis", .anyOf(["lump", "sq ft", "ft", "each", "hour"]))
        public var unit: String
        @Guide(description: "The exact words of the quantity copied from the sentence, empty if none")
        public var qty_words: String
        /// Part of the measured tool schema. Not used: code decides material from explicit words only.
        @Guide(description: "yes only if materials explicitly included; no if labor only / owner buys; not_said otherwise", .anyOf(["yes", "no", "not_said"]))
        public var material: String
    }

    public func call(arguments a: Arguments) async throws -> String {
        await collector.add(ModelSpan(kind: .line, item: a.item, scope: nil, priceWords: a.price_words,
                                      unit: RateUnit(rawValue: a.unit) ?? .lump, qtyWords: a.qty_words, question: nil))
    }
}

/// `flag_unclear`: an item without one firm price, so the homeowner asks now.
public struct FlagUnclear: Tool {
    public let name = "flag_unclear"
    public let description = "Flag an item that was mentioned without a firm price (deferred, 'we'll figure out', a range, depends on something) so the homeowner can ask now."
    let collector: SentenceCollector

    public init(collector: SentenceCollector) { self.collector = collector }

    @Generable
    public struct Arguments {
        @Guide(description: "Short name of the item")
        public var item: String
        @Guide(description: "A short question the homeowner should ask now")
        public var question: String
    }

    public func call(arguments a: Arguments) async throws -> String {
        await collector.add(ModelSpan(kind: .unclear, item: a.item, scope: nil, priceWords: "", unit: .lump, qtyWords: "", question: a.question.nilIfBlank))
    }
}

/// `tick_checklist`: mark a checklist item covered, or the homeowner's / not in the price.
public struct TickChecklist: Tool {
    public let name = "tick_checklist"
    public let description = "Mark a checklist item: 'owner' when the homeowner handles it or it is not included in the price; 'covered' when the contractor says it is part of another priced line."
    let collector: SentenceCollector

    public init(collector: SentenceCollector) { self.collector = collector }

    @Generable
    public struct Arguments {
        @Guide(description: "Short name of the item")
        public var item: String
        @Guide(description: "owner = homeowner handles it / not included; covered = included in another line", .anyOf(["owner", "covered"]))
        public var status: String
    }

    public func call(arguments a: Arguments) async throws -> String {
        await collector.tick(item: a.item, status: TickStatus(rawValue: a.status) ?? .owner)
    }
}

/// Guided-generation shape for `ParseMode.generableSpan`: one call returns every item of the sentence.
@Generable
public struct SpanRecord {
    @Guide(description: "line = priced item; unclear = item without one firm price (deferred, range, depends, options); excluded = homeowner handles it or not included", .anyOf(["line", "unclear", "excluded"]))
    public var kind: String
    @Guide(description: "Short name of the work or item")
    public var item: String
    @Guide(description: "The exact words of the FINAL price for this item copied from the sentence (e.g. the words after 'make it' in a correction); empty if none")
    public var price_words: String
    @Guide(description: "Pricing basis", .anyOf(["lump", "sq ft", "ft", "each", "hour"]))
    public var unit: String
    @Guide(description: "The exact words of the quantity copied from the sentence, empty if none")
    public var qty_words: String
}

@Generable
public struct SpanList {
    @Guide(description: "Estimate records for this sentence; empty for small talk")
    public var records: [SpanRecord]

    public var modelSpans: [ModelSpan] {
        records.map {
            ModelSpan(kind: SpanKind(rawValue: $0.kind) ?? .line, item: $0.item, scope: nil, priceWords: $0.price_words,
                      unit: RateUnit(rawValue: $0.unit) ?? .lump, qtyWords: $0.qty_words, question: nil)
        }
    }
}

public enum Prompts {
    /// The prompt of variant A4 in the core measurement, word for word. Changing it means measuring again.
    public static let tools = """
    You turn one sentence a contractor says during a home walkthrough into estimate records by calling tools.
    - A firm price for a piece of work → call add_line_item once per item (two items with two prices → two calls). Copy the price words exactly; never convert them.
    - An item without one firm price → call flag_unclear: deferred ('we'll figure out'), a range, a conditional add-on ('if the joists are bad, add a grand'), or two options with two prices.
    - Something the homeowner must handle or that is not included → call tick_checklist with status owner.
    - Included / no charge / 'I'll throw it in' → add_line_item with price words 'no charge'.
    - Small talk with no item → call no tool.
    - If the contractor corrects a number, call add_line_item ONCE with the final price words only.
    After calling tools, reply with the single word: done.
    """

    public static let spans = """
    You mark up one sentence a contractor says during a home walkthrough. Copy words from the sentence; do not compute or convert numbers.
    Small talk without a work item gives no records. Never invent a price that was not said.
    """
}
