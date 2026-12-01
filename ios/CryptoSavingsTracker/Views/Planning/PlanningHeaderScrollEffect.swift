import Observation
import SwiftUI

/// Scroll motion is observed by the header effect so it does not invalidate the goal list.
@Observable
final class PlanningHeaderMotion {
    private(set) var progress: CGFloat = 0

    func update(contentOffsetY: CGFloat) -> CGFloat? {
        let next = min(max(contentOffsetY / 160, 0), 1)
        guard next != progress else { return nil }
        progress = next
        return next
    }

    func reset() {
        if progress != 0 { progress = 0 }
    }
}

struct PlanningHeaderScrollEffect: ViewModifier {
    let motion: PlanningHeaderMotion
    let isCollapsed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let progress = motion.progress
        let scale = reduceMotion ? 1 : 1 - min(progress / 0.75, 1) * 0.04
        let fadeProgress = min(max((progress - 0.55) / (0.85 - 0.55), 0), 1)
        let opacity = reduceMotion ? (isCollapsed ? 0.0 : 1.0) : Double(1 - fadeProgress)
        content
            .scaleEffect(scale, anchor: .top)
            .opacity(opacity)
            .allowsHitTesting(progress < 0.88 || reduceMotion)
    }
}
