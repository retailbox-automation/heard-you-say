import Foundation
import Testing
@testable import HYSCore

/// What a model hands over for one item: the item name and the words copied from the sentence.
private func span(_ item: String, price: String = "", unit: RateUnit = .lump, qty: String = "", kind: SpanKind = .line, question: String? = nil) -> ModelSpan {
    ModelSpan(kind: kind, item: item, scope: nil, priceWords: price, unit: unit, qtyWords: qty, question: question)
}

private func build(_ text: String, _ spans: [ModelSpan], id: String = "s1") -> [Outcome] {
    LineBuilder(rules: .default).outcomes(sentence: Sentence(id: id, text: text), spans: spans)
}

private func onlyLine(_ o: [Outcome]) -> LineItem? {
    guard o.count == 1, case let .line(l) = o[0] else { return nil }
    return l
}

@Suite("LineBuilder — model copies words, code decides the number, type and checks")
struct LineBuilderTests {
    @Test func briefSentenceBecomesA4200Line() throws {
        let l = try #require(onlyLine(build("Vanity and top, installed, forty-two hundred.", [span("vanity and top", price: "forty-two hundred")])))
        #expect(l.item == "vanity and top")
        #expect(l.price == 4200)
        #expect(l.unit == .lump)
        #expect(l.qty == nil)
        #expect(l.includesMaterial == nil)
        #expect(l.sentenceId == "s1")
        #expect(l.confidence >= 0.9)
    }

    @Test func realTranscript850AFootBecomesAskNowWithSuggestion() throws {
        // HYS1 on-device transcript H018: "Baseboards, eight-fifty a foot, maybe a hundred twenty feet."
        let o = build("Base sports, 850 a foot, maybe 120 feet.", [span("baseboards", price: "850", unit: .ft, qty: "120 feet")])
        #expect(o.count == 1)
        guard case let .ask(a) = o.first else { Issue.record("expected Ask now, got \(o)"); return }
        #expect(a.reason == .implausiblePrice)
        #expect(a.suggestedPrice == 8.5)
        #expect(a.question == "Baseboards: did you mean $8.50 a foot?")
    }

    // "Unclear" belongs to the item whose words carry it, not to the whole sentence.

    @Test func anUnclearItemDoesNotTurnItsFirmNeighbourIntoAQuestion() throws {
        let o = build("Vanity's twelve hundred, and the tile depends on what you pick.",
                      [span("vanity", price: "twelve hundred"), span("tile", kind: .unclear, question: "Tile: which tile is priced?")])
        #expect(o.count == 2)
        guard case let .line(l) = o.first else { Issue.record("vanity should stay a line, got \(o)"); return }
        #expect(l.price == 1200)
        guard case let .ask(a) = o.last else { Issue.record("tile should be a question, got \(o)"); return }
        #expect(a.item == "tile")
    }

    @Test func aConditionalAddOnIsAQuestionAndTheNextItemStaysALine() throws {
        let o = build("If the subfloor's bad, add eight hundred, and the tile's eighteen hundred.",
                      [span("subfloor", price: "eight hundred"), span("tile", price: "eighteen hundred")])
        guard o.count == 2, case let .ask(a) = o[0], case let .line(l) = o[1] else { Issue.record("got \(o)"); return }
        #expect(a.item == "subfloor")
        #expect(l.price == 1800)
    }

    @Test func twoOptionsWithAQuestionMarkStayQuestionsForBothItems() throws {
        let o = build("Tank's sixteen hundred, or tankless twenty-eight hundred?",
                      [span("tank water heater", price: "sixteen hundred"), span("tankless water heater", price: "twenty-eight hundred")])
        #expect(o.count == 2)
        #expect(o.allSatisfy { if case .ask = $0 { true } else { false } })
    }

    @Test func aTrailingConditionWithoutItsOwnItemStillCoversEveryItem() throws {
        let o = build("Vanity's twelve hundred, tile's eighteen hundred, if you go with the cheaper stuff.",
                      [span("vanity", price: "twelve hundred"), span("tile", price: "eighteen hundred")])
        #expect(o.count == 2)
        #expect(o.allSatisfy { if case .ask = $0 { true } else { false } })
    }

