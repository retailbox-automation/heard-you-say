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
