//
//  OnboardingStepViews.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 07/08/2025.
//

import SwiftUI

// MARK: - Welcome Step
struct OnboardingWelcomeView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 32) {
            // Hero image/icon
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(DesignSystemColors.card(colorScheme))
                        .frame(width: 120, height: 120)

                    Image(systemName: "bitcoinsign.circle.fill")
                        .font(.system(size: 60))
                        .foregroundStyle(DesignSystemColors.link(colorScheme))
                }

            }

            // Content
            VStack(spacing: 16) {
                Text("Welcome to CryptoSavings")
                    .font(DesignSystemTypography.screenTitle)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                Text("Create savings goals, connect crypto or fiat assets, and track real progress across supported blockchain networks.")
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .lineSpacing(2)
            }

            // Features highlight
            VStack(spacing: 16) {
                FeatureHighlight(
                    icon: "chart.line.uptrend.xyaxis",
                    title: "Goal Tracking",
                    description: "See balances, progress, and recent activity at a glance"
                )

                FeatureHighlight(
                    icon: "bitcoinsign.circle",
                    title: "Assets",
                    description: "Add crypto or fiat assets now, and attach wallet addresses later if you want live tracking"
                )

                FeatureHighlight(
                    icon: "target",
                    title: "Manual Flexibility",
                    description: "Record contributions anytime while keeping wallet tracking optional"
                )
            }
        }
        .padding(.vertical, 16)
    }
}

// MARK: - Profile Step
struct OnboardingProfileView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    @Binding var userProfile: UserProfile

    var body: some View {
        VStack(spacing: 32) {
            // Header
            VStack(spacing: 12) {
                Text("Tell us about yourself")
                    .font(DesignSystemTypography.sectionTitle)
                    .multilineTextAlignment(.center)

                Text("We'll tailor your first goal suggestions around your experience and savings priorities.")
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            VStack(spacing: 24) {
                // Experience Level
                ProfileSection(title: "Crypto Experience") {
                    VStack(spacing: 8) {
                        ForEach(ExperienceLevel.allCases, id: \.self) { level in
                            ExperienceOption(
                                level: level,
                                isSelected: userProfile.experienceLevel == level
                            ) {
                                userProfile.experienceLevel = level
                            }
                        }
                    }
                }

                // Primary Goal
                ProfileSection(title: "What's your main savings goal?") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 12) {
                        ForEach(GoalType.allCases, id: \.self) { goalType in
                            GoalTypeOption(
                                goalType: goalType,
                                isSelected: userProfile.primaryGoal == goalType
                            ) {
                                userProfile.primaryGoal = goalType
                            }
                        }
                    }
                }

                // Timeframe
                ProfileSection(title: "Investment Timeline") {
                    VStack(spacing: 8) {
                        ForEach(TimeframePreference.allCases, id: \.self) { timeframe in
                            TimeframeOption(
                                timeframe: timeframe,
                                isSelected: userProfile.targetTimeframe == timeframe
                            ) {
                                userProfile.targetTimeframe = timeframe
                            }
                        }
                    }
                }
            }
        }
        .padding(.vertical, 16)
    }
}

// MARK: - Goal Template Step
struct OnboardingGoalTemplateView: View {
    @Environment(\.colorScheme) private var colorScheme

    let userProfile: UserProfile
    @Binding var selectedTemplate: GoalTemplate?

    private var recommendedTemplates: [GoalTemplate] {
        GoalTemplate.recommendedTemplates(for: userProfile)
    }

    var body: some View {
        VStack(spacing: 32) {
            // Header
            VStack(spacing: 12) {
                Text("Choose your first goal")
                    .font(DesignSystemTypography.sectionTitle)
                    .multilineTextAlignment(.center)

                Text("Pick a simple starting point. You can always create custom goals later.")
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            // Template options
            VStack(spacing: 16) {
                ForEach(recommendedTemplates.prefix(3), id: \.id) { template in
                    GoalTemplateCard(
                        template: template,
                        isSelected: selectedTemplate?.id == template.id
                    ) {
                        selectedTemplate = template
                    }
                }
            }
        }
        .padding(.vertical, 16)
    }
}

// MARK: - Asset Selection Step
struct OnboardingAssetSelectionView: View {
    @Environment(\.colorScheme) private var colorScheme