    @Test func anItemThatCannotBeLocatedKeepsTheWholeSentenceCheck() throws {
        let o = build("Twelve hundred for that, and the other depends.",
                      [span("vanity", price: "twelve hundred"), span("tile", kind: .unclear)])
        #expect(o.count == 2)
        guard case .ask = o.last else { Issue.record("got \(o)"); return }
    }

    @Test func aFlaggedItemWithOneFirmPriceBesideAMeasureBecomesALine() throws {
        // Live route run X009: the model flagged it unclear; "eight hundred square feet" is a measure, not a price.
        let text = "Laminate's gonna be, uh, three and a quarter a square foot, and you've got like eight hundred square feet."
        let l = try #require(onlyLine(build(text, [span("laminate", kind: .unclear, question: "Laminate: firm price?")])))
        #expect(l.price == 3.25)
        #expect(l.unit == .sqft)
        #expect(l.qty == 800)
    }

    @Test func aUnitlessPriceBesideAMeasureIsNotRescued() throws {
        // Review: "eight-fifty" next to "eight hundred square feet" may be $8.50 a square foot — ask, do not guess.
        let o = build("Eight hundred square feet of tile, eight-fifty.", [span("tile")])
        guard case let .ask(a) = o.first, o.count == 1 else { Issue.record("expected Ask now, got \(o)"); return }
        #expect(a.reason == .priceNotHeard)
    }

    @Test func materialsIncludedIsNotAFreeItem() throws {
        // Review: "included" with a price in the sentence does not make "no charge" a $0 line.
        let o = build("Tile, materials included, eighteen hundred.", [span("tile", price: "no charge")])
        #expect(onlyLine(o)?.price != 0)
    }

    @Test func aFreeStandingTubIsNotFree() throws {
        let o = build("Free-standing tub, we'll see.", [span("free-standing tub")])
        #expect(onlyLine(o) == nil)
    }

    @Test func unclearWordsOfAnotherItemDoNotReachThroughAnAnd() throws {
        let o = build("Vanity and top forty-two hundred, demo and haul-away depends.",
                      [span("vanity and top", price: "forty-two hundred"), span("demo and haul-away", kind: .unclear)])
        guard o.count == 2, case let .line(l) = o[0], case .ask = o[1] else { Issue.record("got \(o)"); return }
        #expect(l.price == 4200)
    }

    @Test(arguments: ["0", "$0", "zero", "zero dollars"])
    func zeroAsPriceWordsGivesAZeroLineWhenTheSentenceSaysFree(_ words: String) throws {
        // Live route run X008: the cloud model copied "0" for "I'll throw in the door stops".
        let l = try #require(onlyLine(build("I'll throw in the door stops.", [span("door stops", price: words)])))
        #expect(l.price == 0)
    }

    @Test func noChargeWordsGiveAZeroLine() throws {
        // A4 prompt: "Included / no charge / 'I'll throw it in' → add_line_item with price words 'no charge'".
        let l = try #require(onlyLine(build("And the towel bar, I'll throw that in.", [span("towel bar", price: "no charge")])))
        #expect(l.price == 0)
        #expect(l.unit == .lump)
    }

    @Test func noChargeWordsWithoutAnyFreeWordInTheSentenceAreNotAPrice() throws {
        let o = build("Towel bar goes by the door.", [span("towel bar", price: "no charge")])
        guard case let .ask(a) = o.first, o.count == 1 else { Issue.record("expected Ask now, got \(o)"); return }
        #expect(a.reason == .priceNotHeard)
    }

    @Test func priceWordsNotInTheSentenceAreNeverShownAsASum() throws {
        let o = build("Vanity and top, installed, forty-two hundred.", [span("vanity", price: "four thousand")])
        guard case let .ask(a) = o.first else { Issue.record("expected Ask now, got \(o)"); return }
        #expect(a.reason == .priceNotHeard)
        #expect(a.question == "Vanity: what was the price?")
    }

