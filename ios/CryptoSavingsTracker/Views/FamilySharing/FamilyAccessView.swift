//
//  FamilyAccessView.swift
//  CryptoSavingsTracker
//

import SwiftUI

struct FamilyAccessView: View {
    let activeGoals: [Goal]
    @ObservedObject var coordinator: FamilyShareAcceptanceCoordinator

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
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
            VStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
                header(model: model)
                stateBanner(model.state)
                scopePreviewCard(model: model)
                participantPreviewCard(model: model)
                sharedGoalsPreviewCard(model: model)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(DesignSystemLayout.contentInset)
            .frame(maxWidth: .infinity)
        }
        .background(DesignSystemColors.canvas(colorScheme))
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
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))

        return VStack(alignment: .leading, spacing: 8) {
            Text(model.subtitle)
                .font(.body)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

            #if !os(iOS)
            Text("Use Family Access on iPhone or iPad to invite family members or manage access.")
                .font(.footnote)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            #endif

            layout {
                #if os(iOS)
                Button {
                    isShowingScopePreview = true
                } label: {
                    Label("Share with Family", systemImage: "person.2.fill")
                }
                .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
                .disabled(isPerformingOwnerAction)
                #endif

                Button {
                    performOwnerAction { await coordinator.refreshFamilyAccessOwnerData(currentGoals: activeGoals) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .designSystemSecondaryButton()
                .disabled(isPerformingOwnerAction)
            }
            .padding(.top, 4)
        }
    }

    private func stateBanner(_ state: FamilyShareSurfaceState) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: state.systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(surfaceTint(for: state))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(state.displayTitle)
                    .font(.headline)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                Text(state.supportingCopy)
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
        }
        .designSystemCard(.groupedFields)
        .accessibilityElement(children: .combine)
    }

    private func card<Content: View>(
        _ title: LocalizedStringKey,
        systemImage: String,
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(title)
                    .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    .accessibilityAddTraits(.isHeader)
            }
            .font(.headline)
            content()
        }
        .designSystemCard()
    }

    private func scopePreviewCard(model: FamilyAccessModel) -> some View {
        card("Scope Preview", systemImage: "eye", tint: DesignSystemColors.info(colorScheme)) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(model.scopePreview.summaryPoints.enumerated()), id: \.offset) { _, point in
                    Label(point, systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button("Review details") {
                    isShowingScopePreview = true
                }
                .designSystemSecondaryButton()
                .disabled(isPerformingOwnerAction)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("familyAccess.scopePreview")
    }

    private func participantPreviewCard(model: FamilyAccessModel) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))

        return card("Participants", systemImage: "person.3.fill", tint: DesignSystemColors.info(colorScheme)) {
            VStack(alignment: .leading, spacing: 12) {
                if model.participants.isEmpty {
                    Text("No family members have been invited yet.")
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.participants.prefix(3)) { participant in
                            participantRow(participant, layout: layout)
                        }
                    }
                }

                layout {
                    if !model.participants.isEmpty {
                        Button("View Participants") {
                            isShowingParticipants = true
                        }
                        .designSystemSecondaryButton()
                    }

                    #if os(iOS)
                    Button("Manage Participants") {
                        performOwnerAction { await coordinator.manageParticipants() }
                    }
                    .designSystemSecondaryButton()
                    .disabled(isPerformingOwnerAction)
                    #endif
                }
            }
        }
    }

    private func participantRow(_ participant: FamilyShareParticipant, layout: AnyLayout) -> some View {
        let tint = participantTint(for: participant.state)

        return layout {
            HStack(spacing: 8) {
                Text(participant.initials)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                    .padding(6)
                    .background(badgeFill(tint), in: Circle())
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(participant.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                    if let alias = participant.emailOrAlias {
                        Text(alias)
                            .font(.footnote)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }

            statusBadge(participant.state.displayTitle, systemImage: participant.state.systemImage, tint: tint)
        }
        .accessibilityElement(children: .combine)
    }

    private func sharedGoalsPreviewCard(model: FamilyAccessModel) -> some View {
        card("Shared Goals", systemImage: "tray.full", tint: DesignSystemColors.success(colorScheme)) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(model.ownerSections.prefix(2)) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(section.ownerName)
                                .font(.headline)
                                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                            if section.isCurrentOwner {
                                statusBadge(
                                    "You",
                                    systemImage: "person.crop.circle",
                                    tint: DesignSystemColors.info(colorScheme)
                                )
                            }
                            Spacer(minLength: 0)
                        }

                        Text("\(section.goals.count) goal\(section.goals.count == 1 ? "" : "s") shared")
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func statusBadge(_ text: String, systemImage: String, tint: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(badgeFill(tint), in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
    }

    private func badgeFill(_ tint: Color) -> Color {
        reduceTransparency
            ? DesignSystemColors.card(colorScheme)
            : tint.opacity(colorScheme == .dark ? 0.18 : 0.10)
    }

    private func surfaceTint(for state: FamilyShareSurfaceState) -> Color {
        switch state {
        case .invitePendingAcceptance, .stale: DesignSystemColors.warning(colorScheme)
        case .emptySharedDataset, .revoked: DesignSystemColors.info(colorScheme)
        case .active: DesignSystemColors.success(colorScheme)
        case .temporarilyUnavailable, .removedOrNoLongerShared: DesignSystemColors.error(colorScheme)
        }
    }

    private func participantTint(for state: FamilyShareParticipantState) -> Color {
        switch state {
        case .pending: DesignSystemColors.warning(colorScheme)
        case .active: DesignSystemColors.success(colorScheme)
        case .revoked: DesignSystemColors.info(colorScheme)
        case .failed: DesignSystemColors.error(colorScheme)
        }
    }
}
