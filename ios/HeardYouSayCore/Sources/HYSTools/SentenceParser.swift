import Foundation
import FoundationModels
import HYSCore

/// Who answered: the model on the phone, or a named cloud model through Firebase AI Logic.
public enum InferenceSource: Sendable, Equatable {
    case device
    case cloud(String)

    public var label: String {
        switch self {
        case .device: "device"
        case let .cloud(m): "cloud:\(m)"
        }
    }
}

/// A language model backend for one sentence. The on-device backend is `SystemModelBackend`;
/// Firebase AI Logic backends (hybrid and cloud-only) live in ../HYSFirebase.
public protocol SentenceModel: Sendable {
    /// Tools mode: run a session with our tools; the tools record what the model copied.
    func respond(to prompt: String, instructions: String, tools: [any Tool]) async throws -> InferenceSource
    /// Guided-generation mode: one call returning every item of the sentence.
    func spans(for prompt: String, instructions: String) async throws -> ([ModelSpan], InferenceSource)
}

/// Apple Foundation Models on the device, called directly (no network, no App Check).
public struct SystemModelBackend: SentenceModel {
    public init() {}

    public static var availability: String { "\(SystemLanguageModel.default.availability)" }
    public static var isAvailable: Bool { SystemLanguageModel.default.isAvailable }

    public func respond(to prompt: String, instructions: String, tools: [any Tool]) async throws -> InferenceSource {
        let session = LanguageModelSession(model: .default, tools: tools, instructions: instructions)
        _ = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0))
        return .device
    }

    public func spans(for prompt: String, instructions: String) async throws -> ([ModelSpan], InferenceSource) {
        let session = LanguageModelSession(model: .default, instructions: instructions)
        let out = try await session.respond(to: prompt, generating: SpanList.self, options: GenerationOptions(temperature: 0)).content
        return (out.modelSpans, .device)
    }
}

/// Why a sentence's answer is questionable (the reasons of the core measurement's route).
public enum CheckReason: String, Sendable, CaseIterable {
    /// R6: the on-device model failed or refused (Apple's safety filter on asbestos, for example).
    case deviceFailed = "device_failed"
    /// R1: a price was said that no line or question accounts for.
    case spokenPriceWithoutLine = "spoken_price_without_line"
    /// R2: the price words of a line are not in the sentence.
    case priceWordsNotInSentence = "price_words_not_in_sentence"
    /// A line's code-computed confidence is below `HYSConfig.cloudConfidenceThreshold`.
    case lowConfidence = "low_confidence"
    /// R3: an item without one firm price.
    case unclear
    /// R4: a rate outside its plausible range.
    case implausible
    /// The cloud check read the sentence differently (the lines became Ask-now cards).
    case cloudDisagrees = "cloud_disagrees"
}

public struct SentenceResult: Sendable {
    public var outcomes: [Outcome]
    /// Who produced `outcomes`.
    public var source: InferenceSource
    /// The device answer was weak and a better cloud answer replaced it.
    public var escalated: Bool
    public var deviceError: String?
    public var cloudError: String?
    public var checklist: Checklist?
    public var milliseconds: Double
    /// Reasons found in the answer shown (empty when it is clean).
    public var checkReasons: [CheckReason] = []
    /// Show a "?" on this sentence's items: the answer shown has a reason to doubt it.
    public var needsCheck: Bool = false
    /// A cloud model read this sentence: it answered it, or its reading was compared with the phone's.
    public var cloudChecked: Bool = false
    /// The sentence text was sent to a cloud model (for the "N sentences on this phone · M sent" counter).
    /// The hybrid model's own cloud fallback counts too.
    public var textSent: Bool = false

    public init(outcomes: [Outcome], source: InferenceSource, escalated: Bool = false, deviceError: String? = nil, cloudError: String? = nil,
                checklist: Checklist? = nil, milliseconds: Double = 0) {
        self.outcomes = outcomes
        self.source = source
        self.escalated = escalated
        self.deviceError = deviceError
        self.cloudError = cloudError
        self.checklist = checklist
        self.milliseconds = milliseconds
    }

