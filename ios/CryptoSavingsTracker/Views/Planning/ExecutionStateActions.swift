import SwiftUI

struct ExecutionStateActions: View {
    let monthTitle: String
    let canUndoStart: Bool
    let onFinish: () -> Void
    let onReturnToPlanning: () -> Void

    var body: some View {
        #if os(macOS)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DesignSystemLayout.contentInset) {
                actions
            }
            stackedActions
        }
        #else
        stackedActions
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
            Label("Finish \(monthTitle)", systemImage: "checkmark.circle.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(DesignSystemPrimaryButtonStyle())
        .accessibilityIdentifier("finishMonthButton")

        Button(action: onReturnToPlanning) {
            Label("Back to Planning \(monthTitle)", systemImage: "arrow.uturn.backward")
                .frame(maxWidth: .infinity)
        }
        .designSystemSecondaryButton()
        .disabled(!canUndoStart)
        .accessibilityIdentifier("returnToPlanningButton")
    }
}
