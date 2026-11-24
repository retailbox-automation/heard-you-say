import Foundation

public enum SpanKind: String, Codable, Sendable {
    case line, unclear, excluded
}

/// What the language model hands over for one item: a name and words COPIED from the sentence.
/// It never hands over a number; `LineBuilder` computes it.
public struct ModelSpan: Sendable, Equatable {
    public var kind: SpanKind
    public var item: String
    public var scope: String?
    /// Exact words of the final price, copied from the sentence ("forty-two hundred"); empty if none.
    public var priceWords: String
    public var unit: RateUnit
    /// Exact words of the quantity ("sixty feet"); empty if none.
    public var qtyWords: String
    /// The model's suggested question for an unclear item.
    public var question: String?

    public init(kind: SpanKind, item: String, scope: String?, priceWords: String, unit: RateUnit, qtyWords: String, question: String?) {
        self.kind = kind
        self.item = item
        self.scope = scope
        self.priceWords = priceWords
        self.unit = unit
        self.qtyWords = qtyWords
        self.question = question
    }
}

/// Explicit-word checks that decide the line type, independent of what the model said.
/// Patterns follow the core measurement (docs/core/heard-you-say/eval/parse_rules.py, HYS1).
enum Guards {
    nonisolated(unsafe) static let excluded = try! Regex(#"on you\b|yourself|isn'?t included|not included|you'?d handle|we don'?t do|you'?d need|that'?s not us|you'?d want a|not in (?:this|the|my) (?:price|number|bid)|we sub (?:that|it) out"#).ignoresCase()
    nonisolated(unsafe) static let unclear = try! Regex(#"figure (?:it )?out|depends|not sure|we'?ll see|check with|price (?:that |it )?out|get back|could be|could run|if not|between .* and|i'?ll know|when it'?s open|depending|we'?d talk|or so|maybe more"#).ignoresCase()
    nonisolated(unsafe) static let hedged = try! Regex(#"between|could|depends|\bif |anywhere|or so"#).ignoresCase()
    nonisolated(unsafe) static let includedFree = try! Regex(#"\bincluded\b|on me\b|no charge|throw (?:it|that|those|them) in|that'?s nothing|\bfree\b"#).ignoresCase()
    nonisolated(unsafe) static let materialIn = try! Regex(#"supply and install|materials? included|parts and labou?r|with material|material and labou?r|boxes, doors"#).ignoresCase()
    nonisolated(unsafe) static let materialOut = try! Regex(#"labou?r only|you supply|you buy|just labou?r|you'?d provide|you pick it|material'?s on you|you'?d buy"#).ignoresCase()
    nonisolated(unsafe) static let correction = try! Regex(#"\bno\b|actually|scratch that|no wait|make it|i mean"#).ignoresCase()

    static func material(_ text: String) -> Bool? {
        if text.contains(materialIn) { return true }
        if text.contains(materialOut) { return false }
        return nil
    }
}

/// Turns model spans for one sentence into estimate lines, Ask-now cards and excluded items.
/// Numbers, line types, material, plausibility and confidence are all decided here, in code.
public struct LineBuilder: Sendable {
    public var rules: PlausibilityRules

    /// Confidence penalties; below `HYSConfig.cloudConfidenceThreshold` the router may re-ask the cloud.
    static let correctionPenalty = 0.15
    static let unsupportedRatePenalty = 0.45
    static let itemNotMentionedPenalty = 0.45

    public init(rules: PlausibilityRules) { self.rules = rules }

    public func outcomes(sentence: Sentence, spans: [ModelSpan]) -> [Outcome] {
        let text = sentence.text
        let amounts = SpokenNumber.amounts(in: text)
        let flat = norm(text)
        var out: [Outcome] = []

        for s in spans {
            let item = s.item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty else { continue }
            func ask(_ reason: AskNow.Reason, _ q: String, suggestion: Double? = nil) -> Outcome {
                .ask(AskNow(item: item, question: q, reason: reason, suggestedPrice: suggestion, sentenceId: sentence.id))
            }
            let label = item.prefix(1).uppercased() + item.dropFirst()

            if text.contains(Guards.excluded), amounts.isEmpty {
                out.append(.excluded(item: item, sentenceId: sentence.id))
                continue
            }
            if let lo = amounts.firstIndex(where: \.isRange), lo + 1 < amounts.count {
                let a = amounts[lo], b = amounts[lo + 1]
                out.append(ask(.unclearPrice, "\(label): \(Money.format(dollars: a.value)) to \(Money.format(dollars: b.value)) — which is it?"))
                continue
            }
            if text.contains(Guards.unclear), amounts.count != 1 || text.contains(Guards.hedged) {
                out.append(ask(.unclearPrice, s.question ?? "\(label): firm price?"))
                continue
            }

            // The number: only from words that really are in the sentence.
            let pw = s.priceWords.trimmingCharacters(in: .whitespacesAndNewlines)
            var unit = s.unit
            var sentenceUnit: RateUnit?
            var value: Double?
            if !pw.isEmpty {
                guard flat.contains(norm(pw)) else {
                    out.append(ask(.priceNotHeard, "\(label): what was the price?"))
                    continue
                }
                let npw = norm(pw)
                sentenceUnit = amounts.last(where: { npw.contains(norm(String(text[$0.range]))) })?.unit
                unit = sentenceUnit ?? s.unit
                value = SpokenNumber.amount(fromWords: pw, unit: unit)
            }

            guard let price = value else {
                switch s.kind {
                case .excluded:
                    out.append(.excluded(item: item, sentenceId: sentence.id))
                case .unclear:
                    out.append(ask(.unclearPrice, s.question ?? "\(label): firm price?"))
                case .line:
                    if text.contains(Guards.includedFree) {
                        out.append(.line(LineItem(item: item, scope: s.scope, qty: nil, unit: .lump, price: 0,
                                                  includesMaterial: Guards.material(text), confidence: 1, sentenceId: sentence.id)))
                    } else {
                        out.append(ask(.priceNotHeard, "\(label): what was the price?"))
                    }
                }
                continue
            }

            var qty: Double?
            if unit != .lump {
                let qw = s.qtyWords.trimmingCharacters(in: .whitespacesAndNewlines)
                if !qw.isEmpty, flat.contains(norm(qw)), norm(qw) != norm(pw) {
                    qty = SpokenNumber.amount(fromWords: qw, unit: nil)
                }
                if qty == nil {
                    let want: Measure? = unit == .ft ? .ft : unit == .sqft ? .sqft : nil
                    qty = amounts.first(where: { want != nil && $0.measure == want })?.value
                }
            }

            switch rules.check(price: price, unit: unit, qty: qty, item: item) {
            case let .implausible(suggestion):
                if let suggestion {
                    out.append(ask(.implausiblePrice, "\(label): did you mean \(Money.format(dollars: suggestion))\(unit.phrase)?", suggestion: suggestion))
                } else {
                    out.append(ask(.implausiblePrice, "\(label): \(Money.format(dollars: price))\(unit.phrase) — is that right?"))
                }
                continue
            case .ok:
                break
            }

            var confidence = 1.0
            if text.contains(Guards.correction) { confidence -= Self.correctionPenalty }
            if unit != .lump, sentenceUnit == nil { confidence -= Self.unsupportedRatePenalty }
            if !mentioned(item, in: flat) { confidence -= Self.itemNotMentionedPenalty }

            out.append(.line(LineItem(item: item, scope: s.scope, qty: qty, unit: unit, price: price,
                                      includesMaterial: Guards.material(text), confidence: max(0, (confidence * 100).rounded() / 100),
                                      sentenceId: sentence.id)))
            if unit != .lump, qty == nil {
                out.append(ask(.missingQuantity, "\(label): \(unit.quantityQuestion)"))
            }
        }
        return out
    }
}

extension RateUnit {
    var phrase: String {
        switch self {
        case .lump: ""
        case .ft: " a foot"
        case .sqft: " a square foot"
        case .each: " each"
        case .hour: " an hour"
        }
    }

    var quantityQuestion: String {
        switch self {
        case .ft: "how many feet?"
        case .sqft: "how many square feet?"
        case .hour: "how many hours?"
        case .each, .lump: "how many?"
        }
    }
}

/// Lowercase, keep letters, digits and dots, single spaces.
func norm(_ s: String) -> String {
    let mapped = s.lowercased().map { c -> Character in
        c.isLetter || c.isNumber || c == "." ? c : " "
    }
    return String(mapped).split(separator: " ").joined(separator: " ")
}

/// Some word of the item (4-letter prefix) appears in the sentence. Speech errors keep prefixes
/// often enough ("baseboards" → "Base sports").
func mentioned(_ item: String, in flatSentence: String) -> Bool {
    let words = Set(flatSentence.split(separator: " ").map { String($0.prefix(4)) })
    return norm(item).split(separator: " ").contains { $0.count >= 3 && words.contains(String($0.prefix(4))) }
}

/// Text matching shared with the tools layer: does the sentence really contain these words?
public enum TextMatch {
    public static func flat(_ s: String) -> String { norm(s) }

    /// True when `words` (after lowercasing and dropping punctuation) occur in `sentence`.
    public static func sentence(_ sentence: String, contains words: String) -> Bool {
        let w = norm(words)
        return !w.isEmpty && norm(sentence).contains(w)
    }
}
