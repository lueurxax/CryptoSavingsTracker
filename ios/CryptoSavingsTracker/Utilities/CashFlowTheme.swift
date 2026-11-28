import SwiftUI

enum CashFlowTheme {
    static func assetInk(_ currency: CashFlowCurrency, scheme: ColorScheme) -> Color {
        switch (currency, scheme) {
        case (.eur, .dark): Color(red: 82 / 255, green: 226 / 255, blue: 195 / 255)
        case (.eur, _): Color(red: 0, green: 141 / 255, blue: 114 / 255)
        case (.usdt, .dark): Color(red: 206 / 255, green: 171 / 255, blue: 1)
        case (.usdt, _): Color(red: 135 / 255, green: 51 / 255, blue: 232 / 255)
        }
    }
}
