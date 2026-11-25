import Foundation

/// Price basis said with a number.
public enum RateUnit: String, Codable, Sendable, CaseIterable {
    case lump
    case sqft = "sq ft"
    case ft
    case each
    case hour

    /// Per-foot and per-square-foot rates read "eight-fifty" as $8.50, not $850.
    var readsPairAsCents: Bool { self == .ft || self == .sqft }
}

/// A measured quantity said with a number ("150 feet", "800 square feet").
public enum Measure: String, Codable, Sendable {
    case ft
    case sqft = "sq ft"
    /// A duration ("a 2 to 3 day job"): never a price.
    case time
}

/// One spoken amount found in a sentence.
public struct SpokenAmount: Sendable, Equatable {
    public var value: Double
    /// Price basis said right after the number ("a foot", "each", "an hour"); nil for a plain amount.
    public var unit: RateUnit?
    public var measure: Measure?
    /// Both ends of "five to six thousand" / "between twelve and fifteen hundred".
    public var isRange: Bool
    /// Where the number words sit in the original sentence.
    public var range: Range<String.Index>
}

/// Spoken price phrases → numbers. The language model only copies the price words out of a sentence;
/// this code turns them into a number, so a sum on screen is never invented by the model.
/// Mirrors web/core/src/normalize.ts; both run shared/fixtures/spoken-numbers.json.
public enum SpokenNumber {
    /// Every spoken amount in a sentence, in order.
    public static func amounts(in text: String) -> [SpokenAmount] {
        scan(text, unitHint: nil).map(\.amount)
    }

    /// The final amount inside the price words a model copied out of a sentence ("eight-fifty",
    /// "two-fifty... no, two and a quarter"). `unit` decides whether "eight-fifty" is $850 or $8.50 a foot.
    public static func amount(fromWords words: String, unit: RateUnit?) -> Double? {
        scan(words, unitHint: unit).last?.amount.value
    }
}

// MARK: - Implementation

private struct Tok {
    let t: String
    let range: Range<String.Index>
}

private let units: [String: Int] = [
    "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
    "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
]
private let tens: [String: Int] = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
private let eachNouns: Set<String> = ["piece", "door", "window", "can", "fixture", "light", "outlet", "unit", "opening", "box", "sheet", "panel", "head", "post", "pop"]
private let numberToken = #"\$?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?k?"#
nonisolated(unsafe) private let tokenRegex = try! Regex("\(numberToken)|[a-z']+|[.,;:!?…/]").ignoresCase()
nonisolated(unsafe) private let digitsRegex = try! Regex("^\(numberToken)$").ignoresCase()

private func tokenize(_ text: String) -> [Tok] {
    text.matches(of: tokenRegex).map { Tok(t: String(text[$0.range]).lowercased(), range: $0.range) }
}

private func digitValue(_ t: String) -> Double? {
    guard t.wholeMatch(of: digitsRegex) != nil else { return nil }
    var s = t.hasPrefix("$") ? String(t.dropFirst()) : t
    var mult = 1.0
    if s.hasSuffix("k") {
        mult = 1000
        s.removeLast()
    }
    guard let v = Double(s.replacingOccurrences(of: ",", with: "")) else { return nil }
    return v * mult
}

private func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

private enum Reading {
    case value(Double, next: Int)
    case pair(a: Int, b: Int, next: Int)  // "twelve fifty": 1250, or 12.50 for a per-foot rate

    var next: Int {
        switch self {
        case let .value(_, next), let .pair(_, _, next): return next
        }
    }
}

private struct Parser {
    let toks: [Tok]

    func tok(_ i: Int) -> String? { i >= 0 && i < toks.count ? toks[i].t : nil }

    /// A number below 100 written in words: "forty-two", "twelve".
    func small(_ i: Int) -> (v: Int, next: Int)? {
        guard let w = tok(i) else { return nil }
        if let t = tens[w] {
            if let u = tok(i + 1), let uv = units[u], uv > 0, uv < 10 { return (t + uv, i + 2) }
            return (t, i + 1)
        }
        if let u = units[w] { return (u, i + 1) }
        return nil
    }

    /// "and a half" / "and a quarter"
    func fraction(_ i: Int) -> Double? {
        guard tok(i) == "and", tok(i + 1) == "a" else { return nil }
        switch tok(i + 2) {
        case "half": return 0.5
        case "quarter": return 0.25
        default: return nil
        }
    }

