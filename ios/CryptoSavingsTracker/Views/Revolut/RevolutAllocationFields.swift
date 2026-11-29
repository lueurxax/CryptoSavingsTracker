#if REVOLUT_SANDBOX
import SwiftUI

struct RevolutAllocationFields: View {
    let asset: Asset
    let goals: [Goal]
    let initialAllocateAll: UUID?
    @Binding var draft: RevolutAllocationDraft
    @Binding var error: String?
    @ObservedObject private var client = RevolutSandboxClient.shared
    @State private var initialApplied = false
    @State private var busy = false
    @FocusState private var editingGoal: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RevolutFundingSummary(asset: asset)
            if let state = client.state(for: asset) {
                Text("Confirmed assignments · Revision \(state.splitRevision)").font(.headline)
                if client.role == "viewer" { Text("Viewer · Read only") }
                ForEach(goals.filter { $0.currency == asset.currency && $0.lifecycleStatus == .active }, id: \.id) { goal in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(goal.name).font(.headline)
                        LabeledContent("Goal target", value: goal.targetAmount.formatted(.currency(code: goal.currency)))
                        let confirmed = state.assignments[goal.id.revolutKey] ?? RevolutWireMoney(0, asset.currency)
                        LabeledContent("Assigned", value: confirmed.label)
                            .accessibilityIdentifier("revolut.assigned.\(goal.id.revolutKey)")
                        if let p = state.projection {
                            let funded = p.funded[goal.id.revolutKey] ?? RevolutWireMoney(0, asset.currency)
                            LabeledContent("Funded", value: funded.label)
                                .accessibilityIdentifier("revolut.funded.\(goal.id.revolutKey)")
                        } else { LabeledContent("Funded", value: "Unknown") }
                        if client.role == "writer" {
                            HStack {
                                TextField("Assignment", text: Binding(
                                    get: { draft.text[goal.id.revolutKey] ?? "0.00" },
                                    set: {
                                        draft.text[goal.id.revolutKey] = $0
                                        draft.allocateAllGoal = nil; draft.changed = true
                                    }))
                                    .focused($editingGoal, equals: goal.id)
                                    #if os(iOS)
                                    .keyboardType(.decimalPad)
                                    #endif
                                    .textFieldStyle(.roundedBorder)
                                    .accessibilityIdentifier("allocGoalAmountField-\(goal.name)")
                                Text(asset.currency)
                            }
                            .disabled(!client.canWrite || state.projection == nil || client.pending(asset.id) != nil)
                            if let free = state.projection?.free, (free.units ?? 0) > 0 {
                                Button("Allocate All (\(free.label))") { addFree(to: goal.id, state: state) }
                                    .disabled(draft.changed || !client.canWrite || client.pending(asset.id) != nil)
                                    .accessibilityIdentifier("allocateRemaining-\(goal.name)")
                            }
                        }
                    }
                    Divider()
                }
                if draft.baseline?.splitRevision != state.splitRevision, draft.changed || draft.baseline != nil {
                    Button("Reload confirmed assignments") { draft.load(state) }
                }
                if let pending = client.pending(asset.id) { pendingView(pending) }
                Button("Refresh balance") {
                    run { try await client.refresh(assetID: asset.id) }
                }
                .disabled(busy || !client.online)
                .accessibilityIdentifier("revolut.editor.refresh")
            } else {
                if let targets = try? RevolutBoundary.confirmedAssignments(for: asset) {
                    Text("Confirmed assignments").font(.headline)
                    ForEach(goals.filter { targets[$0.id.revolutKey] != nil }, id: \.id) { goal in
                        if let amount = targets[goal.id.revolutKey] { LabeledContent(goal.name, value: amount.label) }
                    }
                }
                Text("Recover current funding from the owner service.")
                Button("Recover request") { run { try await client.recover() } }
            }
        }
        .padding(.horizontal)
        #if os(iOS)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Button("Clear amount") {
                    if let editingGoal {
                        draft.text[editingGoal.revolutKey] = ""
                        draft.allocateAllGoal = nil
                        draft.changed = true
                    }
                }
                .disabled(editingGoal == nil)
                .accessibilityIdentifier("revolut.keyboard.clear")
                Spacer()
                Button("Done") { editingGoal = nil }
                    .accessibilityIdentifier("revolut.keyboard.done")
            }
        }
        #endif
        .onAppear { load() }
        .onChange(of: client.state(for: asset)) { _, _ in load() }
    }

    @ViewBuilder private func pendingView(_ pending: RevolutQueuedCommand) -> some View {
        if client.online, client.role == "writer", client.state(for: asset)?.projection != nil,
           let proposal = pending.prepared, let expiry = proposal.expiresAt {
            VStack(alignment: .leading, spacing: 8) {
                Text("Review the revised split").font(.headline)
                if let free = proposal.free { Text("Add \(free.label) to the selected goal.") }
                ForEach((proposal.assignments ?? [:]).keys.sorted(), id: \.self) { key in
                    if let value = proposal.assignments?[key] {
                        LabeledContent(goals.first { $0.id.revolutKey == key }?.name ?? key, value: value.label)
                    }
                }
                Text("Expires \(Date(timeIntervalSince1970: expiry).formatted())")
                Button("Confirm revised split") {
                    run { try await client.confirm(asset: asset, prepared: pending); if let s = client.state(for: asset) { draft.load(s) } }
                }
                .disabled(!client.canWrite || client.state(for: asset)?.projection == nil || Date().timeIntervalSince1970 >= expiry || busy)
                .accessibilityIdentifier("revolut.confirm")
                Button("Discard proposed split") { run { try client.discardPreparation(pending); load() } }
            }
        } else { Button("Recover pending request") { run { try await client.recover() } } }
    }

    private func load() {
        guard let state = client.state(for: asset) else { return }
        if draft.baseline == nil || !draft.changed { draft.load(state) }
        if !initialApplied, let initialAllocateAll, client.canWrite, state.projection != nil {
            initialApplied = true
            addFree(to: initialAllocateAll, state: state)
        }
    }

    private func addFree(to id: UUID, state: RevolutWireAsset) {
        do { try draft.addFree(to: id, from: state) } catch { self.error = error.localizedDescription }
    }

    private func run(_ op: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task { defer { busy = false }; do { try await op() } catch { self.error = error.localizedDescription } }
    }
}
#endif
