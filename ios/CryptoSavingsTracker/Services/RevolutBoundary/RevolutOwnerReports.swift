#if REVOLUT_SANDBOX
import SwiftUI
import SwiftData
import Combine

/// Observes revision-marker imports even when no local Asset or Goal property changed.
/// The deadline invalidates a qualified projection without waiting for a network callback.
struct RevolutOwnerGoalValue: View {
    let goal: Goal
    @Query private var markers: [RevolutEnrollmentMarker]
    @State private var delivery = 0

    var body: some View {
        let _ = (markers.count, delivery)
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            LabeledContent("Revolut-funded") {
                if let cents = RevolutBoundary.share(for: goal, now: tick.date), let iso = goal.revolutEnrollmentCurrency {
                    Text(RevolutWireMoney(cents, iso).label).monospacedDigit()
                } else {
                    Text("Unknown").foregroundStyle(.secondary)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: RevolutBoundary.changed)) { _ in delivery &+= 1 }
    }
}

struct RevolutOwnerPortfolio: View {
    @Query private var assets: [Asset]
    @Query private var goals: [Goal]
    @Query private var markers: [RevolutEnrollmentMarker]
    @State private var delivery = 0
    let displayCurrency: String

    var body: some View {
        let assetIDs = Set(markers.map(\.assetID))
        let uniqueAssets = Dictionary(assets.filter { assetIDs.contains($0.id) }.map { ($0.id, $0) },
                                      uniquingKeysWith: { first, _ in first }).values.sorted { $0.id.uuidString < $1.id.uuidString }
        let _ = delivery
        VStack(alignment: .leading, spacing: 10) {
            Text("Revolut holdings").font(.headline)
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                ForEach(uniqueAssets, id: \.id) { asset in
                    let p = RevolutBoundary.projection(for: asset, now: tick.date)
                    LabeledContent("\(asset.currency) balance", value: p.map { RevolutWireMoney($0.balance, $0.currency).label } ?? "Unknown")
                    LabeledContent("Free", value: p.map { RevolutWireMoney($0.free, $0.currency).label } ?? "Unknown")
                    LabeledContent("Shortfall", value: p.map { RevolutWireMoney($0.shortfall, $0.currency).label } ?? "Unknown")
                    ForEach(goals.filter { $0.revolutEnrollmentAssetID == asset.id }.sorted { $0.name < $1.name }, id: \.id) { goal in
                        LabeledContent(goal.name, value: RevolutBoundary.share(for: goal, now: tick.date).map {
                            RevolutWireMoney($0, asset.currency).label
                        } ?? "Unknown")
                    }
                }
                if uniqueAssets.contains(where: { $0.currency != displayCurrency.uppercased()
                    || RevolutBoundary.projection(for: $0, now: tick.date) == nil }) || uniqueAssets.count != assetIDs.count {
                    Text("Combined total in \(displayCurrency.uppercased()) is incomplete.").foregroundStyle(.secondary)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: RevolutBoundary.changed)) { _ in delivery &+= 1 }
        .accessibilityIdentifier("revolut.owner.portfolio")
    }
}

struct RevolutOwnerMonthGoal: View {
    let reference: RevolutEnrollmentMarker
    let goalName: String
    let ordinaryContribution: Double?
    @ObservedObject private var client = RevolutSandboxClient.shared
    @State private var funded: Int64?
    @State private var contribution: Int64?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(goalName).font(.subheadline.weight(.semibold))
            LabeledContent("Month-end Revolut funding", value: funded.map { RevolutWireMoney($0, reference.currency).label } ?? "Unknown")
            LabeledContent("Revolut allocation contributions", value: contribution.map {
                RevolutWireMoney($0, reference.currency).label
            } ?? "Unknown")
            if let ordinaryContribution, ordinaryContribution != 0 {
                LabeledContent("Other contributions", value: ordinaryContribution.formatted(.currency(code: reference.currency)))
            }
        }
        .task(id: [reference.assetID.uuidString, reference.goalID?.uuidString ?? "", reference.monthLabel ?? "",
                   String(reference.splitRevision), String(client.online), String(client.epoch), String(client.confirmedCursor)]) {
            funded = nil
            contribution = nil
            guard let month = reference.monthLabel, let id = reference.goalID else { return }
            guard let receipt = try? await RevolutSandboxClient.shared.readMonth(assetID: reference.assetID, month: month),
                  !Task.isCancelled, receipt.status == "closed", receipt.assetID == reference.assetID,
                  receipt.currency == reference.currency, receipt.month == month else { return }
            let key = id.uuidString.lowercased()
            // A missing period-end valuation is unknown. Confirmed contributions
            // remain independently readable from this frozen month's receipt.
            funded = try? receipt.goalValues?[key]?.require(reference.currency)
            if let recorded = receipt.contributions?[key] {
                contribution = try? recorded.require(reference.currency, signed: true)
            }
        }
    }
}
#endif

