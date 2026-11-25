import Foundation

public enum CompareSide: String, Sendable, Equatable {
    case a = "A"
    case b = "B"
}

/// The single biggest difference between the two amounts of one comparison row.
public struct BiggestDifference: Sendable, Equatable {
    /// Index of the row in `Comparison.rows`.
    public var row: Int
    public var higher: CompareSide
    public var cents: Int64

    public init(row: Int, higher: CompareSide, cents: Int64) {
        self.row = row
        self.higher = higher
        self.cents = cents
    }
}

/// Questions for tomorrow, written by code from the comparison rows (never by a model).
/// Mirrors web/core/src/questions.ts; both run shared/fixtures/compare-questions.json.
public enum CompareQuestions {
    static func cents(_ dollars: Double) -> Int64 { Int64((dollars * 100).rounded()) }

    static func label(_ item: String) -> String {
        let t = item.trimmingCharacters(in: .whitespaces)
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    static func amount(_ r: ComparisonRow, _ side: CompareSide) -> Double? { side == .a ? r.bidA : r.bidB }

    static func excluded(_ r: ComparisonRow, _ side: CompareSide) -> Bool { (side == .a ? r.excludedA : r.excludedB) == true }

    /// First row on a tie; nil when every row priced on both sides has the same amount.
    public static func biggestDifference(_ c: Comparison) -> BiggestDifference? {
        var best: BiggestDifference?
        for (i, r) in c.rows.enumerated() {
            guard let a = r.bidA, let b = r.bidB else { continue }
            let d = cents(b) - cents(a)
            guard d != 0, abs(d) > (best?.cents ?? 0) else { continue }
            best = BiggestDifference(row: i, higher: d > 0 ? .b : .a, cents: abs(d))
        }
        return best
    }

    /// "<Item> — is it included?" (only the other contractor has it), "<Item> — how much?" (named without an
    /// amount), "<Item> — why $X more?" (the biggest difference, asked of the higher side). In that order.
    public static func questions(for side: CompareSide, _ c: Comparison) -> [String] {
        let included = c.rows.filter { $0.missingIn == side.rawValue }.map { "\(label($0.item)) — is it included?" }
        // Said to be not in the price: nothing to ask about it.
        let howMuch = c.rows.filter { $0.missingIn != side.rawValue && amount($0, side) == nil && !excluded($0, side) }
            .map { "\(label($0.item)) — how much?" }
        var why: [String] = []
        if let big = biggestDifference(c), big.higher == side {
            why = ["\(label(c.rows[big.row].item)) — why \(Money.format(cents: big.cents)) more?"]
        }
        return included + howMuch + why
    }
}

/// What the "Compare two contractors" screen shows. Every number comes from the `Comparison` (line totals the code
/// took from each contractor's own lines); the cloud model only matched the item names.
public struct CompareSummary: Sendable, Equatable {
    public struct Side: Sendable, Equatable {
        public var label: String
        public var total: String
        /// "6 lines, all priced", "4 lines priced · 2 open".
        public var detail: String

        public init(label: String, total: String, detail: String) {
            self.label = label
            self.total = total
            self.detail = detail
        }
    }

    public enum Cell: Sendable, Equatable {
        case amount(String)
        /// The contractor named the line but no amount for it (a rate without a quantity).
        case notPriced
        /// Only the other contractor has this line.
        case notMentioned
        /// The contractor said it is not in his price.
        case excluded
    }

    public struct Row: Sendable, Equatable {
        public var item: String
        public var a: Cell
        public var b: Cell
        public var isBiggestDifference: Bool
        /// "B is $1,700 higher" on the row with the biggest difference.
        public var note: String?
    }

    public var a: Side
    public var b: Side
    public var rows: [Row]
    /// The contractor the questions are for (more open things; B on a tie), nil when there is nothing to ask.
    public var askSide: CompareSide?
    public var askTitle: String?
    public var questions: [String]

