import Foundation
import FoundationModels
import Testing
import HYSCore
@testable import HYSTools

/// Calls a real tool the way a model would: arguments arrive as generated JSON.
private func call<T: Tool>(_ tool: T, _ json: String) async throws -> String where T.Output == String {
    try await tool.call(arguments: T.Arguments(GeneratedContent(json: json)))
}

@Suite("Tools — the model copies words through our own tools, code does the rest")
struct ToolsTests {
    @Test func toolNamesMatchTheContract() {
        let c = SentenceCollector(sentence: Sentence(id: "s", text: "x"))
        #expect(AddLineItem(collector: c).name == "add_line_item")
        #expect(TickChecklist(collector: c).name == "tick_checklist")
        #expect(FlagUnclear(collector: c).name == "flag_unclear")
    }

    @Test func addLineItemOn850AFootBecomesAskNow() async throws {
        let c = SentenceCollector(sentence: Sentence(id: "H018", text: "Base sports, 850 a foot, maybe 120 feet."))
        let reply = try await call(AddLineItem(collector: c), #"{"item":"baseboards","price_words":"850","unit":"ft","qty_words":"120 feet","material":"not_said"}"#)
        #expect(reply == "noted")
        let o = await c.outcomes(rules: .default)
        guard case let .ask(a) = o.first, o.count == 1 else { Issue.record("got \(o)"); return }
        #expect(a.suggestedPrice == 8.5)
    }

    @Test func addLineItemGivesALineWithCodeComputedPrice() async throws {
        let c = SentenceCollector(sentence: Sentence(id: "s1", text: "Vanity and top, installed, forty-two hundred."))
        _ = try await call(AddLineItem(collector: c), #"{"item":"vanity and top","price_words":"forty-two hundred","unit":"lump","qty_words":"","material":"not_said"}"#)
        let o = await c.outcomes(rules: .default)
        guard case let .line(l) = o.first else { Issue.record("got \(o)"); return }
        #expect(l.price == 4200)
    }

    @Test func materialFromTheModelIsIgnoredWithoutExplicitWords() async throws {
        // The measured A4 tool asks the model about material; code still decides it from explicit words only.
        let c = SentenceCollector(sentence: Sentence(id: "s1", text: "Vanity and top, installed, forty-two hundred."))
        _ = try await call(AddLineItem(collector: c), #"{"item":"vanity and top","price_words":"forty-two hundred","unit":"lump","qty_words":"","material":"yes"}"#)
        guard case let .line(l) = await c.outcomes(rules: .default).first else { Issue.record("no line"); return }
        #expect(l.includesMaterial == nil)
    }

    @Test func toolsPromptIsTheMeasuredA4Prompt() {
        // tools_span is the default because A4 won the core measurement with exactly this prompt.
        // Changing it means measuring again (docs/core/heard-you-say, HYS1).
        #expect(Prompts.tools == """
        You turn one sentence a contractor says during a home walkthrough into estimate records by calling tools.
        - A firm price for a piece of work → call add_line_item once per item (two items with two prices → two calls). Copy the price words exactly; never convert them.
        - An item without one firm price → call flag_unclear: deferred ('we'll figure out'), a range, a conditional add-on ('if the joists are bad, add a grand'), or two options with two prices.
        - Something the homeowner must handle or that is not included → call tick_checklist with status owner.
        - Included / no charge / 'I'll throw it in' → add_line_item with price words 'no charge'.
        - Small talk with no item → call no tool.
        - If the contractor corrects a number, call add_line_item ONCE with the final price words only.
        After calling tools, reply with the single word: done.
        """)
    }

    @Test func priceWordsMissingFromTheSentenceAreSentBackToTheModel() async throws {
        let c = SentenceCollector(sentence: Sentence(id: "s1", text: "Vanity and top, installed, forty-two hundred."))
        let reply = try await call(AddLineItem(collector: c), #"{"item":"vanity","price_words":"4200 dollars","unit":"lump","qty_words":"","material":"not_said"}"#)
        #expect(reply.contains("not in the sentence"))
    }

    @Test func repeatedCallForTheSameItemKeepsTheLastOne() async throws {
        let c = SentenceCollector(sentence: Sentence(id: "s1", text: "Vanity is three thousand, no, make it thirty-two hundred."))
        _ = try await call(AddLineItem(collector: c), #"{"item":"vanity","price_words":"three thousand","unit":"lump","qty_words":"","material":"not_said"}"#)
        _ = try await call(AddLineItem(collector: c), #"{"item":"Vanity","price_words":"thirty-two hundred","unit":"lump","qty_words":"","material":"not_said"}"#)
        let prices = await c.outcomes(rules: .default).compactMap { if case let .line(l) = $0 { l.price } else { nil } }
        #expect(prices == [3200])
    }

    @Test func flagUnclearBecomesAskNowWithTheModelQuestion() async throws {
        let c = SentenceCollector(sentence: Sentence(id: "s1", text: "Tile we'll figure out once you pick it."))
        _ = try await call(FlagUnclear(collector: c), #"{"item":"tile","question":"Tile: is material included?"}"#)
        let o = await c.outcomes(rules: .default)
        #expect(o == [.ask(AskNow(item: "tile", question: "Tile: is material included?", reason: .unclearPrice, sentenceId: "s1"))])
    }

    @Test func tickChecklistOwnerExcludesTheItemAndTicksTheChecklist() async throws {
        let c = SentenceCollector(sentence: Sentence(id: "s1", text: "Permit's on you."), checklist: .bathroomFallback)
        _ = try await call(TickChecklist(collector: c), #"{"item":"permit","status":"owner"}"#)
        #expect(await c.outcomes(rules: .default) == [.excluded(item: "permit", sentenceId: "s1")])
        #expect(await c.checklist?.item("permit")?.owner == true)
    }

    @Test func tickChecklistCoveredOnlyTicks() async throws {
        let c = SentenceCollector(sentence: Sentence(id: "s1", text: "Haul-away is in the demo number."), checklist: .bathroomFallback)
        _ = try await call(TickChecklist(collector: c), #"{"item":"haul-away","status":"covered"}"#)
        #expect(await c.outcomes(rules: .default).isEmpty)
        #expect(await c.checklist?.item("haul-away")?.covered == true)
    }

    @Test func generatedSpanListMapsToModelSpans() throws {
        let out = try SpanList(GeneratedContent(json: #"{"records":[{"kind":"line","item":"trim","price_words":"five-fifty","unit":"lump","qty_words":""},{"kind":"unclear","item":"tile","price_words":"","unit":"lump","qty_words":""}]}"#))
        #expect(out.modelSpans == [
            ModelSpan(kind: .line, item: "trim", scope: nil, priceWords: "five-fifty", unit: .lump, qtyWords: "", question: nil),
            ModelSpan(kind: .unclear, item: "tile", scope: nil, priceWords: "", unit: .lump, qtyWords: "", question: nil),
        ])
    }
}
