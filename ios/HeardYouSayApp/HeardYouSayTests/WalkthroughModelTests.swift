import Foundation
import Testing
import HYSCore
import HYSTools
@testable import HeardYouSay

private struct Rig {
    let hybrid: ScriptedSentenceModel
    let local: ScriptedSentenceModel
    let cloud: ScriptedSentenceModel
    let ledger = CallLedger()

    init(deviceScript: [String: [ModelSpan]] = Bath.script, cloudScript: [String: [ModelSpan]] = Bath.script) {
        hybrid = ScriptedSentenceModel(.device, deviceScript)
        local = ScriptedSentenceModel(.device, deviceScript)
        cloud = ScriptedSentenceModel(.cloud("gemini-3.5-flash-lite"), cloudScript)
    }

    var models: SentenceModels { SentenceModels(hybrid: hybrid, localOnly: local, cloud: cloud) }

    @MainActor func walkthrough(checkPrices: Bool?, online: Bool = true) -> WalkthroughModel {
        let defaults = UserDefaults(suiteName: "hys-test-\(UUID().uuidString)")!
        let m = WalkthroughModel(config: .default, models: models, ledger: ledger, online: { online }, defaults: defaults)
        if let checkPrices { m.checkPricesInCloud = checkPrices }
        return m
    }
}

@MainActor
@Suite("Walkthrough — the app's own wiring of the parser, switch, counters and transcript events")
struct WalkthroughModelTests {
    @Test func theCloudCheckSwitchIsOnByDefault() {
        #expect(Rig().walkthrough(checkPrices: nil).checkPricesInCloud)
    }

    @Test func aLaunchArgumentNOTurnsTheSwitchOff() {
        // `-HYSCheckPricesInCloud NO` reaches UserDefaults (argument domain) as the string "NO", not a Bool.
        let defaults = UserDefaults(suiteName: "hys-test-\(UUID().uuidString)")!
        defaults.set("NO", forKey: WalkthroughModel.switchKey)
        let rig = Rig()
        let m = WalkthroughModel(config: .default, models: rig.models, ledger: rig.ledger, online: { true }, defaults: defaults)
        #expect(!m.checkPricesInCloud)
    }

    @Test func switchOffMakesNoCloudOrHybridCallsWhileLinesStillAppear() async {
        let rig = Rig()
        let m = rig.walkthrough(checkPrices: false)
        for s in Bath.sentences { m.receive(.final(text: s, start: 0, end: 1)) }
        await m.waitUntilIdle()

        #expect(await rig.cloud.prompts.isEmpty)
        #expect(await rig.hybrid.prompts.isEmpty)
        #expect(rig.ledger.snapshot.cloud == 0)
        #expect(rig.ledger.snapshot.hybrid == 0)
        #expect(await rig.local.prompts.count == Bath.sentences.count)
        #expect(m.estimate.lines.map(\.price) == [4200, 650, 3.5])
        #expect(m.heardTotalCents == 4200_00 + 650_00 + 210_00)
        #expect(m.sentencesHeard == 5)
        #expect(m.sentencesSent == 0)
    }

    @Test func switchOnChecksEverySentenceWithANumberInTheCloudAndSaysSo() async {
        let rig = Rig()
        let m = rig.walkthrough(checkPrices: true)
        for s in Bath.sentences { m.receive(.final(text: s, start: 0, end: 1)) }
        await m.waitUntilIdle()

        // Vanity, toilet and baseboard hold numbers; the tile sentence is questionable (unclear).
        #expect(await rig.cloud.prompts.sorted() == [Bath.baseboard, Bath.tile, Bath.toilet, Bath.vanity].sorted())
        #expect(rig.ledger.snapshot.cloud == 4)
        #expect(m.sentencesSent == 4)
        let vanity = m.entries.first { $0.sentence.text == Bath.vanity }!
        #expect(vanity.bubbles.first?.source == .cloudAgreed)
        #expect(m.estimate.lines.map(\.price) == [4200, 650, 3.5])
    }

    @Test func turningTheSwitchOffMidWalkthroughStopsCloudCallsForLaterSentences() async {
        let rig = Rig()
        let m = rig.walkthrough(checkPrices: true)
        m.receive(.final(text: Bath.vanity, start: 0, end: 1))
        await m.waitUntilIdle()
        m.checkPricesInCloud = false
        m.receive(.final(text: Bath.toilet, start: 1, end: 2))
        await m.waitUntilIdle()
        #expect(await rig.cloud.prompts == [Bath.vanity])
        #expect(m.sentencesSent == 1)
    }

