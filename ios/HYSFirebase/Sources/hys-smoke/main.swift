// Command-line check of the sentence path on a Mac (macOS 26+ has the same Foundation Models as iOS 26).
// usage: hys-smoke <fm|device|hybrid|cloud|route> <tools|generable> <GoogleService-Info.plist> <in.jsonl {id,text}> <out.jsonl> [limit]
//   The Apple SDK needs the registered Apple app's plist (a web app id is refused as GOOGLE_APP_ID).
//   fm      Apple Foundation Models directly (no Firebase)
//   device  Firebase AI Logic with the on-device Apple model only (no cloud side at all)
//   hybrid  Firebase AI Logic HybridModel: on-device Apple model first, Gemini only if it is unavailable
//   cloud   Firebase AI Logic, Gemini only (spends the project's daily quota)
//   route   the app's router with "Check prices in the cloud" ON: AI Logic on-device model first, then every
//           sentence with a number (and every questionable one) read by Gemini through AI Logic — one cloud
//           request per such sentence (spends the project's daily quota)
// Apple model runs on Studio go through tools/studio_gate.sh (batch ≤ 9 min).
import FirebaseCore
import Foundation
import HYSCore
import HYSFirebase
import HYSTools

let a = CommandLine.arguments
guard a.count >= 6, let mode = ParseMode(rawValue: a[2] == "tools" ? "tools_span" : "generable_span") else {
    FileHandle.standardError.write("usage: hys-smoke <fm|device|hybrid|cloud|route> <tools|generable> <GoogleService-Info.plist> <in.jsonl> <out.jsonl> [limit]\n".data(using: .utf8)!)
    exit(2)
}
let backend = a[1]
var config = HYSConfig.default
config.parseMode = mode

let parser: SentenceParser
switch backend {
case "fm":
    parser = SentenceParser(config: config, device: SystemModelBackend(), cloud: nil, checkPricesInCloud: { false }, cloudAllowed: { false })
case "device", "hybrid", "cloud", "route":
    guard let options = FirebaseOptions(contentsOfFile: a[3]) else {
        FileHandle.standardError.write("cannot read GoogleService-Info.plist at \(a[3])\n".data(using: .utf8)!)
        exit(2)
    }
    configureFirebase(options: options, appCheckDebug: false)
    if backend == "route" {
        parser = makeSentenceParser(config: config, checkPricesInCloud: { true }, cloudAllowed: { true })
    } else {
        let model = FirebaseSentenceModel(ai: .firebaseAI(backend: .googleAI()), kind: backend == "hybrid" ? .hybrid : backend == "device" ? .onDeviceOnly : .cloudOnly, cloudModel: config.cloudModel)
        parser = SentenceParser(config: config, device: model, cloud: nil, checkPricesInCloud: { false }, cloudAllowed: { false })
    }
default:
    FileHandle.standardError.write("backend must be fm|device|hybrid|cloud|route\n".data(using: .utf8)!)
    exit(2)
}

struct InRow: Decodable { let id: String; let text: String }
struct OutRecord: Encodable { let type: String; let item: String; let price: Double?; let unit: String?; let qty: Double?; let includes_material: Bool?; let confidence: Double?; let question: String?; let reason: String? }
struct OutRow: Encodable { let id: String; let backend: String; let mode: String; let source: String; let ms: Double; let error: String?; let cloud_error: String?; let text_sent: Bool; let cloud_checked: Bool; let escalated: Bool; let needs_check: Bool; let reasons: [String]; let records: [OutRecord] }

let limit = a.count > 6 ? Int(a[6]) ?? Int.max : Int.max
let rows = try String(contentsOfFile: a[4], encoding: .utf8).split(separator: "\n").prefix(limit).map { try JSONDecoder().decode(InRow.self, from: Data($0.utf8)) }
FileManager.default.createFile(atPath: a[5], contents: nil)
let out = try FileHandle(forWritingTo: URL(fileURLWithPath: a[5]))
FileHandle.standardError.write("backend=\(backend) mode=\(mode.rawValue) apple_model=\(SystemModelBackend.availability) rows=\(rows.count)\n".data(using: .utf8)!)

var errors = 0
var sent = 0
var sources: [String: Int] = [:]
var times: [Double] = []
for r in rows {
    let res = await parser.parse(Sentence(id: r.id, text: r.text))
    if res.deviceError != nil || res.cloudError != nil { errors += 1 }
    if res.textSent { sent += 1 }
    sources[res.source.label, default: 0] += 1
    times.append(res.milliseconds)
    let recs: [OutRecord] = res.outcomes.map { o in
        switch o {
        case let .line(l): OutRecord(type: "line", item: l.item, price: l.price, unit: l.unit.rawValue, qty: l.qty, includes_material: l.includesMaterial, confidence: l.confidence, question: nil, reason: nil)
        case let .ask(q): OutRecord(type: "ask", item: q.item, price: q.suggestedPrice, unit: nil, qty: nil, includes_material: nil, confidence: nil, question: q.question, reason: q.reason.rawValue)
        case let .excluded(item, _): OutRecord(type: "excluded", item: item, price: nil, unit: nil, qty: nil, includes_material: nil, confidence: nil, question: nil, reason: nil)
        }
    }
    out.write(try JSONEncoder().encode(OutRow(id: r.id, backend: backend, mode: mode.rawValue, source: res.source.label, ms: res.milliseconds, error: res.deviceError,
                                              cloud_error: res.cloudError, text_sent: res.textSent, cloud_checked: res.cloudChecked, escalated: res.escalated,
                                              needs_check: res.needsCheck, reasons: res.checkReasons.map(\.rawValue), records: recs)))
    out.write("\n".data(using: .utf8)!)
}
try out.close()
let sorted = times.sorted()
func pct(_ p: Double) -> Int { sorted.isEmpty ? 0 : Int(sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]) }
FileHandle.standardError.write("done rows=\(rows.count) errors=\(errors) text_sent=\(sent) sources=\(sources) p50_ms=\(pct(0.5)) p95_ms=\(pct(0.95))\n".data(using: .utf8)!)
