import Foundation
import Observation
import HYSCore
import HYSFirebase
import HYSTools

enum ListeningState: Equatable, Sendable {
    case idle
    /// Connecting to the speech source (the Mac bridge may not be running yet).
    case waiting
    case live
    case ended
    /// Live listening cannot run here (no on-device English speech model).
    case unavailable(String)
    case failed(String)
}

enum InputMode: String, CaseIterable, Sendable {
    /// Apple's on-device SpeechTranscriber running on the Mac next to the simulator, over a local WebSocket.
    case bridge
    /// The iPhone microphone into SpeechAnalyzer + SpeechTranscriber on the phone.
    case mic

    var title: String {
        switch self {
        case .bridge: "Mac speech bridge"
        case .mic: "iPhone microphone"
        }
    }
}

/// One finished sentence of the contractor and what the router made of it.
struct SentenceEntry: Identifiable, Sendable {
    let id: String
    var sentence: Sentence
    var phase: EntryPhase = .parsing
    var result: SentenceResult?
    var bubbles: [Bubble] = []
    /// Seconds into the recording (from the recognizer), for stitching a follow-up onto this sentence.
    var end: Double?
    /// The text of an earlier reading of this sentence (before a follow-up was stitched on) went to the cloud.
    var sentBefore = false
}