    public var lines: [LineItem] {
        outcomes.compactMap { if case let .line(l) = $0 { l } else { nil } }
    }
}

/// Device first. The sentence TEXT may go to the cloud only while all three hold: the cloud is switched on
/// in Remote Config (`cloud_enabled`), the homeowner's "Check prices in the cloud" switch is on
/// (`checkPricesInCloud`, default `cloud_check_every_price` = true), and `cloudAllowed` says yes (network).
/// Switch off: a questionable sentence keeps the device answer with a "?" and Ask-now cards on the phone.
/// Switch on: every sentence with a number, and every questionable one, is read by the cloud model; a weak
/// device answer is replaced by a better cloud answer, a confident one is compared and a disagreement becomes
/// an Ask-now card. Audio never leaves.
public struct SentenceParser: Sendable {
    public var config: HYSConfig
    public var device: any SentenceModel
    /// First-pass model that may answer from the cloud (Firebase AI Logic HybridModel); used instead of `device`
    /// only while sentence text may leave, decided per sentence.
    public var hybrid: (any SentenceModel)?
    public var cloud: (any SentenceModel)?
    public var checkPricesInCloud: @Sendable () -> Bool
    public var cloudAllowed: @Sendable () -> Bool

    public init(config: HYSConfig, device: any SentenceModel, hybrid: (any SentenceModel)? = nil, cloud: (any SentenceModel)?,
                checkPricesInCloud: @escaping @Sendable () -> Bool, cloudAllowed: @escaping @Sendable () -> Bool) {
        self.config = config
        self.device = device
        self.hybrid = hybrid
        self.cloud = cloud
        self.checkPricesInCloud = checkPricesInCloud
        self.cloudAllowed = cloudAllowed
    }

    /// The parser as the app wires it: the first pass may use the hybrid model (device first, cloud if the
    /// device model is unavailable) only while sentence text may leave — checked per sentence against the
    /// current `config`, switch and network; otherwise the on-device-only model.
    public static func wired(config: HYSConfig, hybrid: any SentenceModel, localOnly: any SentenceModel, cloud: (any SentenceModel)?,
                             checkPricesInCloud: @escaping @Sendable () -> Bool, cloudAllowed: @escaping @Sendable () -> Bool) -> SentenceParser {
        SentenceParser(config: config, device: localOnly, hybrid: hybrid, cloud: cloud, checkPricesInCloud: checkPricesInCloud, cloudAllowed: cloudAllowed)
    }

    /// May the sentence text leave the phone right now?
    public var sentenceTextMayLeave: Bool { config.cloudEnabled && checkPricesInCloud() && cloudAllowed() }

    private struct Run {
        var outcomes: [Outcome]
        var checklist: Checklist?
        var source: InferenceSource
    }

