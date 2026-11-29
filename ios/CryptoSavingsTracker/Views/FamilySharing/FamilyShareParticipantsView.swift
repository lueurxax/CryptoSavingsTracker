//
//  FamilyShareParticipantsView.swift
//  CryptoSavingsTracker
//

import SwiftUI

struct FamilyShareParticipantsView: View {
    let participants: [FamilyShareParticipant]
    let onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if participants.isEmpty {
                        emptyState
                    } else {
                        ForEach(participants) { participant in
                            participantRow(participant)
                        }
                    }
                }
                .frame(maxWidth: 620)
                .padding(DesignSystemLayout.contentInset)
                .frame(maxWidth: .infinity)
            }
            .background(DesignSystemColors.canvas(colorScheme).ignoresSafeArea())
            .navigationTitle("Participants")
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDismiss)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 540, minHeight: 360, idealHeight: 460)
        #endif
    }

    private var emptyState: some View {
        FamilySharingCard(
            title: "No Participants Yet",
            systemImage: "person.3",
            tint: DesignSystemColors.info(colorScheme)
        ) {
            Text("Invite a family member to see the read-only shared goals list.")
                .font(.subheadline)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var participantLayout: AnyLayout {
        if dynamicTypeSize.isAccessibilitySize {
            AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        } else {
            AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        }
    }

    private func participantRow(_ participant: FamilyShareParticipant) -> some View {
        FamilySharingCard(
            title: participant.displayName,
            systemImage: participant.state.systemImage,
            tint: participant.state.tint(in: colorScheme)
        ) {
            VStack(alignment: .leading, spacing: 12) {
                participantLayout {
                    Circle()
                        .fill(participant.state.tint(in: colorScheme).opacity(0.15))
                        .frame(width: 40, height: 40)
                        .overlay(
                            Text(participant.initials)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(participant.state.tint(in: colorScheme))
                        )

                    VStack(alignment: .leading, spacing: 4) {
                        Text(participant.emailOrAlias ?? "No address available")
                            .font(.subheadline)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        if let lastUpdatedAt = participant.lastUpdatedAt {
                            Text("Updated \(lastUpdatedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.footnote)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        }
                    }

                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 0)
                    }

                    FamilySharingStatusChip(
                        text: participant.state.displayTitle,
                        systemImage: participant.state.systemImage,
                        tint: participant.state.tint(in: colorScheme)
                    )
                }
            }
        }
    }
}