    let template: GoalTemplate
    let userProfile: UserProfile
    @Binding var selectedAssetCurrencies: Set<String>

    var body: some View {
        VStack(spacing: 32) {
            // Header
            VStack(spacing: 12) {
                Text("Review suggested assets")
                    .font(DesignSystemTypography.sectionTitle)
                    .multilineTextAlignment(.center)

                Text("Based on your \"\(template.name)\" goal, here are suggested assets to help you start tracking progress:")
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            // Asset recommendations
            VStack(spacing: 16) {
                ForEach(template.recommendedAssets, id: \.id) { asset in
                    AssetRecommendationCard(
                        asset: asset,
                        isSelected: selectedAssetCurrencies.contains(asset.currency)
                    ) {
                        if selectedAssetCurrencies.contains(asset.currency) {
                            selectedAssetCurrencies.remove(asset.currency)
                        } else {
                            selectedAssetCurrencies.insert(asset.currency)
                        }
                    }
                }
            }

            // Explanation
            VStack(spacing: 8) {
                HStack {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(DesignSystemColors.link(colorScheme))

                    Text("Why these assets?")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignSystemColors.link(colorScheme))

                    Spacer()
                }

                Text("""
                    These suggestions reflect your \(userProfile.experienceLevel.displayName.lowercased()) \
                    experience level and keep manual tracking available if you want to start without a wallet address.
                    """)
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .multilineTextAlignment(.leading)
            }
            .designSystemCard(.groupedFields)
        }
        .padding(.vertical, 16)
    }
}

// MARK: - Completion Step
struct OnboardingCompletionView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    let template: GoalTemplate?
    let onComplete: () -> Void

    var body: some View {
        VStack(spacing: 32) {
            // Success animation area
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(DesignSystemColors.success(colorScheme).opacity(0.1))
                        .frame(width: 120, height: 120)

                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 60))
                        .foregroundStyle(DesignSystemColors.success(colorScheme))
                }

            }

            // Completion message
            VStack(spacing: 16) {
                Text("You're all set!")
                    .font(DesignSystemTypography.screenTitle)
                    .multilineTextAlignment(.center)

                if let template = template {
                    Text("Your \"\(template.name)\" goal is ready. Add an asset or record a contribution to start seeing real progress.")
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .lineSpacing(2)
                } else {
                    Text("Your savings journey begins now. Create a goal, add assets, and track progress as balances change.")
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .lineSpacing(2)
                }
            }

            // Quick stats preview
            if let template = template {
                VStack(spacing: 12) {
                    let layout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: DesignSystemSpacing.row))
                        : AnyLayout(HStackLayout(spacing: DesignSystemSpacing.row))
                    layout {
                        StatPreview(
                            icon: "dollarsign.circle",
                            title: "Target",
                            value: "$\(Int(template.defaultAmount).formatted())"
                        )
                        StatPreview(
                            icon: "calendar.circle",
                            title: "Timeline",
                            value: template.timeframeDescription
                        )
                        StatPreview(
                            icon: "bitcoinsign.circle",
                            title: "Assets",
                            value: "\(template.recommendedAssets.count)"
                        )
                    }
                }
                .designSystemCard(.groupedFields)
            }
        }
        .padding(.vertical, 16)
    }
}

// MARK: - Supporting Views
struct FeatureHighlight: View {
    @Environment(\.colorScheme) private var colorScheme

    let icon: String
    let title: String
    let description: String

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(DesignSystemColors.link(colorScheme))
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                Text(description)
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }

            Spacer()
        }
        .designSystemCard()
    }
}

struct ProfileSection<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

            content
        }
    }
}

struct ExperienceOption: View {
    @Environment(\.colorScheme) private var colorScheme

