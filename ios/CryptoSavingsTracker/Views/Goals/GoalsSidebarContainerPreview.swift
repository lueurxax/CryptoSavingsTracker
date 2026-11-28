// Extracted preview-only declarations for NAV003 policy compliance.
// Source: GoalsSidebarContainer.swift

//
//  GoalsSidebarContainer.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 08/08/2025.
//

import SwiftUI
import SwiftData

#Preview {
    let config = ModelConfiguration(isStoredInMemoryOnly: true)
    let container = (try? ModelContainer(for: Goal.self, Asset.self, Transaction.self, configurations: config))
        ?? CryptoSavingsTrackerApp.previewModelContainer
    
    let goal1 = Goal(name: "Bitcoin Savings", currency: "USD", targetAmount: 50000, deadline: Date().addingTimeInterval(86400 * 90))
    let goal2 = Goal(name: "Ethereum Fund", currency: "USD", targetAmount: 25000, deadline: Date().addingTimeInterval(86400 * 60))
    
    container.mainContext.insert(goal1)
    container.mainContext.insert(goal2)
    
    return GoalsSidebarContainer(
        selection: .constant(.goal(goal1.id)),
        selectedView: .constant(DetailViewType.details)
    ) {
        List {
            Label("Goals", systemImage: "flag")
        }
    }
    .modelContainer(container)
}
