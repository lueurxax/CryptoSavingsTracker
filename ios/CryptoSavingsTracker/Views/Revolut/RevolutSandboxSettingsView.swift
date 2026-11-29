#if REVOLUT_SANDBOX
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct RevolutSandboxSettingsView: View {
    private enum PairField: Hashable { case address, fingerprint, code }
    @FocusState private var pairField: PairField?
    @Environment(\.modelContext) private var context
    @ObservedObject private var client = RevolutSandboxClient.shared
    @State private var address = "https://localhost:\(RevolutEndpoint.approvedPort)"
    @State private var fingerprint = ""
    @State private var code = ""
    @State private var alert: String?
    @State private var busy = false
    @State private var handoff: RevolutWireDevice?
    @State private var preparedExport = false

    var body: some View {
        Form {
            if client.isPaired {
                Section("This device") {
                    LabeledContent("Role", value: client.online ? (client.role == "writer" ? "Writer" : "Viewer") : "Offline")
                        .accessibilityIdentifier("revolut.role")
                    if let id = client.deviceID { Text("Device " + String(id.suffix(8))).textSelection(.enabled) }
                    Button("Recover requests and journal") { run { try await client.recover() } }
                    Button("Clear cached balances") { run { try client.clearCachedBalances() } }
                }
                if client.online, client.role == "writer" {
                    Section("Transfer writer role") {
                        ForEach(client.pairedDevices.filter { $0.deviceID != client.deviceID && $0.role == "viewer" }) { device in
                            Button("Transfer to device …\(device.deviceID.suffix(8))") { handoff = device }
                        }
                    }
                }
                if !client.pendingCleanups.isEmpty {
                    Section("Pending provider cleanup") {
                        ForEach(client.pendingCleanups) { item in
                            Button("Retry session generation \(item.sessionGeneration)") {
                                run { try await client.cleanup(assetID: item.assetID, generation: item.sessionGeneration) }
                            }
                        }
                    }
                }
                Section("Export") {
                    Button("Prepare assignments CSV") {
                        run {
                            preparedExport = false
                            await client.synchronize()
                            guard client.disclosureEnrollment != nil else { throw RevolutClientError.unavailable }
                            preparedExport = true
                        }
                    }
                    if preparedExport {
                        ShareLink(item: RevolutCSVTransfer(), preview: SharePreview("Assignments CSV")) { Text("Share assignments CSV") }
                    }
                }
                Section("Confirmed workspace") {
                    if let asset = client.replica.assets.values.sorted(by: { $0.splitRevision > $1.splitRevision }).first {
                        LabeledContent("Holding", value: asset.currency)
                        LabeledContent("Split revision", value: "\(asset.splitRevision)")
                    }
                    LabeledContent("Recovered journal cursor", value: "\(client.confirmedCursor)")
                    if let message = client.message { Text(message) }
                }
            } else {
                Section("Pair with owner service") {
                    TextField("Sandbox HTTPS address", text: $address)
                        .focused($pairField, equals: .address)
                        .autocorrectionDisabled()
                        .onSubmit { pairField = .fingerprint }
                        .accessibilityIdentifier("revolut.endpoint")
                    TextField("Certificate SHA-256 fingerprint", text: $fingerprint)
                        .focused($pairField, equals: .fingerprint)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .submitLabel(.next)
                        #endif
                        .onSubmit { pairField = .code }
                        .accessibilityIdentifier("revolut.pin")
                    SecureField("One-time pairing code", text: $code)
                        .focused($pairField, equals: .code)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        #endif
                        .onSubmit { pairField = nil }
                        .accessibilityIdentifier("revolut.code")
                    Button("Pair device") {
                        pairField = nil
                        run {
                            try await client.pair(address: address, fingerprint: fingerprint, code: code, context: context)
                            code = ""; fingerprint = ""
                        }
                    }
                    .disabled(code.isEmpty || fingerprint.isEmpty || busy)
                    .accessibilityIdentifier("revolut.pair")
                }
            }
            Section("Sample portfolio") {
                Button("Load sample EUR and GBP goals") {
                    run { try RevolutSandboxSeed.install(in: context); await client.synchronize() }
                }
            }
            if let alert { Text(alert).foregroundStyle(.red).accessibilityIdentifier("revolut.error") }
            if busy { ProgressView() }
        }
        .formStyle(.grouped)
        #if os(iOS)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        #endif
        .navigationTitle("Revolut Sandbox")
        .confirmationDialog("Transfer control to this paired device?", isPresented: Binding(
            get: { handoff != nil }, set: { if !$0 { handoff = nil } }
        ), presenting: handoff) { target in
            Button("Transfer writer role") { run { try await client.handoff(to: target.deviceID) } }
        }
        .task { await client.start(in: context) }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; alert = nil
        Task { defer { busy = false }; do { try await operation() } catch { alert = error.localizedDescription } }
    }
}

// The authority is checked again when the destination actually requests its file.
private nonisolated struct RevolutCSVTransfer: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { _ in
            SentTransferredFile(try await RevolutSandboxClient.shared.exportCSV())
        }
    }
}

enum RevolutSandboxSeed {
    static func install(in context: ModelContext) throws {
        let existingAssets = Set(try context.fetch(FetchDescriptor<Asset>()).map(\.id))
        let existingGoals = Set(try context.fetch(FetchDescriptor<Goal>()).map(\.id))
        for (offset, iso) in ["EUR", "GBP"].enumerated() {
            let prefix = "2b4c5c9d-a70c-40db-befb-"
            func id(_ n: Int) -> UUID { UUID(uuidString: prefix + String(format: "%012d", offset * 100 + n))! }
            if existingAssets.contains(id(1)) { continue }
            guard !existingGoals.contains(id(2)), !existingGoals.contains(id(3)) else { throw RevolutClientError.invalidImport }
            let asset = Asset(currency: iso); asset.id = id(1)
            context.insert(asset)
            context.insert(Transaction(amount: 500, asset: asset))
            for (index, name, amount) in [(2, "Travel", 300.0), (3, "Emergency", 200.0)] {
                let goal = Goal(name: "\(name) · \(iso)", currency: iso, targetAmount: 1_000,
                                deadline: Calendar.current.date(byAdding: .year, value: 1, to: Date())!)
                goal.id = id(index)
                context.insert(goal)
                context.insert(AssetAllocation(asset: asset, goal: goal, amount: iso == "EUR" ? amount : 0))
            }
        }
        if context.hasChanges { try context.save() }
    }
}
#endif
