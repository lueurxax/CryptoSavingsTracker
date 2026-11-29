#if REVOLUT_SANDBOX
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS) && DEBUG
import AppKit
#endif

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
                        .textContentType(.oneTimeCode)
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
                    run {
                        try RevolutSandboxSeed.install(in: context)
                        if client.canWrite { try await client.restoreSampleOpenings(in: context) }
                        await client.synchronize()
                    }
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
        .task {
            #if os(macOS) && DEBUG
            // XCTest cannot reliably type into AppKit Secure Event Input. Consume this test's
            // single-use synthetic invitation without logging it or touching the user's clipboard.
            let process = ProcessInfo.processInfo
            if process.arguments.contains("UITEST_SEED_REVOLUT"),
               process.environment["CST_REVOLUT_RUN_ID"].flatMap(UUID.init(uuidString:)) != nil,
               let nonce = process.environment["CST_REVOLUT_UI_INVITATION_BOARD"].flatMap(UUID.init(uuidString:)),
               !client.isPaired && code.isEmpty {
                let board = NSPasteboard(name: .init("xax.RevolutSandbox.TestInvitation." + nonce.uuidString))
                if let invitation = board.string(forType: .string),
                   let pin = board.string(forType: .init("xax.revolut.sandbox.tls-fingerprint")) {
                    code = invitation
                    fingerprint = pin
                    board.clearContents()
                }
            }
            #endif
            await client.start(in: context)
        }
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
    static func id(_ n: Int, currency: String) -> UUID {
        let offset = currency == "GBP" ? 100 : 0
        return UUID(uuidString: "2b4c5c9d-a70c-40db-befb-" + String(format: "%012d", offset + n))!
    }

    static func install(in context: ModelContext) throws {
        let existingAssets = Set(try context.fetch(FetchDescriptor<Asset>()).map(\.id))
        let existingGoals = Set(try context.fetch(FetchDescriptor<Goal>()).map(\.id))
        for iso in ["EUR", "GBP"] {
            func id(_ n: Int) -> UUID { Self.id(n, currency: iso) }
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

    /// Rehydrate only absent rows from the owner's independently registered synthetic source.
    /// Validate every existing row before inserting anything in a private save context.
    static func restore(_ source: RevolutOpeningInventory, currency: String, in displayContext: ModelContext) throws {
        let context = ModelContext(displayContext.container)
        context.autosaveEnabled = false
        let assetID = id(1, currency: currency)
        guard !displayContext.hasChanges, source.source == "sample", let expected = source.assignments,
              try source.verify(assetID: assetID, currency: currency, assignments: expected) > 0,
              let asset = try context.fetch(FetchDescriptor<Asset>()).first(where: { $0.id == assetID }),
              asset.currency == currency, asset.isManualFiatCash, asset.revolutEnrollmentCurrency == nil
        else { throw RevolutClientError.openingPending }
        let ledger = CashFlowLedger(context: context)
        guard ledger.supportsRevisions else { throw RevolutClientError.openingPending }
        let claims = try ledger.read()
        let goals = try context.fetch(FetchDescriptor<Goal>())
        let names = [id(2, currency: currency): "Travel", id(3, currency: currency): "Emergency"]
        let rows = asset.allocations ?? []
        var seen = Set<UUID>()
        for row in rows {
            guard let goal = row.goal, seen.insert(goal.id).inserted, goal.currency == currency,
                  goal.lifecycleStatus == .active, !claims.references(goalID: goal.id),
                  try RevolutWireMoney.fromLegacy(row.amountValue, currency: currency).require(currency)
                    == (try expected[goal.id.revolutKey]?.require(currency) ?? 0)
            else { throw RevolutClientError.openingPending }
        }
        guard !claims.references(assetID: assetID) else { throw RevolutClientError.openingPending }
        for (rawID, amount) in expected {
            guard let goalID = UUID(uuidString: rawID), !claims.references(goalID: goalID) else {
                throw RevolutClientError.openingPending
            }
            if seen.contains(goalID) { continue }
            let matches = goals.filter { $0.id == goalID }
            let goal: Goal
            if matches.count == 1, let existing = matches.first, existing.currency == currency,
               existing.lifecycleStatus == .active, existing.completionSnapshotData == nil, existing.revolutEnrollmentCurrency == nil {
                goal = existing
            } else if matches.isEmpty, let name = names[goalID] {
                goal = Goal(name: name + " · " + currency, currency: currency, targetAmount: 1000,
                            deadline: Calendar.current.date(byAdding: .year, value: 1, to: Date())!)
                goal.id = goalID
                context.insert(goal)
            } else { throw RevolutClientError.openingPending }
            let units = try amount.require(currency)
            let value = NSDecimalNumber(decimal: Decimal(units) / 100).doubleValue
            guard try RevolutWireMoney.fromLegacy(value, currency: currency) == amount else { throw RevolutClientError.invalidAmount }
            context.insert(AssetAllocation(asset: asset, goal: goal, amount: value))
        }
        if context.hasChanges { try context.save() }
    }
}
#endif
