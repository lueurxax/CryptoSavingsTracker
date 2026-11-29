//
//  SimplePieChart.swift
//  CryptoSavingsTracker
//

import SwiftUI

struct SimplePieChart: View {
    @Environment(\.colorScheme) private var colorScheme

    let allocations: [(goal: Goal, percentage: Double, chartPercentage: Double)]
    let pendingReviewPercentage: Double
    let pendingReviewChartPercentage: Double
    let finishedReservedPercentage: Double
    let finishedReservedChartPercentage: Double
    let unallocatedPercentage: Double
    let unallocatedChartPercentage: Double
    
    
    var body: some View {
        VStack(spacing: 16) {
            // Simple pie chart representation
            ZStack {
                ForEach(Array(allocations.enumerated()), id: \.offset) { index, item in
                    Circle()
                        .trim(from: trimFrom(for: index), to: trimTo(for: index))
                        .stroke(AccessibleColors.chartColor(at: index), lineWidth: 40)
                        .rotationEffect(.degrees(-90))
                }

                if pendingReviewChartPercentage > 0 {
                    Circle()
                        .trim(
                            from: activeAllocatedChartPercentage,
                            to: min(
                                1,
                                activeAllocatedChartPercentage + pendingReviewChartPercentage
                            )
                        )
                        .stroke(DesignSystemColors.error(colorScheme), lineWidth: 40)
                        .rotationEffect(.degrees(-90))
                }

                if finishedReservedChartPercentage > 0 {
                    Circle()
                        .trim(
                            from: activeAllocatedChartPercentage + pendingReviewChartPercentage,
                            to: min(
                                1,
                                activeAllocatedChartPercentage
                                    + pendingReviewChartPercentage
                                    + finishedReservedChartPercentage
                            )
                        )
                        .stroke(DesignSystemColors.warning(colorScheme), lineWidth: 40)
                        .rotationEffect(.degrees(-90))
                }
                
                if unallocatedChartPercentage > 0 {
                    Circle()
                        .trim(from: 1.0 - unallocatedChartPercentage, to: 1.0)
                        .stroke(DesignSystemColors.progressTrack(colorScheme), lineWidth: 40)
                        .rotationEffect(.degrees(-90))
                }
                
                // Center text
                VStack(spacing: 2) {
                    Text(
                        allocatedDisplayPercentage,
                        format: .percent.precision(.fractionLength(0...1))
                    )
                        .designSystemAmount(.title2.bold())
                    Text("Allocated")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }
            .frame(height: 150)
            .padding()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Allocated")
            .accessibilityValue(Text(allocatedDisplayPercentage, format: .percent.precision(.fractionLength(0...1))))
            
            // Legend
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(allocations.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(AccessibleColors.chartColor(at: index))
                            .frame(width: 12, height: 12)
                        
                        Text(item.goal.name)
                            .font(.caption)
                        
                        Spacer()
                        
                        Text(
                            item.percentage,
                            format: .percent.precision(.fractionLength(0...1))
                        )
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }

                if pendingReviewPercentage > 0 {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(DesignSystemColors.error(colorScheme))
                            .frame(width: 12, height: 12)

                        Label("Pending review", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)

                        Spacer()

                        Text(
                            pendingReviewPercentage,
                            format: .percent.precision(.fractionLength(0...1))
                        )
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }

                if finishedReservedPercentage > 0 {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(DesignSystemColors.warning(colorScheme))
                            .frame(width: 12, height: 12)

                        Label("Reserved as spent", systemImage: "lock.fill")
                            .font(.caption)

                        Spacer()

                        Text(
                            finishedReservedPercentage,
                            format: .percent.precision(.fractionLength(0...1))
                        )
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
                
                if unallocatedPercentage > 0 {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(DesignSystemColors.progressTrack(colorScheme))
                            .frame(width: 12, height: 12)
                        
                        Text("Unallocated")
                            .font(.caption)
                            .italic()
                        
                        Spacer()
                        
                        Text(
                            unallocatedPercentage,
                            format: .percent.precision(.fractionLength(0...1))
                        )
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
            }
            .padding(.horizontal)
        }
    }
    
    private func trimFrom(for index: Int) -> CGFloat {
        guard index > 0 else { return 0 }
        return allocations.prefix(index).map(\.chartPercentage).reduce(0, +)
    }
    
    private func trimTo(for index: Int) -> CGFloat {
        return allocations.prefix(index + 1).map(\.chartPercentage).reduce(0, +)
    }

    private var activeAllocatedChartPercentage: Double {
        min(1, allocations.map(\.chartPercentage).reduce(0, +))
    }

    private var allocatedDisplayPercentage: Double {
        allocations.map(\.percentage).reduce(0, +)
            + pendingReviewPercentage
            + finishedReservedPercentage
    }
}
