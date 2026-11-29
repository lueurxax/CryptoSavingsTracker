import SwiftUI

/// The Midnight and Amber roles used by branded SwiftUI content.
enum DesignSystemColors {
    static let amber = rgb(0xF5A623)
    static let amberHighlight = rgb(0xFFD884)
    static let amberPressed = rgb(0xC7821A)
    static let onPrimary = rgb(0x1A0F00)

    static func amberGlassTint(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0xFFD426) : rgb(0xFF9000)
    }

    static func canvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x0A0F1F) : rgb(0xFAFBFD)
    }

    static func elevatedSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x121A2E) : Color.white
    }

    static func card(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? elevatedSurface(scheme) : rgb(0xF4F6FA)
    }

    static func primaryText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white : rgb(0x0A0F1F)
    }

    static func secondaryText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0xCBD3E4) : rgb(0x50586A)
    }

    static func disabledText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x8995AD) : rgb(0x767D8D)
    }

    static func emphasis(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? amberHighlight : rgb(0x704100)
    }

    static func link(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x78AFFF) : rgb(0x0052F5)
    }

    static func success(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x66D9A3) : rgb(0x006B47)
    }

    static func warning(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0xFFBA70) : rgb(0xA24200)
    }

    static func error(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0xFF837A) : rgb(0xB00020)
    }

    static func info(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x78AFFF) : rgb(0x0057B8)
    }

    static func progressTrack(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x35425E) : rgb(0xCDD4E2)
    }

    static func surfaceStroke(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x78AFFF).opacity(0.16) : rgb(0x0F1E46).opacity(0.08)
    }

    static func secondaryActionStroke(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x77869F) : rgb(0x758198)
    }

    static func secondaryActionPressed(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x1A2440) : rgb(0xF4F6FA)
    }

    static func featuredRim(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? rgb(0x78AFFF).opacity(0.22) : amber.opacity(0.18)
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
