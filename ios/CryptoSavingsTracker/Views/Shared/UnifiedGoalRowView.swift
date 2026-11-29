//
//  UnifiedGoalRowView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 10/08/2025.
//
//  Purpose: Single, configurable goal row component that works across all platforms
//  Replaces both GoalRowView (iOS) and GoalSidebarRow (macOS) with style-based configuration

import SwiftUI
import SwiftData

/// Unified goal row view that adapts to different platforms and contexts
struct UnifiedGoalRowView: View {
    // MARK: - Properties
    let goal: Goal
    let style: GoalRowStyle
    let refreshTrigger: UUID?
    
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var viewModel: GoalRowViewModel
    
    // MARK: - Initialization
    init(goal: Goal, style: GoalRowStyle = .detailed, refreshTrigger: UUID? = UUID()) {
        self.goal = goal
        self.style = style
        self.refreshTrigger = refreshTrigger
        self._viewModel = StateObject(wrappedValue: GoalRowViewModel(goal: goal))
    }
    
    // MARK: - Body
    var body: some View {
        #if REVOLUT_SANDBOX
        if goal.revolutEnrollmentCurrency != nil {
            VStack(alignment: .leading) {
                Text(goal.name).font(.headline)
                RevolutOwnerGoalValue(goal: goal)
            }
        } else { ordinaryBody }
        #else
        ordinaryBody
        #endif
    }