    @Test func selfCorrectionKeepsTheFinalRateAndQuantity() throws {
        let text = "Baseboard's two-fifty a foot... no, two and a quarter a foot, and there's maybe sixty feet."
        let l = try #require(onlyLine(build(text, [span("baseboard", price: "two and a quarter", unit: .ft, qty: "sixty feet")])))
        #expect(l.price == 2.25)
        #expect(l.qty == 60)
        #expect(l.totalCents == 13_500)
        #expect(l.confidence < 1)  // a correction lowers confidence
    }

    @Test func sentenceUnitBeatsTheModelUnit() throws {
        // Model said lump, but the sentence says "a foot": $8.50 a foot, not $850.
        let l = try #require(onlyLine(build("Trim is eight-fifty a foot, about forty feet.", [span("trim", price: "eight-fifty", unit: .lump, qty: "forty feet")])))
        #expect(l.unit == .ft)
        #expect(l.price == 8.5)
        #expect(l.qty == 40)
    }

    @Test func rateTheSentenceDoesNotSupportLowersConfidence() throws {
        // Model claims a per-foot rate the sentence never said: the line stays, confidence drops below the cloud threshold.
        let l = try #require(onlyLine(build("Shower door, eight-fifty.", [span("shower door", price: "eight-fifty", unit: .ft)]).filter { if case .line = $0 { true } else { false } }))
        #expect(l.price == 8.5)
        #expect(l.confidence < HYSConfig.default.cloudConfidenceThreshold)
    }

    @Test func rateWithoutQuantityAddsAnAskNowForTheQuantity() {
        let o = build("Tile is fourteen a foot, supply and install.", [span("tile", price: "fourteen", unit: .ft)])
        #expect(o.count == 2)
        guard case let .line(l) = o[0], case let .ask(a) = o[1] else { Issue.record("got \(o)"); return }
        #expect(l.price == 14)
        #expect(l.includesMaterial == true)
        #expect(a.reason == .missingQuantity)
        #expect(a.question == "Tile: how many feet?")
    }

    @Test func materialComesFromExplicitWordsOnly() throws {
        let labor = try #require(onlyLine(build("Paint is twelve hundred, labor only, you buy the paint.", [span("paint", price: "twelve hundred")])))
        #expect(labor.includesMaterial == false)
        let unsaid = try #require(onlyLine(build("Thirty-one hundred for the shower pan, all in.", [span("shower pan", price: "thirty-one hundred")])))
        #expect(unsaid.includesMaterial == nil)
    }

    @Test func notIncludedBecomesAnExcludedItemEvenIfTheModelCalledItALine() {
        let o = build("Gas line work, we sub that out, it's not in this price.", [span("gas line", kind: .line)])
        #expect(o == [.excluded(item: "gas line", sentenceId: "s1")])
    }

    @Test func spokenRangeBecomesAskNowWithBothEnds() {
        let o = build("Plus or minus, like, five to six thousand for the deck.", [span("deck", price: "six thousand")])
        guard case let .ask(a) = o.first, o.count == 1 else { Issue.record("got \(o)"); return }
        #expect(a.reason == .unclearPrice)
        #expect(a.question == "Deck: $5,000 to $6,000 — which is it?")
    }

    @Test func deferredPriceUsesTheModelQuestion() {
        let o = build("Tile we'll figure out once you pick it.", [span("tile", kind: .unclear, question: "Is tile material included, and what's the labor price?")])
        guard case let .ask(a) = o.first else { Issue.record("got \(o)"); return }
        #expect(a.reason == .unclearPrice)
        #expect(a.question == "Is tile material included, and what's the labor price?")
    }

    @Test func includedAtNoChargeIsAZeroLine() throws {
        let l = try #require(onlyLine(build("The caulking is included, no charge.", [span("caulking")])))
        #expect(l.price == 0)
        #expect(l.totalCents == 0)
    }

