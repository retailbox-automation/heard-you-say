import Foundation
import FoundationModels
import HYSCore
import HYSTools

/// Counts the calls the app makes to each model, so the screen and the logs can show that with
/// "Check prices in the cloud" off no cloud or hybrid model is ever called.
final class CallLedger: @unchecked Sendable {
    struct Snapshot: Equatable, Sendable, Codable {
        /// Apple Foundation Models only (through Firebase AI Logic `.systemModel()`): never leaves the phone.
        var local = 0
        /// Firebase AI Logic HybridModel: on-device first, Gemini when the on-device model is unavailable.
        var hybrid = 0
        /// Gemini through Firebase AI Logic.
        var cloud = 0
        /// Evening pairing calls (Gemini through Firebase AI Logic).
        var pairing = 0
    }

    enum Kind: String, Sendable { case local, hybrid, cloud, pairing }

    private let lock = NSLock()
    private var s = Snapshot()

    var snapshot: Snapshot { lock.withLock { s } }

    func record(_ kind: Kind) {
        let now: Snapshot = lock.withLock {
            switch kind {
            case .local: s.local += 1
            case .hybrid: s.hybrid += 1
            case .cloud: s.cloud += 1
            case .pairing: s.pairing += 1
            }
            return s
        }
        AppLog.line("HYS-LEDGER", now)
    }
}

/// A model wrapper that records each call in the ledger before passing it on.
struct CountingModel: SentenceModel {
    let kind: CallLedger.Kind
    let inner: any SentenceModel
    let ledger: CallLedger

    func respond(to prompt: String, instructions: String, tools: [any Tool]) async throws -> InferenceSource {
        ledger.record(kind)
        return try await inner.respond(to: prompt, instructions: instructions, tools: tools)
    }

    func spans(for prompt: String, instructions: String) async throws -> ([ModelSpan], InferenceSource) {
        ledger.record(kind)
        return try await inner.spans(for: prompt, instructions: instructions)
    }
}

/// The three models the sentence router is wired with.
struct SentenceModels: Sendable {
    var hybrid: any SentenceModel
    var localOnly: any SentenceModel
    var cloud: (any SentenceModel)?
}

enum ParserWiring {
    /// The router exactly as the app runs it: `SentenceParser.wired` with every model counted. The sentence text
    /// may leave only while Remote Config's `cloud_enabled`, the homeowner's switch and the network all say yes;
    /// otherwise only the on-device model is called.
    static func parser(config: HYSConfig, models: SentenceModels, ledger: CallLedger,
                       checkPrices: @escaping @Sendable () -> Bool, online: @escaping @Sendable () -> Bool) -> SentenceParser {
        SentenceParser.wired(config: config,
                             hybrid: CountingModel(kind: .hybrid, inner: models.hybrid, ledger: ledger),
                             localOnly: CountingModel(kind: .local, inner: models.localOnly, ledger: ledger),
                             cloud: models.cloud.map { CountingModel(kind: .cloud, inner: $0, ledger: ledger) },
                             checkPricesInCloud: checkPrices, cloudAllowed: online)
    }
}

/// A Bool shared between the main actor (the switch on screen) and the parser's background calls.
final class SharedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var v: Bool
    init(_ v: Bool) { self.v = v }
    var value: Bool {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
}

enum AppLog {
    /// One machine-readable line on stdout (the simulator console), e.g. `HYS-LEDGER {"cloud":0,…}`.
    static func line(_ tag: String, _ value: some Encodable) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let json = (try? enc.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        FileHandle.standardOutput.write(Data("\(tag) \(json)\n".utf8))
    }
}
