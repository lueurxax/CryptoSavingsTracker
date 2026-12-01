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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @AppStorage("mvp.settings.displayCurrency") private var displayCurrency = "USD"
    @AppStorage(AppAppearance.storageKey) private var appearance = "system"
    @ObservedObject private var planningSettings = MonthlyPlanningSettings.shared
    @State private var draftRecoveryNotice: (day: Int, message: String)?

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
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settingsForm")
                .navigationTitle("Settings")
        }
        #if os(macOS)
        .frame(minWidth: 340, idealWidth: 600, minHeight: 260, idealHeight: 400)
        #endif
    }

    private var settingsContent: some View {
        GeometryReader { pane in
            ScrollView {
                settingsSections(width: pane.size.width)
                    .frame(maxWidth: contentMaxWidth)
                    .padding(DesignSystemLayout.contentInset)
                    .frame(maxWidth: .infinity)
            }
        }
        .background(DesignSystemColors.canvas(colorScheme))
    }

    private var contentMaxWidth: CGFloat {
        #if os(macOS)
        1_000
        #else
        620
        #endif
    }

    @ViewBuilder
    private func settingsSections(width: CGFloat) -> some View {
        #if os(macOS)
        if width >= 720 {
            HStack(alignment: .top, spacing: DesignSystemLayout.contentInset) {
                VStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
                    preferencesSection
                    monthlyPlanningSection
                    aboutSection
                }
                .frame(maxWidth: .infinity)
                syncSharingSection.frame(maxWidth: .infinity)
            }
        } else {
            stackedSections
        }
        #else
        stackedSections
        #endif
    }

    private var stackedSections: some View {
        VStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
            preferencesSection
            monthlyPlanningSection
            syncSharingSection
            aboutSection
        }
    }

    private var preferencesSection: some View {
        DesignSystemSettingsSection("Preferences", headerID: "settings.section.preferences") {
            preferenceMenu("Display Currency", value: Text(displayCurrency), selection: $displayCurrency,
                           id: "settings.preferences.currency") {
                Text("USD").tag("USD")
                Text("EUR").tag("EUR")
                Text("GBP").tag("GBP")
            }

            DesignSystemSettingsRowDivider()

            preferenceMenu("Appearance", value: Text(appearanceTitle), selection: $appearance,
                           id: "settings.preferences.appearance") {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
        }
    }

    private var monthlyPlanningSection: some View {
        DesignSystemSettingsSection(
            "Monthly Planning",
            headerID: "settings.section.monthlyPlanning",
            footer: monthlyPlanningFooter
        ) {
            preferenceMenu(
                "Payment Day",
                value: planningSettings.configuredPaymentDay.map { Text($0, format: .number) } ?? Text("Not set"),
                selection: Binding(
                    get: { planningSettings.configuredPaymentDay },
                    set: { day in
                        if let day { selectPaymentDay(day) }
                    }
                ),
                id: "settings.monthlyPlanning.paymentDay"
            ) {
                if planningSettings.configuredPaymentDay == nil {
                    Text("Not set").tag(nil as Int?).disabled(true)
                }
                ForEach(PlanningMonthContract.supportedPaymentDays, id: \.self) { day in
                    Text(day, format: .number).tag(Optional(day))
                }
            }
        }
    }

    private var monthlyPlanningFooter: String {
        if let notice = draftRecoveryNotice, notice.day == planningSettings.configuredPaymentDay {
            return notice.message
        }
        return "Used to schedule contributions. You make the payments yourself."
    }

    private func selectPaymentDay(_ day: Int) {
        let reviewNotice = "Payment day saved. Open Monthly Planning to review this month’s draft."
        do {
            switch try ProtectedDraftConflictResolution.selectPaymentDay(day, in: modelContext) {
            case .noChange:
                draftRecoveryNotice = nil
            case .requiresReview:
                draftRecoveryNotice = (day, reviewNotice)
            case .recovered:
                draftRecoveryNotice = (day, "This month’s draft was updated.")
                NotificationCenter.default.post(name: .protectedDraftRecovered, object: modelContext.container)
            }
        } catch {
            draftRecoveryNotice = (day, reviewNotice)
            AppLog.error("Could not recover draft after setting payment day: \(error.localizedDescription)",
                         category: .monthlyPlanning)
        }
    }

    private var syncSharingSection: some View {
        let rows = syncSharingGateway.rows
        return DesignSystemSettingsSection(
            "Sync & Sharing", headerID: "settings.section.syncSharing", footer: Self.syncSectionFooterCopy
        ) {
            ForEach(rows) { row in
                syncSharingLink(row)
                if row.id != rows.last?.id {
                    DesignSystemSettingsRowDivider()
                }
            }
        }
    }

    private var aboutSection: some View {
        DesignSystemSettingsSection("About", headerID: "settings.section.about") {
            externalLink("Support", destination: supportURL, id: "settings.about.support")
            DesignSystemSettingsRowDivider()
            externalLink("Privacy Policy", destination: privacyPolicyURL, id: "settings.about.privacy")
            DesignSystemSettingsRowDivider()
            DesignSystemSettingsRow(Text("Version")) {
                Text(appVersion)
                    .monospacedDigit()
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings.about.version")
        }
    }

    private var appearanceTitle: LocalizedStringKey {
        switch appearance {
        case "light": "Light"
        case "dark": "Dark"
        default: "System"
        }
    }

    @ViewBuilder
    private func preferenceMenu<Selection: Hashable, Choices: View>(
        _ title: LocalizedStringKey,
        value: Text,
        selection: Binding<Selection>,
        id: String,
        @ViewBuilder choices: @escaping () -> Choices
    ) -> some View {
        #if os(macOS)
        DesignSystemSettingsRow(Text(title), titleIsAccessibilityHidden: true) {
            Picker(title, selection: selection, content: choices)
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityIdentifier(id)
        }
        #else
        Menu {
            Picker("", selection: selection, content: choices)
                .pickerStyle(.inline)
        } label: {
            DesignSystemSettingsRow(Text(title)) {
                HStack(spacing: 6) {
                    value.foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    accessory("chevron.up.chevron.down")
                }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel(Text("\(Text(title)), \(value)"))
        .accessibilityIdentifier(id)
        #endif
    }

    private func syncSharingLink(_ row: SettingsSyncSharingRow) -> some View {
        NavigationLink {
            SettingsSyncSharingDestinationView(row: row, gateway: syncSharingGateway)
        } label: {
            DesignSystemSettingsRow(Text(row.title), detail: Text(row.detail), systemImage: row.systemImage) {
                accessory("chevron.forward")
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityValue(row.detail)
        .accessibilityHint(SettingsUXCopy.navigationHint(destination: row.title))
        .accessibilityIdentifier(row.accessibilityIdentifier)
    }

    private func externalLink(_ title: LocalizedStringKey, destination: URL, id: String) -> some View {
        Link(destination: destination) {
            DesignSystemSettingsRow(Text(title)) {
                accessory("arrow.up.right")
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(id)
    }

    private func accessory(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(DesignSystemColors.link(colorScheme))
            .accessibilityHidden(true)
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
