//
//  CommitDock.swift
//  CryptoSavingsTracker
//
//  Commit dock that collapses into a trailing button on scroll.
//  Uses a discrete DockPhase enum to prevent render churn.
//

import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Public types (accessible to tests & analytics)

/// Discrete dock display phase for the expanded dock and collapsed button.
enum DockPhase: Equatable {
    case expanded
    case collapsed
}

/// Origin of the scroll event driving phase changes.
enum ScrollOrigin: Equatable {
    case userScroll
    case programmaticReset(ProgrammaticResetReason)
}

/// Reason for a programmatic scroll reset.
enum ProgrammaticResetReason: Equatable {
    case sheetDismiss
    case tabSwitch
    case planReload
}

/// Focus targets within the dock subtree for deterministic VoiceOver transfer.
enum DockFocusTarget: Hashable {
    case expandedButton
    case fab
}

// MARK: - Pure reducer

/// Pure, testable phase reducer with hysteresis.
///
/// - `userScroll`: enter collapsed at 0.60, exit at 0.45, gap preserves current.
/// - `sheetDismiss`: preserve current phase (no jarring jump).
/// - `tabSwitch` / `planReload`: force expanded.
func reduceDockPhase(current: DockPhase, progress: CGFloat, origin: ScrollOrigin) -> DockPhase {
    switch origin {
    case .programmaticReset(let reason):
        switch reason {
        case .sheetDismiss:
            return current
        case .tabSwitch, .planReload:
            return .expanded
        }
    case .userScroll:
        let enterThreshold: CGFloat = 0.60
        let exitThreshold: CGFloat = 0.45

        switch current {
        case .expanded:
            return progress >= enterThreshold ? .collapsed : .expanded
        case .collapsed:
            return progress <= exitThreshold ? .expanded : .collapsed
        }
    }
}

/// Pure, testable size-class gating for effective phase.
/// Collapse only applies on iOS compact; all other contexts remain expanded.
func resolveEffectivePhase(phase: DockPhase, isCompact: Bool) -> DockPhase {
    guard isCompact else { return .expanded }
    return phase
}

/// Pure, testable focus transfer logic for VoiceOver focus ownership contract (§9.1.1).
/// Returns the new focus target only if the dock subtree currently owns focus.
func resolveFocusTransfer(newPhase: DockPhase, dockHasFocus: Bool) -> DockFocusTarget? {
    guard dockHasFocus else { return nil }
    switch newPhase {
    case .collapsed: return .fab
    case .expanded:  return .expandedButton
    }
}

// MARK: - CommitDock View

struct CommitDock: View {
    let phase: DockPhase
    @Binding var showConfirmation: Bool
    let planningMonthLabel: String

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var analyticsTracker = CommitDockAnalyticsTracker()
    @AccessibilityFocusState private var focusTarget: DockFocusTarget?

    /// Whether the dock subtree currently owns VoiceOver focus.
    private var dockHasFocus: Bool {
        focusTarget != nil
    }

    private var effectivePhase: DockPhase {
        #if os(iOS)
        guard sizeClass == .compact else { return .expanded }
        return phase
        #else
        return .expanded
        #endif
    }

    private var dividerColor: Color {
        contrast == .increased
            ? DesignSystemColors.primaryText(colorScheme)
            : DesignSystemColors.surfaceStroke(colorScheme)
    }

