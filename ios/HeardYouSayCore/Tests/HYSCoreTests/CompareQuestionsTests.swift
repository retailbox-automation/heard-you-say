import Foundation
import Testing
@testable import HYSCore

private struct QuestionCase {
    let name: String
    let comparison: Comparison
    let biggest: BiggestDifference?
    let a: [String]
    let b: [String]

    static func load() throws -> [QuestionCase] {
        let root = try JSONSerialization.jsonObject(with: Fixtures.data("compare-questions.json")) as! [String: Any]
        return try (root["cases"] as! [[String: Any]]).map { c in
            let big = (c["biggest"] as? [String: Any]).map {
                BiggestDifference(row: $0["row"] as! Int, higher: CompareSide(rawValue: $0["higher"] as! String)!, cents: Int64($0["cents"] as! Int))
            }
            let q = c["questions"] as! [String: [String]]
            return QuestionCase(name: c["name"] as! String,
                                comparison: try JSONDecoder().decode(Comparison.self, from: JSONSerialization.data(withJSONObject: c["comparison"]!)),
                                biggest: big, a: q["A"]!, b: q["B"]!)
        }
    }
}

@Suite("Questions for tomorrow — written by code from the comparison rows (shared fixture with web/core)")
struct CompareQuestionsTests {
    @Test func everyFixtureCaseGivesTheSameBiggestDifferenceAndQuestionsAsTypeScript() throws {
        let cases = try QuestionCase.load()
        #expect(cases.count >= 5)
        for c in cases {
            #expect(CompareQuestions.biggestDifference(c.comparison) == c.biggest, "\(c.name)")
            #expect(CompareQuestions.questions(for: .a, c.comparison) == c.a, "\(c.name)")
            #expect(CompareQuestions.questions(for: .b, c.comparison) == c.b, "\(c.name)")
        }
    }
}

@Suite("Compare screen — everything on it comes from the Comparison")
struct CompareSummaryTests {
    private func eveningA() throws -> Comparison {
        try QuestionCase.load()[0].comparison
    }

    @Test func totalsAndOpenLinesPerContractor() throws {
        let s = CompareSummary.make(try eveningA())
        #expect(s.a == CompareSummary.Side(label: "Contractor A", total: "$11,700", detail: "6 lines, all priced"))
        #expect(s.b == CompareSummary.Side(label: "Contractor B", total: "$9,730", detail: "4 lines priced · 2 open"))
    }

    @Test func rowsShowAmountsOrWhatIsMissing() throws {
        let s = CompareSummary.make(try eveningA())
        #expect(s.rows.map(\.item) == ["Vanity + top, installed", "Toilet, new, installed", "Tile", "Demo + haul-away", "Permit", "Shower glass door"])
        #expect(s.rows[0].a == .amount("$4,200") && s.rows[0].b == .amount("$3,650"))
        #expect(s.rows[2].b == .notPriced)
        #expect(s.rows[4].b == .notMentioned)
    }

    @Test func onlyTheBiggestDifferenceIsMarked() throws {
        let s = CompareSummary.make(try eveningA())
        #expect(s.rows.map(\.isBiggestDifference) == [false, false, false, false, false, true])
        #expect(s.rows[5].note == "B is $1,700 higher")
        #expect(s.rows.dropLast().allSatisfy { $0.note == nil })
    }

    @Test func questionsGoToTheContractorWithMoreOpenThings() throws {
        let s = CompareSummary.make(try eveningA())
        #expect(s.askTitle == "Ask Contractor B tomorrow")
        #expect(s.askSide == .b)
        #expect(s.questions == ["Permit — is it included?", "Tile — how much?", "Shower glass door — why $1,700 more?"])
    }

    @Test func noQuestionsNoCard() throws {
        let c = try #require(QuestionCase.load().first { $0.name == "nothing to compare" }).comparison
        let s = CompareSummary.make(c)
        #expect(s.askTitle == nil)
        #expect(s.questions.isEmpty)
        #expect(s.a.detail == "no lines")
    }

    @Test func askedLinesAreNotPricedAndExcludedLinesSayExcluded() throws {
        let c = try #require(QuestionCase.load().first { $0.name.hasPrefix("asked and excluded") }).comparison
        let s = CompareSummary.make(c)
        #expect(s.rows.map(\.a) == [.amount("$4,200"), .notPriced, .excluded, .notMentioned, .excluded])
        #expect(s.rows.map(\.b) == [.amount("$3,650"), .amount("$540"), .amount("$300"), .amount("$250"), .notMentioned])
        // Excluded lines are settled, not open.
        #expect(s.a.detail == "1 line priced · 2 open")
        #expect(s.b.detail == "4 lines priced · 1 open")
        #expect(s.askTitle == "Ask Contractor A tomorrow")
        #expect(s.questions == ["Permit — is it included?", "Floor tile labor — how much?", "Vanity — why $550 more?"])
    }

    @Test func theCloudCaptionSaysWhatTheCodeDoes() {
        // The model only matches item names; every amount comes from the homeowner's own lines.
        #expect(CompareSummary.cloudCaption == "Matched in the cloud · amounts from your lines")
    }

    @Test func oneLineIsSingular() throws {
        let c = try QuestionCase.load()[3].comparison
        let s = CompareSummary.make(c)
        #expect(s.a.detail == "1 line priced · 1 open")
    }
}

@Suite("Confirmation draft — a plain template built by code from the bid and the questions")
struct ConfirmationDraftTests {
    @Test func listsTheLinesTheTotalAndTheQuestions() throws {
        let json = #"{"label":"Contractor B","total_cents":509000,"lines":[{"id":"b1","item":"vanity","unit":"lump","price":3900,"total_cents":390000},{"id":"b2","item":"tile","unit":"sq ft","price":14,"qty":85,"total_cents":119000},{"id":"b3","item":"baseboard","unit":"ft","price":3}]}"#
        let bid = try JSONDecoder().decode(CloudBid.self, from: Data(json.utf8))
        let d = ConfirmationDraft.make(bid: bid, questions: ["Permit — is it included?"])
        #expect(d.subject == "Confirming what we discussed at the walkthrough")
        #expect(d.body.contains("- vanity: $3,900\n- tile: $14 a sq ft × 85 = $1,190\n- baseboard: $3 a foot (quantity not said)\nTotal: $5,090"))
        #expect(d.body.contains("Could you also confirm:\n- Permit — is it included?"))
    }
}
