import SwiftUI

enum DesignSystemCardRole {
    case card
    case groupedFields
    case featured

    var cornerRadius: CGFloat {
        switch self {
        case .card: 12
        case .groupedFields: 14
        case .featured: 18
        }
    }
}
