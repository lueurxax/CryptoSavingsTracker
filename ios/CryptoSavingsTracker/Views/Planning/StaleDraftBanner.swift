//
//  StaleDraftBanner.swift
//  CryptoSavingsTracker
//
//  Created for v2.2 - Unified Monthly Planning Architecture
//  Handles stale draft plans with pagination and clear action consequences
//

import SwiftUI

/// Banner component for managing stale draft plans from past months
struct StaleDraftBanner: View {
    let stalePlans: [MonthlyPlan]
    let goalNamesByID: [UUID: String]
    let onMarkCompleted: (MonthlyPlan) -> Void
    let onMarkSkipped: (MonthlyPlan) -> Void
    let onDelete: (MonthlyPlan) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingDetails = false
    @State private var currentPage = 0
    private let itemsPerPage = 5

    private var totalPages: Int {
        max(1, (stalePlans.count + itemsPerPage - 1) / itemsPerPage)
    }

    private var currentPagePlans: [MonthlyPlan] {
        let startIndex = currentPage * itemsPerPage
        let endIndex = min(startIndex + itemsPerPage, stalePlans.count)
        guard startIndex < stalePlans.count else { return [] }
        return Array(stalePlans[startIndex..<endIndex])
    }

    private var visibleDraftRange: ClosedRange<Int>? {
        guard !currentPagePlans.isEmpty else { return nil }
        let start = currentPage * itemsPerPage + 1
        let end = start + currentPagePlans.count - 1
        return start...end
    }

    var body: some View {
        if !stalePlans.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        showingDetails.toggle()
                    }
                } label: {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DesignSystemColors.warning(colorScheme))
                            .font(.title3)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(StaleDraftPresentation.bannerTitle(stalePlanCount: stalePlans.count))
                                .font(.subheadline)
                                .fontWeight(.medium)
                                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                            Text(StaleDraftPresentation.bannerSubtitle(stalePlanCount: stalePlans.count))
                                .font(.caption)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }

                        Spacer()

                        Image(systemName: showingDetails ? "chevron.up" : "chevron.down")
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .font(.caption)
                    }
                    .designSystemCard()
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(DesignSystemColors.warning(colorScheme))
                            .frame(width: 3)
                            .padding(.vertical, 4)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    StaleDraftPresentation.bannerSummary(
                        stalePlanCount: stalePlans.count,
                        visibleRange: showingDetails ? visibleDraftRange : nil
                    )
                )
                .accessibilityValue(showingDetails ? "Expanded" : "Collapsed")
                .accessibilityHint(
                    showingDetails
                        ? "Double tap to hide stale drafts and their actions."
                        : "Double tap to review stale drafts and choose an action."
                )
                .accessibilityIdentifier("staleDraftBannerToggle")

                if showingDetails {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("What do these actions mean?")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(DesignSystemColors.success(colorScheme))
                                    .font(.caption)
                                    .frame(width: 16)

                                Text("**Mark completed**: Keep this draft as fulfilled for that month")
                                    .font(.caption)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            }

                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "forward.fill")
                                    .foregroundStyle(DesignSystemColors.warning(colorScheme))
                                    .font(.caption)
                                    .frame(width: 16)

                                Text("**Mark skipped**: Keep the month in history but mark it as intentionally skipped")
                                    .font(.caption)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            }

                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "trash")
                                    .foregroundStyle(DesignSystemColors.error(colorScheme))
                                    .font(.caption)
                                    .frame(width: 16)

                                Text("**Delete**: Remove the draft entirely with no historical record for that month")
                                    .font(.caption)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            }
                        }
                        .designSystemCard(.groupedFields)

                        ForEach(currentPagePlans, id: \.id) { plan in
                            StalePlanRow(
                                plan: plan,
                                goalName: goalNamesByID[plan.goalId] ?? "Unknown goal",
                                onMarkCompleted: { onMarkCompleted(plan) },
                                onMarkSkipped: { onMarkSkipped(plan) },
                                onDelete: { onDelete(plan) }
                            )
                        }

                        if totalPages > 1, let visibleDraftRange {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(
                                    StaleDraftPresentation.paginationStatus(
                                        currentPage: currentPage,
                                        totalPages: totalPages,
                                        visibleRange: visibleDraftRange
                                    )
                                )
                                .font(.caption2)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                .accessibilityHidden(true)

                                HStack {
                                    Button {
                                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                            if currentPage > 0 {
                                                currentPage -= 1
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "chevron.left")
                                            .foregroundStyle(paginationControlColor(disabled: currentPage == 0))
                                            .platformTouchTarget()
                                    }
                                    .disabled(currentPage == 0)
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Previous stale drafts page")
                                    .accessibilityIdentifier("staleDraftPaginationPrevious")

                                    Spacer()

                                    HStack(spacing: 4) {
                                        ForEach(0..<totalPages, id: \.self) { page in
                                            Circle()
                                                .fill(
                                                    page == currentPage
                                                        ? DesignSystemColors.link(colorScheme)
                                                        : DesignSystemColors.secondaryText(colorScheme).opacity(0.3)
                                                )
                                                .frame(width: 6, height: 6)
                                        }
                                    }
                                    .accessibilityHidden(true)

                                    Spacer()

                                    Button {
                                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                            if currentPage < totalPages - 1 {
                                                currentPage += 1
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "chevron.right")
                                            .foregroundStyle(paginationControlColor(disabled: currentPage >= totalPages - 1))
                                            .platformTouchTarget()
                                    }
                                    .disabled(currentPage >= totalPages - 1)
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Next stale drafts page")
                                    .accessibilityIdentifier("staleDraftPaginationNext")
                                }
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel(StaleDraftPresentation.paginationAccessibilityLabel)
                                .accessibilityValue(
                                    StaleDraftPresentation.paginationStatus(
                                        currentPage: currentPage,
                                        totalPages: totalPages,
                                        visibleRange: visibleDraftRange
                                    )
                                )
                                .accessibilityHint(StaleDraftPresentation.paginationAccessibilityHint)
                                .accessibilityIdentifier("staleDraftPagination")
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 8)
                        }
                    }
                    .transition(reduceMotion ? .identity : .opacity)
                }
            }
        }
    }

    private func paginationControlColor(disabled: Bool) -> Color {
        disabled ? DesignSystemColors.disabledText(colorScheme) : DesignSystemColors.link(colorScheme)
    }
}

