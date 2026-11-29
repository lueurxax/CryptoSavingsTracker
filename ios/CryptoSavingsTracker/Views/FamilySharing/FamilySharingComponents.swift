//
//  FamilySharingComponents.swift
//  CryptoSavingsTracker
//

import SwiftUI

struct FamilySharingCard<Content: View>: View {
    let title: String?
    let systemImage: String?
    let tint: Color?
    let content: Content
    @Environment(\.colorScheme) private var colorScheme

    init(
        title: String? = nil,
        systemImage: String? = nil,
        tint: Color? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .foregroundStyle(tint ?? DesignSystemColors.info(colorScheme))
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                }
            }

            content
        }
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .designSystemCard()
    }
}

struct FamilySharingBadge: View {
    let text: String
    let systemImage: String
    let tint: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label {
            Text(text)
                .font(.caption2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(DesignSystemColors.card(colorScheme))
        .foregroundStyle(tint)
        .clipShape(Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(text))
    }
}

struct FamilySharingStateBanner: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            Spacer(minLength: 0)
        }
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .designSystemCard()
        .accessibilityElement(children: .combine)
    }
}

struct FamilySharingSectionHeader: View {
    let title: String
    let subtitle: String?
    let tint: Color
    var showsAccentIndicator: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if showsAccentIndicator {
                    Rectangle()
                        .fill(tint.opacity(0.18))
                        .frame(width: 42, height: 4)
                        .clipShape(Capsule())
                }
            }

            if let subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
        .padding(.horizontal, 4)
    }
}

enum FamilyShareIdentityDisplay {
    private static let blockedOwnerLabels: Set<String> = [
        "iphone",
        "this iphone",
        "ipad",
        "this ipad",
        "ipod",
        "this ipod",
        "unknown",
        "unknown device",
        "device"
    ]

    static func ownerDisplayName(for rawDisplayName: String) -> String {
        let normalized = rawDisplayName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = normalized.lowercased()
        guard normalized.isEmpty == false else {
            return "family member"
        }
        if blockedOwnerLabels.contains(lowered) || lowered.contains("iphone") || lowered.contains("ipad") || lowered.contains("ipod") {
            return "family member"
        }
        return normalized
    }

    static func sharedByLine(for rawDisplayName: String) -> String {
        "Shared by \(ownerDisplayName(for: rawDisplayName))"
    }
}

struct FamilyShareMetricPill: View {
    let title: String
    let value: String
    var emphasizesAmount = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            if emphasizesAmount {
                Text(value).designSystemAmount(.title3.weight(.semibold))
            } else {
                Text(value).font(.callout.weight(.semibold))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FamilySharingStatusChip: View {
    enum Mode {
        case full
        case iconOnly
    }

    let text: String
    let systemImage: String
    let tint: Color
    var mode: Mode = .full
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            switch mode {
            case .full:
                Label(text, systemImage: systemImage)
                    .labelStyle(.titleAndIcon)
                    .fixedSize(horizontal: false, vertical: true)
            case .iconOnly:
                Image(systemName: systemImage)
                    .accessibilityLabel(Text(text))
            }
        }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, mode == .full ? 10 : 8)
            .padding(.vertical, 6)
            .background(DesignSystemColors.card(colorScheme))
            .foregroundStyle(tint)
            .clipShape(Capsule())
            .fixedSize(horizontal: false, vertical: true)
    }
}