    func isThousandWord(_ i: Int) -> Bool { ["grand", "k", "large", "thousand"].contains(tok(i) ?? "") }
    func isDollarWord(_ i: Int) -> Bool { ["buck", "bucks", "dollar", "dollars"].contains(tok(i) ?? "") }
    func isCents(_ i: Int) -> Bool { tok(i) == "cents" || tok(i) == "cent" }

    /// Dollars-and-cents tail after "buck(s)" / "dollar(s)".
    func moneyTail(_ dollars: Double, _ i: Int) -> (value: Double, next: Int) {
        if let f = fraction(i) { return (dollars + f, i + 3) }
        if tok(i) == "and" {
            if let c = small(i + 1), isCents(c.next) { return (round2(dollars + Double(c.v) / 100), c.next + 1) }
            return (dollars, i)
        }
        if let c = small(i), c.v >= 10 {
            return (round2(dollars + Double(c.v) / 100), isCents(c.next) ? c.next + 1 : c.next)
        }
        return (dollars, i)
    }

    /// Reads one spoken amount starting at token i, or nil if no number starts here.
    func read(_ i: Int) -> Reading? {
        guard let w = tok(i) else { return nil }

        if let dv = digitValue(w) {
            var v = dv
            var j = i + 1
            // "4 point 5 grand", "12 point 5" (speech-to-text writes the digit, keeps the word)
            if tok(j) == "point", let d = tok(j + 1) {
                if let du = units[d], du < 10 {
                    v = round2(v + Double(du) / 10)
                    j += 2
                } else if let dd = Int(d), d.count == 1 {
                    v = round2(v + Double(dd) / 10)
                    j += 2
                }
            }
            if isThousandWord(j) {
                v *= 1000
                j += 1
            } else if tok(j) == "hundred" {
                v *= 100
                j += 1
            }
            if isDollarWord(j) { j += 1 }
            return .value(v, next: j)
        }

        if w == "half", tok(i + 1) == "a", isThousandWord(i + 2) { return .value(500, next: i + 3) }

        if w == "a" || w == "an" {
            switch tok(i + 1) {
            case "grand", "k":
                if let f = fraction(i + 2) { return .value(1000 + f * 1000, next: i + 5) }
                return .value(1000, next: i + 2)
            case "buck", "dollar":
                let m = moneyTail(1, i + 2)
                return .value(m.value, next: m.next)
            case "hundred", "thousand":
                return cardinal(i + 1, first: 1)
            default:
                return nil
            }
        }

        guard let s = small(i) else { return nil }
        return cardinal(s.next, first: s.v)
    }

    /// Continues a number whose first part (below 100) is already read; `start` points after it.
    func cardinal(_ start: Int, first: Int) -> Reading {
        var j = start
        var total = 0
        var cur = first
        var scaled = false
        while true {
            if tok(j) == "hundred" {
                cur *= 100
                scaled = true
                j += 1
                // "a hundred and a quarter" = 125 (as the contractors in the measured set mean it)
                if let hf = fraction(j) {
                    cur += Int(hf * 100)
                    j += 3
                    continue
                }
                if tok(j) == "and", small(j + 1) != nil { j += 1 }
                if let r = small(j) {
                    cur += r.v
                    j = r.next
                }
                continue
            }
            if tok(j) == "thousand" {
                total += cur * 1000
                cur = 0
                scaled = true
                j += 1
                if tok(j) == "and", small(j + 1) != nil { j += 1 }  // "two thousand and fifty"
                if let r = small(j) {
                    j = r.next
                    if tok(j) == "hundred" {
                        cur = r.v * 100
                        j += 1
                        if let r2 = small(j) {
                            cur += r2.v
                            j = r2.next
                        }
                    } else {
                        cur = r.v
                    }
                }
                continue
            }
            break
        }
        var value = Double(total + cur)

        // "four point five grand", "twelve point five"
        if !scaled, tok(j) == "point", let d = tok(j + 1), let dv = units[d], dv < 10 {
            value = round2(value + Double(dv) / 10)
            j += 2
        }
        // "three and a quarter", "two and a half grand"
        if !scaled, let f = fraction(j) {
            value += f
            j += 3
        }
        if tok(j) == "grand" || tok(j) == "k" || tok(j) == "large" {
            value *= 1000
            j += 1
            if let f2 = fraction(j) {
                value += f2 * 1000
                j += 3
            }
            if isDollarWord(j) { j += 1 }
            return .value(value, next: j)
        }
        if isDollarWord(j) {
            let m = moneyTail(value, j + 1)
            return .value(m.value, next: m.next)
        }
        // Colloquial pairs: "twelve fifty", "one-ninety", "eighteen-five".
        if !scaled, value == value.rounded(), value >= 1, value < 100, let b = small(j) {
            let a = Int(value)
            let next = isDollarWord(b.next) ? b.next + 1 : b.next
            if b.v >= 10 { return .pair(a: a, b: b.v, next: next) }
            return .value(Double(a * 1000 + b.v * 100), next: next)
        }
        return .value(value, next: j)
    }
}

