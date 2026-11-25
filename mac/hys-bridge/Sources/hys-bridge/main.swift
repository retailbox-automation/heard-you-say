// hys-bridge: live on-device speech recognition on the Mac for the Heard You Say demo.
// Plays an audio file through AVAudioEngine (output muted unless --audible), taps the audio
// as it plays, feeds it in real time to SpeechAnalyzer + SpeechTranscriber (on-device, en_US),
// and broadcasts volatile and final results as JSON over WebSocket (ws://127.0.0.1:<port>).
//
//   hys-bridge <audio-file> [--port 47800] [--wait-client] [--audible] [--lead 2]
import AVFoundation
import Foundation
import Network
import Speech

final class Hub: @unchecked Sendable {
    private var conns: [NWConnection] = []
    private let q = DispatchQueue(label: "hub")
    let listener: NWListener
    var onFirstClient: (() -> Void)?

    init(port: UInt16) throws {
        let p = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        p.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: self.q)
            self.receive(c)
            self.q.async {
                self.conns.append(c)
                log("client connected (\(self.conns.count))")
                if self.conns.count == 1 { self.onFirstClient?(); self.onFirstClient = nil }
            }
        }
        listener.start(queue: q)
    }

    var count: Int { q.sync { conns.count } }

    func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] _, _, _, err in
            if err != nil { self?.q.async { self?.conns.removeAll { $0 === c } }; return }
            self?.receive(c)
        }
    }

    func send(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        q.async {
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let ctx = NWConnection.ContentContext(identifier: "msg", metadata: [meta])
            for c in self.conns { c.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in }) }
        }
    }

    /// Ends every connection with a WebSocket close frame (normal closure), after anything already queued.
    func close() {
        q.async {
            let meta = NWProtocolWebSocket.Metadata(opcode: .close)
            meta.closeCode = .protocolCode(.normalClosure)
            let ctx = NWConnection.ContentContext(identifier: "close", metadata: [meta])
            for c in self.conns { c.send(content: nil, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in }) }
        }
    }
}

let t0 = Date()
func log(_ s: String) {
    FileHandle.standardError.write(String(format: "[%7.2f] %@\n", Date().timeIntervalSince(t0), s).data(using: .utf8)!)
}

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ n: String) -> Bool { if let i = args.firstIndex(of: n) { args.remove(at: i); return true }; return false }
func opt(_ n: String) -> String? {
    if let i = args.firstIndex(of: n), i + 1 < args.count { let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v }
    return nil
}
let port = UInt16(opt("--port") ?? "47800")!
let lead = Double(opt("--lead") ?? "2")!
let waitClient = flag("--wait-client")
let audible = flag("--audible")
guard let path = args.first else { log("usage: hys-bridge <audio> [--port N] [--wait-client] [--audible]"); exit(2) }

let hub = try Hub(port: port)
log("listening ws://127.0.0.1:\(port)")

let transcriber = SpeechTranscriber(locale: Locale(identifier: "en_US"), transcriptionOptions: [],
                                    reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
if let req = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
    log("installing speech assets"); try await req.downloadAndInstall()
}
let analyzer = SpeechAnalyzer(modules: [transcriber])
guard let anFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { log("no analyzer format"); exit(3) }
let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
try await analyzer.start(inputSequence: stream)

var seq = 0
let resultsTask = Task {
    for try await r in transcriber.results {
        let text = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { continue }
        let start = r.range.start.seconds, end = r.range.end.seconds
        seq += 1
        let type = r.isFinal ? "final" : "volatile"
        hub.send(["type": type, "text": text, "start": start, "end": end, "seq": seq,
                  "wall": Date().timeIntervalSince(t0)])
        if r.isFinal { log(String(format: "FINAL %.2f–%.2f  %@", start, end, text)) }
    }
}

// Audio engine: player -> mixer (muted) -> output. Tap the player output while it plays.
let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
let engine = AVAudioEngine()
let player = AVAudioPlayerNode()
engine.attach(player)
engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)
engine.mainMixerNode.outputVolume = audible ? 1 : 0
let converter = AVAudioConverter(from: file.processingFormat, to: anFormat)!
player.installTap(onBus: 0, bufferSize: 4096, format: file.processingFormat) { buf, _ in
    let cap = AVAudioFrameCount(Double(buf.frameLength) * anFormat.sampleRate / buf.format.sampleRate) + 64
    guard let out = AVAudioPCMBuffer(pcmFormat: anFormat, frameCapacity: cap) else { return }
    var given = false
    var err: NSError?
    converter.convert(to: out, error: &err) { _, st in
        if given { st.pointee = .noDataNow; return nil }
        given = true; st.pointee = .haveData; return buf
    }
    if out.frameLength > 0 { cont.yield(AnalyzerInput(buffer: out)) }
}
try engine.start()

if waitClient {
    log("waiting for a client")
    while hub.count == 0 { try await Task.sleep(for: .milliseconds(100)) }
}
try await Task.sleep(for: .seconds(lead))
let dur = Double(file.length) / file.processingFormat.sampleRate
log(String(format: "playing %.1f s (%@)", dur, audible ? "audible" : "muted"))
hub.send(["type": "start", "duration": dur, "wall": Date().timeIntervalSince(t0)])
await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
    player.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { _ in k.resume() }
    player.play()
}
try await Task.sleep(for: .milliseconds(300))
player.removeTap(onBus: 0)
engine.stop()
cont.finish()
try await analyzer.finalizeAndFinishThroughEndOfInput()
_ = try? await resultsTask.value
hub.send(["type": "end", "wall": Date().timeIntervalSince(t0)])
hub.close()
log("done")
try await Task.sleep(for: .seconds(1))
