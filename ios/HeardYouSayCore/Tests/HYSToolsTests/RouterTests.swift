import Foundation
import FoundationModels
import Testing
import HYSCore
@testable import HYSTools

/// A stand-in for a language model: it "decides" which tool calls to make for a sentence and makes
/// them on the real tool objects it is given, or returns spans in guided-generation mode.
/// Every prompt it receives is recorded, so a test can count what text reached which model.
private actor ScriptedModel: SentenceModel {
    enum Step {
        case add(item: String, price: String, unit: String = "lump", qty: String = "")
        case unclear(item: String, question: String)
        case owner(item: String)
        case fail(String)
    }

    let source: InferenceSource
    let steps: [Step]
    /// Per-sentence scripts; a sentence without one uses `steps`.
    let script: [String: [Step]]
    private(set) var prompts: [String] = []
    private(set) var calls: [String] = []

    init(_ source: InferenceSource, _ steps: [Step], script: [String: [Step]] = [:]) {
        self.source = source
        self.steps = steps
        self.script = script
    }

    func respond(to prompt: String, instructions: String, tools: [any Tool]) async throws -> InferenceSource {
        prompts.append(prompt)
        calls.append("tools")
        for s in script[prompt] ?? steps {
            switch s {
            case let .add(item, price, unit, qty):
                let t = tools.compactMap { $0 as? AddLineItem }.first!
                _ = try await t.call(arguments: .init(GeneratedContent(json: #"{"item":"\#(item)","price_words":"\#(price)","unit":"\#(unit)","qty_words":"\#(qty)","material":"not_said"}"#)))
            case let .unclear(item, q):
                let t = tools.compactMap { $0 as? FlagUnclear }.first!
                _ = try await t.call(arguments: .init(GeneratedContent(json: #"{"item":"\#(item)","question":"\#(q)"}"#)))
            case let .owner(item):
                let t = tools.compactMap { $0 as? TickChecklist }.first!
                _ = try await t.call(arguments: .init(GeneratedContent(json: #"{"item":"\#(item)","status":"owner"}"#)))
            case let .fail(msg):
                throw NSError(domain: "scripted", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }
        return source
    }

    func spans(for prompt: String, instructions: String) async throws -> ([ModelSpan], InferenceSource) {
        prompts.append(prompt)
        calls.append("spans")
        var out: [ModelSpan] = []
        for s in script[prompt] ?? steps {
            switch s {
            case let .add(item, price, unit, qty):
                out.append(ModelSpan(kind: .line, item: item, scope: nil, priceWords: price, unit: RateUnit(rawValue: unit)!, qtyWords: qty, question: nil))
            case let .unclear(item, q):
                out.append(ModelSpan(kind: .unclear, item: item, scope: nil, priceWords: "", unit: .lump, qtyWords: "", question: q))
            case let .owner(item):
                out.append(ModelSpan(kind: .excluded, item: item, scope: nil, priceWords: "", unit: .lump, qtyWords: "", question: nil))
            case let .fail(msg):
                throw NSError(domain: "scripted", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }
        return (out, source)
    }
}

private let vanity = Sentence(id: "s1", text: "Vanity and top, installed, forty-two hundred.")
private let shower = Sentence(id: "s2", text: "Shower door, eight-fifty.")
private let furnace = Sentence(id: "s5", text: "Furnace is eighty-five hundred, the thermostat, um, one-ninety.")
private let tileLater = Sentence(id: "s8", text: "Tile we'll figure out once you pick it.")
private let baseboard850 = Sentence(id: "s9", text: "Base sports, 850 a foot, maybe 120 feet.")

private func parser(_ mode: ParseMode = .toolsSpan, device: ScriptedModel, cloud: ScriptedModel?, checkPrices: Bool,
                    cloudEnabled: Bool = true, allowed: Bool = true) -> SentenceParser {
    var cfg = HYSConfig.default
    cfg.parseMode = mode
    cfg.cloudEnabled = cloudEnabled
    return SentenceParser(config: cfg, device: device, cloud: cloud, checkPricesInCloud: { checkPrices }, cloudAllowed: { allowed })
}

private func asks(_ r: SentenceResult) -> [AskNow] {
    r.outcomes.compactMap { if case let .ask(a) = $0 { a } else { nil } }
}

@Suite("SentenceParser — switch off (default): sentence text never leaves, questionable sentences get a '?'")
struct RouterSwitchOffTests {
    @Test(arguments: [ParseMode.toolsSpan, .generableSpan])
    func confidentSentenceStaysOnDeviceWithoutAQuestionMark(_ mode: ParseMode) async {
        let device = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let cloud = ScriptedModel(.cloud("gemini-3.5-flash-lite"), [])
        let r = await parser(mode, device: device, cloud: cloud, checkPrices: false).parse(vanity)
        #expect(r.source == .device)
        #expect(r.lines.map(\.price) == [4200])
        #expect(!r.needsCheck)
        #expect(!r.cloudChecked)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func lowConfidenceKeepsTheLineWithAQuestionMark() async {
        // Device claims a per-foot rate the sentence never said (confidence 0.55).
        let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "shower door", price: "eight-fifty")])
        let r = await parser(device: device, cloud: cloud, checkPrices: false).parse(shower)
        #expect(r.source == .device)
        #expect(r.lines.map(\.price) == [8.5])
        #expect(r.needsCheck)
        #expect(r.checkReasons == [.lowConfidence])
        #expect(!r.textSent)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func aSpokenPriceNoLineAccountsForBecomesAQuestionOnThePhone() async {
        // Batch X051: the device kept the thermostat and dropped the furnace.
        let device = ScriptedModel(.device, [.add(item: "thermostat", price: "one-ninety")])
        let cloud = ScriptedModel(.cloud("m"), [])
        let r = await parser(device: device, cloud: cloud, checkPrices: false).parse(furnace)
        #expect(r.lines.map(\.price) == [190])
        #expect(asks(r).map(\.reason) == [.priceWithoutItem])
        #expect(asks(r).first?.suggestedPrice == 8500)
        #expect(asks(r).first?.question == "$8,500: what is it for?")
        #expect(r.checkReasons == [.spokenPriceWithoutLine])
        #expect(r.needsCheck)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func deviceSilentOnAPricedSentenceAsksAboutTheHeardPrice() async {
        let device = ScriptedModel(.device, [])
        let r = await parser(device: device, cloud: nil, checkPrices: false).parse(vanity)
        #expect(r.lines.isEmpty)
        #expect(asks(r).map(\.suggestedPrice) == [4200])
        #expect(r.needsCheck)
    }

    @Test func deviceFailureReportsTheErrorAndOnlyAsksAboutWhatWasHeard() async {
        let device = ScriptedModel(.device, [.fail("modelNotReady")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "vanity and top", price: "forty-two hundred")])
        let r = await parser(device: device, cloud: cloud, checkPrices: false).parse(vanity)
        #expect(r.lines.isEmpty)
        #expect(r.deviceError == "modelNotReady")
        #expect(r.checkReasons.contains(.deviceFailed))
        #expect(asks(r).map(\.reason) == [.priceWithoutItem])
        #expect(r.source == .device)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func unclearAndImplausibleAnswersAreMarked() async {
        let unclear = await parser(device: ScriptedModel(.device, [.unclear(item: "tile", question: "Tile: firm price?")]), cloud: nil, checkPrices: false).parse(tileLater)
        #expect(unclear.checkReasons == [.unclear])
        let implausible = await parser(device: ScriptedModel(.device, [.add(item: "baseboards", price: "850", unit: "ft", qty: "120 feet")]), cloud: nil, checkPrices: false).parse(baseboard850)
        #expect(implausible.checkReasons == [.implausible])
        #expect(implausible.lines.isEmpty)
    }

    @Test func quantitiesAndCorrectedPricesDoNotCountAsMissing() async {
        let a = Sentence(id: "s6", text: "Baseboard's two and a quarter a foot, and there's maybe sixty feet.")
        let b = Sentence(id: "s7", text: "Baseboard's two-fifty a foot... no, two and a quarter a foot, and there's maybe sixty feet.")
        for s in [a, b] {
            let device = ScriptedModel(.device, [.add(item: "baseboard", price: "two and a quarter", unit: "ft", qty: "sixty feet")])
            let r = await parser(.generableSpan, device: device, cloud: nil, checkPrices: false).parse(s)
            #expect(!r.checkReasons.contains(.spokenPriceWithoutLine), "\(s.id)")
            #expect(asks(r).isEmpty, "\(s.id)")
        }
    }

    @Test func checklistTicksFromTheDeviceAreKept() async {
        let device = ScriptedModel(.device, [.owner(item: "permit")])
        let r = await parser(device: device, cloud: nil, checkPrices: false).parse(Sentence(id: "s3", text: "Permit's on you."), checklist: .bathroomFallback)
        #expect(r.outcomes == [.excluded(item: "permit", sentenceId: "s3")])
        #expect(r.checklist?.item("permit")?.owner == true)
    }

    @Test func noSentenceTextReachesAnyCloudModelWhileTheSwitchIsOff() async {
        // Wired exactly as the app wires it (SentenceParser.wired): the hybrid model and the cloud model are
        // fakes that count every prompt. Every reason for a "?" is exercised; none may send text.
        let sentences = [vanity, shower, furnace, tileLater, baseboard850, Sentence(id: "s10", text: "Fence is thirty-five a foot."),
                         Sentence(id: "s11", text: "Asbestos tile under there, abatement's twenty-two hundred.")]
        let local = ScriptedModel(.device, [], script: [
            vanity.text: [.add(item: "vanity and top", price: "forty-two hundred")],
            shower.text: [.add(item: "shower door", price: "eight-fifty", unit: "ft")],
            furnace.text: [.add(item: "thermostat", price: "one-ninety")],
            tileLater.text: [.unclear(item: "tile", question: "Tile: firm price?")],
            baseboard850.text: [.add(item: "baseboards", price: "850", unit: "ft", qty: "120 feet")],
            "Fence is thirty-five a foot.": [.add(item: "fence", price: "thirty-six", unit: "ft")],
            "Asbestos tile under there, abatement's twenty-two hundred.": [.fail("May contain unsafe content")],
        ])
        let hybrid = ScriptedModel(.cloud("hybrid"), [.add(item: "x", price: "forty-two hundred")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "x", price: "forty-two hundred")])
        let p = SentenceParser.wired(config: .default, hybrid: hybrid, localOnly: local, cloud: cloud,
                                     checkPricesInCloud: { false }, cloudAllowed: { true })
        var marked = 0, sent = 0
        for s in sentences {
            let r = await p.parse(s)
            if r.needsCheck { marked += 1 }
            if r.textSent { sent += 1 }
        }
        #expect(sent == 0)
        #expect(await hybrid.prompts.isEmpty)
        #expect(await cloud.prompts.isEmpty)
        #expect(await local.prompts.count == sentences.count)
        #expect(marked == sentences.count - 1)  // all but the confident vanity line
    }
}

@Suite("SentenceParser — switch on: every sentence with a number is checked in the cloud")
struct RouterSwitchOnTests {
    @Test func aConfidentSentenceIsCheckedAndAgreementKeepsTheDeviceLine() async {
        let device = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let cloud = ScriptedModel(.cloud("gemini-3.5-flash-lite"), [.add(item: "vanity", price: "forty-two hundred")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(vanity)
        #expect(await cloud.prompts == [vanity.text])
        #expect(r.textSent)
        #expect(r.source == .device)
        #expect(r.cloudChecked)
        #expect(!r.needsCheck)
        #expect(r.lines.map(\.item) == ["vanity and top"])
    }

    @Test func aDisagreementBecomesAskNowInsteadOfALine() async {
        let s = Sentence(id: "s12", text: "Vanity's forty-two hundred, top is four-fifty.")
        let device = ScriptedModel(.device, [.add(item: "vanity", price: "forty-two hundred"), .add(item: "top", price: "four-fifty")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "vanity", price: "four-fifty"), .add(item: "top", price: "forty-two hundred")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(s)
        #expect(r.lines.isEmpty)
        #expect(asks(r).map(\.reason) == [.cloudDisagrees, .cloudDisagrees])
        #expect(asks(r).map(\.question) == ["Vanity: $4,200 or $450?", "Top: $450 or $4,200?"])
        #expect(r.cloudChecked)
    }

    @Test func aLumpSumAndOneEachAtTheSamePriceAgree() async {
        // Live route run X006: "A new GFCI by the tub, eighty-five." — device lump $85, cloud $85 each.
        let s = Sentence(id: "s13", text: "A new GFCI by the tub, eighty-five.")
        let device = ScriptedModel(.device, [.add(item: "GFCI by the tub", price: "eighty-five")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "GFCI", price: "eighty-five", unit: "each")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(s)
        #expect(r.lines.map(\.price) == [85])
        #expect(asks(r).isEmpty)
    }

    @Test func aRateAndALumpSumAtTheSameNumberStillDisagree() async {
        let s = Sentence(id: "s14", text: "Trim, eight-fifty.")
        let device = ScriptedModel(.device, [.add(item: "trim", price: "eight-fifty")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "trim", price: "eight-fifty", unit: "ft")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(s)
        #expect(asks(r).map(\.reason) == [.cloudDisagrees])
    }

    @Test func aSlowCloudIsCutOffAndTheDeviceAnswerStays() async {
        // Live route run: Gemini answered 500 "high demand" after minutes. The walkthrough cannot wait for it.
        let device = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let cloud = SlowModel(seconds: 5)
        var cfg = HYSConfig.default
        cfg.cloudTimeout = 0.2
        let p = SentenceParser(config: cfg, device: device, cloud: cloud, checkPricesInCloud: { true }, cloudAllowed: { true })
        let started = ContinuousClock.now
        let r = await p.parse(vanity)
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(r.lines.map(\.price) == [4200])
        #expect(r.cloudError == "cloud check timed out after 0.2 s")
        #expect(r.textSent)
    }

    @Test func aSlowDeviceModelIsCutOffToo() async {
        // The hybrid model's own cloud fallback (live X008: 184 s) must not hold the sentence either.
        var cfg = HYSConfig.default
        cfg.deviceTimeout = 0.2
        let p = SentenceParser(config: cfg, device: SlowModel(seconds: 5), cloud: nil, checkPricesInCloud: { false }, cloudAllowed: { false })
        let started = ContinuousClock.now
        let r = await p.parse(vanity)
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(r.deviceError == "on-device answer timed out after 0.2 s")
        #expect(r.needsCheck)
    }

    @Test func theDeviceAnswerIsHandedOverBeforeTheCloudCheck() async {
        let device = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "vanity", price: "forty-two hundred")])
        let seen = Box()
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(vanity, onDeviceAnswer: { early in
            await seen.set(early, cloudCallsSoFar: await cloud.prompts.count)
        })
        let early = await seen.value
        #expect(early?.lines.map(\.price) == [4200])
        #expect(early?.cloudChecked == false)
        #expect(await seen.cloudCallsSoFar == 0)
        #expect(r.cloudChecked)
    }

    @Test func aDisagreementIsPairedWithTheSameItemNotItsNeighbour() async {
        // Review: "floor tile" must not take the wall tile's price, and "and" is not a shared item word.
        let s = Sentence(id: "s15", text: "Floor tile eight a square foot, wall tile twelve a square foot.")
        let device = ScriptedModel(.device, [.add(item: "floor tile", price: "eight", unit: "sq ft"), .add(item: "wall tile", price: "twelve", unit: "sq ft")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "wall tile", price: "eight", unit: "sq ft"), .add(item: "floor tile", price: "twelve", unit: "sq ft")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(s)
        let disagreements = asks(r).filter { $0.reason == .cloudDisagrees }
        #expect(disagreements.map(\.question) == ["Floor tile: $8 a square foot or $12 a square foot?", "Wall tile: $12 a square foot or $8 a square foot?"])
        #expect(disagreements.map(\.suggestedPrice) == [12, 8])
    }

    @Test func itemsSharingOnlyAStopWordAreDifferentItems() async {
        let s = Sentence(id: "s16", text: "Vanity and top, forty-two hundred.")
        let device = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "demo and haul away", price: "forty-two hundred")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(s)
        // Same price but no shared item word: the device line is confirmed by price, the names do not pair.
        #expect(r.lines.map(\.item) == ["vanity and top"])
        #expect(asks(r).isEmpty)
    }

    @Test func aDisagreementMarksTheSentence() async {
        let s = Sentence(id: "s12", text: "Vanity's forty-two hundred, top is four-fifty.")
        let device = ScriptedModel(.device, [.add(item: "vanity", price: "forty-two hundred"), .add(item: "top", price: "four-fifty")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "vanity", price: "four-fifty"), .add(item: "top", price: "forty-two hundred")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(s)
        #expect(r.needsCheck)
        #expect(r.checkReasons == [.cloudDisagrees])
    }

    @Test func switchingOffDuringTheEarlyAnswerStopsTheCloudCall() async {
        // Review: consent must be checked again right before the text goes out.
        let device = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "vanity", price: "forty-two hundred")])
        let flag = Flag()
        flag.value = true
        let p = SentenceParser(config: .default, device: device, cloud: cloud, checkPricesInCloud: { flag.value }, cloudAllowed: { true })
        let r = await p.parse(vanity, onDeviceAnswer: { _ in flag.value = false })
        #expect(await cloud.prompts.isEmpty)
        #expect(!r.textSent)
        #expect(r.lines.map(\.price) == [4200])
    }

    @Test func aWeakerOrEmptyCloudAnswerStillCountsAsChecked() async {
        let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
        let cloud = ScriptedModel(.cloud("m"), [])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(shower)
        #expect(r.cloudChecked)
        #expect(r.textSent)
    }

    @Test func aKillSwitchTurnedOffLaterStopsTheHybridToo() async {
        // Review: the app may update parser.config after a Remote Config refresh instead of rebuilding the parser.
        let hybrid = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let local = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        var p = SentenceParser.wired(config: .default, hybrid: hybrid, localOnly: local, cloud: nil,
                                     checkPricesInCloud: { true }, cloudAllowed: { true })
        p.config.cloudEnabled = false
        _ = await p.parse(vanity)
        #expect(await hybrid.prompts.isEmpty)
        #expect(await local.prompts.count == 1)
    }

    @Test func aFailedHybridPassCountsAsPossiblySent() async {
        // The hybrid model may have tried Gemini before failing; the "sent" counter must not under-count.
        let hybrid = ScriptedModel(.device, [.fail("cloud fallback failed")])
        let local = ScriptedModel(.device, [])
        let p = SentenceParser.wired(config: .default, hybrid: hybrid, localOnly: local, cloud: nil,
                                     checkPricesInCloud: { true }, cloudAllowed: { true })
        let r = await p.parse(vanity)
        #expect(r.textSent)
    }

    @Test func aLineTheCloudDoesNotConfirmIsQuestioned() async {
        let device = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let cloud = ScriptedModel(.cloud("m"), [.owner(item: "vanity")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(vanity)
        #expect(r.lines.isEmpty)
        #expect(asks(r).map(\.question) == ["Vanity and top: $4,200 — is that right?"])
    }

    @Test(arguments: [ParseMode.toolsSpan, .generableSpan])
    func aWeakDeviceAnswerIsReplacedByABetterCloudAnswer(_ mode: ParseMode) async {
        let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
        let cloud = ScriptedModel(.cloud("gemini-3.5-flash-lite"), [.add(item: "shower door", price: "eight-fifty")])
        let r = await parser(mode, device: device, cloud: cloud, checkPrices: true).parse(shower)
        #expect(r.escalated)
        #expect(r.source == .cloud("gemini-3.5-flash-lite"))
        #expect(r.lines.map(\.price) == [850])
        #expect(!r.needsCheck)
        #expect(await cloud.prompts == [shower.text])
    }

    @Test func aWeakerCloudAnswerDoesNotReplaceTheDeviceAnswer() async {
        // Device: thermostat line, furnace dropped (1 reason). Cloud: nothing usable but an unclear card and a dropped price (2).
        let device = ScriptedModel(.device, [.add(item: "thermostat", price: "one-ninety")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "furnace", price: "eight thousand five hundred dollars"), .unclear(item: "thermostat", question: "?")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(furnace)
        #expect(r.source == .device)
        #expect(!r.escalated)
        #expect(r.lines.map(\.price) == [190])
        #expect(r.cloudError == "cloud answer was weaker than the device answer")
        #expect(r.needsCheck)
    }

    @Test func spokenPriceDroppedByTheDeviceIsRecoveredByTheCloud() async {
        let device = ScriptedModel(.device, [.add(item: "thermostat", price: "one-ninety")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "furnace", price: "eighty-five hundred"), .add(item: "thermostat", price: "one-ninety")])
        let r = await parser(.generableSpan, device: device, cloud: cloud, checkPrices: true).parse(furnace)
        #expect(r.escalated)
        #expect(r.lines.map(\.price) == [8500, 190])
    }

    @Test func anEmptyCloudAnswerDoesNotReplaceTheDeviceLines() async {
        let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
        let cloud = ScriptedModel(.cloud("m"), [])
        let r = await parser(.generableSpan, device: device, cloud: cloud, checkPrices: true).parse(shower)
        #expect(r.source == .device)
        #expect(r.lines.map(\.price) == [8.5])
        #expect(r.cloudError == "cloud answer was empty")
        #expect(r.needsCheck)
    }

    @Test func cloudCheckUsesOneGuidedGenerationCallEvenInToolsMode() async {
        // Core measurement: tools cost two cloud requests per sentence (tool turn + final answer), a JSON schema one.
        let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "shower door", price: "eight-fifty")])
        _ = await parser(.toolsSpan, device: device, cloud: cloud, checkPrices: true).parse(shower)
        #expect(await device.calls == ["tools"])
        #expect(await cloud.calls == ["spans"])
    }

    @Test func deviceFailureFallsBackToTheCloud() async {
        let device = ScriptedModel(.device, [.fail("modelNotReady")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "vanity and top", price: "forty-two hundred")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(vanity)
        #expect(r.source == .cloud("m"))
        #expect(r.lines.map(\.price) == [4200])
        #expect(r.deviceError == "modelNotReady")
    }

    @Test func anUnclearSentenceWithoutANumberIsCheckedToo() async {
        let device = ScriptedModel(.device, [.unclear(item: "tile", question: "Tile: firm price?")])
        let cloud = ScriptedModel(.cloud("m"), [.unclear(item: "tile", question: "Tile: firm price?")])
        _ = await parser(device: device, cloud: cloud, checkPrices: true).parse(tileLater)
        #expect(await cloud.prompts == [tileLater.text])
    }

    @Test func smallTalkIsNeverSent() async {
        let device = ScriptedModel(.device, [])
        let cloud = ScriptedModel(.cloud("m"), [])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(Sentence(id: "s4", text: "Nice house, how long have you been here?"))
        #expect(r.outcomes.isEmpty)
        #expect(!r.needsCheck)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func theRemoteKillSwitchOrNoNetworkStillKeepsTextOnThePhone() async {
        for (enabled, allowed) in [(false, true), (true, false)] {
            let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
            let cloud = ScriptedModel(.cloud("m"), [.add(item: "shower door", price: "eight-fifty")])
            let r = await parser(device: device, cloud: cloud, checkPrices: true, cloudEnabled: enabled, allowed: allowed).parse(shower)
            #expect(r.source == .device)
            #expect(r.needsCheck)
            #expect(await cloud.prompts.isEmpty)
        }
    }

    @Test func anAnswerTheHybridAlreadyGotFromTheCloudIsNotCheckedTwice() async {
        // HybridModel answers from Gemini when the on-device model is unavailable: that answer is already a cloud answer.
        let device = ScriptedModel(.cloud("gemini-3.5-flash-lite"), [.add(item: "vanity and top", price: "forty-two hundred")])
        let cloud = ScriptedModel(.cloud("gemini-3.5-flash-lite"), [.add(item: "vanity and top", price: "forty-two hundred")])
        let r = await parser(device: device, cloud: cloud, checkPrices: true).parse(vanity)
        #expect(r.source == .cloud("gemini-3.5-flash-lite"))
        #expect(r.cloudChecked)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func theSwitchDecidesWhetherTheHybridModelMayBeUsed() async {
        let hybrid = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let local = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "vanity and top", price: "forty-two hundred")])
        let flag = Flag()
        let p = SentenceParser.wired(config: .default, hybrid: hybrid, localOnly: local, cloud: cloud,
                                     checkPricesInCloud: { flag.value }, cloudAllowed: { true })
        _ = await p.parse(vanity)
        flag.value = true
        _ = await p.parse(vanity)
        #expect(await local.prompts.count == 1)
        #expect(await hybrid.prompts.count == 1)
        #expect(await cloud.prompts.count == 1)
    }

    @Test func consentAwareModelUsesTheLocalModelWhenCloudIsNotAllowed() async throws {
        let hybrid = ScriptedModel(.cloud("hybrid"), [.add(item: "vanity and top", price: "forty-two hundred")])
        let local = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let flag = Flag()
        let m = ConsentAwareModel(withCloud: hybrid, localOnly: local, cloudAllowed: { flag.value })
        _ = try await m.spans(for: vanity.text, instructions: "")
        flag.value = true
        _ = try await m.spans(for: vanity.text, instructions: "")
        #expect(await local.prompts.count == 1)
        #expect(await hybrid.prompts.count == 1)
    }
}

/// A model that takes `seconds` to answer (a stalled network, or the hybrid model's slow cloud fallback).
private struct SlowModel: SentenceModel {
    let seconds: Double
    func respond(to prompt: String, instructions: String, tools: [any Tool]) async throws -> InferenceSource {
        try await Task.sleep(for: .seconds(seconds))
        return .cloud("slow")
    }
    func spans(for prompt: String, instructions: String) async throws -> ([ModelSpan], InferenceSource) {
        try await Task.sleep(for: .seconds(seconds))
        return ([], .cloud("slow"))
    }
}

private actor Box {
    var value: SentenceResult?
    var cloudCallsSoFar = -1
    func set(_ r: SentenceResult, cloudCallsSoFar n: Int) {
        value = r
        cloudCallsSoFar = n
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}
