//
//  SharedGoalDetailView.swift
//  CryptoSavingsTracker
//

import SwiftUI

struct SharedGoalDetailView: View {
    let goal: FamilyShareInviteeGoalProjection
    let onDismiss: () -> Void
    @EnvironmentObject private var familyShareCoordinator: FamilyShareAcceptanceCoordinator
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var contentSpacing: CGFloat {
        dynamicTypeSize >= .accessibility1 ? 16 : 20
    }

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: contentSpacing) {
                header
                detailBody
                Button("Done", action: onDismiss)
                    .designSystemSecondaryButton()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: 680)
            .padding(DesignSystemLayout.contentInset)
            .frame(maxWidth: .infinity)
        }
        .background(DesignSystemColors.canvas(colorScheme).ignoresSafeArea())
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .navigationTitle(goal.goalName)
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", action: onDismiss)
            }
        }
    }

    @ViewBuilder
    private var detailBody: some View {
        if dynamicTypeSize >= .accessibility1 {
            freshnessCard
            stateBanner
            metricsGrid
            detailsCard
        } else {
            metricsGrid
            freshnessCard
            stateBanner
            detailsCard
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                RoundedRectangle(cornerRadius: 16)
                    .fill(goal.lifecycleState.tint(in: colorScheme).opacity(0.12))
                    .frame(width: 56, height: 56)
                    .overlay(
                        Text(goal.emoji ?? "🎯")
                            .font(.title2)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text(goal.goalName)
                        .font(.title.bold())
                    Text(goal.ownershipLine)
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }

                Spacer(minLength: 0)
            }

            statusLayout {
                FamilySharingStatusChip(
                    text: goal.lifecycleState.displayTitle,
                    systemImage: lifecycleSystemImage,
                    tint: goal.lifecycleState.tint(in: colorScheme)
                )
                FamilySharingBadge(
                    text: "Read-only",
                    systemImage: "hand.raised.fill",
                    tint: DesignSystemColors.info(colorScheme)
                )
            }
        }
    }

    private var statusLayout: AnyLayout {
        if dynamicTypeSize.isAccessibilitySize {
            AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        } else {
            AnyLayout(HStackLayout(spacing: 8))
        }
    }

    @ViewBuilder
    private var stateBanner: some View {
        if goal.shareState != .active {
            FamilySharingCard(
                title: stateBannerTitle,
                systemImage: goal.shareState.systemImage,
                tint: goal.shareState.tint(in: colorScheme)
            ) {
                Text(goal.shareState.supportingCopy)
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("sharedGoalDetailStateBanner-\(goal.id)")
        }
    }

    private var stateBannerTitle: String {
        goal.shareState == .active ? "Read-only" : goal.shareState.displayTitle
    }

    private var metricsGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Summary")
                .font(.headline)

            LazyVGrid(columns: metricColumns, alignment: .leading, spacing: 12) {
                FamilyShareMetricPill(title: "Current", value: goal.formattedCurrent, emphasizesAmount: true)
                FamilyShareMetricPill(title: "Target", value: goal.formattedTarget, emphasizesAmount: true)
                FamilyShareMetricPill(
                    title: "Deadline", value: goal.deadline.formatted(date: .abbreviated, time: .omitted)
                )
            }
        }
        .designSystemCard(.featured)
    }

    private var metricColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }

    /// Freshness card showing provenance timestamps (proposal Section 8.2).
    /// Prefers server-assigned `projectionServerTimestamp` over device-local `lastUpdatedAt`
    /// per Section 6.6.1 canonical clock source.
    @ViewBuilder
    private var freshnessCard: some View {
        let canonicalPublishTime = goal.projectionServerTimestamp ?? goal.projectionPublishedAt
        if let publishedAt = canonicalPublishTime {
            FamilyShareFreshnessCardView(
                label: FamilyShareFreshnessLabel(
                    publishedAt: publishedAt,
                    rateSnapshotAt: goal.rateSnapshotTimestamp,
                    substate: goal.namespaceID.map { familyShareCoordinator.freshnessSubstate(for: $0) } ?? .idle,
                    lastChecked: goal.namespaceID.flatMap { familyShareCoordinator.freshnessLastChecked(for: $0) },
                    namespaceKey: goal.namespaceID?.namespaceKey
                )
            )
        }
    }

    private var detailsCard: some View {
        FamilySharingCard(
            title: "Shared Details",
            systemImage: "doc.text.magnifyingglass",
            tint: DesignSystemColors.info(colorScheme)
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Status")
                        .font(.headline)
                    Text(goal.lifecycleState.displayTitle)
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }

                if let detailSummary = goal.detailSummary {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Latest shared summary")
                            .font(.headline)
                        Text(detailSummary)
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Access")
                        .font(.headline)
                    Text("Invitees can view goals only. Editing, import, planning, and export actions are intentionally unavailable.")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var lifecycleSystemImage: String {
        switch goal.lifecycleState {
        case .current: return "clock.arrow.circlepath"
        case .onTrack: return "checkmark.circle"
        case .justStarted: return "sparkles"
        case .achieved: return "checkmark.circle.fill"
        case .expired: return "calendar.badge.exclamationmark"
        }
    }
}
