//
//  OnboardingFlowView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 07/08/2025.
//

import SwiftUI
import SwiftData

struct OnboardingFlowView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var onboardingManager = OnboardingManager.shared
    @State private var selectedTemplate: GoalTemplate?
    @State private var selectedAssetCurrencies: Set<String> = []
    @State private var initializedAssetTemplateID: UUID?
    @State private var goalCreationState = OnboardingGoalCreationState()

    var body: some View {
        NavigationStack {
            ZStack {
                DesignSystemColors.canvas(colorScheme).ignoresSafeArea()

                VStack(spacing: 0) {
                    // Progress indicator
                    OnboardingProgressView(currentStep: onboardingManager.currentStep)
                        .padding(.horizontal, DesignSystemLayout.contentInset)
                        .padding(.top, DesignSystemSpacing.section)

                    if let error = goalCreationState.error {
                        ErrorBannerView(
                            error: error,
                            onRetry: error.isRetryable ? { () async in
                                createGoalFromTemplate()
                            } : nil,
                            onDismiss: { goalCreationState.clearError() }
                        )
                        .padding(.top, 16)
                        .accessibilityIdentifier("onboardingGoalCreationError")
                    }

                    // Main content
                    ScrollView {
                        currentStepView
                            .frame(maxWidth: 620)
                            .padding(DesignSystemLayout.contentInset)
                            .frame(maxWidth: .infinity)
                    }

                    // Navigation buttons
                    OnboardingNavigationView(
                        currentStep: onboardingManager.currentStep,
                        canProceed: canProceedToNextStep,
                        isProcessing: goalCreationState.isCreatingGoal,
                        onNext: handleNextTapped,
                        onPrevious: handlePreviousTapped,
                        onSkip: handleSkipTapped
                    )
                    .frame(maxWidth: 620)
                    .padding(DesignSystemLayout.contentInset)
                    .frame(maxWidth: .infinity)
                    .background(DesignSystemColors.elevatedSurface(colorScheme))
                }
            }
        }
#if os(iOS)
        .navigationViewStyle(StackNavigationViewStyle())
#endif
        .interactiveDismissDisabled(true)
    }

    @ViewBuilder
    private var currentStepView: some View {
        switch onboardingManager.currentStep {
        case .welcome:
            OnboardingWelcomeView()

        case .userProfile:
            OnboardingProfileView(userProfile: $onboardingManager.userProfile)

        case .goalTemplate:
            OnboardingGoalTemplateView(
                userProfile: onboardingManager.userProfile,
                selectedTemplate: $selectedTemplate
            )

        case .assetSelection:
            if let template = selectedTemplate {
                OnboardingAssetSelectionView(
                    template: template,
                    userProfile: onboardingManager.userProfile,
                    selectedAssetCurrencies: $selectedAssetCurrencies
                )
                .onAppear {
                    initializeAssetSelectionIfNeeded(for: template)
                }
            }

        case .setupComplete:
            OnboardingCompletionView(
                template: selectedTemplate,
                onComplete: {
                    createGoalFromTemplate()
                }
            )

        case .completed:
            VStack(spacing: 12) {
                Text("You’re all set")
                    .font(.title2.bold())
                Text("Onboarding is complete. Continue to your goals and begin tracking.")
                    .font(.body)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .multilineTextAlignment(.center)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var canProceedToNextStep: Bool {
        switch onboardingManager.currentStep {
        case .welcome:
            return true
        case .userProfile:
            return true // Profile has reasonable defaults
        case .goalTemplate:
            return selectedTemplate != nil
        case .assetSelection:
            return true // Assets are pre-selected from template
        case .setupComplete:
            return !goalCreationState.isCreatingGoal
        case .completed:
            return false
        }
    }

    private func handleNextTapped() {
        withAnimation(DesignSystemMotion.transition(reduceMotion: reduceMotion)) {
            if onboardingManager.currentStep.isLastStep {
                createGoalFromTemplate()
            } else {
                onboardingManager.moveToNextStep()
            }
        }
    }

    private func handlePreviousTapped() {
        goalCreationState.clearError()
        withAnimation(DesignSystemMotion.transition(reduceMotion: reduceMotion)) {
            onboardingManager.moveToPreviousStep()
        }
    }

    private func handleSkipTapped() {
        withAnimation(DesignSystemMotion.transition(reduceMotion: reduceMotion)) {
            goalCreationState.clearError()
            onboardingManager.completeOnboarding()
        }
    }

    private func createGoalFromTemplate() {
        guard let template = selectedTemplate else {
            goalCreationState.handleMissingTemplateSelection()
            return
        }

        goalCreationState.begin()

        Task {
            do {
                try await DIContainer.shared.makeOnboardingMutationService(modelContext: modelContext)
                    .createGoalFromTemplate(
                        template,
                        userProfile: onboardingManager.userProfile,
                        selectedAssetCurrencies: selectedAssetCurrencies
                    )

                // Mark achievements
                await MainActor.run {
                    goalCreationState.handleSuccess(using: onboardingManager)
                }

            } catch {
                await MainActor.run {
                    goalCreationState.handleFailure(error)
                }
            }
        }
    }

    private func initializeAssetSelectionIfNeeded(for template: GoalTemplate) {
        guard initializedAssetTemplateID != template.id else { return }
        selectedAssetCurrencies = Set(template.recommendedAssets.map(\.currency))
        initializedAssetTemplateID = template.id
    }
}

// MARK: - Progress Indicator
struct OnboardingProgressView: View {
    let currentStep: OnboardingStep

    private let steps: [OnboardingStep] = [.welcome, .userProfile, .goalTemplate, .assetSelection, .setupComplete]

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: DesignSystemSpacing.compact) {
            HStack {
                Text(currentStep.title).font(DesignSystemTypography.action)
                Spacer()
                Text("\(currentStepIndex + 1) of \(steps.count)")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
            DesignSystemLinearProgress(
                progress: Double(currentStepIndex + 1) / Double(steps.count),
                accessibilityLabel: Text("Onboarding progress")
            )
        }
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
    }

    private var currentStepIndex: Int {
        steps.firstIndex(of: currentStep) ?? 0
    }
}

// MARK: - Navigation
struct OnboardingNavigationView: View {
    let currentStep: OnboardingStep
    let canProceed: Bool
    let isProcessing: Bool
    let onNext: () -> Void
    let onPrevious: () -> Void
    let onSkip: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: DesignSystemSpacing.compact))
            : AnyLayout(HStackLayout(spacing: DesignSystemSpacing.row))

        return VStack(spacing: DesignSystemSpacing.compact) {
            layout {
                if !currentStep.isFirstStep {
                    Button(action: onPrevious) {
                        Label("Back", systemImage: "chevron.backward")
                    }
                    .designSystemSecondaryButton()
                    .accessibilityLabel("Go back to previous step")
                }

                Button(action: onNext) {
                    HStack(spacing: DesignSystemSpacing.compact) {
                        if isProcessing {
                            ProgressView().controlSize(.small)
                        }
                        Text(nextButtonText)
                    }
                }
                .buttonStyle(DesignSystemPrimaryButtonStyle())
                .disabled(!canProceed || isProcessing)
                .accessibilityLabel(nextButtonText)
            }

            if currentStep != .setupComplete {
                Button("Skip setup and explore", action: onSkip)
                    .buttonStyle(.plain)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DesignSystemColors.link(colorScheme))
                    .frame(minHeight: 44)
                    .accessibilityLabel("Skip onboarding setup")
                    .disabled(isProcessing)
            }
        }
    }

    private var nextButtonText: String {
        if isProcessing {
            return "Creating Goal..."
        }

        switch currentStep {
        case .setupComplete:
            return "Start Saving"
        case .assetSelection:
            return "Create Goal"
        default:
            return "Continue"
        }
    }
}
