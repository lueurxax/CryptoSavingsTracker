//
//  VisualComponentTokens.swift
//  CryptoSavingsTracker
//

import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

enum VisualComponentTokens {
    #if os(macOS)
    static let desktopContentInset: CGFloat = 18
    static let desktopSectionSpacing: CGFloat = 14
    #endif
    static let planningCardCornerRadius: CGFloat = 12
    static let planningRowCornerRadius: CGFloat = 12
    static let dashboardSummaryCornerRadius: CGFloat = 12
    static let dashboardCardCornerRadius: CGFloat = 16
    static let settingsRowCornerRadius: CGFloat = 10
    static let financeSurfaceFill = AnyShapeStyle(.regularMaterial)
    static let settingsRowFill = AnyShapeStyle(Color.accessibleSurfaceSubtle)
    static let dashboardCardPrimaryFill = AnyShapeStyle(Color.accessibleSurfaceSubtle)
    static let dashboardCardSecondaryFill = AnyShapeStyle(Color.accessibleSurface)
    static let dashboardCardEmphasisFill = AnyShapeStyle(Color.accessiblePrimaryBackground.opacity(0.6))
    static let statusSuccess = AccessibleColors.success
    static let statusWarning = AccessibleColors.warning
    static let statusError = AccessibleColors.error
    static let statusInfo = AccessibleColors.primaryInteractive

    static let bitcoinAccent = Color.orange
    static let usdCoinAccent = Color.green
    static let avalancheAccent = Color.red

    static var financeSurfaceStroke: Color {
        #if canImport(UIKit)
        return Color(UIColor.separator).opacity(0.55)
        #elseif canImport(AppKit)
        return Color(NSColor.separatorColor).opacity(0.55)
        #else
        return Color.primary.opacity(0.12)
        #endif
    }

    static var dashboardCardStroke: Color { financeSurfaceStroke }
}

/// Shared elevation presets for controls, cards and chart markers.
struct VisualElevation {
    let color: Color
    let radius: CGFloat
    let verticalOffset: CGFloat

    private init(color: Color, radius: CGFloat, verticalOffset: CGFloat) {
        self.color = color
        self.radius = radius
        self.verticalOffset = verticalOffset
    }

    static let compact = Self(color: .black.opacity(0.33), radius: 2, verticalOffset: 0)
    static let popover = Self(color: .black.opacity(0.33), radius: 4, verticalOffset: 0)
    static let assetOption = Self(color: .black.opacity(0.03), radius: 2, verticalOffset: 1)
    static let metricCard = Self(color: .black.opacity(0.05), radius: 2, verticalOffset: 1)
    static let comparisonCard = Self(color: .black.opacity(0.05), radius: 4, verticalOffset: 1)
    static let summaryCard = Self(color: .black.opacity(0.1), radius: 6, verticalOffset: 2)
    static let dashboardCard = Self(color: .black.opacity(0.1), radius: 12, verticalOffset: 3)
    static let tooltip = Self(color: .black.opacity(0.15), radius: 8, verticalOffset: 2)
    static let chartTooltip = Self(color: .black.opacity(0.1), radius: 4, verticalOffset: 2)
    static let sliderThumb = Self(color: .black.opacity(0.2), radius: 4, verticalOffset: 2)
    static let heroCard = Self(color: .black.opacity(0.08), radius: 20, verticalOffset: 8)
    static let formFooter = Self(color: .black.opacity(0.06), radius: 10, verticalOffset: -2)
    static let previewAccent = Self(color: AccessibleColors.primaryInteractive.opacity(0.3), radius: 8, verticalOffset: 4)
    static let chartMarker = Self(color: AccessibleColors.chartColor(at: 0).opacity(0.3), radius: 2, verticalOffset: 0)
    static let sparklineMarker = Self(color: AccessibleColors.chartColor(at: 0).opacity(0.5), radius: 2, verticalOffset: 0)

    static func onboardingIcon(_ color: Color) -> Self {
        Self(color: color.opacity(0.2), radius: 8, verticalOffset: 4)
    }

    static func heroProgress(_ color: Color) -> Self {
        Self(color: color.opacity(0.4), radius: 10, verticalOffset: 5)
    }

    static func progressMarker(_ color: Color) -> Self {
        Self(color: color.opacity(0.5), radius: 4, verticalOffset: 0)
    }

    static func commitControl(_ color: Color) -> Self {
        Self(color: color, radius: 4, verticalOffset: 2)
    }
}

extension View {
    func visualElevation(_ preset: VisualElevation) -> some View {
        shadow(color: preset.color, radius: preset.radius, y: preset.verticalOffset)
    }
}
