//
//  DashboardTransactionRecoverySheet.swift
//  CryptoSavingsTracker
//

import SwiftUI

struct DashboardTransactionRecoverySheet: View {
    let goalName: String
    let hasAssets: Bool
    let primaryActionTitle: String
    let onPrimaryAction: () -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: hasAssets ? "list.bullet.circle" : "bitcoinsign.circle")
                    .font(.system(size: 40, weight: .medium))
                    .foregroundStyle(DesignSystemColors.link(colorScheme))

                VStack(spacing: 8) {
                    Text(DashboardAccessibilityCopy.transactionRecoveryTitle(hasAssets: hasAssets))
                        .font(.headline)
                        .multilineTextAlignment(.center)

                    Text(
                        DashboardAccessibilityCopy.transactionRecoveryMessage(
                            goalName: goalName,
                            hasAssets: hasAssets
                        )
                    )
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .multilineTextAlignment(.center)
                    .accessibilityLabel(
                        DashboardAccessibilityCopy.transactionRecoveryMessage(
                            goalName: goalName,
                            hasAssets: hasAssets
                        )
                    )
                }

                Button(primaryActionTitle) {
                    onPrimaryAction()
                }
                .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
                .accessibilityLabel(primaryActionTitle)
                .accessibilityHint(DashboardAccessibilityCopy.transactionRecoveryPrimaryActionHint(hasAssets: hasAssets))
                .accessibilityIdentifier("dashboard.transaction_recovery.primary")

                Text(DashboardAccessibilityCopy.transactionRecoveryFooter(hasAssets: hasAssets))
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .multilineTextAlignment(.center)
                    .accessibilityLabel(DashboardAccessibilityCopy.transactionRecoveryFooter(hasAssets: hasAssets))
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .background(DesignSystemColors.canvas(colorScheme))
            .navigationTitle("Add Transaction")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        onDismiss()
                    }
                    .accessibilityHint(DashboardAccessibilityCopy.transactionRecoveryDismissHint(hasAssets: hasAssets))
                    .accessibilityIdentifier("dashboard.transaction_recovery.dismiss")
                }
            }
        }
    }
}
