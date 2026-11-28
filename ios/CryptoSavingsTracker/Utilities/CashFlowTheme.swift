import SwiftUI

enum CashFlowTheme {
    static func assetInk(_ kind: CashFlowAssetKind, scheme: ColorScheme) -> Color {
        switch (kind, scheme) {
        case (.cash, .dark): Color(red: 82 / 255, green: 226 / 255, blue: 195 / 255)
        case (.cash, _): Color(red: 0, green: 141 / 255, blue: 114 / 255)
        case (.crypto, .dark): Color(red: 206 / 255, green: 171 / 255, blue: 1)
        case (.crypto, _): Color(red: 135 / 255, green: 51 / 255, blue: 232 / 255)
        }
    }
}
