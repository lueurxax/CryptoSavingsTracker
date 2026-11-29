//
//  GoalRequirementRow.swift
//  CryptoSavingsTracker
//
//  Created by Claude on 09/08/2025.
//

import SwiftUI

/// Row component displaying monthly requirement for a single goal
struct GoalRequirementRow: View {
    let requirement: MonthlyRequirement
    let flexState: MonthlyPlan.FlexState
    let plannedAmount: Double?
    let customAmount: Double?
    let onToggleProtection: () -> Void
    let onToggleSkip: () -> Void
    let onSetCustomAmount: ((Double?) -> Void)?
    let showBudgetIndicator: Bool

    @State private var showDetails = false
    @State private var showCustomAmountSheet = false
    @State private var customAmountText = ""
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        requirement: MonthlyRequirement,
        flexState: MonthlyPlan.FlexState,
        plannedAmount: Double?,
        customAmount: Double? = nil,
        showBudgetIndicator: Bool = false,
        onToggleProtection: @escaping () -> Void,
        onToggleSkip: @escaping () -> Void,
        onSetCustomAmount: ((Double?) -> Void)? = nil
    ) {
        self.requirement = requirement
        self.flexState = flexState
        self.plannedAmount = plannedAmount
        self.customAmount = customAmount
        self.showBudgetIndicator = showBudgetIndicator
        self.onToggleProtection = onToggleProtection
        self.onToggleSkip = onToggleSkip
        self.onSetCustomAmount = onSetCustomAmount
    }

    var body: some View {
        VStack(spacing: 0) {
            // Main row content
            mainRowContent

            // Expanded details (if shown)
            if showDetails {
                detailsContent
                    .transition(detailsTransition)
            }
        }
        .designSystemCard()
        .accessibilityElement(children: .contain)
        #if os(iOS)
        .accessibilityLabel(accessibilityDescription)
        #endif
        // NAV-MOD: MOD-02
        .sheet(isPresented: $showCustomAmountSheet) {
            CustomAmountSheet(
                goalName: requirement.goalName,
                currency: requirement.currency,
                requiredAmount: requirement.requiredMonthly,
                monthlyMinimum: requirement.protectedMonthlyMinimum,
                currentCustomAmount: customAmount,
                onSave: { amount in
                    onSetCustomAmount?(amount)
                    showCustomAmountSheet = false
                },
                onCancel: {
                    showCustomAmountSheet = false
                }
            )
        }
    }

    private var detailsTransition: AnyTransition {
        reduceMotion ? .identity : .opacity
    }

    // MARK: - Main Row Content

    #if os(macOS)
    private var mainRowContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: statusIcon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                    .help(statusMessage)

                Text(requirement.goalName)
                    .font(.headline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(requirement.goalName), \(statusAccessibilityLabel)")

                Spacer(minLength: 4)
                flexStateChip
                    .fixedSize()
                detailsToggle
            }

            HStack(alignment: .top, spacing: 20) {
                desktopMetric(requirement.protectedMonthlyMinimum == nil ? "Monthly" : "Monthly plan") {
                    amountDisplay
                    if showBudgetIndicator {
                        Text("From budget")
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
                .frame(minWidth: 116, alignment: .leading)

                desktopMetric("Progress") {
                    Text("\(Int(requirement.progress * 100))%")
                        .font(.callout.weight(.semibold))
                }
                .frame(minWidth: 64, alignment: .leading)

                desktopMetric("Deadline") {
                    Text(monthsRemainingText)
                        .font(.callout)
                }
            }
            .monospacedDigit()

            ProtectedMinimumSummary(requirement: requirement)

            ProgressView(value: min(max(requirement.progress, 0), 1))
                .controlSize(.mini)
                .tint(statusColor)
                .accessibilityHidden(true)
        }
    }

    private func desktopMetric<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            content()
        }
        .accessibilityElement(children: .combine)
    }
    #else
    @ViewBuilder
    private var mainRowContent: some View {
        // Vertical layout to prevent cramping and truncation
        VStack(alignment: .leading, spacing: 12) {
            // Top row: Status + Goal name + Flex chip
            HStack(spacing: 12) {
                // Status indicator with icon for accessibility
                statusIndicatorWithIcon

                // Goal name
                Text(requirement.goalName)
                    .font(.headline)
                    .fontWeight(.medium)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer()

                // Flex state chip
                flexStateChip

                // Details toggle
                detailsToggle
            }

            // Middle row: Amount + Timeline
            HStack(alignment: .center, spacing: 16) {
                // Monthly amount (primary info)
                VStack(alignment: .leading, spacing: 2) {
                    Text(requirement.protectedMonthlyMinimum == nil ? "Monthly" : "Monthly plan")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                    amountDisplay

                    if showBudgetIndicator {
                        Text("From budget")
                            .font(.caption2)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
                .frame(minWidth: 80, alignment: .leading)

                Spacer()

                // Progress
                VStack(alignment: .center, spacing: 2) {
                    Text("Progress")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                    Text("\(Int(requirement.progress * 100))%")
                        .font(.callout)
                        .fontWeight(.semibold)
                        .foregroundColor(statusColor)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer()

                // Months remaining
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Deadline")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                    Text(monthsRemainingText)
                        .font(.callout)
                        .fontWeight(.medium)
                        .foregroundColor(requirement.monthsRemaining <= 2 ? DesignSystemColors.warning(colorScheme) : DesignSystemColors.primaryText(colorScheme))
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            ProtectedMinimumSummary(requirement: requirement)

            // Progress bar
            ProgressView(value: min(max(requirement.progress, 0), 1))
                .tint(statusColor)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
    #endif

    // MARK: - Amount Display (prevents truncation)

    @ViewBuilder
    private var amountDisplay: some View {
        if requirement.protectedMonthlyMinimum != nil {
            Text(protectedPlanAmount)
                .designSystemAmount(.callout.bold())
                .fixedSize(horizontal: true, vertical: false)
        } else if let adjusted = plannedAmount, adjusted != requirement.requiredMonthly {
            VStack(alignment: .leading, spacing: 1) {
                Text(formatAmount(adjusted, currency: requirement.currency))
                    .designSystemAmount(.callout.bold())
                    .fixedSize(horizontal: true, vertical: false)

                Text(requiredAmountLabel)
                    .font(.caption2)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .strikethrough()
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
            }
        } else {
            Text(requiredAmountLabel)
                .designSystemAmount(.callout.bold())
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var protectedPlanAmount: String {
        ProtectedMinimumSummary.formattedAmount(
            plannedAmount ?? requirement.requiredMonthly,
            currency: requirement.currency
        )
    }

    private var requiredAmountLabel: String {
        #if os(macOS)
        formatAmount(requirement.requiredMonthly, currency: requirement.currency)
        #else
        requirement.formattedRequiredMonthly()
        #endif
    }

    // MARK: - Months Remaining Text

    private var monthsRemainingText: String {
        if requirement.monthsRemaining == 1 {
            return "1 month"
        } else {
            return "\(requirement.monthsRemaining) months"
        }
    }
    
    // MARK: - Status Indicator with Icon (Accessibility)

    @ViewBuilder
    private var statusIndicatorWithIcon: some View {
        HStack(spacing: 4) {
            Image(systemName: statusIcon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(statusColor)

            Circle()
                .fill(statusColor)
                .frame(width: 10, height: 10)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(statusColor.opacity(colorScheme == .dark ? 0.18 : 0.10), in: Capsule())
        .accessibilityHidden(true)
    }

    private var statusIcon: String {
        switch requirement.status {
        case .completed: return "checkmark.circle.fill"
        case .onTrack: return "checkmark"
        case .attention: return "exclamationmark"
        case .critical: return "exclamationmark.triangle.fill"
        }
    }
    
    // MARK: - Flex State Chip

    @ViewBuilder
    private var flexStateChip: some View {
        Menu {
            // Set Custom Amount option
            if onSetCustomAmount != nil {
                Button(action: { showCustomAmountSheet = true }) {
                    Label(
                        customAmount != nil ? "Edit Custom Amount" : "Set Custom Amount",
                        systemImage: "dollarsign.circle"
                    )
                }

                if customAmount != nil {
                    Button(role: .destructive, action: { onSetCustomAmount?(nil) }) {
                        Label("Clear Custom Amount", systemImage: "xmark.circle")
                    }
                }

                Divider()
            }

            Button(action: onToggleProtection) {
                Label(
                    flexState == .protected ? "Unlock Amount" : "Lock This Amount",
                    systemImage: flexState == .protected ? "lock.open" : "lock"
                )
            }

            Button(action: onToggleSkip) {
                Label(
                    flexState == .skipped ? "Include This Month" : "Skip This Month",
                    systemImage: flexState == .skipped ? "play.fill" : "forward.fill"
                )
            }
        } label: {
            #if os(macOS)
            Label(flexState.displayName, systemImage: flexState.systemImageName)
            #else
            HStack(spacing: 4) {
                Image(systemName: flexState.systemImageName)
                    .font(.subheadline)
            }
            .foregroundColor(flexStateColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(flexStateColor.opacity(colorScheme == .dark ? 0.18 : 0.10), in: Capsule())
            .platformTouchTarget()
            .contentShape(Rectangle())
            #endif
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        #endif
        .accessibilityLabel("Goal actions for \(requirement.goalName)")
        .accessibilityValue(flexState.displayName)
        .accessibilityIdentifier("goalActionsButton_\(requirement.goalId.uuidString)")
        .help(flexState.displayName)
    }

    // MARK: - Details Toggle

    @ViewBuilder
    private var detailsToggle: some View {
        #if os(macOS)
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                showDetails.toggle()
            }
        } label: {
            Image(systemName: showDetails ? "chevron.up" : "chevron.down")
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .help(showDetails ? "Hide details" : "Show details")
        .accessibilityLabel(showDetails ? "Hide details" : "Show details")
        #else
        Button(action: {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                showDetails.toggle()
            }
        }) {
            Image(systemName: showDetails ? "chevron.up" : "chevron.down")
                .font(.subheadline)
                .foregroundColor(DesignSystemColors.info(colorScheme))
                .frame(width: 32, height: 32)
                .background(DesignSystemColors.card(colorScheme), in: Circle())
        }
        .frame(minWidth: 44, minHeight: 44) // Apple HIG touch target
        .buttonStyle(.plain)
        .accessibilityLabel(showDetails ? "Hide details" : "Show details")
        #endif
    }

    // MARK: - Accessibility Description

    private var accessibilityDescription: String {
        var description = "\(requirement.goalName), \(statusAccessibilityLabel)"
        if requirement.protectedMonthlyMinimum != nil {
            description += ". Monthly plan \(protectedPlanAmount)"
        } else {
            description += ". \(requirement.formattedRequiredMonthly()) per month"
        }
        description += ". \(Int(requirement.progress * 100)) percent complete"
        description += ". \(monthsRemainingText) remaining"
        description += ". \(flexState.displayName)"
        return description
    }

    private var statusAccessibilityLabel: String {
        switch requirement.status {
        case .completed: return "completed"
        case .onTrack: return "on track"
        case .attention: return "needs attention"
        case .critical: return "critical, requires immediate action"
        }
    }
    
    // MARK: - Details Content
    
    @ViewBuilder
    private var detailsContent: some View {
        VStack(spacing: 16) {
            Divider()
            
            VStack(spacing: 12) {
                // Progress breakdown
                progressBreakdown
                
                // Timeline information
                timelineInformation
                
                // Impact analysis (if adjusted)
                if let adjusted = plannedAmount, adjusted != requirement.requiredMonthly {
                    impactAnalysis(adjustedAmount: adjusted)
                }
            }
        }
    }
    
    // MARK: - Progress Breakdown
    
    @ViewBuilder
    private var progressBreakdown: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Progress Breakdown")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                Spacer()
            }
            
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Current")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text(formatAmount(requirement.currentTotal, currency: requirement.currency))
                        .font(.caption)
                        .fontWeight(.medium)
                }
                
                Spacer()
                
                VStack(alignment: .center, spacing: 4) {
                    Text("Progress")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text("\(Int(requirement.progress * 100))%")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(statusColor)
                }
                
                Spacer()
                
                VStack(alignment: .trailing, spacing: 4) {
                    Text("Target")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text(formatAmount(requirement.targetAmount, currency: requirement.currency))
                        .font(.caption)
                        .fontWeight(.medium)
                }
            }
        }
        .monospacedDigit()
        .designSystemCard(.groupedFields)
    }
    
    // MARK: - Timeline Information
    
    @ViewBuilder
    private var timelineInformation: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Timeline")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                Spacer()
            }
            
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Deadline")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text(requirement.deadline, format: .dateTime.month().day().year())
                        .font(.caption)
                        .fontWeight(.medium)
                }
                
                Spacer()
                
                VStack(alignment: .trailing, spacing: 4) {
                    Text("Months Left")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    Text("\(requirement.monthsRemaining)")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(requirement.monthsRemaining <= 2 ? DesignSystemColors.warning(colorScheme) : DesignSystemColors.primaryText(colorScheme))
                }
            }
        }
        .monospacedDigit()
        .designSystemCard(.groupedFields)
    }
    
    // MARK: - Impact Analysis
    
    @ViewBuilder
    private func impactAnalysis(adjustedAmount: Double) -> some View {
        let difference = adjustedAmount - requirement.requiredMonthly
        let percentChange = requirement.requiredMonthly > 0 ? (difference / requirement.requiredMonthly) * 100 : 0
        let impactColor: Color = difference > 0 ? DesignSystemColors.success(colorScheme) : DesignSystemColors.warning(colorScheme)
        
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Impact of Adjustment")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                Spacer()
            }
            
            VStack(spacing: 6) {
                HStack {
                    Text("Payment Change")
                        .font(.caption2)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    
                    Spacer()
                    
                    HStack(spacing: 4) {
                        Image(systemName: difference > 0 ? "arrow.up" : "arrow.down")
                            .font(.caption2)
                            .foregroundColor(impactColor)
                        
                        Text(formatAmount(abs(difference), currency: requirement.currency))
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(impactColor)
                        
                        Text("(\(difference > 0 ? "+" : "")\(String(format: "%.1f", percentChange))%)")
                            .font(.caption2)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
                
                if difference < 0 {
                    let shortfall = abs(difference)
                    let delayMonths = Int(ceil(shortfall / max(1, requirement.requiredMonthly - abs(difference))))
                    
                    if delayMonths > 0 {
                        HStack {
                            Text("Estimated Delay")
                                .font(.caption2)
                                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                            
                            Spacer()
                            
                            Text("\(delayMonths) month\(delayMonths == 1 ? "" : "s")")
                                .font(.caption)
                                .fontWeight(.medium)
                                .foregroundColor(DesignSystemColors.warning(colorScheme))
                        }
                    }
                }
            }
        }
        .monospacedDigit()
        .designSystemCard(.groupedFields)
    }
    
    // MARK: - Computed Properties
    
    private var statusColor: Color {
        requirement.status.planningColor(colorScheme)
    }

    private var flexStateColor: Color {
        switch flexState {
        case .protected: return DesignSystemColors.link(colorScheme)
        case .flexible: return DesignSystemColors.info(colorScheme)
        case .skipped: return DesignSystemColors.warning(colorScheme)
        }
    }
    
    private var statusMessage: String {
        switch requirement.status {
        case .critical: return "Requires immediate attention"
        case .attention: return "Higher than average requirement"
        case .onTrack: return "On track to meet deadline"
        case .completed: return "Goal completed"
        }
    }
    
    private func formatAmount(_ amount: Double, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: amount)) ?? "\(currency) \(Int(amount))"
    }
}

