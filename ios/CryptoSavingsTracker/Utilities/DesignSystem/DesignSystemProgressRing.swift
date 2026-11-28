import SwiftUI

/// Shows a determinate fraction of a goal, or an unavailable state when no fraction is known.
struct DesignSystemProgressRing: View {
    let progress: Double?
    var accessibilityLabel: LocalizedStringKey = "Progress"

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var diameter: CGFloat = 104

    private let lineWidth: CGFloat = 8

    private var fraction: Double? {
        guard let progress, progress.isFinite else { return nil }
        return min(1, max(0, progress))
    }

    var body: some View {
        let fraction = fraction
        let size = min(diameter, 152)
        let percentage = fraction.map(percentText)

        ZStack {
            ZStack {
                Circle()
                    .stroke(DesignSystemColors.progressTrack(scheme), lineWidth: lineWidth)

                if let fraction {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(
                            DesignSystemColors.info(scheme),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .opacity(fraction == 0 ? 0 : 1)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: fraction)
                }
            }
            .padding(lineWidth / 2)
            .accessibilityHidden(true)

            (percentage ?? Text("—"))
                .font(.title2.bold())
                .monospacedDigit()
                .foregroundStyle(DesignSystemColors.primaryText(scheme))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(lineWidth * 2)
        }
        .frame(width: size, height: size)
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text(accessibilityLabel)), \(percentage ?? Text("Unavailable"))"))
    }

    private func percentText(_ fraction: Double) -> Text {
        Text(fraction, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))
    }
}