private func resolve(_ r: Reading, unit: RateUnit?) -> Double {
    switch r {
    case let .value(v, _): return round2(v)
    case let .pair(a, b, _):
        if unit?.readsPairAsCents == true { return round2(Double(a) + Double(b) / 100) }
        return Double(a * 100 + b)
    }
}

/// Price basis or measure said right after a number.
private func lookahead(_ toks: [Tok], _ i: Int) -> (unit: RateUnit?, measure: Measure?) {
    func t(_ k: Int) -> String? { i + k < toks.count ? toks[i + k].t : nil }
    func per(_ w: String?) -> Bool { ["a", "an", "per", "/"].contains(w ?? "") }
    if t(0) == "afoot" { return (.ft, nil) }
    if t(0) == "each" || t(0) == "apiece" { return (.each, nil) }
    if per(t(0)) {
        var k = 1
        if ["linear", "lineal", "running"].contains(t(k) ?? "") { k += 1 }
        if t(k) == "foot" || t(k) == "ft" { return (.ft, nil) }
        if t(1) == "square" || t(1) == "sq" { return (.sqft, nil) }
        if t(1) == "hour" || t(1) == "hr" { return (.hour, nil) }
        if let n = t(1), eachNouns.contains(n) { return (.each, nil) }
    }
    if ["day", "days", "week", "weeks", "month", "months", "year", "years", "hours", "minutes"].contains(t(0) ?? "") { return (nil, .time) }
    if t(0) == "square" || t(0) == "sq" { return (nil, .sqft) }
    let k = (t(0) == "linear" || t(0) == "lineal") ? 1 : 0
    if ["feet", "ft", "foot"].contains(t(k) ?? "") { return (nil, .ft) }
    return (nil, nil)
}

/// Words before a bare "one" that make it a pronoun ("pick one", "the other one").
private let pronounOneBefore: Set<String> = ["pick", "choose", "that", "this", "which", "each", "every", "any", "another", "other", "the"]

private struct Found {
    var amount: SpokenAmount
    let first: Int
    let last: Int
}

private func scan(_ text: String, unitHint: RateUnit?) -> [Found] {
    let toks = tokenize(text)
    let p = Parser(toks: toks)
    var found: [Found] = []
    var i = 0
    while i < toks.count {
        guard let r = p.read(i) else {
            i += 1
            continue
        }
        // "pick one", "that one", "one of the fans": the pronoun, not a price.
        if case .value(1, let next) = r, next == i + 1, toks[i].t == "one",
           (i > 0 && pronounOneBefore.contains(toks[i - 1].t)) || (next < toks.count && toks[next].t == "of") {
            i = next
            continue
        }
        let la = lookahead(toks, r.next)
        let amount = SpokenAmount(
            value: resolve(r, unit: la.unit ?? unitHint), unit: la.unit, measure: la.measure, isRange: false,
            range: toks[i].range.lowerBound..<toks[r.next - 1].range.upperBound)
        found.append(Found(amount: amount, first: i, last: r.next - 1))
        i = r.next
    }
    // Ranges: "five to six thousand", "between twelve and fifteen hundred", "8 or 9 hundred".
    var k = 0
    while k + 1 < found.count {
        defer { k += 1 }
        let a = found[k], b = found[k + 1]
        let between = toks[(a.last + 1)..<b.first].map(\.t)
        let sep = between.count == 1 ? between[0] : nil
        let saidBetween = toks[max(0, a.first - 2)..<a.first].contains { $0.t == "between" }
        guard sep == "to" || sep == "or" || (sep == "and" && saidBetween) else { continue }
        found[k].amount.isRange = true
        found[k + 1].amount.isRange = true
        let av = a.amount.value, bv = b.amount.value
        if av == av.rounded(), av > 0, av * 10 <= bv {
            var scale = 1.0
            while av * scale * 10 <= bv { scale *= 10 }
            found[k].amount.value = av * scale
        }
        if found[k].amount.unit == nil { found[k].amount.unit = b.amount.unit }
        if found[k].amount.measure == nil { found[k].amount.measure = b.amount.measure }
    }
    return found
}
