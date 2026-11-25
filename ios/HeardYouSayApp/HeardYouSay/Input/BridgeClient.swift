import Foundation

/// What a live transcript source reports: the Mac speech bridge in the simulator, the microphone on an iPhone.
enum TranscriptEvent: Equatable, Sendable {
    /// The recording started (the contractor is about to speak).
    case started
    /// The recognizer's current guess for the sentence being spoken; replaced by the next one.
    case volatile(String)
    /// A finished sentence; this is what the parser reads.
    case final(text: String, start: Double, end: Double)
    case ended
    case failed(String)
}

/// One message of the Mac speech bridge (mac/hys-bridge). The kind is read from `type` only: volatile messages
/// carry an `end` key too.
struct BridgeMessage: Decodable {
    var type: String
    var text: String?
    var start: Double?
    var end: Double?

    static func event(from data: Data) -> TranscriptEvent? {
        guard let m = try? JSONDecoder().decode(BridgeMessage.self, from: data) else { return nil }
        switch m.type {
        case "start": return .started
        case "end": return .ended
        case "volatile": return m.text.map { .volatile($0) }
        case "final":
            guard let t = m.text, let s = m.start, let e = m.end else { return nil }
            return .final(text: t, start: s, end: e)
        default: return nil
        }
    }
}

/// Client of the Mac speech bridge: Apple's on-device SpeechTranscriber runs on the Mac next to the simulator and
/// sends its results over a local WebSocket (ws://127.0.0.1:47800 by default).
struct BridgeClient: Sendable {
    let url: URL
    /// How long to keep trying to connect before reporting that no bridge is running.
    let retryFor: Double

    init(url: URL, retryFor: Double = 120) {
        self.url = url
        self.retryFor = retryFor
    }

    static let defaultURL = URL(string: "ws://127.0.0.1:47800")!

    func events() -> AsyncStream<TranscriptEvent> {
        let (stream, cont) = AsyncStream<TranscriptEvent>.makeStream()
        let task = Task { [url, retryFor] in
            await Self.run(url: url, retryFor: retryFor, cont: cont)
            cont.finish()
        }
        cont.onTermination = { _ in task.cancel() }
        return stream
    }

    private static func run(url: URL, retryFor: Double, cont: AsyncStream<TranscriptEvent>.Continuation) async {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let deadline = ContinuousClock.now + .milliseconds(Int(retryFor * 1000))
        while !Task.isCancelled {
            let ws = session.webSocketTask(with: url)
            ws.resume()
            var heard = false
            do {
                while !Task.isCancelled {
                    let data: Data
                    switch try await ws.receive() {
                    case let .string(s): data = Data(s.utf8)
                    case let .data(d): data = d
                    @unknown default: continue
                    }
                    heard = true
                    guard let e = BridgeMessage.event(from: data) else { continue }
                    cont.yield(e)
                    if e == .ended {
                        ws.cancel(with: .normalClosure, reason: nil)
                        return
                    }
                }
                ws.cancel(with: .goingAway, reason: nil)
                return
            } catch {
                ws.cancel(with: .goingAway, reason: nil)
                if heard {
                    // The bridge went away mid-walkthrough: what was heard stays; the walkthrough is over.
                    cont.yield(.ended)
                    return
                }
                if ContinuousClock.now >= deadline {
                    cont.yield(.failed("No speech bridge at \(url.absoluteString)"))
                    return
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }
}