    /// - Parameter onDeviceAnswer: called with the phone's answer before a cloud check starts, so the screen can
    ///   show the line at once and update it when the check returns (not called when no check follows).
    public func parse(_ sentence: Sentence, checklist: Checklist? = nil,
                      onDeviceAnswer: (@Sendable (SentenceResult) async -> Void)? = nil) async -> SentenceResult {
        let started = ContinuousClock.now
        func ms() -> Double {
            let d = ContinuousClock.now - started
            return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        }

        var deviceRun: Run?
        var deviceError: String?
        var cloudCalled = false
        let firstPass: any SentenceModel = sentenceTextMayLeave ? (hybrid ?? device) : device
        let viaHybrid = sentenceTextMayLeave && hybrid != nil
        do {
            deviceRun = try await withTimeout(config.deviceTimeout, "on-device answer") { [self] in
                try await run(firstPass, sentence, checklist, mode: config.parseMode)
            }
        } catch { deviceError = describe(error) }
        let deviceReview = review(deviceRun?.outcomes ?? [], sentence, deviceFailed: deviceRun == nil)

        func onPhone(cloudError: String? = nil, cloudAnswered: Bool = false) -> SentenceResult {
            var r = SentenceResult(outcomes: deviceRun?.outcomes ?? [], source: deviceRun?.source ?? .device, escalated: false,
                                   deviceError: deviceError, cloudError: cloudError, checklist: deviceRun?.checklist ?? checklist, milliseconds: ms())
            r.outcomes += deviceReview.questions
            r.checkReasons = deviceReview.reasons
            r.needsCheck = !deviceReview.reasons.isEmpty
            r.cloudChecked = cloudAnswered || (deviceRun.map { if case .cloud = $0.source { true } else { false } } ?? false)
            // A failed hybrid pass may have tried Gemini first: count it as sent rather than under-count.
            r.textSent = r.cloudChecked || cloudCalled || (viaHybrid && deviceRun == nil)
            return r
        }

        let hasNumber = !SpokenNumber.amounts(in: sentence.text).isEmpty
        let alreadyCloud = deviceRun.map { if case .cloud = $0.source { true } else { false } } ?? false
        guard sentenceTextMayLeave, let cloud, !alreadyCloud, hasNumber || !deviceReview.reasons.isEmpty else { return onPhone() }
        if let onDeviceAnswer { await onDeviceAnswer(onPhone()) }
        // The switch or the network may have changed while the screen showed the early answer.
        guard sentenceTextMayLeave else { return onPhone() }

        cloudCalled = true
        let c: Run
        do {
            // One guided-generation call: tools would cost two cloud requests per sentence (core measurement).
            c = try await withTimeout(config.cloudTimeout, "cloud check") { [self] in
                try await run(cloud, sentence, checklist, mode: .generableSpan)
            }
        } catch { return onPhone(cloudError: describe(error)) }

        if c.outcomes.isEmpty, let d = deviceRun, !d.outcomes.isEmpty { return onPhone(cloudError: "cloud answer was empty", cloudAnswered: true) }
        let cloudReview = review(c.outcomes, sentence, deviceFailed: false)

        func fromCloud() -> SentenceResult {
            var r = SentenceResult(outcomes: c.outcomes + cloudReview.questions, source: c.source, escalated: deviceRun != nil,
                                   deviceError: deviceError, cloudError: nil, checklist: c.checklist, milliseconds: ms())
            r.checkReasons = cloudReview.reasons
            r.needsCheck = !cloudReview.reasons.isEmpty
            r.cloudChecked = true
            r.textSent = true
            return r
        }

        guard let d = deviceRun else { return fromCloud() }
        if !deviceReview.reasons.isEmpty {
            // A weak device answer: the cloud answer replaces it unless the cloud answer is weaker still.
            if cloudReview.reasons.count > deviceReview.reasons.count {
                return onPhone(cloudError: "cloud answer was weaker than the device answer", cloudAnswered: true)
            }
            return fromCloud()
        }

        // A confident device answer, checked: keep the device lines the cloud read the same way.
        var r = onPhone(cloudAnswered: true)
        r.outcomes = compare(device: d.outcomes, cloud: c.outcomes)
        if r.outcomes.contains(where: { if case let .ask(a) = $0 { a.reason == .cloudDisagrees } else { false } }) {
            r.checkReasons = [.cloudDisagrees]
            r.needsCheck = true
        }
        return r
    }

    struct Review {
        var reasons: [CheckReason]
        /// Ask-now cards for prices that were heard but that no item took.
        var questions: [Outcome]
    }

