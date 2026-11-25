import Foundation
import FoundationModels
import HYSCore
import HYSTools

/// A stand-in for a language model: for each sentence text it makes the scripted tool calls on the real tools
/// (tools mode) or returns the scripted spans (guided generation), and records every prompt it was given,
/// so a test can count what text reached which model.
actor ScriptedSentenceModel: SentenceModel {
    let source: InferenceSource
    let script: [String: [ModelSpan]]
    private(set) var prompts: [String] = []

    init(_ source: InferenceSource, _ script: [String: [ModelSpan]]) {
        self.source = source
        self.script = script
    }

    func respond(to prompt: String, instructions: String, tools: [any Tool]) async throws -> InferenceSource {
        prompts.append(prompt)
        for s in script[prompt] ?? [] {
            switch s.kind {
            case .line:
                let t = tools.compactMap { $0 as? AddLineItem }.first!
                _ = try await t.call(arguments: .init(GeneratedContent(json: json(["item": s.item, "price_words": s.priceWords, "unit": s.unit.rawValue,
                                                                                    "qty_words": s.qtyWords, "material": "not_said"]))))
            case .unclear:
                let t = tools.compactMap { $0 as? FlagUnclear }.first!
                _ = try await t.call(arguments: .init(GeneratedContent(json: json(["item": s.item, "question": s.question ?? ""]))))
            case .excluded:
                let t = tools.compactMap { $0 as? TickChecklist }.first!
                _ = try await t.call(arguments: .init(GeneratedContent(json: json(["item": s.item, "status": "owner"]))))
            }
        }
        return source
    }

    func spans(for prompt: String, instructions: String) async throws -> ([ModelSpan], InferenceSource) {
        prompts.append(prompt)
        return (script[prompt] ?? [], source)
    }

    private func json(_ d: [String: String]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]), as: UTF8.self)
    }
}

func line(_ item: String, _ price: String, unit: RateUnit = .lump, qty: String = "") -> ModelSpan {
    ModelSpan(kind: .line, item: item, scope: nil, priceWords: price, unit: unit, qtyWords: qty, question: nil)
}

func unclear(_ item: String, _ question: String) -> ModelSpan {
    ModelSpan(kind: .unclear, item: item, scope: nil, priceWords: "", unit: .lump, qtyWords: "", question: question)
}

/// A short bathroom walkthrough (synthetic) and what a well-behaved model does with each sentence.
enum Bath {
    static let vanity = "So the vanity and top, installed, forty-two hundred."
    static let toilet = "Toilet's six-fifty, new, installed."
    static let tile = "And the tile we'll figure out once you pick one."
    static let smallTalk = "Nice light in here."
    static let baseboard = "Baseboard is three-fifty a foot, about sixty feet."

    static let sentences = [vanity, toilet, tile, smallTalk, baseboard]
    static let script: [String: [ModelSpan]] = [
        vanity: [line("vanity and top", "forty-two hundred")],
        toilet: [line("toilet", "six-fifty")],
        tile: [unclear("tile", "Is material included?")],
        baseboard: [line("baseboard", "three-fifty", unit: .ft, qty: "sixty feet")],
    ]
}