    private var usesFloatingGlass: Bool {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            return effectivePhase == .collapsed && !reduceTransparency && contrast != .increased
        }
        #endif
        return false
    }

    private var undoCopy: String {
        MonthlyPlanningSettings.shared.undoWindowString
    }

    private var monthFull: String {
        formatMonth(planningMonthLabel, pattern: "MMMM yyyy")
    }

    private var monthCompact: String {
        formatMonth(planningMonthLabel, pattern: "MMM yyyy")
    }

    private var startLabelFull: String {
        "Start Tracking \(monthFull)"
    }

    private var startLabelCompact: String {
        "Start \(monthFull)"
    }

    private var startLabelTight: String {
        "Start \(monthCompact)"
    }

    private var trackingHint: Text {
        Text("Double tap to start tracking contributions for \(monthFull). You can undo within \(undoCopy).")
    }

    var body: some View {
        Group {
            switch effectivePhase {
            case .expanded:
                expandedContent
            case .collapsed:
                collapsedContent
            }
        }
        .background {
            if !usesFloatingGlass {
                DesignSystemColors.canvas(colorScheme)
            }
        }
        .overlay(alignment: .top) {
            if !usesFloatingGlass {
                Rectangle()
                    .fill(dividerColor)
                    .frame(height: 1)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: effectivePhase)
        .onAppear {
            analyticsTracker.reset()
            CommitDockAnalytics.log(.impression, properties: [
                "mode": effectivePhase == .expanded ? "expanded" : "collapsed"
            ])
        }
        .onChange(of: effectivePhase) { _, newPhase in
            analyticsTracker.logPhaseChange(to: newPhase)
            // Focus ownership contract §9.1.1: transfer focus only if dock subtree owns it.
            if let target = resolveFocusTransfer(newPhase: newPhase, dockHasFocus: dockHasFocus) {
                focusTarget = target
            }
        }
    }

    // MARK: - Expanded content

    private var expandedContent: some View {
        #if os(macOS)
        HStack(spacing: 16) {
            undoNotice.font(.callout)

            Spacer(minLength: 4)

            expandedButton
                .layoutPriority(1)
        }
        .padding(.horizontal, DesignSystemLayout.contentInset)
        .padding(.vertical, 10)
        #else
        VStack(alignment: .leading, spacing: 6) {
            undoNotice.font(.caption)
            expandedButton
        }
        .padding(.horizontal, DesignSystemLayout.contentInset)
        .padding(.vertical, 10)
        #endif
    }

    private var undoNotice: some View {
        Text("You can undo within \(undoCopy).")
            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
    }

    private var expandedButton: some View {
        Button {
            showConfirmation = true
            CommitDockAnalytics.log(.fullButtonTap)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "play.circle.fill")
                ViewThatFits(in: .horizontal) {
                    Text(startLabelFull)
                    Text(startLabelCompact)
                    Text(startLabelTight)
                }
            }
        }
        #if os(macOS)
        .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
        #else
        .buttonStyle(DesignSystemPrimaryButtonStyle())
        #endif
        .accessibilityIdentifier("startTrackingButton")
        .accessibilityLabel(startLabelFull)
        .accessibilityHint(trackingHint)
        .accessibilityFocused($focusTarget, equals: .expandedButton)
    }

    // MARK: - Collapsed content

    private var collapsedContent: some View {
        HStack {
            Spacer()

            styledCollapsedButton
                .accessibilityIdentifier("startTrackingButton")
                .accessibilityLabel(startLabelFull)
                .accessibilityHint(trackingHint)
                .accessibilityFocused($focusTarget, equals: .fab)
        }
        .padding(.horizontal, DesignSystemLayout.contentInset)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var styledCollapsedButton: some View {
        #if os(iOS)
        if #available(iOS 26.0, *), usesFloatingGlass {
            let tint = DesignSystemColors.amberGlassTint(colorScheme)
                .opacity(colorScheme == .dark ? 0.84 : 0.54)
            collapsedButton(labelColor: DesignSystemColors.onPrimary)
                .font(DesignSystemTypography.action)
                .buttonStyle(.glass(.clear.tint(tint)))
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .overlay {
                    Capsule()
                        .strokeBorder(floatingGlassRim, lineWidth: 1.25)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
                .platformTouchTarget()
        } else {
            collapsedButton().buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
        }
        #else
        collapsedButton().buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
        #endif
    }

    private var floatingGlassRim: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: DesignSystemColors.amberHighlight, location: 0),
                .init(color: DesignSystemColors.amberHighlight.opacity(0.70), location: 0.26),
                .init(color: DesignSystemColors.amberPressed.opacity(0.52), location: 0.58),
                .init(color: DesignSystemColors.amberHighlight.opacity(0.92), location: 0.91),
                .init(color: DesignSystemColors.amberHighlight.opacity(0.56), location: 1)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func collapsedButton(labelColor: Color? = nil) -> some View {
        Button {
            showConfirmation = true
            CommitDockAnalytics.log(.fabTap)
        } label: {
            let label = HStack(spacing: 8) {
                Image(systemName: "play.circle.fill")
                ViewThatFits(in: .horizontal) {
                    Text(startLabelCompact)
                    Text(startLabelTight)
                    Text("Start")
                }
            }
            if let labelColor {
                label.foregroundStyle(labelColor)
            } else {
                label
            }
        }
    }

    private func formatMonth(_ label: String, pattern: String) -> String {
        let inputFormatter = DateFormatter()
        inputFormatter.locale = Locale(identifier: "en_US_POSIX")
        inputFormatter.timeZone = TimeZone(identifier: "UTC")
        inputFormatter.dateFormat = "yyyy-MM"
        guard let date = inputFormatter.date(from: label) else { return label }

        let outputFormatter = DateFormatter()
        outputFormatter.locale = Locale.current
        outputFormatter.timeZone = TimeZone(identifier: "UTC")
        outputFormatter.dateFormat = pattern
        return outputFormatter.string(from: date)
    }
}

// MARK: - Previews