    /// The route's reasons for one answer, and a question for every heard price no line or question accounts for.
    func review(_ outcomes: [Outcome], _ sentence: Sentence, deviceFailed: Bool) -> Review {
        var reasons: Set<CheckReason> = deviceFailed ? [.deviceFailed] : []
        var accounted: [Double] = []
        var lines: [LineItem] = []
        var questioned = false
        for o in outcomes {
            switch o {
            case let .line(l):
                if l.confidence < config.cloudConfidenceThreshold { reasons.insert(.lowConfidence) }
                accounted.append(l.price)
                if let q = l.qty { accounted.append(q) }
                lines.append(l)
            case let .ask(a):
                switch a.reason {
                case .priceNotHeard: reasons.insert(.priceWordsNotInSentence)
                case .unclearPrice: reasons.insert(.unclear); questioned = true
                case .implausiblePrice: reasons.insert(.implausible); questioned = true
                default: break
                }
            case .excluded:
                continue
            }
        }
        var questions: [Outcome] = []
        if !questioned {
            var money = SpokenNumber.amounts(in: sentence.text).filter { $0.measure == nil && !$0.isRange }
            // After a correction only the last spoken price counts; the earlier one was taken back.
            if TextMatch.hasCorrection(sentence.text), let last = money.last { money = [last] }
            // A line took these words when they read as its price in its unit ("eight-fifty" = $8.50 a foot).
            func taken(_ a: SpokenAmount) -> Bool {
                accounted.contains { abs($0 - a.value) < 0.005 } || lines.contains { l in
                    SpokenNumber.amount(fromWords: String(sentence.text[a.range]), unit: l.unit).map { abs($0 - l.price) < 0.005 } ?? false
                }
            }
            for a in money where !taken(a) {
                reasons.insert(.spokenPriceWithoutLine)
                let p = Money.format(dollars: a.value)
                questions.append(.ask(AskNow(item: p, question: "\(p): what is it for?", reason: .priceWithoutItem,
                                             suggestedPrice: a.value, sentenceId: sentence.id)))
                accounted.append(a.value)
            }
        }
        return Review(reasons: CheckReason.allCases.filter(reasons.contains), questions: questions)
    }