    /// The model matches item names only; amounts are the homeowner's own lines.
    public static let cloudCaption = "Matched in the cloud · amounts from your lines"

    public static func make(_ c: Comparison) -> CompareSummary {
        func side(_ s: CompareSide, _ label: String, _ total: Double) -> Side {
            let priced = c.rows.filter { CompareQuestions.amount($0, s) != nil }.count
            // Excluded lines are settled, not open.
            let open = c.rows.count - priced - c.rows.filter { CompareQuestions.excluded($0, s) }.count
            let noun = priced == 1 ? "line" : "lines"
            let detail: String
            if c.rows.isEmpty {
                detail = "no lines"
            } else if open == 0 {
                detail = "\(priced) \(noun), all priced"
            } else {
                detail = "\(priced) \(noun) priced · \(open) open"
            }
            return Side(label: label, total: Money.format(dollars: total), detail: detail)
        }
        func cell(_ r: ComparisonRow, _ s: CompareSide) -> Cell {
            if r.missingIn == s.rawValue { return .notMentioned }
            if CompareQuestions.excluded(r, s) { return .excluded }
            guard let v = CompareQuestions.amount(r, s) else { return .notPriced }
            return .amount(Money.format(dollars: v))
        }
        let big = CompareQuestions.biggestDifference(c)
        let rows = c.rows.enumerated().map { i, r in
            let isBig = big?.row == i
            return Row(item: CompareQuestions.label(r.item), a: cell(r, .a), b: cell(r, .b), isBiggestDifference: isBig,
                       note: isBig ? big.map { "\($0.higher.rawValue) is \(Money.format(cents: $0.cents)) higher" } : nil)
        }
        let qa = CompareQuestions.questions(for: .a, c)
        let qb = CompareQuestions.questions(for: .b, c)
        let askSide: CompareSide? = qa.isEmpty && qb.isEmpty ? nil : (qa.count > qb.count ? .a : .b)
        let askLabel = askSide == .a ? c.labelA : c.labelB
        return CompareSummary(a: side(.a, c.labelA, c.totalA), b: side(.b, c.labelB, c.totalB), rows: rows, askSide: askSide,
                              askTitle: askSide.map { _ in "Ask \(askLabel) tomorrow" },
                              questions: askSide == .a ? qa : askSide == .b ? qb : [])
    }
}

/// A plain confirmation email built by code from one contractor's confirmed lines (port of the fallback
/// template in web/core/src/email.ts); no model writes it.
public struct ConfirmationDraft: Sendable, Equatable {
    public var subject: String
    public var body: String

    static let unitWords: [RateUnit: String] = [.sqft: " a sq ft", .ft: " a foot", .each: " each", .hour: " an hour", .lump: ""]

    static func amountText(_ l: CloudLine) -> String {
        if l.unit == .lump { return Money.format(cents: l.totalCents ?? CompareQuestions.cents(l.price)) }
        let rate = Money.format(cents: CompareQuestions.cents(l.price)) + (unitWords[l.unit] ?? "")
        guard let total = l.totalCents else { return "\(rate) (quantity not said)" }
        let qty = l.qty.map { " × " + ($0 == $0.rounded() ? String(Int($0)) : String($0)) } ?? ""
        return "\(rate)\(qty) = \(Money.format(cents: total))"
    }

    public static func make(bid: CloudBid, questions: [String]) -> ConfirmationDraft {
        let lines = bid.lines.map { "- \($0.item): \(amountText($0))" }.joined(separator: "\n")
        let ask = questions.isEmpty ? "" : "\n\nCould you also confirm:\n" + questions.map { "- \($0)" }.joined(separator: "\n")
        return ConfirmationDraft(
            subject: "Confirming what we discussed at the walkthrough",
            body: "Hi,\n\nThanks for walking through the job. This is what I heard:\n\(lines)\nTotal: \(Money.format(cents: bid.totalCents))\(ask)\n\nPlease let me know if anything is off.\n\nThanks")
    }
}
