import SwiftUI
import HYSCore

/// "Compare two contractors" (screen A of 25.11): two total cards, the line-by-line table, the questions for
/// tomorrow and the cloud note. Every amount and count comes from `CompareSummary` (the code's comparison).
struct CompareView: View {
    @Bindable var walkthrough: WalkthroughModel
    @State private var compare = CompareModel()
    @State private var showDraft = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            titleRow
            header
            content
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { dock }
        .background(Theme.background.ignoresSafeArea())
        .task { await run() }
        .sheet(isPresented: $showDraft) {
            if let d = compare.draft { DraftView(draft: d) }
        }
    }

    private func run() async {
        await compare.run(bids: walkthrough.compareBids, pairing: walkthrough.pairing, cloudReachable: walkthrough.cloudReachable)
    }

    private var titleRow: some View {
        ZStack {
            Text("Heard You Say")
                .font(.system(size: 25.8, weight: .bold))
                .tracking(-0.39)
                .foregroundStyle(Theme.ink)
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.inkMuted.opacity(0.8))
                        .frame(width: 44, height: 32)
                }
                .accessibilityLabel("Back to the walkthrough")
                Spacer()
            }
            .padding(.leading, 4)
        }
        .frame(height: 32)
        .padding(.top, 3)
    }

    private var header: some View {
        VStack(spacing: 6) {
            Text("Compare bids · \(walkthrough.room)")
                .font(.system(size: 23.1, weight: .bold))
                .tracking(-0.12)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text("You · homeowner")
                .font(.system(size: 16))
                .foregroundStyle(.white)
                .padding(.horizontal, 15)
                .frame(height: 28)
                .background(Capsule().fill(LinearGradient(colors: [Theme.pillYouA, Theme.pillYouB], startPoint: .leading, endPoint: .trailing)))
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 24.3, style: .continuous)
                .fill(LinearGradient(stops: [.init(color: Theme.cardA, location: 0), .init(color: Theme.hex(0xe6d8fb), location: 0.45),
                                             .init(color: Theme.cardB, location: 1)], startPoint: .leading, endPoint: .trailing))
        )
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    @ViewBuilder private var content: some View {
        switch compare.state {
        case .idle, .loading:
            VStack(spacing: 12) {
                ProgressView()
                Text("Matching the lines in the cloud…").font(.system(size: 15)).foregroundStyle(Theme.inkMuted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(message):
            VStack(spacing: 12) {
                Text(message).font(.system(size: 15)).foregroundStyle(Theme.inkMuted).multilineTextAlignment(.center)
                Button("Try again") { Task { await run() } }.tint(Theme.buttonB)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .ready(s):
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 14) {
                        HStack(spacing: 10) {
                            TotalCard(side: s.a, accent: Theme.buttonA)
                            TotalCard(side: s.b, accent: Theme.hex(0x4a4560))
                        }
                        CompareTable(rows: s.rows)
                        if let title = s.askTitle { AskCard(title: title, questions: s.questions).id("ask") }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                }
                .scrollIndicators(.hidden)
                .task {
                    // Development launch option for screenshots: show the questions card after a moment.
                    guard LaunchOptions().compareTour else { return }
                    try? await Task.sleep(for: .seconds(8))
                    withAnimation { proxy.scrollTo("ask", anchor: .bottom) }
                    try? await Task.sleep(for: .seconds(7))
                    showDraft = true
                }
            }
        }
    }

    private var dock: some View {
        HStack(spacing: 10) {
            Image(systemName: "cloud")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(Theme.inkMuted)
            Text(CompareSummary.cloudCaption)
                .font(.system(size: 13))
                .foregroundStyle(Theme.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { showDraft = true } label: {
                Text("Draft confirmation email")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .background(Capsule().fill(LinearGradient(colors: [Theme.buttonA, Theme.buttonB], startPoint: .top, endPoint: .bottom)))
            }
            .disabled(compare.draft == nil)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: [Theme.dockA, Theme.dockB], startPoint: .top, endPoint: .bottom))
                .overlay(UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous).stroke(Theme.dockLine, lineWidth: 1))
                .ignoresSafeArea(edges: .bottom)
        )
    }
}

/// One contractor's total: label, the sum of priced lines, and how many lines are priced or still open.
private struct TotalCard: View {
    let side: CompareSummary.Side
    let accent: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(side.label).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
            Text(side.total)
                .font(.system(size: 36, weight: .bold))
                .tracking(-0.5)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(side.detail).font(.system(size: 14.5)).foregroundStyle(Theme.inkMuted).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.top, 14)
        .padding(.bottom, 12)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .background(Theme.hex(0xfbf9ff), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18, style: .continuous)
                .fill(accent)
                .frame(height: 6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Theme.ink.opacity(0.06), radius: 6, y: 2)
    }
}

/// The line-by-line table: item · A · B.
private struct CompareTable: View {
    let rows: [CompareSummary.Row]
    private let colA: CGFloat = 106
    private let colB: CGFloat = 106

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer()
                Text("A").frame(width: colA)
                Text("B").frame(width: colB)
            }
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(Theme.ink)
            .frame(height: 36)
            .background(Theme.hex(0xece3fc), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                if i > 0 { Rectangle().fill(Theme.hex(0xe3d8f6)).frame(height: 1) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 0) {
                        Text(r.item)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        CellView(cell: r.a, marked: r.isBiggestDifference).frame(width: colA, alignment: .trailing)
                        CellView(cell: r.b, marked: r.isBiggestDifference).frame(width: colB, alignment: .trailing)
                    }
                    if let note = r.note {
                        // Under the item, free of the amount columns so it never wraps.
                        Text(note)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.inkAmber)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Theme.amberB))
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
            }
        }
        .padding(10)
        .background(Theme.hex(0xfbf9ff), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Theme.ink.opacity(0.05), radius: 6, y: 2)
    }
}

private struct CellView: View {
    let cell: CompareSummary.Cell
    let marked: Bool

    var body: some View {
        switch cell {
        case let .amount(a):
            Text(a)
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, marked ? 4 : 0)
                .background(marked ? Theme.highlight : .clear, in: RoundedRectangle(cornerRadius: 4))
        case .notPriced: pill("not priced yet", fill: Theme.amberB, ink: Theme.inkAmber)
        case .notMentioned: pill("not mentioned", fill: Theme.amberB, ink: Theme.inkAmber)
        // Settled, not a gap: a quiet lavender pill instead of the amber of open questions.
        case .excluded: pill("excluded", fill: Theme.hex(0xe6dcf8), ink: Theme.inkMuted)
        }
    }

    private func pill(_ s: String, fill: Color, ink: Color) -> some View {
        Text(s)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(ink)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(fill))
    }
}

/// "Ask Contractor B tomorrow" with the code-written questions.
private struct AskCard: View {
    let title: String
    let questions: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.leading, 6)
            ForEach(questions, id: \.self) { q in
                Text(q)
                    .font(.system(size: 16.5, weight: .medium))
                    .foregroundStyle(Theme.inkAmber)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .padding(12)
        .background(LinearGradient(colors: [Theme.amberA, Theme.amberB], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// The code-built confirmation email, ready to copy or share.
private struct DraftView: View {
    let draft: ConfirmationDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(draft.subject).font(.headline)
                    Text(draft.body).font(.body).textSelection(.enabled)
                }
                .padding()
            }
            .navigationTitle("Confirmation email")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { ShareLink(item: "\(draft.subject)\n\n\(draft.body)") }
            }
        }
    }
}
