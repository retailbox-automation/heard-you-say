import Foundation
import Testing
@testable import HYSCore

private func line(_ item: String, _ price: Double, _ unit: RateUnit = .lump, qty: Double? = nil, checked: Bool = true) -> LineItem {
    LineItem(item: item, scope: nil, qty: qty, unit: unit, price: price, includesMaterial: nil, confidence: 1, sentenceId: "s1", checked: checked)
}

@Suite("Money — sums are computed by code, in cents")
struct MoneyTests {
    @Test func lumpLineTotalIsThePrice() {
        #expect(line("vanity", 4200).totalCents == 420_000)
    }

    @Test func rateLineTotalIsPriceTimesQuantity() {
        #expect(line("baseboard", 2.25, .ft, qty: 60).totalCents == 13_500)
        #expect(line("tile", 12.5, .sqft, qty: 85).totalCents == 106_250)
    }

    @Test func rateWithoutQuantityHasNoTotal() {
        #expect(line("tile", 14, .ft).totalCents == nil)
    }

    @Test func estimateTotalSkipsUnpricedLinesAndCountsThem() {
        var e = Estimate(label: "Bid A")
        e.lines = [line("vanity", 4200), line("tile", 14, .ft), line("baseboard", 2.25, .ft, qty: 60)]
        #expect(e.totals == EstimateTotals(totalCents: 433_500, lineCount: 3, unpricedCount: 1))
    }

    @Test func floatingPointDoesNotLeakIntoCents() {
        // 0.1 + 0.2 style drift must not change the sum.
        var e = Estimate(label: "Bid A")
        e.lines = (0..<10).map { _ in line("outlet", 0.1, .each, qty: 3) }
        #expect(e.totals.totalCents == 300)
    }

    @Test(arguments: [(420_000, "$4,200"), (850, "$8.50"), (0, "$0"), (13_500, "$135"), (106_250, "$1,062.50")])
    func formatsDollars(_ cents: Int, _ text: String) {
        #expect(Money.format(cents: Int64(cents)) == text)
    }
}

@Suite("Plausibility — an implausible rate becomes a question, not a line")
struct PlausibilityTests {
    let rules = PlausibilityRules.default

    @Test func eightFiftyAFootHeardAs850IsFlaggedWithASuggestion() {
        // HYS1: "eight-fifty a foot" was transcribed as "850 a foot" (×100 error).
        let v = rules.check(price: 850, unit: .ft, qty: 120, item: "baseboard")
        #expect(v == .implausible(suggestion: 8.5))
    }

    @Test(arguments: [(8.5, RateUnit.ft), (14, .ft), (35, .ft), (3.25, .sqft), (12.5, .sqft), (65, .hour), (125, .each), (4200, .lump), (0, .lump), (18_500, .lump)])
    func ordinaryPricesPass(_ price: Double, _ unit: RateUnit) {
        #expect(rules.check(price: price, unit: unit, qty: nil, item: "x") == .ok)
    }

    @Test func absurdLumpSumIsFlaggedWithoutSuggestionWhenNoneFits() {
        #expect(rules.check(price: 9_000_000, unit: .lump, qty: nil, item: "vanity") == .implausible(suggestion: nil))
    }

    @Test func rateTimesQuantityAboveTheLumpCeilingIsFlagged() {
        #expect(rules.check(price: 140, unit: .sqft, qty: 9000, item: "tile") == .implausible(suggestion: nil))
    }

    @Test func itemOverrideTightensTheRange() {
        // "twenty-six hundred" heard as "12600": no safe guess for a lump sum, so ask without a suggestion.
        var r = rules
        r.items["permit"] = ["lump": PriceRange(min: 0, max: 5000)]
        #expect(r.check(price: 12_600, unit: .lump, qty: nil, item: "Permit") == .implausible(suggestion: nil))
        #expect(r.check(price: 1_260, unit: .lump, qty: nil, item: "permit") == .ok)
    }

    @Test func negativePriceIsImplausible() {
        #expect(rules.check(price: -5, unit: .lump, qty: nil, item: "x") == .implausible(suggestion: nil))
    }

    struct Case: Decodable {
        let id, item, unit, verdict: String
        let price: Double
        let qty, suggestion: Double?
    }

    @Test func sharedCasesMatchTypeScript() throws {
        // shared/fixtures/plausibility.json: the same cases run in web/core (checkRate).
        struct File: Decodable { let cases: [Case] }
        let cases = try JSONDecoder().decode(File.self, from: Fixtures.data("plausibility.json")).cases
        #expect(cases.count >= 40)
        for c in cases {
            let unit = try #require(RateUnit(rawValue: c.unit), "\(c.id)")
            let want: PlausibilityVerdict = c.verdict == "ok" ? .ok : .implausible(suggestion: c.suggestion)
            #expect(rules.check(price: c.price, unit: unit, qty: c.qty, item: c.item) == want, "\(c.id) \(c.item) \(c.price)/\(c.unit)")
        }
    }

