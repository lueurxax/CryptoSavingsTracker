import SwiftUI

/// Shadows used by the progress ring and card in HeroProgressView.
struct VisualElevation {
    let color: Color
    let radius: CGFloat
    let verticalOffset: CGFloat

    private init(color: Color, radius: CGFloat, verticalOffset: CGFloat) {
        self.color = color
        self.radius = radius
        self.verticalOffset = verticalOffset
    }

    static let heroCard = Self(color: .black.opacity(0.08), radius: 20, verticalOffset: 8)

    static func heroProgress(_ color: Color) -> Self {
        Self(color: color.opacity(0.4), radius: 10, verticalOffset: 5)
    }
}

extension View {
    func visualElevation(_ preset: VisualElevation) -> some View {
        shadow(color: preset.color, radius: preset.radius, y: preset.verticalOffset)
    }
}
