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
    nonisolated(unsafe) static let unclear = try! Regex(#"figure (?:it )?out|depends|not sure|we'?ll see|check with|price (?:that |it )?out|get back|could be|could run|if not|between .* and|i'?ll know|when it'?s open|depending|we'?d talk|or so|maybe more|could add|might (?:add|need|run|be)|\bif (?:the|it|its|it'?s|we|there|you|they)\b|\boptions?\b|\beither\b|more like|\bor\b[^.?!]*\?"#).ignoresCase()
    nonisolated(unsafe) static let hedged = try! Regex(#"between|could|depends|\bif |anywhere|or so"#).ignoresCase()
    /// Options and alternatives ("X or Y?", "either", "options", "more like") tie the items of a sentence
    /// together, so they always make every item of the sentence a question.
    nonisolated(unsafe) static let options = try! Regex(#"\boptions?\b|\beither\b|more like|\bor\b[^.?!]*\?"#).ignoresCase()
    nonisolated(unsafe) static let includedFree = try! Regex(#"\bincluded\b|on me\b|no charge|throw (?:it|that|those|them) in|throw(?:ing)? in\b|that'?s nothing|\bfree\b(?!-)"#).ignoresCase()
    /// Words that make an item free by themselves ("I'll throw it in"); "included" alone may belong to another price.
    nonisolated(unsafe) static let freebie = try! Regex(#"on me\b|no charge|throw (?:it|that|those|them) in|throw(?:ing)? in\b|that'?s nothing|\bfree\b(?!-)"#).ignoresCase()
    nonisolated(unsafe) static let materialIn = try! Regex(#"supply and install|materials? included|parts and labou?r|with material|material and labou?r|boxes, doors"#).ignoresCase()
    nonisolated(unsafe) static let materialOut = try! Regex(#"labou?r only|you supply|you buy|just labou?r|you'?d provide|you pick it|material'?s on you|you'?d buy"#).ignoresCase()
    nonisolated(unsafe) static let correction = try! Regex(#"\bno\b|actually|scratch that|no wait|make it|i mean"#).ignoresCase()
    /// Price words that mean "no charge" (A4 prompt: included / no charge / "I'll throw it in" → 'no charge').
    nonisolated(unsafe) static let zeroPriceWords = try! Regex(#"^(?:no charge|free|included|no extra(?: charge)?|nothing|on me|n/c|\$?0(?:\.00)?|zero(?: dollars)?)$"#).ignoresCase()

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
    /// The model gave no price words but the sentence holds exactly one firm amount, which code used.
    static let rescuedPricePenalty = 0.15

    public init(rules: PlausibilityRules) { self.rules = rules }

    public func outcomes(sentence: Sentence, spans: [ModelSpan]) -> [Outcome] {
        let text = sentence.text
        let amounts = SpokenNumber.amounts(in: text)
        let flat = norm(text)
        let clauses = Clauses(text: text, items: spans.map(\.item))
        var out: [Outcome] = []

        for s in spans {
            let item = s.item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty else { continue }
            func ask(_ reason: AskNow.Reason, _ q: String, suggestion: Double? = nil) -> Outcome {
                .ask(AskNow(item: item, question: q, reason: reason, suggestedPrice: suggestion, sentenceId: sentence.id))
            }
            let label = item.prefix(1).uppercased() + item.dropFirst()

            let excludedWords = text.contains(Guards.excluded) && !text.contains(Guards.materialOut)
            if excludedWords, amounts.isEmpty || spans.count == 1 {
                out.append(.excluded(item: item, sentenceId: sentence.id))
                continue
            }
            // Unclear words count for this item only: its own clauses plus clauses that belong to no item.
            let scope = spans.count > 1 && !text.contains(Guards.options) ? clauses.region(item: item, priceWords: s.priceWords) : text
            if scope.contains(Guards.unclear), SpokenNumber.amounts(in: scope).count != 1 || scope.contains(Guards.hedged) {
                out.append(ask(.unclearPrice, s.question ?? "\(label): firm price?"))
                continue
            }

            // The number: only from words that really are in the sentence.
            var pw = s.priceWords.trimmingCharacters(in: .whitespacesAndNewlines)
            if pw.contains(Guards.zeroPriceWords) {
                // "No charge" stands for a $0 line only when the sentence itself says it is free — or says
                // "included" and holds no price ("Tile, materials included, eighteen hundred" is not free).
                let money = amounts.filter { $0.measure == nil }
                guard text.contains(Guards.freebie) || (text.contains(Guards.includedFree) && money.isEmpty) else {
                    out.append(ask(.priceNotHeard, "\(label): what was the price?"))
                    continue
                }
                out.append(.line(LineItem(item: item, scope: s.scope, qty: nil, unit: .lump, price: 0,
                                          includesMaterial: Guards.material(text), confidence: 1, sentenceId: sentence.id)))
                continue
            }
            var rescued = false
            let prices = amounts.filter { $0.measure == nil }
            // Beside a measure, a price without its own unit is ambiguous ("800 square feet of tile, eight-fifty").
            if pw.isEmpty, s.kind != .excluded, prices.count == 1, let only = prices.first, !only.isRange,
               prices.count == amounts.count || only.unit != nil, !text.contains(Guards.includedFree) {
                // No unclear words fired above, so the one firm price in the sentence ("eight hundred square feet"
                // beside it is a measure) is this item's price.
                pw = String(text[only.range])
                rescued = true
            }
            var unit = s.unit
            var sentenceUnit: RateUnit?
            var value: Double?
            var matched: Int?
            if !pw.isEmpty {
                // The copied words must be in the sentence AND hold a whole spoken amount of it:
                // "two hundred" copied out of "fourteen thousand two hundred" is not a price.
                let npw = norm(pw)
                matched = amounts.lastIndex { wordContains(npw, norm(String(text[$0.range]))) }
                guard wordContains(flat, npw), let m = matched else {
                    out.append(ask(.priceNotHeard, "\(label): what was the price?"))
                    continue
                }
                sentenceUnit = amounts[m].unit
                unit = sentenceUnit ?? s.unit
                value = SpokenNumber.amount(fromWords: pw, unit: unit)
            }
            // A spoken range belongs to the item whose words hold it (or to a priceless item when it is the only money).
            let rangeIndex: Int? = {
                if let m = matched { return amounts[m].isRange && amounts[m].measure == nil ? m : nil }
                let money = amounts.indices.filter { amounts[$0].measure == nil }
                return money.first { amounts[$0].isRange }
            }()
            if let r = rangeIndex {
                let lo = r > 0 && amounts[r - 1].isRange ? r - 1 : r
                if lo + 1 < amounts.count {
                    out.append(ask(.unclearPrice, "\(label): \(Money.format(dollars: amounts[lo].value)) to \(Money.format(dollars: amounts[lo + 1].value)) — which is it?"))
                    continue
                }
            }

            guard let price = value else {
                switch s.kind {
                case .excluded:
                    out.append(.excluded(item: item, sentenceId: sentence.id))
                case .unclear:
                    out.append(ask(.unclearPrice, s.question ?? "\(label): firm price?"))
                case .line:
                    if excludedWords {
                        out.append(.excluded(item: item, sentenceId: sentence.id))
                    } else if text.contains(Guards.includedFree) {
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
            if rescued { confidence -= Self.rescuedPricePenalty }

            out.append(.line(LineItem(item: item, scope: s.scope, qty: qty, unit: unit, price: price,
                                      includesMaterial: Guards.material(text), confidence: max(0, (confidence * 100).rounded() / 100),
                                      sentenceId: sentence.id)))
            if unit != .lump, qty == nil {
                out.append(ask(.missingQuantity, "\(label): \(unit.quantityQuestion)"))
            }
        }
        return Self.mergeSplitCompound(out, text: text, amounts: amounts)
    }

    nonisolated(unsafe) static let perUnit = try! Regex(#"\beach\b|\bapiece\b|\ba piece\b"#).ignoresCase()
    nonisolated(unsafe) static let connector = try! Regex(#"^(?:\s|,|and|with|plus|&|\+|the|a|an|new)*$"#).ignoresCase()

    /// The model sometimes names one priced thing twice with the same price words ("The vanity and top installed 4200."
    /// → "Top $4,200" + "Vanity $4,200", reg:1c624e6c). Such lines become one line named by the sentence ("vanity and
    /// top") — only when the sentence holds exactly one money amount (not a range), every such line is a lump sum at that
    /// amount without a quantity, nothing is priced "each", and the item names stand next to each other in the sentence,
    /// joined only by and / with / plus / & / +.
    static func mergeSplitCompound(_ out: [Outcome], text: String, amounts: [SpokenAmount]) -> [Outcome] {
        let money = amounts.filter { $0.measure == nil }
        guard money.count == 1, let only = money.first, !only.isRange, !text.contains(perUnit) else { return out }
        let candidates = out.indices.filter { i in
            if case let .line(l) = out[i] { return l.unit == .lump && l.qty == nil && abs(l.price - only.value) < 0.005 }
            return false
        }
        guard candidates.count >= 2 else { return out }
        let lower = text.lowercased()
        // Where each item's name stands in the sentence (whole words); any name not found → leave the lines alone.
        var spots: [(index: Int, range: Range<String.Index>)] = []
        for i in candidates {
            guard case let .line(l) = out[i] else { return out }
            let name = l.item.trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty, let r = lower.firstRange(of: try! Regex("\\b" + NSRegularExpression.escapedPattern(for: name) + "\\b")) else { return out }
            spots.append((i, r))
        }
        spots.sort { $0.range.lowerBound < $1.range.lowerBound }
        for (a, b) in zip(spots, spots.dropFirst()) {
            guard a.range.upperBound <= b.range.lowerBound, String(lower[a.range.upperBound..<b.range.lowerBound]).wholeMatch(of: connector) != nil else { return out }
        }
        let name = String(text[spots.first!.range.lowerBound..<spots.last!.range.upperBound])
        let lines = candidates.compactMap { i -> LineItem? in if case let .line(l) = out[i] { l } else { nil } }
        var merged = lines[0]
        merged.item = name
        merged.confidence = lines.map(\.confidence).min() ?? merged.confidence
        merged.includesMaterial = lines.compactMap(\.includesMaterial).first
        var result: [Outcome] = []
        for (i, o) in out.enumerated() {
            if i == candidates[0] { result.append(.line(merged)) } else if !candidates.contains(i) { result.append(o) }
        }
        return result
    }
}

extension RateUnit {
    /// " a foot", " each", … ("" for a lump sum), for questions on the phone.
    public var phrase: String {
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

/// The sentence cut at punctuation (not inside "4,200") and at "but", so that words like "depends" or
/// "if the joists are bad" can be tied to the item they are said about.
struct Clauses {
    let parts: [String]
    /// For each clause: does it hold an amount, and which items does it mention.
    let hasAmount: [Bool]
    let mentions: [[String]]

    init(text: String, items: [String]) {
        var parts: [String] = []
        var cur = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            let betweenDigits = i > 0 && i + 1 < chars.count && chars[i - 1].isNumber && chars[i + 1].isNumber
            if ",;:.!?".contains(c), !betweenDigits {
                cur.append(c)
                parts.append(cur)
                cur = ""
            } else {
                cur.append(c)
            }
        }
        parts.append(cur)
        parts = parts.flatMap { $0.split(separator: try! Regex(#"(?i)\bbut\b"#)).map(String.init) }
            .filter { !norm($0).isEmpty }
        self.parts = parts
        hasAmount = parts.map { !SpokenNumber.amounts(in: $0).isEmpty }
        mentions = parts.map { p in items.filter { mentioned($0, in: norm(p)) } }
    }

    /// Text of the clauses that belong to this item: from the first clause naming it or holding its price
    /// words to the last one, plus clauses that hold no amount and name no item. When the item cannot be
    /// found, the whole sentence.
    func region(item: String, priceWords: String) -> String {
        let pw = norm(priceWords)
        let own = parts.indices.filter { i in
            mentions[i].contains(item) || (!pw.isEmpty && wordContains(norm(parts[i]), pw))
        }
        guard let lo = own.min(), let hi = own.max() else { return parts.joined() }
        return parts.indices.filter { ($0 >= lo && $0 <= hi) || (!hasAmount[$0] && mentions[$0].isEmpty) }
            .map { parts[$0] }.joined()
    }
}

/// Lowercase, keep letters and digits (and a decimal point between digits), single spaces; "4,200" → "4200".
func norm(_ s: String) -> String {
    let chars = Array(s.lowercased())
    var out: [Character] = []
    for (i, c) in chars.enumerated() {
        let betweenDigits = i > 0 && i + 1 < chars.count && chars[i - 1].isNumber && chars[i + 1].isNumber
        if c == ",", betweenDigits { continue }
        out.append(c.isLetter || c.isNumber || (c == "." && betweenDigits) ? c : " ")
    }
    return String(out).split(separator: " ").joined(separator: " ")
}

/// Whole-word containment of normalized strings.
func wordContains(_ hay: String, _ needle: String) -> Bool {
    !needle.isEmpty && " \(hay) ".contains(" \(needle) ")
}

/// Short words that say nothing about which work an item is ("vanity and top" ~ "demo and haul-away" is no match).
let stopWords: Set<String> = ["and", "the", "for", "with", "new", "old", "all", "any", "our", "your", "its", "per", "one", "two", "that", "this"]

/// Words of an item that name the work: 3+ letters, not a stop word.
func contentWords(_ s: String) -> [String] {
    norm(s).split(separator: " ").map(String.init).filter { $0.count >= 3 && !stopWords.contains($0) }
}

/// Some content word of the item (4-letter prefix) appears in the sentence. Speech errors keep prefixes
/// often enough ("baseboards" → "Base sports").
func mentioned(_ item: String, in flatSentence: String) -> Bool {
    let words = Set(flatSentence.split(separator: " ").map { String($0.prefix(4)) })
    return contentWords(item).contains { words.contains(String($0.prefix(4))) }
}

/// Text matching shared with the tools layer: does the sentence really contain these words?
public enum TextMatch {
    public static func flat(_ s: String) -> String { norm(s) }

    /// The contractor corrected a number ("no, make it", "actually", "scratch that").
    public static func hasCorrection(_ sentence: String) -> Bool { sentence.contains(Guards.correction) }

    /// Two item names for the same work: some word of one shares its first four letters with a word of the
    /// other ("vanity and top" ~ "vanity", "baseboards" ~ "baseboard").
    public static func sameItem(_ a: String, _ b: String) -> Bool { itemOverlap(a, b) > 0 }

    /// How many content words two item names share (by 4-letter prefix): "floor tile" ~ "floor tile" 2,
    /// ~ "wall tile" 1, "vanity and top" ~ "demo and haul away" 0.
    public static func itemOverlap(_ a: String, _ b: String) -> Int {
        let other = Set(contentWords(b).map { String($0.prefix(4)) })
        return Set(contentWords(a).map { String($0.prefix(4)) }).filter(other.contains).count
    }

    /// True when `words` (after lowercasing and dropping punctuation) occur in `sentence`.
    public static func sentence(_ sentence: String, contains words: String) -> Bool {
        wordContains(norm(sentence), norm(words))
    }
}