#if REVOLUT_SANDBOX
/// The private month can also be tracked without generating a funding-derived
/// MonthlyPlan in CloudKit. Both entry points close the same owner-service record.
struct RevolutPrivateMonthView: View {
    @Query private var markers: [RevolutEnrollmentMarker]
    @Query(sort: \Goal.name) private var goals: [Goal]
    @ObservedObject private var client = RevolutSandboxClient.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var month = MonthlyExecutionRecord.monthLabel(from: .now)
    @State private var choice: UUID?
    @State private var tracked = Set<UUID>()
    @State private var busy = false
    @State private var message: String?
    @State private var receipt: RevolutWireMonth?

    private var holdings: [RevolutEnrollmentMarker] {
        Dictionary(grouping: markers, by: \.assetID).compactMap { $0.value.first }.sorted { $0.assetID.uuidString < $1.assetID.uuidString }
    }
    private var selected: RevolutEnrollmentMarker? {
        choice.flatMap { id in holdings.first { $0.assetID == id } } ?? holdings.first
    }
    private var eligible: [Goal] { goals.filter { $0.revolutEnrollmentAssetID == selected?.assetID && $0.revolutEnrollmentAssetID != nil } }

    var body: some View {
        NavigationStack {
            Form {
                if let selected {
                    Picker("Holding", selection: Binding(get: { selected.assetID }, set: { choice = $0; tracked.removeAll(); receipt = nil })) {
                        ForEach(holdings, id: \.assetID) { Text($0.currency).tag($0.assetID) }
                    }
                    TextField("Month (YYYY-MM)", text: $month)
                        .onChange(of: month) { _, _ in receipt = nil; message = nil }
                    Section("Tracked goals") {
                        ForEach(eligible, id: \.id) { goal in
                            Toggle(goal.name, isOn: Binding(get: { tracked.contains(goal.id) }, set: {
                                if $0 { tracked.insert(goal.id) } else { tracked.remove(goal.id) }
                            }))
                        }
                    }
                    Button("Save tracked goals") { submit(.track) }.disabled(!client.canWrite || busy)
                    Button("Close Month") { submit(.close) }.disabled(!client.canWrite || busy)
                    Button("Read saved month") { submit(.read) }.disabled(busy)
                    if let receipt, receipt.status == "closed" {
                        Section("Saved month") {
                            ForEach(eligible.filter { receipt.contributions?[$0.id.uuidString.lowercased()] != nil
                                || receipt.goalValues?[$0.id.uuidString.lowercased()] != nil }, id: \.id) { goal in
                                let key = goal.id.uuidString.lowercased()
                                let funding = receipt.goalValues?[key]
                                let contributed = receipt.contributions?[key]
                                VStack(alignment: .leading) {
                                    Text(goal.name)
                                    LabeledContent("Funded", value: funding?.label ?? "Unknown")
                                    LabeledContent("Allocation contributions", value: contributed?.label ?? "Unknown")
                                }
                            }
                        }
                    }
                    if let message { Text(message).accessibilityIdentifier("revolut.month.status") }
                } else {
                    Text("Link a holding to track a bank-funded month.")
                }
            }
            .navigationTitle("Revolut month")
            .toolbar { Button("Done") { dismiss() } }
        }
        .frame(minWidth: 300, minHeight: 350)
    }

    private enum Action: Equatable { case track, close, read }

    private func submit(_ action: Action) {
        guard let holding = selected, month.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil else {
            message = "Enter a month in YYYY-MM format."; return
        }
        let period = month, selection = tracked
        let zone = markers.first { $0.assetID == holding.assetID && ($0.monthLabel == period || $0.trackingMonth == period) }?.timeZoneID
            ?? TimeZone.current.identifier
        busy = true; message = nil; receipt = nil
        Task {
            defer { busy = false }
            do {
                if action == .track {
                    let operationID = UUID()
                    try await client.withAdmission {
                        try client.trackMonth(assetID: holding.assetID, month: period, timeZone: zone, goalIDs: selection, operationID: operationID)
                        let ref = RevolutBoundary.ClosedMonthReference(assetID: holding.assetID, goalIDs: selection,
                                                                       currency: holding.currency, splitRevision: holding.splitRevision, zone: zone)
                        _ = try RevolutBoundary.stageMonthReferences([ref], month: period, in: context, tracking: true)
                        try context.save()
                    }
                    message = "Tracked goals saved."
                    return
                }
                let response: RevolutWireMonth
                if action == .close {
                    response = try await client.closeMonth(assetID: holding.assetID, month: period, timeZone: zone, throughCursor: client.confirmedCursor,
                                                           goalIDs: selection, operationID: UUID())
                } else { response = try await client.readMonth(assetID: holding.assetID, month: period) }
                guard response.assetID == holding.assetID, response.month == period, choice == nil || choice == holding.assetID,
                      month == period else { throw RevolutBoundary.Error.incompleteHistory }
                guard response.status == "closed", response.currency == holding.currency else {
                    message = "Pending: a confirmed month snapshot is unavailable."; return
                }
                for amount in (response.goalValues ?? [:]).values { _ = try amount.require(holding.currency) }
                for amount in (response.contributions ?? [:]).values { _ = try amount.require(holding.currency, signed: true) }
                receipt = response
            } catch { message = error.localizedDescription }
        }
    }
}
#endif
