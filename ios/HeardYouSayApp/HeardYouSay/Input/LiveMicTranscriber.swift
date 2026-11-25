import AVFoundation
import Foundation
import Speech

enum MicAvailability: Equatable, Sendable {
    case ready(Locale)
    case unsupported(String)

    static func decide(transcriberAvailable: Bool, locale: Locale?) -> MicAvailability {
        guard transcriberAvailable, let locale else { return .unsupported(LiveMicTranscriber.unsupportedMessage) }
        return .ready(locale)
    }

    /// Asks the system whether on-device English speech recognition (SpeechTranscriber) exists here.
    /// In the simulator it has no locales (measured 24.11), so this is `.unsupported`.
    static func current() async -> MicAvailability {
        let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US"))
        return decide(transcriberAvailable: SpeechTranscriber.isAvailable, locale: locale)
    }
}

/// The iPhone microphone through AVAudioEngine into SpeechAnalyzer + SpeechTranscriber, on the device.
/// Audio buffers go only to the analyzer; volatile results show as the contractor speaks, final ones are parsed.
final class LiveMicTranscriber: @unchecked Sendable {
    static let unsupportedMessage = "Live listening needs an iPhone with Apple Intelligence"

    private let engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var tapped = false

    static func event(text: String, isFinal: Bool, start: Double, end: Double) -> TranscriptEvent? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return isFinal ? .final(text: t, start: start, end: end) : .volatile(t)
    }

    func events() -> AsyncStream<TranscriptEvent> {
        let (stream, cont) = AsyncStream<TranscriptEvent>.makeStream()
        let task = Task {
            do {
                try await self.run(cont)
            } catch is CancellationError {
            } catch {
                cont.yield(.failed(error.localizedDescription))
            }
            self.stopEngine()
            cont.finish()
        }
        cont.onTermination = { _ in task.cancel() }
        return stream
    }

    private func run(_ cont: AsyncStream<TranscriptEvent>.Continuation) async throws {
        guard case let .ready(locale) = await MicAvailability.current() else {
            cont.yield(.failed(Self.unsupportedMessage))
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            cont.yield(.failed("Microphone access is off for Heard You Say in Settings"))
            return
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults],
                                            attributeOptions: [.audioTimeRange])
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await req.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let input = engine.inputNode
        let micFormat = input.outputFormat(forBus: 0)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: micFormat),
              let converter = AVAudioConverter(from: micFormat, to: format) else {
            cont.yield(.failed("This microphone format cannot be read by the speech recognizer"))
            return
        }
        let (inputs, feed) = AsyncStream<AnalyzerInput>.makeStream()
        input.installTap(onBus: 0, bufferSize: 4096, format: micFormat) { buf, _ in
            let cap = AVAudioFrameCount(Double(buf.frameLength) * format.sampleRate / buf.format.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return }
            var given = false
            var err: NSError?
            converter.convert(to: out, error: &err) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return buf
            }
            if out.frameLength > 0 { feed.yield(AnalyzerInput(buffer: out)) }
        }
        tapped = true
        engine.prepare()
        try engine.start()
        try await analyzer.start(inputSequence: inputs)
        cont.yield(.started)

        try await withTaskCancellationHandler {
            for try await r in transcriber.results {
                if let e = Self.event(text: String(r.text.characters), isFinal: r.isFinal,
                                      start: r.range.start.seconds, end: r.range.end.seconds) {
                    cont.yield(e)
                }
            }
        } onCancel: {
            feed.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
        cont.yield(.ended)
    }

    private func stopEngine() {
        guard tapped else { return }
        tapped = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        let a = analyzer
        Task { await a?.cancelAndFinishNow() }
        try? AVAudioSession.sharedInstance().setActive(false)
    }
}
