import Foundation
import Observation
import HYSCore

/// Counts each evening pairing call in the ledger.
struct CountingPairing: PairingModel {
    let inner: any PairingModel
    let ledger: CallLedger
    var name: String { inner.name }

    func pairJSON(prompt: String, system: String) async throws -> Data {
        ledger.record(.pairing)
        return try await inner.pairJSON(prompt: prompt, system: system)
    }
}

/// The evening comparison: one cloud call pairs the line names of two bids; the table, totals, the biggest
/// difference and the questions are computed by code from the two contractors' confirmed lines.
@MainActor
@Observable
final class CompareModel {
    enum State: Equatable {
        case idle
        case loading
        case ready(CompareSummary)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var problems: [String] = []
    @ObservationIgnored private var bids: (a: CloudBid, b: CloudBid)?

    static let needsLines = "Confirm the lines with both contractors first (Show … to confirm)."
    static let needsFirebase = "Comparing needs the cloud, and Firebase is not set up in this build."
    static let needsNetwork = "Comparing needs the cloud: check the connection."

    func run(bids: (a: CloudBid, b: CloudBid)?, pairing: (any PairingModel)?, cloudReachable: Bool) async {
        guard let bids, !bids.a.lines.isEmpty, !bids.b.lines.isEmpty else { state = .failed(Self.needsLines); return }
        guard let pairing else { state = .failed(Self.needsFirebase); return }
        guard cloudReachable else { state = .failed(Self.needsNetwork); return }
        self.bids = bids
        state = .loading
        do {
            let r = try await BidComparison.compare(bids.a, bids.b, model: pairing)
            problems = r.problems
            let summary = CompareSummary.make(r.comparison)
            state = .ready(summary)
            AppLog.line("HYS-COMPARE", ["rows": "\(r.comparison.rows.count)", "problems": r.problems.joined(separator: "; ")])
            AppLog.line("HYS-COMPARE-SCREEN", ScreenLog(summary))
        } catch {
            state = .failed(error.localizedDescription)
            AppLog.line("HYS-COMPARE", ["error": error.localizedDescription])
        }
    }

    /// A plain email to the contractor the questions are for, built by code from that contractor's confirmed lines.
    var draft: ConfirmationDraft? {
        guard case let .ready(s) = state, let bids else { return nil }
        return ConfirmationDraft.make(bid: s.askSide == .a ? bids.a : bids.b, questions: s.questions)
    }
}

/// What the comparison screen shows, as one console line (item names and amounts from the lines; no speech).
private struct ScreenLog: Encodable {
    let a: String
    let b: String
    let rows: [String]
    let ask: String?
    let questions: [String]

    init(_ s: CompareSummary) {
        func cell(_ c: CompareSummary.Cell) -> String {
            switch c {
            case let .amount(v): v
            case .notPriced: "not priced yet"
            case .notMentioned: "not mentioned"
            case .excluded: "excluded"
            }
        }
        a = "\(s.a.label) \(s.a.total) (\(s.a.detail))"
        b = "\(s.b.label) \(s.b.total) (\(s.b.detail))"
        rows = s.rows.map { "\($0.item) | \(cell($0.a)) | \(cell($0.b))\($0.note.map { " | " + $0 } ?? "")" }
        ask = s.askTitle
        questions = s.questions
    }
}
