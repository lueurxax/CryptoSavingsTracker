import SwiftUI

struct DesignSystemLinearProgress: View {
    let progress: Double?
    var isComplete = false
    let accessibilityLabel: Text

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let progress, progress.isFinite {
            let fraction = min(max(progress, 0), 1)
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .tint(
                    isComplete || fraction == 1
                        ? DesignSystemColors.success(colorScheme)
                        : DesignSystemColors.info(colorScheme)
                )
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0)).rounded(rule: .down)))
        } else {
            Label("Progress unavailable", systemImage: "minus.circle")
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .accessibilityLabel(Text("\(accessibilityLabel), unavailable"))
        }
    }
}
