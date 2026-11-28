import SwiftUI

struct ExecutionStateActions: View {
    let monthTitle: String
    let canUndoStart: Bool
    let onFinish: () -> Void
    let onReturnToPlanning: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DesignSystemLayout.contentInset) {
                actions
            }
            stackedActions
        }
    }

    private var usesShortLabels: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    private var stackedActions: some View {
        VStack(spacing: 8) {
            actions
        }
    }

    @ViewBuilder
    private var actions: some View {
        Button(action: onFinish) {
            Label(usesShortLabels ? "Finish Month" : "Finish \(monthTitle)", systemImage: "checkmark.circle.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(DesignSystemPrimaryButtonStyle())
        .accessibilityLabel("Finish \(monthTitle)")
        .accessibilityIdentifier("finishMonthButton")

        Button(action: onReturnToPlanning) {
            Label(usesShortLabels ? "Back to Planning" : "Back to Planning \(monthTitle)", systemImage: "arrow.uturn.backward")
                .frame(maxWidth: .infinity)
        }
        .designSystemSecondaryButton()
        .accessibilityLabel("Back to Planning \(monthTitle)")
        .disabled(!canUndoStart)
        .accessibilityIdentifier("returnToPlanningButton")
    }
}