    @Test func gfixRatesAreReadByTheNormalizerAndJudgedByTheDefaultRules() throws {
        // shared/fixtures/gfix-rates.json: 75 rate sentences, 35 of them x100 traps (same cases in web/core).
        struct G: Decodable {
            let id, text, item, unit, verdict: String
            let amounts: [[Amount]]
            let rate: Int
            let qty, suggestion: Double?
            enum Amount: Decodable, Equatable {
                case number(Double), text(String), none
                init(from d: Decoder) throws {
                    let c = try d.singleValueContainer()
                    if c.decodeNil() { self = .none } else if let v = try? c.decode(Double.self) { self = .number(v) } else { self = .text(try c.decode(String.self)) }
                }
            }
        }
        struct File: Decodable { let cases: [G] }
        let cases = try JSONDecoder().decode(File.self, from: Fixtures.data("gfix-rates.json")).cases
        #expect(cases.count == 75)
        for c in cases {
            let got = SpokenNumber.amounts(in: c.text)
            let gotRows: [[G.Amount]] = got.map { [.number($0.value), $0.unit.map { .text($0.rawValue) } ?? .none, $0.measure.map { .text($0.rawValue) } ?? .none] }
            #expect(gotRows == c.amounts, "\(c.id) \(c.text)")
            guard c.rate < got.count, let unit = RateUnit(rawValue: c.unit) else { Issue.record("\(c.id): no rate"); continue }
            let want: PlausibilityVerdict = c.verdict == "ok" ? .ok : .implausible(suggestion: c.suggestion)
            #expect(rules.check(price: got[c.rate].value, unit: unit, qty: c.qty, item: c.item) == want, "\(c.id) \(c.item)")
        }
    }

    @Test(arguments: ["hys1/phrases.jsonl", "hys1/holdout.jsonl"])
    func goldPricesOfTheMeasurementSetsAreNeverFlagged(_ file: String) throws {
        // Must-not-flag: every priced line of the gold sets passes (a false "?" costs the homeowner a question).
        var checked = 0
        for row in try Fixtures.jsonl(file) {
            for g in row["gold"] as? [[String: Any]] ?? [] where g["type"] as? String == "line" {
                guard let unit = RateUnit(rawValue: g["unit"] as? String ?? "lump"), let price = (g["price"] as? NSNumber)?.doubleValue else { continue }
                let qty = (g["qty"] as? NSNumber)?.doubleValue
                let item = g["item"] as? String ?? ""
                #expect(rules.check(price: price, unit: unit, qty: qty, item: item) == .ok, "\(row["id"] ?? "?") \(item) \(price)/\(unit.rawValue)")
                checked += 1
            }
        }
        #expect(checked > 50)
    }
}

@Suite("Cloud payload — only checked lines leave the phone, never sentence text or audio")
struct CloudPayloadTests {
    @Test func onlyCheckedLinesAreSent() {
        var e = Estimate(label: "Bid A")
        e.lines = [line("vanity", 4200, checked: true), line("tile", 14, .ft, checked: false)]
        #expect(e.cloudLines().map(\.item) == ["vanity"])
    }

    @Test func serializedPayloadCarriesNoSentenceTextOrIds() throws {
        var e = Estimate(label: "Bid A")
        var l = line("vanity", 4200)
        l.sentenceId = "S-0007"
        e.lines = [l]
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(e.cloudBid())) as! [String: Any]
        let lines = json["lines"] as! [[String: Any]]
        let allowed: Set<String> = ["id", "item", "scope", "qty", "unit", "price", "includes_material", "total_cents"]
        #expect(Set(lines[0].keys).isSubset(of: allowed))
        let text = String(decoding: try JSONEncoder().encode(e.cloudBid()), as: UTF8.self)
        for banned in ["sentence", "text", "audio", "transcript", "S-0007"] {
            #expect(!text.contains(banned), "cloud payload leaks \(banned)")
        }
    }
}

@Suite("Cloud payload — items named without an amount, or excluded, go by name only")
struct OpenItemTests {
    @Test func askedAndExcludedItemsAreSentByNameOnly() throws {
        var e = Estimate(label: "Contractor A")
        e.lines = [line("vanity and top", 4200, checked: true)]
        e.asks = [
            AskNow(item: "tile", question: "Tile: firm price?", reason: .unclearPrice, sentenceId: "S-0005"),
            AskNow(item: "floor tile labor", question: "Floor tile labor: did you mean $8.50 a foot?", reason: .implausiblePrice, suggestedPrice: 8.5),
            AskNow(item: "$8,500", question: "$8,500: what is it for?", reason: .priceWithoutItem, suggestedPrice: 8500),
            AskNow(item: "Vanity and top", question: "Vanity and top: is material included?", reason: .materialUnknown),
            AskNow(item: "Tile", question: "Tile: which one?", reason: .unclearPrice),
        ]
        e.excluded = ["paint", "Paint", "tile"]
        let bid = e.cloudBid()
        #expect(bid.open?.map(\.item) == ["tile", "floor tile labor", "paint"])
        #expect(bid.open?.map(\.status) == [.excluded, .notPriced, .excluded])
        let text = String(decoding: try JSONEncoder().encode(bid), as: UTF8.self)
        for banned in ["S-0005", "8.5", "8500", "firm price", "sentence"] {
            #expect(!text.contains(banned), "open items leak \(banned)")
        }
    }

    @Test func aCloudQuestionAboutASentenceThatAlsoGaveALineIsNotASecondItem() {
        // Live run 25.11 08:12Z: "Demo and Holloway, 1100." → line "Holloway $1,100" + cloud question "demo — $1,100 — is that
        // right?"; the question is about that same line, not about another piece of work.
        var e = Estimate(label: "Contractor B")
        var holloway = line("Holloway", 1100, checked: true)
        holloway.sentenceId = "S16"
        e.lines = [holloway]
        e.asks = [AskNow(item: "demo", question: "Demo: $1,100 — is that right?", reason: .cloudDisagrees, sentenceId: "S16"),
                  AskNow(item: "vanity", question: "Vanity: $4,200 or $450?", reason: .cloudDisagrees, sentenceId: "S17")]
        #expect(e.cloudBid().open?.map(\.item) == ["vanity"])
    }

    @Test func aBidWithNothingOpenHasNoOpenKey() throws {
        var e = Estimate(label: "Contractor A")
        e.lines = [line("vanity", 4200, checked: true)]
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(e.cloudBid())) as! [String: Any]
        #expect(json["open"] == nil)
    }
}