struct ProtectedMinimumSummary: View {
    let requirement: MonthlyRequirement
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let minimum = requirement.protectedMonthlyMinimum {
            VStack(alignment: .leading, spacing: 2) {
                Text("Minimum \(Self.formattedAmount(minimum, currency: requirement.currency))")
                if let contributed = requirement.protectedMonthContribution {
                    Text("Contributed \(Self.formattedAmount(contributed, currency: requirement.currency))")
                    if meetsMinimum(minimum, contributed: contributed) {
                        Label("Minimum met", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(DesignSystemColors.success(colorScheme))
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            .monospacedDigit()
            .accessibilityElement(children: .combine)
        }
    }

    private func meetsMinimum(_ minimum: Double, contributed: Double) -> Bool {
        guard minimum.isFinite, contributed.isFinite else { return false }
        let currency = requirement.currency
        return MoneyQuantizer.compare(
            MoneyQuantizer.normalize(Decimal(contributed), currency: currency, mode: .halfUp),
            MoneyQuantizer.normalize(Decimal(minimum), currency: currency, mode: .halfUp)
        ) != .orderedAscending
    }

    static func formattedAmount(_ amount: Double, currency: String) -> String {
        CurrencyFormatter.format(
            amount: amount,
            currency: currency,
            maximumFractionDigits: MoneyQuantizer.minorUnits(for: currency)
        )
    }
}

// MARK: - Custom Amount Sheet

struct CustomAmountSheet: View {
    let goalName: String
    let currency: String
    let requiredAmount: Double
    let monthlyMinimum: Double?
    let currentCustomAmount: Double?
    let onSave: (Double?) -> Void
    let onCancel: () -> Void

    @State private var amountText: String = ""
    @FocusState private var isAmountFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    init(
        goalName: String,
        currency: String,
        requiredAmount: Double,
        monthlyMinimum: Double?,
        currentCustomAmount: Double?,
        onSave: @escaping (Double?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.goalName = goalName
        self.currency = currency
        self.requiredAmount = requiredAmount
        self.monthlyMinimum = monthlyMinimum
        self.currentCustomAmount = currentCustomAmount
        self.onSave = onSave
        self.onCancel = onCancel
        // Initialize with current custom amount or empty
        let digits = monthlyMinimum == nil ? 2 : MoneyQuantizer.minorUnits(for: currency)
        _amountText = State(initialValue: currentCustomAmount.map { String(format: "%.*f", digits, $0) } ?? "")
    }

    private var parsedAmount: Double? {
        Double(amountText.replacingOccurrences(of: ",", with: "."))
    }

    private var isValidAmount: Bool {
        guard let amount = parsedAmount else { return false }
        return amount >= 0
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                // Header info
                VStack(spacing: 8) {
                    Text(goalName)
                        .font(.title2)
                        .fontWeight(.semibold)

                    Group {
                        if let monthlyMinimum {
                            Text("Minimum \(formatAmount(monthlyMinimum, currency: currency))")
                        } else {
                            Text("Required: \(formatAmount(requiredAmount, currency: currency))")
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
                .padding(.top)

                // Amount input
                VStack(alignment: .leading, spacing: 8) {
                    Text("Custom Amount (\(currency))")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                    HStack {
                        Text(currencySymbol)
                            .font(.title2)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                        TextField("0.00", text: $amountText)
                            .designSystemAmount(.title)
                            .designSystemDecimalKeyboard()
                            .focused($isAmountFocused)
                            .multilineTextAlignment(.leading)
                            .accessibilityLabel("Custom amount in \(currency)")
                    }
                    .designSystemCard(.groupedFields)
                }
                .padding(.horizontal)

                // Quick amount buttons
                VStack(alignment: .leading, spacing: 8) {
                    Text("Quick Select")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .padding(.horizontal)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            quickAmountButton(multiplier: 0.5, label: "50%")
                            quickAmountButton(multiplier: 0.75, label: "75%")
                            quickAmountButton(multiplier: 1.0, label: "100%")
                            quickAmountButton(multiplier: 1.25, label: "125%")
                            quickAmountButton(multiplier: 1.5, label: "150%")
                            quickAmountButton(multiplier: 2.0, label: "200%")
                        }
                        .padding(.horizontal)
                    }
                }

                // Impact preview
                if let amount = parsedAmount, amount > 0 {
                    impactPreview(amount: amount)
                        .padding(.horizontal)
                }

                Spacer()

                #if os(macOS)
                if currentCustomAmount != nil {
                    clearCustomAmountButton
                        .padding(.horizontal)
                        .padding(.bottom)
                }
                #else
                VStack(spacing: 12) {
                    saveCustomAmountButton
                        .buttonStyle(DesignSystemPrimaryButtonStyle())

                    if currentCustomAmount != nil {
                        clearCustomAmountButton
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
                #endif
            }
            .background(DesignSystemColors.canvas(colorScheme))
            .tint(DesignSystemColors.link(colorScheme))
            .navigationTitle("Set Amount")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                DesignSystemSheetActions(allowsDefaultAction: false) {
                    Button("Cancel", action: onCancel)
                } primary: {
                    saveCustomAmountButton
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
            #endif
            .onAppear {
                isAmountFocused = true
            }
        }
        #if os(iOS)
        .presentationDetents([.medium])
        #endif
    }

    private var saveCustomAmountButton: some View {
        Button("Save Custom Amount") {
            if let amount = parsedAmount, amount > 0 {
                onSave(amount)
            }
        }
        .disabled(!isValidAmount || (parsedAmount ?? 0) <= 0)
    }

    private var clearCustomAmountButton: some View {
        Button(role: .destructive, action: { onSave(nil) }) {
            Text("Clear Custom Amount")
                .font(.subheadline)
        }
    }

    @ViewBuilder
    private func quickAmountButton(multiplier: Double, label: String) -> some View {
        let amount = requiredAmount * multiplier
        Button(action: {
            let digits = monthlyMinimum == nil ? 2 : MoneyQuantizer.minorUnits(for: currency)
            amountText = String(format: "%.*f", digits, amount)
        }) {
            VStack(spacing: 4) {
                Text(label)
                    .font(.caption)
                    .fontWeight(.medium)
                Text(formatAmount(amount, currency: currency))
                    .font(.caption2)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .monospacedDigit()
            .background(DesignSystemColors.card(colorScheme), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func impactPreview(amount: Double) -> some View {
        let difference = amount - requiredAmount
        let percentChange = requiredAmount > 0 ? (difference / requiredAmount) * 100 : 0
        let isIncrease = difference >= 0

        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Compared to required")
                    .font(.caption)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))

                HStack(spacing: 4) {
                    Image(systemName: isIncrease ? "arrow.up" : "arrow.down")
                        .font(.caption)
                    Text("\(isIncrease ? "+" : "")\(formatAmount(difference, currency: currency))")
                        .font(.subheadline)
                        .fontWeight(.medium)
                    Text("(\(isIncrease ? "+" : "")\(String(format: "%.0f", percentChange))%)")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
                .foregroundColor(isIncrease ? DesignSystemColors.success(colorScheme) : DesignSystemColors.warning(colorScheme))
            }

            Spacer()
        }
        .monospacedDigit()
        .designSystemCard(.groupedFields)
    }

    private var currencySymbol: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        return formatter.currencySymbol ?? currency
    }

    private func formatAmount(_ amount: Double, currency: String) -> String {
        if monthlyMinimum != nil {
            return ProtectedMinimumSummary.formattedAmount(amount, currency: currency)
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: amount)) ?? "\(currency) \(Int(amount))"
    }
}

extension RequirementStatus {
    func planningColor(_ colorScheme: ColorScheme) -> Color {
        switch self {
        case .completed, .onTrack: DesignSystemColors.success(colorScheme)
        case .attention: DesignSystemColors.warning(colorScheme)
        case .critical: DesignSystemColors.error(colorScheme)
        }
    }
}