    @Test func twoItemsTwoPrices() {
        let o = build("Windows are, uh, sixteen hundred, and the exterior trim, call it five-fifty.", [span("windows", price: "sixteen hundred"), span("exterior trim", price: "five-fifty")])
        let prices = o.compactMap { if case let .line(l) = $0 { l.price } else { nil } }
        #expect(prices == [1600, 550])
    }

    @Test func smallTalkGivesNothing() {
        #expect(build("Nice house, how long have you been here?", []).isEmpty)
    }

    @Test func itemTheSentenceNeverMentionsLowersConfidence() throws {
        let l = try #require(onlyLine(build("Thirty-one hundred for the shower pan, all in.", [span("bathtub", price: "thirty-one hundred")])))
        #expect(l.confidence < HYSConfig.default.cloudConfidenceThreshold)
    }

    // Guards added after the first on-device batch (holdout X008, X031, X034, X054, X087, X078):
    // tuned on those errors, so they must be re-checked on HYS1's second independent set.
    @Test func throwInMeansIncludedAtNoCharge() throws {
        let l = try #require(onlyLine(build("I'll throw in the door stops.", [span("door stops")])))
        #expect(l.price == 0)
    }

    @Test func aConditionalPriceIsAQuestionNotALine() {
        let o = build("Could add two grand if the insulation's wet.", [span("insulation", price: "two grand")])
        guard case let .ask(a) = o.first, o.count == 1 else { Issue.record("got \(o)"); return }
        #expect(a.reason == .unclearPrice)
    }

    @Test func optionsAreAQuestionNotLines() {
        let o1 = build("Window options, vinyl's around three hundred, wood's more like six.", [span("window options", price: "six")])
        let o2 = build("Hardwood or LVP? Hardwood's eight bucks a foot, LVP is four.", [span("hardwood", price: "eight bucks", unit: .ft), span("lvp", price: "four", unit: .ft)])
        #expect(o1.allSatisfy { if case .ask = $0 { true } else { false } })
        #expect(o2.allSatisfy { if case .ask = $0 { true } else { false } })
        #expect(!o2.isEmpty)
    }

    @Test(arguments: [
        ("I'll set the new vanity top for, like, two-twenty.", "vanity top", 220.0),
        ("Six hundred to R&R the baseboard in the hallway.", "baseboard", 600.0),
        ("Bathroom exhaust fan, ducted out the roof, six-ten.", "exhaust fan", 610.0),
    ])
    func modelHedgedButTheSentenceHasOneFirmPrice(_ text: String, _ item: String, _ price: Double) throws {
        let l = try #require(onlyLine(build(text, [span(item, kind: .unclear)])))
        #expect(l.price == price)
        #expect(l.confidence < 1)
    }

    // Independent review findings (2026-11-24).
    @Test func aPartialCopyOfThePriceIsNotAPrice() {
        let o = build("Demo is fourteen thousand two hundred.", [span("demo", price: "two hundred")])
        guard case let .ask(a) = o.first, o.count == 1 else { Issue.record("got \(o)"); return }
        #expect(a.reason == .priceNotHeard)
    }

    @Test func theUnitComesFromThisPriceNotFromANeighbour() throws {
        let o = build("Paint 25 each, trim 5 a foot.", [span("paint", price: "25")])
        guard case let .line(l) = o.first else { Issue.record("got \(o)"); return }
        #expect(l.unit == .each)
        #expect(l.price == 25)
    }

    @Test func aRangeOnlyTouchesTheItemItBelongsTo() {
        let o = build("Tile's eight to ten a square foot and the vanity is twelve hundred.", [span("tile", price: "eight to ten", unit: .sqft), span("vanity", price: "twelve hundred")])
        #expect(o.count == 2)
        guard case let .ask(a) = o[0], case let .line(l) = o[1] else { Issue.record("got \(o)"); return }
        #expect(a.reason == .unclearPrice)
        #expect(l.price == 1200)
    }

    @Test func aDurationRangeIsNotAPrice() throws {
        let l = try #require(onlyLine(build("It's a 2 to 3 day job, demo is 4000.", [span("demo", price: "4000")])))
        #expect(l.price == 4000)
    }