/// Individual row for a stale plan
struct StalePlanRow: View {
    let plan: MonthlyPlan
    let goalName: String
    let onMarkCompleted: () -> Void
    let onMarkSkipped: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var showingResolveActions = false
    @State private var showingDeleteConfirmation = false

    private var monthTitle: String {
        StaleDraftPresentation.monthTitle(from: plan.monthLabel)
    }

    private var rowAccessibilityLabel: String {
        StaleDraftPresentation.rowAccessibilityLabel(
            goalName: goalName,
            monthLabel: plan.monthLabel,
            plannedAmount: plan.formattedEffectiveAmount()
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.text")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignSystemColors.warning(colorScheme))
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 4) {
                Text(goalName)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Text(monthTitle)
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                    Text("•")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                    Text("Planned: \(plan.formattedEffectiveAmount())")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rowAccessibilityLabel)

            Spacer()

            Button("Resolve") {
                showingResolveActions = true
            }
            .designSystemSecondaryButton()
            .accessibilityIdentifier("staleDraftResolve_\(plan.id.uuidString)")
            .accessibilityLabel("Review actions")
            .accessibilityValue(rowAccessibilityLabel)
            .accessibilityHint(
                StaleDraftPresentation.rowAccessibilityHint(
                    goalName: goalName,
                    monthLabel: plan.monthLabel
                )
            )
        }
        .designSystemCard()
        .accessibilityIdentifier("staleDraftRow_\(plan.id.uuidString)")
        .confirmationDialog(
            StaleDraftPresentation.resolveDialogTitle(goalName: goalName, monthLabel: plan.monthLabel),
            isPresented: $showingResolveActions,
            titleVisibility: .visible
        ) {
            Button("Mark completed") {
                onMarkCompleted()
            }

            Button("Mark skipped") {
                onMarkSkipped()
            }

            Button("Delete draft", role: .destructive) {
                showingDeleteConfirmation = true
            }

            Button("Cancel", role: .cancel) { }
        } message: {
            Text(
                StaleDraftPresentation.resolveDialogMessage(
                    goalName: goalName,
                    monthLabel: plan.monthLabel
                )
            )
        }
        .alert(
            StaleDraftPresentation.deleteAlertTitle(goalName: goalName, monthLabel: plan.monthLabel),
            isPresented: $showingDeleteConfirmation
        ) {
            Button("Delete Draft", role: .destructive) {
                onDelete()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(StaleDraftPresentation.deleteAlertMessage(monthLabel: plan.monthLabel))
        }
    }
}

// MARK: - Preview
