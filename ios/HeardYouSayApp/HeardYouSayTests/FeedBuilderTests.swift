import Foundation
import Testing
import HYSCore
import HYSTools
@testable import HeardYouSay

private func result(_ outcomes: [Outcome], source: InferenceSource = .device, needsCheck: Bool = false, cloudChecked: Bool = false) -> SentenceResult {
    var r = SentenceResult(outcomes: outcomes, source: source, escalated: false, deviceError: nil, cloudError: nil, checklist: nil, milliseconds: 1)
    r.needsCheck = needsCheck
    r.cloudChecked = cloudChecked
    return r
}

private func lump(_ item: String, _ price: Double) -> Outcome {
    .line(LineItem(id: "L-\(item)", item: item, scope: nil, qty: nil, unit: .lump, price: price, includesMaterial: nil, confidence: 1, sentenceId: "s1"))
}

@Suite("Feed — what the screen shows for a sentence comes only from the parser's outcomes")
struct FeedBuilderTests {
    @Test func theFirstLineSaysAddedToYourEstimateAndLaterOnesSayAdded() {
        let first = FeedBuilder.bubbles(for: result([lump("vanity and top", 4200)]), phase: .done, firstAdded: true)
        #expect(first.map(\.text) == ["Added to your estimate ·\nVanity and top · $4,200"])
        #expect(first.map(\.kind) == [.added])
        let later = FeedBuilder.bubbles(for: result([lump("toilet", 650)]), phase: .done, firstAdded: false)
        #expect(later.map(\.text) == ["Added · Toilet · $650"])
    }

    @Test func aRateWithAQuantityShowsTheMathAndARateWithoutOneShowsTheRate() {
        let withQty = LineItem(item: "baseboard", scope: nil, qty: 60, unit: .ft, price: 3.5, includesMaterial: nil, confidence: 1, sentenceId: "s")
        let noQty = LineItem(item: "tile", scope: nil, qty: nil, unit: .sqft, price: 14, includesMaterial: nil, confidence: 1, sentenceId: "s")
        let free = LineItem(item: "haul-away", scope: nil, qty: nil, unit: .lump, price: 0, includesMaterial: nil, confidence: 1, sentenceId: "s")
        #expect(FeedBuilder.amount(withQty) == "60 ft × $3.50 = $210")
        #expect(FeedBuilder.amount(noQty) == "$14 a square foot")
        #expect(FeedBuilder.amount(free) == "no charge")
    }

    @Test func anUnclearItemIsListedWithoutAPriceAndBecomesAnAskNow() {
        let r = result([.ask(AskNow(item: "tile", question: "Is material included?", reason: .unclearPrice, sentenceId: "s3"))], needsCheck: true)
        let b = FeedBuilder.bubbles(for: r, phase: .done, firstAdded: false)
        #expect(b.map(\.kind) == [.notPriced, .ask])
        #expect(b.map(\.text) == ["Added · Tile · not priced yet", "Ask now: tile — is material included?"])
        #expect(b[0].needsCheck)
    }

    @Test func askNowCardsKeepTheParsersQuestion() {
        let asks: [AskNow] = [
            AskNow(item: "$8,500", question: "$8,500: what is it for?", reason: .priceWithoutItem, suggestedPrice: 8500),
            AskNow(item: "vanity", question: "Vanity: $4,200 or $450?", reason: .cloudDisagrees),
            AskNow(item: "baseboards", question: "Baseboards: did you mean $8.50 a foot?", reason: .implausiblePrice),
            AskNow(item: "permit", question: "Permit: is it in the price?", reason: .notCovered),
            AskNow(item: "GFCI", question: "GFCI: is it in the price?", reason: .materialUnknown),
        ]
        #expect(asks.map(FeedBuilder.askText) == [
            "Ask now: $8,500 — what is it for?",
            "Ask now: vanity — $4,200 or $450?",
            "Ask now: baseboards — did you mean $8.50 a foot?",
            "Ask now: permit — not mentioned yet",
            "Ask now: gfci — is it in the price?",
        ])
    }

    @Test func aQuestionableSentenceMarksItsLinesWithAQuestionMark() {
        let b = FeedBuilder.bubbles(for: result([lump("shower door", 850)], needsCheck: true), phase: .done, firstAdded: false)
        #expect(b.first?.needsCheck == true)
        let clean = FeedBuilder.bubbles(for: result([lump("shower door", 850)]), phase: .done, firstAdded: false)
        #expect(clean.first?.needsCheck == false)
    }

    @Test func eachLineSaysWhoAnswered() {
        func tag(_ r: SentenceResult, _ phase: EntryPhase = .done) -> SourceTag? { FeedBuilder.bubbles(for: r, phase: phase, firstAdded: false).first?.source }
        #expect(tag(result([lump("toilet", 650)])) == .device)
        #expect(tag(result([lump("toilet", 650)]), .checking) == .checking)
        #expect(tag(result([lump("toilet", 650)], cloudChecked: true)) == .cloudAgreed)
        #expect(tag(result([lump("toilet", 650)], source: .cloud("gemini-3.5-flash-lite"), cloudChecked: true)) == .cloud)
    }

    @Test func anExcludedItemIsNotedAsNotInThePrice() {
        let b = FeedBuilder.bubbles(for: result([.excluded(item: "permit", sentenceId: "s")]), phase: .done, firstAdded: false)
        #expect(b.map(\.text) == ["Not in this price · Permit"])
    }

    @Test func thePriceTheContractorSaidIsHighlightedButAMeasureIsNot() {
        let text = "Baseboard is three-fifty a foot, about 120 feet, and the vanity forty-two hundred."
        let spans = FeedBuilder.priceRanges(in: text).map { String(text[$0]) }
        #expect(spans == ["three-fifty", "forty-two hundred"])
    }

    @Test func itemsNobodyMentionedAreAskedAboutInOneCard() {
        let one = [AskNow(item: "permit", question: "Permit: is it in the price?", reason: .notCovered)]
        #expect(FeedBuilder.closingText(one) == "Ask now: permit — not mentioned yet")
        let many = ["demo", "haul-away", "permit"].map { AskNow(item: $0, question: "", reason: .notCovered) }
        #expect(FeedBuilder.closingText(many) == "Ask now: demo, haul-away, permit — not mentioned yet")
        #expect(FeedBuilder.closingText([]) == nil)
    }

    @Test func smallTalkShowsNoBubbles() {
        #expect(FeedBuilder.bubbles(for: result([]), phase: .done, firstAdded: true).isEmpty)
    }
}