    let level: ExperienceLevel
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(level.displayName)
                        .font(.headline)
                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                    Text(level.description)
                        .font(.footnote)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(isSelected
                        ? DesignSystemColors.link(colorScheme)
                        : DesignSystemColors.secondaryText(colorScheme))
            }
            .designSystemCard(.groupedFields, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct GoalTypeOption: View {
    @Environment(\.colorScheme) private var colorScheme

    let goalType: GoalType
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 8) {
                Image(systemName: iconForGoalType(goalType))
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(isSelected
                        ? DesignSystemColors.link(colorScheme)
                        : DesignSystemColors.secondaryText(colorScheme))

                Text(goalType.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .multilineTextAlignment(.center)
            }
            .frame(minHeight: 64)
            .frame(maxWidth: .infinity)
            .designSystemCard(.groupedFields, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func iconForGoalType(_ type: GoalType) -> String {
        switch type {
        case .emergency: return "shield.fill"
        case .retirement: return "house.fill"
        case .investment: return "chart.line.uptrend.xyaxis"
        case .travel: return "airplane"
        case .purchase: return "cart.fill"
        case .education: return "graduationcap.fill"
        }
    }
}

struct TimeframeOption: View {
    @Environment(\.colorScheme) private var colorScheme

    let timeframe: TimeframePreference
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Text(timeframe.displayName)
                    .font(.headline)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(isSelected
                        ? DesignSystemColors.link(colorScheme)
                        : DesignSystemColors.secondaryText(colorScheme))
            }
            .designSystemCard(.groupedFields, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct GoalTemplateCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    let template: GoalTemplate
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        let metadataLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DesignSystemSpacing.compact))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DesignSystemSpacing.compact))

        return Button(action: onTap) {
            HStack(spacing: 16) {
                // Icon
                VStack {
                    Image(systemName: template.icon)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(DesignSystemColors.link(colorScheme))
                        .frame(width: 48, height: 48)
                        .background(
                            Circle()
                                .fill(DesignSystemColors.card(colorScheme))
                        )

                    Spacer()
                }

                // Content
                VStack(alignment: .leading, spacing: 6) {
                    metadataLayout {
                        Text(template.name)
                            .font(.headline)
                            .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                        if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }

                        Text(template.difficulty.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(difficultyColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(difficultyColor.opacity(0.1))
                            )
                    }

                    Text(template.description)
                        .font(.footnote)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .fixedSize(horizontal: false, vertical: true)

                    metadataLayout {
                        Label("$\(Int(template.defaultAmount).formatted())", systemImage: "dollarsign.circle")
                        Label(template.timeframeDescription, systemImage: "calendar.circle")
                    }
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }

                // Selection indicator
                VStack {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(isSelected
                        ? DesignSystemColors.link(colorScheme)
                        : DesignSystemColors.secondaryText(colorScheme))

                    Spacer()
                }
            }
            .designSystemCard(.groupedFields, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var difficultyColor: Color {
        switch template.difficulty {
        case .beginner: DesignSystemColors.success(colorScheme)
        case .intermediate: DesignSystemColors.warning(colorScheme)
        case .advanced: DesignSystemColors.error(colorScheme)
        }
    }
}

struct AssetRecommendationCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    let asset: AssetRecommendation
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        let metadataLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DesignSystemSpacing.compact))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DesignSystemSpacing.compact))

        return Button(action: onTap) {
            HStack(spacing: 16) {
                // Asset icon (placeholder)
                Text(asset.currency.prefix(2).uppercased())
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DesignSystemColors.link(colorScheme))
                    .frame(width: 40, height: 40)
                    .background(
                        Circle()
                            .fill(DesignSystemColors.card(colorScheme))
                    )

                // Content
                VStack(alignment: .leading, spacing: 4) {
                    metadataLayout {
                        Text(asset.displayName)
                            .font(.headline)
                            .foregroundStyle(DesignSystemColors.primaryText(colorScheme))

                        if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }

                        Text("\(asset.allocationPercentage)%")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DesignSystemColors.link(colorScheme))
                    }

                    Text(asset.reasoning)
                        .font(.footnote)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }

                // Selection indicator
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(isSelected
                        ? DesignSystemColors.link(colorScheme)
                        : DesignSystemColors.secondaryText(colorScheme))
            }
            .designSystemCard(.groupedFields, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct StatPreview: View {
    @Environment(\.colorScheme) private var colorScheme

    let icon: String
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(DesignSystemColors.link(colorScheme))

            Text(title)
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        }
        .frame(maxWidth: .infinity)
    }
}