    /// Device lines the cloud read with the same item and price stay; any other device line becomes a
    /// question (with the cloud's price when the cloud priced the same item), and a cloud line the device did
    /// not have becomes a question too.
    func compare(device: [Outcome], cloud: [Outcome]) -> [Outcome] {
        let devLines = device.compactMap { if case let .line(l) = $0 { l } else { nil } }
        var cloudLines = cloud.compactMap { if case let .line(l) = $0 { l } else { nil } }
        // A lump sum and "each" with no count say the same price; a rate and a lump sum do not.
        func same(_ a: LineItem, _ b: LineItem) -> Bool {
            let single: Set<RateUnit> = [.lump, .each]
            return abs(a.price - b.price) < 0.005 && (a.unit == b.unit || (single.contains(a.unit) && single.contains(b.unit) && (a.qty ?? 1) == 1 && (b.qty ?? 1) == 1))
        }
        func price(_ l: LineItem) -> String { Money.format(dollars: l.price) + l.unit.phrase }
        func label(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

        var out: [Outcome] = []
        for o in device {
            guard case let .line(d) = o else { out.append(o); continue }
            // Cloud lines naming the same work, best name overlap first ("floor tile" before "wall tile").
            let scored = cloudLines.indices.map { ($0, TextMatch.itemOverlap(d.item, cloudLines[$0].item)) }.filter { $0.1 > 0 }
            let best = scored.map(\.1).max()
            let sameItem = scored.filter { $0.1 == best }.map(\.0)
            // Without a cloud line for the same item, a cloud line no device line names can still confirm the price.
            let pool = sameItem.isEmpty
                ? cloudLines.indices.filter { i in !devLines.contains { TextMatch.sameItem($0.item, cloudLines[i].item) } }
                : sameItem
            if let i = pool.first(where: { same(d, cloudLines[$0]) }) {
                cloudLines.remove(at: i)
                out.append(o)
            } else if let i = sameItem.first {
                let c = cloudLines.remove(at: i)
                out.append(.ask(AskNow(item: d.item, question: "\(label(d.item)): \(price(d)) or \(price(c))?", reason: .cloudDisagrees,
                                       suggestedPrice: c.price, sentenceId: d.sentenceId)))
            } else {
                out.append(.ask(AskNow(item: d.item, question: "\(label(d.item)): \(price(d)) — is that right?", reason: .cloudDisagrees,
                                       sentenceId: d.sentenceId)))
            }
        }
        for c in cloudLines {
            out.append(.ask(AskNow(item: c.item, question: "\(label(c.item)): \(price(c)) — did they say that?", reason: .cloudDisagrees,
                                   suggestedPrice: c.price, sentenceId: c.sentenceId)))
        }
        return out
    }

    private func run(_ model: any SentenceModel, _ sentence: Sentence, _ checklist: Checklist?, mode: ParseMode) async throws -> Run {
        let collector = SentenceCollector(sentence: sentence, checklist: checklist)
        let source: InferenceSource
        switch mode {
        case .toolsSpan:
            source = try await model.respond(to: sentence.text, instructions: Prompts.tools,
                                             tools: [AddLineItem(collector: collector), FlagUnclear(collector: collector), TickChecklist(collector: collector)])
        case .generableSpan:
            let (spans, s) = try await model.spans(for: sentence.text, instructions: Prompts.spans)
            await collector.set(spans)
            source = s
        }
        return Run(outcomes: await collector.outcomes(rules: config.plausibility), checklist: await collector.checklist, source: source)
    }
}

struct TimedOut: Error, LocalizedError {
    let what: String
    let seconds: Double
    var errorDescription: String? { "\(what) timed out after \(String(format: "%g", seconds)) s" }
}

/// Runs `op`, but gives up after `seconds`: the caller gets `TimedOut` and the operation is cancelled and left
/// to finish on its own (a stalled network call may ignore cancellation; the sentence must not wait for it).
func withTimeout<T: Sendable>(_ seconds: Double, _ what: String, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    let once = OnceFlag()
    return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
        let work = Task {
            do {
                let v = try await op()
                if once.claim() { cont.resume(returning: v) }
            } catch {
                if once.claim() { cont.resume(throwing: error) }
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if once.claim() {
                work.cancel()
                cont.resume(throwing: TimedOut(what: what, seconds: seconds))
            }
        }
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

func describe(_ error: Error) -> String {
    if let d = (error as? LocalizedError)?.errorDescription { return d }
    let ns = error as NSError
    return ns.userInfo[NSLocalizedDescriptionKey] as? String ?? String(describing: error)
}

/// Picks the model per call: one that may use the cloud (Firebase AI Logic hybrid) only while the cloud is
/// switched on and allowed, otherwise the on-device-only model. Keeps the kill switch and consent in force
/// even when the on-device model is unavailable and the hybrid would fall back to the cloud.
public struct ConsentAwareModel: SentenceModel {
    public let withCloud: any SentenceModel
    public let localOnly: any SentenceModel
    public let cloudAllowed: @Sendable () -> Bool

    public init(withCloud: any SentenceModel, localOnly: any SentenceModel, cloudAllowed: @escaping @Sendable () -> Bool) {
        self.withCloud = withCloud
        self.localOnly = localOnly
        self.cloudAllowed = cloudAllowed
    }

    public func respond(to prompt: String, instructions: String, tools: [any Tool]) async throws -> InferenceSource {
        try await (cloudAllowed() ? withCloud : localOnly).respond(to: prompt, instructions: instructions, tools: tools)
    }

    public func spans(for prompt: String, instructions: String) async throws -> ([ModelSpan], InferenceSource) {
        try await (cloudAllowed() ? withCloud : localOnly).spans(for: prompt, instructions: instructions)
    }
}