/// The recognizer sometimes ends a sentence at a pause inside it: "Shower valve is 400." + "No, make it 450.",
/// "Glass door depends on what you go with." + "somewhere between 900 and 1,500.". Such a follow-up, said right after,
/// is stitched onto the previous sentence and the whole sentence is read again, so a self-correction corrects that
/// line instead of adding a second one. (App layer only: the parser of one sentence is unchanged.)
enum SentenceStitching {
    /// A follow-up starts within this many seconds of the previous sentence's end.
    static let maxGap = 3.0
    nonisolated(unsafe) static let lead = try! Regex(
        #"^(?:(?:no|nope|sorry|wait|oh)[,.!]?\s+)?(?:make it|actually|scratch that|i mean|call it|let'?s say)\b"#).ignoresCase()
    nonisolated(unsafe) static let noNumber = try! Regex(
        #"^no[,.!]?\s+(?:\$?\d|a hundred|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)\b"#).ignoresCase()

    static func joins(_ text: String, previousEnd: Double?, start: Double) -> Bool {
        guard let previousEnd, start - previousEnd <= maxGap else { return false }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The recognizer starts a sentence it cut mid-way with a lower-case letter.
        if let f = t.first, f.isLowercase { return true }
        return t.prefixMatch(of: lead) != nil || t.prefixMatch(of: noNumber) != nil
    }
}

/// Development log line `HYS-OUTCOME`: what the screen showed for one sentence.
private struct OutcomeLog: Encodable {
    let id: String
    let heard: String
    let source: String
    let needs_check: Bool
    let bubbles: [String]
    let heard_so_far: String
}

/// One sentence in the log line `HYS-SENTENCE` (counts and flags; no sentence text).
private struct SentenceLog: Encodable {
    let id: String
    let phase: String
    let source: String
    let ms: Int
    let text_sent: Bool
    let cloud_checked: Bool
    let needs_check: Bool
    let lines: Int
    let asks: Int
    let device_error: String?
    let cloud_error: String?
}

/// The walkthrough on the homeowner's phone: transcript events in, the parser's outcomes out, plus the
/// counters the screen shows. Sentences are parsed one at a time, in the order they were said.
@MainActor
@Observable
final class WalkthroughModel {
    static let switchKey = "HYSCheckPricesInCloud"

    /// The homeowner's "Check prices in the cloud" switch (default: Remote Config `cloud_check_every_price`).
    var checkPricesInCloud: Bool {
        didSet {
            flag.value = checkPricesInCloud
            if persistSwitch { defaults.set(checkPricesInCloud, forKey: Self.switchKey) }
        }
    }

    var room = "Guest bath"
    /// "Contractor A" for the first walkthrough, "Contractor B" for the second (the evening comparison).
    private(set) var contractor = WalkthroughModel.contractorLabel(0)
    /// Earlier walkthroughs of this job, kept in memory only (nothing is stored on disk or in Firestore yet).
    private(set) var earlierWalkthroughs: [Estimate] = []
    /// The view opens the comparison when this turns true (evening demo launch option).
    var compareRequested = false
    /// The view opens this sheet ("confirm", "settings") or closes any when nil (evening tour launch option).
    var requestedSheet: String?
    var inputMode: InputMode = .bridge
    var bridgeURL = BridgeClient.defaultURL
    var firebaseConfigured = false
    private(set) var configProblems: [String] = []

    private(set) var entries: [SentenceEntry] = []
    private(set) var volatileText = ""
    private(set) var listening: ListeningState = .idle
    private(set) var estimate: Estimate
    /// Checklist questions when the walkthrough ends: required items nobody mentioned.
    private(set) var closingAsks: [AskNow] = []
    private(set) var checklist = Checklist.bathroomFallback
    private(set) var config: HYSConfig
    private(set) var ledgerSnapshot = CallLedger.Snapshot()

    @ObservationIgnored let ledger: CallLedger
    @ObservationIgnored private var parser: SentenceParser
    @ObservationIgnored private let flag: SharedFlag
    @ObservationIgnored private let online: @Sendable () -> Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var confirmed: Set<String> = []
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var counter = 0
    /// False while the switch follows a new Remote Config default (only the homeowner's own choice is stored).
    @ObservationIgnored private var persistSwitch = true
    /// Evening pairing model (Firebase AI Logic, Gemini only); nil without Firebase.
    @ObservationIgnored var pairing: (any PairingModel)?
    /// Development launch options: confirm every heard line, and run A → B → compare by itself.
    @ObservationIgnored var autoConfirm = false
    @ObservationIgnored var eveningDemo = false
    /// Evening demo: show the confirm list and the settings after the first walkthrough (screenshots), and the
    /// cloud price check setting for the second contractor's walkthrough (nil = keep the switch as it is).
    @ObservationIgnored var eveningTour = false
    @ObservationIgnored var secondContractorChecksPrices: Bool?
    /// Development: log each sentence's bubbles (with the heard text) to the console, for checking a run against its script.
    @ObservationIgnored var logOutcomes = false
    /// Called with the walkthrough's counters when it ends (Firestore `runs/{uuid}`; nil = nothing is written).
    @ObservationIgnored var runLogger: (@Sendable (RunMeta) async -> Void)?

    init(config: HYSConfig, models: SentenceModels, ledger: CallLedger, online: @escaping @Sendable () -> Bool, defaults: UserDefaults) {
        // A launch argument (`-HYSCheckPricesInCloud NO`) arrives as a string; `bool(forKey:)` reads both forms.
        let on = defaults.object(forKey: Self.switchKey) != nil ? defaults.bool(forKey: Self.switchKey) : config.cloudCheckEveryPrice
        let flag = SharedFlag(on)
        self.config = config
        self.ledger = ledger
        self.online = online
        self.defaults = defaults
        self.flag = flag
        checkPricesInCloud = on
        estimate = Estimate(label: "Contractor A")
        parser = ParserWiring.parser(config: config, models: models, ledger: ledger, checkPrices: { flag.value }, online: online)
    }

    // MARK: Counters on screen

    var sentencesHeard: Int { entries.count }
    /// Sentences whose text was sent to a cloud model (the hybrid model's own fallback counts too).
    var sentencesSent: Int { entries.filter { $0.sentBefore || $0.result?.textSent == true }.count }
    var heardTotalCents: Int64 { estimate.totals.totalCents }

    // MARK: Configuration

    /// New Remote Config values (or models): later sentences use them. The switch follows the new default unless
    /// the homeowner (or a launch argument) set it.
    func apply(config: HYSConfig, models: SentenceModels, problems: [String] = []) {
        self.config = config
        configProblems = problems
        if defaults.object(forKey: Self.switchKey) == nil {
            persistSwitch = false
            checkPricesInCloud = config.cloudCheckEveryPrice
            persistSwitch = true
        }
        let flag = self.flag
        parser = ParserWiring.parser(config: config, models: models, ledger: ledger, checkPrices: { flag.value }, online: online)
    }

    // MARK: Transcript

    func receive(_ event: TranscriptEvent) {
        switch event {
        case .started:
            listening = .live
        case let .volatile(t):
            if listening == .waiting || listening == .idle { listening = .live }
            volatileText = t
        case let .final(text, start, end):
            volatileText = ""
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            if listening == .waiting || listening == .idle { listening = .live }
            if let i = entries.indices.last, SentenceStitching.joins(t, previousEnd: entries[i].end, start: start) {
                entries[i].sentBefore = entries[i].sentBefore || entries[i].result?.textSent == true
                entries[i].sentence = Sentence(id: entries[i].id, text: entries[i].sentence.text + " " + t)
                entries[i].end = end
                entries[i].phase = .parsing
                let s = entries[i].sentence
                enqueue { model in await model.process(s) }
                return
            }
            counter += 1
            let s = Sentence(id: "S\(counter)", text: t)
            entries.append(SentenceEntry(id: s.id, sentence: s, end: end))
            enqueue { model in await model.process(s) }
        case .ended:
            listening = .ended
            volatileText = ""
            enqueue { model in
                model.closeWalkthrough()
                if model.eveningDemo { model.advanceEveningDemo() }
            }
        case let .failed(message):
            volatileText = ""
            listening = message == LiveMicTranscriber.unsupportedMessage ? .unavailable(message) : .failed(message)
        }
    }

    func startListening() {
        stopListening()
        closingAsks = []
        listening = .waiting
        let stream: AsyncStream<TranscriptEvent> = switch inputMode {
        case .bridge: BridgeClient(url: bridgeURL).events()
        case .mic: LiveMicTranscriber().events()
        }
        listenTask = Task { [weak self] in
            for await e in stream { self?.receive(e) }
        }
    }

    func stopListening() {
        listenTask?.cancel()
        listenTask = nil
        if listening == .waiting || listening == .live {
            receive(.ended)
        }
    }

    /// Waits until every sentence received so far has been parsed.
    func waitUntilIdle() async {
        while let t = tail {
            await t.value
            if tail == t { return }
        }
    }

    // MARK: Evening

    static func contractorLabel(_ index: Int) -> String {
        "Contractor \(Character(UnicodeScalar(UInt8(65 + min(index, 25)))))"
    }

    /// Keeps this contractor's walkthrough (in memory) and starts a fresh one for the next contractor.
    func startNextContractor() async {
        stopListening()
        await waitUntilIdle()
        earlierWalkthroughs.append(estimate)
        contractor = Self.contractorLabel(earlierWalkthroughs.count)
        entries = []
        volatileText = ""
        closingAsks = []
        checklist = .bathroomFallback
        confirmed = []
        listening = .idle
        rebuild()
    }

    /// The first contractor's confirmed lines against this contractor's: what the evening comparison uses. Only
    /// item names and units reach the cloud model; every amount stays with the lines.
    var compareBids: (a: CloudBid, b: CloudBid)? {
        guard let first = earlierWalkthroughs.first else { return nil }
        return (first.cloudBid(), estimate.cloudBid())
    }

    /// May the evening comparison call the cloud now (Remote Config kill switch and network)?
    var cloudReachable: Bool { config.cloudEnabled && online() }

    // MARK: Confirm

    func setConfirmed(_ lineId: String, _ on: Bool) {
        if on { confirmed.insert(lineId) } else { confirmed.remove(lineId) }
        rebuild()
    }

    /// Everything still worth asking before the contractor leaves: the parser's questions and the checklist's.
    var openQuestions: [AskNow] {
        estimate.asks + closingAsks
    }

    // MARK: Internals

    private func enqueue(_ step: @escaping @MainActor (WalkthroughModel) async -> Void) {
        let prev = tail
        tail = Task { [weak self] in
            await prev?.value
            guard let self else { return }
            await step(self)
        }
    }

    private func process(_ s: Sentence) async {
        let parser = self.parser
        let r = await parser.parse(s, checklist: checklist, onDeviceAnswer: { [weak self] early in
            await self?.update(s.id, early, phase: .checking)
        })
        update(s.id, r, phase: .done)
        if let c = r.checklist { checklist = c }
    }

    private func update(_ id: String, _ r: SentenceResult, phase: EntryPhase) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].result = r
        entries[i].phase = phase
        rebuild()
        ledgerSnapshot = ledger.snapshot
        if logOutcomes, phase == .done {
            AppLog.line("HYS-OUTCOME", OutcomeLog(id: id, heard: entries[i].sentence.text, source: r.source.label, needs_check: r.needsCheck,
                                                  bubbles: entries[i].bubbles.map(\.text), heard_so_far: Money.format(cents: heardTotalCents)))
        }
        AppLog.line("HYS-SENTENCE", SentenceLog(
            id: id, phase: phase == .done ? "done" : "checking", source: r.source.label, ms: Int(r.milliseconds), text_sent: r.textSent,
            cloud_checked: r.cloudChecked, needs_check: r.needsCheck, lines: r.lines.count,
            asks: r.outcomes.filter { if case .ask = $0 { true } else { false } }.count, device_error: r.deviceError, cloud_error: r.cloudError))
    }

