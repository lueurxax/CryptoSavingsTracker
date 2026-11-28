import SwiftUI

enum CashFlowTheme {
    static let amber = Color(red: 245 / 255, green: 166 / 255, blue: 35 / 255)
    static let ink = Color(red: 26 / 255, green: 15 / 255, blue: 0)
    static let amberHighlight = Color(red: 1, green: 216 / 255, blue: 132 / 255)
    static let amberShade = Color(red: 199 / 255, green: 130 / 255, blue: 26 / 255)
    static let midnight = Color(red: 10 / 255, green: 15 / 255, blue: 31 / 255)
    static let midnightCard = Color(red: 18 / 255, green: 26 / 255, blue: 46 / 255)
    static let daylight = Color(red: 250 / 255, green: 251 / 255, blue: 253 / 255)
    static let daylightCard = Color(red: 244 / 255, green: 246 / 255, blue: 250 / 255)
    static let coolRim = Color(red: 120 / 255, green: 175 / 255, blue: 1)
    static let daylightAmount = Color(red: 112 / 255, green: 65 / 255, blue: 0)

    static func canvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? midnight : daylight
    }

    static func primaryButtonSurface(_ shape: RoundedRectangle) -> some View {
        shape.fill(
            LinearGradient(colors: [amberHighlight, amber, amberShade], startPoint: .top, endPoint: .bottom)
        )
        .shadow(color: amber.opacity(0.22), radius: 6, y: 3)
    }

    static func assetInk(_ currency: CashFlowCurrency, scheme: ColorScheme) -> Color {
        switch (currency, scheme) {
        case (.eur, .dark): Color(red: 82 / 255, green: 226 / 255, blue: 195 / 255)
        case (.eur, _): Color(red: 0, green: 141 / 255, blue: 114 / 255)
        case (.usdt, .dark): Color(red: 206 / 255, green: 171 / 255, blue: 1)
        case (.usdt, _): Color(red: 135 / 255, green: 51 / 255, blue: 232 / 255)
        }
    }
}
