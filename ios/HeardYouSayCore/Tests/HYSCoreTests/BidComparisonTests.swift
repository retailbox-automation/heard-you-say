import Foundation
import Testing
@testable import HYSCore

/// A stand-in for the cloud pairing model: returns a queued JSON answer and records every prompt.
private actor ScriptedPairing: PairingModel {
    nonisolated let name = "m"
    private var answers: [Result<Data, Error>]
    private(set) var prompts: [(prompt: String, system: String)] = []

    init(_ answers: [Result<Data, Error>]) { self.answers = answers }

    func pairJSON(prompt: String, system: String) async throws -> Data {
        prompts.append((prompt, system))
        return try answers.removeFirst().get()
    }
}

private struct Case {
    let name: String
    let bidA: CloudBid?
    let bidB: CloudBid?
    let answer: Data
    let prompt: String
    let comparison: Comparison
    let problems: [String]
}

private struct CompareFixture {
    let system: String
    let promptVersion: Int
    let bidA: CloudBid
    let bidB: CloudBid
    let cases: [Case]

    static func load() throws -> CompareFixture {
        let root = try JSONSerialization.jsonObject(with: Fixtures.data("compare.json")) as! [String: Any]
        func data(_ o: Any) throws -> Data { try JSONSerialization.data(withJSONObject: o) }
        let dec = JSONDecoder()
        let cases = try (root["cases"] as! [[String: Any]]).map { c in
            Case(name: c["name"] as! String,
                 bidA: try c["bid_a"].map { try dec.decode(CloudBid.self, from: data($0)) },
                 bidB: try c["bid_b"].map { try dec.decode(CloudBid.self, from: data($0)) },
                 answer: try data(c["model_answer"]!),
                 prompt: c["prompt"] as! String,
                 comparison: try dec.decode(Comparison.self, from: data(c["comparison"]!)),
                 problems: c["problems"] as! [String])
        }
        return CompareFixture(system: root["system"] as! String, promptVersion: root["prompt_version"] as! Int,
                              bidA: try dec.decode(CloudBid.self, from: data(root["bid_a"]!)),
                              bidB: try dec.decode(CloudBid.self, from: data(root["bid_b"]!)), cases: cases)
    }
}

@Suite("Bid comparison — the cloud model only pairs line ids; every number comes from the bids (shared fixture with web/core)")
struct BidComparisonTests {
    @Test func systemPromptAndVersionAreTheOnesOfTheWebCore() throws {
        let f = try CompareFixture.load()
        #expect(BidComparison.system == f.system)
        #expect(BidComparison.promptVersion == f.promptVersion)
    }

    @Test func everyFixtureCaseGivesTheSamePromptRowsTotalsAndProblemsAsTypeScript() async throws {
        let f = try CompareFixture.load()
        #expect(f.cases.count >= 5)
        for c in f.cases {
            let model = ScriptedPairing([.success(c.answer)])
            let r = try await BidComparison.compare(c.bidA ?? f.bidA, c.bidB ?? f.bidB, model: model)
            let sent = await model.prompts
            #expect(sent.map(\.prompt) == [c.prompt], "\(c.name)")
            #expect(sent.map(\.system) == [f.system], "\(c.name)")
            #expect(r.comparison == c.comparison, "\(c.name)")
            #expect(r.problems == c.problems, "\(c.name)")
            #expect(r.model == "m")
        }
    }

    @Test func thePromptCarriesItemNamesAndUnitsButNoAmounts() throws {
        let f = try CompareFixture.load()
        let p = BidComparison.prompt(f.bidA, f.bidB)
        #expect(p.contains("vanity and top"))
        #expect(p.contains("unit sq ft"))
        #expect(!p.contains("4200") && !p.contains("4,200") && !p.contains("1062"))
    }

    @Test func aModelFailureIsThrownNotHiddenBehindAnEmptyComparison() async throws {
        let f = try CompareFixture.load()
        let model = ScriptedPairing([.failure(NSError(domain: "t", code: 429, userInfo: [NSLocalizedDescriptionKey: "429 RESOURCE_EXHAUSTED"]))])
        await #expect(throws: (any Error).self) { try await BidComparison.compare(f.bidA, f.bidB, model: model) }
    }

    @Test func malformedPairsAreSkippedLikeTheWebCore() {
        let json = Data(#"{"pairs":[1,"x",{"item":7,"a_id":"a1","b_id":2},{"item":"tile","a_id":"a2","b_id":"b2"}]}"#.utf8)
        #expect(BidComparison.pairs(fromJSON: json) == [BidPair(item: nil, aId: "a1", bId: nil), BidPair(item: "tile", aId: "a2", bId: "b2")])
        #expect(BidComparison.pairs(fromJSON: Data("not json".utf8)).isEmpty)
    }
}
