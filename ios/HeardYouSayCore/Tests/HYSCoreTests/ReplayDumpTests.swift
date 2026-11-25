import Foundation
import Testing
@testable import HYSCore

/// Development check, off unless HYS_REPLAY_OUT is set: feeds gold item names (with the gold price words found in the
/// sentence) through LineBuilder for every HYS1 text set and, when HYS_R1 points at it, the R1 speech segments; writes
/// one JSON line per sentence with the outcomes, so a core change can be compared before/after without any model.
@Suite("Replay of gold spans through the code (development dump)")
struct ReplayDumpTests {
    static func spans(text: String, gold: [[String: Any]]) -> [ModelSpan] {
        let amounts = SpokenNumber.amounts(in: text)
        return gold.compactMap { g in
            let item = g["item"] as? String ?? ""
            switch g["type"] as? String {
            case "line":
                let unit = RateUnit(rawValue: g["unit"] as? String ?? "lump") ?? .lump
                let price = g["price"] as? Double
                let words = price.flatMap { p in amounts.first { $0.value == p } }.map { String(text[$0.range]) } ?? ""
                return ModelSpan(kind: .line, item: item, scope: nil, priceWords: words, unit: unit, qtyWords: "", question: nil)
            case "unclear":
                return ModelSpan(kind: .unclear, item: item, scope: nil, priceWords: "", unit: .lump, qtyWords: "", question: nil)
            case "excluded":
                return ModelSpan(kind: .excluded, item: item, scope: nil, priceWords: "", unit: .lump, qtyWords: "", question: nil)
            default:
                return nil
            }
        }
    }

    static func describe(_ o: [Outcome]) -> [String] {
        o.map {
            switch $0 {
            case let .line(l): "line \(l.item) \(l.price) \(l.unit.rawValue) \(l.qty.map { String($0) } ?? "-")"
            case let .ask(a): "ask \(a.reason.rawValue) \(a.item)"
            case let .excluded(item, _): "excluded \(item)"
            }
        }
    }

    @Test func dump() throws {
        guard let out = ProcessInfo.processInfo.environment["HYS_REPLAY_OUT"] else { return }
        var rows: [String] = []
        let b = LineBuilder(rules: .default)
        func add(_ set: String, _ id: String, _ text: String, _ gold: [[String: Any]]) {
            let o = b.outcomes(sentence: Sentence(id: id, text: text), spans: Self.spans(text: text, gold: gold))
            let rec: [String: Any] = ["set": set, "id": id, "outcomes": Self.describe(o)]
            rows.append(String(decoding: try! JSONSerialization.data(withJSONObject: rec, options: [.sortedKeys]), as: UTF8.self))
        }
        var goldById: [String: [[String: Any]]] = [:]
        for set in ["hys1/holdout.jsonl", "hys1/phrases.jsonl"] {
            for r in try Fixtures.jsonl(set) {
                let gold = r["gold"] as? [[String: Any]] ?? []
                goldById[r["id"] as! String] = gold
                add(set, r["id"] as! String, r["text"] as! String, gold)
            }
        }
        for set in ["hys1/asr_clean.jsonl", "hys1/asr_clean_holdout.jsonl", "hys1/asr_snr10_holdout.jsonl"] {
            for r in try Fixtures.jsonl(set) {
                let id = r["id"] as! String
                add(set, id, r["text"] as? String ?? "", goldById[id] ?? [])
            }
        }
        if let r1 = ProcessInfo.processInfo.environment["HYS_R1"] {
            let text = try String(contentsOfFile: r1, encoding: .utf8)
            for line in text.split(separator: "\n") {
                let r = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
                add("r1", r["id"] as! String, r["ref_text"] as? String ?? "", r["gold"] as? [[String: Any]] ?? [])
            }
        }
        try (rows.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
}