    private var ordinaryBody: some View {
        rowContent
            .contentShape(Rectangle())
            .task {
                await viewModel.loadAsyncProgress()
            }
            .onChange(of: refreshTrigger) { _, _ in
                Task {
                    await viewModel.refreshData()
                }
            }
            .onChange(of: goal.allocatedAssets.count) { _, _ in
                Task {
                    await viewModel.refreshData()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(accessibilityValue)
            .accessibilityHint(goal.goalDescription ?? "Tap to view goal details")
    }

    @ViewBuilder
    private var rowContent: some View {
        #if os(macOS)
        if style == .compact {
            desktopSidebarRow
        } else {
            standardRow
        }
        #else
        standardRow
        #endif
    }

    private var standardRow: some View {
        HStack(alignment: .top, spacing: style == .compact ? 8 : 12) {
            emojiView
                .foregroundStyle(DesignSystemColors.secondaryText(scheme))
                .background(DesignSystemColors.card(scheme), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: style == .compact ? 4 : 8) {
                primaryRow

                if style != .minimal {
                    secondaryRow
                }

                progressBar

                if style.showsDescription, let description = goal.goalDescription, !description.isEmpty {
                    descriptionView(description)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, style.verticalPadding)
    }

    #if os(macOS)
    private var desktopSidebarRow: some View {
        HStack(spacing: DesignSystemLayout.contentInset / 2) {
            emojiView

            VStack(alignment: .leading, spacing: 2) {
                Text(goal.name)
                    .font(.body.weight(.medium))
                    .lineLimit(2)

                HStack(spacing: 4) {
                    if viewModel.isUrgent {
                        Image(systemName: "exclamationmark.triangle")
                            .accessibilityHidden(true)
                    }
                    Text(viewModel.timeRemainingText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if viewModel.hasError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .accessibilityHidden(true)
                    } else {
                        ProgressView(value: max(0, min(1, viewModel.asyncProgress)))
                            .controlSize(.mini)
                            .frame(width: 48)
                            .transaction(updateProgressTransaction)
                            .accessibilityHidden(true)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, style.verticalPadding)
        .help("\(goal.name) · Target: \(desktopTargetAmount)")
    }

    private var desktopTargetAmount: String {
        goal.targetAmount.formatted(.currency(code: goal.currency).precision(.fractionLength(0)))
    }
    #endif

    // MARK: - View Components

    private var emojiView: some View {
        Group {
            if let emoji = viewModel.displayEmoji, !emoji.isEmpty {
                Text(emoji)
                    .font(style.emojiSize)
            } else {
                Image(systemName: "target")
                    .font(style == .compact ? .caption : .title2)
            }
        }
        .frame(width: emojiFrameSize, height: emojiFrameSize)
        .accessibilityHidden(true)
    }

    private var title: some View {
        Text(goal.name)
            .font(.headline)
            .foregroundStyle(DesignSystemColors.primaryText(scheme))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var primaryRow: some View {
        if style.showsStatusBadge, let badge = viewModel.statusBadge {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    title
                    statusBadgeView(badge)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        title.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        statusBadgeView(badge, singleLine: true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        title
                        statusBadgeView(badge)
                    }
                }
            }
        } else if style == .compact {
            HStack(spacing: 8) {
                title
                Spacer(minLength: 0)
                deadline
            }
        } else {
            title
        }
    }

    @ViewBuilder
    private var secondaryRow: some View {
        if style == .detailed {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    deadline
                    amount
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        deadline.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        amount.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        deadline
                        amount
                    }
                }
            }
        } else if style == .compact {
            Text("Target: \(viewModel.formatAmount(goal.targetAmount, currency: goal.currency))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(DesignSystemColors.secondaryText(scheme))
        }
    }

    private var deadline: some View {
        HStack(spacing: 4) {
            Image(systemName: viewModel.isUrgent ? "exclamationmark.triangle.fill" : "calendar")
                .accessibilityHidden(true)
            Text(viewModel.timeRemainingText)
        }
        .fixedSize(horizontal: false, vertical: true)
        .font(style == .compact ? .caption2 : .subheadline)
        .foregroundStyle(viewModel.isUrgent ? DesignSystemColors.error(scheme) : DesignSystemColors.secondaryText(scheme))
    }

    private var amount: some View {
        Text(viewModel.amountText)
            .font(.subheadline.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(DesignSystemColors.primaryText(scheme))
    }

    private var progressBar: some View {
        GeometryReader { geometry in
            let track = Capsule()
            ZStack(alignment: .leading) {
                track.fill(DesignSystemColors.progressTrack(scheme))

                if viewModel.isLoading && !viewModel.hasLoadedInitialData {
                    if !reduceMotion {
                        track.fill(DesignSystemColors.secondaryText(scheme).opacity(0.25))
                            .frame(width: geometry.size.width * 0.3)
                            .offset(x: geometry.size.width * viewModel.shimmerOffset)
                            .animation(.linear(duration: 1.5).repeatForever(autoreverses: false), value: viewModel.shimmerOffset)
                    }
                } else if viewModel.hasError {
                    track.fill(DesignSystemColors.warning(scheme).opacity(0.35))
                } else {
                    track.fill(statusColor(viewModel.progressTone))
                        .frame(width: geometry.size.width * min(1, max(0, viewModel.progressAnimation)))
                        .animation(.easeInOut(duration: 0.22), value: viewModel.progressAnimation)
                }
            }
            .clipShape(track)
        }
        .frame(height: style.progressBarHeight)
        .transaction(updateProgressTransaction)
        .accessibilityHidden(true)
    }

    private func updateProgressTransaction(_ transaction: inout SwiftUI.Transaction) {
        if reduceMotion {
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    private func statusBadgeView(
        _ badge: (text: String, tone: GoalRowStatusTone, icon: String),
        singleLine: Bool = false
    ) -> some View {
        let color = statusColor(badge.tone)
        // A system Label can choose icon-only inside a list at larger text sizes.
        // Keep the status visible next to the icon and move the pill if it does not fit.
        let intrinsicLabel = HStack(spacing: 5) {
            Image(systemName: badge.icon)
                .accessibilityHidden(true)
            Text(badge.text).lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)

        return Group {
            if singleLine {
                intrinsicLabel
            } else {
                ViewThatFits(in: .horizontal) {
                    intrinsicLabel
                    Text(badge.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(scheme == .dark ? 0.18 : 0.10), in: Capsule())
    }

    private func statusColor(_ tone: GoalRowStatusTone) -> Color {
        switch tone {
        case .success: DesignSystemColors.success(scheme)
        case .warning: DesignSystemColors.warning(scheme)
        case .error: DesignSystemColors.error(scheme)
        }
    }

    private func descriptionView(_ description: String) -> some View {
        Text(description)
            .font(.caption)
            .foregroundStyle(DesignSystemColors.secondaryText(scheme))
            .lineLimit(2)
            .truncationMode(.tail)
    }

    // MARK: - Helper Properties
    
    private var emojiFrameSize: CGFloat {
        switch style {
        case .detailed, .card:
            return 40
        case .compact:
            return 20
        case .minimal:
            return 16
        }
    }
    
    private var accessibilityLabel: String {
        "\(viewModel.displayEmoji ?? "") \(goal.name)"
    }

    private var accessibilityValue: String {
        var value: String
        if viewModel.hasError {
            value = "Financial progress unavailable, \(viewModel.timeRemainingText)"
        } else {
            let progress = Int(viewModel.asyncProgress * 100)
            value = "\(progress) percent complete, \(viewModel.timeRemainingText)"
            if let badge = viewModel.statusBadge {
                value += ", \(badge.text)"
            }
        }
        #if os(macOS)
        if style == .compact {
            value += ", target \(desktopTargetAmount)"
        }
        #endif
        return value
    }
}

// MARK: - Platform-Specific Extensions

extension UnifiedGoalRowView {
    /// iOS-specific detailed style with all features
    static func iOS(goal: Goal, refreshTrigger: UUID = UUID()) -> UnifiedGoalRowView {
        UnifiedGoalRowView(goal: goal, style: .detailed, refreshTrigger: refreshTrigger)
    }
    
    /// macOS-specific compact sidebar style
    static func macOS(goal: Goal, refreshTrigger: UUID? = nil) -> UnifiedGoalRowView {
        UnifiedGoalRowView(goal: goal, style: .compact, refreshTrigger: refreshTrigger)
    }
    
    /// Minimal style for overviews and widgets
    static func minimal(goal: Goal, refreshTrigger: UUID = UUID()) -> UnifiedGoalRowView {
        UnifiedGoalRowView(goal: goal, style: .minimal, refreshTrigger: refreshTrigger)
    }
}

// MARK: - Preview Provider
