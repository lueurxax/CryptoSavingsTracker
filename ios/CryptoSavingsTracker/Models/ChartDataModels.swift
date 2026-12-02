//
//  ChartDataModels.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 07/08/2025.
//

import Foundation
import SwiftUI

// MARK: - Balance History
struct BalanceHistoryPoint: Identifiable {
    let id = UUID()
    let date: Date
    let balance: Double
    let currency: String
    
    var value: Double { balance }
    var displayValue: String { String(format: "%.2f", balance) }
    var accessibilityLabel: String {
        "Balance on \(date.formatted(.dateTime.month().day())): \(displayValue) \(currency)"
    }
}

// MARK: - Asset Composition
struct AssetComposition: Identifiable {
    let id = UUID()
    let currency: String
    let value: Double
    let percentage: Double
    let color: Color
}

// MARK: - Forecast Data
struct ForecastPoint: Identifiable {
    let id = UUID()
    let date: Date
    let optimistic: Double
    let realistic: Double
    let pessimistic: Double
}

// MARK: - Dashboard Widget Types
enum DashboardWidgetType: String, CaseIterable, Codable {
    case progressRing = "Progress Ring"
    case lineChart = "Balance History"
    case stackedBar = "Asset Composition"
    case forecast = "Forecast"
    case heatmap = "Activity Heatmap"
    case summary = "Summary Stats"
    
    var icon: String {
        switch self {
        case .progressRing: return "chart.pie.fill"
        case .lineChart: return "chart.line.uptrend.xyaxis"
        case .stackedBar: return "chart.bar.fill"
        case .forecast: return "chart.line.uptrend.xyaxis.circle.fill"
        case .heatmap: return "square.grid.3x3.fill"
        case .summary: return "list.bullet.rectangle.fill"
        }
    }
}

// MARK: - Dashboard Widget Configuration
struct DashboardWidget: Identifiable, Codable, Equatable {
    let id: UUID
    let type: DashboardWidgetType
    var size: WidgetSize = .medium
    var position: Int
    
    enum WidgetSize: String, Codable {
        case small  // 1x1
        case medium // 2x1
        case large  // 2x2
        case full   // Full width
        
        var columns: Int {
            switch self {
            case .small: return 1
            case .medium: return 2
            case .large: return 2
            case .full: return 4
            }
        }
        
        var rows: Int {
            switch self {
            case .small: return 1
            case .medium: return 1
            case .large: return 2
            case .full: return 1
            }
        }
    }

    enum CodingKeys: String, CodingKey { case id, type, size, position }

    init(id: UUID = UUID(), type: DashboardWidgetType, size: WidgetSize = .medium, position: Int) {
        self.id = id
        self.type = type
        self.size = size
        self.position = position
    }

    // Manual Codable init provided above for stable encoding; synthesized decoding works.
}
