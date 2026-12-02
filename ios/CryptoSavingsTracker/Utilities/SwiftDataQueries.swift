//
//  SwiftDataQueries.swift
//  CryptoSavingsTracker
//
//  Created by Assistant on 11/08/2025.
//

import Foundation
import SwiftData

struct SwiftDataQueries {
    /// Fetch active goals sorted by deadline (nearest first)
    static func activeGoals() -> FetchDescriptor<Goal> {
        FetchDescriptor<Goal>(
            predicate: #Predicate { goal in
                goal.lifecycleStatusRawValue == "active"
            },
            sortBy: [
                SortDescriptor(\.deadline, order: .forward)
            ]
        )
    }
}
