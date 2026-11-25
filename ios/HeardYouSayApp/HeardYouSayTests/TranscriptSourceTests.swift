import Foundation
import Network
import Testing
@testable import HeardYouSay

@Suite("Mac speech bridge — messages are read by their type only")
struct BridgeMessageTests {
    @Test func volatileTextIsVolatileEvenThoughItAlsoCarriesAnEndKey() {
        let m = #"{"type":"volatile","text":"Replacing the do","start":2.16,"end":3.1,"seq":5,"wall":4.26}"#
        #expect(BridgeMessage.event(from: Data(m.utf8)) == .volatile("Replacing the do"))
    }

    @Test func finalStartAndEndMessages() {
        let fin = #"{"type":"final","text":"Call 600 bucks.","start":14.04,"end":15.78,"seq":39,"wall":18.08}"#
        #expect(BridgeMessage.event(from: Data(fin.utf8)) == .final(text: "Call 600 bucks.", start: 14.04, end: 15.78))
        #expect(BridgeMessage.event(from: Data(#"{"type":"start","duration":15.8,"wall":2.34}"#.utf8)) == .started)
        #expect(BridgeMessage.event(from: Data(#"{"type":"end","wall":18.1}"#.utf8)) == .ended)
    }

    @Test func unknownOrBrokenMessagesAreSkipped() {
        #expect(BridgeMessage.event(from: Data(#"{"type":"ping"}"#.utf8)) == nil)
        #expect(BridgeMessage.event(from: Data("not json".utf8)) == nil)
        #expect(BridgeMessage.event(from: Data(#"{"type":"final"}"#.utf8)) == nil)
    }
}

/// A WebSocket server on 127.0.0.1 that sends the given text frames to the first client, then a close frame.
private final class FakeBridge: @unchecked Sendable {
    let listener: NWListener
    private let q = DispatchQueue(label: "fake-bridge")

    init(messages: [String], close: Bool = true) throws {
        let p = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        p.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [q] c in
            c.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                for m in messages {
                    let ctx = NWConnection.ContentContext(identifier: "m", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
                    c.send(content: Data(m.utf8), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
                }
                if close {
                    let meta = NWProtocolWebSocket.Metadata(opcode: .close)
                    meta.closeCode = .protocolCode(.normalClosure)
                    c.send(content: nil, contentContext: NWConnection.ContentContext(identifier: "c", metadata: [meta]), isComplete: true,
                           completion: .contentProcessed { _ in })
                }
            }
            c.start(queue: q)
        }
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<UInt16, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { [listener] s in
                switch s {
                case .ready: if once.claim() { k.resume(returning: listener.port!.rawValue) }
                case let .failed(e): if once.claim() { k.resume(throwing: e) }
                default: break
                }
            }
            listener.start(queue: q)
        }
    }

    func stop() { listener.cancel() }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

@Suite("Mac speech bridge — WebSocket client against a local fake server")
struct BridgeClientTests {
    @Test func eventsArriveInOrderAndTheStreamEndsAfterEnd() async throws {
        let server = try FakeBridge(messages: [
            #"{"type":"start","duration":3,"wall":0.1}"#,
            #"{"type":"volatile","text":"Toilet's","start":0.2,"end":0.6,"seq":1,"wall":0.7}"#,
            #"{"type":"volatile","text":"Toilet's six","start":0.2,"end":0.9,"seq":2,"wall":1.0}"#,
            #"{"type":"final","text":"Toilet's six-fifty, new, installed.","start":0.2,"end":2.4,"seq":3,"wall":2.5}"#,
            #"{"type":"end","wall":3.1}"#,
        ])
        let port = try await server.start()
        defer { server.stop() }
        var got: [TranscriptEvent] = []
        for await e in BridgeClient(url: URL(string: "ws://127.0.0.1:\(port)")!, retryFor: 5).events() { got.append(e) }
        #expect(got == [.started, .volatile("Toilet's"), .volatile("Toilet's six"),
                        .final(text: "Toilet's six-fifty, new, installed.", start: 0.2, end: 2.4), .ended])
    }

    @Test func aClosedConnectionWithoutEndStillEndsTheStream() async throws {
        let server = try FakeBridge(messages: [#"{"type":"final","text":"Vanity forty-two hundred.","start":0,"end":1,"seq":1,"wall":1}"#])
        let port = try await server.start()
        defer { server.stop() }
        var got: [TranscriptEvent] = []
        for await e in BridgeClient(url: URL(string: "ws://127.0.0.1:\(port)")!, retryFor: 5).events() { got.append(e) }
        #expect(got == [.final(text: "Vanity forty-two hundred.", start: 0, end: 1), .ended])
    }

    @Test func noBridgeReportsAFailureAfterTheRetryWindow() async throws {
        // A port nobody listens on (bound and released right away).
        let probe = try FakeBridge(messages: [])
        let port = try await probe.start()
        probe.stop()
        var got: [TranscriptEvent] = []
        for await e in BridgeClient(url: URL(string: "ws://127.0.0.1:\(port)")!, retryFor: 1).events() { got.append(e) }
        #expect(got.count == 1)
        if case let .failed(msg) = got.first { #expect(msg.contains("speech bridge")) } else { Issue.record("expected .failed, got \(got)") }
    }
}

@Suite("Live microphone — what can be checked without an iPhone")
struct LiveMicTests {
    @Test func withoutAnEnglishSpeechModelTheAppSaysWhatIsNeeded() {
        #expect(MicAvailability.decide(transcriberAvailable: true, locale: nil) == .unsupported(LiveMicTranscriber.unsupportedMessage))
        #expect(MicAvailability.decide(transcriberAvailable: false, locale: Locale(identifier: "en_US")) == .unsupported(LiveMicTranscriber.unsupportedMessage))
        #expect(MicAvailability.decide(transcriberAvailable: true, locale: Locale(identifier: "en_US")) == .ready(Locale(identifier: "en_US")))
        #expect(LiveMicTranscriber.unsupportedMessage == "Live listening needs an iPhone with Apple Intelligence")
    }

    @Test func transcriberResultsBecomeTranscriptEvents() {
        #expect(LiveMicTranscriber.event(text: "  so the vanity ", isFinal: false, start: 0, end: 1) == .volatile("so the vanity"))
        #expect(LiveMicTranscriber.event(text: "So the vanity, forty-two hundred.", isFinal: true, start: 0.5, end: 3)
            == .final(text: "So the vanity, forty-two hundred.", start: 0.5, end: 3))
        #expect(LiveMicTranscriber.event(text: "   ", isFinal: true, start: 0, end: 1) == nil)
    }

    @Test func inTheSimulatorTheMicReportsUnsupportedInsteadOfPretending() async {
        // Measured 24.11: SpeechTranscriber has no locales in the iOS 27.2 simulator on this Mac.
        #if targetEnvironment(simulator)
        let a = await MicAvailability.current()
        if case .ready = a { Issue.record("the simulator unexpectedly offers live speech; recheck the unsupported state by hand") }
        #endif
    }
}
