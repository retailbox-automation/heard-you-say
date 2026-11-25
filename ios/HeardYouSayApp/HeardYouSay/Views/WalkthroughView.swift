import SwiftUI
import HYSCore

/// Screen B: the contractor's sentences on the left, the estimate lines and Ask-now questions on the right.
struct WalkthroughView: View {
    @Bindable var model: WalkthroughModel
    @State private var sheet: Sheet?
    @State private var showCompare = false

    enum Sheet: String, Identifiable {
        case confirm, settings
        var id: String { rawValue }
    }

    init(model: WalkthroughModel, initialSheet: String? = nil) {
        self.model = model
        _sheet = State(initialValue: initialSheet.flatMap(Sheet.init(rawValue:)))
    }

    var body: some View {
        VStack(spacing: 0) {
            title
            header
            feed
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { dock }
        .background(Theme.background.ignoresSafeArea())
        .sheet(item: $sheet) { s in
            switch s {
            case .confirm: ConfirmView(model: model)
            case .settings: SettingsView(model: model, onCompare: openCompare)
            }
        }
        .fullScreenCover(isPresented: $showCompare) { CompareView(walkthrough: model) }
        .onChange(of: model.compareRequested) { _, now in
            if now { openCompare() }
        }
        .onChange(of: model.requestedSheet) { _, name in
            sheet = name.flatMap(Sheet.init(rawValue:))
        }
    }

    /// Opens the evening comparison after any open sheet has gone away.
    private func openCompare() {
        model.compareRequested = false
        let wait = sheet != nil
        sheet = nil
        Task {
            if wait { try? await Task.sleep(for: .milliseconds(450)) }
            showCompare = true
        }
    }

    private var title: some View {
        ZStack {
            Text("Heard You Say")
                .font(.system(size: 25.8, weight: .bold))
                .tracking(-0.39)
                .foregroundStyle(Theme.ink)
            HStack {
                Spacer()
                Button { sheet = .settings } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(Theme.inkMuted.opacity(0.8))
                        .frame(width: 44, height: 32)
                }
                .accessibilityLabel("Settings")
            }
            .padding(.trailing, 8)
        }
        .frame(height: 32)
        .padding(.top, 3)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6.9) {
            Text("Your walkthrough · \(model.room)")
                .font(.system(size: 23.1, weight: .bold))
                .tracking(-0.12)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.leading, 24.4 - 15.1)
            HStack {
                Text("You · homeowner")
                    .font(.system(size: 17))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 15)
                    .frame(height: 29.3)
                    .background(Capsule().fill(LinearGradient(colors: [Theme.pillYouA, Theme.pillYouB], startPoint: .leading, endPoint: .trailing)))
                Spacer(minLength: 8)
                Text("Heard so far: \(Text(Money.format(cents: model.heardTotalCents)).font(.system(size: 16.6, weight: .bold)).tracking(0.25))")
                    .font(.system(size: 16.6, weight: .semibold))
                    .tracking(-0.29)
                    .foregroundStyle(Theme.hex(0x12042a))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 14)
                    .frame(height: 32.4)
                    .background(Capsule().fill(Theme.pillHeard))
                    .layoutPriority(1)
            }
        }
        .padding(.leading, 15.1)
        .padding(.trailing, 11.6)
        .padding(.top, 8)
        .frame(height: 88.4, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 24.3, style: .continuous)
                .fill(LinearGradient(stops: [.init(color: Theme.cardA, location: 0), .init(color: Theme.hex(0xe6d8fb), location: 0.45),
                                             .init(color: Theme.cardB, location: 1)], startPoint: .leading, endPoint: .trailing))
                .overlay(RoundedRectangle(cornerRadius: 24.3, style: .continuous)
                    .fill(RadialGradient(colors: [Theme.cardC, Theme.cardC.opacity(0)], center: UnitPoint(x: 0.72, y: 1), startRadius: 0, endRadius: 180)))
        )
        .padding(.horizontal, 2)
        .padding(.top, 8.7)
    }

    private var feed: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.entries.isEmpty, model.listening != .live { emptyState }
                    ForEach(model.entries) { entry in
                        EntryView(speaker: model.contractor, entry: entry)
                    }
                    if let closing = FeedBuilder.closingText(model.closingAsks) {
                        row(.trailing) { ResultBubble(bubble: Bubble(id: "closing", kind: .ask, text: closing)) }
                            .padding(.top, 8.4)
                    }
                    if model.listening == .live {
                        speakerLabel.padding(.top, 8.9)
                        row(.leading) { LiveBubble(speaker: model.contractor, volatileText: model.volatileText) }
                            .padding(.top, 2.4)
                    }
                    Color.clear.frame(height: 14).id("bottom")
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.entries.count) { scrollDown(proxy) }
            .onChange(of: model.volatileText) { scrollDown(proxy) }
            .onChange(of: model.closingAsks.count) { scrollDown(proxy) }
            .onChange(of: model.entries.last?.bubbles.count) { scrollDown(proxy) }
        }
    }

    private func scrollDown(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private var speakerLabel: some View {
        Text(model.contractor)
            .font(.system(size: 14.6, weight: .bold))
            .tracking(-0.14)
            .foregroundStyle(Theme.inkLabel)
            .padding(.leading, 22.5)
    }

    @ViewBuilder private var emptyState: some View {
        VStack(spacing: 12) {
            Text(statusLine)
                .font(.system(size: 15))
                .foregroundStyle(Theme.inkMuted)
                .multilineTextAlignment(.center)
            if model.listening == .idle || model.listening == .ended || isProblem {
                Button { model.startListening() } label: {
                    Label("Start listening", systemImage: "waveform")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .foregroundStyle(.white)
                        .background(Capsule().fill(LinearGradient(colors: [Theme.buttonA, Theme.buttonB], startPoint: .top, endPoint: .bottom)))
                }
                if case .unavailable = model.listening, model.inputMode == .mic {
                    Button("Use the Mac speech bridge instead") {
                        model.inputMode = .bridge
                        model.startListening()
                    }
                    .font(.system(size: 14, weight: .medium))
                    .tint(Theme.buttonB)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 40)
    }

    private var isProblem: Bool {
        switch model.listening {
        case .unavailable, .failed: true
        default: false
        }
    }

    private var statusLine: String {
        switch model.listening {
        case .idle: "Ready when \(model.contractor) starts the walkthrough."
        case .waiting: model.inputMode == .bridge ? "Waiting for the speech bridge…" : "Starting the microphone…"
        case .live: "Live · on-device Apple speech"
        case .ended: "Walkthrough finished"
        case let .unavailable(m): m
        case let .failed(m): m
        }
    }

    private var dock: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2.1) {
                Text(counterLine)
                    .font(.system(size: 14.4, weight: .semibold))
                    .tracking(-0.31)
                    .foregroundStyle(Theme.hex(0x150628))
                Text(statusLine)
                    .font(.system(size: 12.8))
                    .tracking(-0.04)
                    .foregroundStyle(Theme.inkMuted)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity, alignment: .leading)
            RoundedRectangle(cornerRadius: 1).fill(Theme.divider).frame(width: 1.2, height: 46.8)
                .padding(.leading, 1.3)
            Button { sheet = .confirm } label: {
                VStack(spacing: 0) {
                    Text("Show \(model.contractor)").tracking(-0.33)
                    Text("to confirm").tracking(0.21)
                }
                .font(.system(size: 14.4, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 140, height: 54.2)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.buttonA, Theme.buttonB], startPoint: .top, endPoint: .bottom)))
            }
            .padding(.leading, 12)
        }
        .padding(.leading, 14.5)
        .padding(.trailing, 7.1)
        .padding(.top, 16)
        .padding(.bottom, 4)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: [Theme.dockA, Theme.dockB], startPoint: .top, endPoint: .bottom))
                .overlay(UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous).stroke(Theme.dockLine, lineWidth: 1))
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private var counterLine: String {
        let n = model.sentencesHeard
        return "\(n) \(n == 1 ? "sentence" : "sentences") on this phone · \(model.sentencesSent) sent"
    }
}

/// One sentence: the speaker, what was said, and what it became.
struct EntryView: View {
    let speaker: String
    let entry: SentenceEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(speaker)
                .font(.system(size: 14.6, weight: .bold))
                .tracking(-0.14)
                .foregroundStyle(Theme.inkLabel)
                .padding(.leading, 22.5)
                .padding(.top, 7)
            row(.leading) { QuoteBubble(text: entry.sentence.text) }
                .padding(.top, 2)
            if entry.phase == .parsing {
                row(.trailing) { ReadingBubble() }.padding(.top, 8)
            }
            ForEach(entry.bubbles) { b in
                row(.trailing) { ResultBubble(bubble: b) }.padding(.top, 8.4)
            }
        }
    }
}

/// A full-width row holding a bubble on one side, at most ~76 % of the width.
@ViewBuilder
func row<Content: View>(_ side: HorizontalAlignment, @ViewBuilder _ content: () -> Content) -> some View {
    HStack(spacing: 0) {
        if side == .trailing { Spacer(minLength: 56) }
        content()
        if side == .leading { Spacer(minLength: 56) }
    }
    .padding(.leading, side == .leading ? 12.75 : 10)
    .padding(.trailing, side == .trailing ? 12 : 10)
}
