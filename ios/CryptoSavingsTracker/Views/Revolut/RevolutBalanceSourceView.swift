#if REVOLUT_SANDBOX
import SwiftData
import SwiftUI

struct RevolutBalanceSourceView: View {
    let asset: Asset
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @ObservedObject private var client = RevolutSandboxClient.shared
    @State private var selected: String?
    @State private var busy = false
    @State private var error: String?
    @State private var settings = false
    @State private var confirmDisconnect = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Balance source") {
                    if client.isEnrolled(asset) {
                        RevolutFundingSummary(asset: asset)
                    } else {
                        LabeledContent("Manual", value: "\(asset.storedManualBalance.formatted()) \(asset.currency)")
                    }
                }
                if !client.isPaired {
                    Section("Revolut") {
                        Text("Pair this device with the sandbox owner service to choose a holding.")
                        Button("Pair device") { settings = true }
                    }
                } else if let preview = client.previews[asset.id], let choices = preview.choices {
                    Section("Choose a holding") {
                        ForEach(choices) { choice in
                            Button {
                                selected = choice.choiceID
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text("\(choice.label) · \(choice.currency)")
                                        if let amount = choice.balance { Text(amount.label).monospacedDigit() }
                                        if !choice.eligible { Text("\(choice.basis ?? "Unverified") · Display only") }
                                        if let date = choice.observedAt {
                                            Text(Date(timeIntervalSince1970: date), format: .dateTime)
                                        }
                                    }
                                    Spacer()
                                    if selected == choice.choiceID { Image(systemName: "checkmark") }
                                }
                            }
                            .disabled(!choice.eligible || choice.currency != asset.currency || busy)
                            .accessibilityIdentifier("revolut.choice.\(choice.currency)")
                        }
                    }
                    Button("Cancel selection") { run { try await client.abandonPreview(assetID: asset.id); selected = nil } }
                    if let choice = choices.first(where: { $0.choiceID == selected }) {
                        Section("Confirm holding") {
                            Text("\(choice.label) · \(choice.currency) → \(asset.currency) asset")
                            if client.replica.assets[asset.id.revolutKey] == nil {
                                if let opening = try? client.opening(for: asset) {
                                    ForEach(opening.goals, id: \.id) { goal in
                                        LabeledContent(goal.name, value: opening.assignments[goal.id.revolutKey]?.label ?? "")
                                    }
                                    ForEach(opening.roundings, id: \.self) { Text("Rounded at cutover: " + $0) }
                                }
                            }
                            Button("Use \(choice.currency) holding") {
                                run { try await client.activate(asset: asset, choice: choice); selected = nil }
                            }
                            .disabled(!client.canWrite || busy)
                            .accessibilityIdentifier("revolut.activate")
                        }
                    }
                } else if client.isEnrolled(asset), let state = client.state(for: asset) {
                    Section("Connection") {
                        Text("Generation \(state.sessionGeneration) · Split revision \(state.splitRevision)")
                        if let status = state.cleanupStatus {
                            LabeledContent("Provider session", value: Self.cleanupLabel(status))
                        }
                        if state.phase == "active" || state.phase == "unknown" || state.phase == "stale" {
                            Button("Refresh balance") { run { try await client.refresh(assetID: asset.id) } }
                                .accessibilityIdentifier("revolut.refresh")
                        }
                        if client.role == "writer" {
                            if state.phase == "renewalPending" {
                                Button("Verify and restore previous consent") { run { try await client.restoreAccess(assetID: asset.id, reselect: false) } }
                            }
                            if state.phase == "accountDenied" {
                                Button("Reselect this holding") { run { try await client.restoreAccess(assetID: asset.id, reselect: true) } }
                            }
                            let detached = ["detached", "disconnected"].contains(state.phase)
                            Button(detached ? "Reconnect holding" : "Renew consent") {
                                run { try await client.preview(asset: asset, renewing: !detached) }
                            }
                                .disabled(!client.canWrite)
                            Button("Unlink asset") { run { try await client.endAccess(assetID: asset.id, unlink: true) } }
                            Button("Disconnect tracker", role: .destructive) { confirmDisconnect = true }
                        }
                        if state.cleanupStatus == "pending" {
                            Button("Retry provider session cleanup") { run { try await client.cleanup(assetID: asset.id) } }
                        }
                    }
                } else if client.pending(asset.id) == nil {
                    Section {
                        Button("Revolut") { selected = nil; run { try await client.preview(asset: asset, renewing: false) } }
                            .disabled(!client.canWrite || busy)
                            .accessibilityIdentifier("revolut.preview")
                        if client.role == "viewer" { Text("The paired writer chooses the balance source.") }
                    } header: { Text("Available sources") }
                }
                if client.pending(asset.id) != nil {
                    Section("Pending request") {
                        Button("Recover request") { run { try await client.recover() } }
                    }
                }
                if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier("revolut.error") }
                if busy { ProgressView() }
            }
            .navigationTitle("Balance source")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Disconnect this tracker from the sandbox session?", isPresented: $confirmDisconnect) {
                Button("Disconnect tracker", role: .destructive) { run { try await client.endAccess(assetID: asset.id, unlink: false) } }
            }
            .sheet(isPresented: $settings) { NavigationStack { RevolutSandboxSettingsView() } }
            .task { await client.start(in: context); await client.synchronize(assetID: asset.id) }
            .onDisappear {
                if client.previews[asset.id] != nil, client.pending(asset.id)?.op != "activate" {
                    Task { try? await client.abandonPreview(assetID: asset.id) }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    static func cleanupLabel(_ status: String) -> String {
        switch status {
        case "awaitingDisconnect": "Unlinked · provider session open"
        case "pending": "Cleanup pending"
        case "sessionClosed": "Provider session closed"
        case "bankRevoked": "Bank revocation confirmed"
        default: "Unknown"
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
    }
}

struct RevolutFundingSummary: View {
    let asset: Asset
    @ObservedObject private var client = RevolutSandboxClient.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Revolut · \(asset.currency)", systemImage: "building.columns")
            if let s = client.state(for: asset) {
                if let p = s.projection {
                    LabeledContent("Available own funds", value: p.balance.label)
                    LabeledContent("Free", value: p.free.label).accessibilityIdentifier("revolut.free")
                    LabeledContent("Shortfall", value: p.shortfall.label).accessibilityIdentifier("revolut.shortfall")
                } else {
                    Text("Current funding unknown").accessibilityIdentifier("revolut.unknown")
                    if let dated = s.staleBalance, let observed = s.observedAt {
                        Text("Last verified \(dated.label) · \(Date(timeIntervalSince1970: observed).formatted()) · Stale")
                    }
                }
                ForEach(s.reserves.keys.sorted(), id: \.self) { id in
                    if let value = s.reserves[id] {
                        LabeledContent("Protected reserve", value: value.label)
                        if let detail = s.reserveDetails?[id] {
                            if let goal = detail.goalID { Text("Goal " + goal.revolutKey).font(.caption) }
                            if let status = detail.status { Text(status).font(.caption) }
                        }
                    }
                }
            } else { Text("Current funding unknown").accessibilityIdentifier("revolut.unknown") }
        }
        .monospacedDigit()
    }
}
#endif
