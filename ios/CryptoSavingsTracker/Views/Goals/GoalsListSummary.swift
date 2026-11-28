import Combine
import SwiftUI

/// The combined balance of the active goals shown by the list.
struct GoalsListSummary: View {
    let goals: [Goal]
    var compact = false
    var refreshTrigger: UUID? = nil

    @AppStorage("mvp.settings.displayCurrency") private var displayCurrency = "USD"
    @Environment(\.colorScheme) private var colorScheme
    @State private var snapshot: SummarySnapshot?
    @State private var balanceRefreshGeneration: UInt64 = 0

    private struct Request: Equatable {
        let portfolio: DashboardPortfolioRefreshFingerprint
        let refreshTrigger: UUID?
        let balanceRefreshGeneration: UInt64
    }

    private struct SummarySnapshot {
        let request: Request
        let total: Double?
    }

    var body: some View {
        let request = Request(
            portfolio: DashboardPortfolioRefreshFingerprint(displayCurrency: displayCurrency, goals: goals),
            refreshTrigger: refreshTrigger,
            balanceRefreshGeneration: balanceRefreshGeneration
        )
        let result = snapshot.flatMap { $0.request == request ? $0 : nil }

        VStack(alignment: .leading, spacing: DesignSystemLayout.contentInset / 2) {
            Text("Goals summary")
                .font(.headline)
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityAddTraits(.isHeader)

            balance(for: result, currency: request.portfolio.displayCurrency)
                .accessibilityIdentifier("goalsSummarySaved")

            Text("Saved toward active goals")
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

            if let result, result.total == nil {
                Button("Retry balances") {
                    balanceRefreshGeneration &+= 1
                }
                .buttonStyle(.borderless)
                .tint(DesignSystemColors.link(colorScheme))
                .platformTouchTarget()
            }

            Text("Active goals: \(goals.count)")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityIdentifier("goalsSummaryActiveCount")
        }
        .designSystemCard(compact ? .card : .featured)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("goalsListSummary")
        .task(id: request) {
            await loadBalance(for: request)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .exchangeRatesDidRefresh)
                .receive(on: RunLoop.main)
        ) { _ in
            balanceRefreshGeneration &+= 1
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .goalProgressRefreshed)
                .receive(on: RunLoop.main)
        ) { notification in
            if let goal = notification.object as? Goal,
               !goals.contains(where: { $0.id == goal.id }) {
                return
            }
            balanceRefreshGeneration &+= 1
        }
    }

    @ViewBuilder
    private func balance(for result: SummarySnapshot?, currency: String) -> some View {
        if let total = result?.total {
            Text(total, format: .currency(code: currency))
                .designSystemAmount(compact ? .title3.weight(.semibold) : .largeTitle.bold())
        } else {
            Text(result == nil ? "Updating balances…" : "Balance unavailable")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
    }

    private func loadBalance(for request: Request) async {
        var entries: [DashboardPortfolioEntry] = []
        for goal in goals {
            guard !Task.isCancelled else { return }
            let currency = goal.currency
            let result = await GoalCalculationService.getCurrentTotalResult(for: goal)
            entries.append(DashboardPortfolioEntry(calculationResult: result, currency: currency))
        }

        let total = try? await DashboardPortfolioTotalCalculator.total(
            entries: entries,
            displayCurrency: request.portfolio.displayCurrency,
            exchangeRateService: DIContainer.shared.exchangeRateService
        )
        guard !Task.isCancelled else { return }
        snapshot = SummarySnapshot(request: request, total: total)
    }
}
