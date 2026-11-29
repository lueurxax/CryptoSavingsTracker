//
//  EmptyDetailView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 08/08/2025.
//

import SwiftUI

/// Empty state view for when no goal is selected in detail pane
struct EmptyDetailView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        #if os(macOS)
        ContentUnavailableView(
            "Select a Goal",
            systemImage: "flag",
            description: Text("Choose a goal to view its balances, assets and transactions.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignSystemColors.canvas(colorScheme))
        #else
        ScrollView {
            VStack(spacing: 32) {
                // Empty state content
                VStack(spacing: 24) {
                    // Icon
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 48))
                        .foregroundStyle(DesignSystemColors.info(colorScheme))
                        .accessibilityHidden(true)
                    
                    // Text content
                    VStack(spacing: 8) {
                        Text("Select a Goal")
                            .font(.title2)
                            .fontWeight(.bold)
                        
                        Text("Choose a goal from the sidebar to view its details and progress")
                            .font(.body)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .multilineTextAlignment(.center)
                    }

                    VStack(spacing: 8) {
                        Text("Dashboard is now the main portfolio surface")
                            .font(.headline)
                        Text("Open Dashboard to review overall progress, then select a goal to manage assets and contributions.")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .background(DesignSystemColors.canvas(colorScheme))
        #endif
    }
}
