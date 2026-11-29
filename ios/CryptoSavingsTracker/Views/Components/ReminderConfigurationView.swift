//
//  ReminderConfigurationView.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 08/08/2025.
//

import SwiftUI

struct ReminderConfigurationView: View {
    @Binding var isEnabled: Bool
    @Binding var frequency: ReminderFrequency
    @Binding var reminderTime: Date?
    @Binding var firstReminderDate: Date?
    let startDate: Date
    let deadline: Date
    let showAdvancedOptions: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var showingAdvanced = false

    /// Safe date range that handles cases where startDate > deadline
    private var safeDateRange: ClosedRange<Date> {
        if startDate <= deadline {
            return startDate...deadline
        } else {
            // Fallback: use deadline as both bounds if dates are inverted
            return deadline...deadline
        }
    }
    
    static var defaultReminderTime: Date {
        let calendar = Calendar.current
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    }
    
    private var upcomingDates: [Date] {
        guard isEnabled, let reminderTime else { return [] }
        return frequency.upcomingDates(
            startingOn: max(firstReminderDate ?? startDate, startDate),
            at: reminderTime,
            through: deadline
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystemSpacing.section) {
            // Enable/Disable Toggle
            Toggle("Enable Reminders", isOn: $isEnabled)
                .toggleStyle(SwitchToggleStyle())
                .accessibilityHint("Turn on to receive periodic reminders about your savings goal")
                .onChange(of: isEnabled) { _, enabled in
                    if enabled {
                        reminderTime = reminderTime ?? Self.defaultReminderTime
                    } else {
                        reminderTime = nil
                        firstReminderDate = nil
                    }
                }
            
            if isEnabled {
                VStack(alignment: .leading, spacing: DesignSystemSpacing.row) {
                    // Frequency Selection
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Reminder Frequency")
                            .font(.subheadline)
                            .fontWeight(.medium)
                        
                        Picker("Frequency", selection: $frequency) {
                            ForEach(ReminderFrequency.allCases) { freq in
                                Text(freq.displayName).tag(freq)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityLabel("How often you want to receive reminders")
                    }
                    
                    // Time Selection
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Reminder Time")
                            .font(.subheadline)
                            .fontWeight(.medium)
                        
                        DatePicker(
                            "Time",
                            selection: Binding(
                                get: { reminderTime ?? Self.defaultReminderTime },
                                set: { newTime in
                                    reminderTime = newTime
                                }
                            ),
                            displayedComponents: .hourAndMinute
                        )
                        .datePickerStyle(.compact)
                        .accessibilityLabel("What time of day to send reminders")
                    }
                    
                    // First Reminder Date Selection
                    VStack(alignment: .leading, spacing: 4) {
                        Text("First Reminder Date")
                            .font(.subheadline)
                            .fontWeight(.medium)
                        
                        DatePicker(
                            "First Reminder Date",
                            selection: Binding(
                                get: {
                                    min(max(firstReminderDate ?? startDate, safeDateRange.lowerBound),
                                        safeDateRange.upperBound)
                                },
                                set: { newDate in
                                    firstReminderDate = newDate
                                }
                            ),
                            in: safeDateRange,
                            displayedComponents: .date
                        )
                        .datePickerStyle(.compact)
                        .accessibilityLabel("Choose the date for your first reminder")
                        
                        VStack(alignment: .leading, spacing: DesignSystemSpacing.compact) {
                            Text("Subsequent reminders will follow the selected frequency")
                                .font(.caption)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                .fixedSize(horizontal: false, vertical: true)
                            
                            if firstReminderDate != nil && firstReminderDate != startDate {
                                Button("Reset to Start Date") {
                                    firstReminderDate = nil
                                }
                                .font(.caption)
                                .foregroundStyle(DesignSystemColors.link(colorScheme))
                                .platformTouchTarget()
                            }
                        }
                    }
                    
                    
                    // Schedule Preview
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "calendar.badge.clock")
                                .foregroundStyle(DesignSystemColors.info(colorScheme))
                                .font(.subheadline)
                                .accessibilityHidden(true)
                            Text("Schedule Preview")
                                .font(.subheadline)
                                .fontWeight(.medium)
                                .accessibilityAddTraits(.isHeader)
                        }
                        
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Pattern:")
                                    .font(.caption)
                                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                Text("\(frequency.displayName) reminders")
                                    .font(.caption)
                                    .fontWeight(.medium)
                                Spacer()
                            }
                            
                            let upcomingDates = self.upcomingDates
                            if let nextDate = upcomingDates.first {
                                HStack {
                                    Text("Next:")
                                        .font(.caption)
                                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                    Text(nextDate.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption)
                                        .fontWeight(.medium)
                                        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
                                    Spacer()
                                }
                            }
                            
                            let totalReminders = upcomingDates.count
                            if totalReminders > 0 {
                                HStack {
                                    Text("Upcoming:")
                                        .font(.caption)
                                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                                    Text("\(totalReminders) reminder\(totalReminders == 1 ? "" : "s")")
                                        .font(.caption)
                                        .fontWeight(.medium)
                                    Spacer()
                                }
                            }
                        }
                    }
                    .designSystemCard(.groupedFields)
                }
            }
        }
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .onChange(of: frequency) { _, _ in
            // Update preview when frequency changes
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reminder configuration")
    }
}
