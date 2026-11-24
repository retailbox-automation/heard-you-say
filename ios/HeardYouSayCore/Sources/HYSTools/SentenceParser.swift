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

public struct SentenceResult: Sendable {
    public var outcomes: [Outcome]
    public var source: InferenceSource
    /// The device answered with low confidence and the cloud answered instead.
    public var escalated: Bool
    public var deviceError: String?
    public var cloudError: String?
    public var checklist: Checklist?
    public var milliseconds: Double

    public var lines: [LineItem] {
        outcomes.compactMap { if case let .line(l) = $0 { l } else { nil } }
    }
}

/// Device first; the sentence TEXT goes to the cloud only when the device answer is weak, the cloud is
/// switched on in Remote Config, and `cloudAllowed` says yes (consent and network). Audio never leaves.
public struct SentenceParser: Sendable {
    public var config: HYSConfig
    public var device: any SentenceModel
    public var cloud: (any SentenceModel)?
    public var cloudAllowed: @Sendable () -> Bool

    public init(config: HYSConfig, device: any SentenceModel, cloud: (any SentenceModel)?, cloudAllowed: @escaping @Sendable () -> Bool) {
        self.config = config
        self.device = device
        self.cloud = cloud
        self.cloudAllowed = cloudAllowed
    }

    private struct Run {
        var outcomes: [Outcome]
        var checklist: Checklist?
        var source: InferenceSource
    }

    public func parse(_ sentence: Sentence, checklist: Checklist? = nil) async -> SentenceResult {
        let started = ContinuousClock.now
        func ms() -> Double {
            let d = ContinuousClock.now - started
            return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        }

        var deviceRun: Run?
        var deviceError: String?
        do { deviceRun = try await run(device, sentence, checklist, mode: config.parseMode) } catch { deviceError = describe(error) }

        if let d = deviceRun, !needsCloud(d.outcomes, sentence) {
            return SentenceResult(outcomes: d.outcomes, source: d.source, escalated: false, deviceError: nil, cloudError: nil, checklist: d.checklist, milliseconds: ms())
        }

        var cloudError: String?
        if config.cloudEnabled, let cloud, cloudAllowed() {
            do {
                // One guided-generation call: tools would cost two cloud requests per sentence (core measurement).
                let c = try await run(cloud, sentence, checklist, mode: .generableSpan)
                if c.outcomes.isEmpty, let d = deviceRun, !d.outcomes.isEmpty {
                    return SentenceResult(outcomes: d.outcomes, source: d.source, escalated: false, deviceError: nil,
                                          cloudError: "cloud answer was empty", checklist: d.checklist, milliseconds: ms())
                }
                return SentenceResult(outcomes: c.outcomes, source: c.source, escalated: deviceRun != nil, deviceError: deviceError,
                                      cloudError: nil, checklist: c.checklist, milliseconds: ms())
            } catch { cloudError = describe(error) }
        }

        if let d = deviceRun {
            return SentenceResult(outcomes: d.outcomes, source: d.source, escalated: false, deviceError: nil, cloudError: cloudError, checklist: d.checklist, milliseconds: ms())
        }
        return SentenceResult(outcomes: [], source: .device, escalated: false, deviceError: deviceError, cloudError: cloudError, checklist: checklist, milliseconds: ms())
    }

    /// Weak device answer: a low-confidence line, price words not in the sentence, silence on a sentence with a
    /// price, or a spoken price that no line accounts for (the device dropped an item).
    func needsCloud(_ outcomes: [Outcome], _ sentence: Sentence) -> Bool {
        var accounted: [Double] = []
        var questioned = false
        for o in outcomes {
            switch o {
            case let .line(l) where l.confidence < config.cloudConfidenceThreshold: return true
            case let .ask(a) where a.reason == .priceNotHeard: return true
            case let .line(l):
                accounted.append(l.price)
                if let q = l.qty { accounted.append(q) }
            case let .ask(a):
                if a.reason == .unclearPrice || a.reason == .implausiblePrice { questioned = true }
            case .excluded:
                continue
            }
        }
        let amounts = SpokenNumber.amounts(in: sentence.text)
        if outcomes.isEmpty { return !amounts.isEmpty }
        if questioned { return false }
        var money = amounts.filter { $0.measure == nil && !$0.isRange }
        // After a correction only the last spoken price counts; the earlier one was taken back.
        if TextMatch.hasCorrection(sentence.text), let last = money.last { money = [last] }
        return money.contains { a in !accounted.contains { abs($0 - a.value) < 0.005 } }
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

func describe(_ error: Error) -> String {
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
