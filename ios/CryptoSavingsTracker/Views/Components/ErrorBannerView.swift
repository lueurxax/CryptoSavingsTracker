import SwiftUI

/// Inline error banner — non-blocking, dismissible.
///
/// Use for recoverable errors where the user can still see existing content
/// below the banner. Shows error message + optional retry button.
struct ErrorBannerView: View {
    let error: UserFacingError
    let onRetry: (() async -> Void)?
    let onDismiss: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var isRetrying = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystemSpacing.row) {
            HStack(alignment: .top, spacing: DesignSystemSpacing.row) {
                Image(systemName: iconName)
                    .foregroundStyle(iconColor)
                    .font(.body)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: DesignSystemSpacing.compact) {
                    Text(error.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                        .accessibilityAddTraits(.isHeader)

                    Text(error.message)
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                    if let suggestion = error.recoverySuggestion {
                        Text(suggestion)
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

                if let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            .platformTouchTarget()
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Dismiss error")
                }
            }

            if error.isRetryable, let onRetry {
                if isRetrying {
                    #if os(macOS)
                    // A native progress view can re-enter AppKit accessibility inside a SwiftUI List row.
                    Text("Retrying…")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    #else
                    ProgressView("Retrying…")
                        .controlSize(.small)
                    #endif
                } else {
                    Button("Retry") {
                        isRetrying = true
                        Task {
                            await onRetry()
                            isRetrying = false
                        }
                    }
                    .designSystemSecondaryButton()
                }
            }
        }
        .designSystemCard(.groupedFields)
        .padding(.horizontal, DesignSystemLayout.contentInset)
        .accessibilityElement(children: .contain)
    }

    private var iconName: String {
        switch error.category {
        case .network: return "wifi.slash"
        case .apiKey: return "key.slash"
        case .dataCorruption: return "exclamationmark.triangle.fill"
        case .unknown: return "exclamationmark.circle"
        }
    }

    private var iconColor: Color {
        switch error.category {
        case .network, .unknown: return DesignSystemColors.warning(colorScheme)
        case .apiKey, .dataCorruption: return DesignSystemColors.error(colorScheme)
        }
    }
}
