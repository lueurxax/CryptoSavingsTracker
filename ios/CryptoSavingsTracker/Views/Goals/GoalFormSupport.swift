//
//  GoalFormSupport.swift
//  CryptoSavingsTracker
//
//  Created by Codex on 15/03/2026.
//

import SwiftUI

struct GoalFormInlineError: View {
    @Environment(\.colorScheme) private var colorScheme

    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(DesignSystemColors.error(colorScheme))
                .padding(.top, 1)

            Text(message)
                .font(.caption)
                .foregroundStyle(DesignSystemColors.error(colorScheme))
                .multilineTextAlignment(.leading)

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

struct GoalFormBottomActionBar: View {
    @Environment(\.colorScheme) private var colorScheme

    let validationIssues: [String]
    let saveErrorMessage: String?
    let isSaving: Bool
    let primaryButtonTitle: String
    let primaryButtonIdentifier: String
    let focusedFieldIdentifier: String?
    let onRetry: (() -> Void)?
    let onCancel: () -> Void
    let onPrimaryAction: () -> Void

    var body: some View {
        #if os(iOS)
        VStack(spacing: 0) {
            if saveErrorMessage != nil || !validationIssues.isEmpty {
                feedback
                    .padding(DesignSystemLayout.contentInset)
            }
            DesignSystemSheetActions {
                Button("Cancel", role: .cancel, action: onCancel)
                    .accessibilityIdentifier("cancelGoalFormButton")
            } primary: {
                saveButton
            }
        }
        .background(DesignSystemColors.elevatedSurface(colorScheme))
        #else
        VStack(spacing: 12) {
            feedback
            saveButton
                .buttonStyle(DesignSystemPrimaryButtonStyle())
        }
        .padding(.horizontal, DesignSystemLayout.contentInset)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(DesignSystemColors.elevatedSurface(colorScheme))
        .overlay(alignment: .top) {
            Divider()
        }
        #endif
    }

    @ViewBuilder
    private var feedback: some View {
        if let saveErrorMessage {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .foregroundStyle(DesignSystemColors.error(colorScheme))
                        .padding(.top, 1)

                    Text(saveErrorMessage)
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                        .multilineTextAlignment(.leading)
                }

                if let onRetry {
                    Button("Retry") {
                        onRetry()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignSystemColors.link(colorScheme))
                    .accessibilityIdentifier("goalFormRetryButton")
                }
            }
            .designSystemCard(.groupedFields)
            .accessibilityIdentifier("goalFormSaveError")
        } else if !validationIssues.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Review this goal")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignSystemColors.error(colorScheme))

                ForEach(validationIssues, id: \.self) { issue in
                    GoalFormInlineError(message: issue)
                }
            }
            .designSystemCard(.groupedFields)
            .accessibilityIdentifier("goalFormValidationSummary")
            .accessibilityValue(focusedFieldIdentifier ?? "none")
        }
    }

    private var saveButton: some View {
        Button(action: onPrimaryAction) {
            HStack(spacing: 8) {
                if isSaving {
                    ProgressView()
                        .tint(DesignSystemColors.disabledText(colorScheme))
                        .accessibilityHidden(true)
                }
                Text(primaryButtonTitle)
            }
        }
        .disabled(isSaving)
        .accessibilityIdentifier(primaryButtonIdentifier)
    }
}

struct GoalFormUITestHooks: View {
    let focusedFieldIdentifier: String?

    var body: some View {
        #if DEBUG
        if UITestFlags.isEnabled {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(focusedFieldIdentifier ?? "none")
                .accessibilityIdentifier("goalFormFocusedField")
        } else {
            EmptyView()
        }
        #else
        EmptyView()
        #endif
    }
}