    @Test func noNetworkKeepsTextOnThePhoneEvenWithTheSwitchOn() async {
        let rig = Rig()
        let m = rig.walkthrough(checkPrices: true, online: false)
        m.receive(.final(text: Bath.vanity, start: 0, end: 1))
        await m.waitUntilIdle()
        #expect(rig.ledger.snapshot.cloud == 0)
        #expect(rig.ledger.snapshot.hybrid == 0)
        #expect(m.sentencesSent == 0)
    }

    @Test func aDisagreeingCloudTurnsTheLineIntoAnAskNow() async {
        let s = "Vanity forty-two hundred, top four-fifty."
        let rig = Rig(deviceScript: [s: [line("vanity", "forty-two hundred"), line("top", "four-fifty")]],
                      cloudScript: [s: [line("vanity", "four-fifty")]])
        let m = rig.walkthrough(checkPrices: true)
        m.receive(.final(text: s, start: 0, end: 1))
        await m.waitUntilIdle()
        #expect(m.entries[0].bubbles.map(\.text).contains("Ask now: vanity — $4,200 or $450?"))
        #expect(m.entries[0].result?.needsCheck == true)
        #expect(m.estimate.lines.isEmpty)
    }

    @Test func volatileTextGrowsInTheLiveBubbleAndAFinalSentenceReplacesIt() async {
        let m = Rig().walkthrough(checkPrices: false)
        m.receive(.started)
        #expect(m.listening == .live)
        m.receive(.volatile("So the vanity"))
        m.receive(.volatile("So the vanity and top"))
        #expect(m.volatileText == "So the vanity and top")
        m.receive(.final(text: Bath.vanity, start: 0, end: 3))
        #expect(m.volatileText.isEmpty)
        #expect(m.entries.map(\.sentence.text) == [Bath.vanity])
        await m.waitUntilIdle()
        #expect(m.entries.first?.phase == .done)
    }

    @Test func blankFinalsAreIgnored() async {
        let m = Rig().walkthrough(checkPrices: false)
        m.receive(.final(text: "   ", start: 0, end: 1))
        await m.waitUntilIdle()
        #expect(m.entries.isEmpty)
    }

    @Test func theEndOfTheWalkthroughAsksAboutChecklistItemsNobodyMentioned() async {
        let m = Rig().walkthrough(checkPrices: false)
        for s in Bath.sentences { m.receive(.final(text: s, start: 0, end: 1)) }
        m.receive(.ended)
        await m.waitUntilIdle()
        #expect(m.listening == .ended)
        let texts = m.closingAsks.map(FeedBuilder.askText)
        #expect(texts.contains("Ask now: permit — not mentioned yet"))
        #expect(!texts.contains { $0.contains("toilet —") && $0.contains("not mentioned") })
    }

    @Test func theConfirmListHoldsTheHeardLinesAndOnlyCheckedOnesLeave() async {
        let m = Rig().walkthrough(checkPrices: false)
        for s in Bath.sentences { m.receive(.final(text: s, start: 0, end: 1)) }
        await m.waitUntilIdle()
        #expect(m.estimate.cloudBid().lines.isEmpty)
        let vanity = m.estimate.lines.first!
        m.setConfirmed(vanity.id, true)
        #expect(m.estimate.cloudBid().lines.map(\.item) == ["vanity and top"])
    }
}

@MainActor
@Suite("Sentence stitching — a self-correction or a continuation that arrives as its own sentence")
struct SentenceStitchingTests {
    static let valve = "Shower valve is four hundred."
    static let correction = "No, make it four-fifty."
    static let valveMerged = "Shower valve is four hundred. No, make it four-fifty."
    static let door = "Glass door depends on what you go with."
    static let range = "somewhere between nine hundred and fifteen hundred."
    static let doorMerged = "Glass door depends on what you go with. somewhere between nine hundred and fifteen hundred."
    static let script: [String: [ModelSpan]] = [
        valve: [line("shower valve", "four hundred")],
        valveMerged: [line("shower valve", "four-fifty")],
        correction: [line("labor", "four-fifty")],
        door: [unclear("glass door", "Which glass?")],
        doorMerged: [unclear("glass door", "Which glass?")],
        range: [unclear("size", "Which size?")],
    ]

    private func model(checkPrices: Bool = false) -> (WalkthroughModel, ScriptedSentenceModel) {
        let device = ScriptedSentenceModel(.device, Self.script)
        let cloud = ScriptedSentenceModel(.cloud("gemini-3.5-flash-lite"), Self.script)
        let m = WalkthroughModel(config: .default, models: SentenceModels(hybrid: device, localOnly: device, cloud: cloud), ledger: CallLedger(),
                                 online: { true }, defaults: UserDefaults(suiteName: "hys-test-\(UUID().uuidString)")!)
        m.checkPricesInCloud = checkPrices
        return (m, device)
    }

