//
//  GoalDashboardScreen.swift
//  CryptoSavingsTracker
//

import Combine
import SwiftUI
import SwiftData

private enum GoalDashboardAssetIntent: String {
    case addContribution
    case reviewActivity
    case rebalanceAllocations
}

private enum GoalDashboardSheet: Identifiable {
    case addAsset
    case pickAsset(GoalDashboardAssetIntent)
    case assetAction(UUID, GoalDashboardAssetIntent)
    case editGoal
    case diagnostics

    var id: String {
        switch self {
        case .addAsset: "addAsset"
        case .pickAsset(let intent): "pickAsset-\(intent.rawValue)"
        case .assetAction(let assetID, let intent): "asset-\(assetID)-\(intent.rawValue)"
        case .editGoal: "editGoal"
        case .diagnostics: "diagnostics"
        }
    }
}

struct GoalDashboardScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @AppStorage("dashboard_widgets") private var legacyWidgetsJSON: String = ""

    let goal: Goal

    @StateObject private var viewModel = GoalDashboardViewModel()

    @State private var activeSheet: GoalDashboardSheet?
    @State private var nextSheet: GoalDashboardSheet?
    @State private var actionInfoMessage: String?
    @State private var dashboardOpenedTracked = false
    @State private var lastPrimaryCTAFingerprint: String?

    private var sceneModel: GoalDashboardSceneModel? { viewModel.sceneModel }
    private var goalAssets: [Asset] { goal.uniqueAllocatedAssets }
    private var telemetryTracker: NavigationTelemetryTracker { DIContainer.shared.navigationTelemetryTracker }
    private var primaryCtaTrackingFingerprint: String? {
        guard let next = sceneModel?.nextAction else { return nil }
        return "\(next.resolverState.rawValue)|\(primaryCTA(for: next).id)"
    }
    private var sceneTransitionAnimation: Animation? {
        accessibilityReduceMotion ? nil : .easeOut(duration: 0.22)
    }

    var body: some View {
        let observed = dashboardContent
            .task(id: goal.id) {
                viewModel.configure(goal: goal, modelContext: modelContext, legacyWidgetsJSON: legacyWidgetsJSON)
                await viewModel.load()
            }
            .onChange(of: legacyWidgetsJSON) { _, newValue in
                viewModel.reloadLegacyWidgets(widgetsJSON: newValue)
            }
            .onChange(of: (goal.allocations ?? []).count) { _, _ in reloadScene() }
            .onChange(of: goal.lifecycleStatus) { _, _ in reloadScene() }
            .onChange(of: goal.targetAmount) { _, _ in reloadScene() }
            .onChange(of: goal.deadline) { _, _ in reloadScene() }
            .onReceive(
                NotificationCenter.default.publisher(for: .goalProgressRefreshed)
                    .receive(on: RunLoop.main)
            ) { notification in
                if let changedGoal = notification.object as? Goal, changedGoal.id != goal.id {
                    return
                }
                reloadScene()
            }
            .onChange(of: sceneModel?.goalId) { _, newGoalID in
                guard !dashboardOpenedTracked, newGoalID != nil else { return }
                telemetryTracker.goalDashboardOpened(goalID: goal.id.uuidString.lowercased(), entryPoint: "goal_detail")
                dashboardOpenedTracked = true
            }
            .onChange(of: primaryCtaTrackingFingerprint) { _, newFingerprint in
                guard let newFingerprint, newFingerprint != lastPrimaryCTAFingerprint else { return }
                guard let next = sceneModel?.nextAction else { return }
                telemetryTracker.goalDashboardPrimaryCtaShown(
                    goalID: goal.id.uuidString.lowercased(),
                    resolverState: next.resolverState.rawValue,
                    ctaID: primaryCTA(for: next).id
                )
                lastPrimaryCTAFingerprint = newFingerprint
            }

        return observed
            // NAV-MOD: MOD-01
            .sheet(item: $activeSheet, onDismiss: presentNextSheet) { sheet in
                sheetContent(for: sheet)
            }
            .alert("Action Info", isPresented: Binding(
                get: { actionInfoMessage != nil },
                set: { if !$0 { actionInfoMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(actionInfoMessage ?? "")
            }
            .animation(sceneTransitionAnimation, value: sceneModel?.generatedAt)
    }

    private var dashboardContent: some View {
        GeometryReader { viewport in
            let spacing = DesignSystemLayout.contentInset
            let width = min(viewport.size.width, 1_120)
            let showsTwoColumns = width >= 700 && !dynamicTypeSize.isAccessibilitySize

            ScrollView {
                Group {
                    if showsTwoColumns {
                        let column = GridItem(.flexible(), spacing: spacing, alignment: .top)
                        LazyVGrid(columns: [column, column], spacing: spacing) {
                            dashboardModules
                        }
                    } else {
                        VStack(spacing: spacing) {
                            dashboardModules
                        }
                    }
                }
                .frame(width: max(0, width - 2 * spacing), alignment: .leading)
                .padding(spacing)
                .frame(width: viewport.size.width)
            }
        }
        .background(DesignSystemColors.canvas(colorScheme))
    }

    @ViewBuilder
    private var dashboardModules: some View {
        snapshotCard
        nextActionCard
        forecastRiskCard
        contributionActivityCard
        allocationHealthCard
        utilitiesCard
    }

    @ViewBuilder
    private func sheetContent(for sheet: GoalDashboardSheet) -> some View {
        switch sheet {
        case .addAsset:
            AddAssetView(goal: goal)
        case .pickAsset(let intent):
            assetPickerSheet(for: intent)
        case .assetAction(let assetID, let intent):
            assetIntentSheet(assetID: assetID, intent: intent)
        case .editGoal:
            EditGoalView(goal: goal, modelContext: modelContext)
        case .diagnostics:
            diagnosticsSheet
        }
    }

    private func assetPickerSheet(for intent: GoalDashboardAssetIntent) -> some View {
        NavigationStack {
            List(assets(for: intent), id: \.id) { asset in
                Button {
                    dismissAndPresent(.assetAction(asset.id, intent))
                } label: {
                    HStack {
                        Image(systemName: "bitcoinsign.circle")
                        Text(asset.currency)
                        Spacer()
                        if let address = asset.address {
                            Text(address)
                                .font(.caption2)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    DashboardAccessibilityCopy.assetSelectionLabel(
                        currency: asset.currency,
                        address: asset.address
                    )
                )
                .accessibilityHint(DashboardAccessibilityCopy.assetSelectionHint(currency: asset.currency))
            }
            .tint(DesignSystemColors.link(colorScheme))
            .navigationTitle("Select Asset")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { activeSheet = nil }
                        .accessibilityIdentifier("dashboard.asset_picker.dismiss")
                        .accessibilityHint(DashboardAccessibilityCopy.assetPickerDismissHint)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 300)
        #endif
    }

    @ViewBuilder
    private func assetIntentSheet(assetID: UUID, intent: GoalDashboardAssetIntent) -> some View {
        let eligible = assets(for: intent)
        if let asset = eligible.first(where: { $0.id == assetID }) {
            switch intent {
            case .addContribution:
                AddTransactionView(asset: asset, suggestedGoalID: goal.id)
            case .reviewActivity:
                TransactionHistorySheet(asset: asset)
            case .rebalanceAllocations:
                AssetSharingView(asset: asset, currentGoalId: goal.id)
            }
        } else {
            DashboardTransactionRecoverySheet(
                goalName: goal.name,
                hasAssets: !eligible.isEmpty,
                primaryActionTitle: eligible.isEmpty ? "Add Asset" : "Choose Asset"
            ) {
                dismissAndPresent(eligible.isEmpty ? .addAsset : .pickAsset(intent))
            } onDismiss: {
                activeSheet = nil
            }
        }
    }

    private func reloadScene() {
        Task { await viewModel.load() }
    }

}

extension GoalDashboardScreen {
    private var bankSourcesOnly: Bool { !goalAssets.isEmpty && goalAssets.allSatisfy(\.isRevolutBacked) }

    private func assets(for intent: GoalDashboardAssetIntent) -> [Asset] {
        intent == .addContribution ? goalAssets.filter { !$0.isRevolutBacked } : goalAssets
    }

    private func primaryCTA(for next: NextActionSlice) -> DashboardCTA {
        guard bankSourcesOnly, ["add_first_contribution", "add_contribution", "log_contribution"].contains(next.primaryCta.id) else {
            return next.primaryCta
        }
        return DashboardCTA(id: "rebalance_allocations", title: "Allocate",
                            copyKey: "dashboard.nextAction.overAllocated.primary", systemImage: "arrow.left.arrow.right.circle")
    }

    private var snapshotCard: some View {
        dashboardCard(
            moduleID: .goalSnapshot,
            title: "Goal Snapshot",
            systemImage: "target",
            role: .featured
        ) {
            if let scene = sceneModel {
                switch scene.snapshot.moduleState {
                case .loading:
                    ProgressView()
                case .error, .stale:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Snapshot is not up to date.")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        moduleRecoveryButton(
                            title: scene.snapshot.moduleState == .error ? "Retry Data Sync" : "Refresh Snapshot",
                            actionID: "refresh_data"
                        )
                    }
                case .ready, .empty:
                    GoalDashboardSnapshotContent(snapshot: scene.snapshot, currency: scene.currency)
                }
            } else {
                ProgressView()
            }
        }
    }

    private var nextActionCard: some View {
        dashboardCard(
            moduleID: .nextAction,
            title: "Next Action",
            systemImage: "bolt.fill"
        ) {
            if let next = sceneModel?.nextAction {
                if next.moduleState == .error, let diagnostics = next.diagnostics {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(diagnostics.userMessage)
                            .font(.subheadline)
                        Button("View Diagnostics") {
                            activeSheet = .diagnostics
                        }
                        .buttonStyle(DesignSystemPrimaryButtonStyle())
                        .accessibilityIdentifier("goalDashboardPrimaryAction")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        let action = primaryCTA(for: next)
                        Text(action.id == next.primaryCta.id ? copy(for: next.reasonCopyKey) : "Allocate the available balance to this goal.")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                        Button {
                            telemetryTracker.goalDashboardPrimaryCtaTapped(
                                goalID: goal.id.uuidString.lowercased(),
                                resolverState: next.resolverState.rawValue,
                                ctaID: action.id
                            )
                            handleAction(id: action.id)
                        } label: {
                            Label(action.title, systemImage: action.systemImage)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(DesignSystemPrimaryButtonStyle())
                        .accessibilityIdentifier("goalDashboardPrimaryAction")

                        if let secondary = next.secondaryCta {
                            Button {
                                handleAction(id: secondary.id)
                            } label: {
                                Label(secondary.title, systemImage: secondary.systemImage)
                            }
                            .designSystemSecondaryButton()
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
    }

    private var forecastRiskCard: some View {
        dashboardCard(
            moduleID: .forecastRisk,
            title: "Forecast and Deadline Risk",
            systemImage: "chart.line.uptrend.xyaxis"
        ) {
            if let forecast = sceneModel?.forecastRisk {
                switch forecast.moduleState {
                case .loading:
                    ProgressView()
                case .empty:
                    Text("Add more contributions to generate forecast insights.")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                case .error:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Forecast data is unavailable right now.")
                            .font(.subheadline)
                        forecastExplainabilityRows(
                            assumptionText: "Based on available contribution history before the error.",
                            updatedAt: forecast.updatedAt,
                            confidence: nil
                        )
                        Button("Why this status?") {
                            actionInfoMessage = "Forecast error reason: \(forecast.errorReasonCode ?? "unavailable")."
                        }
                        .designSystemSecondaryButton()
                        moduleRecoveryButton(title: "Retry Forecast", actionID: "refresh_data")
                    }
                case .stale, .ready:
                    VStack(alignment: .leading, spacing: 8) {
                        if let status = forecast.status {
                            statusChip(status)
                        }
                        if let amount = forecast.projectedAmount {
                            Text("Projected by deadline: \(CurrencyFormatter.format(amount: amount, currency: sceneModel?.currency ?? goal.currency, fractionDigits: 2))")
                                .font(.headline)
                        }
                        forecastExplainabilityRows(
                            assumptionText: "Based on last \(forecast.assumptionWindowDays ?? 0) days of contributions.",
                            updatedAt: forecast.updatedAt,
                            confidence: forecast.confidence
                        )
                        Button("Why this status?") {
                            actionInfoMessage = statusExplanation(for: forecast.status)
                        }
                        .designSystemSecondaryButton()
                        if forecast.moduleState == .stale {
                            moduleRecoveryButton(title: "Refresh Forecast", actionID: "refresh_data")
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
    }

    private var contributionActivityCard: some View {
        dashboardCard(
            moduleID: .contributionActivity,
            title: "Contributions and Activity",
            systemImage: "list.bullet.rectangle"
        ) {
            if let activity = sceneModel?.contributionActivity {
                switch activity.moduleState {
                case .loading:
                    ProgressView()
                case .error, .stale:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Activity data is out of date.")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        moduleRecoveryButton(
                            title: activity.moduleState == .error ? "Reload Activity" : "Refresh Activity",
                            actionID: "refresh_data"
                        )
                    }
                case .empty, .ready:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(
                            "This month: \(CurrencyFormatter.format(amount: activity.monthContributionSum, currency: sceneModel?.currency ?? goal.currency, fractionDigits: 2))"
                        )
                        .font(.headline)

                        if activity.recentRows.isEmpty {
                            Text("No recent contributions.")
                                .font(.subheadline)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        } else {
                            ForEach(activity.recentRows.prefix(5), id: \.id) { row in
                                HStack {
                                    Text(row.assetCurrency)
                                    Spacer()
                                    Text(
                                        "\(NSDecimalNumber(decimal: row.amount).doubleValue >= 0 ? "+" : "")" +
                                            CurrencyFormatter.format(amount: row.amount, currency: row.assetCurrency, fractionDigits: 2)
                                    )
                                    .monospacedDigit()
                                    .foregroundStyle(row.amount >= 0
                                        ? DesignSystemColors.success(colorScheme)
                                        : DesignSystemColors.error(colorScheme))
                                }
                                .font(.subheadline)
                            }
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
    }

    private var allocationHealthCard: some View {
        dashboardCard(
            moduleID: .allocationHealth,
            title: "Allocation Health",
            systemImage: "gauge.with.dots.needle.33percent"
        ) {
            if let allocation = sceneModel?.allocationHealth {
                switch allocation.moduleState {
                case .loading:
                    ProgressView()
                case .error, .stale:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Allocation health needs refresh.")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        moduleRecoveryButton(
                            title: allocation.moduleState == .error ? "Recompute Allocation Health" : "Refresh Allocations",
                            actionID: "refresh_data"
                        )
                    }
                case .empty:
                    Text("No allocations yet.")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                case .ready:
                    VStack(alignment: .leading, spacing: 8) {
                        if allocation.overAllocated {
                            Text("Some assets are over-allocated.")
                                .font(.subheadline)
                                .foregroundStyle(DesignSystemColors.warning(colorScheme))
                        } else if let ratio = allocation.concentrationRatio, ratio > 0.7 {
                            Text("Allocation is concentrated in a single asset.")
                                .font(.subheadline)
                                .foregroundStyle(DesignSystemColors.warning(colorScheme))
                        } else {
                            Text("Allocation looks balanced.")
                                .font(.subheadline)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }

                        ForEach(allocation.topAssets, id: \.assetId) { asset in
                            HStack {
                                Text(asset.assetCurrency)
                                Spacer()
                                Text("\(Int(asset.weightRatio * 100))%")
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            }
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
    }

    private var utilitiesCard: some View {
        dashboardCard(
            moduleID: .utilities,
            title: "Utilities",
            systemImage: "wrench.and.screwdriver"
        ) {
            if let utilities = sceneModel?.utilities {
                switch utilities.moduleState {
                case .error:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Utility actions are temporarily unavailable.")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        moduleRecoveryButton(title: "Open Goal Details", actionID: "edit_goal")
                    }
                case .stale:
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Showing previous utility actions.")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        moduleRecoveryButton(title: "Continue", actionID: "continue_last_data")
                    }
                case .loading:
                    ProgressView()
                case .empty:
                    Text("No utility actions available.")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                case .ready:
                    VStack(spacing: 8) {
                        ForEach(utilities.actions.filter { !bankSourcesOnly || $0.id != "add_contribution" }, id: \.id) { action in
                            Button {
                                handleAction(id: action.id)
                            } label: {
                                HStack {
                                    Label(action.title, systemImage: action.systemImage)
                                    Spacer()
                                }
                            }
                            .designSystemSecondaryButton()
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
    }

    private func forecastExplainabilityRows(
        assumptionText: String,
        updatedAt: Date?,
        confidence: GoalDashboardForecastConfidence?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(assumptionText)
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            Text("Updated \(updatedAt?.formatted(.relative(presentation: .named)) ?? "recently")")
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            Text("Confidence: \(confidence?.rawValue.capitalized ?? "Unavailable")")
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
    }

    private func moduleRecoveryButton(title: String, actionID: String) -> some View {
        Button(title) {
            handleAction(id: actionID)
        }
        .designSystemSecondaryButton()
    }

    private func statusChip(_ status: GoalDashboardRiskStatus) -> some View {
        let style: (icon: String, text: String, color: Color) = {
            switch status {
            case .onTrack:
                return ("checkmark.circle.fill", "On Track", DesignSystemColors.success(colorScheme))
            case .atRisk:
                return ("exclamationmark.triangle.fill", "At Risk", DesignSystemColors.warning(colorScheme))
            case .offTrack:
                return ("xmark.octagon.fill", "Off Track", DesignSystemColors.error(colorScheme))
            }
        }()

        return HStack(spacing: 6) {
            Image(systemName: style.icon)
                .accessibilityHidden(true)
            Text(style.text)
                .fontWeight(.semibold)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(style.color.opacity(colorScheme == .dark ? 0.18 : 0.10), in: Capsule())
        .foregroundStyle(style.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityStatusLabel(for: status))
    }

    private var diagnosticsSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if let diagnostics = sceneModel?.nextAction.diagnostics {
                    Text("Reason")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text(diagnostics.reasonCode.replacingOccurrences(of: "_", with: " "))
                        .font(.body)

                    Text("Last Successful Refresh")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text(diagnostics.lastSuccessfulRefreshAt?.formatted(date: .abbreviated, time: .shortened) ?? "Unavailable")
                        .font(.body)

                    Text("Next Step")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text(copy(for: diagnostics.nextStepCopyKey))
                        .font(.body)
                } else {
                    Text("No diagnostics available.")
                }

                Spacer()
            }
            .padding(DesignSystemLayout.contentInset)
            .background(DesignSystemColors.canvas(colorScheme))
            .navigationTitle("Diagnostics")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { activeSheet = nil }
                }
            }
        }
    }

    private func handleAction(id: String) {
        switch id {
        case "add_first_asset", "add_asset":
            activeSheet = .addAsset
        case "add_first_contribution", "add_contribution", "log_contribution":
            openAssetFlow(.addContribution)
        case "review_activity":
            openActivityFlow()
        case "edit_goal":
            activeSheet = .editGoal
        case "retry_data_sync", "refresh_data":
            Task { await viewModel.load() }
        case "view_diagnostics":
            activeSheet = .diagnostics
        case "resume_goal":
            Task {
                try? await DIContainer.shared.makeGoalMutationService(modelContext: modelContext).resumeGoal(goal)
                await viewModel.load()
            }
        case "rebalance_allocations", "open_allocation_health":
            openAllocationFlow()
        case "create_new_goal":
            actionInfoMessage = "Use the Goals tab to create a new goal."
        case "continue_last_data":
            actionInfoMessage = "Using the last successful dashboard snapshot."
        default:
            break
        }
    }

    private func openActivityFlow() {
        guard !goalAssets.isEmpty else {
            actionInfoMessage = "Add an asset first to start building goal activity."
            return
        }
        openAssetFlow(.reviewActivity)
    }

    private func openAllocationFlow() {
        openAssetFlow(.rebalanceAllocations)
    }

    private func openAssetFlow(_ intent: GoalDashboardAssetIntent) {
        let assets = assets(for: intent)
        guard let firstAsset = assets.first else {
            activeSheet = .addAsset
            return
        }
        activeSheet = assets.count == 1 ? .assetAction(firstAsset.id, intent) : .pickAsset(intent)
    }

    private func dismissAndPresent(_ sheet: GoalDashboardSheet) {
        nextSheet = sheet
        activeSheet = nil
    }

    private func presentNextSheet() {
        guard let nextSheet else { return }
        self.nextSheet = nil
        activeSheet = nextSheet
    }

    private func statusExplanation(for status: GoalDashboardRiskStatus?) -> String {
        switch status {
        case .onTrack:
            return "Current pace is sufficient for deadline."
        case .atRisk:
            return "Current pace may miss deadline unless contributions increase."
        case .offTrack:
            return "Current pace is not sufficient to reach target by deadline."
        case .none:
            return "Status explanation is unavailable."
        }
    }

    private func copy(for key: String) -> String {
        GoalDashboardCopyCatalog.text(for: key)
    }

    private func accessibilityStatusLabel(for status: GoalDashboardRiskStatus) -> String {
        switch status {
        case .onTrack:
            return "On track: current pace can reach deadline"
        case .atRisk:
            return "At risk: current pace may miss deadline"
        case .offTrack:
            return "Off track: current pace will miss deadline"
        }
    }

    private func dashboardCard<Content: View>(
        moduleID: GoalDashboardModuleID,
        title: String,
        systemImage: String,
        role: DesignSystemCardRole = .card,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .designSystemCard(role)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(moduleID.rawValue)
    }
}
