//
//  FamilyAccessView.swift
//  CryptoSavingsTracker
//

import SwiftUI

struct FamilyAccessView: View {
    let activeGoals: [Goal]
    @ObservedObject var coordinator: FamilyShareAcceptanceCoordinator

    @State private var isShowingScopePreview = false
    @State private var isShowingParticipants = false
    @State private var isPerformingOwnerAction = false
    @State private var errorMessage: String?
    #if os(iOS)
    @State private var confirmedScope = false
    @State private var cloudSharingError: String?
    @State private var didStopSharing = false
    #endif

    var body: some View {
        let model = coordinator.makeFamilyAccessModel(currentGoals: activeGoals)

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header(model: model)

                FamilySharingStateBanner(
                    title: model.state.displayTitle,
                    subtitle: model.state.supportingCopy,
                    systemImage: model.state.systemImage,
                    tint: model.state.tint
                )

                scopePreviewCard(model: model)
                participantPreviewCard(model: model)
                sharedGoalsPreviewCard(model: model)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
        }
        .background(SystemBackgrounds.grouped)
        // NAV-MOD: MOD-01
        .sheet(isPresented: $isShowingScopePreview, onDismiss: finishScopePreview) {
            FamilyShareScopePreviewSheet(
                model: model.scopePreview,
                onContinue: scopeConfirmation,
                onCancel: { isShowingScopePreview = false }
            )
        }
        // NAV-MOD: MOD-01
        .sheet(isPresented: $isShowingParticipants) {
            FamilyShareParticipantsView(
                participants: model.participants,
                onDismiss: { isShowingParticipants = false }
            )
        }
        #if os(iOS)
        // NAV-MOD: MOD-01
        .sheet(item: $coordinator.pendingCloudSharingRequest, onDismiss: finishCloudSharing) { request in
            FamilyCloudSharingControllerSheet(
                request: request,
                onDidSave: { Task { await coordinator.noteOwnerParticipantsDidChange() } },
                onDidFail: { message in
                    cloudSharingError = message
                    coordinator.dismissPendingCloudSharingRequest()
                },
                onDidStopSharing: {
                    didStopSharing = true
                    coordinator.dismissPendingCloudSharingRequest()
                }
            )
        }
        #endif
        .alert("Family Access", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var scopeConfirmation: (() -> Void)? {
        #if os(iOS)
        return {
            confirmedScope = true
            isShowingScopePreview = false
        }
        #else
        return nil
        #endif
    }

    private func finishScopePreview() {
        #if os(iOS)
        guard confirmedScope else { return }
        confirmedScope = false
        performOwnerAction { await coordinator.shareAllGoals(activeGoals) }
        #endif
    }

    #if os(iOS)
    private func finishCloudSharing() {
        if let cloudSharingError {
            errorMessage = cloudSharingError
            self.cloudSharingError = nil
        }
        if didStopSharing {
            didStopSharing = false
            Task {
                await coordinator.revokeOwnerShare()
                if let message = coordinator.latestErrorMessage {
                    errorMessage = message
                }
            }
        }
    }
    #endif

    private func performOwnerAction(_ action: @escaping () async -> Void) {
        guard !isPerformingOwnerAction else { return }
        isPerformingOwnerAction = true
        Task {
            defer { isPerformingOwnerAction = false }
            coordinator.latestErrorMessage = nil
            await action()
            if let message = coordinator.latestErrorMessage {
                errorMessage = message
            }
        }
    }

    private func header(model: FamilyAccessModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Family Access")
                .font(.largeTitle.bold())

            Text(model.subtitle)
                .font(.body)
                .foregroundStyle(.secondary)

            #if !os(iOS)
            Text("Use Family Access on iPhone or iPad to invite family members or manage access.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            #endif

            HStack(spacing: 10) {
                #if os(iOS)
                Button {
                    isShowingScopePreview = true
                } label: {
                    Label("Share with Family", systemImage: "person.2.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isPerformingOwnerAction)
                #endif

                Button {
                    performOwnerAction { await coordinator.refreshFamilyAccessOwnerData(currentGoals: activeGoals) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(isPerformingOwnerAction)
            }
            .padding(.top, 4)
        }
    }

    private func scopePreviewCard(model: FamilyAccessModel) -> some View {
        FamilySharingCard(
            title: "Scope Preview",
            systemImage: "eye",
            tint: AccessibleColors.primaryInteractive
        ) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(model.scopePreview.summaryPoints.enumerated()), id: \.offset) { _, point in
                    Label(point, systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button("Review details") {
                    isShowingScopePreview = true
                }
                .font(.subheadline.weight(.semibold))
                .disabled(isPerformingOwnerAction)
            }
        }
    }

    private func participantPreviewCard(model: FamilyAccessModel) -> some View {
        FamilySharingCard(
            title: "Participants",
            systemImage: "person.3.fill",
            tint: AccessibleColors.secondaryInteractive
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if model.participants.isEmpty {
                    Text("No family members have been invited yet.")
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 10) {
                        ForEach(model.participants.prefix(3)) { participant in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(participant.state.tint.opacity(0.15))
                                    .frame(width: 32, height: 32)
                                    .overlay(
                                        Text(participant.initials)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(participant.state.tint)
                                    )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(participant.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(participant.emailOrAlias ?? participant.state.displayTitle)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer(minLength: 0)

                                FamilySharingStatusChip(
                                    text: participant.state.displayTitle,
                                    systemImage: participant.state.systemImage,
                                    tint: participant.state.tint
                                )
                            }
                        }
                    }
                }

                HStack(spacing: 16) {
                    if !model.participants.isEmpty {
                        Button("View Participants") {
                            isShowingParticipants = true
                        }
                        .font(.subheadline.weight(.semibold))
                    }

                    #if os(iOS)
                    Button("Manage Participants") {
                        performOwnerAction { await coordinator.manageParticipants() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .disabled(isPerformingOwnerAction)
                    #endif
                }
            }
        }
    }

    private func sharedGoalsPreviewCard(model: FamilyAccessModel) -> some View {
        FamilySharingCard(
            title: "Shared Goals",
            systemImage: "tray.full",
            tint: AccessibleColors.success
        ) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(model.ownerSections.prefix(2)) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(section.ownerName)
                                .font(.headline)
                            if section.isCurrentOwner {
                                FamilySharingBadge(
                                    text: "You",
                                    systemImage: "person.crop.circle",
                                    tint: AccessibleColors.primaryInteractive
                                )
                            }
                            Spacer(minLength: 0)
                        }

                        Text("\(section.goals.count) goal\(section.goals.count == 1 ? "" : "s") shared")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }
}