    /// Evening demo: after the first walkthrough ends, the second starts; after the second, the comparison opens.
    /// Runs outside the sentence queue: `startNextContractor` waits for that queue to drain.
    private func advanceEveningDemo() {
        if earlierWalkthroughs.isEmpty {
            Task { [weak self] in
                guard let self else { return }
                if self.eveningTour {
                    for sheet in ["confirm", "settings"] {
                        self.requestedSheet = sheet
                        try? await Task.sleep(for: .seconds(7))
                    }
                    self.requestedSheet = nil
                    try? await Task.sleep(for: .seconds(1.5))
                }
                await self.startNextContractor()
                if let on = self.secondContractorChecksPrices { self.checkPricesInCloud = on }
                self.startListening()
            }
        } else {
            compareRequested = true
        }
    }

    private func closeWalkthrough() {
        var c = checklist
        c.cover(with: estimate.lines)
        // Items the contractor did talk about (without a firm price, or as not in his price) were mentioned.
        let talkedAbout = Set((estimate.asks.map(\.item) + estimate.excluded).compactMap { c.item($0)?.item })
        closingAsks = c.askNow(lines: estimate.lines).filter { $0.reason == .notCovered && !talkedAbout.contains($0.item) }
        if logOutcomes, let closing = FeedBuilder.closingText(closingAsks) {
            AppLog.line("HYS-OUTCOME", OutcomeLog(id: "end", heard: "", source: "checklist", needs_check: false, bubbles: [closing],
                                                  heard_so_far: Money.format(cents: heardTotalCents)))
        }
        if let runLogger {
            let times = entries.compactMap { $0.result?.milliseconds }.sorted()
            let meta = RunMeta(createdAt: Int64(Date().timeIntervalSince1970 * 1000), sentencesOnDevice: sentencesHeard,
                               sentencesToCloud: sentencesSent, linesHeard: estimate.lines.count,
                               linesConfirmed: estimate.lines.filter(\.checked).count, cloudCalls: ledger.snapshot.cloud,
                               deviceMsP50: times.isEmpty ? nil : times[times.count / 2], model: config.cloudModel,
                               parseMode: config.parseMode.rawValue)
            Task { await runLogger(meta) }
        }
    }

    private func rebuild() {
        var firstAdded = true
        // "Paint is on you." + "We don't do paint.": the recognizer cut one thought in two and both halves exclude paint.
        var previousExclusions: Set<String> = []
        for i in entries.indices {
            guard let r = entries[i].result else {
                entries[i].bubbles = []
                previousExclusions = []
                continue
            }
            var seen = previousExclusions
            let built = FeedBuilder.bubbles(for: r, phase: entries[i].phase, firstAdded: firstAdded)
            entries[i].bubbles = built.filter { b in
                guard b.kind == .excluded else { return true }
                return seen.insert(b.text.lowercased()).inserted
            }
            previousExclusions = Set(built.filter { $0.kind == .excluded }.map { $0.text.lowercased() })
            if entries[i].bubbles.contains(where: { $0.kind == .added }) { firstAdded = false }
        }
        var e = Estimate(label: contractor)
        for entry in entries { if let r = entry.result { e.apply(r.outcomes) } }
        for i in e.lines.indices { e.lines[i].checked = autoConfirm || confirmed.contains(e.lines[i].id) }
        estimate = e
    }
}
