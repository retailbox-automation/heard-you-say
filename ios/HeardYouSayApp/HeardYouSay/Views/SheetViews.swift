import SwiftUI
import HYSCore

/// "Show Contractor A to confirm": the heard lines, one tap each to confirm; only confirmed lines can leave the phone.
struct ConfirmView: View {
    @Bindable var model: WalkthroughModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if model.estimate.lines.isEmpty {
                        Text("No priced lines heard yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.estimate.lines) { l in
                        Toggle(isOn: Binding(get: { l.checked }, set: { model.setConfirmed(l.id, $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(FeedBuilder.label(l.item)).font(.body.weight(.medium))
                                Text(FeedBuilder.amount(l)).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .tint(Theme.buttonB)
                    }
                } header: {
                    Text("\(model.contractor), is this what you said?")
                } footer: {
                    Text("Heard so far: \(Money.format(cents: model.heardTotalCents)) · confirmed: \(Money.format(cents: model.estimate.cloudBid().totalCents))")
                }
                if !unpriced.isEmpty {
                    Section("Not priced yet") {
                        ForEach(unpriced, id: \.self) { Text(FeedBuilder.label($0)) }
                    }
                }
                if !model.openQuestions.isEmpty {
                    Section("Still to ask") {
                        ForEach(Array(model.openQuestions.enumerated()), id: \.offset) { _, a in
                            Text(FeedBuilder.askText(a).replacingOccurrences(of: "Ask now: ", with: ""))
                        }
                    }
                }
            }
            .navigationTitle("Confirm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var unpriced: [String] {
        model.estimate.asks.filter { $0.reason == .unclearPrice }.map(\.item)
    }
}

/// The homeowner's switch, the input, and what was sent where.
struct SettingsView: View {
    @Bindable var model: WalkthroughModel
    var onCompare: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Check prices in the cloud", isOn: $model.checkPricesInCloud)
                        .tint(Theme.buttonB)
                } footer: {
                    Text("On: a sentence with a price is also read by \(model.config.cloudModel) through Firebase AI Logic, and a different reading becomes an Ask-now question. Off: sentences are read only by Apple's on-device model.")
                }
                Section("Walkthrough") {
                    TextField("Room", text: $model.room)
                    Picker("Listen with", selection: $model.inputMode) {
                        ForEach(InputMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if model.inputMode == .bridge {
                        LabeledContent("Bridge", value: model.bridgeURL.absoluteString)
                    }
                    if model.listening == .live || model.listening == .waiting {
                        Button("Stop listening", role: .destructive) { model.stopListening() }
                    } else {
                        Button("Start listening") {
                            model.startListening()
                            dismiss()
                        }
                    }
                }
                Section {
                    if model.earlierWalkthroughs.isEmpty {
                        Button("Start \(WalkthroughModel.contractorLabel(1))'s walkthrough") {
                            Task {
                                await model.startNextContractor()
                                dismiss()
                            }
                        }
                    } else {
                        Button("Compare with \(model.contractor)") { onCompare() }
                            .disabled(model.compareBids == nil)
                    }
                } header: {
                    Text("Evening")
                } footer: {
                    Text(model.earlierWalkthroughs.isEmpty
                         ? "Keeps \(model.contractor)'s walkthrough on this phone and starts the next contractor's."
                         : "Only confirmed lines are compared. Item names and units go to the cloud model; amounts stay with your lines.")
                }
                Section("Model calls in this walkthrough") {
                    LabeledContent("Sentence text sent", value: "\(model.sentencesSent) of \(model.sentencesHeard)")
                    LabeledContent("Cloud checks (Gemini)", value: "\(model.ledgerSnapshot.cloud)")
                    LabeledContent("Hybrid first pass", value: "\(model.ledgerSnapshot.hybrid)")
                    LabeledContent("On-device only", value: "\(model.ledgerSnapshot.local)")
                    LabeledContent("Evening matching (Gemini)", value: "\(model.ledgerSnapshot.pairing)")
                }
                Section("About") {
                    LabeledContent("On the phone", value: "Apple Foundation Models")
                    LabeledContent("Cloud model", value: model.config.cloudModel)
                    LabeledContent("Firebase", value: model.firebaseConfigured ? "connected" : "not configured")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
