import SwiftUI

struct DesignSystemSettingsSection<Content: View>: View {
    private let title: LocalizedStringKey
    private let headerID: String
    private let footer: String?
    private let content: Content

    @Environment(\.colorScheme) private var colorScheme

    init(_ title: LocalizedStringKey, headerID: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.headerID = headerID
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(headerID)

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .designSystemCard(.groupedFields)

            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DesignSystemSettingsRow<Trailing: View>: View {
    private let title: Text
    private let detail: Text?
    private let systemImage: String?
    private let titleIsAccessibilityHidden: Bool
    private let trailing: Trailing

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        _ title: Text,
        detail: Text? = nil,
        systemImage: String? = nil,
        titleIsAccessibilityHidden: Bool = false,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.titleIsAccessibilityHidden = titleIsAccessibilityHidden
        self.trailing = trailing()
    }

    var body: some View {
        let stacks = dynamicTypeSize.isAccessibilitySize
        let layout = stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))

        layout {
            label
            if !stacks {
                Spacer(minLength: 0)
            }
            trailing
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var minimumHeight: CGFloat {
        #if os(macOS)
        32
        #else
        44
        #endif
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.body)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .frame(minWidth: 20)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 4) {
                title
                    .font(.body)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .accessibilityHidden(titleIsAccessibilityHidden)

                if let detail {
                    detail
                        .font(.footnote)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct DesignSystemSettingsRowDivider: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(contrast == .increased
                ? DesignSystemColors.secondaryText(colorScheme)
                : DesignSystemColors.surfaceStroke(colorScheme))
            .frame(height: 1 / max(1, displayScale))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
