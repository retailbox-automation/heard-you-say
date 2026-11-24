import Foundation
import Testing
@testable import HYSCore

private struct SpanCase: Decodable, CustomTestStringConvertible {
    let words: String
    let unit: RateUnit
    let value: Double?
    var testDescription: String { "\"\(words)\" (\(unit.rawValue))" }
}

private struct SentenceCase: Decodable, CustomTestStringConvertible {
    let id: String
    let text: String
    let amounts: [[JSONValue]]
    var testDescription: String { "\(id) \(text)" }
}

/// Minimal JSON scalar for the [value, unit, measure] triples in the fixture.
enum JSONValue: Decodable, Equatable {
    case number(Double), string(String), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null } else if let d = try? c.decode(Double.self) { self = .number(d) } else { self = .string(try c.decode(String.self)) }
    }
}

private struct SpokenFixtures: Decodable {
    let span: [SpanCase]
    let sentence: [SentenceCase]
}

private let fixtures: SpokenFixtures = try! JSONDecoder().decode(SpokenFixtures.self, from: Fixtures.data("spoken-numbers.json"))

@Suite("SpokenNumber — the model copies price words, code computes the number")
struct SpokenNumberTests {
    @Test(arguments: fixtures.span)
    fileprivate func amountFromWords(_ c: SpanCase) {
        #expect(SpokenNumber.amount(fromWords: c.words, unit: c.unit) == c.value)
    }

    @Test(arguments: fixtures.sentence)
    fileprivate func spokenAmounts(_ c: SentenceCase) {
        let got: [[JSONValue]] = SpokenNumber.amounts(in: c.text).map {
            [.number($0.value), $0.unit.map { .string($0.rawValue) } ?? .null, $0.measure.map { .string($0.rawValue) } ?? .null]
        }
        #expect(got == c.amounts)
    }

    @Test func offsetsPointBackIntoTheSentence() throws {
        let text = "Vanity and top, installed, forty-two hundred."
        let a = try #require(SpokenNumber.amounts(in: text).first)
        #expect(String(text[a.range]) == "forty-two hundred")
    }

    @Test func rangeIsMarkedOnBothEnds() {
        let got = SpokenNumber.amounts(in: "Plus or minus, like, five to six thousand for the deck.")
        #expect(got.map(\.isRange) == [true, true])
    }

    @Test func loneArticleIsNotANumber() {
        #expect(SpokenNumber.amounts(in: "Oh, a vanity like that, we'd talk.").isEmpty)
    }

    @Test func holdoutCoverageMatchesTypeScript() throws {
        // Same regression guard as web/core/test/normalize.test.ts: 129/129 priced holdout lines.
        var n = 0, ok = 0
        for r in try Fixtures.jsonl("hys1/holdout.jsonl") {
            let values = SpokenNumber.amounts(in: r["text"] as! String).map(\.value)
            for g in r["gold"] as! [[String: Any]] where g["type"] as? String == "line" {
                guard let p = g["price"] as? Double, p > 0 else { continue }
                n += 1
                if values.contains(p) { ok += 1 }
            }
        }
        #expect(n == 129)
        #expect(ok == 129)
    }
}
