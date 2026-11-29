import SwiftData
import SwiftUI

@MainActor
struct CashOperationHistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Query private var assets: [Asset]
    @Query private var revisions: [CashFlowRevisionRecord]
    @State private var route: CashFlowRoute?
    @State private var review: CashFlowConflict?
    @State private var error: String?

    var body: some View {
        let ledger = revisions.isEmpty ? CashFlowLedgerState() : CashFlowLedger.projected(in: context)
        let entries = ledger.entries.filter { ![.plan, .protection].contains($0.kind) && $0.status != .cancelled }
            .sorted { $0.recordedAt > $1.recordedAt }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(ledger.conflicts) { conflict in
                        Button {
                            review = conflict
                        } label: {
                            Label("Compare entries", systemImage: "exclamationmark.triangle")
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .designSystemSecondaryButton()
                    }
                    if ledger.unavailable {
                        Label("Cash operations are temporarily unavailable.", systemImage: "exclamationmark.circle")
                            .foregroundStyle(DesignSystemColors.warning(scheme))
                            .designSystemCard(.groupedFields)
                    } else if !ledger.pending.isEmpty {
                        Label("Sync pending", systemImage: "arrow.trianglehead.clockwise")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.info(scheme))
                    }
                    if entries.isEmpty, ledger.conflicts.isEmpty, ledger.pending.isEmpty, !ledger.unavailable {
                        ContentUnavailableView("No cash operations", systemImage: "tray")
                    }
                    ForEach(entries, id: \.operationID) { entry in
                        entryCard(entry)
                    }
                    Button("Record exchange") { route = .exchange() }
                        .buttonStyle(DesignSystemPrimaryButtonStyle())
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(DesignSystemColors.canvas(scheme))
            .navigationTitle("Cash operation history")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $route) { CashFlowSheet(route: $0) }
            .sheet(item: $review) { conflict in
                conflictView(conflict)
            }
            .alert("Cash operation needs review", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 470)
        #endif
    }

    private func entryCard(_ entry: CashFlowRevision, editable: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title(entry)).font(.headline)
            Text(entry.movementDate ?? entry.cashDate ?? entry.recordedAt, format: .dateTime.day().month().year())
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.secondaryText(scheme))
            if let settings = entry.planSettings {
                AdaptiveSummaryRow(label: "Plan through", value: settings.through.formatted(date: .abbreviated, time: .omitted))
                AdaptiveSummaryRow(label: "Planned spending", value: CashFlowText.format(settings.spending, currencyCode: settings.currency, locale: locale))
            }
            if let protection = entry.protection {
                AdaptiveSummaryRow(label: "Payment amount", value: amountText(protection.paymentAmount ?? protection.amount, assetID: protection.assetID))
                AdaptiveSummaryRow(label: "Cash set aside", value: amountText(protection.amount, assetID: protection.assetID))
            }
            if let movement = entry.movementAmount {
                AdaptiveSummaryRow(label: movementTitle(for: entry.kind),
                                   value: amountText(movement, assetID: entry.subjectAssetID))
            }
            let cashAssetID = entry.kind == .cashCount ? entry.subjectAssetID : entry.cashAssetID
            if let receipt = entry.cashAmount, entry.status == .recorded {
                let label = entry.kind == .exchange ? "Cash received"
                    : entry.kind == .cashCount ? "Cash counted" : "Cash freed up"
                AdaptiveSummaryRow(label: label, value: amountText(receipt, assetID: cashAssetID))
            } else if let expected = entry.expectedCash, entry.status == .awaitingCash {
                AdaptiveSummaryRow(label: "Expected cash", value: amountText(expected, assetID: cashAssetID))
            }
            if editable && entry.kind == .exchange {
                Button {
                    route = .exchange(assetID: entry.subjectAssetID, operationID: entry.operationID)
                } label: {
                    Text(entry.status == .awaitingCash ? "Enter cash received" : "Edit entry")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .designSystemSecondaryButton()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .designSystemCard(.groupedFields)
    }

    private func movementTitle(for kind: CashFlowKind) -> String {
        switch kind {
        case .salary: "Deposit"
        case .replacement: "Crypto allocated"
        default: "Crypto sent"
        }
    }

    private func amountText(_ amount: Decimal, assetID: UUID?) -> String {
        guard let assetID, let asset = assets.first(where: { $0.id == assetID }) else {
            return "\(amount.formatted(.number.locale(locale))) · Currency unknown"
        }
        return CashFlowText.format(amount, currencyCode: asset.currency, locale: locale)
    }

    private func title(_ entry: CashFlowRevision) -> String {
        switch (entry.kind, entry.status) {
        case (.exchange, .awaitingCash): "Awaiting cash"
        case (.exchange, .draft): "Exchange draft"
        case (.exchange, _): "Exchange recorded"
        case (.salary, _): "Salary allocated"
        case (.replacement, _): "Goal cash replaced"
        case (.ownTransfer, _): "Transfer between own addresses"
        case (.cashCount, _): "Cash count"
        default: "Planned spending"
        }
    }

    private func conflictView(_ conflict: CashFlowConflict) -> some View {
        NavigationStack {
            List {
                ForEach(conflict.versions, id: \.revisionID) { version in
                    Section {
                        entryCard(version, editable: false)
                        Button("Keep this version") {
                            do {
                                try CashFlowLedger(context: context).resolve(conflict, keeping: version.revisionID)
                                review = nil
                            } catch {
                                review = nil
                                self.error = error.localizedDescription
                            }
                        }
                        .frame(minHeight: 44)
                    }
                }
            }
            .navigationTitle("Compare entries")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Back") { review = nil } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 400)
        #endif
    }
}