    @Test func aCorrectionRightAfterAPriceCorrectsThatLine() async {
        let (m, _) = model()
        m.receive(.final(text: Self.valve, start: 44.5, end: 46.3))
        await m.waitUntilIdle()
        m.receive(.final(text: Self.correction, start: 46.3, end: 47.6))
        await m.waitUntilIdle()
        #expect(m.entries.map(\.sentence.text) == [Self.valveMerged])
        #expect(m.estimate.lines.map(\.price) == [450])
        #expect(m.sentencesHeard == 1)
    }

    @Test func aLowerCaseContinuationJoinsThePreviousSentence() async {
        let (m, _) = model()
        m.receive(.final(text: Self.door, start: 66.4, end: 68.8))
        m.receive(.final(text: Self.range, start: 69.4, end: 71.8))
        await m.waitUntilIdle()
        #expect(m.entries.map(\.sentence.text) == [Self.doorMerged])
        #expect(m.entries[0].bubbles.map(\.text) == ["Added · Glass door · not priced yet", "Ask now: glass door — which glass?"])
    }

    @Test func aCorrectionLongAfterThePreviousSentenceStandsAlone() async {
        let (m, _) = model()
        m.receive(.final(text: Self.valve, start: 10, end: 12))
        m.receive(.final(text: Self.correction, start: 20, end: 21))
        await m.waitUntilIdle()
        #expect(m.entries.count == 2)
    }

    @Test func noChargeIsNotACorrection() {
        #expect(!SentenceStitching.joins("No charge for the haul-away.", previousEnd: 10, start: 10.5))
        #expect(!SentenceStitching.joins("Nice light in here.", previousEnd: 10, start: 10.5))
        #expect(SentenceStitching.joins("No, make it 450.", previousEnd: 10, start: 10.5))
        #expect(SentenceStitching.joins("Call it 1200.", previousEnd: 10, start: 10.5))
        #expect(SentenceStitching.joins("No, four-fifty.", previousEnd: 10, start: 10.5))
        #expect(SentenceStitching.joins("somewhere between 900 and 1,500.", previousEnd: 10, start: 10.5))
        #expect(!SentenceStitching.joins("No, make it 450.", previousEnd: nil, start: 10.5))
    }

    @Test func aSentenceSentBeforeTheStitchStaysCountedAsSent() async {
        let (m, _) = model(checkPrices: true)
        m.receive(.final(text: Self.valve, start: 44.5, end: 46.3))
        await m.waitUntilIdle()
        #expect(m.sentencesSent == 1)
        m.checkPricesInCloud = false
        m.receive(.final(text: Self.correction, start: 46.3, end: 47.6))
        await m.waitUntilIdle()
        #expect(m.entries.first?.result?.textSent == false)
        #expect(m.sentencesSent == 1)
    }
}

@MainActor
@Suite("Feed — the same exclusion said twice in a row shows once")
struct ExclusionDedupTests {
    static let paint1 = "Paint is on you."
    static let paint2 = "We don't do paint."
    static let toilet = "Toilet's six-fifty, new, installed."
    static let script: [String: [ModelSpan]] = [
        paint1: [ModelSpan(kind: .excluded, item: "paint", scope: nil, priceWords: "", unit: .lump, qtyWords: "", question: nil)],
        paint2: [ModelSpan(kind: .excluded, item: "Paint", scope: nil, priceWords: "", unit: .lump, qtyWords: "", question: nil)],
        toilet: [line("toilet", "six-fifty")],
    ]

    private func model() -> WalkthroughModel {
        let device = ScriptedSentenceModel(.device, Self.script)
        let m = WalkthroughModel(config: .default, models: SentenceModels(hybrid: device, localOnly: device, cloud: nil), ledger: CallLedger(),
                                 online: { true }, defaults: UserDefaults(suiteName: "hys-test-\(UUID().uuidString)")!)
        m.checkPricesInCloud = false
        return m
    }

    @Test func anExclusionRepeatedByTheNextSentenceIsShownOnce() async {
        let m = model()
        m.receive(.final(text: Self.paint1, start: 50.7, end: 51.5))
        m.receive(.final(text: Self.paint2, start: 51.5, end: 52.4))
        await m.waitUntilIdle()
        #expect(m.entries.map { $0.bubbles.map(\.text) } == [["Not in this price · Paint"], []])
    }

    @Test func theSameExclusionLaterOnIsShownAgain() async {
        let m = model()
        m.receive(.final(text: Self.paint1, start: 10, end: 11))
        m.receive(.final(text: Self.toilet, start: 20, end: 21))
        m.receive(.final(text: Self.paint2, start: 30, end: 31))
        await m.waitUntilIdle()
        #expect(m.entries.map { $0.bubbles.filter { $0.kind == .excluded }.count } == [1, 0, 1])
    }
}
