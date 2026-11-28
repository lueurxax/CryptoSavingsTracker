//
//  SettingsView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 08/08/2025.
//

import SwiftUI
import SwiftData

struct SettingsView: View {
    static let syncSectionFooterCopy = SettingsUXCopy.syncSectionFooter

    @Environment(\.dismiss) private var dismiss
    @AppStorage("mvp.settings.displayCurrency") private var displayCurrency = "USD"
    @AppStorage(AppAppearance.storageKey) private var appearance = "system"

    private let supportURL = URL(string: "https://lueurxax.github.io/CryptoSavingsTracker/support/")!
    private let privacyPolicyURL = URL(string: "https://lueurxax.github.io/CryptoSavingsTracker/privacy/")!
    private let syncSharingGateway: any SettingsSyncSharingGateway

    @MainActor
    init(syncSharingGateway: (any SettingsSyncSharingGateway)? = nil) {
        self.syncSharingGateway = syncSharingGateway ?? RuntimeSettingsSyncSharingGateway()
    }

    var body: some View {
        NavigationStack {
            settingsContent
                .accessibilityIdentifier("settingsForm")
                .navigationTitle("Settings")
                #if os(iOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            dismiss()
                        }
                        .accessibilityIdentifier("dismissSettingsButton")
                    }
                }
                #endif
        }
        #if os(macOS)
        .frame(minWidth: 340, idealWidth: 600, minHeight: 260, idealHeight: 400)
        #endif
    }

    @ViewBuilder
    private var settingsContent: some View {
        #if os(macOS)
        GeometryReader { pane in
            ScrollView {
                if pane.size.width >= 720 {
                    HStack(alignment: .top, spacing: VisualComponentTokens.desktopSectionSpacing) {
                        VStack(alignment: .leading, spacing: VisualComponentTokens.desktopSectionSpacing) {
                            preferencesSection
                            aboutSection
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        syncSharingSection
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(VisualComponentTokens.desktopContentInset)
                } else {
                    VStack(alignment: .leading, spacing: VisualComponentTokens.desktopSectionSpacing) {
                        settingsSections
                    }
                    .padding(VisualComponentTokens.desktopContentInset)
                }
            }
        }
        .background(SystemBackgrounds.base)
        #else
        Form {
            settingsSections
        }
        .formStyle(.grouped)
        #endif
    }

    @ViewBuilder
    private var settingsSections: some View {
        preferencesSection
        syncSharingSection
        aboutSection
    }

    private var preferencesSection: some View {
        settingsSection("Preferences") {
            currencyPicker
            desktopRowDivider
            appearancePicker
        }
    }

    private var syncSharingSection: some View {
        let rows = syncSharingGateway.rows
        return settingsSection("Sync & Sharing", footer: Self.syncSectionFooterCopy) {
            ForEach(rows) { row in
                syncSharingLink(row)
                if row.id != rows.last?.id {
                    desktopRowDivider
                }
            }
        }
    }

    private var aboutSection: some View {
        settingsSection("About") {
            externalLink("Support", destination: supportURL)
            desktopRowDivider
            externalLink("Privacy Policy", destination: privacyPolicyURL)
            desktopRowDivider
            settingsRow(title: "Version", value: appVersion)
        }
    }

    @ViewBuilder
    private func settingsSection<Content: View>(
        _ title: LocalizedStringKey,
        footer: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            let shape = RoundedRectangle(cornerRadius: VisualComponentTokens.settingsRowCornerRadius)
            VStack(spacing: 0, content: content)
                .background(AccessibleColors.surfaceSubtle, in: shape)
                .overlay { shape.strokeBorder(VisualComponentTokens.financeSurfaceStroke) }

            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(settingsSecondaryText)
            }
        }
        #else
        Section {
            content()
        } header: {
            Text(title)
        } footer: {
            if let footer {
                Text(footer)
            }
        }
        #endif
    }

    @ViewBuilder
    private var desktopRowDivider: some View {
        #if os(macOS)
        Divider()
        #endif
    }

    private var currencyPicker: some View {
        preferencePicker("Display Currency", selection: $displayCurrency) {
            Text("USD").tag("USD")
            Text("EUR").tag("EUR")
            Text("GBP").tag("GBP")
        }
    }

    private var appearancePicker: some View {
        preferencePicker("Appearance", selection: $appearance) {
            Text("System").tag("system")
            Text("Light").tag("light")
            Text("Dark").tag("dark")
        }
    }

    @ViewBuilder
    private func preferencePicker<Choices: View>(
        _ title: LocalizedStringKey,
        selection: Binding<String>,
        @ViewBuilder choices: () -> Choices
    ) -> some View {
        let picker = Picker(title, selection: selection, content: choices)
        #if os(macOS)
        HStack(spacing: 12) {
            Text(title)
                .accessibilityHidden(true)
            Spacer()
            picker
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityLabel(Text(title))
        }
        .modifier(SettingsRowLayout())
        #else
        picker
        #endif
    }

    @ViewBuilder
    private func syncSharingLink(_ row: SettingsSyncSharingRow) -> some View {
        let link = NavigationLink {
            SettingsSyncSharingDestinationView(row: row, gateway: syncSharingGateway)
        } label: {
            syncSharingRow(row)
        }
        .accessibilityIdentifier(row.accessibilityIdentifier)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(SettingsUXCopy.navigationHint(destination: row.title))
        #if os(macOS)
        link.buttonStyle(.plain)
        #else
        link
        #endif
    }

    @ViewBuilder
    private func syncSharingRow(_ row: SettingsSyncSharingRow) -> some View {
        let label = Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title)
                    .foregroundStyle(AccessibleColors.primaryText)
                Text(row.detail)
                    .font(.footnote)
                    .foregroundStyle(settingsSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: row.systemImage)
                .foregroundStyle(settingsIconColor)
        }
        #if os(macOS)
        HStack {
            label
            Spacer()
            Image(systemName: "chevron.right")
                .imageScale(.small)
                .foregroundStyle(settingsSecondaryText)
                .accessibilityHidden(true)
        }
        .modifier(SettingsRowLayout())
        #else
        label
        #endif
    }

    @ViewBuilder
    private func externalLink(_ title: LocalizedStringKey, destination: URL) -> some View {
        #if os(macOS)
        Link(destination: destination) {
            HStack {
                Text(title)
                    .foregroundStyle(AccessibleColors.primaryText)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .imageScale(.small)
                    .foregroundStyle(settingsSecondaryText)
                    .accessibilityHidden(true)
            }
            .modifier(SettingsRowLayout())
        }
        .buttonStyle(.plain)
        #else
        Link(destination: destination) {
            settingsRow(title: title, value: "Open")
        }
        #endif
    }

    @ViewBuilder
    private func settingsRow(title: LocalizedStringKey, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(settingsSecondaryText)
        }
        .modifier(SettingsRowLayout())
    }

    private var settingsSecondaryText: Color {
        #if os(macOS)
        Color.secondary
        #else
        AccessibleColors.secondaryText
        #endif
    }

    private var settingsIconColor: Color {
        #if os(macOS)
        Color.secondary
        #else
        AccessibleColors.primaryInteractive
        #endif
    }

    private var appVersion: String {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(shortVersion) (\(build))"
    }
}

private struct SettingsSyncSharingDestinationView: View {
    @Query(filter: #Predicate<Goal> { goal in
        goal.lifecycleStatusRawValue == "active"
    })
    private var activeGoals: [Goal]

    let row: SettingsSyncSharingRow
    let gateway: any SettingsSyncSharingGateway

    var body: some View {
        gateway.makeDestination(for: row, activeGoals: activeGoals)
    }
}

private struct SettingsRowLayout: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        #else
        content
        #endif
    }
}
