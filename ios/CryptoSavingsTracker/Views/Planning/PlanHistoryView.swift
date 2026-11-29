import SwiftData
import SwiftUI

struct PlanHistoryView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var state: LoadState = .loading

    #if REVOLUT_SANDBOX
    @Query private var bankMarkers: [RevolutEnrollmentMarker]
    @ObservedObject private var bankClient = RevolutSandboxClient.shared
    private struct HistoryVisibility: Equatable {
        let scope: RevolutPresentationScope
        let periodMarkers: Set<String>
        let online: Bool
    }
    private var visibility: HistoryVisibility {
        let periods = Set(bankMarkers.map {
            [$0.assetID.uuidString, $0.goalID?.uuidString ?? "", $0.monthLabel ?? "", $0.trackingMonth ?? "", String($0.splitRevision)].joined(separator: "|")
        })
        return HistoryVisibility(scope: .current(bankMarkers), periodMarkers: periods, online: bankClient.online)
    }
    #endif

    private enum LoadState {
        case loading
        case loaded([PlanHistoryMonth])
        case failed
    }

    var body: some View {
        NavigationStack {
            historyPage {
                listContent
            }
            .accessibilityIdentifier("planning.history.list")
            .navigationTitle("Plan History")
            .navigationDestination(for: String.self) { monthLabel in
                historyPage {
                    detailContent(for: monthLabel)
                }
                .accessibilityIdentifier("planning.history.detail")
                .navigationTitle(PlanHistoryPresentation.monthTitle(from: monthLabel))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 600, minHeight: 440, idealHeight: 560)
        #endif
        #if REVOLUT_SANDBOX
        .onChange(of: visibility, initial: true) { _, _ in loadHistory() }
        #else
        .task { loadHistory() }
        #endif
    }

    private func historyPage<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16, content: content)
                .frame(maxWidth: 680)
                .padding(DesignSystemLayout.contentInset)
                .frame(maxWidth: .infinity)
        }
        .background(DesignSystemColors.canvas(colorScheme).ignoresSafeArea())
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .refreshable { loadHistory() }
        .accessibilityElement(children: .contain)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder
    private var listContent: some View {
        switch state {
        case .loading:
            ProgressView("Loading plan history")
                .frame(maxWidth: .infinity)
        case .failed:
            errorCard(PlanHistoryPresentation.listLoadError)
        case .loaded(let months):
            if months.isEmpty {
                messageCard(
                    PlanHistoryPresentation.listEmptyStateTitle,
                    message: PlanHistoryPresentation.listEmptyStateDescription,
                    icon: "clock"
                )
            } else {
                ForEach(months) { month in
                    NavigationLink(value: month.monthLabel) {
                        monthRow(month)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("planning.history.month.\(month.monthLabel)")
                    .accessibilityHint(Text(PlanHistoryPresentation.monthRowAccessibilityHint(undoAvailable: false)))
                }
            }
        }
    }

    @ViewBuilder
    private func detailContent(for monthLabel: String) -> some View {
        switch state {
        case .loading:
            ProgressView("Loading plan history")
                .frame(maxWidth: .infinity)
        case .failed:
            errorCard(PlanHistoryPresentation.detailLoadError(monthLabel: monthLabel))
        case .loaded(let months):
            if let month = months.first(where: { $0.monthLabel == monthLabel }) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Saved Result")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    entryStatus(month.result)
                    totals(month.result.snapshot, showsCurrency: true)
                }
                .designSystemCard(.featured)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("planning.history.summary")

                goalProgress(month.result.snapshot)
                timeline(month.timeline)
            } else {
                messageCard(
                    PlanHistoryPresentation.detailEmptyStateTitle(monthLabel: monthLabel),
                    message: PlanHistoryPresentation.detailEmptyStateDescription(monthLabel: monthLabel),
                    icon: "clock"
                )
            }
        }
    }

    private func monthRow(_ month: PlanHistoryMonth) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(PlanHistoryPresentation.monthTitle(from: month.monthLabel))
                    .font(.headline)
                entryStatus(month.result)
                totals(month.result.snapshot)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.forward")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .accessibilityHidden(true)
        }
        .designSystemCard()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func entryStatus(_ entry: PlanHistoryMonth.Entry) -> some View {
        if entry.undoneAt != nil {
            Label(entry.status, systemImage: "arrow.uturn.backward.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignSystemColors.warning(colorScheme))
            if let completedAt = entry.completedAt {
                Text("Originally completed \(PlanHistoryPresentation.timelineTimestamp(from: completedAt))")
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        } else {
            let status = entry.completedAt.map { "Completed \(PlanHistoryPresentation.timelineTimestamp(from: $0))" }
            Label(status ?? entry.status, systemImage: "checkmark.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignSystemColors.success(colorScheme))
        }
    }

    private func totals(_ snapshot: PlanHistoryMonth.Snapshot?, showsCurrency: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let snapshot, !snapshot.currencyTotals.isEmpty {
                ForEach(snapshot.currencyTotals) { total in
                    VStack(alignment: .leading, spacing: 2) {
                        if showsCurrency || snapshot.currencyTotals.count > 1 {
                            Text(total.currency)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }
                        Text(PlanHistoryPresentation.monthSummary(
                            actualTotal: total.contributed,
                            requiredTotal: total.planned,
                            currency: total.currency
                        ))
                        .designSystemAmount(.subheadline.weight(.semibold))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("planning.history.total.\(total.currency)")
                }
            }
            if snapshot?.hasUnavailableTotals != false {
                Text("Saved totals are unavailable.")
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else if snapshot?.currencyTotals.isEmpty == true {
                Text("No goals were planned for this completion.")
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
        .font(.subheadline)
    }

    private func goalProgress(_ snapshot: PlanHistoryMonth.Snapshot?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Goal Progress")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            if let snapshot {
                ForEach(snapshot.goals) { result in
                    #if REVOLUT_SANDBOX
                    if let reference = snapshot.bankReferences[result.goal.goalId] {
                        RevolutOwnerMonthGoal(reference: reference, goalName: result.goal.goalName, ordinaryContribution: result.contributed)
                    } else if snapshot.unresolvedBankGoals.contains(result.goal.goalId) {
                        VStack(alignment: .leading) {
                            Text(result.goal.goalName).font(.subheadline.weight(.semibold))
                            Text("Month-end funding unavailable").foregroundStyle(.secondary)
                        }
                    } else { ordinaryGoalResult(result) }
                    #else
                    ordinaryGoalResult(result)
                    #endif
                }
            } else {
                Text("Saved goal progress is unavailable.")
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
        .designSystemCard(.groupedFields)
    }

    private func ordinaryGoalResult(_ result: PlanHistoryMonth.GoalResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(result.goal.goalName).font(.subheadline.weight(.semibold))

            if result.goal.isSkipped {
                Text(result.goal.flexStateDescription)
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            } else {
                if let contributed = result.contributed {
                    Text(PlanHistoryPresentation.monthSummary(
                        actualTotal: contributed,
                        requiredTotal: result.goal.plannedAmount,
                        currency: result.currency
                    ))
                    .designSystemAmount(.subheadline)
                } else {
                    if !result.currency.isEmpty {
                        let planned = CurrencyFormatter.format(
                            amount: result.goal.plannedAmount,
                            currency: result.currency,
                            maximumFractionDigits: 2
                        )
                        Text("Planned \(planned)")
                            .designSystemAmount(.subheadline)
                    }
                    Text("Saved contributions are unavailable.")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
                if let progress = result.progress {
                    DesignSystemLinearProgress(
                        progress: progress,
                        isComplete: progress == 1,
                        accessibilityLabel: Text("\(result.goal.goalName) plan progress")
                    )
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func timeline(_ entries: [PlanHistoryMonth.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Completion Timeline")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    if let sequence = entry.sequence {
                        Text("Completion \(sequence)")
                            .font(.subheadline.weight(.semibold))
                    }
                    entryStatus(entry)
                    totals(entry.snapshot)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .designSystemCard()
    }

    private func messageCard(_ title: String, message: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
        .designSystemCard()
    }

    private func errorCard(_ error: UserFacingError) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(error.title, systemImage: "exclamationmark.triangle")
                .font(.headline)
                .foregroundStyle(DesignSystemColors.error(colorScheme))
                .accessibilityAddTraits(.isHeader)
            Text(error.message)
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            Button("Try Again", action: loadHistory)
                .designSystemSecondaryButton()
        }
        .designSystemCard()
    }

    @MainActor
    private func loadHistory() {
        do {
            let service = DIContainer.shared.executionTrackingService(modelContext: modelContext)
            state = .loaded(try PlanHistoryMonth.load(using: service))
        } catch {
            AppLog.error("Unable to load plan history: \(error)", category: .executionTracking)
            state = .failed
        }
    }
}
