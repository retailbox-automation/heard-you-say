import Foundation
import FoundationModels
import Testing
import HYSCore
@testable import HYSTools

/// A stand-in for a language model: it "decides" which tool calls to make for a sentence and makes
/// them on the real tool objects it is given, or returns spans in guided-generation mode.
private actor ScriptedModel: SentenceModel {
    enum Step {
        case add(item: String, price: String, unit: String = "lump", qty: String = "")
        case unclear(item: String, question: String)
        case owner(item: String)
        case fail(String)
    }

    let source: InferenceSource
    let steps: [Step]
    private(set) var prompts: [String] = []
    private(set) var calls: [String] = []

    init(_ source: InferenceSource, _ steps: [Step]) {
        self.source = source
        self.steps = steps
    }

    nonisolated var name: String { source.label }

    func respond(to prompt: String, instructions: String, tools: [any Tool]) async throws -> InferenceSource {
        prompts.append(prompt)
        calls.append("tools")
        for s in steps {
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
        for s in steps {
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

private func parser(_ mode: ParseMode, device: ScriptedModel, cloud: ScriptedModel?, cloudEnabled: Bool = true, allowed: Bool = true) -> SentenceParser {
    var cfg = HYSConfig.default
    cfg.parseMode = mode
    cfg.cloudEnabled = cloudEnabled
    return SentenceParser(config: cfg, device: device, cloud: cloud, cloudAllowed: { allowed })
}

@Suite("SentenceParser — device first, cloud only for a low-confidence sentence")
struct RouterTests {
    @Test(arguments: [ParseMode.toolsSpan, .generableSpan])
    func confidentSentenceStaysOnDevice(_ mode: ParseMode) async {
        let device = ScriptedModel(.device, [.add(item: "vanity and top", price: "forty-two hundred")])
        let cloud = ScriptedModel(.cloud("gemini-3.5-flash-lite"), [])
        let r = await parser(mode, device: device, cloud: cloud).parse(vanity)
        #expect(r.source == .device)
        #expect(!r.escalated)
        #expect(r.lines.map(\.price) == [4200])
        #expect(await cloud.prompts.isEmpty)
    }

    @Test(arguments: [ParseMode.toolsSpan, .generableSpan])
    func lowConfidenceSentenceGoesToTheCloudAsTextOnly(_ mode: ParseMode) async {
        // Device claims a per-foot rate the sentence never said (confidence 0.55); the cloud reads it as $850.
        let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
        let cloud = ScriptedModel(.cloud("gemini-3.5-flash-lite"), [.add(item: "shower door", price: "eight-fifty")])
        let r = await parser(mode, device: device, cloud: cloud).parse(shower)
        #expect(r.escalated)
        #expect(r.source == .cloud("gemini-3.5-flash-lite"))
        #expect(r.lines.map(\.price) == [850])
        #expect(await cloud.prompts == [shower.text])
    }

    @Test func cloudSwitchedOffKeepsTheDeviceAnswer() async {
        let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "shower door", price: "eight-fifty")])
        let r = await parser(.toolsSpan, device: device, cloud: cloud, cloudEnabled: false).parse(shower)
        #expect(r.source == .device)
        #expect(!r.escalated)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func noConsentOrNoNetworkKeepsTheDeviceAnswer() async {
        let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "shower door", price: "eight-fifty")])
        let r = await parser(.toolsSpan, device: device, cloud: cloud, allowed: false).parse(shower)
        #expect(r.source == .device)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func deviceFailureFallsBackToTheCloud() async {
        let device = ScriptedModel(.device, [.fail("modelNotReady")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "vanity and top", price: "forty-two hundred")])
        let r = await parser(.generableSpan, device: device, cloud: cloud).parse(vanity)
        #expect(r.source == .cloud("m"))
        #expect(r.lines.map(\.price) == [4200])
        #expect(r.deviceError == "modelNotReady")
    }

    @Test func deviceFailureWithoutCloudReportsTheErrorAndInventsNothing() async {
        let device = ScriptedModel(.device, [.fail("modelNotReady")])
        let r = await parser(.toolsSpan, device: device, cloud: nil).parse(vanity)
        #expect(r.outcomes.isEmpty)
        #expect(r.deviceError == "modelNotReady")
        #expect(r.source == .device)
    }

    @Test func checklistTicksFromTheDeviceAreKept() async {
        let device = ScriptedModel(.device, [.owner(item: "permit")])
        let r = await parser(.toolsSpan, device: device, cloud: nil).parse(Sentence(id: "s3", text: "Permit's on you."), checklist: .bathroomFallback)
        #expect(r.outcomes == [.excluded(item: "permit", sentenceId: "s3")])
        #expect(r.checklist?.item("permit")?.owner == true)
    }

    @Test func smallTalkIsNotEscalated() async {
        let device = ScriptedModel(.device, [])
        let cloud = ScriptedModel(.cloud("m"), [])
        let r = await parser(.toolsSpan, device: device, cloud: cloud).parse(Sentence(id: "s4", text: "Nice house, how long have you been here?"))
        #expect(r.outcomes.isEmpty)
        #expect(!r.escalated)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func deviceSilentOnAPricedSentenceGoesToTheCloud() async {
        let device = ScriptedModel(.device, [])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "vanity and top", price: "forty-two hundred")])
        let r = await parser(.generableSpan, device: device, cloud: cloud).parse(vanity)
        #expect(r.escalated)
        #expect(r.lines.map(\.price) == [4200])
    }

    @Test func wrongWordsFromTheDeviceGoToTheCloud() async {
        let device = ScriptedModel(.device, [.add(item: "vanity", price: "four thousand")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "vanity and top", price: "forty-two hundred")])
        let r = await parser(.toolsSpan, device: device, cloud: cloud).parse(vanity)
        #expect(r.escalated)
        #expect(r.lines.map(\.price) == [4200])
    }

    @Test func cloudReParseUsesOneGuidedGenerationCallEvenInToolsMode() async {
        // Core measurement: tools cost two cloud requests per sentence (tool turn + final answer), a JSON schema one.
        let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "shower door", price: "eight-fifty")])
        let r = await parser(.toolsSpan, device: device, cloud: cloud).parse(shower)
        #expect(r.escalated)
        #expect(await device.calls == ["tools"])
        #expect(await cloud.calls == ["spans"])
    }

    @Test func aSpokenPriceNoLineAccountsForGoesToTheCloud() async {
        // Batch X051: the device kept the thermostat and dropped the furnace.
        let text = Sentence(id: "s5", text: "Furnace is eighty-five hundred, the thermostat, um, one-ninety.")
        let device = ScriptedModel(.device, [.add(item: "thermostat", price: "one-ninety")])
        let cloud = ScriptedModel(.cloud("m"), [.add(item: "furnace", price: "eighty-five hundred"), .add(item: "thermostat", price: "one-ninety")])
        let r = await parser(.generableSpan, device: device, cloud: cloud).parse(text)
        #expect(r.escalated)
        #expect(r.lines.map(\.price) == [8500, 190])
    }

    @Test func quantitiesDoNotCountAsMissingPrices() async {
        let text = Sentence(id: "s6", text: "Baseboard's two and a quarter a foot, and there's maybe sixty feet.")
        let device = ScriptedModel(.device, [.add(item: "baseboard", price: "two and a quarter", unit: "ft", qty: "sixty feet")])
        let cloud = ScriptedModel(.cloud("m"), [])
        let r = await parser(.generableSpan, device: device, cloud: cloud).parse(text)
        #expect(!r.escalated)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func aCorrectedPriceDoesNotCountAsMissing() async {
        let text = Sentence(id: "s7", text: "Baseboard's two-fifty a foot... no, two and a quarter a foot, and there's maybe sixty feet.")
        let device = ScriptedModel(.device, [.add(item: "baseboard", price: "two and a quarter", unit: "ft", qty: "sixty feet")])
        let cloud = ScriptedModel(.cloud("m"), [])
        let r = await parser(.generableSpan, device: device, cloud: cloud).parse(text)
        #expect(!r.escalated)
        #expect(await cloud.prompts.isEmpty)
    }

    @Test func anEmptyCloudAnswerDoesNotReplaceTheDeviceLines() async {
        let device = ScriptedModel(.device, [.add(item: "shower door", price: "eight-fifty", unit: "ft")])
        let cloud = ScriptedModel(.cloud("m"), [])
        let r = await parser(.generableSpan, device: device, cloud: cloud).parse(shower)
        #expect(r.source == .device)
        #expect(r.lines.map(\.price) == [8.5])
        #expect(r.cloudError == "cloud answer was empty")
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

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

