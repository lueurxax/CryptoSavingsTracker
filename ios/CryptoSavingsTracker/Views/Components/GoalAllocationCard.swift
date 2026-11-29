//
//  GoalAllocationCard.swift
//  CryptoSavingsTracker
//

import SwiftUI

struct GoalAllocationCard: View {
    @Environment(\.colorScheme) private var colorScheme

    let goal: Goal
    /// Fixed allocation amount in the asset's native currency
    @Binding var allocation: Double
    let assetCurrency: String
    let assetBalance: Double
    let remainingAmount: Double
    let onAllocateRemaining: (() -> Void)?
    let closeMonthAmount: Double?
    let onAddToCloseMonth: (() -> Void)?

    init(
        goal: Goal,
        allocation: Binding<Double>,
        assetCurrency: String,
        assetBalance: Double,
        remainingAmount: Double,
        onAllocateRemaining: (() -> Void)?,
        closeMonthAmount: Double? = nil,
        onAddToCloseMonth: (() -> Void)? = nil
    ) {
        self.goal = goal
        self._allocation = allocation
        self.assetCurrency = assetCurrency
        self.assetBalance = assetBalance
        self.remainingAmount = remainingAmount
        self.onAllocateRemaining = onAllocateRemaining
        self.closeMonthAmount = closeMonthAmount
        self.onAddToCloseMonth = onAddToCloseMonth
    }
    
    var body: some View {
        VStack(spacing: 12) {
            // Goal header
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(goal.name)
                        .font(.headline)
                    Text("Target: \(goal.currency) \(Int(goal.targetAmount))")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
                
                Spacer()
                
                // Current allocation amount
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(allocation, specifier: "%.4f") \(assetCurrency)")
                        .font(.title3.bold())
                        .monospacedDigit()
                        .foregroundStyle(allocation > 0
                            ? DesignSystemColors.emphasis(colorScheme)
                            : DesignSystemColors.secondaryText(colorScheme))
                    Text("of \(assetBalance, specifier: "%.4f") \(assetCurrency)")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }
            
            // Amount input
            HStack(spacing: 12) {
                Text("Amount")
                    .font(.callout)
                TextField("0", value: $allocation, format: .number)
                    .designSystemDecimalKeyboard()
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("allocGoalAmountField-\(goal.name)")
                Text(assetCurrency)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .font(.callout)
            }

            let epsilon = 0.0000001
            if remainingAmount > epsilon, let onAllocateRemaining {
                Button(action: onAllocateRemaining) {
                    Label(
                        "Allocate Unallocated (\(remainingAmount, specifier: "%.4f") \(assetCurrency))",
                        systemImage: "arrow.down.to.line.compact"
                    )
                    .frame(maxWidth: .infinity)
                }
                .designSystemSecondaryButton()
                .controlSize(.small)
                .accessibilityIdentifier("allocateRemaining-\(goal.name)")
            }

            if let closeMonthAmount, let onAddToCloseMonth {
                let appliedCloseAmount = min(closeMonthAmount, remainingAmount)
                if appliedCloseAmount > epsilon {
                    Button(action: onAddToCloseMonth) {
                        Label(
                            "Add to Close Month (+\(appliedCloseAmount, specifier: "%.4f") \(assetCurrency))",
                            systemImage: "target"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .designSystemSecondaryButton()
                    .controlSize(.small)
                    .accessibilityIdentifier("closeMonthAllocation-\(goal.name)")
                }
            }
        }
        .designSystemCard()
    }
}