    @Test func notIncludedIsNeverAZeroLine() {
        let o = build("Paint is 4000, the permit's not included.", [span("paint", price: "4000"), span("permit")])
        #expect(o.count == 2)
        guard case let .line(l) = o[0] else { Issue.record("got \(o)"); return }
        #expect(l.price == 4000)
        #expect(o[1] == .excluded(item: "permit", sentenceId: "s1"))
    }

    @Test func aPricedItemThatIsNotIncludedIsExcluded() {
        #expect(build("The $200 permit isn't included.", [span("permit", price: "$200")]) == [.excluded(item: "permit", sentenceId: "s1")])
    }

    @Test func holdoutGoldSpansRebuildTheGoldPrices() throws {
        // Feeding gold item names with the gold price words (taken from the sentence by the normalizer)
        // must give back every gold price on the independent HYS1 holdout: the code path is lossless.
        var n = 0, ok = 0
        let b = LineBuilder(rules: .default)
        for r in try Fixtures.jsonl("hys1/holdout.jsonl") {
            let text = r["text"] as! String
            let amounts = SpokenNumber.amounts(in: text)
            for g in r["gold"] as! [[String: Any]] where g["type"] as? String == "line" {
                guard let p = g["price"] as? Double, p > 0, let a = amounts.first(where: { $0.value == p }) else { continue }
                let unit = RateUnit(rawValue: g["unit"] as? String ?? "lump") ?? .lump
                n += 1
                let o = b.outcomes(sentence: Sentence(id: r["id"] as! String, text: text), spans: [ModelSpan(kind: .line, item: g["item"] as! String, scope: nil, priceWords: String(text[a.range]), unit: unit, qtyWords: "", question: nil)])
                if o.contains(where: { if case let .line(l) = $0 { l.price == p } else { false } }) { ok += 1 }
            }
        }
        #expect(n == 129)
        #expect(ok == n, "lossless code path expected, got \(ok)/\(n)")
    }
}

@Suite("Compound items — one priced thing the model named twice is one line (reg:1c624e6c)")
struct CompoundItemTests {
    @Test func everyFixtureCase() throws {
        let root = try JSONSerialization.jsonObject(with: Fixtures.data("compound-items.json")) as! [String: Any]
        let cases = root["cases"] as! [[String: Any]]
        #expect(cases.count >= 7)
        for c in cases {
            let name = c["name"] as! String
            let text = c["text"] as! String
            let spans = (c["spans"] as! [[String: Any]]).map {
                ModelSpan(kind: .line, item: $0["item"] as! String, scope: nil, priceWords: $0["price_words"] as! String,
                          unit: RateUnit(rawValue: $0["unit"] as! String)!, qtyWords: "", question: nil)
            }
            let lines = LineBuilder(rules: .default).outcomes(sentence: Sentence(id: "s", text: text), spans: spans).compactMap { o -> [String]? in
                if case let .line(l) = o { return [l.item, String(l.price), l.unit.rawValue] } else { return nil }
            }
            let expected = (c["lines"] as! [[Any]]).map { [$0[0] as! String, String(($0[1] as! NSNumber).doubleValue), $0[2] as! String] }
            #expect(lines == expected, "\(name)")
        }
    }

    @Test func twoItemsCopyingTheSamePriceWordsAreOneLine() {
        // Live bridge run 25.11 (05:21Z): for "The vanity and top installed 4200." Apple FM called add_line_item twice
        // ("Top", "Vanity") with the same price words; the screen showed $4,200 twice. Was a known issue (355b257).
        let s = Sentence(id: "A2", text: "The vanity and top installed 4200.")
        let spans = ["Top", "Vanity"].map {
            ModelSpan(kind: .line, item: $0, scope: nil, priceWords: "4200", unit: .lump, qtyWords: "", question: nil)
        }
        let prices = LineBuilder(rules: .default).outcomes(sentence: s, spans: spans).compactMap { o -> Double? in
            if case let .line(l) = o { return l.price } else { return nil }
        }
        #expect(prices == [4200])
    }
}
