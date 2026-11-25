import Foundation
import Testing
import HYSCore
import HYSTools
@testable import HeardYouSay

/// A pairing model that answers with fixed JSON and counts its calls.
private actor FixedPairing: PairingModel {
    nonisolated let name = "gemini-test"
    let answer: Data
    private(set) var calls = 0

    init(_ json: String) { answer = Data(json.utf8) }

    func pairJSON(prompt: String, system: String) async throws -> Data {
        calls += 1
        return answer
    }
}

@MainActor
private func walkthrough() -> WalkthroughModel {
    let device = ScriptedSentenceModel(.device, Bath.script)
    let m = WalkthroughModel(config: .default, models: SentenceModels(hybrid: device, localOnly: device, cloud: nil), ledger: CallLedger(),
                             online: { true }, defaults: UserDefaults(suiteName: "hys-test-\(UUID().uuidString)")!)
    m.checkPricesInCloud = false
    return m
}

@MainActor
@Suite("Evening — the second contractor and the comparison screen")
struct CompareModelTests {
    @Test func theSecondContractorStartsFreshAndTheFirstIsKeptForTheEvening() async {
        let m = walkthrough()
        m.autoConfirm = true
        m.receive(.final(text: Bath.vanity, start: 0, end: 1))
        await m.waitUntilIdle()
        #expect(m.compareBids == nil)
        await m.startNextContractor()
        #expect(m.contractor == "Contractor B")
        #expect(m.entries.isEmpty)
        #expect(m.estimate.lines.isEmpty)
        #expect(m.earlierWalkthroughs.map(\.label) == ["Contractor A"])
        m.receive(.final(text: Bath.toilet, start: 0, end: 1))
        await m.waitUntilIdle()
        let bids = m.compareBids
        #expect(bids?.a.label == "Contractor A")
        #expect(bids?.a.lines.map(\.item) == ["vanity and top"])
        #expect(bids?.b.lines.map(\.item) == ["toilet"])
    }

    @Test func onlyConfirmedLinesAreCompared() async {
        let m = walkthrough()
        m.receive(.final(text: Bath.vanity, start: 0, end: 1))
        await m.waitUntilIdle()
        await m.startNextContractor()
        #expect(m.compareBids?.a.lines.isEmpty == true)
        let c = CompareModel()
        await c.run(bids: m.compareBids, pairing: FixedPairing(#"{"pairs":[]}"#), cloudReachable: true)
        #expect(c.state == .failed(CompareModel.needsLines))
    }

    @Test func theScreenIsBuiltByCodeFromTheBidsAfterOnePairingCall() async throws {
        let m = walkthrough()
        m.autoConfirm = true
        m.receive(.final(text: Bath.vanity, start: 0, end: 1))
        await m.waitUntilIdle()
        await m.startNextContractor()
        m.receive(.final(text: Bath.toilet, start: 0, end: 1))
        await m.waitUntilIdle()
        let bids = try #require(m.compareBids)
        // The model matched nothing: every line is listed once, as missing on the other side.
        let pairing = FixedPairing(#"{"pairs":[]}"#)
        let c = CompareModel()
        await c.run(bids: bids, pairing: pairing, cloudReachable: true)
        #expect(await pairing.calls == 1)
        guard case let .ready(s) = c.state else { Issue.record("expected a comparison, got \(c.state)"); return }
        #expect(s.a == CompareSummary.Side(label: "Contractor A", total: "$4,200", detail: "1 line priced · 1 open"))
        #expect(s.b == CompareSummary.Side(label: "Contractor B", total: "$650", detail: "1 line priced · 1 open"))
        #expect(s.rows.map(\.b) == [.notMentioned, .amount("$650")])
        #expect(c.problems == ["model matched no lines"])
        #expect(c.draft?.body.contains("Total:") == true)
    }

    @Test func withoutTheCloudNothingIsSent() async throws {
        let m = walkthrough()
        m.autoConfirm = true
        m.receive(.final(text: Bath.vanity, start: 0, end: 1))
        await m.waitUntilIdle()
        await m.startNextContractor()
        m.receive(.final(text: Bath.toilet, start: 0, end: 1))
        await m.waitUntilIdle()
        let pairing = FixedPairing(#"{"pairs":[]}"#)
        let offline = CompareModel()
        await offline.run(bids: m.compareBids, pairing: pairing, cloudReachable: false)
        #expect(offline.state == .failed(CompareModel.needsNetwork))
        let noFirebase = CompareModel()
        await noFirebase.run(bids: m.compareBids, pairing: nil, cloudReachable: true)
        #expect(noFirebase.state == .failed(CompareModel.needsFirebase))
        #expect(await pairing.calls == 0)
    }
}
