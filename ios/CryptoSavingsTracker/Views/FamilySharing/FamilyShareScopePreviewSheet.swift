//
//  FamilyShareScopePreviewSheet.swift
//  CryptoSavingsTracker
//

import SwiftUI

struct FamilyShareScopePreviewSheet: View {
    let model: FamilyShareScopePreviewModel
    let onContinue: (() -> Void)?
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var expandedSections: Set<FamilyShareScopeDisclosureSection.Kind> = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
                    summaryCard
                    disclosureSections
                }
                .frame(maxWidth: 640)
                .padding(DesignSystemLayout.contentInset)
                .frame(maxWidth: .infinity)
            }
            .background(DesignSystemColors.canvas(colorScheme))
            .navigationTitle(onContinue == nil ? "Sharing Details" : "Share with Family")
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                if onContinue == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done", action: onCancel)
                    }
                }
                #else
                ToolbarItem(placement: .cancellationAction) {
                    Button(onContinue == nil ? "Done" : "Cancel", action: onCancel)
                        #if os(macOS)
                        .keyboardShortcut(.cancelAction)
                        #endif
                }
                #endif
            }
            .safeAreaInset(edge: .bottom) {
                if let onContinue {
                    actionBar(onContinue: onContinue)
                }
            }
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(model.ownerName, systemImage: "person.2.fill")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            Text("""
                Read-only family sharing will include all current goals and future goals \
                created while access remains active.
                """)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(model.summaryPoints.enumerated()), id: \.offset) { _, point in
                    Label(point, systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .designSystemCard()
    }

    private var disclosureSections: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(model.sections) { section in
                DisclosureGroup(
                    isExpanded: binding(for: section.kind),
                    content: {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(section.rows, id: \.self) { row in
                                Label(row, systemImage: "circle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.top, 10)
                    },
                    label: {
                        HStack {
                            Text(section.title)
                                .font(.headline)
                            Spacer(minLength: 0)
                        }
                    }
                )
                .tint(DesignSystemColors.link(colorScheme))
                .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                .designSystemCard(.groupedFields)
            }
        }
    }

    private func actionBar(onContinue: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            #if !os(iOS)
            Divider()
            #endif
            #if DEBUG
            if UITestFlags.isEnabled {
                Rectangle()
                    .fill(Color.clear)
                    .frame(height: 1)
                    .accessibilityIdentifier("familyShareScopePreviewActionBar")
            }
            #endif
            #if os(iOS)
            DesignSystemSheetActions {
                Button("Cancel", action: onCancel)
            } primary: {
                Button("Continue", action: onContinue)
            }
            #else
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Button("Cancel", action: onCancel)
                    .designSystemSecondaryButton()
                    .frame(maxWidth: .infinity)

                Button("Continue", action: onContinue)
                    .buttonStyle(DesignSystemPrimaryButtonStyle())
            }
            .padding(.horizontal, DesignSystemLayout.contentInset)
            .padding(.bottom, 12)
            .padding(.top, 8)
            .background(actionBarBackground)
            #endif
        }
        .accessibilityElement(children: .contain)
    }

    private var actionBarBackground: some View {
        DesignSystemColors.elevatedSurface(colorScheme)
            .overlay(alignment: .top) {
                Divider()
            }
    }

    private func binding(for kind: FamilyShareScopeDisclosureSection.Kind) -> Binding<Bool> {
        Binding(
            get: { expandedSections.contains(kind) },
            set: { isExpanded in
                if isExpanded {
                    expandedSections.insert(kind)
                } else {
                    expandedSections.remove(kind)
                }
            }
        )
    }
}
